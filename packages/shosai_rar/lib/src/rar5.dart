import 'dart:convert';
import 'dart:typed_data';

import 'aes.dart';
import 'bytes.dart';
import 'crc32.dart';
import 'entry_data.dart';
import 'errors.dart';
import 'rar5_crypto.dart';
import 'rar5_unpack.dart';
import 'types.dart';
import 'volume.dart';

/// Signature that opens every RAR 5.0 volume.
const rar5Signature = <int>[0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00];

/// Header types.
const _mainBlock = 1;
const _fileBlock = 2;
const _serviceBlock = 3;
const _encryptionBlock = 4;
const _endBlock = 5;

/// Header flags.
const _extraAreaFlag = 0x0001;
const _dataAreaFlag = 0x0002;
const _skipUnknownFlag = 0x0004;
const _splitBeforeFlag = 0x0008;
const _splitAfterFlag = 0x0010;

/// Main header archive flags.
const _volumeFlag = 0x0001;
const _volumeNumberFlag = 0x0002;

/// File header flags.
const _directoryFlag = 0x0001;
const _mtimeFlag = 0x0002;
const _crcFlag = 0x0004;
const _unknownSizeFlag = 0x0008;

/// File extra area record types.
const _encryptionRecord = 1;
const _hashRecord = 2;
const _timeRecord = 3;

/// A header size is a vint of at most three bytes, so at most 2 MiB.
const _maxHeaderSizeBytes = 3;

/// Reads a RAR 5.0 container from an ordered list of volumes.
///
/// Parsing walks every volume up front so that structural damage, truncation,
/// missing volumes, and admission limits fail before any entry is decoded.
class Rar5Reader {
  Rar5Reader(List<RarByteSource> volumes, this._password, this._limits)
    : _volumes = [for (final volume in volumes) Volume(volume)];

  final String? _password;
  final RarLimits _limits;
  final List<Volume> _volumes;
  final List<EntryData> _entries = [];

  int _totalBytes = 0;
  bool _encrypted = false;
  bool _splitPending = false;
  Uint8List? _headerKey;
  final Map<String, Rar5Keys> _keyCache = {};
  final Set<String> _kdfPairs = {};

  /// Parses the container and returns its entries.
  ArchiveContents read() {
    var continues = false;
    for (var index = 0; index < _volumes.length; index++) {
      if (index > 0 && !continues) {
        throw const RarCorruptException('the archive ended before this volume');
      }
      continues = _readVolume(_volumes[index], index);
    }
    if (continues) {
      throw const RarCorruptException(
        'the archive continues in a volume that was not supplied',
      );
    }
    if (_splitPending) {
      throw const RarCorruptException(
        'a file continues in a volume that was not supplied',
      );
    }
    final unpacker = Rar5Unpacker(_entries);
    for (var index = 0; index < _entries.length; index++) {
      final entry = _entries[index];
      if (entry.method != 0) {
        final entryIndex = index;
        entry.decoder = () => unpacker.read(entryIndex);
        if (!entry.isEncrypted &&
            !entry.isSolid &&
            (index + 1 == _entries.length || !_entries[index + 1].isSolid)) {
          entry.prefixDecoder = (n) => unpacker.prefix(entry, n);
        }
      }
    }
    return ArchiveContents(
      format: RarFormat.rar5,
      entries: _entries,
      isEncrypted: _encrypted,
    );
  }

  /// Parses one volume and reports whether another volume follows it.
  bool _readVolume(Volume volume, int index) {
    _checkSignature(volume, index);

    // Every encrypted volume repeats the plaintext archive encryption header.
    // Read that first block without the previous volume's header key.
    _headerKey = null;
    var header = _readBlock(volume, rar5Signature.length);
    if (header.type == _encryptionBlock) {
      _readEncryptionHeader(header);
      header = _readBlock(volume, header.next);
    }
    var position = _readMainHeader(header, index);

    while (true) {
      if (position >= volume.length) {
        throw RarCorruptException(
          'volume $index ends before its end-of-archive header',
        );
      }
      final block = _readBlock(volume, position);
      switch (block.type) {
        case _mainBlock:
          throw RarFormatException(
            'volume $index holds more than one main archive header',
          );
        case _fileBlock:
          _readFileHeader(block, volume);
        case _serviceBlock:
          break;
        case _encryptionBlock:
          throw RarFormatException(
            'volume $index holds an archive encryption header after its main header',
          );
        case _endBlock:
          return _readEndHeader(block);
        default:
          if (block.flags & _skipUnknownFlag == 0) {
            throw RarFormatException(
              'volume $index holds unknown block type ${block.type}',
            );
          }
      }
      position = block.next;
    }
  }

