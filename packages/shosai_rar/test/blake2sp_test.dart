import 'dart:convert';
import 'dart:typed_data';

import 'package:shosai_rar/src/blake2sp.dart';
import 'package:shosai_rar/src/entry_data.dart';
import 'package:shosai_rar/src/errors.dart';
import 'package:shosai_rar/src/types.dart';
import 'package:shosai_rar/src/volume.dart';
import 'package:test/test.dart';

void main() {
  test('BLAKE2sp matches the reference vectors', () {
    expect(
      _hex(blake2sp(Uint8List(0))),
      'dd0e891776933f43c7d032b08a917e25741f8aa9a12c12e1cac8801500f2ca4f',
    );
    expect(
      _hex(blake2sp(Uint8List.fromList(utf8.encode('abc')))),
      '70f75b58f1fecab821db43c88ad84edde5a52600616cd22517b7bb14d440a7d5',
    );
    expect(
      _hex(blake2sp(Uint8List.fromList(List.generate(1000, (index) => index)))),
      '7e2830f74fc7c4d224a201b46f95e37ebbfb56dddc492f8227e4d905201734b8',
    );
  });

  test('EntryData rejects a mismatched BLAKE2 hash', () {
    final bytes = Uint8List.fromList(utf8.encode('abc'));
    final entry = EntryData(
      name: 'abc.txt',
      size: bytes.length,
      isDirectory: false,
      isEncrypted: false,
      isSolid: false,
      method: 0,
      dictionarySize: 0,
      compressionVersion: 0,
      crc32: null,
      modified: null,
      password: null,
      hash: Uint8List(32),
      segments: [
        PackedSegment(
          volume: Volume(RarBytes(bytes)),
          offset: 0,
          length: bytes.length,
        ),
      ],
    );
    expect(() => entry.read(), throwsA(isA<RarCorruptException>()));
  });

  test('EntryData accepts the keyed BLAKE2 MAC', () {
    final bytes = Uint8List.fromList(utf8.encode('abc'));
    final key = Uint8List.fromList(List.generate(32, (index) => index));
    final entry = EntryData(
      name: 'abc.txt',
      size: bytes.length,
      isDirectory: false,
      isEncrypted: true,
      isSolid: false,
      decryptsData: true,
      packedTransformer: (packed) => packed,
      method: 0,
      dictionarySize: 0,
      compressionVersion: 0,
      crc32: null,
      modified: null,
      password: 'unused',
      hashKey: () => key,
      hash: _fromHex(
        '79cfc353280383af47e263a18ec6429124cf6e644cfa6f693ceb1e6444cd7d58',
      ),
      segments: [
        PackedSegment(
          volume: Volume(RarBytes(bytes)),
          offset: 0,
          length: bytes.length,
        ),
      ],
    );
    expect(entry.read(), bytes);
  });

  test('EntryData accepts the matching BLAKE2 hash', () {
    final bytes = Uint8List.fromList(utf8.encode('abc'));
    final entry = EntryData(
      name: 'abc.txt',
      size: bytes.length,
      isDirectory: false,
      isEncrypted: false,
      isSolid: false,
      method: 0,
      dictionarySize: 0,
      compressionVersion: 0,
      crc32: null,
      modified: null,
      password: null,
      hash: blake2sp(bytes),
      segments: [
        PackedSegment(
          volume: Volume(RarBytes(bytes)),
          offset: 0,
          length: bytes.length,
        ),
      ],
    );
    expect(entry.read(), bytes);
  });
}

String _hex(Uint8List bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Uint8List _fromHex(String text) => Uint8List.fromList([
  for (var index = 0; index < text.length; index += 2)
    int.parse(text.substring(index, index + 2), radix: 16),
]);
