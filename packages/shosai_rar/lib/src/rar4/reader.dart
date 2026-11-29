/// RAR 4.x container reader.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../crc32.dart';
import '../entry_data.dart';
import '../errors.dart';
import '../types.dart';
import '../volume.dart';
import 'crypto.dart';
import 'unpack.dart';

const List<int> _signature = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00];

const int _typeMain = 0x73;
const int _typeFile = 0x74;
const int _typeService = 0x7A;
const int _typeEnd = 0x7B;

const int _mhdPassword = 0x0080;

const int _lhdSplitBefore = 0x0001;
const int _lhdSplitAfter = 0x0002;
const int _lhdPassword = 0x0004;
const int _lhdSolid = 0x0010;
const int _lhdWindowMask = 0x00E0;
const int _lhdDirectory = 0x00E0;
const int _lhdLarge = 0x0100;
const int _lhdUnicode = 0x0200;
const int _lhdSalt = 0x0400;
const int _lhdExtendedTime = 0x1000;
const int _longBlock = 0x8000;

class _Slice {
  _Slice(this.volume, this.offset, this.length);

  final Volume volume;
  final int offset;
  final int length;
}

class _FileRecord {
  _FileRecord({
    required this.name,
    required this.size,
    required this.packedSize,
    required this.method,
    required this.version,
    required this.windowSize,
    required this.solid,
    required this.directory,
    required this.encrypted,
    required this.crc32,
    required this.modified,
    required this.slices,
    required this.salt,
    required this.splitAfter,
  });

  final String name;
  final int size;
  final int packedSize;
  final int method;
  final int version;
  final int windowSize;
  final bool solid;
  final bool directory;
  final bool encrypted;
  final int? crc32;
  final DateTime? modified;
  final List<_Slice> slices;
  final Uint8List? salt;
  final bool splitAfter;
}

class _Block {
  _Block({
    required this.type,
    required this.flags,
    required this.headerSize,
    required this.dataSize,
    required this.dataOffset,
    required this.bytes,
  });

  final int type;
  final int flags;
  final int headerSize;
  final int dataSize;
  final int dataOffset;
  final Uint8List bytes;
}

/// Reads a RAR 4.x archive and its volumes.
class Rar4Reader {
  Rar4Reader(
    List<RarByteSource> volumes, {
    String? password,
    required RarLimits limits,
  }) : _volumes = [for (final volume in volumes) Volume(volume)],
       _password = password,
       _limits = limits {
    _decoder = Rar4Decoder(maxHistoryBytes: limits.maxDictionaryBytes);
    _parse();
    entries = _buildEntries();
  }

  final List<Volume> _volumes;
  final String? _password;
  final Map<String, Rar3Keys> _keyCache = {};
  final RarLimits _limits;
  final List<_FileRecord> _files = [];
  late final Rar4Decoder _decoder;
  late final List<EntryData> entries;
  int _cursor = 0;
  bool _encrypted = false;
  bool _headerPasswordVerified = false;

  bool get isEncrypted => _encrypted;

  List<EntryData> _buildEntries() {
    final result = <EntryData>[];
    for (var i = 0; i < _files.length; i++) {
      final file = _files[i];
      final entry = EntryData(
        name: file.name,
        size: file.size,
        isDirectory: file.directory,
        isEncrypted: file.encrypted,
        isSolid: file.solid,
        method: file.method,
        dictionarySize: file.windowSize,
        compressionVersion: file.version,
        crc32: file.crc32,
        modified: file.modified,
        password: _password,
        decryptsData: true,
        segments: [
          for (final slice in file.slices)
            PackedSegment(
              volume: slice.volume,
              offset: slice.offset,
              length: slice.length,
            ),
        ],
      );
      entry.decoder = () => _read(i);
      result.add(entry);
    }
    return result;
  }

