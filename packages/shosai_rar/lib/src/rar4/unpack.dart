/// RAR 3.x (RAR 4 archive) compressed-stream decoder.
///
/// The LZ path uses a 299-symbol literal alphabet, 60 distance slots, a
/// low-distance alphabet and a repeat-length alphabet. Blocks can switch
/// alphabets mid-stream, and the archiver can insert transform programs that
/// reverse its executable/image/audio pre-filters.
library;

import 'dart:typed_data';

import 'bit_input.dart';
import '../crc32.dart';
import '../errors.dart';
import 'huffman.dart';
import 'ppmd.dart';

const int _literalAlphabet = 299;
const int _distanceAlphabet = 60;
const int _lowDistanceAlphabet = 17;
const int _repeatAlphabet = 28;
const int _lengthAlphabet = 20;
const int _tableSize =
    _literalAlphabet +
    _distanceAlphabet +
    _lowDistanceAlphabet +
    _repeatAlphabet;
const int _maxTransforms = 8192;
const int _maxTransformChannels = 1024;

/// A PPMd stream may finish with a match that runs past the declared file
/// size, but an exhausted input must not keep producing output indefinitely.
const int _maxPpmdOverrun = 0x1000;

const List<int> _lengthBase = [
  0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 28, //
  32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224,
];
const List<int> _lengthBits = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, //
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5,
];
const List<int> _shortDistanceBase = [0, 4, 8, 16, 32, 64, 128, 192];
const List<int> _shortDistanceBits = [2, 2, 3, 4, 5, 6, 6, 6];
const List<int> _distanceLengthCounts = [
  4,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  14,
  0,
  12,
];

final List<int> _distanceBase = _buildDistanceBase();
final List<int> _distanceBits = _buildDistanceBits();

List<int> _buildDistanceBase() {
  final base = List<int>.filled(_distanceAlphabet, 0);
  var distance = 0;
  var bits = 0;
  var slot = 0;
  for (var i = 0; i < _distanceLengthCounts.length; i++, bits++) {
    for (var j = 0; j < _distanceLengthCounts[i]; j++, slot++) {
      base[slot] = distance;
      distance += 1 << bits;
    }
  }
  return base;
}

List<int> _buildDistanceBits() {
  final bits = List<int>.filled(_distanceAlphabet, 0);
  var length = 0;
  var slot = 0;
  for (var i = 0; i < _distanceLengthCounts.length; i++, length++) {
    for (var j = 0; j < _distanceLengthCounts[i]; j++, slot++) {
      bits[slot] = length;
    }
  }
  return bits;
}

class _Alphabets {
  final literals = HuffmanTable(_literalAlphabet);
  final distances = HuffmanTable(_distanceAlphabet);
  final lowDistances = HuffmanTable(_lowDistanceAlphabet);
  final repeats = HuffmanTable(_repeatAlphabet);
  final lengths = HuffmanTable(_lengthAlphabet);
}

class _Transform {
  _Transform(this.start, this.length, this.kind, this.parameters);

  final int start;
  final int length;
  final int kind;
  final List<int> parameters;
}

/// Persistent decoder state for one RAR 4 solid stream.
class Rar4Decoder {
  Rar4Decoder({required this.maxHistoryBytes});

  final int maxHistoryBytes;

  Uint8List? _history;
  int _historySize = 0;
  int _writePos = 0;
  int _produced = 0;
  bool _tablesReady = false;
  final _alphabets = _Alphabets();
  final Uint8List _previousTable = Uint8List(_tableSize);
  int _lastMatchLength = 0;
  final List<int> _recentDistances = [-1, -1, -1, -1];
  int _previousLowDistance = 0;
  int _lowDistanceRepeats = 0;
  Ppmd7Model? _ppmdModel;
  PpmdRarRangeDecoder? _ppmdRange;
  bool _ppmdActive = false;
  int _ppmdEscape = 2;
  int _ppmdMemSize = 0;

  final List<int> _filterKinds = [];
  final List<int> _filterLengths = [];
  int _lastFilter = 0;

