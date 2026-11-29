/// RAR 3.x password derivation and data decryption.
///
/// RAR 3 uses a deliberately bug-compatible SHA-1 variant: after hashing a
/// 64-byte block, the implementation writes the expanded message schedule back
/// into the input, so later rounds hash mutated data. The password bytes are
/// UTF-16LE followed by the file's eight-byte salt.
library;

import 'dart:typed_data';

import '../aes.dart';

const int _kdfRounds = 0x40000;
const int _initSamples = 16;

class Rar3Keys {
  Rar3Keys(this.key, this.iv);

  final Uint8List key;
  final Uint8List iv;
}

/// Derives the AES-128 key and IV for [password] and [salt].
Rar3Keys deriveRar3Keys(String password, List<int> salt) {
  final rawPassword = _utf16Le(password);
  final material = Uint8List(rawPassword.length + salt.length)
    ..setAll(0, rawPassword)
    ..setAll(rawPassword.length, salt);

  final context = _RarSha1();
  final iv = Uint8List(16);
  final roundIndex = Uint8List(3);
  for (var round = 0; round < _kdfRounds; round++) {
    context.processRar29(material);
    roundIndex[0] = round & 0xFF;
    roundIndex[1] = (round >> 8) & 0xFF;
    roundIndex[2] = (round >> 16) & 0xFF;
    context.process(roundIndex);
    if (round % (_kdfRounds ~/ _initSamples) == 0) {
      final snapshot = context.clone();
      final digest = snapshot.finish();
      iv[round ~/ (_kdfRounds ~/ _initSamples)] = digest[4] & 0xFF;
    }
  }
  final digest = context.finish();
  final key = Uint8List(16);
  for (var word = 0; word < 4; word++) {
    for (var byte = 0; byte < 4; byte++) {
      key[word * 4 + byte] = (digest[word] >> (byte * 8)) & 0xFF;
    }
  }
  return Rar3Keys(key, iv);
}

Uint8List _utf16Le(String value) {
  final units = value.codeUnits;
  final bytes = Uint8List(units.length * 2);
  for (var i = 0; i < units.length; i++) {
    bytes[i * 2] = units[i] & 0xFF;
    bytes[i * 2 + 1] = (units[i] >> 8) & 0xFF;
  }
  return bytes;
}

/// Decrypts complete AES blocks in place.
void decryptRar3(Uint8List data, Rar3Keys keys) {
  AesCbcDecrypter(keys.key, keys.iv).decryptInPlace(data);
}

class _RarSha1 {
  _RarSha1()
    : _state = Uint32List.fromList([
        0x67452301,
        0xEFCDAB89,
        0x98BADCFE,
        0x10325476,
        0xC3D2E1F0,
      ]),
      _buffer = Uint8List(64);

  final Uint32List _state;
  final Uint8List _buffer;
  int _count = 0;
  final Uint32List _workspace = Uint32List(16);

  _RarSha1 clone() {
    final copy = _RarSha1();
    copy._state.setAll(0, _state);
    copy._buffer.setAll(0, _buffer);
    copy._count = _count;
    return copy;
  }

  void process(List<int> data) {
    var offset = _count & 63;
    _count += data.length;
    var index = 0;
    if (offset + data.length > 63) {
      index = 64 - offset;
      _buffer.setRange(offset, 64, data);
      _transform(_buffer, 0, true);
      while (index + 63 < data.length) {
        _transform(data, index, false);
        index += 64;
      }
      offset = 0;
    }
    if (data.length > index) {
      _buffer.setRange(offset, offset + data.length - index, data.skip(index));
    }
  }

  void processRar29(Uint8List data) {
    var offset = _count & 63;
    _count += data.length;
    var index = 0;
    if (offset + data.length > 63) {
      index = 64 - offset;
      _buffer.setRange(offset, 64, data);
      _transform(_buffer, 0, true);
      while (index + 63 < data.length) {
        _transform(data, index, false);
        _writeWords(data, index);
        index += 64;
      }
      offset = 0;
    }
    if (data.length > index) {
      _buffer.setRange(offset, offset + data.length - index, data.skip(index));
    }
  }

  Uint32List finish() {
    final bitLength = _count * 8;
    var position = _count & 63;
    _buffer[position++] = 0x80;
    if (position != 56) {
      if (position > 56) {
        _buffer.fillRange(position, 64, 0);
        _transform(_buffer, 0, true);
        position = 0;
      }
      _buffer.fillRange(position, 56, 0);
    }
    for (var i = 0; i < 8; i++) {
      _buffer[56 + i] = (bitLength >> (56 - i * 8)) & 0xFF;
    }
    _transform(_buffer, 0, true);
    return Uint32List.fromList(_state);
  }

  void _transform(List<int> source, int offset, bool inPlace) {
    final words = _workspace;
    for (var i = 0; i < 16; i++) {
      final base = offset + i * 4;
      words[i] = _swap32(
        source[base] |
            (source[base + 1] << 8) |
            (source[base + 2] << 16) |
            (source[base + 3] << 24),
      );
    }
    _rounds(words);
    if (inPlace) {
      for (var i = 0; i < 16; i++) {
        _writeWord(source, offset + i * 4, words[i]);
      }
    }
  }

  void _writeWords(Uint8List data, int offset) {
    for (var i = 0; i < 16; i++) {
      _writeWord(data, offset + i * 4, _workspace[i]);
    }
  }

  static void _writeWord(List<int> data, int offset, int value) {
    data[offset] = value & 0xFF;
    data[offset + 1] = (value >> 8) & 0xFF;
    data[offset + 2] = (value >> 16) & 0xFF;
    data[offset + 3] = (value >> 24) & 0xFF;
  }

  void _rounds(Uint32List words) {
    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    for (var i = 0; i < 80; i++) {
      int f;
      int k;
      if (i < 20) {
        f = (b & c) | ((~b) & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      if (i >= 16) {
        words[i & 15] = _rotate(
          words[(i + 13) & 15] ^
              words[(i + 8) & 15] ^
              words[(i + 2) & 15] ^
              words[i & 15],
          1,
        );
      }
      final temp = (_rotate(a, 5) + f + e + k + words[i & 15]) & 0xFFFFFFFF;
      e = d;
      d = c;
      c = _rotate(b, 30);
      b = a;
      a = temp;
    }
    _state[0] = (_state[0] + a) & 0xFFFFFFFF;
    _state[1] = (_state[1] + b) & 0xFFFFFFFF;
    _state[2] = (_state[2] + c) & 0xFFFFFFFF;
    _state[3] = (_state[3] + d) & 0xFFFFFFFF;
    _state[4] = (_state[4] + e) & 0xFFFFFFFF;
  }

  static int _rotate(int value, int bits) =>
      ((value << bits) | (value >> (32 - bits))) & 0xFFFFFFFF;

  static int _swap32(int value) =>
      ((value & 0xFF) << 24) |
      ((value & 0xFF00) << 8) |
      ((value >> 8) & 0xFF00) |
      ((value >> 24) & 0xFF);
}