  void _parse() {
    _FileRecord? pending;
    var totalBytes = 0;
    for (var volumeIndex = 0; volumeIndex < _volumes.length; volumeIndex++) {
      final volume = _volumes[volumeIndex];
      if (volume.length < _signature.length) {
        throw const RarFormatException('RAR4 volume is truncated');
      }
      final signature = volume.slice(0, _signature.length);
      for (var i = 0; i < _signature.length; i++) {
        if (signature[i] != _signature[i]) {
          throw const RarFormatException('RAR4 volume has a bad signature');
        }
      }

      var position = _signature.length;
      var encryptedHeaders = false;
      var sawEnd = false;
      var nextVolume = false;
      while (position + 7 <= volume.length) {
        final block = _readBlock(volume, position, encryptedHeaders);
        if (block == null) break;
        if (block.dataOffset < 0 ||
            block.dataSize < 0 ||
            block.dataOffset > volume.length ||
            block.dataSize > volume.length - block.dataOffset) {
          throw const RarCorruptException('RAR4 block data is truncated');
        }
        if (block.type == _typeMain) {
          final flags = _uint16(block.bytes, 3);
          if ((flags & _mhdPassword) != 0) {
            _encrypted = true;
            encryptedHeaders = true;
          }
        } else if (block.type == _typeFile) {
          final file = _readFile(block, volumeIndex, pending);
          if (file != null) {
            if (file.splitAfter) {
              pending = file;
            } else {
              _files.add(file);
              if (file.encrypted) _encrypted = true;
              pending = null;
              if (file.size > _limits.maxTotalBytes - totalBytes) {
                throw RarLimitException(
                  'RAR4 archive exceeds the ${_limits.maxTotalBytes}-byte '
                  'uncompressed limit',
                );
              }
              totalBytes += file.size;
              if (_files.length > _limits.maxEntries) {
                throw RarLimitException(
                  'RAR4 archive exceeds the ${_limits.maxEntries}-entry limit',
                );
              }
            }
          } else {
            pending = null;
          }
        } else if (block.type == _typeEnd) {
          nextVolume = _checkEndVolume(block.bytes, volumeIndex);
          sawEnd = true;
          break;
        }
        position = block.dataOffset + block.dataSize;
      }
      if (pending != null && volumeIndex == _volumes.length - 1) {
        throw const RarCorruptException(
          'RAR4 archive ends inside a split file',
        );
      }
      if (!sawEnd) {
        throw const RarCorruptException('RAR4 archive has no end block');
      }
      if (nextVolume && volumeIndex == _volumes.length - 1) {
        throw const RarCorruptException(
          'RAR4 archive is missing its next volume',
        );
      }
      if (!nextVolume && volumeIndex != _volumes.length - 1) {
        throw const RarCorruptException('RAR4 archive has an extra volume');
      }
    }
  }

  bool _checkEndVolume(Uint8List bytes, int volumeIndex) {
    final flags = _uint16(bytes, 3);
    final nextVolume = (flags & 0x0001) != 0;
    if ((flags & 0x0008) == 0) {
      if (volumeIndex != 0) {
        throw const RarCorruptException(
          'RAR4 extra volume has no volume number',
        );
      }
      return nextVolume;
    }
    var offset = 7;
    if ((flags & 0x0002) != 0) offset += 4;
    if (bytes.length < offset + 2) {
      throw const RarCorruptException('RAR4 end header is truncated');
    }
    final number = _uint16(bytes, offset);
    if (number != volumeIndex) {
      throw RarCorruptException(
        'RAR4 volume number $number, expected $volumeIndex',
      );
    }
    return nextVolume;
  }

