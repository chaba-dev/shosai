/// BLAKE2sp (parallel BLAKE2s) for RAR 5 file hashes.
///
/// The reference BLAKE2 code is public domain (CC0/Apache-2.0/OpenSSL).
library;

import 'dart:typed_data';

const int _blockBytes = 64;
const int _outBytes = 32;
const int _lanes = 8;
const int _wordMask = 0xFFFFFFFF;

const List<int> _iv = [
  0x6A09E667,
  0xBB67AE85,
  0x3C6EF372,
  0xA54FF53A,
  0x510E527F,
  0x9B05688C,
  0x1F83D9AB,
  0x5BE0CD19,
];

const List<List<int>> _sigma = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
  [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
  [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
  [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
  [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
  [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
  [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
  [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
  [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
  [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
];

int _rotr(int value, int bits) =>
    ((value >> bits) | (value << (32 - bits))) & _wordMask;

int _read32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

void _write32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >> 8) & 0xFF;
  bytes[offset + 2] = (value >> 16) & 0xFF;
  bytes[offset + 3] = (value >> 24) & 0xFF;
}

class _Blake2s {
  _Blake2s({
    required int digestLength,
    required int fanout,
    required int depth,
    required int nodeOffset,
    required int nodeDepth,
    required int innerLength,
    required bool lastNode,
  }) : _outLength = digestLength,
       _lastNode = lastNode {
    final parameter = Uint8List(32);
    parameter[0] = digestLength;
    parameter[2] = fanout;
    parameter[3] = depth;
    _write32(parameter, 8, nodeOffset);
    parameter[14] = nodeDepth;
    parameter[15] = innerLength;
    for (var index = 0; index < 8; index++) {
      _h[index] = _iv[index] ^ _read32(parameter, index * 4);
    }
  }

  final int _outLength;
  final bool _lastNode;
  final Uint32List _h = Uint32List(8);
  final Uint32List _t = Uint32List(2);
  final Uint32List _f = Uint32List(2);
  final Uint8List _buffer = Uint8List(_blockBytes);
  int _bufferLength = 0;

  void update(Uint8List input, [int start = 0, int? end]) {
    final limit = end ?? input.length;
    var offset = start;
    if (offset == limit) return;
    var left = _bufferLength;
    final fill = _blockBytes - left;
    if (offset + fill < limit) {
      _buffer.setRange(left, _blockBytes, input, offset);
      _bufferLength = 0;
      _increment(_blockBytes);
      _compress(_buffer);
      offset += fill;
      while (offset + _blockBytes < limit) {
        _increment(_blockBytes);
        _compressBlock(input, offset);
        offset += _blockBytes;
      }
      left = 0;
    }
    final remaining = limit - offset;
    _buffer.setRange(left, left + remaining, input, offset);
    _bufferLength = left + remaining;
  }

  Uint8List finish() {
    _increment(_bufferLength);
    _f[0] = _wordMask;
    if (_lastNode) _f[1] = _wordMask;
    _buffer.fillRange(_bufferLength, _blockBytes, 0);
    _compress(_buffer);
    final output = Uint8List(_outLength);
    for (var index = 0; index < _outLength ~/ 4; index++) {
      _write32(output, index * 4, _h[index]);
    }
    return output;
  }

  void _increment(int amount) {
    final low = (_t[0] + amount) & _wordMask;
    if (low < _t[0]) _t[1] = (_t[1] + 1) & _wordMask;
    _t[0] = low;
  }

  void _compressBlock(Uint8List input, int offset) {
    final block = Uint8List(_blockBytes);
    block.setRange(0, _blockBytes, input, offset);
    _compress(block);
  }

  void _compress(Uint8List block) {
    final message = Uint32List(16);
    for (var index = 0; index < 16; index++) {
      message[index] = _read32(block, index * 4);
    }
    final v = Uint32List(16);
    for (var index = 0; index < 8; index++) {
      v[index] = _h[index];
      v[index + 8] = _iv[index];
    }
    v[12] ^= _t[0];
    v[13] ^= _t[1];
    v[14] ^= _f[0];
    v[15] ^= _f[1];

    void mix(int round, int index, int a, int b, int c, int d) {
      v[a] = (v[a] + v[b] + message[_sigma[round][index * 2]]) & _wordMask;
      v[d] = _rotr(v[d] ^ v[a], 16);
      v[c] = (v[c] + v[d]) & _wordMask;
      v[b] = _rotr(v[b] ^ v[c], 12);
      v[a] = (v[a] + v[b] + message[_sigma[round][index * 2 + 1]]) & _wordMask;
      v[d] = _rotr(v[d] ^ v[a], 8);
      v[c] = (v[c] + v[d]) & _wordMask;
      v[b] = _rotr(v[b] ^ v[c], 7);
    }

    for (var round = 0; round < 10; round++) {
      mix(round, 0, 0, 4, 8, 12);
      mix(round, 1, 1, 5, 9, 13);
      mix(round, 2, 2, 6, 10, 14);
      mix(round, 3, 3, 7, 11, 15);
      mix(round, 4, 0, 5, 10, 15);
      mix(round, 5, 1, 6, 11, 12);
      mix(round, 6, 2, 7, 8, 13);
      mix(round, 7, 3, 4, 9, 14);
    }
    for (var index = 0; index < 8; index++) {
      _h[index] ^= v[index] ^ v[index + 8];
    }
  }
}

/// Computes the 32-byte BLAKE2sp hash of [input].
Uint8List blake2sp(Uint8List input) {
  final leaves = [
    for (var lane = 0; lane < _lanes; lane++)
      _Blake2s(
        digestLength: _outBytes,
        fanout: _lanes,
        depth: 2,
        nodeOffset: lane,
        nodeDepth: 0,
        innerLength: _outBytes,
        lastNode: lane == _lanes - 1,
      ),
  ];
  final root = _Blake2s(
    digestLength: _outBytes,
    fanout: _lanes,
    depth: 2,
    nodeOffset: 0,
    nodeDepth: 1,
    innerLength: _outBytes,
    lastNode: true,
  );

  final stride = _lanes * _blockBytes;
  var offset = 0;
  while (offset + stride <= input.length) {
    for (var lane = 0; lane < _lanes; lane++) {
      leaves[lane].update(
        input,
        offset + lane * _blockBytes,
        offset + (lane + 1) * _blockBytes,
      );
    }
    offset += stride;
  }
  for (var lane = 0; lane < _lanes; lane++) {
    final start = offset + lane * _blockBytes;
    final end = start + _blockBytes < input.length
        ? start + _blockBytes
        : input.length;
    if (start < end) leaves[lane].update(input, start, end);
  }
  for (final leaf in leaves) {
    final digest = leaf.finish();
    root.update(digest);
  }
  return root.finish();
}
