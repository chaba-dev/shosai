/// Draft RFD 11 M0 key format, NOT FROZEN. No reader, database or relay calls.
/// https://chaba-rfds.pages.dev/rfd/0011/
///
/// Proposed encoding: fields are u32 byte length + bytes; text is UTF-8, no
/// normalization. Integers are unsigned big-endian (u32 versions/chunk sizes,
/// u64 generations/cutoffs/times/counters, restricted to Dart's positive int).
/// Every transcript starts with a length-prefixed `shosai-sync/v1/<purpose>`.
/// HKDF is SHA-256, 32 output bytes; omitted salt means RFC 5869's zero salt.
/// AEAD boxes are ciphertext followed by a 16-byte GCM tag. No log sequence
/// enters a batch header: the relay assigns it AFTER encryption.
///
/// Fresh 32-byte salts MUST be generated for every new envelope, including on
/// restored devices. Fixed inputs below are only for reproducible M0 vectors.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:openssl3/evp.dart';

import 'ed25519.dart';

/// The readable, authenticated identity common to all envelopes and proofs.
final class SyncKeyContext {
  final String account;
  final int version;
  final int generation;

  SyncKeyContext(this.account, {this.version = 1, this.generation = 1}) {
    if (account.isEmpty) throw ArgumentError('Empty account');
    _u32(version);
    if (version == 0) throw ArgumentError('Key versions start at 1');
    _u64(generation);
  }

  List<List<int>> get _fields => [
    utf8.encode(account),
    _u32(version),
    _u64(generation),
  ];
}

/// Key-only proposals; callers own secure storage and one-use relay challenges.
abstract final class SyncCrypto {
  static Uint8List randomKey() => Random.privateBytes(32);

  static Uint8List purposeKey(List<int> libraryKey, String purpose) {
    _key(libraryKey);
    if (!const ['records', 'snapshots', 'enrollment'].contains(purpose)) {
      throw ArgumentError('Unknown key purpose');
    }
    return _derive(libraryKey, _frame('key/$purpose', []));
  }

  static Uint8List enrollmentPublicKey(List<int> libraryKey) =>
      Ed25519.publicKeyOf(purposeKey(libraryKey, 'enrollment'));

  /// Challenge is 32 fresh relay-random bytes, issued for exactly this session,
  /// context and device. The relay must consume it atomically on enrollment;
  /// signature validity alone does NOT provide expiry or replay protection.
  static Uint8List enrollmentMessage(
    SyncKeyContext context,
    String device,
    String session,
    List<int> challenge,
  ) {
    _key(challenge);
    if (device.isEmpty || session.isEmpty) {
      throw ArgumentError('Empty enrollment identity');
    }
    return _frame('enrollment', [
      ...context._fields,
      utf8.encode(device),
      utf8.encode(session),
      challenge,
    ]);
  }

  static Uint8List enrollmentProof(List<int> libraryKey, List<int> message) =>
      Ed25519.sign(purposeKey(libraryKey, 'enrollment'), message);

  /// Recovery key is used for ONE locked copy. The public enrollment key is
  /// bound into its AAD; after opening, compare the derived public key too.
  static Uint8List lock(
    List<int> libraryKey,
    List<int> recoveryKey,
    SyncKeyContext context,
  ) {
    _key(libraryKey);
    return _recoveryCipher(recoveryKey)
        .seal(
          nonce(0),
          libraryKey,
          aad: _lockedHeader(context, enrollmentPublicKey(libraryKey)),
        )
        .combined;
  }

  static Uint8List unlock(
    List<int> box,
    List<int> recoveryKey,
    SyncKeyContext context,
    List<int> publicKey,
  ) {
    _key(publicKey);
    final libraryKey = _recoveryCipher(recoveryKey).open(
      nonce(0),
      SealedBox.fromCombined(box),
      aad: _lockedHeader(context, publicKey),
    );
    _key(libraryKey);
    if (!_samePublic(enrollmentPublicKey(libraryKey), publicKey)) {
      throw const AuthenticationException();
    }
    return libraryKey;
  }

  static Uint8List _lockedHeader(SyncKeyContext context, List<int> publicKey) =>
      _frame('locked-copy', [...context._fields, publicKey]);

  static Aead _recoveryCipher(List<int> recoveryKey) {
    _key(recoveryKey);
    return Aead.aes256Gcm(_derive(recoveryKey, _frame('key/recovery', [])));
  }

