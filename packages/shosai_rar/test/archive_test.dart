import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shosai_rar/shosai_rar.dart';
import 'package:shosai_rar/src/crc32.dart';
import 'package:test/test.dart';

class _FixtureEntry {
  _FixtureEntry(this.name, this.size, this.crc32, this.sha256);

  final String name;
  final int size;
  final int crc32;
  final String sha256;
}

late final Map<String, _FixtureEntry> _expected;
late final String _password;

void main() {
  final fixtures = Directory('test/fixtures');
  final manifest =
      jsonDecode(File('${fixtures.path}/manifest.json').readAsStringSync())
          as Map<String, dynamic>;
  _password = manifest['password'] as String;
  _expected = {
    for (final raw in manifest['entries'] as List<dynamic>)
      (raw as Map<String, dynamic>)['name'] as String: _FixtureEntry(
        raw['name'] as String,
        raw['size'] as int,
        int.parse(raw['crc32'] as String, radix: 16),
        raw['sha256'] as String,
      ),
  };

  final supported = <String>[
    'rar5-stored',
    'rar5-compressed',
    'rar5-solid',
    'rar5-multipart',
    'rar5-encrypted',
    'rar5-encrypted-headers',
    'rar5-bla',
    'rar5-bla-encrypted',
    'rar4-stored',
    'rar4-compressed',
    'rar4-solid',
    'rar4-multipart',
    'rar4-encrypted',
    'rar4-encrypted-headers',
  ];

  for (final name in supported) {
    final encrypted = name.contains('encrypted');
    test('$name lists and decodes every entry', () {
      final archive = RarArchive.open(
        _volumes(fixtures, name),
        password: encrypted ? _password : null,
      );
      final entries = {
        for (final entry in archive.entries)
          if (!entry.isDirectory) entry.name: entry,
      };
      expect(entries.keys.toSet(), _expected.keys.toSet());
      for (final expected in _expected.values) {
        final entry = entries[expected.name]!;
        expect(entry.size, expected.size, reason: expected.name);
        final bytes = entry.read();
        expect(bytes.length, expected.size, reason: expected.name);
        expect(
          sha256.convert(bytes).toString(),
          expected.sha256,
          reason: expected.name,
        );
        if (entry.crc32 != null &&
            name != 'rar5-encrypted' &&
            !name.startsWith('rar5-bla')) {
          expect(entry.crc32, expected.crc32, reason: expected.name);
        }
      }
    });
  }

  test('RAR4 PPMd decodes', () {
    final archive = RarArchive.open(_volumes(fixtures, 'rar4-ppmd'));
    final entry = archive.entries.firstWhere((entry) => !entry.isDirectory);
    final bytes = entry.read();
    expect(bytes.length, 22277);
    expect(
      sha256.convert(bytes).toString(),
      'e677db40cc2c19c8ae7b61045ce7b964b3cf851c7b8e692ba0b3c1dbecd62a96',
    );
  });

  test('RAR4 mixed LZ and PPMd solid entries decode', () {
    final expected = {
      'cover.bmp':
          'f4c6ddc3e0e17c725884ae5c8d89b4a9a80b25405b16de6ab93777273b0abad3',
      'info.nfo':
          '86a2a0591034d4c2e32d5fa5f6089838f71c9c1e4da904f6cd9ca44094ad6b62',
      'page.bmp':
          '77ddedfd4f79a1ccc492f1e4afe35c08fd9e83f1500e4e61be685a8172cf06c8',
      'more.nfo':
          '13a1f8ebcf0a46abbb99e9d87e20ec007c133c62e6bf757b5c17eb1b093867a1',
    };
    final archive = RarArchive.open(_volumes(fixtures, 'rar4-mixed-solid'));
    final entries = [
      for (final entry in archive.entries)
        if (!entry.isDirectory) entry,
    ];
    expect(entries.map((entry) => entry.name), expected.keys);
    for (final entry in entries.reversed) {
      expect(
        sha256.convert(entry.read()).toString(),
        expected[entry.name],
        reason: entry.name,
      );
    }
  });

  test(
    'RAR4 PPMd input exhaustion is corruption',
    () {
      final archive = RarArchive.fromBytes(
        File('test/fixtures/ppmd-truncated.rar').readAsBytesSync(),
      );
      expect(
        () => archive.entries.single.read(),
        throwsA(isA<RarCorruptException>()),
      );
    },
    timeout: const Timeout(Duration(seconds: 5)),
  );

  test('RAR4 PPMd with encrypted headers decodes', () {
    final archive = RarArchive.open(
      _volumes(fixtures, 'rar4-ppmd-encrypted-headers'),
      password: _password,
    );
    final entry = archive.entries.firstWhere((entry) => !entry.isDirectory);
    final bytes = entry.read();
    expect(bytes.length, 22280);
    expect(
      sha256.convert(bytes).toString(),
      'c6ac830df91eb3792090527c80e0dd38be30ace04dc0fb9c32d0fc0a421b1ff9',
    );
  });

  test('solid entries decode in any order', () {
    for (final name in ['rar5-solid', 'rar4-solid']) {
      final archive = RarArchive.open(_volumes(fixtures, name));
      final entries = [
        for (final entry in archive.entries)
          if (!entry.isDirectory) entry,
      ].reversed.toList();
      for (final entry in entries) {
        final expected = _expected[entry.name]!;
        expect(
          sha256.convert(entry.read()).toString(),
          expected.sha256,
          reason: '$name/${entry.name}',
        );
      }
    }
  });

  test('a solid rewind reuses earlier work beyond the saved frontier', () {
    final bytes = File(
      '${fixtures.path}/rar5-checkpoint-replay.rar',
    ).readAsBytesSync();
    final hashes =
        (jsonDecode(
                  File(
                    '${fixtures.path}/rar5-checkpoint-replay.json',
                  ).readAsStringSync(),
                )
                as List)
            .cast<Map<String, dynamic>>();
    final coldSource = _CountingSource(bytes);
    final cold = RarArchive.open([coldSource]);
    coldSource.bytesRead = 0;
    expect(
      sha256.convert(cold.entries[21].read()).toString(),
      hashes[21]['sha256'],
    );
    final coldBytes = coldSource.bytesRead;

    final source = _CountingSource(bytes);
    final archive = RarArchive.open([source]);
    expect(archive.entries, hasLength(40));
    for (final page in [19, 0, 21, 5, 22, 0, 39, 21]) {
      source.bytesRead = 0;
      expect(
        sha256.convert(archive.entries[page].read()).toString(),
        hashes[page]['sha256'],
        reason: 'page $page after rewind',
      );
      if (page == 21 || page == 22) {
        expect(source.bytesRead, lessThan(coldBytes ~/ 2));
      }
    }
  });

  test('RAR4 encrypted headers require the right password', () {
    final volumes = _volumes(fixtures, 'rar4-encrypted-headers');
    expect(
      () => RarArchive.open(volumes),
      throwsA(isA<RarPasswordException>()),
    );
    expect(
      () => RarArchive.open(volumes, password: 'wrong'),
      throwsA(isA<RarPasswordException>()),
    );
  });

  test('RAR5 encrypted headers require the right password', () {
    final volumes = _volumes(fixtures, 'rar5-encrypted-headers');
    expect(
      () => RarArchive.open(volumes),
      throwsA(isA<RarPasswordException>()),
    );
    expect(
      () => RarArchive.open(volumes, password: 'wrong'),
      throwsA(isA<RarPasswordException>()),
    );
  });

  test('RAR5 password iteration exponent is bounded', () {
    for (final name in ['rar5-encrypted', 'rar5-encrypted-headers']) {
      expect(
        () => RarArchive.open(
          _volumes(fixtures, name),
          password: _password,
          limits: const RarLimits(maxPasswordIterationExponent: 14),
        ),
        throwsA(isA<RarLimitException>()),
        reason: name,
      );
    }
  });

  test('RAR5 distinct password salts are bounded', () {
    expect(
      () => RarArchive.open(
        _volumes(fixtures, 'rar5-encrypted'),
        password: _password,
        limits: const RarLimits(maxPasswordKdfPairs: 0),
      ),
      throwsA(isA<RarLimitException>()),
    );
  });

  test('RAR5 encrypted entries require the right password', () {
    final volumes = _volumes(fixtures, 'rar5-encrypted');
    for (final password in [null, 'wrong']) {
      final archive = RarArchive.open(volumes, password: password);
      final entry = archive.entries.firstWhere((entry) => !entry.isDirectory);
      expect(
        () => entry.read(),
        throwsA(isA<RarPasswordException>()),
        reason: password ?? 'missing',
      );
    }
  });

  test('RAR4 distinct password salts are bounded', () {
    final archive = RarArchive.open(
      _volumes(fixtures, 'rar4-encrypted'),
      password: _password,
      limits: const RarLimits(maxPasswordKdfPairs: 0),
    );
    final entry = archive.entries.firstWhere((entry) => !entry.isDirectory);
    expect(() => entry.read(), throwsA(isA<RarLimitException>()));
  });

  test('RAR4 header salts obey the password derivation budget', () {
    final volumes = _volumes(fixtures, 'rar4-encrypted-headers');
    expect(
      () => RarArchive.open(
        volumes,
        password: _password,
        limits: const RarLimits(maxPasswordKdfPairs: 0),
      ),
      throwsA(isA<RarLimitException>()),
    );

    // Every header and file in this archive shares one salt. Repeated
    // headers and file reads must not consume additional budget.
    final archive = RarArchive.open(
      volumes,
      password: _password,
      limits: const RarLimits(maxPasswordKdfPairs: 1),
    );
    for (final entry in archive.entries.reversed) {
      if (entry.isDirectory) continue;
      expect(
        sha256.convert(entry.read()).toString(),
        _expected[entry.name]!.sha256,
      );
      expect(
        sha256.convert(entry.read()).toString(),
        _expected[entry.name]!.sha256,
      );
    }
  });

  test('RAR4 header and file salts share one budget', () {
    final volumes = _volumes(fixtures, 'rar4-encrypted-appended');
    final archive = RarArchive.open(
      volumes,
      password: _password,
      limits: const RarLimits(maxPasswordKdfPairs: 1),
    );
    // The appended file reuses the current header salt, but the original
    // file keeps its earlier salt. Reading it needs one more derivation.
    final original = archive.entries.singleWhere(
      (entry) => entry.name == 'hello.txt',
    );
    expect(() => original.read(), throwsA(isA<RarLimitException>()));
    final appended = archive.entries.singleWhere(
      (entry) => entry.name == '空/page.txt',
    );
    expect(
      sha256.convert(appended.read()).toString(),
      _expected[appended.name]!.sha256,
    );
    expect(() => original.read(), throwsA(isA<RarLimitException>()));

    final admitted = RarArchive.open(
      volumes,
      password: _password,
      limits: const RarLimits(maxPasswordKdfPairs: 2),
    );
    expect(admitted.entries.length, 2);
    for (final entry in admitted.entries) {
      expect(
        sha256.convert(entry.read()).toString(),
        _expected[entry.name]!.sha256,
      );
    }
  });

  test('RAR4 distinct encrypted header salts share one budget', () {
    final appended = File(
      '${fixtures.path}/rar4-encrypted-appended.rar',
    ).readAsBytesSync();
    final standard = File(
      '${fixtures.path}/rar4-encrypted-headers.rar',
    ).readAsBytesSync();
    // Splice in a valid end block encrypted with another salt. Each end
    // block is an eight-byte salt followed by one padded AES block.
    final bytes = Uint8List.fromList([
      ...appended.sublist(0, appended.length - 24),
      ...standard.sublist(standard.length - 24),
    ]);
    expect(
      () => RarArchive.fromBytes(
        bytes,
        password: _password,
        limits: const RarLimits(maxPasswordKdfPairs: 1),
      ),
      throwsA(isA<RarLimitException>()),
    );
    final archive = RarArchive.fromBytes(
      bytes,
      password: _password,
      limits: const RarLimits(maxPasswordKdfPairs: 3),
    );
    for (final entry in archive.entries) {
      expect(
        sha256.convert(entry.read()).toString(),
        _expected[entry.name]!.sha256,
      );
    }
  });

  test('RAR4 encrypted entries require a password when read', () {
    final archive = RarArchive.open(_volumes(fixtures, 'rar4-encrypted'));
    final entry = archive.entries.firstWhere((entry) => !entry.isDirectory);
    expect(entry.isEncrypted, isTrue);
    expect(() => entry.read(), throwsA(isA<RarPasswordException>()));
  });

  test('entry limits are enforced before decoding', () {
    for (final name in ['rar5-compressed', 'rar4-compressed']) {
      expect(
        () => RarArchive.open(
          _volumes(fixtures, name),
          limits: const RarLimits(maxEntryBytes: 100),
        ),
        throwsA(isA<RarLimitException>()),
        reason: name,
      );
    }
  });

  test('packed input is bounded before buffering', () {
    for (final name in ['rar5-stored', 'rar4-stored']) {
      expect(
        () => RarArchive.open(
          _volumes(fixtures, name),
          limits: const RarLimits(maxPackedBytes: 100),
        ),
        throwsA(isA<RarLimitException>()),
        reason: name,
      );
    }
  });

  test('split parts cannot raise the entry limit', () {
    final files = _volumeFiles(fixtures, 'rar5-multipart');
    final second = Uint8List.fromList(files[1].readAsBytesSync());
    final patched = _patchFirstFileSize(second, 4097);
    final volumes = [
      RarBytes(files[0].readAsBytesSync()),
      RarBytes(patched),
      RarBytes(files[2].readAsBytesSync()),
    ];
    expect(
      () => RarArchive.open(
        volumes,
        limits: const RarLimits(maxEntryBytes: 4096),
      ),
      throwsA(isA<RarLimitException>()),
    );
  });

  test('filter offsets beyond one window stay absolute', () {
    final bytes = File('test/fixtures/filter-300000.rar').readAsBytesSync();
    final output = RarArchive.fromBytes(bytes).entries.single.read();
    expect(output.length, 300016);
    expect(output[37856], 65);
    expect(output.sublist(300000), [
      190,
      124,
      58,
      248,
      182,
      116,
      50,
      240,
      174,
      108,
      42,
      232,
      166,
      100,
      34,
      224,
    ]);
  });

  test('a missing final chunk header is corruption', () {
    final bytes = File('test/fixtures/chunk-no-last.rar').readAsBytesSync();
    expect(
      () => RarArchive.fromBytes(bytes).entries.single.read(),
      throwsA(isA<RarCorruptException>()),
    );
  });

  test('chunk payloads cannot exceed their packed data', () {
    final bytes = File('test/fixtures/chunk-truncated.rar').readAsBytesSync();
    expect(
      () => RarArchive.fromBytes(bytes).entries.single.read(),
      throwsA(isA<RarCorruptException>()),
    );
  });

  test('high-resolution time records use the modification-time flag', () {
    final bytes = File('test/fixtures/timestamp.rar').readAsBytesSync();
    expect(
      RarArchive.fromBytes(bytes).entries.single.modified,
      DateTime.utc(2020, 1, 2),
    );
  });

  test('truncated archives fail closed', () {
    final file = _volumeFiles(fixtures, 'rar5-compressed').first;
    final bytes = file.readAsBytesSync();
    final truncated = Uint8List.sublistView(bytes, 0, bytes.length ~/ 2);
    expect(() {
      final archive = RarArchive.fromBytes(truncated);
      for (final entry in archive.entries) {
        if (!entry.isDirectory) entry.read();
      }
    }, throwsA(isA<RarException>()));
  });

  test('multi-volume order is validated', () {
    for (final name in ['rar5-multipart', 'rar4-multipart']) {
      final files = _volumeFiles(fixtures, name);
      final sources = [
        for (final file in files) RarBytes(file.readAsBytesSync()),
      ];
      expect(
        () => RarArchive.open(sources.reversed.toList()),
        throwsA(isA<RarException>()),
        reason: '$name reversed',
      );
      expect(
        () {
          final archive = RarArchive.open([sources.first]);
          for (final entry in archive.entries) {
            if (!entry.isDirectory) entry.read();
          }
        },
        throwsA(isA<RarException>()),
        reason: '$name missing later volumes',
      );
    }
  });

  test('solid and metadata flags are exposed', () {
    for (final name in ['rar5-solid', 'rar4-solid']) {
      final archive = RarArchive.open(_volumes(fixtures, name));
      final files = [
        for (final entry in archive.entries)
          if (!entry.isDirectory) entry,
      ];
      expect(files.first.isSolid, isFalse, reason: name);
      expect(files.skip(1).any((entry) => entry.isSolid), isTrue, reason: name);
      expect(
        files.every((entry) => entry.modified != null),
        isTrue,
        reason: name,
      );
    }
  });

  test('non-RAR input is rejected', () {
    expect(
      () => RarArchive.fromBytes(Uint8List.fromList(utf8.encode('not a rar'))),
      throwsA(isA<RarFormatException>()),
    );
  });
}

