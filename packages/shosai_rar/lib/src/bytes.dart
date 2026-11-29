import 'dart:typed_data';

import 'errors.dart';

/// Little-endian cursor over a byte buffer.
///
/// Every read is bounds checked and reports a [RarCorruptException] instead of
/// a range error, so a malformed or truncated header fails closed.
class ByteCursor {
  ByteCursor(this._bytes) : _end = _bytes.length;

  final Uint8List _bytes;
  final int _end;
  int _offset = 0;

  /// Offset of the next byte, relative to the start of the buffer.
  int get offset => _offset;

  /// Bytes left before the end of the buffer.
  int get remaining => _end - _offset;

  bool get isAtEnd => _offset >= _end;

  int readByte() {
    if (_offset >= _end) {
      throw const RarCorruptException('a field is truncated');
    }
    return _bytes[_offset++];
  }

  int readUint16() {
    final bytes = readBytes(2);
    return bytes[0] | (bytes[1] << 8);
  }

  int readUint32() {
    final bytes = readBytes(4);
    return bytes[0] | (bytes[1] << 8) | (bytes[2] << 16) | (bytes[3] << 24);
  }

  int readUint64() {
    final low = readUint32();
    final high = readUint32();
    // Arithmetic rather than a shift: Dart bitwise operations are 32-bit on
    // the JavaScript target and would discard the high word there.
    return low + high * 0x100000000;
  }

  /// Reads a variable-length unsigned integer: seven data bits per byte, bit 7
  /// is the continuation flag, least-significant group first.
  int readVint() {
    var value = 0;
    var shift = 0;
    for (var count = 0; ; count++) {
      if (count == 10) {
        throw const RarCorruptException(
          'a variable-length integer is longer than ten bytes',
        );
      }
      final byte = readByte();
      if (count == 9 && byte != 0) {
        throw const RarCorruptException(
          'a variable-length integer overflows the supported range',
        );
      }
      value |= (byte & 0x7F) << shift;
      if (byte & 0x80 == 0) return value;
      shift += 7;
    }
  }

  /// Returns a view of the next [count] bytes without copying them.
  Uint8List readBytes(int count) {
    if (count < 0 || count > remaining) {
      throw const RarCorruptException('a field is truncated');
    }
    final bytes = Uint8List.sublistView(_bytes, _offset, _offset + count);
    _offset += count;
    return bytes;
  }

  /// Returns a cursor over the next [count] bytes and advances past them.
  ByteCursor take(int count) {
    final bytes = readBytes(count);
    return ByteCursor(bytes);
  }

  void skip(int count) {
    if (count < 0 || count > remaining) {
      throw const RarCorruptException('a field is truncated');
    }
    _offset += count;
  }
}
