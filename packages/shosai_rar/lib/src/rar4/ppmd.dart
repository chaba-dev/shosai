/// PPMd variant H model and the RAR range decoder.
///
/// This is an independent Dart implementation of the public-domain Ppmd7
/// codec (Igor Pavlov's `Ppmd7.c`, itself derived from Dmitry Shkarin's
/// PPMd var.H). The RAR range-decoder variant follows the public-domain
/// `Ppmd7aDec.c`. The C code addresses one arena with 32-bit pointers; here
/// 32-bit offsets into a [Uint8List] arena take their place, so a model
/// occupies exactly the `alloc` size plus one unit of alignment slack and
/// every allocation is charged against that arena.
library;

import 'dart:typed_data';

/// Reads one byte of compressed input, returning zero once it is exhausted.
typedef PpmdByteReader = int Function();

/// Thrown when a PPMd stream cannot be decoded.
class PpmdError implements Exception {
  PpmdError(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => 'PpmdError: $message';
}

/// The RAR flavour of the PPMd range decoder.
///
/// RAR tracks an explicit low bound and refuses to let the range shrink
/// below `Bottom = 0x8000`, which is what distinguishes its streams from the
/// 7-Zip variant that subtracts from the code point instead.
final class PpmdRarRangeDecoder {
  PpmdRarRangeDecoder(this._read);

  static const int _topValue = 1 << 24;
  static const int _bottom = 0x8000;
  static const int _binaryScale = 1 << 14;
  static const int _wordMask = 0xFFFFFFFF;

  final PpmdByteReader _read;

  int _range = 0;
  int _code = 0;
  int _low = 0;

  /// Reads the four initial code bytes and arms the RAR narrowing rule.
  ///
  /// Returns false when the initial code point fills all 32 bits, which a
  /// valid stream never does.
  bool init() {
    _low = 0;
    _range = _wordMask;
    _code = 0;
    for (var i = 0; i < 4; i++) {
      _code = ((_code << 8) | (_read() & 0xFF)) & _wordMask;
    }
    return _code != _wordMask;
  }

  /// Returns the cumulative frequency that [total] is split at, narrowing the
  /// range to one [total]th.
  int getThreshold(int total) {
    if (total <= 0) throw PpmdError('range total $total is not positive');
    _range ~/= total;
    if (_range == 0) throw PpmdError('range total $total is too large');
    return ((_code - _low) & _wordMask) ~/ _range;
  }

  /// Keeps the subrange `[start, start + size)` and renormalizes.
  void decode(int start, int size) {
    if (size <= 0) throw PpmdError('range step of $size units is empty');
    _low = (_low + start * _range) & _wordMask;
    _range = (_range * size) & _wordMask;
    _normalize();
  }

  /// Decodes one binary decision whose zero branch weighs [size0] out of
  /// [binaryScale].
  int decodeBit(int size0) {
    if (getThreshold(_binaryScale) < size0) {
      decode(0, size0);
      return 0;
    }
    decode(size0, _binaryScale - size0);
    return 1;
  }

  /// Shifts in bytes until the range is usable again.
  void _normalize() {
    while (true) {
      if (((_low ^ ((_low + _range) & _wordMask)) & _wordMask) >= _topValue) {
        if (_range >= _bottom) return;
        // Pin the range so that low + range stays inside the 15-bit window
        // that RAR's decoder can renormalize from.
        _range = -_low & (_bottom - 1);
      }
      if (_range == 0) throw PpmdError('range collapsed');
      _code = ((_code << 8) | (_read() & 0xFF)) & _wordMask;
      _range = (_range << 8) & _wordMask;
      _low = (_low << 8) & _wordMask;
    }
  }
}

/// A PPMd variant H context model.
///
/// Contexts, states and free-list nodes live in one arena addressed by
/// offsets. A context is 12 bytes (counts, statistics pointer, suffix
/// pointer); a state is 6 bytes (symbol, frequency, 32-bit successor); a free
/// block node reuses the same 12 bytes as a doubly linked list entry. A
/// context that holds a single state stores that state inside its own
/// `SummFreq`/`Stats` fields, exactly as the C layout does.
final class Ppmd7Model {
  Ppmd7Model() {
    _buildTables();
  }

  // Arena geometry. Units are the allocator's fixed 12-byte granules.
  static const int _unitSize = 12;
  static const int _stateSize = 6;
  static const int _nodeSize = 12;
  static const int _indexCount = 38;

