import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'blake2sp.dart';
import 'crc32.dart';
import 'errors.dart';
import 'rar5_crypto.dart';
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
    this.packedTransformer,
    this.hashKey,
    this.hash,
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

  /// Probe an independent compressed entry without consuming solid state.
  Uint8List Function(int)? prefixDecoder;

  /// Whether [decoder] decrypts encrypted data itself.
  final bool decryptsData;

  /// Decrypts the concatenated packed bytes before decoding.
  final Uint8List Function(Uint8List packed)? packedTransformer;

  bool get _hasPackedTransformer => packedTransformer != null;

  /// Returns the RAR 5 hash key used when [crc32] is a data MAC.
  Uint8List? Function()? hashKey;

  /// RAR 5 BLAKE2sp hash of the unpacked data, when recorded.
  Uint8List? hash;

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
    final transform = packedTransformer;
    return transform == null ? bytes : transform(bytes);
  }

  /// Returns the raw bytes of a stored entry.
  Uint8List readStored() {
    final packed = packedBytes();
    if (_hasPackedTransformer) {
      if (packed.length < size) {
        throw RarCorruptException(
          '"$name" holds ${packed.length} packed bytes but declares $size',
        );
      }
      return Uint8List.sublistView(packed, 0, size);
    }
    if (packedSize != size) {
      throw RarCorruptException(
        '"$name" holds $packedSize packed bytes but declares $size',
      );
    }
    return packed;
  }

  /// Appends the next part of a split entry.
  ///
  /// The final part records the checksum of the whole file, so its value
  /// replaces the per-part checksum of the earlier parts.
  void addSegment(
    PackedSegment segment, {
    required int declaredSize,
    required int? declaredCrc,
    Uint8List? Function()? hashKey,
    Uint8List? hash,
  }) {
    _segments.add(segment);
    _packedSize += segment.length;
    if (declaredSize > size) size = declaredSize;
    crc32 = declaredCrc;
    if (hashKey != null) this.hashKey = hashKey;
    this.hash = hash;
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
      throw const RarUnsupportedException(
        'encrypted file data has no decryptor',
      );
    }
    final Uint8List bytes;
    if (method == 0 && (!decryptsData || _hasPackedTransformer)) {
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
    if (expected != null) {
      final key = hashKey?.call();
      final actual = key == null
          ? crc32Of(bytes)
          : rar5Mac(crc32Of(bytes), key);
      if (actual != expected) {
        throw RarCorruptException('the checksum of "$name" does not match');
      }
    }
    final expectedHash = hash;
    if (expectedHash != null) {
      var actual = blake2sp(bytes);
      final key = hashKey?.call();
      if (key != null) {
        actual = Uint8List.fromList(Hmac(sha256, key).convert(actual).bytes);
      }
      var matches = actual.length == expectedHash.length;
      for (var index = 0; matches && index < actual.length; index++) {
        matches = actual[index] == expectedHash[index];
      }
      if (!matches) {
        throw RarCorruptException('the BLAKE2 hash of "$name" does not match');
      }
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