  /// 96-bit nonce: u32 last-chunk flag (0 or 1) || u64 counter. Batch is
  /// counter 0, not last; snapshot indices start at 0, final chunk uses 1.
  static Uint8List nonce(int counter, {bool last = false}) =>
      Uint8List.fromList([..._u32(last ? 1 : 0), ..._u64(counter)]);
}

/// One fresh salt identifies one batch or snapshot. Not a transport parser.
/// Snapshot consumers must require contiguous indices and exactly one final
/// mark before installing anything; authenticating individual chunks is not
/// proof that a snapshot is complete.
final class SyncEnvelope {
  final SyncKeyContext context;
  final String device;
  final Uint8List salt;
  final int? cutoff;
  final int? chunkSize;

  SyncEnvelope(
    this.context,
    this.device,
    List<int> salt, {
    this.cutoff,
    this.chunkSize,
  }) : salt = Uint8List.fromList(salt).asUnmodifiableView() {
    _key(salt);
    if (device.isEmpty) throw ArgumentError('Empty device');
    if ((cutoff == null) != (chunkSize == null)) {
      throw ArgumentError('Incomplete snapshot header');
    }
    if (cutoff != null) {
      _u64(cutoff!);
      _u32(chunkSize!);
      if (chunkSize == 0) throw ArgumentError('Empty chunk size');
    }
  }

  bool get isSnapshot => cutoff != null;
  String get _kind => isSnapshot ? 'snapshot' : 'batch';
  Uint8List get header => _frame(_kind, [
    ...context._fields,
    utf8.encode(device),
    salt,
    if (isSnapshot) ...[_u64(cutoff!), _u32(chunkSize!)],
  ]);

  Uint8List key(List<int> libraryKey) => _derive(
    SyncCrypto.purposeKey(libraryKey, isSnapshot ? 'snapshots' : 'records'),
    _frame('key/$_kind', []),
    salt: salt,
  );

  Uint8List seal(
    List<int> libraryKey,
    List<int> plaintext, {
    int counter = 0,
    bool last = false,
  }) {
    _chunk(counter, last);
    if (isSnapshot &&
        (plaintext.length > chunkSize! ||
            (!last && plaintext.length != chunkSize))) {
      throw ArgumentError('Invalid snapshot chunk size');
    }
    return Aead.aes256Gcm(key(libraryKey))
        .seal(SyncCrypto.nonce(counter, last: last), plaintext, aad: header)
        .combined;
  }

  /// Unknown versions stop before decryption. The future sync controller must
  /// preserve the batch/outbox/cursor and ask to be added again on this error.
  Uint8List open(
    List<int> libraryKey,
    List<int> box, {
    required int heldVersion,
    int counter = 0,
    bool last = false,
  }) {
    if (context.version != heldVersion) throw const UnknownSyncKeyVersion();
    _chunk(counter, last);
    final plain = Aead.aes256Gcm(key(libraryKey)).open(
      SyncCrypto.nonce(counter, last: last),
      SealedBox.fromCombined(box),
      aad: header,
    );
    if (isSnapshot &&
        (plain.length > chunkSize! || (!last && plain.length != chunkSize))) {
      throw const AuthenticationException();
    }
    return plain;
  }

  void _chunk(int counter, bool last) {
    _u64(counter);
    if (!isSnapshot && (counter != 0 || last)) {
      throw ArgumentError('Batch has one message');
    }
  }
}

final class UnknownSyncKeyVersion implements Exception {
  const UnknownSyncKeyVersion();
  @override
  String toString() => 'Unknown sync key version: add this device again';
}

/// Proposed pairing transcript. QR carries receiver public key + 32-byte secret;
/// only public transcript fields travel through the relay. Roles are ordered
/// receiver then sender. Expiry is Unix milliseconds, proposed lifetime 5 min.
final class PairingTranscript {
  final SyncKeyContext context;
  final String receiver;
  final String sender;
  final Uint8List receiverPublic;
  final Uint8List senderPublic;
  final int expiresAt;

  PairingTranscript(
    this.context,
    this.receiver,
    this.sender,
    List<int> receiverPublic,
    List<int> senderPublic,
    this.expiresAt,
  ) : receiverPublic = Uint8List.fromList(receiverPublic).asUnmodifiableView(),
      senderPublic = Uint8List.fromList(senderPublic).asUnmodifiableView() {
    _key(receiverPublic);
    _key(senderPublic);
    _u64(expiresAt);
    if (receiver.isEmpty || sender.isEmpty || receiver == sender) {
      throw ArgumentError('Invalid pairing devices');
    }
  }