  static const int _maxFreq = 124;
  static const int _periodBits = 7;
  static const int _intBits = 7;
  static const int _binaryScale = 1 << (_intBits + _periodBits);
  static const int _seeRows = 25;
  static const int _seeStride = 16;
  static const int _dummySee = _seeRows * _seeStride;
  static const int _wordMask = 0xFFFFFFFF;

  // Field offsets inside a context.
  static const int _numStatsField = 0;
  static const int _summFreqField = 2;
  static const int _statsField = 4;
  static const int _suffixField = 8;

  // Field offsets inside a state.
  static const int _symbolField = 0;
  static const int _freqField = 1;
  static const int _successorField = 2;

  // Field offsets inside a free-block node.
  static const int _stampField = 0;
  static const int _unitsField = 2;
  static const int _nextField = 4;
  static const int _prevField = 8;

  static const List<int> _initialBinaryEscape = [
    0x3CDD, 0x1F3F, 0x59BF, 0x48F3, 0x64A1, 0x5ABC, 0x6632, 0x6051, //
  ];
  static const List<int> _escapeFromFrequency = [
    25, 14, 9, 7, 5, 5, 4, 4, 4, 3, 3, 3, 2, 2, 2, 2, //
  ];

  Uint8List _arena = Uint8List(0);
  ByteData _words = ByteData(0);
  int _size = -1;
  int _alignOffset = 0;

  // Free blocks, grouped by the number of units they hold.
  final Uint32List _freeBlocks = Uint32List(_indexCount);
  final Uint8List _unitsPerBlock = Uint8List(_indexCount);
  // One extra slot so that a block of 128 units can be asked for the index of
  // "one unit more" without leaving the table.
  final Uint8List _blockIndex = Uint8List(129);

  final Uint8List _statsToIndex = Uint8List(256);
  final Uint8List _statsToBinaryIndex = Uint8List(256);
  final Uint8List _highByteFlag = Uint8List(256);

  final Uint16List _binarySum = Uint16List(128 * 64);
  final Uint16List _seeSum = Uint16List(_seeRows * _seeStride + _seeStride);
  final Uint8List _seeShift = Uint8List(_seeRows * _seeStride + _seeStride);
  final Uint8List _seeCount = Uint8List(_seeRows * _seeStride + _seeStride);

  // Scratch space for the masked-symbol scan; reused to keep decoding
  // allocation free.
  final Int8List _mask = Int8List(256);
  final Int32List _candidates = Int32List(256);
  int _escapeEstimate = 1;

  // Arena cursors.
  int _text = 0;
  int _loUnit = 0;
  int _hiUnit = 0;
  int _unitsStart = 0;

  // Contexts and the state that produced the last symbol.
  int _minContext = 0;
  int _maxContext = 0;
  int _foundState = 0;

  int _orderFall = 0;
  int _prevSuccess = 0;
  int _maxOrder = 0;
  int _highBitsFlag = 0;
  int _runLength = 0;
  int _initRunLength = 0;
  int _glueCount = 0;

  /// Escape frequency handed to contexts that turn a single state into a
  /// statistics array. RAR archives may override it per block.
  int initEsc = 2;

  /// Reserves an arena of [size] bytes, reusing the current one when the size
  /// is unchanged.
  bool alloc(int size) {
    if (_size == size) return true;
    // Restarting the model assumes room for at least one unit.
    if (size < _unitSize) return false;
    _alignOffset = 4 - (size & 3);
    _arena = Uint8List(_alignOffset + size + _unitSize);
    _words = ByteData.view(_arena.buffer);
    _size = size;
    return true;
  }

  /// Restarts the model with a maximum context [maxOrder].
  void init(int maxOrder) {
    _maxOrder = maxOrder;
    _restart();
    _seeShift[_dummySee] = _periodBits;
    _seeSum[_dummySee] = 0;
    _seeCount[_dummySee] = 64;
  }

