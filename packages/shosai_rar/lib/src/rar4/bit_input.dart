/// MSB-first bit reader for RAR's compressed streams.
library;

import 'dart:typed_data';

class BitInput {
  BitInput(this.data);

  final Uint8List data;

  /// Current byte position.
  int bytePos = 0;

  /// Current bit position inside [bytePos], 0 (byte aligned) through 7.
  int bitPos = 0;

  int get byteLength => data.length;

  /// Returns the next 16 bits without consuming them, zero padded past the
  /// end of the buffer.
  int getBits() {
    final b0 = _byte(bytePos);
    final b1 = _byte(bytePos + 1);
    final b2 = _byte(bytePos + 2);
    final value = (b0 << 16) | (b1 << 8) | b2;
    return (value >> (8 - bitPos)) & 0xFFFF;
  }

  /// Returns the next 32 bits without consuming them.
  int getBits32() {
    final value =
        (_byte(bytePos) << 24) |
        (_byte(bytePos + 1) << 16) |
        (_byte(bytePos + 2) << 8) |
        _byte(bytePos + 3);
    final shifted = (value << bitPos) & 0xFFFFFFFF;
    return (shifted | (_byte(bytePos + 4) >> (8 - bitPos))) & 0xFFFFFFFF;
  }

  void addBits(int bits) {
    final total = bits + bitPos;
    bytePos += total >> 3;
    bitPos = total & 7;
  }

  void alignToByte() => addBits((8 - bitPos) & 7);

  /// True when the reader has consumed the whole buffer.
  bool get atEnd => bytePos >= data.length;

  /// True when [addBits] has consumed bits past the buffer.
  ///
  /// [getBits] may look ahead past the end and zero-pad, but a decoded symbol
  /// must not end beyond the available input.
  bool get overrun =>
      bytePos > data.length || (bytePos == data.length && bitPos > 0);

  int _byte(int index) => index >= 0 && index < data.length ? data[index] : 0;
}
