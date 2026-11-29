/// Canonical Huffman tables for RAR's compressed streams.
library;

import 'dart:typed_data';

import 'bit_input.dart';

const int _maxQuickBits = 9;

/// A canonical Huffman decoding table with a fast prefix table.
class HuffmanTable {
  factory HuffmanTable(int alphabetSize, {int? quickBits}) {
    final bits =
        quickBits ??
        (alphabetSize == 299 || alphabetSize == 306 ? _maxQuickBits : 6);
    return HuffmanTable._(alphabetSize, bits);
  }

  HuffmanTable._(this.alphabetSize, this.quickBits)
    : decodeNum = Uint16List(alphabetSize),
      quickLengths = Uint8List(1 << quickBits),
      quickSymbols = Uint16List(1 << quickBits);

  final int alphabetSize;

  /// Number of leading bits decoded by the fast table.
  final int quickBits;

  /// Left-aligned upper bound of the code range for each bit length.
  final Uint32List upperBounds = Uint32List(16);

  /// Index of the first symbol of each bit length in code order.
  final Uint32List firstIndex = Uint32List(16);

  /// Symbols ordered by (bit length, code).
  final Uint16List decodeNum;

  final Uint8List quickLengths;
  final Uint16List quickSymbols;

  /// Builds the table from per-symbol bit lengths; zero means unused.
  void build(Uint8List lengths) {
    final counts = Uint32List(16);
    for (var i = 0; i < alphabetSize; i++) {
      counts[lengths[i] & 0xF]++;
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
      if (length != 0) {
        decodeNum[positions[length]++] = symbol;
      }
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
}

/// Reads one symbol from [table].
int readSymbol(BitInput input, HuffmanTable table) {
  final prefix = input.getBits() & 0xFFFE;
  if (prefix < table.upperBounds[table.quickBits]) {
    final code = prefix >> (16 - table.quickBits);
    input.addBits(table.quickLengths[code]);
    return table.quickSymbols[code];
  }

  var length = 15;
  for (var candidate = table.quickBits + 1; candidate < 15; candidate++) {
    if (prefix < table.upperBounds[candidate]) {
      length = candidate;
      break;
    }
  }
  input.addBits(length);
  var distance = prefix - table.upperBounds[length - 1];
  distance >>= 16 - length;
  var position = table.firstIndex[length] + distance;
  if (position >= table.alphabetSize) position = 0;
  return table.decodeNum[position];
}