  /// Decodes one symbol, or throws [PpmdError] when the stream ends or the
  /// model cannot follow it.
  int decodeSymbol(PpmdRarRangeDecoder range) {
    final mask = _mask;
    final numStats = _u16(_minContext + _numStatsField);
    if (numStats != 1) {
      var state = _u32(_minContext + _statsField);
      final count = range.getThreshold(_u16(_minContext + _summFreqField));
      var cumulative = _stateFreq(state);
      if (count < cumulative) {
        range.decode(0, _stateFreq(state));
        _foundState = state;
        final symbol = _stateSymbol(state);
        _update1_0();
        return symbol;
      }
      _prevSuccess = 0;
      var remaining = numStats - 1;
      do {
        state += _stateSize;
        final freq = _stateFreq(state);
        if (cumulative + freq > count) {
          range.decode(cumulative, freq);
          _foundState = state;
          final symbol = _stateSymbol(state);
          _update1();
          return symbol;
        }
        cumulative += freq;
      } while (--remaining != 0);
      final total = _u16(_minContext + _summFreqField);
      if (count >= total) throw PpmdError('symbol exceeds its context total');
      _highBitsFlag = _highByteFlag[_stateSymbol(_foundState)];
      range.decode(cumulative, total - cumulative);
      mask.fillRange(0, mask.length, -1);
      mask[_stateSymbol(state)] = 0;
      remaining = numStats - 1;
      do {
        state -= _stateSize;
        mask[_stateSymbol(state)] = 0;
      } while (--remaining != 0);
    } else {
      final probIndex = _binaryContext();
      final prob = _binarySum[probIndex];
      if (range.decodeBit(prob) == 0) {
        _binarySum[probIndex] =
            prob + (1 << _intBits) - ((prob + 32) >> _periodBits);
        _foundState = _minContext + _summFreqField;
        final symbol = _stateSymbol(_foundState);
        _updateBinary();
        return symbol;
      }
      final updated = prob - ((prob + 32) >> _periodBits);
      _binarySum[probIndex] = updated;
      initEsc = _escapeFromFrequency[updated >> 10];
      mask.fillRange(0, mask.length, -1);
      mask[_stateSymbol(_minContext + _summFreqField)] = 0;
      _prevSuccess = 0;
    }

    for (;;) {
      // Escape down the suffix chain until a context can name the symbol.
      final numMasked = _u16(_minContext + _numStatsField);
      do {
        _orderFall++;
        final suffix = _u32(_minContext + _suffixField);
        if (suffix == 0) throw PpmdError('context chain is exhausted');
        _minContext = suffix;
      } while (_u16(_minContext + _numStatsField) == numMasked);

      final candidates = _candidates;
      var cumulative = 0;
      var state = _u32(_minContext + _statsField);
      var count = 0;
      final wanted = _u16(_minContext + _numStatsField) - numMasked;
      do {
        final keep = mask[_stateSymbol(state)];
        cumulative += _stateFreq(state) & keep;
        candidates[count] = state;
        state += _stateSize;
        count -= keep;
      } while (count != wanted);

      final see = _makeEscapeFrequency(numMasked);
      final freqSum = _escapeEstimate + cumulative;
      final target = range.getThreshold(freqSum);
      if (target < cumulative) {
        var running = 0;
        var pick = 0;
        while (true) {
          running += _stateFreq(candidates[pick]);
          if (running > target) break;
          pick++;
        }
        state = candidates[pick];
        range.decode(running - _stateFreq(state), _stateFreq(state));
        _advanceSee(see);
        _foundState = state;
        final symbol = _stateSymbol(state);
        _update2();
        return symbol;
      }
      if (target >= freqSum) throw PpmdError('symbol exceeds the masked total');
      range.decode(cumulative, freqSum - cumulative);
      _seeSum[see] = _seeSum[see] + freqSum;
      do {
        count--;
        mask[_stateSymbol(candidates[count])] = 0;
      } while (count != 0);
    }
  }

  // ---- arena access ------------------------------------------------------

  int _u8(int at) => _arena[at];

  void _put8(int at, int value) => _arena[at] = value & 0xFF;

  int _u16(int at) => _words.getUint16(at, Endian.host);

  void _put16(int at, int value) =>
      _words.setUint16(at, value & 0xFFFF, Endian.host);

  int _u32(int at) => _words.getUint32(at, Endian.host);

  void _put32(int at, int value) =>
      _words.setUint32(at, value & _wordMask, Endian.host);

  int _stateSymbol(int state) => _arena[state + _symbolField];

  void _setStateSymbol(int state, int symbol) =>
      _arena[state + _symbolField] = symbol & 0xFF;

  int _stateFreq(int state) => _arena[state + _freqField];

  void _setStateFreq(int state, int freq) =>
      _arena[state + _freqField] = freq & 0xFF;

  int _successorOf(int state) => _u32(state + _successorField);

  void _setSuccessor(int state, int value) =>
      _put32(state + _successorField, value);

  /// Copies a whole state; the two ranges may overlap when states are shifted.
  void _copyState(int from, int to) {
    final a = _arena;
    final w = _words;
    final low = w.getUint16(from + 2, Endian.host);
    final high = w.getUint16(from + 4, Endian.host);
    a[to] = a[from];
    a[to + 1] = a[from + 1];
    w.setUint16(to + 2, low, Endian.host);
    w.setUint16(to + 4, high, Endian.host);
  }