  void _checkSignature(Volume volume, int index) {
    if (volume.length < rar5Signature.length) {
      throw RarFormatException(
        'volume $index is too short to hold a RAR 5.0 signature',
      );
    }
    final bytes = volume.slice(0, rar5Signature.length);
    for (var position = 0; position < rar5Signature.length; position++) {
      if (bytes[position] != rar5Signature[position]) {
        throw RarFormatException(
          'volume $index does not start with the RAR 5.0 signature',
        );
      }
    }
  }

  int _readMainHeader(_Block block, int index) {
    if (block.type != _mainBlock) {
      throw RarFormatException(
        'volume $index does not start with a main archive header',
      );
    }
    final archiveFlags = block.fields.readVint();
    int? volumeNumber;
    if (archiveFlags & _volumeNumberFlag != 0) {
      volumeNumber = block.fields.readVint();
    }
    final partOfSet = archiveFlags & _volumeFlag != 0;
    if (index == 0) {
      if (volumeNumber != null && volumeNumber != 0) {
        throw RarCorruptException(
          'the first supplied volume is numbered $volumeNumber',
        );
      }
      if (_volumes.length > 1 && !partOfSet) {
        throw const RarCorruptException(
          'a single-volume archive was split across several volumes',
        );
      }
    } else {
      if (volumeNumber != index) {
        throw RarCorruptException(
          'volume $index is numbered ${volumeNumber ?? 'nothing'}',
        );
      }
      if (!partOfSet) {
        throw RarCorruptException(
          'volume $index is not part of a multi-volume set',
        );
      }
    }
    return block.next;
  }

  bool _readEndHeader(_Block block) {
    final continues = block.fields.readVint() & 0x1 != 0;
    if (_splitPending && !continues) {
      throw const RarCorruptException(
        'a split file is not continued in the next volume',
      );
    }
    return continues;
  }

