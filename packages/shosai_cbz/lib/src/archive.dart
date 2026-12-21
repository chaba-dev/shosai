/// ZIP and RAR comic archives with bounded indexing and page extraction.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

import 'comic_info.dart';
import 'image_size.dart';
import 'limits.dart';
import 'natural_order.dart';
import 'rar.dart';

/// Random access to an archive's bytes.
abstract interface class CbzSource {
  /// The archive's size in bytes.
  int get size;

  /// Copy up to [length] bytes at [position] into [buffer] and return how
  /// many were copied: fewer only at the end of the archive.
  Future<int> read(Uint8List buffer, int position, int length);
}

/// An archive held in memory.
final class CbzBytesSource implements CbzSource {
  CbzBytesSource(this._bytes);

  final Uint8List _bytes;

  @override
  int get size => _bytes.length;

  @override
  Future<int> read(Uint8List buffer, int position, int length) async {
    final end = position + length > _bytes.length
        ? _bytes.length
        : position + length;
    if (end <= position) return 0;
    buffer.setRange(0, end - position, _bytes, position);
    return end - position;
  }
}

/// An archive read from an open file, which the caller closes.
final class CbzFileSource implements CbzSource {
  CbzFileSource(this._file, this.size);

  final RandomAccessFile _file;

  @override
  final int size;

  Future<void> _pending = Future.value();

  @override
  Future<int> read(Uint8List buffer, int position, int length) {
    // One file position serves every read, so reads run one at a time.
    final result = _pending.then((_) async {
      await _file.setPosition(position);
      return _file.readInto(buffer, 0, length);
    });
    _pending = result.then((_) {}, onError: (_) {});
    return result;
  }
}

/// One image page of an archive.
final class CbzPage {
  const CbzPage._(this.path, this._entry);

  /// The page's path inside the archive.
  final String path;
  final _Entry _entry;

  /// The page's encoded size in bytes.
  int get byteLength => _entry.uncompressedSize;
}

/// An opened comic archive: its pages in reading order and its metadata.
final class CbzArchive {
  CbzArchive._(
    this._source,
    this.pages,
    this._comicInfo,
    this.limits,
    this._rar,
  );

  final CbzSource _source;
  final _Entry? _comicInfo;
  final CbzLimits limits;
  final RarComicReader? _rar;

  /// The archive's image pages, in natural path order.
  final List<CbzPage> pages;

  /// Recorded CRC-32 and encoded byte length for every page in reading order
  /// (RFD 28). No page data is read. Returns null for a split archive or if
  /// any page lacks a CRC-32; a recorded zero remains a value.
  List<({int crc32, int byteLength})>? get pageList {
    if (_rar?.isMultiVolume == true) return null;
    final result = <({int crc32, int byteLength})>[];
    for (final page in pages) {
      final crc32 = page._entry.crc;
      if (crc32 == null) return null;
      result.add((crc32: crc32, byteLength: page.byteLength));
    }
    return List.unmodifiable(result);
  }

  final Map<int, CbzImageSize> _sizes = {};

  /// Index [source], checking limits before page extraction. File sources
  /// read ZIP directories or RAR headers in parts; other RAR sources are
  /// buffered within [CbzLimits.maxArchiveBytes]. Close the archive after use.
  static Future<CbzArchive> open(
    CbzSource source, {
    CbzLimits limits = const CbzLimits(),
  }) async {
    if (source.size > limits.maxArchiveBytes) {
      throw CbzLimitError(
        'The comic archive is larger than ${limits.maxArchiveBytes} bytes.',
      );
    }
    final signature = await _readExact(
      source,
      0,
      source.size < 8 ? source.size : 8,
    );
    RarComicReader? rar;
    try {
      if (signature.length >= 7 &&
          latin1.decode(signature.sublist(0, 6)) == 'Rar!\x1a\x07' &&
          (signature[6] == 0 ||
              (signature.length == 8 &&
                  signature[6] == 1 &&
                  signature[7] == 0))) {
        final Object input = source is CbzFileSource
            ? source._file.path
            : await _bufferRar(source);
        rar = await RarComicReader.open(input, source.size, limits);
      }
      return await _index(source, limits, rar);
    } catch (_) {
      await rar?.close();
      rethrow;
    }
  }