  _Block? _readBlock(Volume volume, int position, bool encryptedHeaders) {
    if (position + 7 > volume.length) return null;
    Rar3Keys? keys;
    if (encryptedHeaders) {
      if (position + 24 > volume.length) return null;
      final salt = Uint8List.fromList(volume.slice(position, 8));
      final password = _password;
      if (password == null) {
        throw const RarPasswordException(
          'RAR4 archive headers are encrypted and no password was supplied',
        );
      }
      keys = deriveRar3Keys(password, salt);
      final first = Uint8List.fromList(volume.slice(position + 8, 16));
      decryptRar3(first, keys);
      final encryptedSize = _uint16(first, 5);
      if (encryptedSize < 7) {
        throw const RarPasswordException('RAR4 archive password is incorrect');
      }
      if (encryptedSize > _limits.maxHeaderBytes) {
        throw RarLimitException(
          'RAR4 encrypted header of $encryptedSize bytes exceeds the '
          '${_limits.maxHeaderBytes}-byte limit',
        );
      }
      final cipherLength = (encryptedSize + 15) & ~15;
      if (position + 8 > volume.length ||
          cipherLength > volume.length - position - 8) {
        throw const RarPasswordException('RAR4 archive password is incorrect');
      }
      final cipher = Uint8List.fromList(
        volume.slice(position + 8, cipherLength),
      );
      decryptRar3(cipher, keys);
      final bytes = Uint8List.fromList(
        Uint8List.sublistView(cipher, 0, encryptedSize),
      );
      if (_uint16(bytes, 0) !=
          (crc32Of(Uint8List.sublistView(bytes, 2, encryptedSize)) & 0xFFFF)) {
        throw const RarPasswordException('RAR4 archive password is incorrect');
      }
      _headerPasswordVerified = true;
      return _buildBlock(bytes, position + 8 + cipherLength, volume.length);
    }
    final short = volume.slice(position, 7);
    final headerSize = _uint16(short, 5);
    if (headerSize < 7 || headerSize > _limits.maxHeaderBytes) {
      throw RarLimitException(
        'RAR4 header of $headerSize bytes exceeds the '
        '${_limits.maxHeaderBytes}-byte limit',
      );
    }
    if (position + headerSize > volume.length) {
      throw const RarCorruptException('RAR4 header is truncated');
    }
    final bytes = Uint8List.fromList(volume.slice(position, headerSize));
    final expected = _uint16(bytes, 0);
    if (expected !=
        (crc32Of(Uint8List.sublistView(bytes, 2, headerSize)) & 0xFFFF)) {
      throw const RarCorruptException('RAR4 header checksum mismatch');
    }

    final type = bytes[2];
    final flags = _uint16(bytes, 3);
    var dataSize = 0;
    switch (type) {
      case _typeFile:
      case _typeService:
        if (bytes.length < 32) {
          throw const RarCorruptException('RAR4 file header is truncated');
        }
        final low = _uint32(bytes, 7);
        if ((flags & _lhdLarge) != 0) {
          final high = _highWord(bytes, 32, 'RAR4 packed size');
          final dataOffset = position + headerSize;
          if (rar4SizeExceeds(low, high, volume.length - dataOffset)) {
            throw const RarCorruptException('RAR4 block data is truncated');
          }
          dataSize = rar4ComposeSize(low, high);
        } else {
          dataSize = low;
        }
      default:
        if ((flags & _longBlock) != 0 && headerSize >= 11) {
          dataSize = _uint32(bytes, 7);
        }
    }
    return _Block(
      type: type,
      flags: flags,
      headerSize: headerSize,
      dataSize: dataSize,
      dataOffset: position + headerSize,
      bytes: bytes,
    );
  }

  _Block _buildBlock(Uint8List bytes, int dataOffset, int volumeLength) {
    final type = bytes[2];
    final flags = _uint16(bytes, 3);
    var dataSize = 0;
    switch (type) {
      case _typeFile:
      case _typeService:
        if (bytes.length < 32) {
          throw const RarCorruptException('RAR4 file header is truncated');
        }
        final low = _uint32(bytes, 7);
        if ((flags & _lhdLarge) != 0) {
          final high = _highWord(bytes, 32, 'RAR4 packed size');
          if (rar4SizeExceeds(low, high, volumeLength - dataOffset)) {
            throw const RarCorruptException('RAR4 block data is truncated');
          }
          dataSize = rar4ComposeSize(low, high);
        } else {
          dataSize = low;
        }
      default:
        if ((flags & _longBlock) != 0 && bytes.length >= 11) {
          dataSize = _uint32(bytes, 7);
        }
    }
    return _Block(
      type: type,
      flags: flags,
      headerSize: bytes.length,
      dataSize: dataSize,
      dataOffset: dataOffset,
      bytes: bytes,
    );
  }