  void _readFileHeader(_Block block, Volume volume) {
    final fields = block.fields;
    final fileFlags = fields.readVint();
    final size = fields.readVint();
    fields.readVint(); // attributes
    int? headerMtime;
    if (fileFlags & _mtimeFlag != 0) headerMtime = fields.readUint32();
    int? crc;
    if (fileFlags & _crcFlag != 0) crc = fields.readUint32();
    final compression = _Compression.parse(fields.readVint());
    fields.readVint(); // host OS
    final name = _decodeName(fields.readBytes(fields.readVint()));

    var encrypted = false;
    _FileEncryption? encryption;
    DateTime? recordMtime;
    Uint8List? hash;
    final extra = block.extra;
    while (extra != null && extra.remaining > 0) {
      final recordSize = extra.readVint();
      if (recordSize == 0) {
        throw const RarCorruptException('an extra area record is empty');
      }
      final record = extra.take(recordSize);
      switch (record.readVint()) {
        case _encryptionRecord:
          encryption = _readEncryptionRecord(record);
          encrypted = true;
        case _hashRecord:
          final hashType = record.readVint();
          if (hashType == 0) {
            hash = Uint8List.fromList(record.readBytes(32));
          }
        case _timeRecord:
          recordMtime = _readTimeRecord(record);
        default:
          break;
      }
    }

    if (fileFlags & _unknownSizeFlag != 0) {
      throw RarUnsupportedException(
        '"$name" does not record its unpacked size',
      );
    }
    final modified =
        recordMtime ??
        (headerMtime != null
            ? DateTime.fromMillisecondsSinceEpoch(
                headerMtime * 1000,
                isUtc: true,
              )
            : null);
    if (block.dataSize > _limits.maxPackedBytes) {
      throw RarLimitException(
        '"$name" declares ${block.dataSize} packed bytes, above the '
        '${_limits.maxPackedBytes}-byte packed limit',
      );
    }
    final segment = PackedSegment(
      volume: volume,
      offset: block.headerEnd,
      length: block.dataSize,
    );
    final continuesPrevious = block.flags & _splitBeforeFlag != 0;
    final continuesNext = block.flags & _splitAfterFlag != 0;

    if (continuesPrevious) {
      if (_entries.isEmpty || !_splitPending) {
        throw RarCorruptException('"$name" continues a file that is not split');
      }
      final entry = _entries.last;
      if (entry.name != name) {
        throw RarCorruptException(
          'split file "${entry.name}" continues as "$name"',
        );
      }
      if (entry.packedSize + block.dataSize > _limits.maxPackedBytes) {
        throw RarLimitException(
          '"$name" declares more than ${_limits.maxPackedBytes} packed '
          'bytes across its parts',
        );
      }
      final previousSize = entry.size;
      entry.addSegment(
        segment,
        declaredSize: size,
        declaredCrc: crc,
        hashKey: encryption?.hashKeyProvider,
        hash: hash,
      );
      entry.isEncrypted = entry.isEncrypted || encrypted;
      entry.isSolid = entry.isSolid || compression.solid;
      _totalBytes += entry.size - previousSize;
      if (entry.size > _limits.maxEntryBytes) {
        throw RarLimitException(
          '"$name" declares ${entry.size} bytes across its parts, above the '
          '${_limits.maxEntryBytes}-byte entry limit',
        );
      }
      if (_totalBytes > _limits.maxTotalBytes) {
        throw RarLimitException(
          'the archive declares more than ${_limits.maxTotalBytes} unpacked '
          'bytes',
        );
      }
      if (compression.dictionarySize > _limits.maxDictionaryBytes) {
        throw RarLimitException(
          '"$name" declares a ${compression.dictionarySize}-byte dictionary, '
          'above the ${_limits.maxDictionaryBytes}-byte limit',
        );
      }
    } else {
      if (_splitPending) {
        throw const RarCorruptException(
          'a split file is not continued by the next block',
        );
      }
      if (size > _limits.maxEntryBytes) {
        throw RarLimitException(
          '"$name" declares $size bytes, above the '
          '${_limits.maxEntryBytes}-byte entry limit',
        );
      }
      if (compression.dictionarySize > _limits.maxDictionaryBytes) {
        throw RarLimitException(
          '"$name" declares a ${compression.dictionarySize}-byte dictionary, '
          'above the ${_limits.maxDictionaryBytes}-byte limit',
        );
      }
      if (_entries.length >= _limits.maxEntries) {
        throw RarLimitException(
          'the archive holds more than ${_limits.maxEntries} entries',
        );
      }
      _totalBytes += size;
      if (_totalBytes > _limits.maxTotalBytes) {
        throw RarLimitException(
          'the archive declares more than ${_limits.maxTotalBytes} unpacked '
          'bytes',
        );
      }
      _entries.add(
        EntryData(
          name: name,
          size: size,
          isDirectory: fileFlags & _directoryFlag != 0,
          isEncrypted: encrypted,
          isSolid: compression.solid,
          method: compression.method,
          dictionarySize: compression.dictionarySize,
          compressionVersion: compression.version,
          crc32: crc,
          modified: modified,
          password: _password,
          decryptsData: encryption != null,
          packedTransformer: encryption?.transform,
          hashKey: encryption?.hashKeyProvider,
          hash: hash,
          segments: [segment],
        ),
      );
    }
    if (encrypted) _encrypted = true;
    _splitPending = continuesNext;
  }

  void _readEncryptionHeader(_Block block) {
    _encrypted = true;
    final fields = block.fields;
    final version = fields.readVint();
    if (version != 0) {
      throw RarUnsupportedException(
        'archive encryption version $version is not supported',
      );
    }
    final flags = fields.readVint();
    final lg2 = fields.readByte();
    final salt = Uint8List.fromList(fields.readBytes(16));
    Uint8List? passwordCheck;
    if (flags & 0x1 != 0) {
      passwordCheck = Uint8List.fromList(fields.readBytes(8));
      final checkSum = Uint8List.fromList(fields.readBytes(4));
      if (!rar5PswCheckValid(passwordCheck, checkSum)) passwordCheck = null;
    }
    _checkPasswordPair(lg2, salt);
    final password = _password;
    if (password == null) {
      throw const RarPasswordException('the archive headers are encrypted');
    }
    final keys = _keys(password, salt, lg2);
    if (passwordCheck != null && !_sameBytes(keys.pswCheck, passwordCheck)) {
      throw const RarPasswordException('the archive password is incorrect');
    }
    _headerKey = keys.key;
  }

