import 'dart:typed_data';

import 'entry.dart';
import 'errors.dart';
import 'rar4/reader.dart';
import 'rar5.dart';
import 'types.dart';

/// Signature that opens a RAR 4.x volume.
const _rar4Signature = <int>[0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00];

/// How far into a volume a self-extracting stub may push the signature.
const _sfxSearchBytes = 1024 * 1024;

/// An opened RAR archive: its entries and archive-level flags.
class RarArchive {
  RarArchive._({
    required this.format,
    required this.entries,
    required this.isEncrypted,
    required this.isMultiVolume,
    required this.limits,
  });

  /// Opens an ordered list of volumes, first volume first.
  static RarArchive open(
    List<RarByteSource> volumes, {
    String? password,
    RarLimits limits = const RarLimits(),
  }) {
    if (volumes.isEmpty) {
      throw const RarFormatException('no archive volumes were supplied');
    }
    final format = _detectFormat(volumes.first);
    if (format == RarFormat.rar4) {
      final reader = Rar4Reader(volumes, password: password, limits: limits);
      return RarArchive._(
        format: RarFormat.rar4,
        entries: entriesFor(reader.entries),
        isEncrypted: reader.isEncrypted,
        isMultiVolume: reader.isMultiVolume,
        limits: limits,
      );
    }
    final contents = Rar5Reader(volumes, password, limits).read();
    return RarArchive._(
      format: contents.format,
      entries: entriesFor(contents.entries),
      isEncrypted: contents.isEncrypted,
      isMultiVolume: contents.isMultiVolume,
      limits: limits,
    );
  }

  /// Opens a single-volume archive held in memory.
  static RarArchive fromBytes(
    Uint8List bytes, {
    String? password,
    RarLimits limits = const RarLimits(),
  }) => open([RarBytes(bytes)], password: password, limits: limits);

  /// Container generation of this archive.
  final RarFormat format;

  /// Entries in archive order, directory entries included.
  final List<RarEntry> entries;

  /// Whether the archive or any of its files is encrypted.
  final bool isEncrypted;

  /// Whether the main header marks this archive as part of a volume set.
  final bool isMultiVolume;

  /// Limits the archive was opened with.
  final RarLimits limits;
}

RarFormat _detectFormat(RarByteSource source) {
  final head = source.read(0, source.length < 8 ? source.length : 8);
  if (_startsWith(head, rar5Signature)) return RarFormat.rar5;
  if (_startsWith(head, _rar4Signature)) return RarFormat.rar4;
  if (_findSignature(source) >= 0) {
    throw const RarUnsupportedException(
      'self-extracting archives are not supported',
    );
  }
  throw const RarFormatException('the input is not a RAR archive');
}

bool _startsWith(Uint8List bytes, List<int> signature) {
  if (bytes.length < signature.length) return false;
  for (var index = 0; index < signature.length; index++) {
    if (bytes[index] != signature[index]) return false;
  }
  return true;
}

/// Returns the offset of a RAR signature inside the first megabyte, or -1.
int _findSignature(RarByteSource source) {
  const chunkSize = 64 * 1024;
  final limit = source.length < _sfxSearchBytes
      ? source.length
      : _sfxSearchBytes;
  for (var offset = 0; offset < limit; offset += chunkSize) {
    final size = limit - offset < chunkSize ? limit - offset : chunkSize;
    final bytes = source.read(offset, size);
    for (var index = 0; index + 7 <= bytes.length; index++) {
      if (bytes[index] != 0x52 || bytes[index + 1] != 0x61) continue;
      if (bytes[index + 2] != 0x72 || bytes[index + 3] != 0x21) continue;
      if (bytes[index + 4] != 0x1A || bytes[index + 5] != 0x07) continue;
      if (bytes[index + 6] != 0x00 && bytes[index + 6] != 0x01) continue;
      return offset + index;
    }
  }
  return -1;
}
