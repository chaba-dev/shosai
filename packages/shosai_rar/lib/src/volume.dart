import 'dart:typed_data';

import 'errors.dart';
import 'types.dart';

/// Bounds-checked view of one volume's bytes.
class Volume {
  Volume(this.source) : length = source.length;

  final RarByteSource source;
  final int length;

  /// Returns [count] bytes at [offset], or reports corruption when the range
  /// does not lie inside this volume.
  Uint8List slice(int offset, int count) {
    if (offset < 0 || count < 0 || offset > length - count) {
      throw const RarCorruptException(
        'a block extends past the end of its volume',
      );
    }
    return source.read(offset, count);
  }

  int byteAt(int offset) => slice(offset, 1)[0];

  int uint32At(int offset) {
    final bytes = slice(offset, 4);
    return bytes[0] | (bytes[1] << 8) | (bytes[2] << 16) | (bytes[3] << 24);
  }
}