  void _checkPasswordPair(int lg2, Uint8List salt) {
    if (lg2 > _limits.maxPasswordIterationExponent) {
      throw RarLimitException(
        'RAR5 password iteration exponent $lg2 exceeds the '
        '${_limits.maxPasswordIterationExponent} limit',
      );
    }
    final key = '$lg2:${base64Encode(salt)}';
    if (_kdfPairs.add(key) && _kdfPairs.length > _limits.maxPasswordKdfPairs) {
      throw RarLimitException(
        'RAR5 archive uses more than ${_limits.maxPasswordKdfPairs} '
        'distinct password salts',
      );
    }
  }

  Rar5Keys _keys(String password, Uint8List salt, int lg2) {
    final cacheKey = '$lg2:${base64Encode(salt)}';
    return _keyCache.putIfAbsent(
      cacheKey,
      () => deriveRar5Keys(password, salt, lg2),
    );
  }

  _FileEncryption _readEncryptionRecord(ByteCursor record) {
    final version = record.readVint();
    if (version != 0) {
      throw RarUnsupportedException(
        'file encryption version $version is not supported',
      );
    }
    final flags = record.readVint();
    final lg2 = record.readByte();
    final salt = Uint8List.fromList(record.readBytes(16));
    final iv = Uint8List.fromList(record.readBytes(16));
    Uint8List? passwordCheck;
    if (flags & 0x1 != 0) {
      passwordCheck = Uint8List.fromList(record.readBytes(8));
      final checkSum = Uint8List.fromList(record.readBytes(4));
      if (!rar5PswCheckValid(passwordCheck, checkSum)) passwordCheck = null;
    }
    _checkPasswordPair(lg2, salt);
    final password = _password;
    return _FileEncryption(
      password: password,
      iv: iv,
      passwordCheck: passwordCheck,
      useMac: flags & 0x2 != 0,
      deriveKeys: () => _keys(password!, salt, lg2),
    );
  }

