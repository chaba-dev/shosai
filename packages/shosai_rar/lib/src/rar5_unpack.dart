import 'dart:typed_data';

import 'bit_reader.dart';
import 'entry_data.dart';
import 'errors.dart';
import 'huffman.dart';
import 'rar5_filters.dart';

const _maxFilterBytes = 0x400000;
const _maxFilters = 8192;

/// Decodes the compressed entries of a RAR 5.0 archive.
///
/// A non-solid entry starts a new solid stream. Entries with the solid flag
/// continue the window, alphabets, recent distances, and last length of the
/// entry before them, so the unpacker keeps that state between reads and
/// restarts the group when an earlier entry is requested. Sequential reads
/// therefore decode each entry once.
class Rar5Unpacker {
  Rar5Unpacker(this._entries);

  final List<EntryData> _entries;

  _SolidState? _state;
  int _group = -1;
  int _next = 0;

  /// Decodes the entry at [index].
  Uint8List read(int index) {
    var start = index;
    while (start > 0 && _entries[start].isSolid) {
      start--;
    }
    if (_state == null || _group != start || _next > index) {
      _state = _SolidState(_entries[start].dictionarySize);
      _group = start;
      _next = start;
    }
    Uint8List? decoded;
    while (_next <= index) {
      decoded = _decode(_entries[_next], _state!);
      _next++;
    }
    return decoded!;
  }

