import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openssl3/evp.dart' show AuthenticationException, X25519;
import 'package:shosai_core/src/sync/crypto.dart';
import 'package:shosai_core/src/sync/relay_client.dart';
import 'package:test/test.dart';

import 'support/fake_relay.dart';

Matcher failsWith(RelayFailure failure) =>
    throwsA(isA<RelayException>().having((e) => e.failure, 'failure', failure));

const deviceA = '00000000-0000-4000-b000-000000000001';
const deviceB = '00000000-0000-4000-b000-000000000002';
const deviceC = '00000000-0000-4000-b000-000000000003';

void main() {
  late FakeRelay relay;
  late RelayClient client;
  final libraryKey = List.generate(32, (i) => i + 1);
  final recoveryKey = List.generate(32, (i) => 100 + i);
  final context = SyncKeyContext(fakeAccount);

  Future<RelaySession> signIn([String email = 'reader@example.test']) =>
      client.verifyCode(email, '12345678');

  Future<RelaySession> setUpAccount({
    bool dropReply = false,
    String? name,
  }) async {
    final session = await signIn();
    final challenge = await client.challenge(session, deviceA);
    relay.dropNextCommittedReply = dropReply;
    final state = await client.setup(
      session,
      challenge,
      libraryKey,
      SyncCrypto.lock(libraryKey, recoveryKey, context),
      recoveryKeySaved: true,
      name: name,
    );
    expect(state.enrolledDevice, deviceA);
    return session;
  }

  Future<RelaySession> secondDevice({String? name}) async {
    final session = await signIn();
    final state = await client.keyState(session);
    final key = state.unlock(recoveryKey);
    await client.enroll(
      session,
      await client.challenge(session, deviceB),
      key,
      name: name,
    );
    return session;
  }

  Future<int> rawRequest(
    String method,
    String path,
    String authorization, [
    Object? body,
  ]) async {
    final http = HttpClient();
    try {
      final request = await http.openUrl(method, relay.origin.resolve(path));
      request.headers.set(HttpHeaders.authorizationHeader, authorization);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        final bytes = body is List<int> ? body : utf8.encode(jsonEncode(body));
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    } finally {
      http.close(force: true);
    }
  }

  setUp(() async {
    relay = await FakeRelay.start();
    client = RelayClient(relay.origin, now: () => relay.now);
  });
  tearDown(() async {
    client.close();
    await relay.close();
  });

  test('email sign-in, identity check and revocation use HTTP', () async {
    await client.requestCode('reader@example.test');
    await expectLater(
      client.verifyCode('reader@example.test', 'wrong'),
      failsWith(RelayFailure.unauthorized),
    );
    final session = await client.verifyCode('reader@example.test', '12345678');
    expect(session.accountId, fakeAccount);
    expect(session.expiresInSeconds, 1800);
    expect(session.toString(), isNot(contains(session.token)));
    await client.checkSession(session);
    await client.revokeSession(session);
    await expectLater(
      client.checkSession(session),
      failsWith(RelayFailure.unauthorized),
    );
  });

  test(
    'setup requires saved recovery key and resolves a lost answer by read',
    () async {
      final session = await signIn();
      expect((await client.keyState(session)).isSetUp, isFalse);
      final challenge = await client.challenge(session, deviceA);
      final locked = SyncCrypto.lock(libraryKey, recoveryKey, context);
      final before = relay.requests;
      await expectLater(
        client.setup(
          session,
          challenge,
          libraryKey,
          locked,
          recoveryKeySaved: false,
        ),
        throwsStateError,
      );
      expect(relay.requests, before);
      relay.dropNextCommittedReply = true;
      final state = await client.setup(
        session,
        challenge,
        libraryKey,
        locked,
        recoveryKeySaved: true,
      );
      expect(state.enrolledDevice, deviceA);
      expect(state.unlock(recoveryKey), libraryKey);
      expect(relay.requests, before + 2); // One write, then one status read.
      final rival = await signIn();
      final otherChallenge = await client.challenge(rival, deviceB);
      await expectLater(
        client.setup(
          rival,
          otherChallenge,
          libraryKey,
          locked,
          recoveryKeySaved: true,
        ),
        failsWith(RelayFailure.conflict),
      );
      expect((await client.keyState(rival)).enrolledDevice, isNull);
    },
  );

  test(
    'sign-in alone grants no log or device access; recovery is local',
    () async {
      await setUpAccount();
      final session = await signIn();
      final state = await client.keyState(session);
      final before = relay.requests;
      expect(
        () => state.unlock(List.filled(32, 0)),
        throwsA(isA<AuthenticationException>()),
      );
      expect(relay.requests, before);
      final batch = RelayBatch.seal(
        context,
        deviceB,
        libraryKey,
        utf8.encode('offline operation'),
      );
      await expectLater(
        client.append(session, batch),
        failsWith(RelayFailure.forbidden),
      );
      await expectLater(
        client.catchUp(session, context, libraryKey, after: 0),
        failsWith(RelayFailure.forbidden),
      );
      await expectLater(
        client.devices(session),
        failsWith(RelayFailure.forbidden),
      );
      final challenge = await client.challenge(session, deviceB);
      await expectLater(
        client.enroll(session, challenge, List.filled(32, 0)),
        failsWith(RelayFailure.unauthorized),
      );
      await expectLater(
        client.enroll(session, challenge, libraryKey),
        failsWith(RelayFailure.unauthorized),
      );
      final fresh = await client.challenge(session, deviceB);
      relay.dropNextCommittedReply = true;
      expect(
        (await client.enroll(
          session,
          fresh,
          state.unlock(recoveryKey),
        )).enrolledDevice,
        deviceB,
      );
      await client.append(session, batch);
      expect(relay.log, hasLength(1));
    },
  );

  test(
    'challenges expire, are superseded, and bind one device per session',
    () async {
      await setUpAccount();
      final session = await signIn();
      final old = await client.challenge(session, deviceB);
      await expectLater(
        client.challenge(session, deviceC),
        failsWith(RelayFailure.forbidden),
      );
      final fresh = await client.challenge(session, deviceB);
      await expectLater(
        client.enroll(session, old, libraryKey),
        failsWith(RelayFailure.unauthorized),
      );
      // The failed attempt consumed even the superseding challenge.
      await expectLater(
        client.enroll(session, fresh, libraryKey),
        failsWith(RelayFailure.unauthorized),
      );
      final expiring = await client.challenge(session, deviceB);
      relay.now = relay.now.add(const Duration(minutes: 5));
      await expectLater(
        client.enroll(session, expiring, libraryKey),
        failsWith(RelayFailure.unauthorized),
      );
      await client.enroll(
        session,
        await client.challenge(session, deviceB),
        libraryKey,
      );
    },
  );

  test(
    'replacement uses compare-on-previous and resolves lost or conflicting answers',
    () async {
      final first = await setUpAccount();
      final second = await secondDevice();
      final old = (await client.keyState(first)).lockedCopy!;
      final nextRecovery = List.filled(32, 92);
      final next = SyncCrypto.lock(libraryKey, nextRecovery, context);
      final before = relay.requests;
      await expectLater(
        client.replaceLockedCopy(first, old, next, recoveryKeySaved: false),
        throwsStateError,
      );
      expect(relay.requests, before);
      relay.dropNextCommittedReply = true;
      expect(
        (await client.replaceLockedCopy(
          first,
          old,
          next,
          recoveryKeySaved: true,
        )).unlock(nextRecovery),
        libraryKey,
      );
      // Same replacement after lost acknowledgement is success, not a false warning.
      await client.replaceLockedCopy(first, old, next, recoveryKeySaved: true);
      final competing = SyncCrypto.lock(
        libraryKey,
        List.filled(32, 81),
        context,
      );
      await expectLater(
        client.replaceLockedCopy(
          second,
          old,
          competing,
          recoveryKeySaved: true,
        ),
        failsWith(RelayFailure.conflict),
      );
      final current = await client.keyState(second);
      expect(current.lockedCopy, next);
      expect(
        () => current.unlock(recoveryKey),
        throwsA(isA<AuthenticationException>()),
      );
    },
  );

  test(
    'interrupted append retains exact bytes; two devices catch up page by page',
    () async {
      final first = await setUpAccount();
      final second = await secondDevice();
      final pending = RelayBatch.seal(
        context,
        deviceA,
        libraryKey,
        utf8.encode('operation-a'),
      );
      final header = pending.header;
      final box = pending.box.toList();
      relay.dropNextCommittedReply = true;
      await expectLater(
        client.append(first, pending),
        failsWith(RelayFailure.network),
      );
      final restored = RelayBatch.restore(pending.id, header, box);
      expect((await client.append(first, restored)).sequence, 1);
      expect(relay.log, hasLength(1));
      expect(restored.box, box);
      expect(() => restored.box[0] = 0, throwsUnsupportedError);
      final changed = box.toList()..[0] ^= 1;
      await expectLater(
        client.append(first, RelayBatch.restore(pending.id, header, changed)),
        failsWith(RelayFailure.conflict),
      );
      await client.append(
        second,
        RelayBatch.seal(
          context,
          deviceB,
          libraryKey,
          utf8.encode('operation-b'),
        ),
      );
      relay.pageByteLimit = pending.byteLength;
      final page1 = await client.catchUp(second, context, libraryKey, after: 0);
      expect(page1.batches.map((b) => utf8.decode(b.plaintext)), [
        'operation-a',
      ]);
      expect(page1.nextCursor, 1);
      expect(page1.hasMore, isTrue);
      final page2 = await client.catchUp(
        first,
        context,
        libraryKey,
        after: page1.nextCursor,
      );
      expect(page2.batches.map((b) => utf8.decode(b.plaintext)), [
        'operation-b',
      ]);
      expect(page2.nextCursor, 2);
      expect(page2.hasMore, isFalse);
      expect(
        (await client.catchUp(second, context, libraryKey, after: 2)).batches,
        isEmpty,
      );
      final replay = await client.catchUp(
        second,
        context,
        libraryKey,
        after: 0,
      );
      expect(replay.batches.single.batch.id, pending.id);
    },
  );

  test(
    'whole-page validation leaves caller cursor unchanged on every failure',
    () async {
      final session = await setUpAccount();
      for (final text in ['first', 'second']) {
        await client.append(
          session,
          RelayBatch.seal(context, deviceA, libraryKey, utf8.encode(text)),
        );
      }
      var cursor = 0;
      final mutations = <void Function(Map<String, dynamic>)>[
        (page) => page['log_generation'] = 2,
        (page) => (page['batches'] as List).removeAt(0),
        (page) => (page['batches'] as List)[1]['seq'] = 3,
        (page) => (page['batches'] as List)[1]['seq'] = 1,
        (page) => page['batches'] = [],
        (page) => page['end'] = 1,
        (page) => (page['batches'] as List)[1]['key_version'] = 2,
        (page) => (page['batches'] as List)[1]['device'] = deviceB,
        (page) => (page['batches'] as List)[1]['header'] = 'AAAA',
        (page) {
          final item = (page['batches'] as List)[1];
          final bytes = base64Decode(item['box'])..[0] ^= 1;
          item['box'] = base64Encode(bytes);
        },
      ];
      for (final mutation in mutations) {
        relay.mutatePage = mutation;
        await expectLater(
          () async {
            final page = await client.catchUp(
              session,
              context,
              libraryKey,
              after: cursor,
            );
            cursor = page.nextCursor;
          },
          throwsA(
            anyOf(
              isA<RelayException>(),
              isA<UnknownSyncKeyVersion>(),
              isA<AuthenticationException>(),
            ),
          ),
        );
        expect(cursor, 0);
      }
      relay.mutatePage = null;
      final page = await client.catchUp(
        session,
        context,
        libraryKey,
        after: cursor,
      );
      expect(page.batches.map((b) => utf8.decode(b.plaintext)), [
        'first',
        'second',
      ]);
      await expectLater(
        client.catchUp(session, context, libraryKey, after: 3),
        failsWith(RelayFailure.conflict),
      );
    },
  );

  test(
    'ciphertext limit excludes header; account quota includes it and preserves pending data',
    () async {
      final session = await setUpAccount();
      final max = RelayBatch.seal(
        context,
        deviceA,
        libraryKey,
        List.filled(999984, 17),
      );
      expect(max.box.length, 1000000);
      expect(max.byteLength, greaterThan(1000000));
      expect(
        () => RelayBatch.seal(
          context,
          deviceA,
          libraryKey,
          List.filled(999985, 17),
        ),
        throwsArgumentError,
      );
      relay.retainedBytes = 250000000 - max.byteLength;
      expect((await client.append(session, max)).sequence, 1);
      expect(
        (await client.append(session, max)).sequence,
        1,
      ); // Dedup precedes quota.
      final pending = RelayBatch.seal(context, deviceA, libraryKey, [9, 8, 7]);
      final before = pending.box.toList();
      await expectLater(
        client.append(session, pending),
        failsWith(RelayFailure.quota),
      );
      expect(pending.box, before);
      expect(relay.log, hasLength(1));
      expect(
        (await client.catchUp(
          session,
          context,
          libraryKey,
          after: 0,
        )).batches.single.plaintext,
        List.filled(999984, 17),
      );
    },
  );

  test(
    'a full page of tiny batches fits despite JSON and base64 overhead',
    () async {
      final session = await setUpAccount();
      final batch = RelayBatch.seal(context, deviceA, libraryKey, []);
      await client.append(session, batch);
      final item = Map<String, dynamic>.of(relay.log.single);
      final count = 4000000 ~/ batch.byteLength;
      for (var i = 1; i < count; i++) {
        relay.log.add({
          ...item,
          'seq': i + 1,
          'batch':
              '00000000-0000-4000-c000-${i.toRadixString(16).padLeft(12, '0')}',
        });
      }
      expect(
        utf8
            .encode(
              jsonEncode({
                'log_generation': 1,
                'batches': relay.log,
                'end': count,
              }),
            )
            .length,
        greaterThan(8000000),
      );
      final page = await client.catchUp(session, context, libraryKey, after: 0);
      expect(page.batches, hasLength(count));
      expect(page.nextCursor, count);
      expect(page.hasMore, isFalse);
      expect(page.batches.every((entry) => entry.plaintext.isEmpty), isTrue);
    },
  );

  test(
    'authentic ciphertext for another account or generation is still refused',
    () async {
      final session = await setUpAccount();
      await client.append(
        session,
        RelayBatch.seal(context, deviceA, libraryKey, [1]),
      );
      for (final wrongContext in [
        SyncKeyContext(fakeOtherAccount),
        SyncKeyContext(fakeAccount, generation: 2),
      ]) {
        final misplaced = RelayBatch.seal(wrongContext, deviceA, libraryKey, [
          2,
        ]);
        relay.mutatePage = (page) {
          final item = (page['batches'] as List).single;
          item['header'] = base64Encode(misplaced.header);
          item['box'] = base64Encode(misplaced.box);
        };
        await expectLater(
          client.catchUp(session, context, libraryKey, after: 0),
          failsWith(RelayFailure.invalidResponse),
        );
      }
    },
  );

  test(
    'device removal is enrollment-conditional and Stop syncing retry accepts 401',
    () async {
      final first = await setUpAccount();
      final second = await secondDevice();
      final preRemoval = await signIn();
      final devices = await client.devices(first);
      expect(devices.map((d) => d.id), [deviceA, deviceB]);
      expect(devices.map((d) => d.current), [true, false]);
      final old = devices.last;
      await client.removeDevice(first, old);
      await expectLater(
        client.devices(second),
        failsWith(RelayFailure.unauthorized),
      );
      await expectLater(
        client.enroll(
          preRemoval,
          await client.challenge(preRemoval, deviceB),
          libraryKey,
        ),
        failsWith(RelayFailure.forbidden),
      );
      final reenrolled = await secondDevice();
      await client.removeDevice(
        first,
        old,
      ); // Must not remove a later enrollment.
      expect((await client.devices(reenrolled)), hasLength(2));
      final current = (await client.devices(
        reenrolled,
      )).singleWhere((d) => d.current);
      await client.removeDevice(reenrolled, current);
      await client.removeDevice(reenrolled, current);
      final pending = RelayBatch.seal(context, deviceB, libraryKey, [3]);
      await expectLater(
        client.append(reenrolled, pending),
        failsWith(RelayFailure.unauthorized),
      );
    },
  );

  test(
    'account isolation prevents reading another account log or key',
    () async {
      final first = await setUpAccount();
      await client.append(
        first,
        RelayBatch.seal(context, deviceA, libraryKey, [42]),
      );
      final other = await signIn('other@example.test');
      expect((await client.keyState(other)).isSetUp, isFalse);
      final otherContext = SyncKeyContext(fakeOtherAccount);
      await client.setup(
        other,
        await client.challenge(other, deviceC),
        libraryKey,
        SyncCrypto.lock(libraryKey, recoveryKey, otherContext),
        recoveryKeySaved: true,
      );
      expect(
        (await client.catchUp(
          other,
          otherContext,
          libraryKey,
          after: 0,
        )).batches,
        isEmpty,
      );
      await expectLater(
        client.append(
          other,
          RelayBatch.seal(context, deviceA, libraryKey, [43]),
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'pairing exchanges a key only after confirmation, with safe retries and role isolation',
    () async {
      final senderSession = await setUpAccount();
      final receiverSession = await signIn();
      await expectLater(
        client.createPairing(senderSession, deviceB, List.filled(32, 15)),
        throwsA(
          isA<RelayException>()
              .having((error) => error.statusCode, 'status', 403)
              .having((error) => error.code, 'code', 'wrong_device'),
        ),
      );
      await expectLater(
        client.createPairing(senderSession, deviceA, List.filled(32, 15)),
        throwsA(
          isA<RelayException>()
              .having(
                (error) => error.failure,
                'failure',
                RelayFailure.conflict,
              )
              .having((error) => error.statusCode, 'status', 409)
              .having((error) => error.code, 'code', 'already_enrolled'),
        ),
      );
      final stranger = await signIn();
      final receiverPrivate = List.filled(32, 34);
      final senderPrivate = List.filled(32, 56);
      final receiverPublic = X25519.publicKeyOf(receiverPrivate);
      final senderPublic = X25519.publicKeyOf(senderPrivate);
      final secret = List.filled(32, 78);
      final created = await client.createPairing(
        receiverSession,
        deviceB,
        receiverPublic,
      );
      await expectLater(
        client.challenge(receiverSession, deviceC),
        failsWith(RelayFailure.forbidden),
      );
      await expectLater(
        client.pairing(stranger, created.id),
        failsWith(RelayFailure.rejected),
      );
      final scanned = await client.pairing(senderSession, created.id);
      expect(scanned.receiverPublicKey, receiverPublic);
      final offered = await client.offerPairing(
        senderSession,
        created.id,
        senderPublic,
      );
      expect(offered.senderDevice, deviceA);
      await client.offerPairing(senderSession, created.id, senderPublic);
      await expectLater(
        client.offerPairing(senderSession, created.id, receiverPublic),
        failsWith(RelayFailure.conflict),
      );
      final transcript = PairingTranscript(
        context,
        deviceB,
        deviceA,
        receiverPublic,
        senderPublic,
        created.expiresAt,
      );
      final sender = PairingSender(transcript, senderPrivate, secret);
      final receiver = PairingReceiver(transcript, receiverPrivate, secret);
      expect(
        PairingTranscript.shortCode(
          transcript.key(senderPrivate, secret, receiving: false),
        ),
        PairingTranscript.shortCode(
          transcript.key(receiverPrivate, secret, receiving: true),
        ),
      );
      final sealed = sender.transfer(
        libraryKey,
        confirmed: true,
        now: relay.now.millisecondsSinceEpoch,
      );
      final before = relay.requests;
      await expectLater(
        client.sendPairingKey(
          senderSession,
          created.id,
          sealed,
          shortCodeConfirmed: false,
        ),
        throwsStateError,
      );
      expect(relay.requests, before);
      await client.sendPairingKey(
        senderSession,
        created.id,
        sealed,
        shortCodeConfirmed: true,
      );
      final different = sealed.toList()..[0] ^= 1;
      await expectLater(
        client.sendPairingKey(
          senderSession,
          created.id,
          different,
          shortCodeConfirmed: true,
        ),
        failsWith(RelayFailure.conflict),
      );
      await client.sendPairingKey(
        senderSession,
        created.id,
        sealed,
        shortCodeConfirmed: true,
      );
      expect(
        (await client.pairing(senderSession, created.id)).sealedKey,
        isNull,
      );
      final received = await client.pairing(receiverSession, created.id);
      expect(
        (await client.pairing(receiverSession, created.id)).sealedKey,
        sealed,
      );
      final unlocked = receiver.receive(
        received.sealedKey!,
        now: relay.now.millisecondsSinceEpoch,
      );
      expect(unlocked, libraryKey);
      await client.enroll(
        receiverSession,
        await client.challenge(receiverSession, deviceB),
        unlocked,
      );
      await expectLater(
        client.pairing(receiverSession, created.id),
        failsWith(RelayFailure.rejected),
      );
    },
  );

  test(
    'pairing expires at the relay deadline and a fresh attempt uses a new ID',
    () async {
      final sender = await setUpAccount();
      final receiver = await signIn();
      final publicKey = X25519.publicKeyOf(List.filled(32, 15));
      final created = await client.createPairing(receiver, deviceB, publicKey);
      relay.now = relay.now.add(const Duration(minutes: 5));
      await expectLater(
        client.pairing(receiver, created.id),
        failsWith(RelayFailure.rejected),
      );
      await expectLater(
        client.offerPairing(sender, created.id, publicKey),
        failsWith(RelayFailure.rejected),
      );
      final fresh = await client.createPairing(receiver, deviceB, publicKey);
      expect(fresh.id, isNot(created.id));
    },
  );

  test(
    'clock warning starts beyond five minutes, in either direction',
    () async {
      final local = relay.now;
      final timed = RelayClient(relay.origin, now: () => local);
      addTearDown(timed.close);
      for (final (seconds, warns) in [
        (299, false),
        (300, false),
        (301, true),
        (-299, false),
        (-300, false),
        (-301, true),
        (0, false),
      ]) {
        relay.now = local.add(Duration(seconds: seconds));
        await timed.requestCode('reader@example.test');
        expect(timed.clockOffset, Duration(seconds: seconds));
        expect(timed.clockNeedsCorrection, warns);
      }
    },
  );

  test('HTTP errors are actionable and do not retry or echo bodies', () async {
    for (final entry in {
      401: RelayFailure.unauthorized,
      403: RelayFailure.forbidden,
      409: RelayFailure.conflict,
      413: RelayFailure.tooLarge,
      429: RelayFailure.rateLimited,
      503: RelayFailure.unavailable,
      507: RelayFailure.quota,
      307: RelayFailure.rejected,
    }.entries) {
      relay.nextStatus = entry.key;
      relay.nextBody = {'error': 'private-response'};
      final before = relay.requests;
      try {
        await client.requestCode('reader@example.test');
        fail('Expected rejection');
      } on RelayException catch (error) {
        expect(error.failure, entry.value);
        expect(error.statusCode, entry.key);
        expect(error.toString(), isNot(contains('private-response')));
      }
      expect(relay.requests, before + 1);
    }
  });

  test('malformed and oversized successful responses fail closed', () async {
    for (final body in [
      [],
      {
        'session': {'id': 'id', 'account_id': 'account'},
        'token': '',
        'expires_in_seconds': 1,
      },
      {'session': 'not an object'},
      {'padding': 'x' * 65537},
    ]) {
      relay.nextStatus = 200;
      relay.nextBody = body;
      await expectLater(
        client.verifyCode('reader@example.test', '12345678'),
        failsWith(RelayFailure.invalidResponse),
      );
    }
  });

  test('a stalled response times out without retry', () async {
    final timed = RelayClient(
      relay.origin,
      timeout: const Duration(milliseconds: 150),
    );
    addTearDown(timed.close);
    relay.hangNext = true;
    await expectLater(
      timed.requestCode('reader@example.test'),
      failsWith(RelayFailure.timeout),
    );
    expect(relay.requests, 1);
  });

  test(
    'append rejects another device before changing the shared log',
    () async {
      final first = await setUpAccount();
      final second = await secondDevice();
      final batch = RelayBatch.seal(context, deviceA, libraryKey, [17, 23]);
      final unenrolled = await signIn();
      await expectLater(
        client.append(unenrolled, batch),
        throwsA(
          isA<RelayException>().having((e) => e.code, 'code', 'not_enrolled'),
        ),
      );
      await expectLater(
        client.append(second, batch),
        throwsA(
          isA<RelayException>().having((e) => e.code, 'code', 'wrong_device'),
        ),
      );
      expect(relay.log, isEmpty);
      expect(
        (await client.catchUp(first, context, libraryKey, after: 0)).end,
        0,
      );
      expect((await client.append(first, batch)).sequence, 1);
      expect(
        (await client.catchUp(
          second,
          context,
          libraryKey,
          after: 0,
        )).batches.single.plaintext,
        [17, 23],
      );
    },
  );

  test('received header bytes cannot normalize away a UTF-8 BOM', () async {
    final session = await setUpAccount();
    final batch = RelayBatch.seal(context, deviceA, libraryKey, [19, 24]);
    await client.append(session, batch);
    relay.mutatePage = (page) {
      final item = (page['batches'] as List).single;
      final header = base64Decode(item['header']);
      final changed = Uint8List.fromList([
        ...header.take(4),
        0xef,
        0xbb,
        0xbf,
        ...header.skip(4),
      ]);
      ByteData.sublistView(
        changed,
      ).setUint32(0, ByteData.sublistView(header).getUint32(0) + 3);
      item['header'] = base64Encode(changed);
    };
    await expectLater(
      client.catchUp(session, context, libraryKey, after: 0),
      failsWith(RelayFailure.invalidResponse),
    );
  });

  test(
    'key write reconciliation uses the values sent, not mutable inputs',
    () async {
      final first = await signIn();
      final setupChallenge = await client.challenge(first, deviceA);
      final setupKey = libraryKey.toList();
      relay.beforeReply = (path) {
        if (path == '/v1/setup') setupKey.fillRange(0, setupKey.length, 0);
      };
      relay.dropNextCommittedReply = true;
      expect(
        (await client.setup(
          first,
          setupChallenge,
          setupKey,
          SyncCrypto.lock(libraryKey, recoveryKey, context),
          recoveryKeySaved: true,
        )).unlock(recoveryKey),
        libraryKey,
      );

      final second = await signIn();
      final enrollmentChallenge = await client.challenge(second, deviceB);
      final enrollmentKey = libraryKey.toList();
      relay.beforeReply = (path) {
        if (path == '/v1/enrollment') {
          enrollmentKey.fillRange(0, enrollmentKey.length, 0);
        }
      };
      relay.dropNextCommittedReply = true;
      expect(
        (await client.enroll(
          second,
          enrollmentChallenge,
          enrollmentKey,
        )).enrolledDevice,
        deviceB,
      );

      final previous = (await client.keyState(first)).lockedCopy!.toList();
      final replacement = SyncCrypto.lock(
        libraryKey,
        List.filled(32, 71),
        context,
      ).toList();
      final expected = replacement.toList();
      relay.beforeReply = (path) {
        if (path == '/v1/account/locked-copy') {
          replacement.fillRange(0, replacement.length, 0);
          previous.fillRange(0, previous.length, 0);
        }
      };
      relay.dropNextCommittedReply = true;
      expect(
        (await client.replaceLockedCopy(
          first,
          previous,
          replacement,
          recoveryKeySaved: true,
        )).lockedCopy,
        expected,
      );
    },
  );

  test(
    'deadline cancels a stalled response body and closes its socket',
    () async {
      final timed = RelayClient(
        relay.origin,
        timeout: const Duration(milliseconds: 150),
      );
      addTearDown(timed.close);
      relay.stallBodyNext = true;
      await expectLater(
        timed.verifyCode('reader@example.test', '12345678'),
        failsWith(RelayFailure.timeout),
      );
      await relay.bodyDisconnected.future.timeout(const Duration(seconds: 2));
      expect(relay.requests, 1);
      await timed.requestCode('reader@example.test');
      expect(relay.requests, 2);
    },
  );

  test('a broken Date hint does not discard a valid response', () async {
    relay.dateOverride = 'not-a-date';
    final session = await signIn();
    expect(session.accountId, fakeAccount);
    expect(client.clockOffset, isNull);
  });

  test('response identities must be lowercase UUIDs', () async {
    Future<void> reject(
      Object body,
      Future<Object?> Function() read, {
      int status = 200,
    }) async {
      relay.nextStatus = status;
      relay.nextBody = body;
      await expectLater(read(), failsWith(RelayFailure.invalidResponse));
    }

    for (final field in ['id', 'account_id']) {
      await reject({
        'session': {'id': deviceA, 'account_id': fakeAccount, field: 'invalid'},
        'token': 'ordinary-token',
        'expires_in_seconds': 1800,
      }, signIn);
    }
    final session = await setUpAccount();
    await reject({
      'set_up': false,
      'key_version': 1,
      'log_generation': 1,
      'enrolled_device': 'invalid',
    }, () => client.keyState(session));
    for (final field in ['device', 'enrollment']) {
      await reject({
        'devices': [
          {
            'device': deviceA,
            'enrollment': deviceB,
            field: 'INVALID',
            'enrolled_at': 1,
            'last_seen_at': 1,
            'current': true,
          },
        ],
      }, () => client.devices(session));
    }
    final fresh = await signIn();
    await reject(
      {'pairing': 'invalid', 'expires_at': 1},
      () => client.createPairing(fresh, deviceB, List.filled(32, 1)),
      status: 201,
    );
    for (final field in ['receiver_device', 'sender_device']) {
      await reject({
        'receiver_device': deviceA,
        'sender_device': deviceB,
        field: 'INVALID',
        'receiver_public_key': base64Encode(List.filled(32, 1)),
        'sender_public_key': base64Encode(List.filled(32, 2)),
        'key_version': 1,
        'log_generation': 1,
        'expires_at': 1,
      }, () => client.pairing(fresh, deviceC));
    }
  });

  test(
    'fake relay persists device times and expires sessions at 30 minutes',
    () async {
      final first = await setUpAccount();
      final firstEnrolled = relay.now.millisecondsSinceEpoch;
      relay.now = relay.now.add(const Duration(minutes: 2, seconds: 17));
      final second = await secondDevice();
      final secondEnrolled = relay.now.millisecondsSinceEpoch;
      relay.now = relay.now.add(const Duration(minutes: 3, seconds: 7));
      final listed = await client.devices(first);
      expect(listed.first.enrolledAt, firstEnrolled);
      expect(listed.last.enrolledAt, secondEnrolled);
      expect(
        listed.first.lastSeenAt,
        relay.now.millisecondsSinceEpoch ~/ 60000 * 60000,
      );
      expect(listed.last.lastSeenAt, secondEnrolled ~/ 60000 * 60000);
      relay.now = DateTime.fromMillisecondsSinceEpoch(
        firstEnrolled - 1,
        isUtc: true,
      );
      await client.checkSession(second);
      final afterClockChange = await client.devices(first);
      expect(afterClockChange.first.lastSeenAt, firstEnrolled ~/ 60000 * 60000);
      expect(afterClockChange.last.lastSeenAt, secondEnrolled ~/ 60000 * 60000);
      relay.now = DateTime.fromMillisecondsSinceEpoch(
        firstEnrolled + 1799999,
        isUtc: true,
      );
      await client.checkSession(first);
      relay.now = relay.now.add(const Duration(milliseconds: 1));
      await expectLater(
        client.checkSession(first),
        failsWith(RelayFailure.unauthorized),
      );
      expect((await client.devices(second)).map((device) => device.id), [
        deviceB,
      ]);
    },
  );

  test(
    'fake relay refuses missing Bearer, malformed pairing routes and short boxes',
    () async {
      final first = await setUpAccount();
      expect(await rawRequest('GET', '/v1/session', first.token), 401);
      final receiver = await signIn();
      final created = await client.createPairing(
        receiver,
        deviceB,
        List.filled(32, 1),
      );
      for (final route in [
        ('PUT', '/v1/pairings/${created.id}/offer'),
        ('POST', '/v1/pairings/${created.id}/extra/offer'),
      ]) {
        expect(
          await rawRequest(route.$1, route.$2, 'Bearer ${first.token}', {
            'public_key': base64Encode(List.filled(32, 2)),
          }),
          400,
        );
        expect(
          (await client.pairing(receiver, created.id)).senderDevice,
          isNull,
        );
      }
      await client.offerPairing(first, created.id, List.filled(32, 2));
      for (final route in [
        ('PUT', '/v1/pairings/${created.id}/key'),
        ('POST', '/v1/pairings/${created.id}/extra/key'),
      ]) {
        expect(
          await rawRequest(route.$1, route.$2, 'Bearer ${first.token}', {
            'sealed_key': base64Encode(List.filled(48, 3)),
          }),
          400,
        );
        expect((await client.pairing(receiver, created.id)).sealedKey, isNull);
      }
      final batch = RelayBatch.seal(context, deviceA, libraryKey, [17]);
      for (final size in [1, 15]) {
        expect(
          await rawRequest('POST', '/v1/batches', 'Bearer ${first.token}', {
            'batch': batch.id,
            'key_version': 1,
            'log_generation': 1,
            'header': base64Encode(batch.header),
            'box': base64Encode(List.filled(size, 1)),
          }),
          400,
        );
        expect(relay.log, isEmpty);
      }
      expect((await client.append(first, batch)).sequence, 1);
    },
  );

  for (final signedOut in [false, true]) {
    test(
      'an enrollment ended by ${signedOut ? 'sign-out' : 'expiry'} cannot remove a fresh sign-in or its challenge',
      () async {
        final first = await setUpAccount();
        final enrolledAt = relay.now;
        relay.now = relay.now.add(const Duration(minutes: 2));
        final second = await secondDevice();
        final old = (await client.devices(second)).first;
        if (signedOut) {
          await client.revokeSession(first);
        } else {
          relay.now = enrolledAt.add(const Duration(minutes: 30));
        }
        final fresh = await signIn();
        final challenge = await client.challenge(fresh, deviceA);
        expect(
          await rawRequest(
            'DELETE',
            '/v1/devices/extra/${old.id}?enrollment=${old.enrollment}',
            'Bearer ${second.token}',
          ),
          400,
        );
        await client.removeDevice(second, old);
        expect(
          (await client.enroll(fresh, challenge, libraryKey)).enrolledDevice,
          deviceA,
        );
        expect(
          (await client.devices(second)).map((device) => device.id),
          unorderedEquals([deviceA, deviceB]),
        );
      },
    );
  }

  test(
    'a losing setup consumes its challenge before returning conflict',
    () async {
      final losing = await signIn();
      final challenge = await client.challenge(losing, deviceB);
      await setUpAccount();
      await expectLater(
        client.setup(
          losing,
          challenge,
          libraryKey,
          SyncCrypto.lock(libraryKey, recoveryKey, context),
          recoveryKeySaved: true,
        ),
        failsWith(RelayFailure.conflict),
      );
      await expectLater(
        client.enroll(losing, challenge, libraryKey),
        failsWith(RelayFailure.unauthorized),
      );
      expect(
        (await client.enroll(
          losing,
          await client.challenge(losing, deviceB),
          libraryKey,
        )).enrolledDevice,
        deviceB,
      );
    },
  );

  test(
    'fake relay returns protocol errors for malformed bytes and cursors',
    () async {
      final first = await setUpAccount();
      expect(await rawRequest('POST', '/v1/sign-in/request', '', [0xff]), 400);
      for (final query in [
        '',
        '?after=wrong',
        '?after=-1',
        '?after=1.5',
        '?after=999999999999999999999999999999999999',
      ]) {
        expect(
          await rawRequest('GET', '/v1/batches$query', 'Bearer ${first.token}'),
          400,
        );
      }
      expect(
        await rawRequest(
          'GET',
          '/v1/batches?after=0',
          'Bearer ${first.token}',
          List.filled(8193, 32),
        ),
        413,
      );
      expect(
        (await client.catchUp(first, context, libraryKey, after: 0)).end,
        0,
      );
      await client.checkSession(first);
    },
  );

  test(
    'setup and enrollment keep opaque names, including across lost answers and re-enrollment',
    () async {
      final first = await setUpAccount(dropReply: true, name: 'Pocket ☕');
      final saved = relay.names[deviceA]!;
      expect(base64Decode(saved), hasLength(512));
      expect(
        utf8.decode(base64Decode(saved), allowMalformed: true),
        isNot(contains('Pocket ☕')),
      );
      expect(
        (await client.devices(first)).single.name(context, libraryKey),
        'Pocket ☕',
      );
      final challenge = await client.challenge(first, deviceA);
      await client.setup(
        first,
        challenge,
        libraryKey,
        SyncCrypto.lock(libraryKey, recoveryKey, context),
        recoveryKeySaved: true,
        name: 'Ignored retry',
      );
      expect(relay.names[deviceA], saved);

      final second = await secondDevice(name: 'Desk');
      final listed = await client.devices(first);
      expect(listed.map((device) => device.name(context, libraryKey)), [
        'Pocket ☕',
        'Desk',
      ]);
      expect(() => listed.first.encryptedName![0] ^= 1, throwsUnsupportedError);
      final fresh = await signIn();
      await client.enroll(
        fresh,
        await client.challenge(fresh, deviceA),
        libraryKey,
      );
      expect(relay.names[deviceA], saved);
      final nextChallenge = await client.challenge(fresh, deviceA);
      relay.dropNextCommittedReply = true;
      await client.enroll(fresh, nextChallenge, libraryKey, name: 'Updated');
      expect(
        (await client.devices(second)).first.name(context, libraryKey),
        'Desk',
      );
      expect(
        (await client.devices(second)).last.name(context, libraryKey),
        'Updated',
      );
      final unnamed = await signIn();
      await client.enroll(
        unnamed,
        await client.challenge(unnamed, deviceC),
        libraryKey,
      );
      expect(
        (await client.devices(fresh)).last.name(context, libraryKey),
        isNull,
      );
    },
  );

  test(
    'named enrollment recovery must confirm the exact stored name',
    () async {
      final session = await setUpAccount(name: 'Original');
      final saved = relay.names[deviceA];
      final expired = await client.challenge(session, deviceA);
      relay.now = relay.now.add(const Duration(minutes: 6));
      await expectLater(
        client.enroll(session, expired, libraryKey, name: 'Not committed'),
        throwsA(
          isA<RelayException>().having(
            (error) => error.code,
            'code',
            'invalid_proof',
          ),
        ),
      );
      expect(relay.names[deviceA], saved);

      final fresh = await client.challenge(session, deviceA);
      relay.dropNextCommittedReply = true;
      await client.enroll(session, fresh, libraryKey, name: 'Committed');
      expect(
        (await client.devices(session)).single.name(context, libraryKey),
        'Committed',
      );

      // Even the same plaintext from another writer is not our committed write.
      relay.beforeReply = (path) {
        if (path == '/v1/enrollment') {
          relay.names[deviceA] = base64Encode(
            SyncCrypto.sealDeviceName(
              context,
              deviceA,
              libraryKey,
              'Concurrent',
            ),
          );
        }
      };
      final concurrent = await client.challenge(session, deviceA);
      relay.dropNextCommittedReply = true;
      await expectLater(
        client.enroll(session, concurrent, libraryKey, name: 'Concurrent'),
        failsWith(RelayFailure.network),
      );
    },
  );

  test(
    'device lists admit padded names over 64 KiB but remain bounded',
    () async {
      final session = await setUpAccount();
      final rows = [
        for (var i = 1; i <= 80; i++)
          {
            'device':
                '00000000-0000-4000-b000-${i.toString().padLeft(12, '0')}',
            'enrollment': deviceA,
            'enrolled_at': 1,
            'last_seen_at': 2,
            'current': i == 1,
            'name': base64Encode(
              SyncCrypto.sealDeviceName(
                context,
                '00000000-0000-4000-b000-${i.toString().padLeft(12, '0')}',
                libraryKey,
                'Device $i',
              ),
            ),
          },
      ];
      expect(
        utf8.encode(jsonEncode({'devices': rows})).length,
        greaterThan(65536),
      );
      relay.nextStatus = 200;
      relay.nextBody = {'devices': rows};
      final listed = await client.devices(session);
      expect(listed.map((device) => device.name(context, libraryKey)), [
        for (var i = 1; i <= 80; i++) 'Device $i',
      ]);

      relay.nextStatus = 200;
      relay.nextBody = {'devices': List.filled(5000, rows.first)};
      await expectLater(
        client.devices(session),
        failsWith(RelayFailure.invalidResponse),
      );
    },
  );

  test(
    'rename binds the target, is last-write-wins and never retries an ambiguous write',
    () async {
      final first = await setUpAccount(name: 'Pocket');
      final second = await secondDevice(name: 'Desk');
      final before = relay.requests;
      relay.dropNextCommittedReply = true;
      await expectLater(
        client.renameDevice(
          first,
          context,
          libraryKey,
          deviceB,
          'First rename',
        ),
        failsWith(RelayFailure.network),
      );
      expect(relay.requests, before + 1);
      expect(
        (await client.devices(first)).last.name(context, libraryKey),
        'First rename',
      );
      await client.renameDevice(
        second,
        context,
        libraryKey,
        deviceB,
        'Second rename',
      );
      final bytes = relay.names[deviceB]!;
      for (var retry = 0; retry < 2; retry++) {
        expect(
          await rawRequest(
            'PUT',
            '/v1/devices/$deviceB/name',
            'Bearer ${first.token}',
            {'name': bytes},
          ),
          204,
        );
      }
      final listed = await client.devices(first);
      expect(listed.first.name(context, libraryKey), 'Pocket');
      expect(listed.last.name(context, libraryKey), 'Second rename');
      relay.names[deviceA] = bytes;
      expect(
        (await client.devices(first)).first.name(context, libraryKey),
        isNull,
      );
      expect(
        (await client.devices(first)).last.name(context, libraryKey),
        'Second rename',
      );
    },
  );

  test(
    'bad name fields leave devices visible and encrypted batch catch-up usable',
    () async {
      final first = await setUpAccount();
      await secondDevice(name: 'Desk');
      final listed = await client.devices(first);
      final good = relay.names[deviceB];
      for (final invalid in [
        null,
        42,
        '',
        '!',
        base64Encode([1]),
        base64Encode(List.filled(512, 1)),
        base64Encode(List.filled(513, 1)),
        good,
      ]) {
        relay.nextStatus = 200;
        relay.nextBody = {
          'devices': [
            for (final device in listed)
              {
                'device': device.id,
                'enrollment': device.enrollment,
                'enrolled_at': device.enrolledAt,
                'last_seen_at': device.lastSeenAt,
                'current': device.current,
                'name': device.id == deviceA ? invalid : good,
              },
          ],
        };
        final devices = await client.devices(first);
        expect(devices, hasLength(2));
        expect(devices.first.name(context, libraryKey), isNull);
        expect(devices.last.name(context, libraryKey), 'Desk');
      }
      await client.append(
        first,
        RelayBatch.seal(context, deviceA, libraryKey, [23, 31]),
      );
      expect(
        (await client.catchUp(
          first,
          context,
          libraryKey,
          after: 0,
        )).batches.single.plaintext,
        [23, 31],
      );
    },
  );

  test(
    'rename enforces enrollment, listed targets, account isolation and opaque byte bounds',
    () async {
      final first = await setUpAccount();
      final unbound = await signIn();
      expect(
        await rawRequest(
          'PUT',
          '/v1/devices/$deviceA/name',
          'Bearer ${unbound.token}',
          {
            'name': base64Encode([1]),
          },
        ),
        403,
      );
      expect((await client.devices(first)).single.encryptedName, isNull);
      for (final size in [1, 512]) {
        final value = base64Encode(List.filled(size, 1));
        expect(
          await rawRequest(
            'PUT',
            '/v1/devices/$deviceA/name',
            'Bearer ${first.token}',
            {'name': value},
          ),
          204,
        );
        expect(relay.names[deviceA], value);
      }
      for (final size in [0, 513]) {
        expect(
          await rawRequest(
            'PUT',
            '/v1/devices/$deviceA/name',
            'Bearer ${first.token}',
            {'name': base64Encode(List.filled(size, 1))},
          ),
          400,
        );
      }
      await expectLater(
        client.renameDevice(first, context, libraryKey, deviceC, 'Unknown'),
        throwsA(
          isA<RelayException>().having(
            (error) => error.statusCode,
            'status',
            404,
          ),
        ),
      );
      final second = await secondDevice();
      final target = (await client.devices(first)).last;
      await client.removeDevice(first, target);
      await expectLater(
        client.renameDevice(first, context, libraryKey, deviceB, 'Removed'),
        throwsA(
          isA<RelayException>().having(
            (error) => error.code,
            'code',
            'not_found',
          ),
        ),
      );
      await expectLater(
        client.checkSession(second),
        failsWith(RelayFailure.unauthorized),
      );

      final other = await signIn('other@example.test');
      final otherContext = SyncKeyContext(fakeOtherAccount);
      await client.setup(
        other,
        await client.challenge(other, deviceC),
        libraryKey,
        SyncCrypto.lock(libraryKey, recoveryKey, otherContext),
        recoveryKeySaved: true,
      );
      await expectLater(
        client.renameDevice(
          other,
          otherContext,
          libraryKey,
          deviceA,
          'Foreign',
        ),
        throwsA(
          isA<RelayException>().having(
            (error) => error.code,
            'code',
            'not_found',
          ),
        ),
      );
      final before = relay.requests;
      await expectLater(
        client.renameDevice(
          first,
          otherContext,
          libraryKey,
          deviceA,
          'Wrong account',
        ),
        throwsArgumentError,
      );
      await expectLater(
        client.renameDevice(first, context, libraryKey, deviceA, '界' * 155),
        throwsArgumentError,
      );
      expect(relay.requests, before);
    },
  );

  test('cleartext remote origins and URL credentials are refused', () {
    for (final origin in [
      'http://relay.example.test',
      'https://token@relay.example.test',
      'https://relay.example.test/path',
      'https://relay.example.test?token=secret',
    ]) {
      expect(() => RelayClient(Uri.parse(origin)), throwsArgumentError);
    }
  });
}