  _FileRecord? _readFile(_Block block, int volumeIndex, _FileRecord? pending) {
    final bytes = block.bytes;
    final flags = block.flags;
    var lowPacked = _uint32(bytes, 7);
    var lowUnpacked = _uint32(bytes, 11);
    final fileCrc = _uint32(bytes, 16);
    final dosTime = _uint32(bytes, 20);
    final version = bytes[24];
    final method = bytes[25] - 0x30;
    final nameLength = _uint16(bytes, 26);
    var cursor = 32;
    int? highPacked;
    int? highUnpacked;
    if ((flags & _lhdLarge) != 0) {
      if (cursor + 8 > bytes.length) {
        throw const RarCorruptException('RAR4 large size fields are truncated');
      }
      highPacked = _highWord(bytes, cursor, 'RAR4 packed size');
      highUnpacked = _highWord(bytes, cursor + 4, 'RAR4 unpacked size');
      cursor += 8;
    }
    if (cursor + nameLength > bytes.length) {
      throw const RarCorruptException('RAR4 file name is truncated');
    }
    final nameBytes = Uint8List.sublistView(bytes, cursor, cursor + nameLength);
    cursor += nameLength;
    var name = _decodeName(nameBytes, flags);
    name = name.replaceAll('\\', '/');
    Uint8List? salt;
    if ((flags & _lhdSalt) != 0) {
      if (cursor + 8 > bytes.length) {
        throw const RarCorruptException('RAR4 salt field is truncated');
      }
      salt = Uint8List.fromList(
        Uint8List.sublistView(bytes, cursor, cursor + 8),
      );
      cursor += 8;
    }
    final extendedTimeLength = _extendedTimeLength(bytes, cursor, flags);
    if (extendedTimeLength > bytes.length - cursor) {
      throw const RarCorruptException('RAR4 extended time field is truncated');
    }
    cursor += extendedTimeLength;

    if (block.type == _typeService) return null;

    final volume = _volumes[volumeIndex];
    if (block.dataOffset < 0 || block.dataOffset > volume.length) {
      throw const RarCorruptException('RAR4 file data is truncated');
    }
    final packedHigh = highPacked ?? 0;
    final unpackedHigh = highUnpacked ?? 0;
    if (rar4SizeExceeds(
      lowPacked,
      packedHigh,
      volume.length - block.dataOffset,
    )) {
      throw const RarCorruptException('RAR4 file data is truncated');
    }
    if (rar4SizeExceeds(lowPacked, packedHigh, _limits.maxPackedBytes)) {
      throw RarLimitException(
        'RAR4 entry "$name" declares more than '
        '${_limits.maxPackedBytes} packed bytes',
      );
    }
    if (rar4SizeExceeds(lowUnpacked, unpackedHigh, _limits.maxEntryBytes)) {
      throw RarLimitException(
        'RAR4 entry "$name" exceeds the ${_limits.maxEntryBytes}-byte limit',
      );
    }
    final packed = rar4ComposeSize(lowPacked, packedHigh);
    final unpacked = rar4ComposeSize(lowUnpacked, unpackedHigh);
    if (packed != block.dataSize) {
      throw const RarCorruptException('RAR4 file data size is inconsistent');
    }
    if (pending != null &&
        pending.size != 0 &&
        unpacked != 0 &&
        unpacked != pending.size) {
      throw const RarCorruptException(
        'RAR4 split file changes its unpacked size',
      );
    }
    final directory = (flags & _lhdWindowMask) == _lhdDirectory;
    final windowSize = directory
        ? 0
        : 0x10000 << ((flags & _lhdWindowMask) >> 5);
    if (method < 0 || method > 5) {
      throw RarUnsupportedException('Unsupported RAR4 method ${method + 0x30}');
    }
    if (!directory && method != 0 && version != 29) {
      throw RarUnsupportedException(
        'Unsupported RAR4 compression version $version',
      );
    }

    final resolvedSize = (pending != null && pending.size != 0)
        ? pending.size
        : unpacked;
    if (resolvedSize > _limits.maxEntryBytes) {
      throw RarLimitException(
        'RAR4 entry "$name" exceeds the ${_limits.maxEntryBytes}-byte limit',
      );
    }
    if (windowSize > _limits.maxDictionaryBytes) {
      throw RarLimitException(
        'RAR4 entry "$name" declares a $windowSize-byte dictionary, '
        'above the ${_limits.maxDictionaryBytes}-byte limit',
      );
    }

    final pendingPacked = pending?.packedSize ?? 0;
    if (pendingPacked > _limits.maxPackedBytes ||
        packed > _limits.maxPackedBytes - pendingPacked) {
      throw RarLimitException(
        'RAR4 entry "$name" declares more than '
        '${_limits.maxPackedBytes} packed bytes',
      );
    }
    final totalPacked = pendingPacked + packed;
    final slices = <_Slice>[
      if (pending != null) ...pending.slices,
      _Slice(volume, block.dataOffset, packed),
    ];
    final record = _FileRecord(
      name: pending != null && pending.name.isNotEmpty ? pending.name : name,
      size: resolvedSize,
      packedSize: totalPacked,
      method: pending?.method ?? method,
      version: pending?.version ?? version,
      windowSize: pending?.windowSize ?? windowSize,
      solid: pending?.solid ?? (flags & _lhdSolid) != 0,
      directory: directory,
      encrypted: (flags & _lhdPassword) != 0 || (pending?.encrypted ?? false),
      // The final part carries the whole-file CRC, including a legitimate
      // zero. Intermediate parts must not supply a fallback value.
      crc32: fileCrc,
      modified: pending?.modified ?? _dosTime(dosTime),
      slices: slices,
      salt: pending?.salt ?? salt,
      splitAfter: (flags & _lhdSplitAfter) != 0,
    );

    if (pending != null && (flags & _lhdSplitBefore) == 0) {
      throw const RarCorruptException(
        'RAR4 continuation block has no split-before flag',
      );
    }
    if (pending == null && (flags & _lhdSplitBefore) != 0) {
      throw const RarCorruptException('RAR4 split file has no first part');
    }
    return record;
  }

