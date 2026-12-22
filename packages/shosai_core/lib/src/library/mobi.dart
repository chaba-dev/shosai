/// Metadata intake for standalone UTF-8 MOBI 6 and KF8 (MOBI 8).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../cancellation.dart';
import '../errors.dart';
import '../worker.dart';

enum MobiVariant { mobi6, kf8 }

typedef MobiMetadata = ({MobiVariant variant, String title, String? author});

typedef MobiText = ({MobiMetadata metadata, String text});

const _maxFileBytes = 32 * 1024 * 1024;
const _maxHeaderBytes = 1024 * 1024;
const _maxTextBytes = 16 * 1024 * 1024;
const _maxMetadataBytes = 16 * 1024;
const _malformed = CoreException.malformed('The Kindle book is malformed.');

/// Inspect a byte snapshot without decompressing, opening or interpreting its
/// content. The path supplies a title only when the metadata has none.
Future<MobiMetadata> inspectMobi(
  Uint8List bytes, {
  required String path,
  CancellationToken? cancellation,
}) => _readMobi(bytes, path, cancellation, (input, fallback) {
  final (metadata, _, _) = _inspect(input, fallback);
  return metadata;
});

/// Return the raw decoded text stream. This is untrusted markup, not a reader
/// chapter. KF8 in particular still requires flow and spine reconstruction.
Future<MobiText> decodeMobiText(
  Uint8List bytes, {
  required String path,
  CancellationToken? cancellation,
}) => _readMobi(bytes, path, cancellation, (input, fallback) {
  final (metadata, header, flags) = _inspect(input, fallback);
  return (metadata: metadata, text: _decode(input, header, flags));
});

Future<T> _readMobi<T>(
  Uint8List bytes,
  String path,
  CancellationToken? cancellation,
  T Function(Uint8List, String) read,
) async {
  cancellation.throwIfCancelled();
  if (bytes.length > _maxFileBytes) {
    throw const CoreException.limitExceeded('The Kindle file is too large.');
  }
  // Sending a typed-data view can copy its entire backing allocation.
  final input = bytes.buffer.lengthInBytes > _maxFileBytes
      ? Uint8List.fromList(bytes)
      : bytes;
  final fallback = p.basenameWithoutExtension(path).trim();
  return runCancellable(
    () => read(input, fallback),
    cancellation: cancellation,
  );
}

