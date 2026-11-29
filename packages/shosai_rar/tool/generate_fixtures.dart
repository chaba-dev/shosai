// Regenerates the committed RAR fixtures and their manifest.
//
// Requires the RAR authoring binary:
//   dart run tool/generate_fixtures.dart --rar=/path/to/rar
//
// The source files are generated deterministically and removed afterwards;
// only the archives and manifest.json are written to test/fixtures.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'property/case.dart';
import 'property/content.dart';

const _password = 'shosai';

void main(List<String> arguments) {
  var rar = Platform.environment['RAR'] ?? 'rar';
  var output = 'test/fixtures';
  for (final argument in arguments) {
    if (argument.startsWith('--rar=')) {
      rar = argument.substring(6);
    } else if (argument.startsWith('--output=')) {
      output = argument.substring(9);
    } else {
      stderr.writeln('Unknown option: $argument');
      exit(2);
    }
  }
  if (!File(rar).existsSync()) {
    stderr.writeln('RAR authoring binary not found: $rar');
    exit(2);
  }

  final outputDirectory = Directory(output).absolute
    ..createSync(recursive: true);
  final generated = Directory.systemTemp.createTempSync('shosai-rar-output-');
  final source = Directory.systemTemp.createTempSync('shosai-rar-fixtures-');
  try {
    final files = _writeSources(source.path);
    final windowSource = Directory('${source.path}/window')..createSync();
    final windowFiles = _writeWindowSources(windowSource.path);
    final mixedSource = Directory('${source.path}/mixed')..createSync();
    final mixedFiles = _writeMixedSources(mixedSource.path);
    final archives = <String, List<String>>{
      'rar5-stored': ['-ma5', '-m0'],
      'rar5-compressed': ['-ma5', '-m3', '-md1m'],
      'rar5-solid': ['-ma5', '-m3', '-md1m', '-s'],
      'rar5-encrypted': ['-ma5', '-m3', '-md1m', '-p$_password'],
      'rar5-encrypted-headers': ['-ma5', '-m3', '-md1m', '-hp$_password'],
      'rar5-bla': ['-ma5', '-m3', '-md1m', '-htb'],
      'rar5-bla-encrypted': ['-ma5', '-m3', '-md1m', '-htb', '-p$_password'],
      'rar4-stored': ['-ma4', '-m0'],
      'rar4-compressed': ['-ma4', '-m3', '-md1m'],
      'rar4-solid': ['-ma4', '-m3', '-md1m', '-s'],
      'rar4-encrypted': ['-ma4', '-m3', '-md1m', '-p$_password'],
      'rar4-encrypted-headers': ['-ma4', '-m3', '-md1m', '-hp$_password'],
    };
    for (final entry in archives.entries) {
      _createArchive(
        rar,
        source.path,
        '${generated.path}/${entry.key}.rar',
        entry.value,
        names: entry.key.startsWith('rar5-bla')
            ? [for (final file in files) file.name]
            : null,
      );
    }
    for (final version in [5, 4]) {
      _createArchive(
        rar,
        source.path,
        '${generated.path}/rar$version-multipart.rar',
        ['-ma$version', '-m3', '-md1m', '-v4k'],
      );
    }
    // Updating an encrypted archive keeps the original file salt while
    // re-encrypting headers and the appended file with the new session salt.
    for (final name in ['hello.txt', '空/page.txt']) {
      _createArchive(
        rar,
        source.path,
        '${generated.path}/rar4-encrypted-appended.rar',
        ['-ma4', '-m3', '-md1m', '-hp$_password'],
        names: [name],
      );
    }
    _createArchive(
      rar,
      windowSource.path,
      '${generated.path}/rar4-window-filter.rar',
      ['-ma4', '-m3', '-md64k'],
      names: [for (final file in windowFiles) file.name],
    );
    _createArchive(
      rar,
      mixedSource.path,
      '${generated.path}/rar4-mixed-solid.rar',
      ['-ma4', '-m5', '-s', '-ds', '-mct'],
      names: [for (final file in mixedFiles) file.name],
    );

    final allocatorCases = CaseSpec.ppmdAllocatorCases();
    for (final spec in allocatorCases) {
      final name = spec.id.replaceFirst('matrix-', 'rar4-');
      final directory = Directory('${source.path}/$name')..createSync();
      final entries = <Map<String, Object>>[];
      for (final file in spec.files) {
        final bytes = file.bytes();
        File('${directory.path}/${file.path}')
          ..writeAsBytesSync(bytes)
          ..setLastModifiedSync(DateTime(2020, 1, 2, 3, 4, 6));
        entries.add({
          'name': file.path,
          'size': bytes.length,
          'crc32': _crc32(bytes),
          'sha256': sha256.convert(bytes).toString(),
        });
      }
      _createArchive(
        rar,
        directory.path,
        '${generated.path}/$name.rar',
        ['-ma4', '-m${spec.level}', if (spec.solid) '-s', ...spec.extraArgs],
        names: [for (final file in spec.files) file.path],
      );
      File('${generated.path}/$name.json').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert({'entries': entries})}\n',
      );
    }

    final manifest = {
      'password': _password,
      'entries': [
        for (final file in files)
          {
            'name': file.name,
            'size': file.bytes.length,
            'crc32': _crc32(file.bytes),
            'sha256': sha256.convert(file.bytes).toString(),
          },
      ],
    };
    File('${generated.path}/manifest.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
    );
    final windowManifest = {
      'entries': [
        for (final file in windowFiles)
          {
            'name': file.name,
            'size': file.bytes.length,
            'crc32': _crc32(file.bytes),
            'sha256': sha256.convert(file.bytes).toString(),
          },
      ],
    };
    File('${generated.path}/rar4-window-filter.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(windowManifest)}\n',
    );
    for (final file in generated.listSync().whereType<File>()) {
      file.copySync('${outputDirectory.path}/${file.uri.pathSegments.last}');
    }
    stdout.writeln(
      'Wrote ${archives.length + 5 + allocatorCases.length} archives and manifests to '
      '${outputDirectory.path}',
    );
  } finally {
    source.deleteSync(recursive: true);
    generated.deleteSync(recursive: true);
  }
}

