import 'dart:typed_data';

/// Random-access, read-only view of one archive volume's bytes.
abstract class RarByteSource {
  /// Total number of bytes in the volume.
  int get length;

  /// Returns [length] bytes starting at [offset].
  Uint8List read(int offset, int length);
}

/// A [RarByteSource] backed by an in-memory buffer.
class RarBytes implements RarByteSource {
  RarBytes(this.bytes);

  final Uint8List bytes;

  @override
  int get length => bytes.length;

  @override
  Uint8List read(int offset, int length) {
    RangeError.checkValidRange(offset, offset + length, bytes.length);
    return Uint8List.sublistView(bytes, offset, offset + length);
  }
}

/// Admission limits applied before an archive allocates memory.
class RarLimits {
  const RarLimits({
    this.maxEntries = 4096,
    this.maxEntryBytes = 64 * 1024 * 1024,
    this.maxTotalBytes = 512 * 1024 * 1024,
    this.maxPackedBytes = 512 * 1024 * 1024,
    this.maxHeaderBytes = 2 * 1024 * 1024,
    this.maxDictionaryBytes = 64 * 1024 * 1024,
    this.maxPasswordIterationExponent = 20,
    this.maxPasswordKdfPairs = 16,
  });

  /// Maximum number of entries, directory entries included.
  final int maxEntries;

  /// Maximum declared unpacked size of a single entry.
  final int maxEntryBytes;

  /// Maximum declared unpacked size of all entries together.
  final int maxTotalBytes;

  /// Maximum packed bytes buffered for one entry, across all its parts.
  final int maxPackedBytes;

  /// Maximum size of one block header, extra area included.
  final int maxHeaderBytes;

  /// Maximum dictionary size an entry may declare.
  final int maxDictionaryBytes;

  /// Maximum RAR 5 PBKDF2 iteration exponent (`1 << exponent` rounds).
  final int maxPasswordIterationExponent;

  /// Maximum distinct RAR 4/5 password salt/exponent pairs per archive.
  ///
  /// RAR 4 counts derived keys across both headers and file data, including
  /// all volumes. Repeated salts reuse a key without consuming another slot.
  final int maxPasswordKdfPairs;
}

/// Container generation of an archive.
enum RarFormat { rar4, rar5 }