  void _swapStates(int first, int second) {
    final a = _arena;
    final firstSymbol = a[first + _symbolField];
    final firstFreq = a[first + _freqField];
    final firstWord = _u32(first + _successorField);
    a[first + _symbolField] = a[second + _symbolField];
    a[first + _freqField] = a[second + _freqField];
    _put32(first + _successorField, _u32(second + _successorField));
    a[second + _symbolField] = firstSymbol;
    a[second + _freqField] = firstFreq;
    _put32(second + _successorField, firstWord);
  }

  /// Copies [units] units of raw arena bytes.
  void _copyUnits(int destination, int source, int units) {
    final count = units * _unitSize;
    _arena.setRange(destination, destination + count, _arena, source);
  }

  // ---- model construction ------------------------------------------------

  void _buildTables() {
    var units = 0;
    for (var index = 0; index < _indexCount; index++) {
      var step = index >= 12 ? 4 : (index >> 2) + 1;
      do {
        _blockIndex[units++] = index;
      } while (--step != 0);
      _unitsPerBlock[index] = units;
    }
    // A block of 128 units is the largest the table describes; it holds 256
    // states, so "one unit more" still maps to the same index.
    _blockIndex[128] = _blockIndex[127];

    _statsToBinaryIndex[0] = 0 << 1;
    _statsToBinaryIndex[1] = 1 << 1;
    for (var i = 2; i < 11; i++) {
      _statsToBinaryIndex[i] = 2 << 1;
    }
    for (var i = 11; i < 256; i++) {
      _statsToBinaryIndex[i] = 3 << 1;
    }

    _statsToIndex[0] = 0;
    _statsToIndex[1] = 1;
    _statsToIndex[2] = 2;
    var index = 3;
    var remaining = 1;
    for (var stats = 3; stats < 256; stats++) {
      _statsToIndex[stats] = index;
      if (--remaining == 0) remaining = (++index) - 2;
    }

    for (var i = 0; i < 0x40; i++) {
      _highByteFlag[i] = 0;
    }
    for (var i = 0x40; i < 256; i++) {
      _highByteFlag[i] = 8;
    }
  }

  /// Rebuilds the empty model: one context of all 256 symbols plus the
  /// starting binary and escape statistics.
  void _restart() {
    _freeBlocks.fillRange(0, _indexCount, 0);
    _text = _alignOffset;
    _hiUnit = _text + _size;
    _loUnit = _unitsStart = _hiUnit - (_size ~/ 8 ~/ _unitSize * 7 * _unitSize);
    _glueCount = 0;

    _orderFall = _maxOrder;
    _initRunLength = -(_maxOrder < 12 ? _maxOrder : 12) - 1;
    _runLength = _initRunLength;
    _prevSuccess = 0;

    _hiUnit -= _unitSize;
    _minContext = _maxContext = _hiUnit;
    _put32(_minContext + _suffixField, 0);
    _put16(_minContext + _numStatsField, 256);
    _put16(_minContext + _summFreqField, 256 + 1);
    _foundState = _loUnit;
    _loUnit += 256 ~/ 2 * _unitSize;
    _put32(_minContext + _statsField, _foundState);
    for (var symbol = 0; symbol < 256; symbol++) {
      final state = _foundState + symbol * _stateSize;
      _setStateSymbol(state, symbol);
      _setStateFreq(state, 1);
      _setSuccessor(state, 0);
    }

    for (var freq = 0; freq < 128; freq++) {
      for (var escape = 0; escape < 8; escape++) {
        final value = _binaryScale - _initialBinaryEscape[escape] ~/ (freq + 2);
        for (var slot = 0; slot < 64; slot += 8) {
          _binarySum[freq * 64 + escape + slot] = value;
        }
      }
    }

    for (var row = 0; row < _seeRows; row++) {
      for (var column = 0; column < _seeStride; column++) {
        final see = row * _seeStride + column;
        _seeShift[see] = _periodBits - 4;
        _seeSum[see] = (5 * row + 10) << (_periodBits - 4);
        _seeCount[see] = 4;
      }
    }
  }

  // ---- sub-allocator -----------------------------------------------------

  void _insertFreeBlock(int node, int index) {
    _put32(node, _freeBlocks[index]);
    _freeBlocks[index] = node;
  }

  int _removeFreeBlock(int index) {
    final node = _freeBlocks[index];
    _freeBlocks[index] = _u32(node);
    return node;
  }