  /// Decodes one file from [packed].
  Uint8List decode({
    required Uint8List packed,
    required int unpackedSize,
    required int windowSize,
    required bool solid,
  }) {
    final historySize = windowSize < 0x10000 ? 0x10000 : windowSize;
    if (historySize > maxHistoryBytes) {
      throw RarLimitException(
        'RAR4 dictionary of $historySize bytes exceeds the '
        '$maxHistoryBytes-byte limit',
      );
    }
    if (!solid || _history == null) {
      _historySize = historySize;
      _history = Uint8List(_historySize);
      _writePos = 0;
      _produced = 0;
      _tablesReady = false;
      _lastMatchLength = 0;
      _recentDistances.setAll(0, [-1, -1, -1, -1]);
      _previousTable.fillRange(0, _previousTable.length, 0);
      _previousLowDistance = 0;
      _lowDistanceRepeats = 0;
      _ppmdModel = null;
      _ppmdRange = null;
      _ppmdActive = false;
      _ppmdEscape = 2;
      _ppmdMemSize = 0;
      _filterKinds.clear();
      _filterLengths.clear();
      _lastFilter = 0;
    } else if (_historySize != historySize) {
      throw const RarCorruptException(
        'RAR4 solid stream changed its dictionary size',
      );
    }

    final output = Uint8List(unpackedSize);
    final transforms = <_Transform>[];
    final input = BitInput(packed);
    final mask = _historySize - 1;
    final history = _history!;
    final producedAtStart = _produced;
    var outPos = 0;
    var decodedBytes = 0;

    void emitByte(int value) {
      history[_writePos] = value;
      _writePos = (_writePos + 1) & mask;
      if (outPos < output.length) output[outPos++] = value;
      decodedBytes++;
    }

    void copyMatch(int length, int distance) {
      if (distance <= 0) {
        throw const RarCorruptException('RAR4 match with zero distance');
      }
      var source = (_writePos - distance) & mask;
      // History becomes available as bytes are produced, including across a
      // wrap within the current file. Do not wait until the file ends to
      // notice that the window is full.
      final available = _produced + decodedBytes;
      if (distance > available &&
          (distance > _historySize || available < _historySize)) {
        for (var i = 0; i < length; i++) {
          history[_writePos] = 0;
          _writePos = (_writePos + 1) & mask;
          if (outPos < output.length) output[outPos++] = 0;
        }
        decodedBytes += length;
        return;
      }
      for (var i = 0; i < length; i++) {
        final value = history[source];
        history[_writePos] = value;
        if (outPos < output.length) output[outPos++] = value;
        source = (source + 1) & mask;
        _writePos = (_writePos + 1) & mask;
      }
      decodedBytes += length;
    }

    int readPpmdByte() {
      if (input.bytePos >= input.byteLength) return 0;
      final value = input.getBits() >> 8;
      input.addBits(8);
      return value;
    }

    bool readPpmdHeader() {
      final flags = (input.getBits() >> 9) & 0x7F;
      input.addBits(7);
      if (flags & 0x20 != 0) {
        _ppmdMemSize = (readPpmdByte() + 1) << 20;
      }
      if (flags & 0x40 != 0) _ppmdEscape = readPpmdByte();

      final range = PpmdRarRangeDecoder(readPpmdByte);
      if (flags & 0x20 != 0) {
        var maxOrder = (flags & 0x1F) + 1;
        if (maxOrder > 16) maxOrder = 16 + (maxOrder - 16) * 3;
        if (maxOrder <= 1) return false;
        if (_ppmdMemSize <= 0 || _ppmdMemSize > maxHistoryBytes) {
          throw RarLimitException(
            'RAR4 PPMd model of $_ppmdMemSize bytes exceeds the '
            '$maxHistoryBytes-byte limit',
          );
        }
        final model = Ppmd7Model();
        if (!model.alloc(_ppmdMemSize) || !range.init()) return false;
        model.init(maxOrder);
        if (flags & 0x40 != 0) model.initEsc = _ppmdEscape;
        _ppmdModel = model;
      } else {
        if (_ppmdModel == null || !range.init()) return false;
      }
      _ppmdRange = range;
      _ppmdActive = true;
      // The next solid file reads its own PPMd block header. LZ table state
      // is tracked separately by the reference decoder; this decoder uses
      // one flag for both and must force the block header to be read.
      _tablesReady = false;
      return true;
    }

    int readPpmdSymbol() {
      try {
        return _ppmdModel!.decodeSymbol(_ppmdRange!);
      } on PpmdError catch (error) {
        throw RarCorruptException('RAR4 PPMd: ${error.message}');
      } on RangeError {
        throw const RarCorruptException('RAR4 PPMd: corrupt model state');
      }
    }

    bool readAlphabets() {
      input.alignToByte();
      final header = input.getBits();
      if ((header & 0x8000) != 0) {
        input.addBits(1);
        return readPpmdHeader();
      }
      _ppmdActive = false;
      if ((header & 0x4000) == 0) {
        _previousTable.fillRange(0, _previousTable.length, 0);
      }
      input.addBits(2);
      _previousLowDistance = 0;
      _lowDistanceRepeats = 0;

      final codeLengths = Uint8List(_lengthAlphabet);
      for (var i = 0; i < _lengthAlphabet; i++) {
        var length = input.getBits() >> 12;
        input.addBits(4);
        if (length == 15) {
          var zeros = input.getBits() >> 12;
          input.addBits(4);
          if (zeros == 0) {
            codeLengths[i] = 15;
          } else {
            zeros += 2;
            while (zeros-- > 0 && i < _lengthAlphabet) {
              codeLengths[i++] = 0;
            }
            i--;
          }
        } else {
          codeLengths[i] = length;
        }
      }
      _alphabets.lengths.build(codeLengths);

      final table = Uint8List(_tableSize);
      var index = 0;
      while (index < _tableSize) {
        final number = readSymbol(input, _alphabets.lengths);
        if (number < 16) {
          table[index] = (number + _previousTable[index]) & 0xF;
          index++;
        } else if (number < 18) {
          final count = number == 16
              ? (input.getBits() >> 13) + 3
              : (input.getBits() >> 9) + 11;
          input.addBits(number == 16 ? 3 : 7);
          if (index == 0) return false;
          var remaining = count;
          while (remaining-- > 0 && index < _tableSize) {
            table[index] = table[index - 1];
            index++;
          }
        } else {
          final count = number == 18
              ? (input.getBits() >> 13) + 3
              : (input.getBits() >> 9) + 11;
          input.addBits(number == 18 ? 3 : 7);
          var remaining = count;
          while (remaining-- > 0 && index < _tableSize) {
            table[index++] = 0;
          }
        }
      }

      _alphabets.literals.build(
        Uint8List.sublistView(table, 0, _literalAlphabet),
      );
      _alphabets.distances.build(
        Uint8List.sublistView(
          table,
          _literalAlphabet,
          _literalAlphabet + _distanceAlphabet,
        ),
      );
      _alphabets.lowDistances.build(
        Uint8List.sublistView(
          table,
          _literalAlphabet + _distanceAlphabet,
          _literalAlphabet + _distanceAlphabet + _lowDistanceAlphabet,
        ),
      );
      _alphabets.repeats.build(
        Uint8List.sublistView(
          table,
          _literalAlphabet + _distanceAlphabet + _lowDistanceAlphabet,
          _tableSize,
        ),
      );
      _previousTable.setAll(0, table);
      _tablesReady = true;
      return true;
    }

    int decodePpmdStep() {
      final symbol = readPpmdSymbol();
      if (symbol != _ppmdEscape) {
        emitByte(symbol);
        return 0;
      }
      switch (readPpmdSymbol()) {
        case 0:
          if (!readAlphabets()) {
            throw const RarCorruptException('RAR4 PPMd block is invalid');
          }
          return 0;
        case 1:
          emitByte(_ppmdEscape);
          return 0;
        case 2:
          return 2;
        case 3:
          throw const RarUnsupportedException(
            'RAR4 PPMd embedded filters are not supported',
          );
        case 4:
          var offset = 0;
          for (var index = 2; index >= 0; index--) {
            offset |= readPpmdSymbol() << (index * 8);
          }
          copyMatch(readPpmdSymbol() + 32, offset + 2);
          return 0;
        case 5:
          copyMatch(readPpmdSymbol() + 4, 1);
          return 0;
        default:
          emitByte(_ppmdEscape);
          return 0;
      }
    }

    int readLength(int symbol) {
      final index = symbol - 271;
      var length = _lengthBase[index] + 3;
      final bits = _lengthBits[index];
      if (bits > 0) {
        length += input.getBits() >> (16 - bits);
        input.addBits(bits);
      }
      return length;
    }

    int readDistance() {
      final slot = readSymbol(input, _alphabets.distances);
      var distance = _distanceBase[slot] + 1;
      final bits = _distanceBits[slot];
      if (bits > 0) {
        if (slot > 9) {
          if (bits > 4) {
            distance += (input.getBits() >> (20 - bits)) << 4;
            input.addBits(bits - 4);
          }
          if (_lowDistanceRepeats > 0) {
            _lowDistanceRepeats--;
            distance += _previousLowDistance;
          } else {
            final low = readSymbol(input, _alphabets.lowDistances);
            if (low == 16) {
              _lowDistanceRepeats = 15;
              distance += _previousLowDistance;
            } else {
              distance += low;
              _previousLowDistance = low;
            }
          }
        } else {
          distance += input.getBits() >> (16 - bits);
          input.addBits(bits);
        }
      }
      return distance;
    }

    void addVmCode(int first, Uint8List code) {
      final codeInput = BitInput(code);
      void checkCodeInput() {
        if (codeInput.overrun) {
          throw const RarCorruptException(
            'RAR4 filter record consumed past its input',
          );
        }
      }

      var filterPosition = _lastFilter;
      if ((first & 0x80) != 0) {
        final position = readVmField(codeInput);
        if (position == 0) {
          _filterKinds.clear();
          _filterLengths.clear();
          _lastFilter = 0;
          filterPosition = 0;
        } else {
          filterPosition = position - 1;
        }
      }
      if (filterPosition > _filterKinds.length) {
        throw const RarCorruptException('RAR4 filter index is invalid');
      }
      _lastFilter = filterPosition;

      var blockStart = readVmField(codeInput);
      if ((first & 0x40) != 0) blockStart += 258;
      int blockLength;
      if ((first & 0x20) != 0) {
        blockLength = readVmField(codeInput);
        if (filterPosition < _filterLengths.length) {
          _filterLengths[filterPosition] = blockLength;
        }
      } else {
        blockLength = filterPosition < _filterLengths.length
            ? _filterLengths[filterPosition]
            : 0;
      }

      final parameters = List<int>.filled(7, 0);
      parameters[4] = blockLength;
      if ((first & 0x10) != 0) {
        final maskBits = codeInput.getBits() >> 9;
        codeInput.addBits(7);
        for (var i = 0; i < 7; i++) {
          if ((maskBits & (1 << i)) != 0) {
            parameters[i] = readVmField(codeInput);
          }
        }
      }

      int kind;
      if (filterPosition == _filterKinds.length) {
        final codeSize = readVmField(codeInput);
        if (codeSize == 0 || codeSize >= 0x10000) {
          throw const RarCorruptException('RAR4 filter program is invalid');
        }
        final program = Uint8List(codeSize);
        for (var i = 0; i < codeSize; i++) {
          program[i] = codeInput.getBits() >> 8;
          codeInput.addBits(8);
        }
        kind = _identifyTransform(program);
        _filterKinds.add(kind);
        _filterLengths.add(blockLength);
        _lastFilter = filterPosition;
      } else {
        kind = _filterKinds[filterPosition];
      }

      if (blockLength <= 0) {
        checkCodeInput();
        return;
      }
      // blockStart is relative to the current write position, not to the
      // circular window. Keep the absolute file offset so a block that starts
      // after the first window is not wrapped back into earlier bytes.
      final start = _produced + decodedBytes + blockStart - producedAtStart;
      if (start >= 0 && start <= output.length - blockLength) {
        transforms.add(_Transform(start, blockLength, kind, parameters));
      }
      if (transforms.length >= _maxTransforms) {
        throw const RarCorruptException('RAR4 transform queue overflow');
      }
      checkCodeInput();
    }

    void readVmCode() {
      final first = input.getBits() >> 8;
      input.addBits(8);
      var length = (first & 7) + 1;
      if (length == 7) {
        length = (input.getBits() >> 8) + 7;
        input.addBits(8);
      } else if (length == 8) {
        length = input.getBits();
        input.addBits(16);
      }
      if (length == 0) return;
      final code = Uint8List(length);
      for (var i = 0; i < length; i++) {
        code[i] = input.getBits() >> 8;
        input.addBits(8);
      }
      addVmCode(first, code);
      if (input.overrun) {
        throw const RarCorruptException(
          'RAR4 filter record consumed past the stream',
        );
      }
    }

    if (!solid || !_tablesReady) {
      if (!readAlphabets()) {
        throw const RarCorruptException('RAR4 block alphabets are invalid');
      }
    }

    var finished = false;
    var sawEnd = false;
    while (!finished) {
      if (_ppmdActive) {
        final before = decodedBytes;
        if (decodePpmdStep() == 2) {
          finished = true;
          sawEnd = true;
          break;
        }
        if (decodedBytes > output.length + _maxPpmdOverrun) {
          throw const RarCorruptException(
            'RAR4 PPMd output exceeds its declared size',
          );
        }
        if (decodedBytes == before && input.atEnd) {
          throw const RarCorruptException(
            'RAR4 PPMd stream ended before its end-of-file symbol',
          );
        }
        continue;
      }
      if (input.overrun) {
        throw const RarCorruptException('RAR4 stream consumed past its input');
      }
      if (input.atEnd) {
        throw const RarCorruptException(
          'RAR4 stream ended before its end-of-file symbol',
        );
      }
      final symbol = readSymbol(input, _alphabets.literals);
      if (symbol < 256) {
        emitByte(symbol);
        continue;
      }
      if (symbol >= 271) {
        var length = readLength(symbol);
        var distance = readDistance();
        if (distance >= 0x2000) {
          length++;
          if (distance >= 0x40000) length++;
        }
        _rememberDistance(distance);
        _lastMatchLength = length;
        copyMatch(length, distance);
        continue;
      }
      if (symbol == 256) {
        final bitField = input.getBits();
        if ((bitField & 0x8000) != 0) {
          input.addBits(1);
          if (!readAlphabets()) {
            throw const RarCorruptException('RAR4 block alphabets are invalid');
          }
          continue;
        }
        final newTable = (bitField & 0x4000) != 0;
        input.addBits(2);
        _tablesReady = !newTable;
        finished = true;
        sawEnd = true;
        break;
      }
      if (symbol == 257) {
        readVmCode();
        continue;
      }
      if (symbol == 258) {
        if (_lastMatchLength != 0) {
          copyMatch(_lastMatchLength, _recentDistances[0]);
        }
        continue;
      }
      if (symbol < 263) {
        final distanceIndex = symbol - 259;
        final distance = _recentDistances[distanceIndex];
        for (var i = distanceIndex; i > 0; i--) {
          _recentDistances[i] = _recentDistances[i - 1];
        }
        _recentDistances[0] = distance;
        final lengthSymbol = readSymbol(input, _alphabets.repeats);
        var length = _lengthBase[lengthSymbol] + 2;
        final bits = _lengthBits[lengthSymbol];
        if (bits > 0) {
          length += input.getBits() >> (16 - bits);
          input.addBits(bits);
        }
        _lastMatchLength = length;
        copyMatch(length, distance);
        continue;
      }
      final shortIndex = symbol - 263;
      var distance = _shortDistanceBase[shortIndex] + 1;
      final bits = _shortDistanceBits[shortIndex];
      if (bits > 0) {
        distance += input.getBits() >> (16 - bits);
        input.addBits(bits);
      }
      _rememberDistance(distance);
      _lastMatchLength = 2;
      copyMatch(2, distance);
    }

    if (!sawEnd) {
      throw const RarCorruptException(
        'RAR4 stream ended before its end-of-file symbol',
      );
    }
    if (input.overrun) {
      throw const RarCorruptException('RAR4 stream consumed past its input');
    }

    for (final transform in transforms) {
      _applyTransform(output, transform);
    }

    _produced += decodedBytes;
    return outPos == output.length
        ? output
        : Uint8List.sublistView(output, 0, outPos);
  }