  /// Reads a high-resolution time record and returns its modification time.
  ///
  /// Flags select which times are present (`0x02` mtime, `0x04` ctime, `0x08`
  /// atime), whether times are Unix seconds or Windows FILETIMEs (`0x01`), and
  /// whether every present time carries a nanosecond fraction (`0x10`).
  /// Present times are stored as all seconds, then all fractions.
  DateTime? _readTimeRecord(ByteCursor record) {
    final flags = record.readVint();
    final hasMtime = flags & 0x02 != 0;
    final unixSeconds = flags & 0x01 != 0;
    final hasCtime = flags & 0x04 != 0;
    final hasAtime = flags & 0x08 != 0;
    final hasFractions = flags & 0x10 != 0;
    final present = [hasMtime, hasCtime, hasAtime].where((has) => has).length;
    if (present == 0) return null;

    final times = <int>[
      for (var index = 0; index < present; index++)
        unixSeconds ? record.readUint32() : record.readUint64(),
    ];
    final fractions = <int>[
      if (hasFractions)
        for (var index = 0; index < present; index++) record.readUint32(),
    ];
    if (!hasMtime) return null;

    final fraction = fractions.isEmpty ? 0 : fractions.first;
    final milliseconds = unixSeconds
        ? times.first * 1000 + fraction ~/ 1000000
        : times.first ~/ 10000 - 11644473600000;
    return DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true);
  }

  String _decodeName(Uint8List bytes) {
    final String name;
    try {
      name = utf8.decode(bytes);
    } on FormatException {
      throw const RarFormatException('an archive entry name is not UTF-8');
    }
    return name.replaceAll('\\', '/');
  }

  _Block _readBlock(Volume volume, int offset) {
    final headerKey = _headerKey;
    if (headerKey != null) {
      return _readEncryptedBlock(volume, offset, headerKey);
    }
    if (offset > volume.length - 4) {
      throw const RarCorruptException('a block header is truncated');
    }
    final storedCrc = volume.uint32At(offset);
    final sizeOffset = offset + 4;
    var position = sizeOffset;
    var headerSize = 0;
    var shift = 0;
    var sizeBytes = 0;
    while (true) {
      if (position >= volume.length) {
        throw const RarCorruptException('a block header size is truncated');
      }
      final byte = volume.byteAt(position++);
      headerSize |= (byte & 0x7F) << shift;
      shift += 7;
      sizeBytes++;
      if (byte & 0x80 == 0) break;
      if (sizeBytes == _maxHeaderSizeBytes) {
        throw const RarFormatException(
          'a block header size is longer than three bytes',
        );
      }
    }
    if (headerSize == 0) {
      throw const RarCorruptException('a block header is empty');
    }
    if (headerSize > _limits.maxHeaderBytes) {
      throw RarLimitException(
        'a block header of $headerSize bytes exceeds the '
        '${_limits.maxHeaderBytes}-byte limit',
      );
    }
    final headerEnd = position + headerSize;
    if (headerEnd > volume.length) {
      throw const RarCorruptException(
        'a block header extends past the end of its volume',
      );
    }
    if (crc32Of(volume.slice(sizeOffset, headerEnd - sizeOffset)) !=
        storedCrc) {
      throw const RarCorruptException('a block header checksum does not match');
    }
    final plain = Uint8List.fromList(volume.slice(offset, headerEnd - offset));
    return _blockFromPlaintext(
      plain,
      4 + sizeBytes,
      headerSize,
      headerEnd,
      volume.length,
    );
  }

  _Block _readEncryptedBlock(Volume volume, int offset, Uint8List headerKey) {
    if (offset > volume.length - 32) {
      throw const RarCorruptException('an encrypted block header is truncated');
    }
    final iv = Uint8List.fromList(volume.slice(offset, 16));
    final first = Uint8List.fromList(volume.slice(offset + 16, 16));
    AesCbcDecrypter(headerKey, iv).decryptInPlace(first);
    final (headerSize, sizeBytes) = _readVintAt(first, 4);
    if (headerSize == 0) {
      throw const RarCorruptException('an encrypted block header is empty');
    }
    if (headerSize > _limits.maxHeaderBytes) {
      throw RarLimitException(
        'an encrypted block header of $headerSize bytes exceeds the '
        '${_limits.maxHeaderBytes}-byte limit',
      );
    }
    final plainLength = 4 + sizeBytes + headerSize;
    final cipherLength = (plainLength + 15) & ~15;
    if (cipherLength > volume.length - offset - 16) {
      throw const RarCorruptException(
        'an encrypted block header extends past the end of its volume',
      );
    }
    final cipher = Uint8List.fromList(volume.slice(offset + 16, cipherLength));
    AesCbcDecrypter(headerKey, iv).decryptInPlace(cipher);
    final plain = Uint8List.sublistView(cipher, 0, plainLength);
    if (crc32Of(Uint8List.sublistView(plain, 4, plainLength)) !=
        _uint32At(plain, 0)) {
      throw const RarCorruptException('a block header checksum does not match');
    }
    return _blockFromPlaintext(
      plain,
      4 + sizeBytes,
      headerSize,
      offset + 16 + cipherLength,
      volume.length,
    );
  }

  _Block _blockFromPlaintext(
    Uint8List plain,
    int bodyStart,
    int headerSize,
    int dataOffset,
    int volumeLength,
  ) {
    if (bodyStart < 0 || bodyStart + headerSize > plain.length) {
      throw const RarCorruptException('a block header is truncated');
    }
    final body = ByteCursor(
      Uint8List.sublistView(plain, bodyStart, bodyStart + headerSize),
    );
    final type = body.readVint();
    final flags = body.readVint();
    final extraSize = flags & _extraAreaFlag != 0 ? body.readVint() : 0;
    final dataSize = flags & _dataAreaFlag != 0 ? body.readVint() : 0;
    if (extraSize > headerSize) {
      throw const RarCorruptException(
        'a block extra area is larger than its header',
      );
    }
    final extraStart = bodyStart + headerSize - extraSize;
    final fieldsLength = extraStart - (bodyStart + body.offset);
    if (fieldsLength < 0) {
      throw const RarCorruptException(
        'a block extra area overlaps its header fields',
      );
    }
    if (dataOffset < 0 ||
        dataOffset > volumeLength ||
        dataSize > volumeLength - dataOffset) {
      throw const RarCorruptException(
        'a block data area extends past the end of its volume',
      );
    }
    return _Block(
      type: type,
      flags: flags,
      fields: body.take(fieldsLength),
      extra: extraSize == 0
          ? null
          : ByteCursor(
              Uint8List.sublistView(plain, extraStart, extraStart + extraSize),
            ),
      headerEnd: dataOffset,
      dataSize: dataSize,
      next: dataOffset + dataSize,
    );
  }
}