  /// Splits the block at [block] so that its head becomes a block of
  /// [newIndex] units and the tail returns to the free lists.
  void _splitBlock(int block, int oldIndex, int newIndex) {
    final nu = _unitsPerBlock[oldIndex] - _unitsPerBlock[newIndex];
    final head = block + _unitsPerBlock[newIndex] * _unitSize;
    var index = _blockIndex[nu - 1];
    if (_unitsPerBlock[index] != nu) {
      final remainder = _unitsPerBlock[--index];
      _insertFreeBlock(head + remainder * _unitSize, nu - remainder - 1);
    }
    _insertFreeBlock(head, index);
  }

  /// Coalesces neighbouring free blocks and refills the free lists.
  void _glueFreeBlocks() {
    final head = _alignOffset + _size;
    var node = head;
    _glueCount = 255;

    for (var index = 0; index < _indexCount; index++) {
      final units = _unitsPerBlock[index];
      var next = _freeBlocks[index];
      _freeBlocks[index] = 0;
      while (next != 0) {
        final block = next;
        _put32(block + _nextField, node);
        _put32(node + _prevField, block);
        node = block;
        next = _u32(block);
        _put16(block + _stampField, 0);
        _put16(block + _unitsField, units);
      }
    }
    _put16(head + _stampField, 1);
    _put32(head + _nextField, node);
    _put32(node + _prevField, head);
    if (_loUnit != _hiUnit) _put16(_loUnit + _stampField, 1);

    while (node != head) {
      var units = _u16(node + _unitsField);
      while (true) {
        final neighbour = node + units * _nodeSize;
        units += _u16(neighbour + _unitsField);
        if (_u16(neighbour + _stampField) != 0 || units >= 0x10000) break;
        final before = _u32(neighbour + _prevField);
        final after = _u32(neighbour + _nextField);
        _put32(before + _nextField, after);
        _put32(after + _prevField, before);
        _put16(node + _unitsField, units);
      }
      node = _u32(node + _nextField);
    }

    node = _u32(head + _nextField);
    while (node != head) {
      final after = _u32(node + _nextField);
      var units = _u16(node + _unitsField);
      while (units > 128) {
        _insertFreeBlock(node, _indexCount - 1);
        node += 128 * _nodeSize;
        units -= 128;
      }
      var index = _blockIndex[units - 1];
      if (_unitsPerBlock[index] != units) {
        final remainder = _unitsPerBlock[--index];
        _insertFreeBlock(node + remainder * _unitSize, units - remainder - 1);
      }
      _insertFreeBlock(node, index);
      node = after;
    }
  }

  /// Allocates [index] units after the cheap paths are exhausted, gluing and
  /// splitting larger blocks or taking memory from the units area.
  int? _allocUnitsRare(int index) {
    if (_glueCount == 0) {
      _glueFreeBlocks();
      if (_freeBlocks[index] != 0) return _removeFreeBlock(index);
    }
    var candidate = index;
    while (true) {
      if (++candidate == _indexCount) {
        final bytes = _unitsPerBlock[index] * _unitSize;
        _glueCount--;
        if (_unitsStart - _text > bytes) {
          _unitsStart -= bytes;
          return _unitsStart;
        }
        return null;
      }
      if (_freeBlocks[candidate] != 0) break;
    }
    final block = _removeFreeBlock(candidate);
    _splitBlock(block, candidate, index);
    return block;
  }

  /// Allocates [index] units, growing the arena's low side while there is
  /// room.
  int? _allocUnits(int index) {
    if (_freeBlocks[index] != 0) return _removeFreeBlock(index);
    final bytes = _unitsPerBlock[index] * _unitSize;
    if (bytes <= _hiUnit - _loUnit) {
      final block = _loUnit;
      _loUnit += bytes;
      return block;
    }
    return _allocUnitsRare(index);
  }

  /// Replaces a block of [oldUnits] units with one of [newUnits], copying the
  /// contents and returning the new address.
  int _shrinkUnits(int block, int oldUnits, int newUnits) {
    final oldIndex = _blockIndex[oldUnits - 1];
    final newIndex = _blockIndex[newUnits - 1];
    if (oldIndex == newIndex) return block;
    if (_freeBlocks[newIndex] != 0) {
      final replacement = _removeFreeBlock(newIndex);
      _copyUnits(replacement, block, newUnits);
      _insertFreeBlock(block, oldIndex);
      return replacement;
    }
    _splitBlock(block, oldIndex, newIndex);
    return block;
  }

  // ---- model updates -----------------------------------------------------

