/// RFD 11 relay HTTP client. Not wired to the reader or its database.
///
/// Credentials and keys are supplied by the caller, which owns secure storage.
/// Requests never retry implicitly: an interrupted write may have committed.
/// Keep its request identity and ciphertext until its outcome is known.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'crypto.dart';
import 'relay_protocol.dart';

export 'relay_protocol.dart';

/// A sign-in authenticates an account, not a device enrollment.
final class RelaySession {
  final String id;
  final String accountId;
  final String token;
  final int expiresInSeconds;

  const RelaySession({
    required this.id,
    required this.accountId,
    required this.token,
    required this.expiresInSeconds,
  });

  @override
  String toString() => 'RelaySession';
}

enum RelayFailure {
  unauthorized,
  forbidden,
  conflict,
  tooLarge,
  quota,
  rateLimited,
  unavailable,
  network,
  timeout,
  invalidResponse,
  gap,
  rejected,
}

/// No URLs, response bodies, tokens or plaintext enter error descriptions.
final class RelayException implements Exception {
  final RelayFailure failure;
  final int? statusCode;
  final String? code;

  const RelayException(this.failure, {this.statusCode, this.code});

  @override
  String toString() => 'RelayException: ${failure.name}';
}

final class RelayClient {
  final Uri _origin;
  final HttpClient _http = HttpClient();
  final Duration timeout;
  final DateTime Function() _now;
  bool _closed = false;

  /// Last observed difference between relay time and this device's clock.
  /// A warning is advisory only; it never changes operation stamps or sync.
  Duration? clockOffset;
  bool get clockNeedsCorrection =>
      clockOffset != null && clockOffset!.abs() >= const Duration(minutes: 5);

