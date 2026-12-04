/// RFD 11 relay values for the current, not-frozen key encoding.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'crypto.dart';

const relayBatchByteLimit = 1000000;
const relayAccountByteLimit = 250000000;

final class RelayKeyState {
  final SyncKeyContext context;
  final Uint8List? publicKey;
  final Uint8List? lockedCopy;
  final String? enrolledDevice;

  RelayKeyState(
    this.context,
    List<int>? publicKey,
    List<int>? lockedCopy,
    this.enrolledDevice,
  ) : publicKey = publicKey == null ? null : _copy(publicKey),
      lockedCopy = lockedCopy == null ? null : _copy(lockedCopy);

  bool get isSetUp => publicKey != null;

  /// A wrong recovery key fails locally, before requesting an enrollment proof.
  Uint8List unlock(List<int> recoveryKey) =>
      SyncCrypto.unlock(lockedCopy!, recoveryKey, context, publicKey!);
}

final class RelayChallenge {
  final SyncKeyContext context;
  final String device;
  final Uint8List bytes;
  final int expiresAt;

  RelayChallenge(this.context, this.device, List<int> bytes, this.expiresAt)
    : bytes = _copy(bytes);
}

/// Retain this object (or its exact ID/header/box in durable storage) through
/// an ambiguous append. Never reseal an accepted batch under a new ID.
final class RelayBatch {
  final String id;
  final SyncEnvelope envelope;
  final Uint8List box;

  RelayBatch._(this.id, this.envelope, List<int> box) : box = _copy(box);

  factory RelayBatch.seal(
    SyncKeyContext context,
    String device,
    List<int> libraryKey,
    List<int> plaintext,
  ) {
    final writer = SyncEnvelopeWriter(context, device, libraryKey);
    if (writer.envelope.header.length > 1024 ||
        plaintext.length + 16 > relayBatchByteLimit) {
      writer.dispose();
      throw ArgumentError('Batch exceeds relay byte limit');
    }
    final random = SyncCrypto.randomKey();
    random[6] = (random[6] & 15) | 64;
    random[8] = (random[8] & 63) | 128;
    final hex = random
        .take(16)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final id =
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
    return RelayBatch._(id, writer.envelope, writer.seal(plaintext));
  }

  /// Restores a previously sealed batch, also used for received log entries.
  /// Parsing is confined here while the draft crypto format can still change.
  factory RelayBatch.restore(String id, List<int> header, List<int> box) {
    if (!RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(id) ||
        header.length > 1024 ||
        box.length < 16 ||
        box.length > relayBatchByteLimit) {
      throw const FormatException('Invalid relay batch');
    }
    final bytes = Uint8List.fromList(header);
    var offset = 0;
    Uint8List field() {
      if (offset + 4 > bytes.length) throw const FormatException();
      final length = ByteData.sublistView(bytes).getUint32(offset);
      offset += 4;
      if (length > bytes.length - offset) throw const FormatException();
      final value = Uint8List.sublistView(bytes, offset, offset + length);
      offset += length;
      return value;
    }

    int integer(int size) {
      final value = field();
      if (value.length != size || (size == 8 && value[0] >= 128)) {
        throw const FormatException();
      }
      final data = ByteData.sublistView(value);
      return size == 4 ? data.getUint32(0) : data.getUint64(0);
    }

    try {
      if (utf8.decode(field()) != 'shosai-sync/v1/batch') {
        throw const FormatException();
      }
      final account = utf8.decode(field());
      final version = integer(4);
      final generation = integer(8);
      final device = utf8.decode(field());
      final salt = field();
      if (offset != bytes.length) throw const FormatException();
      final envelope = SyncEnvelope(
        SyncKeyContext(account, version: version, generation: generation),
        device,
        salt,
      );
      // Authentication must use the bytes received, not normalized UTF-8 text
      // (for example, a decoder strips a leading byte-order mark).
      if (base64Encode(envelope.header) != base64Encode(bytes)) {
        throw const FormatException();
      }
      return RelayBatch._(id, envelope, box);
    } on ArgumentError {
      throw const FormatException('Invalid relay batch header');
    }
  }

  Uint8List get header => envelope.header;
  int get byteLength => header.length + box.length;
}

final class RelayAppend {
  final int sequence;
  final int receivedAt;
  const RelayAppend(this.sequence, this.receivedAt);
}

/// Decrypted, but not yet applied. The future store must commit the whole page
/// and its cursor atomically. Fetching never acknowledges or removes local work.
final class RelayReceivedBatch {
  final int sequence;
  final RelayBatch batch;
  final Uint8List plaintext;

  RelayReceivedBatch(this.sequence, this.batch, List<int> plaintext)
    : plaintext = _copy(plaintext);
}

final class RelayPage {
  final List<RelayReceivedBatch> batches;
  final int after;
  final int end;
  RelayPage(List<RelayReceivedBatch> batches, this.after, this.end)
    : batches = List.unmodifiable(batches);
  int get nextCursor => batches.isEmpty ? after : batches.last.sequence;
  bool get hasMore => nextCursor < end;
}

final class RelayDevice {
  final String id;
  final String enrollment;
  final int enrolledAt;
  final int lastSeenAt;
  final bool current;
  final Uint8List? encryptedName;

  RelayDevice(
    this.id,
    this.enrollment,
    this.enrolledAt,
    this.lastSeenAt,
    this.current, {
    List<int>? encryptedName,
  }) : encryptedName = encryptedName == null ? null : _copy(encryptedName);

  /// Decryption failure is unnamed, never a device-list or sync failure.
  String? name(SyncKeyContext context, List<int> libraryKey) =>
      SyncCrypto.openDeviceName(context, id, libraryKey, encryptedName);
}

final class RelayPairingCreated {
  final String id;
  final int expiresAt;
  const RelayPairingCreated(this.id, this.expiresAt);
}

/// Public mailbox values only. The QR secret and private keys never go here.
final class RelayPairing {
  final String receiverDevice;
  final Uint8List receiverPublicKey;
  final String? senderDevice;
  final Uint8List? senderPublicKey;
  final SyncKeyContext context;
  final int expiresAt;
  final Uint8List? sealedKey;

  RelayPairing(
    this.receiverDevice,
    List<int> receiverPublicKey,
    this.senderDevice,
    List<int>? senderPublicKey,
    this.context,
    this.expiresAt,
    List<int>? sealedKey,
  ) : receiverPublicKey = _copy(receiverPublicKey),
      senderPublicKey = senderPublicKey == null ? null : _copy(senderPublicKey),
      sealedKey = sealedKey == null ? null : _copy(sealedKey);
}

Uint8List _copy(List<int> bytes) =>
    Uint8List.fromList(bytes).asUnmodifiableView();