  Uint8List _decode(EntryData entry, _SolidState state) {
    if (entry.method == 0) return entry.readStored();
    final packed = entry.packedBytes();
    if (entry.size == 0 && packed.isEmpty) return Uint8List(0);

    final input = _PackedBits(packed);
    final output = Uint8List(entry.size);
    final filters = <Rar5Filter>[];
    final fileStart = state.produced;
    var written = 0;
    _ChunkHeader? chunk;

    bool atChunkEnd() {
      final current = chunk;
      if (current == null) return true;
      final lastByte = current.dataStart + current.size - 1;
      return input.bytePos > lastByte ||
          (input.bytePos == lastByte && input.bitPos >= current.trailingBits);
    }

    bool readChunkHeader() {
      final header = _ChunkHeader();
      input.alignToByte();
      final flags = input.read(8);
      final sizeBytes = ((flags >> 3) & 0x3) + 1;
      if (sizeBytes == 4) return false;
      header.trailingBits = (flags & 0x7) + 1;
      final savedCheck = input.read(8);
      var size = 0;
      for (var index = 0; index < sizeBytes; index++) {
        size |= input.read(8) << (8 * index);
      }
      final check = (0x5A ^ flags ^ size ^ (size >> 8) ^ (size >> 16)) & 0xFF;
      if (check != savedCheck) return false;
      header.dataStart = input.bytePos;
      if (size > packed.length - header.dataStart) {
        throw RarCorruptException(
          'a chunk payload extends past its packed data',
        );
      }
      header.size = size;
      header.last = flags & 0x40 != 0;
      header.hasAlphabets = flags & 0x80 != 0;
      chunk = header;
      return true;
    }

    bool readAlphabets() {
      final current = chunk!;
      if (!current.hasAlphabets) return state.mainTable != null;

      final lengthLengths = List<int>.filled(20, 0);
      var index = 0;
      while (index < 20) {
        final value = input.read(4);
        if (value != 15) {
          lengthLengths[index++] = value;
          continue;
        }
        final run = input.read(4);
        if (run == 0) {
          lengthLengths[index++] = 15;
          continue;
        }
        var zeros = run + 2;
        while (zeros-- > 0 && index < 20) {
          lengthLengths[index++] = 0;
        }
      }
      final lengthTable = RarHuffmanTable(20)
        ..build(Uint8List.fromList(lengthLengths));

      final distanceCount = entry.compressionVersion == 1 ? 80 : 64;
      final tableSize = 306 + distanceCount + 16 + 44;
      final lengths = Uint8List(tableSize);
      var position = 0;
      while (position < tableSize) {
        final number = lengthTable.decode(input);
        if (number < 16) {
          lengths[position++] = number;
        } else if (number < 18) {
          final count = number == 16 ? input.read(3) + 3 : input.read(7) + 11;
          if (position == 0) return false;
          var remaining = count;
          while (remaining-- > 0 && position < tableSize) {
            lengths[position] = lengths[position - 1];
            position++;
          }
        } else {
          final count = number == 18 ? input.read(3) + 3 : input.read(7) + 11;
          var remaining = count;
          while (remaining-- > 0 && position < tableSize) {
            lengths[position++] = 0;
          }
        }
      }

      var offset = 0;
      final mainEnd = offset + 306;
      state.mainTable = RarHuffmanTable(306)
        ..build(Uint8List.sublistView(lengths, offset, mainEnd));
      offset = mainEnd;
      final distanceEnd = offset + distanceCount;
      state.distanceTable = RarHuffmanTable(distanceCount)
        ..build(Uint8List.sublistView(lengths, offset, distanceEnd));
      offset = distanceEnd;
      final lowEnd = offset + 16;
      state.lowDistanceTable = RarHuffmanTable(16)
        ..build(Uint8List.sublistView(lengths, offset, lowEnd));
      offset = lowEnd;
      state.repeatLengthTable = RarHuffmanTable(44)
        ..build(Uint8List.sublistView(lengths, offset, tableSize));
      return true;
    }

    while (true) {
      if (atChunkEnd()) {
        if (chunk != null && chunk!.last) break;
        if (!readChunkHeader()) {
          throw RarCorruptException(
            '"${entry.name}" has an invalid or missing chunk header',
          );
        }
        if (!readAlphabets()) {
          throw RarCorruptException('"${entry.name}" has invalid alphabets');
        }
      }
      if (input.bytePos >= packed.length && chunk != null && !chunk!.last) {
        throw RarCorruptException('"${entry.name}" has no final chunk header');
      }

      final table = _mainTable(state, entry);
      // Literal-heavy streams (including compressed images) need only the
      // main table's short-code lookup. Keep positions local across a run,
      // then leave matches, long codes and the chunk tail to the full decoder.
      // Two untouched tail bytes ensure the fallback is still in this chunk.
      final literalEnd = chunk!.dataStart + chunk!.size - 2;
      final quickBits = table.quickBits;
      final mask = (1 << quickBits) - 1;
      final window = state.window;
      final windowSize = state.windowSize;
      final startWritten = written;
      final windowEnd = written + windowSize - state.position;
      final outputEnd = windowEnd < output.length ? windowEnd : output.length;
      var bytePosition = input.bytePos;
      var bitPosition = input.bitPos;
      while (bytePosition < literalEnd && written < outputEnd) {
        final word = (packed[bytePosition] << 8) | packed[bytePosition + 1];
        final code = (word >> (16 - quickBits - bitPosition)) & mask;
        final bits = table.quickLengths[code];
        if (bits > quickBits) break;
        final literal = table.quickSymbols[code];
        if (literal >= 256) break;
        final nextBit = bitPosition + bits;
        bytePosition += nextBit >> 3;
        bitPosition = nextBit & 7;
        output[written++] = literal;
      }
      input.bytePos = bytePosition;
      input.bitPos = bitPosition;
      final literalCount = written - startWritten;
      if (literalCount > 0) {
        final position = state.position;
        window.setRange(
          position,
          position + literalCount,
          output,
          startWritten,
        );
        state.position += literalCount;
        if (state.position == windowSize) state.position = 0;
        state.produced += literalCount;
      }

      final symbol = table.decode(input);
      if (symbol < 256) {
        _emit(state, output, written, symbol);
        written++;
        continue;
      }
      if (symbol == 256) {
        final filter = _readFilter(input, state, fileStart, entry);
        if (filter != null) {
          filters.add(filter);
          if (filters.length >= _maxFilters) {
            throw RarCorruptException('"${entry.name}" has too many filters');
          }
        }
        continue;
      }

      final int distance;
      final int length;
      var rememberDistance = true;
      if (symbol == 257) {
        if (state.lastLength == 0) {
          throw RarCorruptException(
            '"${entry.name}" repeats a match before any match',
          );
        }
        distance = state.recent[0];
        length = state.lastLength;
        rememberDistance = false;
      } else if (symbol < 262) {
        final index = symbol - 258;
        distance = state.recent[index];
        for (var position = index; position > 0; position--) {
          state.recent[position] = state.recent[position - 1];
        }
        state.recent[0] = distance;
        rememberDistance = false;
        length = _lengthFromSlot(
          input,
          _repeatLengthTable(state, entry).decode(input),
        );
        state.lastLength = length;
      } else {
        final slot = symbol - 262;
        var matchLength = _lengthFromSlot(input, slot);
        final distanceSlot = _distanceTable(state, entry).decode(input);
        var matchDistance = 1;
        if (distanceSlot < 4) {
          matchDistance += distanceSlot;
        } else {
          final extraBits = distanceSlot ~/ 2 - 1;
          matchDistance += (2 | (distanceSlot & 1)) << extraBits;
          if (extraBits >= 4) {
            if (extraBits > 4) {
              // Only the high bits above the low-distance nibble are stored;
              // the remaining distance comes from the low-distance alphabet.
              matchDistance += input.read(extraBits - 4) << 4;
            }
            matchDistance += _lowDistanceTable(state, entry).decode(input);
          } else {
            matchDistance += input.read(extraBits);
          }
        }
        if (matchDistance > 0x100) matchLength++;
        if (matchDistance > 0x2000) matchLength++;
        if (matchDistance > 0x40000) matchLength++;
        distance = matchDistance;
        length = matchLength;
        state.lastLength = matchLength;
      }

      final zeroFill =
          distance > state.windowSize ||
          (distance > state.produced && state.produced < state.windowSize);
      if (zeroFill) {
        for (var copied = 0; copied < length; copied++) {
          state.window[state.position] = 0;
          state.position++;
          if (state.position == state.windowSize) state.position = 0;
          state.produced++;
          if (written < output.length) output[written++] = 0;
        }
      } else {
        // A final match may run past the declared file size. Only the bytes
        // that belong to the file reach the output; the whole match still
        // advances the window, as it does in a solid stream.
        for (var copied = 0; copied < length; copied++) {
          var source = (state.position - distance) % state.windowSize;
          if (source < 0) source += state.windowSize;
          final value = state.window[source];
          state.window[state.position] = value;
          state.position++;
          if (state.position == state.windowSize) state.position = 0;
          state.produced++;
          if (written < output.length) output[written++] = value;
        }
      }
      if (rememberDistance) _remember(state, distance);
    }

    if (written < entry.size) {
      throw RarCorruptException(
        'the compressed stream of "${entry.name}" ends before its data',
      );
    }
    applyRar5Filters(output, filters);
    return output;
  }