  /// Creates the successor contexts implied by the state that was just found,
  /// skipping the found state itself when [skip] is set.
  int? _createSuccessors(bool skip) {
    var context = _minContext;
    final upBranch = _successorOf(_foundState);
    final pending = <int>[];
    if (!skip) pending.add(_foundState);

    while (_u32(context + _suffixField) != 0) {
      context = _u32(context + _suffixField);
      int state;
      if (_u16(context + _numStatsField) != 1) {
        state = _u32(context + _statsField);
        final symbol = _stateSymbol(_foundState);
        while (_stateSymbol(state) != symbol) {
          state += _stateSize;
        }
      } else {
        state = context + _summFreqField;
      }
      final successor = _successorOf(state);
      if (successor != upBranch) {
        context = successor;
        if (pending.isEmpty) return context;
        break;
      }
      pending.add(state);
    }

    final symbol = _u8(upBranch);
    final successor = upBranch + 1;
    int freq;
    if (_u16(context + _numStatsField) == 1) {
      freq = _stateFreq(context + _summFreqField);
    } else {
      var state = _u32(context + _statsField);
      while (_stateSymbol(state) != symbol) {
        state += _stateSize;
      }
      final count = _stateFreq(state) - 1;
      final rest =
          _u16(context + _summFreqField) -
          _u16(context + _numStatsField) -
          count;
      freq =
          1 +
          (2 * count <= rest
              ? (5 * count > rest ? 1 : 0)
              : (2 * count + 3 * rest - 1) ~/ (2 * rest));
    }

    while (pending.isNotEmpty) {
      int created;
      if (_hiUnit != _loUnit) {
        _hiUnit -= _unitSize;
        created = _hiUnit;
      } else if (_freeBlocks[0] != 0) {
        created = _removeFreeBlock(0);
      } else {
        final allocated = _allocUnitsRare(0);
        if (allocated == null) return null;
        created = allocated;
      }
      _put16(created + _numStatsField, 1);
      final oneState = created + _summFreqField;
      _setStateSymbol(oneState, symbol);
      _setStateFreq(oneState, freq);
      _setSuccessor(oneState, successor);
      _put32(created + _suffixField, context);
      _setSuccessor(pending.removeLast(), created);
      context = created;
    }
    return context;
  }

  /// Grows the model after a symbol was found by escaping.
  void _updateModel() {
    var foundSuccessor = _successorOf(_foundState);
    final foundSymbol = _stateSymbol(_foundState);
    final foundFreq = _stateFreq(_foundState);

    if (foundFreq < _maxFreq ~/ 4 && _u32(_minContext + _suffixField) != 0) {
      final context = _u32(_minContext + _suffixField);
      if (_u16(context + _numStatsField) == 1) {
        final state = context + _summFreqField;
        if (_stateFreq(state) < 32) {
          _setStateFreq(state, _stateFreq(state) + 1);
        }
      } else {
        var state = _u32(context + _statsField);
        if (_stateSymbol(state) != foundSymbol) {
          do {
            state += _stateSize;
          } while (_stateSymbol(state) != foundSymbol);
          if (_stateFreq(state) >= _stateFreq(state - _stateSize)) {
            _swapStates(state, state - _stateSize);
            state -= _stateSize;
          }
        }
        if (_stateFreq(state) < _maxFreq - 9) {
          _setStateFreq(state, _stateFreq(state) + 2);
          _put16(context + _summFreqField, _u16(context + _summFreqField) + 2);
        }
      }
    }

    if (_orderFall == 0) {
      final next = _createSuccessors(true);
      if (next == null) {
        _restart();
        return;
      }
      _minContext = _maxContext = next;
      _setSuccessor(_foundState, next);
      return;
    }

    _put8(_text, foundSymbol);
    _text++;
    var successor = _text;
    if (_text >= _unitsStart) {
      _restart();
      return;
    }

    if (foundSuccessor != 0) {
      if (foundSuccessor <= successor) {
        final created = _createSuccessors(false);
        if (created == null) {
          _restart();
          return;
        }
        foundSuccessor = created;
      }
      _orderFall--;
      if (_orderFall == 0) {
        successor = foundSuccessor;
        if (_maxContext != _minContext) _text--;
      }
    } else {
      _setSuccessor(_foundState, successor);
      foundSuccessor = _minContext;
    }

    final numStats = _u16(_minContext + _numStatsField);
    final rest =
        _u16(_minContext + _summFreqField) - numStats - (foundFreq - 1);

    var context = _maxContext;
    while (context != _minContext) {
      final contextStats = _u16(context + _numStatsField);
      if (contextStats != 1) {
        if ((contextStats & 1) == 0) {
          // Make room for one more state.
          final oldUnits = contextStats >> 1;
          final index = _blockIndex[oldUnits - 1];
          if (index != _blockIndex[oldUnits]) {
            final block = _allocUnits(index + 1);
            if (block == null) {
              _restart();
              return;
            }
            final previous = _u32(context + _statsField);
            _copyUnits(block, previous, oldUnits);
            _insertFreeBlock(previous, index);
            _put32(context + _statsField, block);
          }
        }
        var total = _u16(context + _summFreqField);
        total +=
            (2 * contextStats < numStats ? 1 : 0) +
            2 *
                ((4 * contextStats <= numStats && total <= 8 * contextStats)
                    ? 1
                    : 0);
        _put16(context + _summFreqField, total);
      } else {
        final block = _allocUnits(0);
        if (block == null) {
          _restart();
          return;
        }
        _copyState(context + _summFreqField, block);
        _put32(context + _statsField, block);
        if (_stateFreq(block) < _maxFreq ~/ 4 - 1) {
          _setStateFreq(block, _stateFreq(block) << 1);
        } else {
          _setStateFreq(block, _maxFreq - 4);
        }
        _put16(
          context + _summFreqField,
          _stateFreq(block) + initEsc + (numStats > 3 ? 1 : 0),
        );
      }
      var freq = 2 * foundFreq * (_u16(context + _summFreqField) + 6);
      final scale = rest + _u16(context + _summFreqField);
      if (freq < 6 * scale) {
        freq = 1 + (freq > scale ? 1 : 0) + (freq >= 4 * scale ? 1 : 0);
        _put16(context + _summFreqField, _u16(context + _summFreqField) + 3);
      } else {
        freq =
            4 +
            (freq >= 9 * scale ? 1 : 0) +
            (freq >= 12 * scale ? 1 : 0) +
            (freq >= 15 * scale ? 1 : 0);
        _put16(context + _summFreqField, _u16(context + _summFreqField) + freq);
      }
      final appended = _u32(context + _statsField) + contextStats * _stateSize;
      _setSuccessor(appended, successor);
      _setStateSymbol(appended, foundSymbol);
      _setStateFreq(appended, freq);
      _put16(context + _numStatsField, contextStats + 1);
      context = _u32(context + _suffixField);
    }
    _maxContext = _minContext = foundSuccessor;
  }

