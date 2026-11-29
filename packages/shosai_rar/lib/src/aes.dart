/// Minimal AES decryption (FIPS-197) for RAR's CBC-encrypted headers and
/// file data. Only the inverse cipher is needed by a reader.
library;

import 'dart:typed_data';

const List<int> _sbox = [
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, //
  0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0,
  0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc,
  0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a,
  0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0,
  0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b,
  0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85,
  0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5,
  0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17,
  0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88,
  0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c,
  0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9,
  0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6,
  0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e,
  0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94,
  0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68,
  0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];

final Uint8List _invSbox = _buildInvSbox();

Uint8List _buildInvSbox() {
  final inverse = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    inverse[_sbox[i]] = i;
  }
  return inverse;
}

int _xtime(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1B : 0)) & 0xFF;

int _mul(int a, int b) {
  var result = 0;
  var x = a;
  var y = b;
  while (y != 0) {
    if ((y & 1) != 0) result ^= x;
    x = _xtime(x);
    y >>= 1;
  }
  return result & 0xFF;
}

/// AES block cipher in decryption direction with CBC state.
class AesCbcDecrypter {
  AesCbcDecrypter(List<int> key, List<int> iv)
    : _roundKeys = _expandKey(key),
      rounds = key.length == 16 ? 10 : (key.length == 24 ? 12 : 14),
      _iv = Uint8List.fromList(iv) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw ArgumentError.value(
        key.length,
        'key.length',
        'AES key must be 16, 24 or 32 bytes',
      );
    }
    if (iv.length != 16) {
      throw ArgumentError.value(
        iv.length,
        'iv.length',
        'AES IV must be 16 bytes',
      );
    }
  }

  final Uint8List _roundKeys;
  final int rounds;
  final Uint8List _iv;

  /// Decrypts every complete 16-byte block in `data[offset .. offset+length)`
  /// in place, advancing the CBC chain. Bytes after the last complete block
  /// are left untouched, matching the archive format's handling of a trailing
  /// partial block in encrypted file data.
  void decryptInPlace(Uint8List data, [int offset = 0, int? length]) {
    final end = offset + (length ?? data.length - offset);
    var position = offset;
    while (position + 16 <= end) {
      final block = Uint8List.sublistView(data, position, position + 16);
      final cipher = Uint8List.fromList(block);
      _decryptBlock(cipher, block);
      for (var i = 0; i < 16; i++) {
        block[i] ^= _iv[i];
      }
      _iv.setRange(0, 16, cipher);
      position += 16;
    }
  }

  void _decryptBlock(Uint8List input, Uint8List output) {
    final state = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      state[i] = input[i] ^ _roundKeys[rounds * 16 + i];
    }
    for (var round = rounds - 1; round >= 1; round--) {
      _invShiftRows(state);
      _invSubBytes(state);
      _addRoundKey(state, round);
      _invMixColumns(state);
    }
    _invShiftRows(state);
    _invSubBytes(state);
    _addRoundKey(state, 0);
    output.setRange(0, 16, state);
  }

  void _addRoundKey(Uint8List state, int round) {
    final base = round * 16;
    for (var i = 0; i < 16; i++) {
      state[i] ^= _roundKeys[base + i];
    }
  }

  static void _invSubBytes(Uint8List state) {
    for (var i = 0; i < 16; i++) {
      state[i] = _invSbox[state[i]];
    }
  }

  static void _invShiftRows(Uint8List state) {
    for (var row = 1; row < 4; row++) {
      final values = [
        state[row],
        state[row + 4],
        state[row + 8],
        state[row + 12],
      ];
      for (var column = 0; column < 4; column++) {
        state[row + 4 * column] = values[(column + 4 - row) % 4];
      }
    }
  }

  static void _invMixColumns(Uint8List state) {
    for (var column = 0; column < 4; column++) {
      final i = column * 4;
      final a0 = state[i];
      final a1 = state[i + 1];
      final a2 = state[i + 2];
      final a3 = state[i + 3];
      state[i] =
          _mul(a0, 0x0e) ^ _mul(a1, 0x0b) ^ _mul(a2, 0x0d) ^ _mul(a3, 0x09);
      state[i + 1] =
          _mul(a0, 0x09) ^ _mul(a1, 0x0e) ^ _mul(a2, 0x0b) ^ _mul(a3, 0x0d);
      state[i + 2] =
          _mul(a0, 0x0d) ^ _mul(a1, 0x09) ^ _mul(a2, 0x0e) ^ _mul(a3, 0x0b);
      state[i + 3] =
          _mul(a0, 0x0b) ^ _mul(a1, 0x0d) ^ _mul(a2, 0x09) ^ _mul(a3, 0x0e);
    }
  }

  static Uint8List _expandKey(List<int> key) {
    final nk = key.length ~/ 4;
    final nr = nk + 6;
    final words = List<int>.filled(4 * (nr + 1), 0);
    for (var i = 0; i < nk; i++) {
      words[i] =
          (key[4 * i] << 24) |
          (key[4 * i + 1] << 16) |
          (key[4 * i + 2] << 8) |
          key[4 * i + 3];
    }
    var rcon = 1;
    for (var i = nk; i < words.length; i++) {
      var temp = words[i - 1];
      if (i % nk == 0) {
        temp = _subWord(_rotWord(temp)) ^ (rcon << 24);
        rcon = _xtime(rcon);
      } else if (nk > 6 && i % nk == 4) {
        temp = _subWord(temp);
      }
      words[i] = words[i - nk] ^ temp;
    }
    final roundKeys = Uint8List(16 * (nr + 1));
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      roundKeys[4 * i] = (word >> 24) & 0xFF;
      roundKeys[4 * i + 1] = (word >> 16) & 0xFF;
      roundKeys[4 * i + 2] = (word >> 8) & 0xFF;
      roundKeys[4 * i + 3] = word & 0xFF;
    }
    return roundKeys;
  }

  static int _rotWord(int word) => ((word << 8) | (word >> 24)) & 0xFFFFFFFF;

  static int _subWord(int word) =>
      _sbox[word & 0xFF] |
      (_sbox[(word >> 8) & 0xFF] << 8) |
      (_sbox[(word >> 16) & 0xFF] << 16) |
      (_sbox[(word >> 24) & 0xFF] << 24);
}