  /// Cleartext is allowed only on literal loopback addresses for fake relays.
  /// There is no production relay URL or credential embedded in this client.
  RelayClient(
    Uri origin, {
    this.timeout = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _origin = origin,
       _now = now ?? DateTime.now {
    if (!origin.hasAuthority ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/') ||
        (origin.scheme != 'https' &&
            !(origin.scheme == 'http' &&
                const ['127.0.0.1', '::1'].contains(origin.host)))) {
      throw ArgumentError('Relay must be an HTTPS origin');
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError('Positive timeout required');
    }
    _http.connectionTimeout = timeout;
  }

  Future<void> requestCode(String email) async {
    await _request('POST', '/v1/sign-in/request', 202, body: {'email': email});
  }

  Future<RelaySession> verifyCode(String email, String code) async {
    final json = await _request(
      'POST',
      '/v1/sign-in/verify',
      200,
      body: {'email': email, 'code': code},
    );
    return _decode(() {
      final session = _object(json['session']);
      return RelaySession(
        id: _identity(session, 'id'),
        accountId: _identity(session, 'account_id'),
        token: _text(json, 'token'),
        expiresInSeconds: _integer(json, 'expires_in_seconds', minimum: 1),
      );
    });
  }

  Future<void> checkSession(RelaySession session) async {
    final json = await _request('GET', '/v1/session', 200, session: session);
    _decode(() {
      if (_identity(json, 'id') != session.id ||
          _identity(json, 'account_id') != session.accountId) {
        throw const FormatException();
      }
    });
  }

  /// Ends the remote session only. Local key removal/outbox retention belong
  /// to the future application controller, including when the relay is offline.
  Future<void> revokeSession(RelaySession session) async {
    await _request('DELETE', '/v1/session', 204, session: session);
  }

  Future<RelayKeyState> keyState(RelaySession session) async {
    final json = await _request(
      'GET',
      '/v1/account/key',
      200,
      session: session,
    );
    return _decode(() => _keyState(session, json));
  }

  RelayKeyState _keyState(RelaySession session, Map<String, dynamic> json) {
    final setUp = json['set_up'];
    if (setUp is! bool) throw const FormatException();
    final publicKey = setUp
        ? _binary(json, 'enrollment_public_key', length: 32)
        : null;
    final lockedCopy = setUp ? _binary(json, 'locked_copy', length: 48) : null;
    if (!setUp &&
        (json['enrollment_public_key'] != null ||
            json['locked_copy'] != null)) {
      throw const FormatException();
    }
    return RelayKeyState(
      _context(session, json),
      publicKey,
      lockedCopy,
      _optionalIdentity(json, 'enrolled_device'),
    );
  }

  SyncKeyContext _context(RelaySession session, Map<String, dynamic> json) =>
      SyncKeyContext(
        session.accountId,
        version: _integer(json, 'key_version', minimum: 1),
        generation: _integer(json, 'log_generation', minimum: 1),
      );

  Future<RelayChallenge> challenge(RelaySession session, String device) async {
    _device(device);
    final json = await _request(
      'POST',
      '/v1/enrollment/challenge',
      200,
      session: session,
      body: {'device': device},
    );
    return _decode(
      () => RelayChallenge(
        _context(session, json),
        device,
        _binary(json, 'challenge', length: 32),
        _integer(json, 'expires_at'),
      ),
    );
  }

  /// The caller retains the locked copy for resolving a lost setup answer via
  /// [keyState]. A 409 is not permission to create another key or import data.
  /// Reconciliation confirms enrollment, not the name: read [devices] to see
  /// which name committed. A retry never overwrites an earlier setup's name.
  Future<RelayKeyState> setup(
    RelaySession session,
    RelayChallenge challenge,
    List<int> libraryKey,
    List<int> lockedCopy, {
    required bool recoveryKeySaved,
    String? name,
  }) async {
    if (!recoveryKeySaved) {
      throw StateError('Save the recovery key before setup');
    }
    _challenge(session, challenge);
    if (lockedCopy.length != 48) throw ArgumentError('Invalid locked copy');
    final publicKey = base64Encode(SyncCrypto.enrollmentPublicKey(libraryKey));
    final encodedCopy = base64Encode(lockedCopy);
    final encryptedName = name == null
        ? null
        : base64Encode(
            SyncCrypto.sealDeviceName(
              challenge.context,
              challenge.device,
              libraryKey,
              name,
            ),
          );
    return _resolveKeyWrite(
      session,
      () => _request(
        'POST',
        '/v1/setup',
        201,
        session: session,
        body: {
          'device': challenge.device,
          'challenge': base64Encode(challenge.bytes),
          'enrollment_public_key': publicKey,
          'locked_copy': encodedCopy,
          'name': ?encryptedName,
          'proof': base64Encode(
            SyncCrypto.enrollmentProof(
              libraryKey,
              challenge.context,
              challenge.device,
              session.id,
              challenge.bytes,
            ),
          ),
        },
      ),
      (state) => _enrolledAs(state, challenge, publicKey),
      {'already_set_up'},
    );
  }

  Future<RelayKeyState> enroll(
    RelaySession session,
    RelayChallenge challenge,
    List<int> libraryKey, {
    String? name,
  }) async {
    _challenge(session, challenge);
    final publicKey = base64Encode(SyncCrypto.enrollmentPublicKey(libraryKey));
    final encryptedName = name == null
        ? null
        : base64Encode(
            SyncCrypto.sealDeviceName(
              challenge.context,
              challenge.device,
              libraryKey,
              name,
            ),
          );
    return _resolveKeyWrite(
      session,
      () => _request(
        'POST',
        '/v1/enrollment',
        200,
        session: session,
        body: {
          'device': challenge.device,
          'challenge': base64Encode(challenge.bytes),
          'name': ?encryptedName,
          'proof': base64Encode(
            SyncCrypto.enrollmentProof(
              libraryKey,
              challenge.context,
              challenge.device,
              session.id,
              challenge.bytes,
            ),
          ),
        },
      ),
      (state) => _enrolledAs(state, challenge, publicKey),
      {'invalid_proof'},
      reconciled: encryptedName == null
          ? null
          : () async => (await devices(session)).any(
              (device) =>
                  device.id == challenge.device &&
                  device.encryptedName != null &&
                  base64Encode(device.encryptedName!) == encryptedName,
            ),
    );
  }

  bool _enrolledAs(
    RelayKeyState state,
    RelayChallenge challenge,
    String publicKey,
  ) =>
      state.enrolledDevice == challenge.device &&
      state.context.version == challenge.context.version &&
      state.context.generation == challenge.context.generation &&
      state.publicKey != null &&
      base64Encode(state.publicKey!) == publicKey;

  Future<RelayKeyState> _resolveKeyWrite(
    RelaySession session,
    Future<Map<String, dynamic>> Function() write,
    bool Function(RelayKeyState) succeeded,
    Set<String> conflicts, {
    Future<bool> Function()? reconciled,
  }) async {
    // Execute the write exactly once. Only a read can resolve a lost answer.
    try {
      final json = await write();
      final state = _decode(() => _keyState(session, json));
      if (!succeeded(state)) {
        throw const RelayException(RelayFailure.invalidResponse);
      }
      return state;
    } on RelayException catch (error) {
      if (conflicts.contains(error.code) ||
          const {
            RelayFailure.network,
            RelayFailure.timeout,
            RelayFailure.unavailable,
            RelayFailure.invalidResponse,
          }.contains(error.failure)) {
        final current = await keyState(session);
        if (succeeded(current) && (reconciled == null || await reconciled())) {
          return current;
        }
      }
      rethrow;
    }
  }

  void _challenge(RelaySession session, RelayChallenge challenge) {
    if (challenge.context.account != session.accountId) {
      throw ArgumentError('Wrong account');
    }
    // Expiry is enforced by the relay, not this device's potentially wrong clock.
  }

  Future<RelayKeyState> replaceLockedCopy(
    RelaySession session,
    List<int> previous,
    List<int> lockedCopy, {
    required bool recoveryKeySaved,
  }) async {
    if (!recoveryKeySaved) {
      throw StateError('Save the recovery key before replacing it');
    }
    if (previous.length != 48 || lockedCopy.length != 48) {
      throw ArgumentError('Invalid locked copy');
    }
    final encodedPrevious = base64Encode(previous);
    final encodedCopy = base64Encode(lockedCopy);
    return _resolveKeyWrite(
      session,
      () => _request(
        'PUT',
        '/v1/account/locked-copy',
        200,
        session: session,
        body: {'previous': encodedPrevious, 'locked_copy': encodedCopy},
      ),
      (state) =>
          state.lockedCopy != null &&
          base64Encode(state.lockedCopy!) == encodedCopy,
      {'locked_copy_changed'},
    );
  }

  Future<RelayAppend> append(RelaySession session, RelayBatch batch) async {
    if (batch.envelope.context.account != session.accountId) {
      throw ArgumentError('Wrong account');
    }
    // The relay cannot inspect authenticated headers. Check this session's
    // enrollment before sending ciphertext that could poison the shared log.
    final state = await keyState(session);
    if (state.enrolledDevice == null) {
      throw const RelayException(RelayFailure.forbidden, code: 'not_enrolled');
    }
    if (state.enrolledDevice != batch.envelope.device) {
      throw const RelayException(RelayFailure.forbidden, code: 'wrong_device');
    }
    final json = await _request(
      'POST',
      '/v1/batches',
      201,
      alsoExpected: 200,
      session: session,
      body: {
        'batch': batch.id,
        'key_version': batch.envelope.context.version,
        'log_generation': batch.envelope.context.generation,
        'header': base64Encode(batch.header),
        'box': base64Encode(batch.box),
      },
    );
    return _decode(
      () => RelayAppend(
        _integer(json, 'seq', minimum: 1),
        _integer(json, 'received_at'),
      ),
    );
  }

  /// Authenticates every batch before returning any of the page. The caller
  /// advances its durable cursor only with successful transactional apply.
  Future<RelayPage> catchUp(
    RelaySession session,
    SyncKeyContext context,
    List<int> libraryKey, {
    required int after,
  }) async {
    if (after < 0 || context.account != session.accountId) {
      throw ArgumentError('Invalid cursor/account');
    }
    final json = await _request(
      'GET',
      '/v1/batches?after=$after',
      200,
      session: session,
      // Base64 plus per-batch JSON metadata can exceed twice the decoded page
      // budget when a page contains many small batches.
      responseLimit: 16000000,
    );
    return _decode(() {
      if (_integer(json, 'log_generation', minimum: 1) != context.generation) {
        throw const RelayException(RelayFailure.gap);
      }
      final end = _integer(json, 'end');
      if (end < after) throw const RelayException(RelayFailure.gap);
      final entries = json['batches'];
      if (entries is! List) throw const FormatException();
      final received = <RelayReceivedBatch>[];
      var sequence = after;
      final ids = <String>{};
      for (final entry in entries) {
        final item = _object(entry);
        final seq = _integer(item, 'seq', minimum: 1);
        if (seq != sequence + 1 || seq > end) {
          throw const RelayException(RelayFailure.gap);
        }
        final version = _integer(item, 'key_version', minimum: 1);
        if (version != context.version) throw const UnknownSyncKeyVersion();
        final batch = RelayBatch.restore(
          _identity(item, 'batch'),
          _binary(item, 'header', maximum: 1024),
          _binary(item, 'box', maximum: relayBatchByteLimit),
        );
        final header = batch.envelope;
        if (header.context.account != context.account ||
            header.context.version != context.version ||
            header.context.generation != context.generation ||
            header.device != _identity(item, 'device') ||
            !ids.add(batch.id)) {
          throw const FormatException();
        }
        _integer(item, 'received_at');
        received.add(
          RelayReceivedBatch(
            seq,
            batch,
            header.open(libraryKey, batch.box, heldVersion: context.version),
          ),
        );
        sequence = seq;
      }
      if (entries.isEmpty && after < end) {
        throw const RelayException(RelayFailure.gap);
      }
      return RelayPage(received, after, end);
    });
  }

  Future<List<RelayDevice>> devices(RelaySession session) async {
    final json = await _request(
      'GET',
      '/v1/devices',
      200,
      session: session,
      // Padded names add 684 base64 bytes per row. Keep a bounded list budget
      // separate from the 64 KiB budget for small control responses.
      responseLimit: 4000000,
    );
    return _decode(() {
      final list = json['devices'];
      if (list is! List) throw const FormatException();
      return List.unmodifiable(
        list.map((value) {
          final item = _object(value);
          final current = item['current'];
          if (current is! bool) throw const FormatException();
          return RelayDevice(
            _identity(item, 'device'),
            _identity(item, 'enrollment'),
            _integer(item, 'enrolled_at'),
            _integer(item, 'last_seen_at'),
            current,
            encryptedName: _nameBytes(item),
          );
        }),
      );
    });
  }

  /// Any enrolled device may rename a listed target. Bind the target, not this
  /// session's own device. A lost answer is ambiguous; read [devices] rather
  /// than implicitly retrying over a concurrent rename.
  Future<void> renameDevice(
    RelaySession session,
    SyncKeyContext context,
    List<int> libraryKey,
    String device,
    String name,
  ) async {
    _device(device);
    if (context.account != session.accountId) {
      throw ArgumentError('Wrong account');
    }
    final encrypted = SyncCrypto.sealDeviceName(
      context,
      device,
      libraryKey,
      name,
    );
    await _request(
      'PUT',
      '/v1/devices/$device/name',
      204,
      session: session,
      body: {'name': base64Encode(encrypted)},
    );
  }

  /// Remote removal only; intentionally does not decide what happens to edits
  /// authored after Stop syncing. Local secure-storage cleanup is caller-owned.
  Future<void> removeDevice(RelaySession session, RelayDevice device) async {
    _device(device.id);
    _device(device.enrollment);
    try {
      await _request(
        'DELETE',
        '/v1/devices/${device.id}?enrollment=${device.enrollment}',
        204,
        session: session,
      );
    } on RelayException catch (error) {
      if (!(device.current &&
          error.failure == RelayFailure.unauthorized &&
          error.code == 'unauthorized')) {
        rethrow;
      }
    }
  }

  Future<RelayPairingCreated> createPairing(
    RelaySession session,
    String device,
    List<int> publicKey,
  ) async {
    _device(device);
    if (publicKey.length != 32) throw ArgumentError('Invalid X25519 key');
    final json = await _request(
      'POST',
      '/v1/pairings',
      201,
      session: session,
      body: {'device': device, 'public_key': base64Encode(publicKey)},
    );
    return _decode(
      () => RelayPairingCreated(
        _identity(json, 'pairing'),
        _integer(json, 'expires_at'),
      ),
    );
  }

  Future<RelayPairing> pairing(RelaySession session, String id) async {
    final json = await _request(
      'GET',
      '/v1/pairings/${Uri.encodeComponent(id)}',
      200,
      session: session,
    );
    return _decode(() => _pairing(session, json));
  }

  Future<RelayPairing> offerPairing(
    RelaySession session,
    String id,
    List<int> publicKey,
  ) async {
    if (publicKey.length != 32) throw ArgumentError('Invalid X25519 key');
    final json = await _request(
      'POST',
      '/v1/pairings/${Uri.encodeComponent(id)}/offer',
      200,
      session: session,
      body: {'public_key': base64Encode(publicKey)},
    );
    return _decode(() => _pairing(session, json));
  }

  Future<void> sendPairingKey(
    RelaySession session,
    String id,
    List<int> sealedKey, {
    required bool shortCodeConfirmed,
  }) async {
    if (!shortCodeConfirmed) {
      throw StateError('Confirm the short code before sending the key');
    }
    if (sealedKey.length != 48) throw ArgumentError('Invalid sealed key');
    await _request(
      'POST',
      '/v1/pairings/${Uri.encodeComponent(id)}/key',
      204,
      session: session,
      body: {'sealed_key': base64Encode(sealedKey)},
    );
  }

  RelayPairing _pairing(RelaySession session, Map<String, dynamic> json) {
    final sender = _optionalIdentity(json, 'sender_device');
    final publicKey = sender == null
        ? null
        : _binary(json, 'sender_public_key', length: 32);
    if (sender == null && json['sender_public_key'] != null) {
      throw const FormatException();
    }
    return RelayPairing(
      _identity(json, 'receiver_device'),
      _binary(json, 'receiver_public_key', length: 32),
      sender,
      publicKey,
      _context(session, json),
      _integer(json, 'expires_at'),
      json['sealed_key'] == null
          ? null
          : _binary(json, 'sealed_key', length: 48),
    );
  }

  void close() {
    _closed = true;
    _http.close(force: true);
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path,
    int expected, {
    RelaySession? session,
    Map<String, dynamic>? body,
    int responseLimit = 65536,
    int? alsoExpected,
  }) async {
    if (_closed) throw StateError('Relay client closed');
    HttpClientRequest? request;
    StreamIterator<List<int>>? responseBody;
    var expired = false;
    // One deadline covers connect, headers and the complete bounded body.
    Future<Map<String, dynamic>> run() async {
      final outgoing = await _http.openUrl(method, _origin.resolve(path));
      request = outgoing;
      if (_closed || expired) {
        outgoing.abort();
        throw const RelayException(RelayFailure.network);
      }
      outgoing.followRedirects = false;
      outgoing.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (session != null) {
        outgoing.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${session.token}',
        );
      }
      if (body != null) {
        outgoing.headers.contentType = ContentType.json;
        outgoing.add(utf8.encode(jsonEncode(body)));
      }
      final incoming = await outgoing.close();
      final iterator = StreamIterator<List<int>>(incoming);
      responseBody = iterator;
      if (_closed || expired) {
        await iterator.cancel();
        throw const RelayException(RelayFailure.network);
      }
      final date = incoming.headers.value(HttpHeaders.dateHeader);
      if (date != null) {
        try {
          clockOffset = HttpDate.parse(date).difference(_now().toUtc());
        } on HttpException {
          // An absent/broken clock hint must not prevent local work or sync.
        }
      }
      final success =
          incoming.statusCode == expected ||
          incoming.statusCode == alsoExpected;
      final limit = success ? responseLimit : 4096;
      final bytes = BytesBuilder(copy: false);
      try {
        while (await iterator.moveNext()) {
          final chunk = iterator.current;
          if (bytes.length + chunk.length > limit) {
            throw const RelayException(RelayFailure.invalidResponse);
          }
          bytes.add(chunk);
        }
      } finally {
        await iterator.cancel();
      }
      if (!success) {
        String? code;
        try {
          final error = _object(jsonDecode(utf8.decode(bytes.takeBytes())));
          final candidate = error['error'];
          // Only fixed protocol codes are safe to surface; never echo a body.
          if (const {
            'invalid_request',
            'unauthorized',
            'invalid_proof',
            'not_enrolled',
            'wrong_device',
            'removed_device',
            'not_found',
            'not_set_up',
            'already_set_up',
            'already_enrolled',
            'stale_key',
            'locked_copy_changed',
            'pairing_used',
            'batch_reused',
            'cursor_ahead',
            'batch_too_large',
            'body_too_large',
            'quota_exceeded',
            'temporarily_unavailable',
          }.contains(candidate)) {
            code = candidate as String;
          }
        } on FormatException {
          /* Status remains actionable without a body. */
        }
        throw RelayException(
          switch (incoming.statusCode) {
            401 => RelayFailure.unauthorized,
            403 => RelayFailure.forbidden,
            409 => RelayFailure.conflict,
            413 => RelayFailure.tooLarge,
            429 => RelayFailure.rateLimited,
            507 => RelayFailure.quota,
            >= 500 => RelayFailure.unavailable,
            _ => RelayFailure.rejected,
          },
          statusCode: incoming.statusCode,
          code: code,
        );
      }
      if (expected == 202 || expected == 204) return {};
      return _decode(() => _object(jsonDecode(utf8.decode(bytes.takeBytes()))));
    }

    try {
      return await run().timeout(
        timeout,
        onTimeout: () async {
          expired = true;
          request?.abort();
          await responseBody?.cancel();
          throw const RelayException(RelayFailure.timeout);
        },
      );
    } on RelayException {
      rethrow;
    } on IOException {
      throw const RelayException(RelayFailure.network);
    } on FormatException {
      throw const RelayException(RelayFailure.invalidResponse);
    }
  }
}

T _decode<T>(T Function() body) {
  try {
    return body();
  } on FormatException {
    throw const RelayException(RelayFailure.invalidResponse);
  } on TypeError {
    throw const RelayException(RelayFailure.invalidResponse);
  } on ArgumentError {
    throw const RelayException(RelayFailure.invalidResponse);
  }
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map<String, dynamic>) throw const FormatException();
  return value;
}