class _SourceFile {
  _SourceFile(this.name, this.bytes);

  final String name;
  final Uint8List bytes;
}

List<_SourceFile> _writeWindowSources(String root) {
  final files = <_SourceFile>[
    _SourceFile('window.txt', generateContent(ContentKind.text, 602100, 123)),
    _SourceFile('large.bmp', generateContent(ContentKind.bitmap, 300000, 4)),
  ];
  for (final file in files) {
    final path = '$root/${file.name}';
    File(path).parent.createSync(recursive: true);
    File(path).writeAsBytesSync(file.bytes);
  }
  return files;
}

List<_SourceFile> _writeMixedSources(String root) {
  final files = <_SourceFile>[
    _SourceFile('cover.bmp', generateContent(ContentKind.bitmap, 300000, 4)),
    _SourceFile('info.nfo', generateContent(ContentKind.text, 22277, 99)),
    _SourceFile('page.bmp', generateContent(ContentKind.executable, 200000, 5)),
    _SourceFile('more.nfo', generateContent(ContentKind.text, 40000, 101)),
  ];
  for (final file in files) {
    File('$root/${file.name}').writeAsBytesSync(file.bytes);
  }
  return files;
}

List<_SourceFile> _writeSources(String root) {
  final files = <_SourceFile>[
    _SourceFile('hello.txt', Uint8List.fromList(utf8.encode(_helloText()))),
    _SourceFile('data.bin', _randomBytes(4096, 1)),
    _SourceFile('pattern.bin', _patternBytes(8192)),
    _SourceFile('empty.bin', Uint8List(0)),
    _SourceFile(
      '空/page.txt',
      Uint8List.fromList(utf8.encode('日本語のページです。\n' * 50)),
    ),
    _SourceFile('image.bmp', _bitmap()),
    _SourceFile('audio.wav', _wave()),
  ];
  for (final file in files) {
    final path = '$root/${file.name}';
    File(path).parent.createSync(recursive: true);
    File(path).writeAsBytesSync(file.bytes);
  }
  return files;
}

void _createArchive(
  String rar,
  String workingDirectory,
  String archive,
  List<String> options, {
  List<String>? names,
}) {
  final archiveNames =
      names ??
      (Directory(workingDirectory)
          .listSync()
          .map(
            (entity) =>
                entity.uri.pathSegments.lastWhere((part) => part.isNotEmpty),
          )
          .toList()
        ..sort());
  final result = Process.runSync(
    rar,
    ['a', ...options, archive, ...archiveNames],
    workingDirectory: workingDirectory,
    stdoutEncoding: null,
    stderrEncoding: null,
  );
  if (result.exitCode != 0) {
    throw StateError('rar ${options.join(' ')} failed: ${result.stderr}');
  }
}

String _helloText() {
  final buffer = StringBuffer();
  while (buffer.length < 2600) {
    buffer.write(
      'Shosai RAR fixture. The quick brown fox jumps over the lazy dog.\n',
    );
  }
  return buffer.toString();
}

Uint8List _randomBytes(int size, int seed) {
  final random = Random(seed);
  return Uint8List.fromList(List.generate(size, (_) => random.nextInt(256)));
}

Uint8List _patternBytes(int size) =>
    Uint8List.fromList(List.generate(size, (i) => (i * 7 + i ~/ 256) & 0xFF));

Uint8List _bitmap() {
  const width = 64;
  const height = 64;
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

Uint8List _wave() {
  const sampleRate = 44100;
  const frames = sampleRate ~/ 10;
  final data = Uint8List(frames * 4);
  for (var i = 0; i < frames; i++) {
    final left = (12000 * sin(2 * pi * 440 * i / sampleRate)).round();
    final right = (9000 * sin(2 * pi * 660 * i / sampleRate)).round();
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
  _writeUint32(header, 24, sampleRate);
  _writeUint32(header, 28, sampleRate * 4);
  _writeUint16(header, 32, 4);
  _writeUint16(header, 34, 16);
  header.setAll(36, ascii.encode('data'));
  _writeUint32(header, 40, data.length);
  return Uint8List.fromList([...header, ...data]);
}

String _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1;
    }
  }
  return ((crc ^ 0xFFFFFFFF) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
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