(int, int) _readVintAt(Uint8List bytes, int offset) {
  var value = 0;
  var shift = 0;
  for (var count = 0; ; count++) {
    if (offset + count >= bytes.length) {
      throw const RarCorruptException('a block header size is truncated');
    }
    final byte = bytes[offset + count];
    value |= (byte & 0x7F) << shift;
    if (byte & 0x80 == 0) return (value, count + 1);
    shift += 7;
    if (count == _maxHeaderSizeBytes - 1) {
      throw const RarFormatException(
        'a block header size is longer than three bytes',
      );
    }
  }
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

int _uint32At(Uint8List bytes, int offset) =>
    (bytes[offset] |
        (bytes[offset + 1] << 8) |
        (bytes[offset + 2] << 16) |
        (bytes[offset + 3] << 24)) &
    0xFFFFFFFF;

class _FileEncryption {
  _FileEncryption({
    required this.password,
    required this.iv,
    required this.passwordCheck,
    required this.useMac,
    required this.deriveKeys,
  });

  final String? password;
  final Uint8List iv;
  final Uint8List? passwordCheck;
  final bool useMac;
  final Rar5Keys Function() deriveKeys;
  Rar5Keys? _keys;

  Rar5Keys get keys {
    if (password == null) {
      throw const RarPasswordException('the file is encrypted');
    }
    final keys = _keys ??= deriveKeys();
    final check = passwordCheck;
    if (check != null && !_sameBytes(keys.pswCheck, check)) {
      throw const RarPasswordException('the file password is incorrect');
    }
    return keys;
  }

  Uint8List? Function()? get hashKeyProvider =>
      useMac ? () => keys.hashKey : null;

  Uint8List transform(Uint8List packed) {
    final output = Uint8List.fromList(packed);
    AesCbcDecrypter(keys.key, iv).decryptInPlace(output);
    return output;
  }
}

/// One parsed block header.
class _Block {
  _Block({
    required this.type,
    required this.flags,
    required this.fields,
    required this.extra,
    required this.headerEnd,
    required this.dataSize,
    required this.next,
  });

  final int type;
  final int flags;

  /// Cursor over the type-specific fields, after the common fields.
  final ByteCursor fields;

  /// Cursor over the extra area records, when the header has one.
  final ByteCursor? extra;

  /// Offset where the header ends and the data area starts.
  final int headerEnd;

  final int dataSize;

  /// Offset of the next block.
  final int next;
}

/// The compression info field of a file header.
class _Compression {
  const _Compression({
    required this.method,
    required this.solid,
    required this.dictionarySize,
    required this.version,
  });

  factory _Compression.parse(int info) {
    // Bit 20 marks a RAR 7 header that still uses RAR 5 compression.
    final version = info & 0x100000 != 0 ? 0 : info & 0x3F;
    if (version > 1) {
      throw RarUnsupportedException(
        'compression version $version is not supported',
      );
    }
    final method = (info >> 7) & 0x07;
    if (method > 5) {
      throw RarFormatException('invalid compression method $method');
    }
    var dictionarySize =
        0x20000 << ((info >> 10) & (version == 0 ? 0x0F : 0x1F));
    if (version == 1) {
      dictionarySize += dictionarySize ~/ 32 * ((info >> 15) & 0x1F);
    }
    return _Compression(
      method: method,
      solid: (info >> 6) & 0x1 != 0,
      dictionarySize: dictionarySize,
      version: version,
    );
  }

  final int method;
  final bool solid;
  final int dictionarySize;
  final int version;
}