  void _emit(_SolidState state, Uint8List output, int position, int byte) {
    state.window[state.position] = byte;
    state.position++;
    if (state.position == state.windowSize) state.position = 0;
    state.produced++;
    if (position < output.length) output[position] = byte;
  }

  void _remember(_SolidState state, int distance) {
    state.recent[3] = state.recent[2];
    state.recent[2] = state.recent[1];
    state.recent[1] = state.recent[0];
    state.recent[0] = distance;
  }

  int _lengthFromSlot(BitSource bits, int slot) {
    var length = 2;
    if (slot < 8) {
      length += slot;
    } else {
      final extraBits = slot ~/ 4 - 1;
      length += (4 | (slot & 0x3)) << extraBits;
      length += bits.read(extraBits);
    }
    return length;
  }

  Rar5Filter? _readFilter(
    BitSource bits,
    _SolidState state,
    int fileStart,
    EntryData entry,
  ) {
    final blockStart = _readFilterValue(bits);
    final blockLength = _readFilterValue(bits);
    final type = bits.read(3);
    final channels = type == 0 ? bits.read(5) + 1 : 1;
    if (blockLength > _maxFilterBytes) return null;
    // blockStart is relative to the current write position, not to the
    // circular window. Keep the absolute file offset so a block that starts
    // after the first window is not wrapped back into earlier bytes.
    final start = state.produced + blockStart - fileStart;
    if (start < 0 || start + blockLength > entry.size) {
      // A solid stream can carry filter records for data outside this file;
      // they affect only the window and are not applied to this file.
      return null;
    }
    return Rar5Filter(
      start: start,
      length: blockLength,
      type: type,
      channels: channels,
    );
  }