  int _extendedTimeLength(Uint8List bytes, int cursor, int flags) {
    if ((flags & _lhdExtendedTime) == 0) return 0;
    if (cursor + 2 > bytes.length) {
      throw const RarCorruptException('RAR4 extended time field is truncated');
    }
    final timeFlags = _uint16(bytes, cursor);
    var length = 2;
    for (var i = 0; i < 4; i++) {
      final mode = (timeFlags >> ((3 - i) * 4)) & 0xF;
      if ((mode & 8) == 0) continue;
      if (i != 0) length += 4;
      length += mode & 3;
    }
    return length;
  }

  Uint8List _read(int index) {
    final file = _files[index];
    if (!file.solid) {
      final output = _decode(index, solid: false);
      _cursor = index + 1;
      return output;
    }
    var start = index;
    while (start > 0 && _files[start].solid) {
      start--;
    }
    if (_cursor > index || _cursor < start) {
      _cursor = start;
    }
    Uint8List? result;
    for (var i = _cursor; i <= index; i++) {
      final output = _decode(i, solid: i != start);
      if (i == index) result = output;
    }
    _cursor = index + 1;
    return result!;
  }

  Uint8List _decode(int index, {required bool solid}) {
    final file = _files[index];
    final packed = _readPacked(file);
    if (file.encrypted) {
      // RAR 3 encrypts file data but stores no password verifier. The key
      // derivation must still be performed for empty entries so a missing
      // password is reported consistently.
      decryptRar3(packed, _keysFor(file));
    }
    if (file.size == 0 && packed.isEmpty) return Uint8List(0);
    Uint8List output;
    if (file.method == 0) {
      if (packed.length < file.size) {
        throw const RarCorruptException('RAR4 stored entry is truncated');
      }
      output = Uint8List.fromList(Uint8List.sublistView(packed, 0, file.size));
    } else {
      try {
        output = _decoder.decode(
          packed: packed,
          unpackedSize: file.size,
          windowSize: file.windowSize,
          solid: solid,
        );
      } on RarException {
        // For data-only encryption a wrong password can look like an
        // impossible PPMd model size. Without a header verifier, keep the
        // established password-error contract.
        if (file.encrypted && !_headerPasswordVerified) {
          throw _passwordFailure(file);
        }
        rethrow;
      }
    }
    if (output.length != file.size) {
      if (file.encrypted && !_headerPasswordVerified) {
        throw _passwordFailure(file);
      }
      throw RarCorruptException(
        'RAR4 entry "${file.name}" decoded ${output.length} bytes, '
        'expected ${file.size}',
      );
    }
    final expected = file.crc32;
    if (expected != null && crc32Of(output) != expected) {
      if (file.encrypted && !_headerPasswordVerified) {
        throw _passwordFailure(file);
      }
      throw RarCorruptException('RAR4 entry "${file.name}" checksum mismatch');
    }
    return output;
  }