  static Future<CbzArchive> _index(
    CbzSource source,
    CbzLimits limits,
    RarComicReader? rar,
  ) async {
    final directory = rar == null
        ? await _readDirectory(source, limits)
        : [
            for (final (index, entry) in rar.entries.indexed)
              _Entry(
                name: entry.directory && !entry.name.endsWith('/')
                    ? '${entry.name}/'
                    : entry.name,
                nameBytes: Uint8List(0),
                flags: entry.encrypted ? 1 : 0,
                method: 0,
                crc: entry.crc32,
                compressedSize: entry.packedSize,
                uncompressedSize: entry.size,
                localOffset: 0,
                rarIndex: index,
              ),
          ];
    final names = <String>{};
    final images = <(String, _Entry)>[];
    _Entry? comicInfo;
    var comicInfoDepth = 0;
    var total = 0;
    var protected = false;
    for (final entry in directory) {
      final name = entry.name.replaceAll(r'\', '/');
      if (!names.add(name)) {
        throw CbzFormatError('The archive lists $name twice.');
      }
      // Any encrypted entry makes a comic protected, page or not; only an
      // archive that lists pages is a comic at all.
      if (entry.flags & _encryptedFlags != 0) protected = true;
      if (name.endsWith('/')) continue;
      final segments = name.split('/');
      if (segments.any(
        (segment) =>
            segment == '__MACOSX' || segment.startsWith('.') || segment == '..',
      )) {
        continue;
      }
      final basename = segments.last.toLowerCase();
      final isComicInfo = basename == 'comicinfo.xml';
      final extension = basename.contains('.')
          ? basename.substring(basename.lastIndexOf('.') + 1)
          : '';
      final isImage = _imageExtensions.contains(extension);
      if (!isComicInfo && !isImage) continue;
      // An encrypted entry is never admitted: its method may be the
      // cipher's, and nothing of it is read.
      if (entry.flags & _encryptedFlags != 0) {
        if (isImage) images.add((name, entry));
        continue;
      }
      _admitEntry(entry, limits);
      total += entry.uncompressedSize;
      if (total > limits.maxTotalUncompressedBytes) {
        throw CbzLimitError(
          'The comic archive expands past '
          '${limits.maxTotalUncompressedBytes} bytes.',
        );
      }
      if (isComicInfo) {
        // The shallowest ComicInfo.xml describes the archive.
        if (comicInfo == null || segments.length < comicInfoDepth) {
          comicInfo = entry;
          comicInfoDepth = segments.length;
        }
      } else {
        images.add((name, entry));
      }
    }
    if (images.isEmpty) {
      throw const CbzFormatError('The comic archive contains no images.');
    }
    if (protected) throw const CbzProtectedError();
    images.sort((a, b) => compareNatural(a.$1, b.$1));
    return CbzArchive._(
      source,
      List.unmodifiable([
        for (final (name, entry) in images) CbzPage._(name, entry),
      ]),
      comicInfo,
      limits,
      rar,
    );
  }

  /// Release the RAR worker and its decoder state. ZIP sources remain owned
  /// by the caller, as before. Safe to call more than once.
  Future<void> close() async => _rar?.close();

  /// The archive's ComicInfo.xml, or empty metadata. A present entry that
  /// could not be read is marked [CbzComicInfo.unreadable].
  Future<CbzComicInfo> comicInfo() async {
    final entry = _comicInfo;
    if (entry == null) return const CbzComicInfo();
    if (entry.uncompressedSize > limits.maxComicInfoBytes) {
      return const CbzComicInfo(unreadable: true);
    }
    try {
      return parseComicInfo(await _readEntry(entry));
    } on CbzFormatError {
      return const CbzComicInfo(unreadable: true);
    } on FileSystemException {
      return const CbzComicInfo(unreadable: true);
    }
  }

  /// The encoded bytes of page [index].
  Future<Uint8List> pageBytes(int index) => _readEntry(pages[index]._entry);

  /// Page [index]'s size in pixels, read from its image header.
  Future<CbzImageSize> pageSize(int index) async {
    if (_sizes[index] case final size?) return size;
    final entry = pages[index]._entry;
    var size = imageSizeFromHeader(
      await _readEntry(entry, prefix: _probeBytes),
    );
    if (size == null && entry.uncompressedSize > _probeBytes) {
      // A JPEG whose frame header follows large metadata segments.
      size = imageSizeFromHeader(await _readEntry(entry));
    }
    if (size == null) {
      throw CbzFormatError('Page ${index + 1} is not a readable image.');
    }
    return _sizes[index] = size;
  }

  /// Whether page [index] is small enough to decode.
  bool decodable(CbzImageSize size) =>
      size.width <= limits.maxImageDimension &&
      size.height <= limits.maxImageDimension &&
      size.width * size.height <= limits.maxImagePixels;

  Future<Uint8List> _readEntry(_Entry entry, {int? prefix}) async {
    if (entry.rarIndex case final index?) {
      final bytes = await _rar!.read(index);
      return prefix != null && prefix < bytes.length
          ? Uint8List.sublistView(bytes, 0, prefix)
          : bytes;
    }
    final nameLength = entry.nameBytes.length;
    final header = await _readExact(
      _source,
      entry.localOffset,
      30 + nameLength,
    );
    final localFlags = _u16(header, 6);
    if (_u32(header, 0) != 0x04034b50 ||
        (localFlags ^ entry.flags) & (_encryptedFlags | 0x08) != 0 ||
        _u16(header, 8) != entry.method ||
        _u16(header, 26) != nameLength ||
        !_sameBytes(header, 30, entry.nameBytes)) {
      throw CbzFormatError('The archive entry ${entry.name} is damaged.');
    }
    final extraLength = _u16(header, 28);
    final dataOffset = entry.localOffset + 30 + nameLength + extraLength;
    if (dataOffset > entry.end ||
        entry.compressedSize > entry.end - dataOffset) {
      throw CbzFormatError('The archive entry ${entry.name} is truncated.');
    }
    // Without a data descriptor the local record repeats the directory's
    // CRC and sizes; a ZIP64 local size is in its extra field.
    if (localFlags & 0x08 == 0) {
      var compressed = _u32(header, 18);
      var uncompressed = _u32(header, 22);
      if (compressed == 0xFFFFFFFF || uncompressed == 0xFFFFFFFF) {
        final extra = await _readExact(
          _source,
          entry.localOffset + 30 + nameLength,
          extraLength,
        );
        final sizes = _localZip64Sizes(extra, entry.name);
        if (uncompressed == 0xFFFFFFFF) uncompressed = sizes.uncompressed;
        if (compressed == 0xFFFFFFFF) compressed = sizes.compressed;
      }
      if (_u32(header, 14) != entry.crc ||
          compressed != entry.compressedSize ||
          uncompressed != entry.uncompressedSize) {
        throw CbzFormatError('The archive entry ${entry.name} is damaged.');
      }
    }
    final wanted = prefix == null || prefix >= entry.uncompressedSize
        ? null
        : prefix;
    if (entry.method == 0) {
      final bytes = await _readExact(
        _source,
        dataOffset,
        wanted ?? entry.compressedSize,
      );
      if (wanted == null) _checkCrc(entry, bytes);
      return bytes;
    }
    return _inflate(entry, dataOffset, wanted);
  }

  /// Inflate [entry]'s data in chunks, stopping once [prefix] bytes are out,
  /// and never holding more than its declared size.
  Future<Uint8List> _inflate(_Entry entry, int dataOffset, int? prefix) async {
    final filter = RawZLibFilter.inflateFilter(raw: true);
    final output = BytesBuilder(copy: false);
    final declared = entry.uncompressedSize;
    void take(List<int>? chunk) {
      if (chunk == null) return;
      output.add(chunk);
      if (output.length > declared) {
        throw CbzFormatError(
          'The archive entry ${entry.name} is larger than it declares.',
        );
      }
    }

    // A prefix read feeds small chunks and stops once the prefix is out.
    final chunkBytes = prefix == null ? _chunkBytes : _probeChunkBytes;
    bool done() => prefix != null && output.length >= prefix;
    var position = 0;
    try {
      while (position < entry.compressedSize && !done()) {
        final length = entry.compressedSize - position < chunkBytes
            ? entry.compressedSize - position
            : chunkBytes;
        final chunk = await _readExact(_source, dataOffset + position, length);
        position += length;
        filter.process(chunk, 0, chunk.length);
        for (
          List<int>? out;
          !done() && (out = filter.processed(flush: false)) != null;
        ) {
          take(out);
        }
      }
      if (prefix == null) {
        for (List<int>? out; (out = filter.processed(end: true)) != null;) {
          take(out);
        }
      }
    } on FormatException catch (error) {
      throw CbzFormatError(
        'The archive entry ${entry.name} cannot be inflated: ${error.message}',
      );
    } on FileSystemException catch (error) {
      throw CbzFormatError(
        'The archive entry ${entry.name} cannot be inflated: ${error.message}',
      );
    }
    final bytes = output.takeBytes();
    if (prefix != null) return bytes;
    if (bytes.length != declared) {
      throw CbzFormatError(
        'The archive entry ${entry.name} is shorter than it declares.',
      );
    }
    _checkCrc(entry, bytes);
    return bytes;
  }
}

const _imageExtensions = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'};
const _probeBytes = 64 * 1024;
const _probeChunkBytes = 16 * 1024;
const _chunkBytes = 256 * 1024;

/// Traditional (bit 0) and strong (bit 6) encryption.
const _encryptedFlags = 0x41;

final class _Entry {
  _Entry({
    required this.name,
    required this.nameBytes,
    required this.flags,
    required this.method,
    required this.crc,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localOffset,
    this.rarIndex,
  });

