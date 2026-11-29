import 'dart:typed_data';

import 'crc32.dart';
import 'errors.dart';
import 'types.dart';
import 'volume.dart';

/// A contiguous run of packed bytes inside one volume.
class PackedSegment {
  const PackedSegment({
    required this.volume,
    required this.offset,
    required this.length,
  });

  final Volume volume;
  final int offset;
  final int length;
}

/// Everything the reader knows about one archive entry.
///
/// The container parsers fill this in; [read] decodes the entry once the
/// archive is open. Split files collect one segment per volume part.
class EntryData {
  EntryData({
    required this.name,
    required this.size,
    required this.isDirectory,
    required this.isEncrypted,
    required this.isSolid,
    required this.method,
    required this.dictionarySize,
    required this.compressionVersion,
    required this.crc32,
    required this.modified,
    required this.password,
    required List<PackedSegment> segments,
    this.decryptsData = false,
  }) : _segments = segments {
    for (final segment in segments) {
      _packedSize += segment.length;
    }
  }

  String name;
  int size;
  bool isDirectory;
  bool isEncrypted;
  bool isSolid;

  /// Compression method from the entry's compression info; zero is stored.
  final int method;

  /// Declared dictionary size, which is the window size of its solid stream.
  final int dictionarySize;

  /// Compression version: 0 for RAR 5.0, 1 for RAR 7.0.
  final int compressionVersion;

  /// Decodes an entry; installed by the container reader.
  Uint8List Function()? decoder;

  /// Whether [decoder] decrypts encrypted data itself.
  final bool decryptsData;

  /// Stored CRC-32 (or RAR 5 data MAC) of the whole entry, when recorded.
  int? crc32;

  DateTime? modified;

  final String? password;
  final List<PackedSegment> _segments;
  int _packedSize = 0;

  /// Packed bytes across every volume that contributes to this entry.
  int get packedSize => _packedSize;

  /// Returns the entry's packed bytes, concatenated in volume order.
  Uint8List packedBytes() {
    final bytes = Uint8List(packedSize);
    var position = 0;
    for (final segment in _segments) {
      bytes.setRange(
        position,
        position + segment.length,
        segment.volume.slice(segment.offset, segment.length),
      );
      position += segment.length;
    }
    return bytes;
  }

  /// Returns the raw bytes of a stored entry.
  Uint8List readStored() {
    final packed = packedSize;
    if (packed != size) {
      throw RarCorruptException(
        '"$name" holds $packed packed bytes but declares $size',
      );
    }
    return packedBytes();
  }

  /// Appends the next part of a split entry.
  ///
  /// The final part records the checksum of the whole file, so its value
  /// replaces the per-part checksum of the earlier parts.
  void addSegment(
    PackedSegment segment, {
    required int declaredSize,
    required int? declaredCrc,
  }) {
    _segments.add(segment);
    _packedSize += segment.length;
    if (declaredSize > size) size = declaredSize;
    crc32 = declaredCrc;
  }

  /// Decodes the entry into a new buffer.
  Uint8List read() {
    if (isDirectory) return Uint8List(0);
    if (isEncrypted && !decryptsData) {
      if (password == null) {
        throw RarPasswordException(
          '"$name" is encrypted and no password was supplied',
        );
      }
      throw RarUnsupportedException('encrypted file data is not supported yet');
    }
    final Uint8List bytes;
    if (method == 0 && !decryptsData) {
      bytes = readStored();
    } else {
      final decode = decoder;
      if (decode == null) {
        throw RarUnsupportedException(
          'compression method $method is not supported yet',
        );
      }
      bytes = decode();
    }
    if (bytes.length != size) {
      throw RarCorruptException(
        '"$name" decodes to ${bytes.length} bytes but declares $size',
      );
    }
    final expected = crc32;
    if (expected != null && crc32Of(bytes) != expected) {
      throw RarCorruptException('the checksum of "$name" does not match');
    }
    return bytes;
  }
}

/// Result of parsing a container: its entries and archive-level flags.
class ArchiveContents {
  ArchiveContents({
    required this.format,
    required this.entries,
    required this.isEncrypted,
  });

  final RarFormat format;
  final List<EntryData> entries;
  final bool isEncrypted;
}