(MobiMetadata metadata, ByteData header, int flags) _inspect(
  Uint8List bytes,
  String fallback,
) {
  // The Palm database has a 78-byte header followed by eight-byte index
  // entries. The first two offsets bound record zero, independently of its
  // own claims about the MOBI and EXTH header lengths.
  if (bytes.length < 78) throw _malformed;
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(60) != 0x424f4f4b || // BOOK
      data.getUint32(64) != 0x4d4f4249) {
    // MOBI
    throw const CoreException(CoreErrorKind.unsupported, 'Not a Kindle book.');
  }
  if ((data.getUint16(32) & 1) != 0 || data.getUint32(72) != 0) {
    throw const CoreException(
      CoreErrorKind.unsupported,
      'The Palm database uses an unsupported record layout.',
    );
  }
  final count = data.getUint16(76);
  final tableEnd = 78 + 8 * count;
  if (count < 2 || tableEnd > bytes.length) throw _malformed;
  final first = data.getUint32(78);
  final second = data.getUint32(86);
  if (first < tableEnd || second > bytes.length || second - first < 16) {
    throw _malformed;
  }
  final record = ByteData.sublistView(bytes, first, second);
  if (record.getUint16(12) != 0) {
    throw const CoreException(
      CoreErrorKind.protected,
      'Encrypted or DRM-protected Kindle books are unsupported.',
    );
  }
  if (record.lengthInBytes > _maxHeaderBytes ||
      record.getUint32(4) > _maxTextBytes) {
    throw const CoreException.limitExceeded('The Kindle book is too large.');
  }
  var previous = first;
  for (var index = 1; index < count; index++) {
    final offset = data.getUint32(78 + index * 8);
    if (offset <= previous || offset >= bytes.length) throw _malformed;
    previous = offset;
  }
  final length = record.lengthInBytes;
  if (length < 40 || record.getUint32(16) != 0x4d4f4249) throw _malformed;
  final headerEnd = 16 + record.getUint32(20);
  if (headerEnd < 92 || headerEnd > length) throw _malformed;
  final variant = switch (record.getUint32(36)) {
    6 => MobiVariant.mobi6,
    8 => MobiVariant.kf8,
    _ => throw const CoreException(
      CoreErrorKind.unsupported,
      'Only MOBI 6 and Kindle Format 8 are supported.',
    ),
  };
  if (record.getUint32(28) != 65001) {
    throw const CoreException(
      CoreErrorKind.unsupported,
      'The Kindle book does not use UTF-8 text.',
    );
  }
  if (record.getUint16(0) case != 1 && != 2) {
    throw const CoreException(
      CoreErrorKind.unsupported,
      'The Kindle book uses unsupported text compression.',
    );
  }
  final textRecords = record.getUint16(8);
  if (textRecords == 0 || textRecords >= count || record.getUint32(4) == 0) {
    throw _malformed;
  }

  String? readText(int offset, int size) {
    if (size > _maxMetadataBytes) {
      throw const CoreException.limitExceeded('Kindle metadata is too large.');
    }
    final String text;
    try {
      text = utf8
          .decode(
            Uint8List.sublistView(bytes, first + offset, first + offset + size),
          )
          .trim();
    } on FormatException {
      throw _malformed;
    }
    if (text.contains('\u0000')) throw _malformed;
    return text.isEmpty ? null : text;
  }

  String? title;
  String? author;
  var metadataEnd = headerEnd;
  if (headerEnd >= 132 && (record.getUint32(128) & 0x40) != 0) {
    if (length - headerEnd < 12 || record.getUint32(headerEnd) != 0x45585448) {
      throw _malformed;
    }
    metadataEnd = headerEnd + record.getUint32(headerEnd + 4);
    if (metadataEnd < headerEnd + 12 || metadataEnd > length) throw _malformed;
    final entries = record.getUint32(headerEnd + 8);
    var cursor = headerEnd + 12;
    if (entries > (metadataEnd - cursor) ~/ 8) throw _malformed;
    for (var index = 0; index < entries; index++) {
      if (metadataEnd - cursor < 8) throw _malformed;
      final kind = record.getUint32(cursor);
      final size = record.getUint32(cursor + 4);
      if (size < 8 || size > metadataEnd - cursor) throw _malformed;
      if (kind == 121) {
        if (size != 12) throw _malformed;
        if (record.getUint32(cursor + 8) != 0xffffffff) {
          throw const CoreException(
            CoreErrorKind.unsupported,
            'Combined MOBI and KF8 editions are unsupported.',
          );
        }
      } else if (kind == 100) {
        author ??= readText(cursor + 8, size - 8);
      } else if (kind == 503) {
        title ??= readText(cursor + 8, size - 8);
      }
      cursor += size;
    }
    // Some writers include alignment padding in the EXTH length. The count
    // must account for every entry, including a combined edition's marker.
    final padding = metadataEnd - cursor;
    if (padding != 0 && (padding > 3 || (metadataEnd - headerEnd) % 4 != 0)) {
      throw _malformed;
    }
    while (cursor < metadataEnd) {
      if (record.getUint8(cursor++) != 0) throw _malformed;
    }
  }
  final nameOffset = record.getUint32(84);
  final nameLength = record.getUint32(88);
  if (nameLength != 0) {
    if (nameOffset < metadataEnd || nameOffset + nameLength > length) {
      throw _malformed;
    }
    title ??= readText(nameOffset, nameLength);
  }
  final metadata = (
    variant: variant,
    title: title ?? (fallback.isEmpty ? 'Untitled' : fallback),
    author: author,
  );
  final flags = headerEnd >= 244 ? record.getUint16(242) : 0;
  return (metadata, record, flags);
}