List<RarByteSource> _volumes(Directory fixtures, String name) => [
  for (final file in _volumeFiles(fixtures, name))
    RarBytes(file.readAsBytesSync()),
];

class _CountingSource extends RarBytes {
  _CountingSource(super.bytes);

  var bytesRead = 0;

  @override
  Uint8List read(int offset, int length) {
    bytesRead += length;
    return super.read(offset, length);
  }
}

/// Rewrites the first file header's unpacked size in a split volume and
/// repairs the header CRC. Used to exercise admission limits on later parts.
Uint8List _patchFirstFileSize(Uint8List bytes, int newSize) {
  var offset = 8;
  while (offset + 4 <= bytes.length) {
    final headerSize = _readVint(bytes, offset + 4);
    final headerStart = headerSize.$2;
    final headerEnd = headerStart + headerSize.$1;
    if (headerEnd > bytes.length) break;
    var position = headerStart;
    final type = _readVint(bytes, position);
    position = type.$2;
    final flags = _readVint(bytes, position);
    position = flags.$2;
    var dataSize = 0;
    if (flags.$1 & 1 != 0) {
      final extra = _readVint(bytes, position);
      position = extra.$2;
    }
    if (flags.$1 & 2 != 0) {
      final data = _readVint(bytes, position);
      dataSize = data.$1;
      position = data.$2;
    }
    if (type.$1 == 2) {
      final fileFlags = _readVint(bytes, position);
      position = fileFlags.$2;
      final size = _readVint(bytes, position);
      final width = size.$2 - position;
      bytes.setRange(position, size.$2, _encodeVint(newSize, width));
      final crc = crc32Of(Uint8List.sublistView(bytes, offset + 4, headerEnd));
      bytes[offset] = crc & 0xFF;
      bytes[offset + 1] = (crc >> 8) & 0xFF;
      bytes[offset + 2] = (crc >> 16) & 0xFF;
      bytes[offset + 3] = (crc >> 24) & 0xFF;
      return bytes;
    }
    offset = headerEnd + dataSize;
  }
  throw StateError('the volume holds no file header');
}

(int, int) _readVint(Uint8List bytes, int offset) {
  var value = 0;
  var shift = 0;
  while (true) {
    if (offset >= bytes.length) throw StateError('truncated vint');
    final byte = bytes[offset++];
    value |= (byte & 0x7F) << shift;
    if (byte & 0x80 == 0) return (value, offset);
    shift += 7;
    if (shift > 63) throw StateError('vint is too long');
  }
}

Uint8List _encodeVint(int value, int width) {
  final bytes = Uint8List(width);
  var remaining = value;
  for (var index = 0; index < width; index++) {
    bytes[index] = (remaining & 0x7F) | (index == width - 1 ? 0 : 0x80);
    remaining >>= 7;
  }
  if (remaining != 0) throw StateError('value does not fit its vint width');
  return bytes;
}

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
