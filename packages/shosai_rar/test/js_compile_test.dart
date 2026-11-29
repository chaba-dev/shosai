import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('the package compiles to JavaScript', () {
    final directory = Directory.systemTemp.createTempSync('shosai-js-');
    try {
      final entrypoint = File('${directory.path}/main.dart')
        ..writeAsStringSync('''
import 'package:shosai_rar/shosai_rar.dart';

void main() {
  print(RarFormat.rar4);
}
''');
      final result = Process.runSync(Platform.resolvedExecutable, [
        'compile',
        'js',
        '--packages=.dart_tool/package_config.json',
        '-o',
        '${directory.path}/main.js',
        entrypoint.path,
      ], workingDirectory: Directory.current.path);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    } finally {
      directory.deleteSync(recursive: true);
    }
  });

  test('RAR4 fixtures decode and size words compose under JavaScript', () {
    final compressed = base64Encode(
      File('test/fixtures/rar4-compressed.rar').readAsBytesSync(),
    );
    final encryptedHeaders = base64Encode(
      File('test/fixtures/rar4-encrypted-headers.rar').readAsBytesSync(),
    );
    final ppmd = base64Encode(
      File('test/fixtures/rar4-ppmd.rar').readAsBytesSync(),
    );
    final password =
        (jsonDecode(File('test/fixtures/manifest.json').readAsStringSync())
                as Map<String, dynamic>)['password']
            as String;
    final directory = Directory.systemTemp.createTempSync('shosai-js-run-');
    try {
      final entrypoint = File('${directory.path}/main.dart')
        ..writeAsStringSync('''
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shosai_rar/shosai_rar.dart';
import 'package:shosai_rar/src/crc32.dart';
import 'package:shosai_rar/src/rar4/reader.dart';

void main() {
  for (final archive in [
    (bytes: '$compressed', password: null),
    (bytes: '$encryptedHeaders', password: '$password'),
  ]) {
    final decoded = RarArchive.fromBytes(
      base64Decode(archive.bytes),
      password: archive.password,
    );
    final entry = decoded.entries.firstWhere((entry) => entry.name == 'audio.wav');
    final bytes = entry.read();
    print('audio \${bytes.length} \${crc32Of(bytes).toRadixString(16)}');
    }
    final ppmdArchive = RarArchive.fromBytes(base64Decode('$ppmd'));
    final ppmdBytes = ppmdArchive.entries
      .firstWhere((entry) => entry.name == 'work/ppmd.txt')
      .read();
    print('ppmd \${sha256.convert(ppmdBytes)}');
    print('size \${rar4ComposeSize(123, 1)}');
  print('within \${rar4SizeExceeds(123, 1, 4294967419)}');
  print('over \${rar4SizeExceeds(124, 1, 4294967419)}');
}
''');
      final compile = Process.runSync(Platform.resolvedExecutable, [
        'compile',
        'js',
        '--packages=.dart_tool/package_config.json',
        '-o',
        '${directory.path}/main.js',
        entrypoint.path,
      ], workingDirectory: Directory.current.path);
      expect(
        compile.exitCode,
        0,
        reason: '${compile.stdout}\n${compile.stderr}',
      );
      final run = Process.runSync('node', ['${directory.path}/main.js']);
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final output = run.stdout as String;
      expect(output, contains('audio 17684 9b5f62e7'));
      expect('audio 17684 9b5f62e7'.allMatches(output), hasLength(2));
      expect(
        output,
        contains(
          'ppmd e677db40cc2c19c8ae7b61045ce7b964b3cf851c7b8e692ba0b3c1dbecd62a96',
        ),
      );
      expect(output, contains('size 4294967419'));
      expect(output, contains('within false'));
      expect(output, contains('over true'));
    } finally {
      directory.deleteSync(recursive: true);
    }
  });
}
