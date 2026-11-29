import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shosai_rar/shosai_rar.dart';
import 'package:shosai_rar/src/crc32.dart';
import 'package:shosai_rar/src/rar4/reader.dart';
import 'package:shosai_rar/src/rar4/unpack.dart';
import 'package:test/test.dart';

void main() {
  final fixtures = Directory('test/fixtures');
  final manifest =
      jsonDecode(File('${fixtures.path}/manifest.json').readAsStringSync())
          as Map<String, dynamic>;

  test('RAR4 64 KiB dictionary and filter targets stay absolute', () {
    final spec =
        jsonDecode(
              File(
                '${fixtures.path}/rar4-window-filter.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final archive = RarArchive.fromBytes(
      File('${fixtures.path}/rar4-window-filter.rar').readAsBytesSync(),
    );
    final entries = {
      for (final entry in archive.entries)
        if (!entry.isDirectory) entry.name: entry,
    };
    for (final raw in spec['entries'] as List<dynamic>) {
      final expected = raw as Map<String, dynamic>;
      final entry = entries[expected['name']]!;
      final bytes = entry.read();
      expect(bytes.length, expected['size'], reason: entry.name);
      expect(
        sha256.convert(bytes).toString(),
        expected['sha256'],
        reason: entry.name,
      );
    }
  });

  for (final fixture in [
    'rar4-ppmd-allocator-solid',
    'rar4-ppmd-rescale',
    'rar4-ppmd-shrink-policy',
    'rar4-ppmd-glue-frontier',
    'rar4-ppmd-text-boundary',
    'rar4-ppmd-glue-cap',
  ]) {
    test(
      '$fixture preserves bytes across repeated out-of-order reads',
      () async {
        final spec =
            jsonDecode(
                  File('${fixtures.path}/$fixture.json').readAsStringSync(),
                )
                as Map<String, dynamic>;
        final expected = {
          for (final entry in spec['entries'] as List<dynamic>)
            entry['name'] as String: entry as Map<String, dynamic>,
        };
        final replies = ReceivePort();
        final worker = await Isolate.spawn(_readAllocatorFixture, (
          '${fixtures.path}/$fixture.rar',
          replies.sendPort,
        ));
        try {
          final result = await replies.first.timeout(
            const Duration(seconds: 20),
          );
          if (result is RemoteError) throw result;
          final (names, solid, reads) =
              result as (List<String>, bool, List<(String, int, String)>);
          expect(names, expected.keys);
          if (fixture.endsWith('-solid')) expect(solid, isTrue);
          expect(reads.map((read) => read.$1), [...names.reversed, names.last]);
          for (final (name, size, hash) in reads) {
            expect(size, expected[name]!['size'], reason: name);
            expect(hash, expected[name]!['sha256'], reason: name);
          }
        } finally {
          // The test isolate must stay responsive if glue loops indefinitely.
          worker.kill(priority: Isolate.immediate);
          replies.close();
        }
      },
    );
  }

  test('RAR4 wrong data passwords fail on every entry', () {
    final archive = RarArchive.open(
      _volumes(fixtures, 'rar4-encrypted'),
      password: 'definitely-wrong-password',
    );
    for (final entry in archive.entries) {
      if (entry.isDirectory) continue;
      expect(
        () => entry.read(),
        throwsA(isA<RarPasswordException>()),
        reason: entry.name,
      );
    }
  });

  test('RAR4 encrypted header budgets are limits, not password errors', () {
    expect(
      () => RarArchive.open(
        _volumes(fixtures, 'rar4-encrypted-headers'),
        password: manifest['password'] as String,
        limits: const RarLimits(maxHeaderBytes: 32),
      ),
      throwsA(isA<RarLimitException>()),
    );
  });

  test('RAR4 compressed streams require an end marker', () {
    final reader = Rar4Reader(
      _volumes(fixtures, 'rar4-compressed'),
      limits: const RarLimits(),
    );
    final entry = reader.entries.firstWhere(
      (entry) => !entry.isDirectory && entry.method != 0,
    );
    final packed = entry.packedBytes();
    final decoder = Rar4Decoder(maxHistoryBytes: entry.dictionarySize);
    expect(
      () => decoder.decode(
        packed: Uint8List.sublistView(packed, 0, packed.length - 1),
        unpackedSize: entry.size,
        windowSize: entry.dictionarySize,
        solid: false,
      ),
      throwsA(isA<RarCorruptException>()),
    );
  });

  test('RAR4 large size fields are bounds checked', () {
    final bytes = Uint8List.fromList(
      File('${fixtures.path}/rar4-compressed.rar').readAsBytesSync(),
    );
    final header = _firstFileHeader(bytes);
    bytes[header + 4] |= 0x01; // _lhdLarge
    _repairHeaderCrc(bytes, header);
    expect(
      () => RarArchive.fromBytes(bytes),
      throwsA(isA<RarCorruptException>()),
    );
  });

  test('RAR4 split parts cannot change their declared size', () {
    final files = _volumeFiles(fixtures, 'rar4-multipart');
    final second = Uint8List.fromList(files[1].readAsBytesSync());
    final header = _findFileHeader(second, splitBefore: true);
    _writeUint32(second, header + 11, 999999);
    _repairHeaderCrc(second, header);
    expect(
      () => RarArchive.open([
        RarBytes(files[0].readAsBytesSync()),
        RarBytes(second),
        RarBytes(files[2].readAsBytesSync()),
        RarBytes(files[3].readAsBytesSync()),
      ]),
      throwsA(isA<RarCorruptException>()),
    );
  });

  test('RAR4 keeps an exact zero final split CRC', () {
    final files = _volumeFiles(fixtures, 'rar4-multipart');
    final second = Uint8List.fromList(files[1].readAsBytesSync());
    final header = _findFileHeader(second, splitBefore: true);
    _writeUint32(second, header + 16, 0);
    _repairHeaderCrc(second, header);
    final archive = RarArchive.open([
      RarBytes(files[0].readAsBytesSync()),
      RarBytes(second),
      RarBytes(files[2].readAsBytesSync()),
      RarBytes(files[3].readAsBytesSync()),
    ]);
    final audio = archive.entries.firstWhere(
      (entry) => entry.name == 'audio.wav',
    );
    expect(audio.crc32, 0);
  });

  test('RAR4 multipart packed budgets cover every part', () {
    expect(
      () => RarArchive.open(
        _volumes(fixtures, 'rar4-multipart'),
        limits: const RarLimits(maxPackedBytes: 5000),
      ),
      throwsA(isA<RarLimitException>()),
    );
  });

  test('RAR4 size words compose without 32-bit truncation', () {
    expect(rar4SizeExceeds(123, 1, 4294967419), isFalse);
    expect(rar4SizeExceeds(124, 1, 4294967419), isTrue);
    expect(rar4ComposeSize(123, 1), 4294967419);
    expect(
      () => rar4ComposeSize(0, 0x200000),
      throwsA(isA<RarCorruptException>()),
    );
  });
}

void _readAllocatorFixture((String, SendPort) request) {
  final (path, reply) = request;
  try {
    final archive = RarArchive.fromBytes(File(path).readAsBytesSync());
    final reads = <(String, int, String)>[];
    // Tail first replays the head; head next resets the solid model; tail
    // again must continue without retaining stale allocator state.
    for (final entry in [...archive.entries.reversed, archive.entries.last]) {
      final bytes = entry.read();
      reads.add((entry.name, bytes.length, sha256.convert(bytes).toString()));
    }
    reply.send((
      archive.entries.map((entry) => entry.name).toList(),
      archive.entries.last.isSolid,
      reads,
    ));
  } catch (error, stack) {
    reply.send(RemoteError(error.toString(), stack.toString()));
  }
}

List<RarByteSource> _volumes(Directory fixtures, String name) => [
  for (final file in _volumeFiles(fixtures, name))
    RarBytes(file.readAsBytesSync()),
];

int _firstFileHeader(Uint8List bytes) {
  var position = 7;
  while (position + 7 <= bytes.length) {
    final headerSize = _uint16(bytes, position + 5);
    final type = bytes[position + 2];
    final flags = _uint16(bytes, position + 3);
    final dataSize =
        (type == 0x74 || ((flags & 0x8000) != 0 && headerSize >= 11))
        ? _uint32(bytes, position + 7)
        : 0;
    if (type == 0x74) return position;
    position += headerSize + dataSize;
  }
  throw StateError('no RAR4 file header');
}

int _findFileHeader(Uint8List bytes, {required bool splitBefore}) {
  var position = 7;
  while (position + 7 <= bytes.length) {
    final headerSize = _uint16(bytes, position + 5);
    final type = bytes[position + 2];
    final flags = _uint16(bytes, position + 3);
    final dataSize =
        (type == 0x74 || ((flags & 0x8000) != 0 && headerSize >= 11))
        ? _uint32(bytes, position + 7)
        : 0;
    if (type == 0x74 && ((flags & 0x0001) != 0) == splitBefore) {
      return position;
    }
    position += headerSize + dataSize;
  }
  throw StateError('no matching RAR4 file header');
}

void _writeUint32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >> 8) & 0xFF;
  bytes[offset + 2] = (value >> 16) & 0xFF;
  bytes[offset + 3] = (value >> 24) & 0xFF;
}

void _repairHeaderCrc(Uint8List bytes, int offset) {
  final headerSize = _uint16(bytes, offset + 5);
  final crc = crc32Of(
    Uint8List.sublistView(bytes, offset + 2, offset + headerSize),
  );
  bytes[offset] = crc & 0xFF;
  bytes[offset + 1] = (crc >> 8) & 0xFF;
}

int _uint16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _uint32(Uint8List bytes, int offset) =>
    (bytes[offset] |
        (bytes[offset + 1] << 8) |
        (bytes[offset + 2] << 16) |
        (bytes[offset + 3] << 24)) &
    0xFFFFFFFF;

List<File> _volumeFiles(Directory fixtures, String name) {
  final files = fixtures
      .listSync()
      .whereType<File>()
      .where(
        (file) => RegExp(
          '^${RegExp.escape(name)}(?:\\.part\\d+)?\\.rar\$',
        ).hasMatch(file.uri.pathSegments.last),
      )
      .toList();
  files.sort((a, b) => _volumeNumber(a.path).compareTo(_volumeNumber(b.path)));
  return files;
}

int _volumeNumber(String path) {
  final match = RegExp(r'\.part(\d+)\.rar$').firstMatch(path);
  return match == null ? 0 : int.parse(match.group(1)!);
}