  final String name;
  final Uint8List nameBytes;
  final int flags;
  final int method;
  final int? crc;
  final int compressedSize;
  final int uncompressedSize;
  final int localOffset;
  final int? rarIndex;

  /// Where the next local record, or the central directory, starts: this
  /// entry's record and data must end by then.
  int end = 0;
}

void _admitEntry(_Entry entry, CbzLimits limits) {
  // RAR admission (including entries needed to replay a solid stream) is
  // performed by the decoder worker before the index is returned.
  if (entry.rarIndex != null) return;
  if (entry.method != 0 && entry.method != 8) {
    throw CbzFormatError(
      'The archive entry ${entry.name} uses an unsupported compression '
      'method (${entry.method}).',
    );
  }
  if (entry.uncompressedSize > limits.maxEntryBytes) {
    throw CbzLimitError(
      'The archive entry ${entry.name} is larger than '
      '${limits.maxEntryBytes} bytes.',
    );
  }
  if (entry.method == 0 && entry.compressedSize != entry.uncompressedSize) {
    throw CbzFormatError(
      'The stored archive entry ${entry.name} has inconsistent sizes.',
    );
  }
  if (entry.method == 8 &&
      entry.uncompressedSize >
          (entry.compressedSize < 1 ? 1 : entry.compressedSize) *
              limits.maxCompressionRatio) {
    throw CbzLimitError(
      'The archive entry ${entry.name} exceeds the compression ratio limit.',
    );
  }
}

void _checkCrc(_Entry entry, Uint8List bytes) {
  if (getCrc32(bytes) != entry.crc) {
    throw CbzFormatError('The archive entry ${entry.name} is damaged.');
  }
}

Future<TransferableTypedData> _bufferRar(CbzSource source) async {
  // Ranged previews enforce their own read budget. Buffer incrementally so
  // hitting that budget never allocates the entire remote archive first.
  final chunks = <Uint8List>[];
  for (var position = 0; position < source.size; position += _chunkBytes) {
    final remaining = source.size - position;
    chunks.add(
      await _readExact(
        source,
        position,
        remaining < _chunkBytes ? remaining : _chunkBytes,
      ),
    );
  }
  return TransferableTypedData.fromList(chunks);
}

Future<Uint8List> _readExact(CbzSource source, int position, int length) async {
  final buffer = Uint8List(length);
  var copied = 0;
  while (copied < length) {
    final view = Uint8List.sublistView(buffer, copied);
    final read = await source.read(view, position + copied, length - copied);
    if (read <= 0) {
      throw const CbzFormatError('The comic archive ends early.');
    }
    copied += read;
  }
  return buffer;
}

int _u16(Uint8List b, int o) => b[o] | (b[o + 1] << 8);
int _u32(Uint8List b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

/// An unsigned 64-bit field, which must fit in 53 bits: no archive this
/// engine admits has a larger size or offset.
int _u64(Uint8List b, int o) {
  final high = _u32(b, o + 4);
  if (high >= 0x200000) {
    throw const CbzFormatError('A ZIP64 size or offset is out of range.');
  }
  return _u32(b, o) + high * 0x100000000;
}

/// A local record's ZIP64 sizes, which its extra field holds both of.
({int uncompressed, int compressed}) _localZip64Sizes(
  Uint8List extra,
  String name,
) {
  var offset = 0;
  while (offset + 4 <= extra.length) {
    final id = _u16(extra, offset);
    final size = _u16(extra, offset + 2);
    final end = offset + 4 + size;
    if (end > extra.length) break;
    if (id == 0x0001 && size >= 16) {
      return (
        uncompressed: _u64(extra, offset + 4),
        compressed: _u64(extra, offset + 12),
      );
    }
    offset = end;
  }
  throw CbzFormatError('The ZIP64 sizes of $name are missing.');
}

bool _sameBytes(Uint8List b, int o, Uint8List expected) {
  for (var i = 0; i < expected.length; i++) {
    if (b[o + i] != expected[i]) return false;
  }
  return true;
}

/// A name in the archive: UTF-8 when flagged or valid, else code page 437.
String _decodeName(Uint8List bytes, int flags) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    if (flags & 0x800 != 0) {
      throw const CbzFormatError('An archive name is not valid UTF-8.');
    }
    return String.fromCharCodes([
      for (final byte in bytes)
        byte < 0x80 ? byte : _cp437High.codeUnitAt(byte - 0x80),
    ]);
  }
}