  /// Halves the statistics of the minimum context once a frequency reaches
  /// [maxFreq].
  void _rescale() {
    final stats = _u32(_minContext + _statsField);
    // Move the found state to the front of the statistics array.
    {
      var state = _foundState;
      final symbol = _arena[state];
      final freq = _arena[state + 1];
      final word = _u32(state + _successorField);
      while (state != stats) {
        _copyState(state - _stateSize, state);
        state -= _stateSize;
      }
      _arena[state] = symbol;
      _arena[state + 1] = freq;
      _put32(state + _successorField, word);
    }

    var state = stats;
    var escape = _u16(_minContext + _summFreqField) - _stateFreq(state);
    _setStateFreq(state, _stateFreq(state) + 4);
    final adder = _orderFall != 0 ? 1 : 0;
    _setStateFreq(state, (_stateFreq(state) + adder) >> 1);
    var total = _stateFreq(state);

    var remaining = _u16(_minContext + _numStatsField) - 1;
    do {
      state += _stateSize;
      escape -= _stateFreq(state);
      _setStateFreq(state, (_stateFreq(state) + adder) >> 1);
      total += _stateFreq(state);
      if (_stateFreq(state) > _stateFreq(state - _stateSize)) {
        final symbol = _arena[state];
        final freq = _arena[state + 1];
        final word = _u32(state + _successorField);
        var target = state;
        do {
          _copyState(target - _stateSize, target);
          target -= _stateSize;
        } while (target != stats && freq > _stateFreq(target - _stateSize));
        _arena[target] = symbol;
        _arena[target + 1] = freq;
        _put32(target + _successorField, word);
      }
    } while (--remaining != 0);

    if (_stateFreq(state) == 0) {
      final numStats = _u16(_minContext + _numStatsField);
      var dropped = 0;
      do {
        dropped++;
        state -= _stateSize;
      } while (_stateFreq(state) == 0);
      escape += dropped;
      _put16(_minContext + _numStatsField, numStats - dropped);
      if (_u16(_minContext + _numStatsField) == 1) {
        var freq = _stateFreq(stats);
        final symbol = _stateSymbol(stats);
        final word = _u32(stats + _successorField);
        do {
          freq -= freq >> 1;
          escape >>= 1;
        } while (escape > 1);
        _insertFreeBlock(stats, _blockIndex[((numStats + 1) >> 1) - 1]);
        _foundState = _minContext + _summFreqField;
        _arena[_foundState] = symbol;
        _arena[_foundState + 1] = freq;
        _put32(_foundState + _successorField, word);
        return;
      }
      final oldUnits = (numStats + 1) >> 1;
      final newUnits = (_u16(_minContext + _numStatsField) + 1) >> 1;
      if (oldUnits != newUnits) {
        _put32(
          _minContext + _statsField,
          _shrinkUnits(stats, oldUnits, newUnits),
        );
      }
    }
    _put16(_minContext + _summFreqField, total + escape - (escape >> 1));
    _foundState = _u32(_minContext + _statsField);
  }

