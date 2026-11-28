import 'dart:typed_data';

import 'bit_reader.dart';
import 'errors.dart';

/// Canonical Huffman decoding table built from per-symbol code lengths.
///
/// Symbols are ordered by code length and then by symbol value, which is the
/// canonical code assignment used by the RAR streams.
class HuffmanTable {
  HuffmanTable._({
    required Uint32List counts,
    required Uint32List firstCode,
    required Uint32List firstIndex,
    required Uint32List symbols,
    required this.maxCodeLength,
  }) : _counts = counts,
       _firstCode = firstCode,
       _firstIndex = firstIndex,
       _symbols = symbols;

  /// Builds the table from a code length per symbol; zero means unused.
  factory HuffmanTable.fromLengths(List<int> lengths) {
    var maxLength = 0;
    for (final length in lengths) {
      if (length < 0) {
        throw const RarCorruptException('a Huffman code length is negative');
      }
      if (length > maxLength) maxLength = length;
    }

    final counts = Uint32List(maxLength + 1);
    for (final length in lengths) {
      if (length != 0) counts[length]++;
    }

    // The code space at the longest length must cover every symbol.
    var space = 1;
    for (var length = 1; length <= maxLength; length++) {
      space = (space << 1) - counts[length];
      if (space < 0) {
        throw const RarCorruptException('a Huffman table is oversubscribed');
      }
    }

    final firstCode = Uint32List(maxLength + 1);
    final firstIndex = Uint32List(maxLength + 1);
    final symbols = Uint32List(lengths.length);
    var code = 0;
    var index = 0;
    for (var length = 1; length <= maxLength; length++) {
      firstCode[length] = code;
      firstIndex[length] = index;
      code = (code + counts[length]) << 1;
      for (var symbol = 0; symbol < lengths.length; symbol++) {
        if (lengths[symbol] == length) symbols[index++] = symbol;
      }
    }

    return HuffmanTable._(
      counts: counts,
      firstCode: firstCode,
      firstIndex: firstIndex,
      symbols: symbols,
      maxCodeLength: maxLength,
    );
  }

  /// Longest code in the table, in bits.
  final int maxCodeLength;

  final Uint32List _counts;
  final Uint32List _firstCode;
  final Uint32List _firstIndex;
  final Uint32List _symbols;

  /// Decodes one symbol, most significant bit first.
  int decode(BitSource reader) {
    var code = 0;
    for (var length = 1; length <= maxCodeLength; length++) {
      code = (code << 1) | reader.read(1);
      final index = code - _firstCode[length];
      if (index >= 0 && index < _counts[length]) {
        return _symbols[_firstIndex[length] + index];
      }
    }
    throw const RarCorruptException(
      'a bit stream holds an invalid Huffman code',
    );
  }
}

/// Lenient canonical Huffman table used by RAR 5 compressed streams.
///
/// RAR's encoder can leave a final table slightly over-subscribed when a
/// chunk ends; the reference decoder still builds a usable table rather than
/// rejecting the stream. This table follows that construction.
class RarHuffmanTable {
  factory RarHuffmanTable(int alphabetSize) {
    final quickBits = (alphabetSize == 299 || alphabetSize == 306) ? 9 : 6;
    return RarHuffmanTable._(alphabetSize, quickBits);
  }

  RarHuffmanTable._(this.alphabetSize, this.quickBits)
    : decodeNum = Uint16List(alphabetSize),
      upperBounds = Uint32List(16),
      firstIndex = Uint32List(16),
      quickLengths = Uint8List(1 << quickBits),
      quickSymbols = Uint16List(1 << quickBits);

  final int alphabetSize;
  final int quickBits;
  final Uint16List decodeNum;
  final Uint32List upperBounds;
  final Uint32List firstIndex;
  final Uint8List quickLengths;
  final Uint16List quickSymbols;

  /// Builds the table from per-symbol bit lengths; zero means unused.
  void build(Uint8List lengths) {
    final counts = Uint32List(16);
    for (var index = 0; index < alphabetSize; index++) {
      counts[lengths[index] & 0xF]++;
    }
    counts[0] = 0;

    firstIndex[0] = 0;
    upperBounds[0] = 0;
    var limit = 0;
    for (var length = 1; length < 16; length++) {
      limit += counts[length];
      upperBounds[length] = limit << (16 - length);
      limit *= 2;
      firstIndex[length] = firstIndex[length - 1] + counts[length - 1];
    }

    final positions = Uint32List.fromList(firstIndex);
    for (var symbol = 0; symbol < alphabetSize; symbol++) {
      final length = lengths[symbol] & 0xF;
      if (length != 0) decodeNum[positions[length]++] = symbol;
    }

    final quickSize = 1 << quickBits;
    var currentLength = 1;
    for (var code = 0; code < quickSize; code++) {
      final prefix = code << (16 - quickBits);
      while (currentLength < 16 && prefix >= upperBounds[currentLength]) {
        currentLength++;
      }
      quickLengths[code] = currentLength;
      var distance = prefix - upperBounds[currentLength - 1];
      distance >>= 16 - currentLength;
      final position = currentLength < 16
          ? firstIndex[currentLength] + distance
          : alphabetSize;
      quickSymbols[code] = position < alphabetSize ? decodeNum[position] : 0;
    }
  }

  /// Decodes one symbol, most significant bit first.
  int decode(BitSource input) {
    final prefix = input.peek(16) & 0xFFFE;
    if (prefix < upperBounds[quickBits]) {
      final code = prefix >> (16 - quickBits);
      input.skip(quickLengths[code]);
      return quickSymbols[code];
    }

    var length = 15;
    for (var candidate = quickBits + 1; candidate < 15; candidate++) {
      if (prefix < upperBounds[candidate]) {
        length = candidate;
        break;
      }
    }
    input.skip(length);
    var distance = prefix - upperBounds[length - 1];
    distance >>= 16 - length;
    var position = firstIndex[length] + distance;
    if (position >= alphabetSize) position = 0;
    return decodeNum[position];
  }
}
