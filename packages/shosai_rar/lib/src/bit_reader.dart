import 'dart:typed_data';

/// A source of bits that a Huffman decoder can consume.
abstract interface class BitSource {
  /// Reads the next [count] bits, most significant first.
  int read(int count);

  /// Returns the next [count] bits without consuming them.
  int peek(int count);

  /// Advances [count] bits without returning them.
  void skip(int count);

  /// Absolute position of the next unread bit.
  int get bitPosition;
}

/// MSB-first bit reader.
///
/// The next bit is the most significant unread bit of the current byte.
/// Reading past the end of the buffer yields zero bits, so a truncated stream
/// decodes deterministically and the caller decides whether that is an error.
class BitReader implements BitSource {
  BitReader(this._bytes, [this._bitPosition = 0]);

  final Uint8List _bytes;
  int _bitPosition;

  /// Absolute position of the next unread bit.
  @override
  int get bitPosition => _bitPosition;

  /// Number of bits that have not been read yet.
  int get bitsRemaining => _bytes.length * 8 - _bitPosition;

  /// Whether the next bit starts a byte.
  bool get isByteAligned => _bitPosition % 8 == 0;

  /// Reads the next [count] bits, most significant first.
  ///
  /// A read of 64 bits returns the raw bit pattern, which Dart represents as a
  /// signed integer; use unsigned shifts on it.
  @override
  int read(int count) {
    RangeError.checkValueInInterval(count, 0, 64, 'count');
    var value = 0;
    for (var bit = 0; bit < count; bit++) {
      value = (value << 1) | _nextBit();
    }
    return value;
  }

  /// Advances [count] bits without returning them.
  @override
  void skip(int count) {
    RangeError.checkNotNegative(count, 'count');
    _bitPosition += count;
  }

  /// Returns the next [count] bits without consuming them.
  @override
  int peek(int count) {
    RangeError.checkValueInInterval(count, 0, 64, 'count');
    final saved = _bitPosition;
    final value = read(count);
    _bitPosition = saved;
    return value;
  }

  /// Advances to the first bit of the next byte.
  void alignToByte() {
    final remainder = _bitPosition % 8;
    if (remainder != 0) _bitPosition += 8 - remainder;
  }

  int _nextBit() {
    final position = _bitPosition++;
    if (position >= _bytes.length * 8) return 0;
    return (_bytes[position >> 3] >> (7 - (position & 7))) & 1;
  }
}