  /// Returns the binary context index for the single-state minimum context.
  int _binaryContext() {
    final oneState = _minContext + _summFreqField;
    final suffixStats = _u16(_u32(_minContext + _suffixField) + _numStatsField);
    _highBitsFlag = _highByteFlag[_stateSymbol(_foundState)];
    return (_stateFreq(oneState) - 1) * 64 +
        _prevSuccess +
        _statsToBinaryIndex[suffixStats - 1] +
        _highBitsFlag +
        2 * _highByteFlag[_stateSymbol(oneState)] +
        ((_runLength >> 26) & 0x20);
  }

  /// Selects the escape estimator for [numMasked] masked symbols and stores
  /// its estimate in [_escapeEstimate].
  int _makeEscapeFrequency(int numMasked) {
    final numStats = _u16(_minContext + _numStatsField);
    if (numStats == 256) {
      _escapeEstimate = 1;
      return _dummySee;
    }
    final nonMasked = numStats - numMasked;
    final suffixStats = _u16(_u32(_minContext + _suffixField) + _numStatsField);
    final see =
        _statsToIndex[nonMasked - 1] * _seeStride +
        (nonMasked < ((suffixStats - numStats) & _wordMask) ? 1 : 0) +
        2 * (_u16(_minContext + _summFreqField) < 11 * numStats ? 1 : 0) +
        4 * (numMasked > nonMasked ? 1 : 0) +
        _highBitsFlag;
    final estimate = _seeSum[see] >> _seeShift[see];
    _seeSum[see] = _seeSum[see] - estimate;
    _escapeEstimate = estimate + (estimate == 0 ? 1 : 0);
    return see;
  }

  /// Speeds up or slows down an escape estimator after a successful escape.
  void _advanceSee(int see) {
    if (_seeShift[see] >= _periodBits) return;
    final count = _seeCount[see] - 1;
    if (count != 0) {
      _seeCount[see] = count;
      return;
    }
    _seeSum[see] = _seeSum[see] << 1;
    _seeCount[see] = 3 << _seeShift[see];
    _seeShift[see] = _seeShift[see] + 1;
  }

  void _update1() {
    var state = _foundState;
    _setStateFreq(state, _stateFreq(state) + 4);
    _put16(
      _minContext + _summFreqField,
      _u16(_minContext + _summFreqField) + 4,
    );
    if (_stateFreq(state) > _stateFreq(state - _stateSize)) {
      _swapStates(state, state - _stateSize);
      state -= _stateSize;
      _foundState = state;
      if (_stateFreq(state) > _maxFreq) _rescale();
    }
    _nextContext();
  }

  void _update1_0() {
    final freq = _stateFreq(_foundState);
    final total = _u16(_minContext + _summFreqField);
    _prevSuccess = 2 * freq > total ? 1 : 0;
    _runLength += _prevSuccess;
    _put16(_minContext + _summFreqField, total + 4);
    final grown = freq + 4;
    _setStateFreq(_foundState, grown);
    if (grown > _maxFreq) _rescale();
    _nextContext();
  }

  void _updateBinary() {
    final freq = _stateFreq(_foundState);
    _setStateFreq(_foundState, freq + (freq < 128 ? 1 : 0));
    _prevSuccess = 1;
    _runLength++;
    _nextContext();
  }

  void _update2() {
    _put16(
      _minContext + _summFreqField,
      _u16(_minContext + _summFreqField) + 4,
    );
    _setStateFreq(_foundState, _stateFreq(_foundState) + 4);
    if (_stateFreq(_foundState) > _maxFreq) _rescale();
    _runLength = _initRunLength;
    _updateModel();
  }

  void _nextContext() {
    final successor = _successorOf(_foundState);
    if (_orderFall == 0 && successor > _text) {
      _minContext = _maxContext = successor;
    } else {
      _updateModel();
    }
  }
}