  RarPasswordException _passwordFailure(_FileRecord file) =>
      RarPasswordException(
        'RAR4 entry "${file.name}" could not be decrypted; the password is '
        'incorrect or the data is corrupt',
      );

  Rar3Keys _keysFor(_FileRecord file) {
    final salt = file.salt ?? Uint8List(8);
    final cacheKey = base64Encode(salt);
    final cached = _keyCache[cacheKey];
    if (cached != null) return cached;
    final password = _password;
    if (password == null) {
      throw RarPasswordException(
        'RAR4 entry "${file.name}" is encrypted and no password was supplied',
      );
    }
    if (_keyCache.length >= _limits.maxPasswordKdfPairs) {
      throw RarLimitException(
        'RAR4 archive uses more than ${_limits.maxPasswordKdfPairs} '
        'distinct password salts',
      );
    }
    final keys = deriveRar3Keys(password, salt);
    _keyCache[cacheKey] = keys;
    return keys;
  }

  Uint8List _readPacked(_FileRecord file) {
    var total = 0;
    for (final slice in file.slices) {
      if (slice.offset < 0 ||
          slice.length < 0 ||
          slice.offset > slice.volume.length ||
          slice.length > slice.volume.length - slice.offset) {
        throw RarCorruptException('RAR4 entry "${file.name}" is truncated');
      }
      if (slice.length > _limits.maxPackedBytes - total) {
        throw RarLimitException(
          'RAR4 entry "${file.name}" declares more than '
          '${_limits.maxPackedBytes} packed bytes',
        );
      }
      total += slice.length;
    }
    final packed = Uint8List(total);
    var offset = 0;
    for (final slice in file.slices) {
      final bytes = slice.volume.slice(slice.offset, slice.length);
      packed.setRange(offset, offset + bytes.length, bytes);
      offset += bytes.length;
    }
    return packed;
  }