String _text(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! String || value.isEmpty) throw const FormatException();
  return value;
}

int _integer(Map<String, dynamic> json, String field, {int minimum = 0}) {
  final value = json[field];
  if (value is! int || value < minimum) throw const FormatException();
  return value;
}

final _identityPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

String _identity(Map<String, dynamic> json, String field) {
  final value = _text(json, field);
  if (!_identityPattern.hasMatch(value)) throw const FormatException();
  return value;
}

String? _optionalIdentity(Map<String, dynamic> json, String field) =>
    json[field] == null ? null : _identity(json, field);

Uint8List? _nameBytes(Map<String, dynamic> json) {
  if (json['name'] == null) return null;
  try {
    return _binary(json, 'name', maximum: 512);
  } on FormatException {
    // An invalid encrypted name must not suppress a device or block sync.
    return null;
  }
}

Uint8List _binary(
  Map<String, dynamic> json,
  String field, {
  int? length,
  int maximum = 1024,
}) {
  final text = _text(json, field);
  final bytes = base64Decode(text);
  if (base64Encode(bytes) != text ||
      bytes.length > maximum ||
      (length != null && bytes.length != length)) {
    throw const FormatException();
  }
  return bytes;
}

void _device(String device) {
  if (!_identityPattern.hasMatch(device)) {
    throw ArgumentError('Invalid device ID');
  }
}