  void _rememberDistance(int distance) {
    _recentDistances[3] = _recentDistances[2];
    _recentDistances[2] = _recentDistances[1];
    _recentDistances[1] = _recentDistances[0];
    _recentDistances[0] = distance;
  }

  static int readVmField(BitInput input) {
    final data = input.getBits();
    switch (data & 0xC000) {
      case 0:
        input.addBits(6);
        return (data >> 10) & 0xF;
      case 0x4000:
        if ((data & 0x3C00) == 0) {
          input.addBits(14);
          return 0xFFFFFF00 | ((data >> 2) & 0xFF);
        }
        input.addBits(10);
        return (data >> 6) & 0xFF;
      case 0x8000:
        input.addBits(2);
        final value = input.getBits();
        input.addBits(16);
        return value;
      default:
        input.addBits(2);
        var value = input.getBits() << 16;
        input.addBits(16);
        value |= input.getBits();
        input.addBits(16);
        return value;
    }
  }

  static int _identifyTransform(Uint8List program) {
    if (program.isEmpty) {
      throw const RarCorruptException('RAR4 filter program is empty');
    }
    var checksum = 0;
    for (var i = 1; i < program.length; i++) {
      checksum ^= program[i];
    }
    if (checksum != program[0]) {
      throw const RarCorruptException('RAR4 filter program checksum mismatch');
    }
    final crc = crc32Of(program);
    switch (crc) {
      case 0xAD576887:
        if (program.length == 53) return 1; // E8
      case 0x3CD7E57E:
        if (program.length == 57) return 2; // E8/E9
      case 0x3769893F:
        if (program.length == 120) return 3; // Itanium
      case 0x0E06077D:
        if (program.length == 29) return 4; // Delta
      case 0x1C2C5DC8:
        if (program.length == 149) return 5; // RGB
      case 0xBC85E701:
        if (program.length == 216) return 6; // Audio
    }
    throw const RarUnsupportedException(
      'RAR4 archive uses an unknown filter program',
    );
  }