  String _decodeName(Uint8List bytes, int flags) {
    final zero = bytes.indexOf(0);
    if ((flags & _lhdUnicode) == 0) {
      return latin1.decode(
        zero < 0 ? bytes : Uint8List.sublistView(bytes, 0, zero),
        allowInvalid: true,
      );
    }
    final nameSize = zero < 0 ? bytes.length : zero;
    final plain = latin1.decode(
      Uint8List.sublistView(bytes, 0, nameSize),
      allowInvalid: true,
    );
    if (zero < 0 || zero + 1 >= bytes.length) return plain;
    final encoded = Uint8List.sublistView(bytes, zero + 1);
    final units = <int>[];
    var encodedPosition = 0;
    var decodedPosition = 0;
    var highByte = encoded.isNotEmpty ? encoded[encodedPosition++] : 0;
    var bits = 0;
    var flagsByte = 0;
    while (encodedPosition < encoded.length) {
      if (bits == 0) {
        flagsByte = encoded[encodedPosition++];
        bits = 8;
      }
      switch (flagsByte >> 6) {
        case 0:
          if (encodedPosition >= encoded.length) break;
          units.add(encoded[encodedPosition++]);
          decodedPosition++;
        case 1:
          if (encodedPosition >= encoded.length) break;
          units.add(encoded[encodedPosition++] + (highByte << 8));
          decodedPosition++;
        case 2:
          if (encodedPosition + 1 >= encoded.length) break;
          units.add(
            encoded[encodedPosition] + (encoded[encodedPosition + 1] << 8),
          );
          encodedPosition += 2;
          decodedPosition++;
        case 3:
          if (encodedPosition >= encoded.length) break;
          var length = encoded[encodedPosition++];
          if ((length & 0x80) != 0) {
            if (encodedPosition >= encoded.length) break;
            final correction = encoded[encodedPosition++];
            for (
              length = (length & 0x7F) + 2;
              length > 0 && decodedPosition < nameSize;
              length--, decodedPosition++
            ) {
              units.add(
                ((plain.codeUnitAt(decodedPosition) + correction) & 0xFF) +
                    (highByte << 8),
              );
            }
          } else {
            for (
              length += 2;
              length > 0 && decodedPosition < nameSize;
              length--, decodedPosition++
            ) {
              units.add(plain.codeUnitAt(decodedPosition));
            }
          }
      }
      flagsByte = (flagsByte << 2) & 0xFF;
      bits -= 2;
    }
    return String.fromCharCodes(units);
  }

  static DateTime? _dosTime(int value) {
    if (value == 0) return null;
    final second = (value & 0x1F) * 2;
    final minute = (value >> 5) & 0x3F;
    final hour = (value >> 11) & 0x1F;
    final day = (value >> 16) & 0x1F;
    final month = (value >> 21) & 0x0F;
    final year = ((value >> 25) & 0x7F) + 1980;
    if (month == 0 || day == 0) return null;
    return DateTime(year, month, day, hour, minute, second);
  }
}

int _uint16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _uint32(Uint8List bytes, int offset) =>
    (bytes[offset] |
        (bytes[offset + 1] << 8) |
        (bytes[offset + 2] << 16) |
        (bytes[offset + 3] << 24)) &
    0xFFFFFFFF;

int _highWord(Uint8List bytes, int offset, String field) {
  if (offset < 0 || offset + 4 > bytes.length) {
    throw RarCorruptException('$field is truncated');
  }
  final value = _uint32(bytes, offset);
  if (value > 0x7FFFFFFF) {
    throw RarCorruptException('$field is too large');
  }
  return value;
}

const int _sizeWord = 0x100000000;

/// Compares a 64-bit little-endian word pair without using bitwise shifts.
///
/// Dart's bitwise operators are 32-bit on the JavaScript target, so forming
/// the value before checking it would silently discard the high word there.
bool rar4SizeExceeds(int low, int high, int maximum) {
  if (maximum < 0 || high < 0 || low < 0) return true;
  if (maximum > 0x1FFFFFFFFFFFFF) maximum = 0x1FFFFFFFFFFFFF;
  final maximumHigh = maximum ~/ _sizeWord;
  final maximumLow = maximum % _sizeWord;
  return high > maximumHigh || (high == maximumHigh && low > maximumLow);
}

/// Builds a size only after [rar4SizeExceeds] has bounded its word pair.
///
/// 2^53 is the largest integer JavaScript represents exactly; larger RAR
/// sizes are rejected rather than rounded.
int rar4ComposeSize(int low, int high) {
  if (high > 0x1FFFFF) {
    throw const RarCorruptException('RAR4 size is too large');
  }
  return low + high * _sizeWord;
}
