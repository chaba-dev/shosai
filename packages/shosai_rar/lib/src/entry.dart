import 'dart:typed_data';

import 'entry_data.dart';

/// One file or directory listed in a RAR archive.
class RarEntry {
  RarEntry._(this._data);

  final EntryData _data;

  /// Entry path, using `/` as the separator.
  String get name => _data.name;

  /// Declared unpacked size in bytes.
  int get size => _data.size;

  /// Packed bytes across every volume that contributes to this entry.
  int get packedSize => _data.packedSize;

  /// Whether this entry is a directory rather than a file.
  bool get isDirectory => _data.isDirectory;

  /// Whether the entry's data is encrypted.
  bool get isEncrypted => _data.isEncrypted;

  /// Whether the entry continues the solid stream of the previous file.
  bool get isSolid => _data.isSolid;

  /// Stored CRC-32 or RAR 5 data MAC, when the archive records one.
  int? get crc32 => _data.crc32;

  /// Modification time, when the archive records one.
  DateTime? get modified => _data.modified;

  /// Decodes the entry into a new buffer.
  ///
  /// Solid state is kept by the archive, so entries may be read in any order.
  Uint8List read() => _data.read();

  /// Provisional metadata only: a partial read cannot verify the checksum.
  /// Use [read] to verify and consume the file contents.
  Uint8List readPrefix(int length) {
    RangeError.checkNotNegative(length);
    if (length >= size) return read();
    final bytes = _data.prefixDecoder?.call(length) ?? read();
    return Uint8List.sublistView(bytes, 0, length);
  }
}

/// Wraps parsed entry state in the public, read-only view.
///
/// This stays a top-level function so [RarEntry]'s constructor remains private
/// to this library.
List<RarEntry> entriesFor(List<EntryData> entries) =>
    List.unmodifiable([for (final entry in entries) RarEntry._(entry)]);