  static void _applyTransform(Uint8List data, _Transform transform) {
    final start = transform.start;
    final length = transform.length;
    switch (transform.kind) {
      case 1:
      case 2:
        _undoE8(data, start, length, transform.kind == 2);
      case 3:
        throw const RarUnsupportedException(
          'RAR4 Itanium filter is not supported',
        );
      case 4:
        _undoDelta(data, start, length, transform.parameters[0]);
      case 5:
        _undoRgb(
          data,
          start,
          length,
          transform.parameters[0],
          transform.parameters[1],
        );
      case 6:
        _undoAudio(data, start, length, transform.parameters[0]);
    }
  }

  static void _undoE8(Uint8List data, int start, int length, bool includeE9) {
    final fileOffset = start;
    final compare = includeE9 ? 0xE9 : 0xE8;
    var position = 0;
    while (position + 4 < length) {
      final current = data[start + position];
      position++;
      if (current == 0xE8 || current == compare) {
        final offset = (position + fileOffset) % 0x1000000;
        var address =
            data[start + position] |
            (data[start + position + 1] << 8) |
            (data[start + position + 2] << 16) |
            (data[start + position + 3] << 24);
        address &= 0xFFFFFFFF;
        if ((address & 0x80000000) != 0) {
          if (((address + offset) & 0x80000000) == 0) {
            address = (address + 0x1000000) & 0xFFFFFFFF;
          }
        } else if (((address - 0x1000000) & 0x80000000) != 0) {
          address = (address - offset) & 0xFFFFFFFF;
        }
        data[start + position] = address & 0xFF;
        data[start + position + 1] = (address >> 8) & 0xFF;
        data[start + position + 2] = (address >> 16) & 0xFF;
        data[start + position + 3] = (address >> 24) & 0xFF;
        position += 4;
      }
    }
  }

