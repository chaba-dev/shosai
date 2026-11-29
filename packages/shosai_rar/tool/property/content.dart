import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Kinds of deterministic content the property generator can produce.
enum ContentKind {
  random,
  smallAlphabet,
  alphabet32,
  alphabet64,
  alphabet128,
  skewed,
  text,
  pattern,
  bitmap,
  audio,
  executable,
  empty,
}

Uint8List generateContent(ContentKind kind, int size, int seed) {
  if (kind == ContentKind.empty || size <= 0) return Uint8List(0);
  final random = Random(seed);
  switch (kind) {
    case ContentKind.random:
      return Uint8List.fromList(
        List.generate(size, (_) => random.nextInt(256)),
      );
    case ContentKind.smallAlphabet:
      return Uint8List.fromList(
        List.generate(size, (_) => 65 + random.nextInt(16)),
      );
    case ContentKind.alphabet32:
      return Uint8List.fromList(
        List.generate(size, (_) => 32 + random.nextInt(32)),
      );
    case ContentKind.alphabet64:
      return Uint8List.fromList(
        List.generate(size, (_) => 32 + random.nextInt(64)),
      );
    case ContentKind.alphabet128:
      return Uint8List.fromList(
        List.generate(size, (_) => random.nextInt(128)),
      );
    case ContentKind.skewed:
      return Uint8List.fromList(
        List.generate(
          size,
          (_) =>
              32 +
              (random.nextInt(8) == 0 ? random.nextInt(64) : random.nextInt(4)),
        ),
      );
    case ContentKind.text:
      const words = [
        'the',
        'quick',
        'brown',
        'fox',
        'jumps',
        'over',
        'lazy',
        'dog',
        'archive',
        'reader',
        'dart',
        'comic',
        'page',
        'image',
        'chapter',
        'story',
        'night',
        'light',
        'rar',
        'volume',
      ];
      final buffer = StringBuffer();
      while (buffer.length < size) {
        buffer.write(words[random.nextInt(words.length)]);
        buffer.write(random.nextInt(12) == 0 ? '\n' : ' ');
      }
      return Uint8List.fromList(
        utf8.encode(buffer.toString()).sublist(0, size),
      );
    case ContentKind.pattern:
      return Uint8List.fromList(
        List.generate(size, (index) => (index * 7 + index ~/ 256) & 0xFF),
      );
    case ContentKind.bitmap:
      return _bitmap(size);
    case ContentKind.audio:
      return _wave(size);
    case ContentKind.executable:
      return _executable(size, random);
    case ContentKind.empty:
      return Uint8List(0);
  }
}

Uint8List _bitmap(int size) {
  const width = 256;
  final height = max(1, (size - 54) ~/ (width * 3));
  final pixels = Uint8List(width * height * 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final base = (y * width + x) * 3;
      pixels[base] = (x * 3 + y * 5) & 0xFF;
      pixels[base + 1] = (x * 7 + y * 11) & 0xFF;
      pixels[base + 2] = (x * 13 + y * 17) & 0xFF;
    }
  }
  final header = Uint8List(54);
  header.setAll(0, [0x42, 0x4D]);
  _writeUint32(header, 2, 54 + pixels.length);
  _writeUint32(header, 10, 54);
  _writeUint32(header, 14, 40);
  _writeUint32(header, 18, width);
  _writeUint32(header, 22, height);
  header[26] = 1;
  header[28] = 24;
  _writeUint32(header, 34, pixels.length);
  return Uint8List.fromList([...header, ...pixels]);
}

Uint8List _wave(int size) {
  final samples = max(0, (size - 44) ~/ 4);
  final data = Uint8List(samples * 4);
  for (var i = 0; i < samples; i++) {
    final left = (12000 * sin(2 * pi * 440 * i / 44100)).round();
    final right = (9000 * sin(2 * pi * 660 * i / 44100)).round();
    data[i * 4] = left & 0xFF;
    data[i * 4 + 1] = (left >> 8) & 0xFF;
    data[i * 4 + 2] = right & 0xFF;
    data[i * 4 + 3] = (right >> 8) & 0xFF;
  }
  final header = Uint8List(44);
  header.setAll(0, ascii.encode('RIFF'));
  _writeUint32(header, 4, 36 + data.length);
  header.setAll(8, ascii.encode('WAVEfmt '));
  _writeUint32(header, 16, 16);
  _writeUint16(header, 20, 1);
  _writeUint16(header, 22, 2);
  _writeUint32(header, 24, 44100);
  _writeUint32(header, 28, 44100 * 4);
  _writeUint16(header, 32, 4);
  _writeUint16(header, 34, 16);
  header.setAll(36, ascii.encode('data'));
  _writeUint32(header, 40, data.length);
  return Uint8List.fromList([...header, ...data]);
}

Uint8List _executable(int size, Random random) {
  final bytes = Uint8List(size);
  for (var i = 0; i < size; i++) {
    bytes[i] = random.nextInt(256);
  }
  for (var i = 0; i + 5 < size; i += 37) {
    bytes[i] = 0xE8;
    bytes[i + 1] = random.nextInt(256);
    bytes[i + 2] = random.nextInt(256);
    bytes[i + 3] = random.nextInt(256);
    bytes[i + 4] = random.nextInt(256);
  }
  return bytes;
}

void _writeUint16(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >> 8) & 0xFF;
}

void _writeUint32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >> 8) & 0xFF;
  bytes[offset + 2] = (value >> 16) & 0xFF;
  bytes[offset + 3] = (value >> 24) & 0xFF;
}