  int _readFilterValue(BitSource bits) {
    // The two-bit field stores the byte count minus one, and the value is
    // little-endian.
    final byteCount = bits.read(2) + 1;
    var value = 0;
    for (var index = 0; index < byteCount; index++) {
      value |= bits.read(8) << (8 * index);
    }
    return value;
  }

  RarHuffmanTable _mainTable(_SolidState state, EntryData entry) {
    final table = state.mainTable;
    if (table == null) {
      throw RarCorruptException('"${entry.name}" has no alphabet tables');
    }
    return table;
  }

  RarHuffmanTable _distanceTable(_SolidState state, EntryData entry) {
    final table = state.distanceTable;
    if (table == null) {
      throw RarCorruptException('"${entry.name}" has no distance alphabet');
    }
    return table;
  }

  RarHuffmanTable _lowDistanceTable(_SolidState state, EntryData entry) {
    final table = state.lowDistanceTable;
    if (table == null) {
      throw RarCorruptException('"${entry.name}" has no low distance alphabet');
    }
    return table;
  }

  RarHuffmanTable _repeatLengthTable(_SolidState state, EntryData entry) {
    final table = state.repeatLengthTable;
    if (table == null) {
      throw RarCorruptException(
        '"${entry.name}" has no repeat length alphabet',
      );
    }
    return table;
  }
}

/// Decoder state that survives across the files of a solid stream.
class _SolidState {
  _SolidState(this.windowSize) : window = Uint8List(windowSize);

  final int windowSize;
  final Uint8List window;
  int position = 0;
  int produced = 0;

  RarHuffmanTable? mainTable;
  RarHuffmanTable? distanceTable;
  RarHuffmanTable? lowDistanceTable;
  RarHuffmanTable? repeatLengthTable;
  final List<int> recent = [-1, -1, -1, -1];
  int lastLength = 0;
}

class _ChunkHeader {
  int dataStart = 0;
  int size = 0;
  int trailingBits = 0;
  bool last = false;
  bool hasAlphabets = false;
}

/// A bit reader over the whole packed file.
///
/// Chunk headers are byte-aligned, but a symbol or a table may read past the
/// end of its chunk; the reference decoder treats those reads as zero bits.
class _PackedBits implements BitSource {
  _PackedBits(this._bytes);

  final Uint8List _bytes;
  int bytePos = 0;
  int bitPos = 0;

  @override
  int get bitPosition => bytePos * 8 + bitPos;

  @override
  int read(int count) {
    RangeError.checkValueInInterval(count, 0, 64, 'count');
    var value = 0;
    for (var bit = 0; bit < count; bit++) {
      value = (value << 1) | _nextBit();
    }
    return value;
  }

  @override
  int peek(int count) {
    // Every Huffman symbol looks ahead 16 bits. Three bytes cover the
    // unaligned case; retain the zero-padded reader at the end of input.
    if (count == 16 && bytePos + 2 < _bytes.length) {
      final word =
          (_bytes[bytePos] << 16) |
          (_bytes[bytePos + 1] << 8) |
          _bytes[bytePos + 2];
      return (word >> (8 - bitPos)) & 0xffff;
    }
    RangeError.checkValueInInterval(count, 0, 64, 'count');
    final savedByte = bytePos;
    final savedBit = bitPos;
    final value = read(count);
    bytePos = savedByte;
    bitPos = savedBit;
    return value;
  }

  @override
  void skip(int count) {
    RangeError.checkNotNegative(count, 'count');
    final total = bitPos + count;
    bytePos += total >> 3;
    bitPos = total & 7;
  }

  void alignToByte() {
    if (bitPos != 0) {
      bytePos++;
      bitPos = 0;
    }
  }

  int _nextBit() {
    if (bytePos >= _bytes.length) return 0;
    final value = (_bytes[bytePos] >> (7 - bitPos)) & 1;
    bitPos++;
    if (bitPos == 8) {
      bitPos = 0;
      bytePos++;
    }
    return value;
  }
}
