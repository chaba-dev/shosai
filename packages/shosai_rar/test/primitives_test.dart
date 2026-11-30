import 'dart:convert';
import 'dart:typed_data';

import 'package:shosai_rar/src/bit_reader.dart';
import 'package:shosai_rar/src/bytes.dart';
import 'package:shosai_rar/src/crc32.dart';
import 'package:shosai_rar/src/errors.dart';
import 'package:shosai_rar/src/huffman.dart';
import 'package:shosai_rar/src/rar5_crypto.dart';
import 'package:test/test.dart';

void main() {
  group('crc32Of', () {
    test('matches the published check vectors', () {
      expect(crc32Of(const []), 0);
      expect(crc32Of(utf8.encode('123456789')), 0xCBF43926);
      expect(
        crc32Of(utf8.encode('The quick brown fox jumps over the lazy dog')),
        0x414FA339,
      );
    });
  });

  group('rar5PswCheckValid', () {
    test('accepts the first four SHA-256 bytes of the verifier', () {
      expect(
        rar5PswCheckValid(
          Uint8List.fromList([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07]),
          Uint8List.fromList([0x8A, 0x85, 0x1F, 0xF8]),
        ),
        isTrue,
      );
    });

    test('rejects a damaged verifier checksum', () {
      expect(
        rar5PswCheckValid(
          Uint8List.fromList([0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA, 0x99, 0x88]),
          Uint8List.fromList([0x48, 0x42, 0x6D, 0xEC]),
        ),
        isFalse,
      );
    });
  });

  group('BitReader', () {
    test('reads the most significant bit first across byte boundaries', () {
      final reader = BitReader(Uint8List.fromList([0xB2, 0x40]));
      expect(reader.read(1), 1);
      expect(reader.read(3), 0x3);
      expect(reader.read(4), 0x2);
      expect(reader.read(8), 0x40);
      expect(reader.bitPosition, 16);
    });

    test('returns zero bits past the end', () {
      final reader = BitReader(Uint8List.fromList([0x80]));
      expect(reader.read(1), 1);
      reader.skip(7);
      expect(reader.read(3), 0);
      expect(reader.bitsRemaining, -3);
    });

    test('aligns to the next byte', () {
      final reader = BitReader(Uint8List.fromList([0xFF, 0x0F]));
      reader.read(3);
      expect(reader.isByteAligned, isFalse);
      reader.alignToByte();
      expect(reader.read(8), 0x0F);
    });
  });

  group('ByteCursor', () {
    test('reads little-endian integers', () {
      final cursor = ByteCursor(
        Uint8List.fromList([0x34, 0x12, 0x78, 0x56, 0x34, 0x12]),
      );
      expect(cursor.readUint16(), 0x1234);
      expect(cursor.readUint32(), 0x12345678);
      expect(cursor.remaining, 0);
    });

    test('reads a 64-bit integer without truncating its high word', () {
      final cursor = ByteCursor(
        Uint8List.fromList([0x7B, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00]),
      );
      expect(cursor.readUint64(), 0x10000007B);
    });

    test('reads zero-padded and multi-byte vints', () {
      expect(
        ByteCursor(Uint8List.fromList([0x80, 0x80, 0x01])).readVint(),
        0x4000,
      );
      expect(ByteCursor(Uint8List.fromList([0xFF, 0x7F])).readVint(), 0x3FFF);
    });

    test('rejects a variable-length integer that overflows', () {
      expect(
        () => ByteCursor(
          Uint8List.fromList([...List.filled(9, 0xFF), 0x01]),
        ).readVint(),
        throwsA(isA<RarCorruptException>()),
      );
    });

    test('reports truncation as corruption', () {
      expect(
        () => ByteCursor(Uint8List.fromList([0x80])).readVint(),
        throwsA(isA<RarCorruptException>()),
      );
      expect(
        () => ByteCursor(Uint8List.fromList([0x01])).readBytes(2),
        throwsA(isA<RarCorruptException>()),
      );
    });
  });

  group('HuffmanTable', () {
    test('decodes canonical codes', () {
      final table = HuffmanTable.fromLengths(const [1, 2, 3, 3]);
      final reader = BitReader(_bits('0111100110'));
      expect(
        [for (var index = 0; index < 5; index++) table.decode(reader)],
        [0, 3, 1, 0, 2],
      );
    });

    test('rejects oversubscribed tables', () {
      expect(
        () => HuffmanTable.fromLengths(const [1, 1, 1]),
        throwsA(isA<RarCorruptException>()),
      );
    });

    test('rejects codes that are not in the table', () {
      final table = HuffmanTable.fromLengths(const [1, 0]);
      final reader = BitReader(_bits('1'));
      expect(() => table.decode(reader), throwsA(isA<RarCorruptException>()));
    });
  });
}

/// Packs a string of `0` and `1` characters into bytes, first bit first.
Uint8List _bits(String text) {
  final bytes = Uint8List((text.length + 7) ~/ 8);
  for (var index = 0; index < text.length; index++) {
    if (text[index] == '1') bytes[index ~/ 8] |= 0x80 >> (index % 8);
  }
  return bytes;
}