const _cp437High =
    'ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐'
    '└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u00A0';

/// The central directory's entries, read from the end of [source].
Future<List<_Entry>> _readDirectory(CbzSource source, CbzLimits limits) async {
  if (source.size < 22) {
    throw const CbzFormatError('The file is not a ZIP archive.');
  }
  final tailLength = source.size < 22 + 0xFFFF + 20
      ? source.size
      : 22 + 0xFFFF + 20;
  final tailStart = source.size - tailLength;
  final tail = await _readExact(source, tailStart, tailLength);
  // The record whose comment ends the file; else the last whose comment
  // fits, for archives with trailing bytes.
  var eocd = -1;
  for (var offset = tail.length - 22; offset >= 0; offset--) {
    if (_u32(tail, offset) != 0x06054b50) continue;
    final end = offset + 22 + _u16(tail, offset + 20);
    if (end == tail.length) {
      eocd = offset;
      break;
    }
    if (end < tail.length && eocd < 0) eocd = offset;
  }
  if (eocd < 0) throw const CbzFormatError('The file is not a ZIP archive.');
  var count = _u16(tail, eocd + 10);
  var directorySize = _u32(tail, eocd + 12);
  var directoryOffset = _u32(tail, eocd + 16);
  if (count == 0xFFFF ||
      directorySize == 0xFFFFFFFF ||
      directoryOffset == 0xFFFFFFFF) {
    final locator = eocd - 20;
    if (locator < 0 || _u32(tail, locator) != 0x07064b50) {
      throw const CbzFormatError('The ZIP64 directory has no locator.');
    }
    final recordOffset = _u64(tail, locator + 8);
    if (recordOffset > source.size - 56) {
      throw const CbzFormatError('The ZIP64 directory is out of range.');
    }
    final record = await _readExact(source, recordOffset, 56);
    if (_u32(record, 0) != 0x06064b50) {
      throw const CbzFormatError('The ZIP64 directory is damaged.');
    }
    count = _u64(record, 32);
    directorySize = _u64(record, 40);
    directoryOffset = _u64(record, 48);
  }
  if (count > limits.maxEntries) {
    throw CbzLimitError(
      'The comic archive has more than ${limits.maxEntries} entries.',
    );
  }
  if (directorySize > limits.maxDirectoryBytes) {
    throw CbzLimitError(
      'The comic archive directory is larger than '
      '${limits.maxDirectoryBytes} bytes.',
    );
  }
  if (directoryOffset > source.size ||
      directorySize > source.size - directoryOffset) {
    throw const CbzFormatError('The ZIP directory is out of range.');
  }
  final bytes = await _readExact(source, directoryOffset, directorySize);
  final entries = <_Entry>[];
  var offset = 0;
  for (var index = 0; index < count; index++) {
    if (offset + 46 > bytes.length || _u32(bytes, offset) != 0x02014b50) {
      throw const CbzFormatError('The ZIP directory ends early.');
    }
    final flags = _u16(bytes, offset + 8);
    final nameLength = _u16(bytes, offset + 28);
    final extraLength = _u16(bytes, offset + 30);
    final commentLength = _u16(bytes, offset + 32);
    final nameStart = offset + 46;
    final extraStart = nameStart + nameLength;
    final next = extraStart + extraLength + commentLength;
    if (next > bytes.length) {
      throw const CbzFormatError('The ZIP directory ends early.');
    }
    var uncompressed = _u32(bytes, offset + 24);
    var compressed = _u32(bytes, offset + 20);
    var localOffset = _u32(bytes, offset + 42);
    // ZIP64 sizes and offset, in that order, for each field that overflowed.
    // Each extra field must fit inside this record's extra block.
    final extraEnd = extraStart + extraLength;
    var extra = extraStart;
    while (extra + 4 <= extraEnd) {
      final id = _u16(bytes, extra);
      final size = _u16(bytes, extra + 2);
      final fieldEnd = extra + 4 + size;
      if (fieldEnd > extraEnd) {
        throw const CbzFormatError('The ZIP extra fields are damaged.');
      }
      if (id == 0x0001) {
        var field = extra + 4;
        int take(int value) {
          if (value != 0xFFFFFFFF) return value;
          if (field + 8 > fieldEnd) {
            throw const CbzFormatError('The ZIP64 entry fields are damaged.');
          }
          final wide = _u64(bytes, field);
          field += 8;
          return wide;
        }

        uncompressed = take(uncompressed);
        compressed = take(compressed);
        localOffset = take(localOffset);
      }
      extra = fieldEnd;
    }
    final nameBytes = Uint8List.sublistView(bytes, nameStart, extraStart);
    entries.add(
      _Entry(
        name: _decodeName(nameBytes, flags),
        nameBytes: nameBytes,
        flags: flags,
        method: _u16(bytes, offset + 10),
        crc: _u32(bytes, offset + 16),
        compressedSize: compressed,
        uncompressedSize: uncompressed,
        localOffset: localOffset,
      ),
    );
    offset = next;
  }
  // The directory holds exactly its listed entries, then at most a digital
  // signature: an unlisted record would hide an entry from every check.
  if (offset < bytes.length) {
    if (bytes.length - offset < 6 ||
        _u32(bytes, offset) != 0x05054b50 ||
        offset + 6 + _u16(bytes, offset + 4) != bytes.length) {
      throw const CbzFormatError(
        'The ZIP directory lists more than it counts.',
      );
    }
  }
  // Local records are distinct and in order: each ends before the next one,
  // or the directory, starts. Aliased or overlapping data is malformed.
  final physical = [...entries]
    ..sort((a, b) => a.localOffset.compareTo(b.localOffset));
  for (var i = 0; i < physical.length; i++) {
    final entry = physical[i];
    final end = i + 1 < physical.length
        ? physical[i + 1].localOffset
        : directoryOffset;
    if (entry.localOffset >= end ||
        entry.compressedSize >
            end - entry.localOffset - 30 - entry.nameBytes.length) {
      throw CbzFormatError('The archive entry ${entry.name} overlaps another.');
    }
    entry.end = end;
  }
  return entries;
}
