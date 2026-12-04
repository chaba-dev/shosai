import 'dart:convert';
import 'dart:typed_data';

import 'package:openssl3/evp.dart';
import 'package:shosai_core/src/sync/crypto.dart';
import 'package:shosai_core/src/sync/ed25519.dart';
import 'package:shosai_core/src/sync/recovery_key.dart';

import 'sync_key_reference.dart';

/// One suite shared by dart test and the physical-device integration target.
/// No Flutter, IO, network, database or reader startup. All secrets are PUBLIC
/// TEST INPUTS. These RFD 11 M0 proposals are not frozen or used by the reader.
void registerSyncKeyVectors(void Function(String, void Function()) test) {
  // RFC 8032 §7.1, tests 1–3. Published expected bytes, not roundtrips.
  const rfc = [
    (
      '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
      'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      '',
      'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
    ),
    (
      '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb',
      '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
      '72',
      '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
    ),
    (
      'c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7',
      'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
      'af82',
      '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
    ),
  ];
  for (var i = 0; i < rfc.length; i++) {
    final (seed, public, message, signature) = rfc[i];
    test('Ed25519 RFC 8032 vector ${i + 1}', () {
      _equal(Ed25519.publicKeyOf(_hex(seed)), _hex(public));
      _equal(Ed25519.sign(_hex(seed), _hex(message)), _hex(signature));
      _check(Ed25519.verify(_hex(public), _hex(message), _hex(signature)));
      _check(
        !Ed25519.verify(_hex(public), [..._hex(message), 0], _hex(signature)),
      );
      _check(
        !Ed25519.verify(_hex(public), _hex(message), _changed(_hex(signature))),
      );
      _check(
        !Ed25519.verify(
          _hex(rfc[(i + 1) % 3].$2),
          _hex(message),
          _hex(signature),
        ),
      );
      _check(
        !Ed25519.verify(
          _hex(public),
          _hex(message),
          _hex(signature).sublist(1),
        ),
      );
      // A failed verification must not poison the next OpenSSL operation.
      _check(Ed25519.verify(_hex(public), _hex(message), _hex(signature)));
    });
  }

  final library = _seq(0);
  final recovery = _seq(32);
  final context = SyncKeyContext('account-α', generation: 7);
  final public = _ref('public');
  final plain = [...utf8.encode('draft batch'), 0, 255];
  SyncEnvelope batch({
    SyncKeyContext? ctx,
    String device = 'phone-A',
    int salt = 64,
  }) => SyncEnvelope(ctx ?? context, device, _seq(salt));
  SyncEnvelope snapshot({
    SyncKeyContext? ctx,
    int salt = 64,
    int cutoff = 420,
    int size = 8,
    String device = 'phone-B',
  }) => SyncEnvelope(
    ctx ?? context,
    device,
    _seq(salt),
    cutoff: cutoff,
    chunkSize: size,
  );

  test(
    'provisional device names open independent Python bytes and bind identity',
    () {
      _equal(
        SyncCrypto.purposeKey(library, 'device-names'),
        _ref('deviceNamesPurpose'),
      );
      final box = _ref('deviceNameBox');
      _check(
        SyncCrypto.openDeviceName(context, 'phone-B', library, box) ==
            '\ufeffDesk ☕',
      );
      for (final changedContext in [
        SyncKeyContext('other', generation: 7),
        SyncKeyContext('account-α', version: 2, generation: 7),
        SyncKeyContext('account-α', generation: 8),
      ]) {
        _check(
          SyncCrypto.openDeviceName(changedContext, 'phone-B', library, box) ==
              null,
        );
      }
      _check(
        SyncCrypto.openDeviceName(context, 'phone-A', library, box) == null,
      );
      _check(
        SyncCrypto.openDeviceName(context, 'phone-B', _seq(32), box) == null,
      );
      for (final broken in [
        null,
        <int>[],
        box.sublist(1),
        [...box, 0],
        _changed(box),
        [...box.take(511), box.last ^ 1],
      ]) {
        _check(
          SyncCrypto.openDeviceName(context, 'phone-B', library, broken) ==
              null,
        );
      }
    },
  );

  test('device names use fresh salts, fixed padding and UTF-8 byte bounds', () {
    final label = utf8.encode('shosai-sync/v1/key/device-name');
    final info = [
      ...(ByteData(4)..setUint32(0, label.length)).buffer.asUint8List(),
      ...label,
    ];
    final header = _ref('deviceNameHeader');
    for (final name in ['A', '界' * 154, '\ufeffDesk ☕']) {
      final box = SyncCrypto.sealDeviceName(context, 'phone-B', library, name);
      _check(box.length == 512);
      final salt = box.sublist(0, 32);
      final key = Hkdf.derive(
        ikm: _ref('deviceNamesPurpose'),
        length: 32,
        info: info,
        salt: salt,
      );
      final opened = Aead.aes256Gcm(key).open(
        SyncCrypto.nonce(0),
        SealedBox.fromCombined(box.sublist(32)),
        aad: [...header.take(header.length - 32), ...salt],
      );
      final text = utf8.encode(name);
      _equal(opened, [
        text.length >> 8,
        text.length & 255,
        ...text,
        ...List.filled(462 - text.length, 0),
      ]);
      _check(
        SyncCrypto.openDeviceName(context, 'phone-B', library, box) == name,
      );
      final again = SyncCrypto.sealDeviceName(
        context,
        'phone-B',
        library,
        name,
      );
      _check(box.take(32).indexed.any((entry) => entry.$2 != again[entry.$1]));
    }
    for (final bad in ['', 'a' * 463, '界' * 155, '\ud800']) {
      _throws<ArgumentError>(
        () => SyncCrypto.sealDeviceName(context, 'phone-B', library, bad),
      );
    }
    // Authenticated malformed plaintext is still unnamed, not a sync failure.
    // These deterministic fixture encryptions are test-only nonce reuse.
    for (final prefix in [
      <int>[],
      [1, 207],
      [0, 1, 255],
      [0, 1, 65, 1],
    ]) {
      final plain = Uint8List(464)..setAll(0, prefix);
      final sealed = Aead.aes256Gcm(
        _ref('deviceNameKey'),
      ).seal(SyncCrypto.nonce(0), plain, aad: header).combined;
      _check(
        SyncCrypto.openDeviceName(context, 'phone-B', library, [
              ..._seq(64),
              ...sealed,
            ]) ==
            null,
      );
    }
  });

  test('HKDF purpose separation and Ed25519 enrollment proof golden bytes', () {
    for (final purpose in ['records', 'snapshots', 'enrollment']) {
      _equal(SyncCrypto.purposeKey(library, purpose), _ref(purpose));
    }
    _equal(SyncCrypto.enrollmentPublicKey(library), public);
    final message = SyncCrypto.enrollmentMessage(
      context,
      'phone-A',
      'session-42',
      _seq(160),
    );
    _equal(message, _ref('enrollmentMessage'));
    _equal(
      SyncCrypto.enrollmentProof(
        library,
        context,
        'phone-A',
        'session-42',
        _seq(160),
      ),
      _ref('proof'),
    );
    _check(Ed25519.verify(public, message, _ref('proof')));
    for (final altered in [
      SyncCrypto.enrollmentMessage(
        SyncKeyContext('other', generation: 7),
        'phone-A',
        'session-42',
        _seq(160),
      ),
      SyncCrypto.enrollmentMessage(
        SyncKeyContext('account-α', version: 2, generation: 7),
        'phone-A',
        'session-42',
        _seq(160),
      ),
      SyncCrypto.enrollmentMessage(
        SyncKeyContext('account-α', generation: 8),
        'phone-A',
        'session-42',
        _seq(160),
      ),
      SyncCrypto.enrollmentMessage(context, 'phone-B', 'session-42', _seq(160)),
      SyncCrypto.enrollmentMessage(context, 'phone-A', 'session-43', _seq(160)),
      SyncCrypto.enrollmentMessage(context, 'phone-A', 'session-42', _seq(161)),
    ]) {
      _check(!Ed25519.verify(public, altered, _ref('proof')));
    }
    _check(
      !Ed25519.verify(
        SyncCrypto.enrollmentPublicKey(_seq(1)),
        message,
        _ref('proof'),
      ),
    );
  });

  test('locked copy golden bytes; wrong recovery key fails locally', () {
    _equal(SyncCrypto.lock(library, recovery, context), _ref('locked'));
    _equal(
      SyncCrypto.unlock(_ref('locked'), recovery, context, public),
      library,
    );
    for (final wrong in [_seq(33), _seq(0)]) {
      _throws<AuthenticationException>(
        () => SyncCrypto.unlock(_ref('locked'), wrong, context, public),
      );
    }
    _throws<AuthenticationException>(
      () => SyncCrypto.unlock(
        _changed(_ref('locked')),
        recovery,
        context,
        public,
      ),
    );
    _throws<AuthenticationException>(
      () => SyncCrypto.unlock(
        _ref('locked'),
        recovery,
        context,
        _ref('receiverPublic'),
      ),
    );
    _throws<AuthenticationException>(
      () => SyncCrypto.unlock(
        _ref('locked'),
        recovery,
        SyncKeyContext('other', generation: 7),
        public,
      ),
    );
    // Renewal uses a NEW recovery key; it does not revoke a stolen old copy.
    final renewed = SyncCrypto.lock(library, _seq(33), context);
    _throws<AuthenticationException>(
      () => SyncCrypto.unlock(renewed, recovery, context, public),
    );
    _equal(
      SyncCrypto.unlock(_ref('locked'), recovery, context, public),
      library,
    );
  });

  test('two writers and restored device use distinct salted batch keys', () {
    final keys = <String>{};
    for (final (name, device, salt) in [
      ('batchA', 'phone-A', 64),
      ('batchB', 'phone-B', 96),
      ('restored', 'phone-A', 128),
    ]) {
      final envelope = batch(device: device, salt: salt);
      _equal(envelope.header, _ref('${name}Header'));
      _equal(envelope.key(library), _ref('${name}Key'));
      final writer = SyncEnvelopeWriter.forVector(envelope, library);
      _equal(writer.seal(plain), _ref('${name}Box'));
      _throws<StateError>(() => writer.seal(_changed(plain)));
      _equal(envelope.open(library, _ref('${name}Box'), heldVersion: 1), plain);
      keys.add(base64.encode(envelope.key(library)));
    }
    _check(keys.length == 3);
    _equal(SyncCrypto.nonce(0), List.filled(12, 0));
  });

  test(
    'every batch identity field is authenticated; unknown version stops',
    () {
      for (final moved in [
        batch(ctx: SyncKeyContext('other', generation: 7)),
        batch(ctx: SyncKeyContext('account-α', version: 2, generation: 7)),
        batch(ctx: SyncKeyContext('account-α', generation: 8)),
        batch(device: 'phone-B'),
        batch(salt: 65),
      ]) {
        _throws<AuthenticationException>(
          () => moved.open(
            library,
            _ref('batchABox'),
            heldVersion: moved.context.version,
          ),
        );
      }
      final future = batch(
        ctx: SyncKeyContext('account-α', version: 2, generation: 7),
      );
      final retained = SyncEnvelopeWriter.forVector(
        future,
        _seq(1),
      ).seal(plain);
      final copy = Uint8List.fromList(retained);
      _throws<UnknownSyncKeyVersion>(
        () => future.open(library, retained, heldVersion: 1),
      );
      _equal(retained, copy);
      _equal(future.open(_seq(1), retained, heldVersion: 2), plain);
      _throws<AuthenticationException>(
        () =>
            batch().open(library, _changed(_ref('batchABox')), heldVersion: 1),
      );
      _throws<ArgumentError>(
        () => SyncEnvelopeWriter.forVector(
          batch(),
          library,
        ).seal(plain, last: true),
      );
    },
  );

  test('snapshot key, chunk nonces and final marker golden bytes', () {
    final s = snapshot();
    _equal(s.header, _ref('snapshotHeader'));
    _equal(s.key(library), _ref('snapshotKey'));
    final writer = SyncEnvelopeWriter.forVector(s, library);
    _equal(writer.seal(utf8.encode('abcdefgh')), _ref('snapshot0'));
    _equal(writer.seal(utf8.encode('ij'), last: true), _ref('snapshot1'));
    _throws<StateError>(() => writer.seal(utf8.encode('abcdefgh')));
    _equal(
      s.open(library, _ref('snapshot0'), heldVersion: 1),
      utf8.encode('abcdefgh'),
    );
    _equal(
      s.open(
        library,
        _ref('snapshot1'),
        heldVersion: 1,
        counter: 1,
        last: true,
      ),
      utf8.encode('ij'),
    );
    _equal(SyncCrypto.nonce(1, last: true), _hex('000000010000000000000001'));
    _equal(SyncCrypto.nonce(0x100000002), _hex('000000000000000100000002'));
    _equal(
      SyncCrypto.nonce(0x7fffffffffffffff),
      _hex('000000007fffffffffffffff'),
    );
  });

  test('snapshot relocation, metadata changes and truncation marks fail', () {
    final s = snapshot();
    _throws<AuthenticationException>(
      () => s.open(library, _ref('snapshot0'), heldVersion: 1, counter: 1),
    );
    _throws<AuthenticationException>(
      () => s.open(library, _ref('snapshot0'), heldVersion: 1, last: true),
    );
    _throws<AuthenticationException>(
      () => s.open(library, _ref('snapshot1'), heldVersion: 1, counter: 1),
    );
    for (final moved in [
      snapshot(salt: 65),
      snapshot(cutoff: 421),
      snapshot(size: 9),
      snapshot(device: 'phone-A'),
      snapshot(ctx: SyncKeyContext('other', generation: 7)),
      snapshot(ctx: SyncKeyContext('account-α', version: 2, generation: 7)),
      snapshot(ctx: SyncKeyContext('account-α', generation: 8)),
    ]) {
      _throws<AuthenticationException>(
        () => moved.open(
          library,
          _ref('snapshot0'),
          heldVersion: moved.context.version,
        ),
      );
    }
    // Same salt still cannot cross from the batch purpose to snapshots.
    _throws<AuthenticationException>(
      () => s.open(library, _ref('batchABox'), heldVersion: 1),
    );
    final invalid = SyncEnvelopeWriter.forVector(s, library);
    _throws<ArgumentError>(() => invalid.seal([1]));
    _throws<StateError>(() => invalid.seal(utf8.encode('abcdefgh')));
    _throws<ArgumentError>(
      () => SyncEnvelopeWriter.forVector(
        s,
        library,
      ).seal(List.filled(9, 0), last: true),
    );
  });

  final receiverPrivate = _seq(160);
  final senderPrivate = _seq(192);
  final qr = _seq(224);
  const now = 1700000000000;
  const expiry = now + 300000;
  PairingTranscript pairing({
    SyncKeyContext? ctx,
    String receiver = 'phone-B',
    String sender = 'phone-A',
    List<int>? rx,
    List<int>? tx,
    int expires = expiry,
  }) => PairingTranscript(
    ctx ?? context,
    receiver,
    sender,
    rx ?? _ref('receiverPublic'),
    tx ?? _ref('senderPublic'),
    expires,
  );

  test('pairing agreement, short code and transfer golden bytes', () {
    _equal(X25519.publicKeyOf(receiverPrivate), _ref('receiverPublic'));
    _equal(X25519.publicKeyOf(senderPrivate), _ref('senderPublic'));
    final p = pairing();
    _equal(p.bytes, _ref('pairingTranscript'));
    final rx = p.key(receiverPrivate, qr, receiving: true);
    final tx = p.key(senderPrivate, qr, receiving: false);
    _equal(rx, _ref('pairingKey'));
    _equal(tx, _ref('pairingKey'));
    _check(PairingTranscript.shortCode(rx) == syncKeyReference['shortCode']);
    _check(PairingTranscript.shortCode(tx) == syncKeyReference['shortCode']);
    final sender = PairingSender(p, senderPrivate, qr);
    _check(sender.shortCode == syncKeyReference['shortCode']);
    _equal(
      sender.transfer(library, confirmed: true, now: now),
      _ref('transfer'),
    );
    _throws<StateError>(
      () => sender.transfer(_seq(1), confirmed: true, now: now),
    );
    _throws<StateError>(() => sender.shortCode);
    final receiver = PairingReceiver(p, receiverPrivate, qr);
    _equal(receiver.receive(_ref('transfer'), now: expiry - 1), library);
    _throws<StateError>(() => receiver.receive(_ref('transfer'), now: now));
    final unconfirmed = PairingSender(p, senderPrivate, qr);
    _throws<StateError>(
      () => unconfirmed.transfer(library, confirmed: false, now: now),
    );
    _throws<StateError>(
      () => unconfirmed.transfer(library, confirmed: true, now: now),
    );
    final late = PairingSender(p, senderPrivate, qr);
    _throws<StateError>(
      () => late.transfer(library, confirmed: true, now: expiry),
    );
    _throws<StateError>(
      () => late.transfer(library, confirmed: true, now: now),
    );
  });

  test(
    'failed, expired and cancelled pairing leaves no reusable QR attempt',
    () {
      for (final secret in [qr, _seq(223)]) {
        final receiver = PairingReceiver(pairing(), receiverPrivate, secret);
        final box = secret == qr
            ? _changed(_ref('transfer'))
            : _ref('transfer');
        _throws<AuthenticationException>(() => receiver.receive(box, now: now));
        _throws<StateError>(() => receiver.receive(_ref('transfer'), now: now));
      }
      final expired = PairingReceiver(pairing(), receiverPrivate, qr);
      _throws<StateError>(() => expired.receive(_ref('transfer'), now: expiry));
      _throws<StateError>(() => expired.receive(_ref('transfer'), now: now));
      final cancelled = PairingReceiver(pairing(), receiverPrivate, qr)
        ..dispose();
      _throws<StateError>(() => cancelled.receive(_ref('transfer'), now: now));
    },
  );

  test(
    'pairing binds roles, public keys, expiry, account and key generation',
    () {
      for (final changed in [
        pairing(ctx: SyncKeyContext('other', generation: 7)),
        pairing(ctx: SyncKeyContext('account-α', version: 2, generation: 7)),
        pairing(ctx: SyncKeyContext('account-α', generation: 8)),
        pairing(receiver: 'phone-C'),
        pairing(sender: 'phone-C'),
        pairing(expires: expiry + 1),
        pairing(tx: X25519.publicKeyOf(_seq(191))),
      ]) {
        final receiver = PairingReceiver(changed, receiverPrivate, qr);
        _throws<AuthenticationException>(
          () => receiver.receive(_ref('transfer'), now: now),
        );
      }
      final substituted = pairing(rx: X25519.publicKeyOf(_seq(159)));
      final receiver = PairingReceiver(substituted, _seq(159), qr);
      _throws<AuthenticationException>(
        () => receiver.receive(_ref('transfer'), now: now),
      );
      _throws<ArgumentError>(
        () => pairing().key(senderPrivate, qr, receiving: true),
      );
      _throws<OpenSSLException>(
        () => pairing(
          tx: List.filled(32, 0),
        ).key(receiverPrivate, qr, receiving: true),
      );
    },
  );

  test(
    'recovery written form preserves all 256 bits, aliases and checksum',
    () {
      for (final (name, key) in [
        ('recoveryText', recovery),
        ('zeroText', List.filled(32, 0)),
        ('onesText', List.filled(32, 255)),
      ]) {
        _check(RecoveryKeyText.encode(key) == syncKeyReference[name]);
        _equal(RecoveryKeyText.decode(syncKeyReference[name]!), key);
      }
      _equal(
        RecoveryKeyText.decode(
          syncKeyReference['recoveryText']!
              .toLowerCase()
              .replaceAll('-', ' \n')
              .replaceAll('0', 'o')
              .replaceAll('1', 'l'),
        ),
        recovery,
      );
      _throws<FormatException>(() => RecoveryKeyText.decode('too short'));
      _throws<FormatException>(
        () => RecoveryKeyText.decode('${syncKeyReference['zeroText']}0'),
      );
      // These Unicode characters would otherwise uppercase to allowed ASCII.
      _throws<FormatException>(
        () => RecoveryKeyText.decode(
          syncKeyReference['recoveryText']!.replaceFirst('S', 'ſ'),
        ),
      );
      _throws<FormatException>(
        () => RecoveryKeyText.decode(
          syncKeyReference['recoveryText']!.replaceFirst('1', 'ı'),
        ),
      );
      // Correct checksum, but four nonzero padding bits: not a second spelling.
      _throws<FormatException>(
        () => RecoveryKeyText.decode(syncKeyReference['noncanonicalRecovery']!),
      );
    },
  );

  test(
    'recovery checksum rejects every single substitution and unequal swap',
    () {
      final original = syncKeyReference['recoveryText']!.replaceAll('-', '');
      for (var i = 0; i < original.length; i++) {
        for (final symbol in RecoveryKeyText.alphabet.split('')) {
          if (original[i] == symbol) continue;
          _throws<FormatException>(
            () =>
                RecoveryKeyText.decode(original.replaceRange(i, i + 1, symbol)),
          );
        }
        if (i + 1 < original.length && original[i] != original[i + 1]) {
          _throws<FormatException>(
            () => RecoveryKeyText.decode(
              original.replaceRange(
                i,
                i + 2,
                '${original[i + 1]}${original[i]}',
              ),
            ),
          );
        }
      }
    },
  );

  test('invalid key lengths, versions and counters are not truncated', () {
    _throws<ArgumentError>(() => Ed25519.publicKeyOf(List.filled(31, 0)));
    _throws<ArgumentError>(() => Ed25519.sign(List.filled(64, 0), []));
    _throws<ArgumentError>(() => Ed25519.verify([], [], []));
    _throws<ArgumentError>(() => SyncKeyContext('a', version: 0));
    _throws<RangeError>(() => SyncKeyContext('a', version: 0x100000000));
    _throws<RangeError>(() => SyncCrypto.nonce(-1));
    _throws<ArgumentError>(
      () => SyncEnvelope(context, 'a', List.filled(31, 0)),
    );
    _throws<ArgumentError>(() => SyncCrypto.purposeKey(library, 'snapsh0ts'));
    _check(SyncCrypto.randomKey().length == 32);
  });

  test('HKDF RFC 5869 and every optional parameter combination', () {
    _equal(
      Hkdf.derive(
        ikm: List.filled(22, 11),
        length: 42,
        salt: _hex('000102030405060708090a0b0c'),
        info: _hex('f0f1f2f3f4f5f6f7f8f9'),
      ),
      _hex(
        '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865',
      ),
    );
    for (final (name, salt, info) in [
      ('hkdfEmpty', '', ''),
      ('hkdfSalt', 'salt', ''),
      ('hkdfInfo', '', 'info'),
      ('hkdfBoth', 'salt', 'info'),
    ]) {
      _equal(
        Hkdf.derive(
          ikm: library,
          length: 32,
          salt: utf8.encode(salt),
          info: utf8.encode(info),
        ),
        _ref(name),
      );
    }
  });

  test('fresh envelope writers own salt and counters until finalization', () {
    final a = SyncEnvelopeWriter(context, 'phone-A', library);
    final b = SyncEnvelopeWriter(context, 'phone-A', library);
    _check(base64.encode(a.envelope.salt) != base64.encode(b.envelope.salt));
    final box = a.seal(plain);
    _equal(a.envelope.open(library, box, heldVersion: 1), plain);
    _throws<StateError>(() => a.seal(_changed(plain)));
    b.dispose();
    _throws<StateError>(() => b.seal(plain));
    final snapshotWriter = SyncEnvelopeWriter(
      context,
      'phone-A',
      library,
      cutoff: 420,
      chunkSize: 8,
    );
    final first = snapshotWriter.seal(utf8.encode('abcdefgh'));
    final second = snapshotWriter.seal(utf8.encode('ABCDEFGH'));
    final end = snapshotWriter.seal([], last: true);
    _equal(
      snapshotWriter.envelope.open(library, first, heldVersion: 1),
      utf8.encode('abcdefgh'),
    );
    _equal(
      snapshotWriter.envelope.open(library, second, heldVersion: 1, counter: 1),
      utf8.encode('ABCDEFGH'),
    );
    _equal(
      snapshotWriter.envelope.open(
        library,
        end,
        heldVersion: 1,
        counter: 2,
        last: true,
      ),
      [],
    );
    _throws<AuthenticationException>(
      () => snapshotWriter.envelope.open(library, second, heldVersion: 1),
    );
    _throws<StateError>(() => snapshotWriter.seal([], last: true));
  });

  test(
    'identities reject lossy Unicode without normalizing valid scalar text',
    () {
      for (final bad in ['\ud800', '\udfff']) {
        _throws<ArgumentError>(() => SyncKeyContext(bad));
        _throws<ArgumentError>(() => SyncEnvelope(context, bad, _seq(64)));
        _throws<ArgumentError>(
          () => SyncCrypto.enrollmentProof(
            library,
            context,
            bad,
            'session-42',
            _seq(160),
          ),
        );
        _throws<ArgumentError>(
          () => SyncCrypto.enrollmentProof(
            library,
            context,
            'phone-A',
            bad,
            _seq(160),
          ),
        );
        _throws<ArgumentError>(() => pairing(receiver: bad));
        _throws<ArgumentError>(() => pairing(sender: bad));
      }
      for (final identity in ['\uFEFFid', 'id\uFEFF']) {
        final marked = SyncCrypto.enrollmentMessage(
          SyncKeyContext(identity),
          'phone-A',
          'session-42',
          _seq(160),
        );
        final unmarked = SyncCrypto.enrollmentMessage(
          SyncKeyContext('id'),
          'phone-A',
          'session-42',
          _seq(160),
        );
        _check(base64.encode(marked) != base64.encode(unmarked));
      }
      final scalar = SyncKeyContext('account-😀', generation: 7);
      final message = SyncCrypto.enrollmentMessage(
        scalar,
        'phone-A',
        'session-42',
        _seq(160),
      );
      _check(
        Ed25519.verify(
          public,
          message,
          SyncCrypto.enrollmentProof(
            library,
            scalar,
            'phone-A',
            'session-42',
            _seq(160),
          ),
        ),
      );
      final replacement = SyncCrypto.enrollmentMessage(
        SyncKeyContext('account-�', generation: 7),
        'phone-A',
        'session-42',
        _seq(160),
      );
      _check(base64.encode(message) != base64.encode(replacement));
    },
  );

  test('impossible ciphertext sizes fail before cryptographic key admission', () {
    // Empty keys intentionally distinguish early size rejection from HKDF/AEAD.
    for (final length in [0, 15, 47, 49, 4096]) {
      _throws<AuthenticationException>(
        () => SyncCrypto.unlock(List.filled(length, 0), [], context, public),
      );
      final receiver = PairingReceiver(pairing(), receiverPrivate, qr);
      _throws<AuthenticationException>(
        () => receiver.receive(List.filled(length, 0), now: now),
      );
      _throws<StateError>(() => receiver.receive(_ref('transfer'), now: now));
    }
    for (final length in [0, 15, 23, 25, 4096]) {
      _throws<AuthenticationException>(
        () => snapshot().open([], List.filled(length, 0), heldVersion: 1),
      );
    }
    for (final length in [0, 15, 25, 4096]) {
      _throws<AuthenticationException>(
        () => snapshot().open(
          [],
          List.filled(length, 0),
          heldVersion: 1,
          last: true,
        ),
      );
    }
  });
}

Uint8List _seq(int start) =>
    Uint8List.fromList(List.generate(32, (i) => start + i));
Uint8List _hex(String value) => Uint8List.fromList([
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
]);
Uint8List _ref(String name) => _hex(syncKeyReference[name]!);
Uint8List _changed(List<int> value) => Uint8List.fromList(value)..[0] ^= 1;
void _equal(List<int> actual, List<int> expected) => _check(
  actual.length == expected.length &&
      actual.indexed.every((e) => e.$2 == expected[e.$1]),
);
void _check(bool condition) {
  if (!condition) throw StateError('Sync key vector mismatch');
}

void _throws<T>(void Function() action) {
  try {
    action();
  } catch (error) {
    if (error is T) return;
    rethrow;
  }
  throw StateError('Expected $T');
}