  Uint8List get bytes => _frame('pairing', [
    ...context._fields,
    utf8.encode(receiver),
    utf8.encode(sender),
    receiverPublic,
    senderPublic,
    _u64(expiresAt),
  ]);

  Uint8List key(
    List<int> privateKey,
    List<int> qrSecret, {
    required bool receiving,
  }) {
    _key(privateKey);
    _key(qrSecret);
    final own = receiving ? receiverPublic : senderPublic;
    if (!_samePublic(X25519.publicKeyOf(privateKey), own)) {
      throw ArgumentError('Wrong pairing role');
    }
    final agreement = X25519.agree(
      privateKey,
      receiving ? senderPublic : receiverPublic,
    );
    return _derive(agreement, bytes, salt: qrSecret);
  }

  /// Eight decimal digits (~26.6 bits), grouped 4–4. Derive 32 bits and
  /// reject the small biased tail rather than using a biased modulo mapping.
  static String shortCode(List<int> pairingKey) {
    _key(pairingKey);
    for (var attempt = 0; ; attempt++) {
      final bytes = _derive(
        pairingKey,
        _frame('pairing-code', [_u32(attempt)]),
      );
      final value = ByteData.sublistView(bytes).getUint32(0);
      if (value >= 4200000000) continue;
      final code = (value % 100000000).toString().padLeft(8, '0');
      return '${code.substring(0, 4)}-${code.substring(4)}';
    }
  }

  Uint8List transfer(
    List<int> libraryKey,
    List<int> senderPrivate,
    List<int> qrSecret, {
    required bool confirmed,
    required int now,
  }) {
    _key(libraryKey);
    if (!confirmed || now >= expiresAt) {
      throw StateError('Pairing not confirmed or expired');
    }
    return Aead.aes256Gcm(
      key(senderPrivate, qrSecret, receiving: false),
    ).seal(SyncCrypto.nonce(0), libraryKey, aad: bytes).combined;
  }
}

/// One in-memory QR attempt. Not persisted/restored. Discard on cancellation,
/// failure or process death. No key is retained here, even after success.
final class PairingReceiver {
  Uint8List? _private;
  Uint8List? _secret;
  final PairingTranscript transcript;
  PairingReceiver(this.transcript, List<int> privateKey, List<int> qrSecret)
    : _private = Uint8List.fromList(privateKey),
      _secret = Uint8List.fromList(qrSecret) {
    _key(privateKey);
    _key(qrSecret);
  }

  Uint8List receive(List<int> box, {required int now}) {
    final privateKey = _private;
    final secret = _secret;
    if (privateKey == null || secret == null) {
      throw StateError('Pairing already used');
    }
    try {
      if (now >= transcript.expiresAt) throw StateError('Pairing expired');
      final opened =
          Aead.aes256Gcm(
            transcript.key(privateKey, secret, receiving: true),
          ).open(
            SyncCrypto.nonce(0),
            SealedBox.fromCombined(box),
            aad: transcript.bytes,
          );
      _key(opened);
      return opened;
    } finally {
      dispose();
    }
  }

  void dispose() {
    _private?.fillRange(0, _private!.length, 0);
    _secret?.fillRange(0, _secret!.length, 0);
    _private = null;
    _secret = null;
  }
}

Uint8List _derive(
  List<int> input,
  List<int> info, {
  List<int> salt = const [],
}) => Hkdf.derive(ikm: input, length: 32, info: info, salt: salt);

// Only public keys are compared here; neither value is secret.
bool _samePublic(List<int> a, List<int> b) =>
    a.length == b.length && a.indexed.every((entry) => entry.$2 == b[entry.$1]);

void _key(List<int> key) {
  if (key.length != 32) throw ArgumentError('Expected 32 bytes');
}

Uint8List _u32(int value) {
  RangeError.checkValueInInterval(value, 0, 0xffffffff);
  return (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
}

Uint8List _u64(int value) {
  RangeError.checkNotNegative(value);
  return (ByteData(8)..setUint64(0, value)).buffer.asUint8List();
}

Uint8List _frame(String purpose, List<List<int>> fields) {
  final builder = BytesBuilder(copy: false);
  for (final field in [utf8.encode('shosai-sync/v1/$purpose'), ...fields]) {
    builder
      ..add(_u32(field.length))
      ..add(field);
  }
  return builder.takeBytes();
}