  static void _undoDelta(Uint8List data, int start, int length, int channels) {
    if (channels <= 0 || channels > _maxTransformChannels) {
      throw const RarCorruptException('RAR4 delta filter has bad channels');
    }
    final source = Uint8List.fromList(
      Uint8List.sublistView(data, start, start + length),
    );
    var sourcePos = 0;
    for (var channel = 0; channel < channels; channel++) {
      var previous = 0;
      for (var dest = channel; dest < length; dest += channels) {
        previous = (previous - source[sourcePos++]) & 0xFF;
        data[start + dest] = previous;
      }
    }
  }

  static void _undoRgb(
    Uint8List data,
    int start,
    int length,
    int widthParameter,
    int redPosition,
  ) {
    if (widthParameter < 3) {
      throw const RarCorruptException('RAR4 RGB filter parameters are invalid');
    }
    final width = widthParameter - 3;
    if (length < 3 || width > length || redPosition > 2) {
      throw const RarCorruptException('RAR4 RGB filter parameters are invalid');
    }
    final source = Uint8List.fromList(
      Uint8List.sublistView(data, start, start + length),
    );
    final dest = Uint8List(length);
    var sourcePos = 0;
    for (var channel = 0; channel < 3; channel++) {
      var previous = 0;
      for (var i = channel; i < length; i += 3) {
        int predicted;
        if (i >= width + 3) {
          final upper = dest[i - width];
          final upperLeft = dest[i - width - 3];
          predicted = previous + upper - upperLeft;
          final pa = (predicted - previous).abs();
          final pb = (predicted - upper).abs();
          final pc = (predicted - upperLeft).abs();
          if (pa <= pb && pa <= pc) {
            predicted = previous;
          } else if (pb <= pc) {
            predicted = upper;
          } else {
            predicted = upperLeft;
          }
        } else {
          predicted = previous;
        }
        previous = dest[i] = (predicted - source[sourcePos++]) & 0xFF;
      }
    }
    for (var i = redPosition; i < length - 2; i += 3) {
      final green = dest[i + 1];
      dest[i] = (dest[i] + green) & 0xFF;
      dest[i + 2] = (dest[i + 2] + green) & 0xFF;
    }
    data.setRange(start, start + length, dest);
  }