String _decode(Uint8List bytes, ByteData header, int flags) {
  final database = ByteData.sublistView(bytes);
  final records = database.getUint16(76);
  final compressed = header.getUint16(0) == 2;
  final textRecords = header.getUint16(8);
  final recordSize = header.getUint16(10);
  final textLength = header.getUint32(4);
  if (recordSize == 0 ||
      recordSize > 4096 ||
      textLength > recordSize * textRecords) {
    throw _malformed;
  }
  final text = Uint8List(textLength);
  var pos = 0;
  for (var index = 1; index <= textRecords; index++) {
    final start = database.getUint32(78 + index * 8);
    final end = index + 1 == records
        ? bytes.length
        : database.getUint32(78 + (index + 1) * 8);
    final payloadEnd = _withoutTrailer(bytes, start, end, flags);
    final capacity = textLength - pos;
    final limit = pos + (capacity < recordSize ? capacity : recordSize);
    if (compressed) {
      pos = _expand(bytes, start, payloadEnd, text, pos, limit);
    } else {
      final length = payloadEnd - start;
      if (length > limit - pos) throw _malformed;
      text.setRange(pos, pos + length, bytes, start);
      pos += length;
    }
  }
  if (pos != text.length) throw _malformed;
  try {
    return utf8.decode(text);
  } on FormatException {
    throw _malformed;
  }
}

int _withoutTrailer(Uint8List bytes, int start, int end, int flags) {
  // Each bit above bit 0 denotes one trailing entry, whose reverse varint
  // gives its full length including the varint itself. Skip without parsing
  // its contents. The low bit then denotes up to three overlap bytes plus
  // one byte containing that count.
  for (var entries = flags >> 1; entries != 0; entries >>= 1) {
    if ((entries & 1) == 0) continue;
    var size = 0;
    var terminated = false;
    for (var count = 0; count < 4 && end - 1 - count >= start; count++) {
      final byte = bytes[end - 1 - count];
      size |= (byte & 0x7f) << (7 * count);
      if ((byte & 0x80) == 0) continue;
      if (size < count + 1 || size > end - start) throw _malformed;
      end -= size;
      terminated = true;
      break;
    }
    if (!terminated) throw _malformed;
  }
  if ((flags & 1) != 0) {
    if (end <= start) throw _malformed;
    end -= (bytes[end - 1] & 3) + 1;
    if (end < start) throw _malformed;
  }
  return end;
}

int _expand(
  Uint8List bytes,
  int cursor,
  int end,
  Uint8List text,
  int pos,
  int limit,
) {
  final start = pos;
  while (cursor < end) {
    final token = bytes[cursor++];
    if (token >= 1 && token <= 8) {
      if (token > end - cursor || token > limit - pos) throw _malformed;
      text.setRange(pos, pos + token, bytes, cursor);
      cursor += token;
      pos += token;
    } else if (token < 0x80) {
      if (pos == limit) throw _malformed;
      text[pos++] = token;
    } else if (token < 0xc0) {
      if (cursor == end) throw _malformed;
      final pair = ((token & 0x3f) << 8) | bytes[cursor++];
      final distance = pair >> 3;
      final length = (pair & 7) + 3;
      if (distance == 0 || distance > pos - start || length > limit - pos) {
        throw _malformed;
      }
      for (var index = 0; index < length; index++, pos++) {
        text[pos] = text[pos - distance];
      }
    } else {
      if (limit - pos < 2) throw _malformed;
      text[pos++] = 32;
      text[pos++] = token ^ 0x80;
    }
  }
  return pos;
}