  static void _undoAudio(Uint8List data, int start, int length, int channels) {
    if (channels <= 0 || channels > 128) {
      throw const RarCorruptException('RAR4 audio filter has bad channels');
    }
    final source = Uint8List.fromList(
      Uint8List.sublistView(data, start, start + length),
    );
    final dest = Uint8List(length);
    var sourcePos = 0;
    for (var channel = 0; channel < channels; channel++) {
      var previous = 0;
      var previousDelta = 0;
      final differences = List<int>.filled(7, 0);
      var d1 = 0;
      var d2 = 0;
      var d3 = 0;
      var k1 = 0;
      var k2 = 0;
      var k3 = 0;
      var byteCount = 0;
      for (var i = channel; i < length; i += channels, byteCount++) {
        d3 = d2;
        d2 = previousDelta - d1;
        d1 = previousDelta;
        var predicted = 8 * previous + k1 * d1 + k2 * d2 + k3 * d3;
        predicted = (predicted >> 3) & 0xFF;
        final current = source[sourcePos++];
        predicted -= current;
        dest[i] = predicted & 0xFF;
        previousDelta = _signedByte((predicted & 0xFF) - previous);
        previous = predicted & 0xFF;

        // Use multiplication rather than a bit shift: dart2js treats the
        // shifted negative value as unsigned when optimizing this path.
        final delta = _signedByte(current) * 8;
        differences[0] += delta.abs();
        differences[1] += (delta - d1).abs();
        differences[2] += (delta + d1).abs();
        differences[3] += (delta - d2).abs();
        differences[4] += (delta + d2).abs();
        differences[5] += (delta - d3).abs();
        differences[6] += (delta + d3).abs();

        if ((byteCount & 0x1F) == 0) {
          var minDifference = differences[0];
          var minIndex = 0;
          differences[0] = 0;
          for (var j = 1; j < 7; j++) {
            if (differences[j] < minDifference) {
              minDifference = differences[j];
              minIndex = j;
            }
            differences[j] = 0;
          }
          switch (minIndex) {
            case 1:
              if (k1 >= -16) k1--;
            case 2:
              if (k1 < 16) k1++;
            case 3:
              if (k2 >= -16) k2--;
            case 4:
              if (k2 < 16) k2++;
            case 5:
              if (k3 >= -16) k3--;
            case 6:
              if (k3 < 16) k3++;
          }
        }
      }
    }
    data.setRange(start, start + length, dest);
  }

  static int _signedByte(int value) {
    final byte = value & 0xFF;
    return byte >= 0x80 ? byte - 0x100 : byte;
  }
}
