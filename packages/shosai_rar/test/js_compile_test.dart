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

  test(
    'RAR4 fixtures decode and size words compose under JavaScript',
    () async {
      final compressed = base64Encode(
        File('test/fixtures/rar4-compressed.rar').readAsBytesSync(),
      );
      final encryptedHeaders = base64Encode(
        File('test/fixtures/rar4-encrypted-headers.rar').readAsBytesSync(),
      );
      final ppmd = base64Encode(
        File('test/fixtures/rar4-ppmd.rar').readAsBytesSync(),
      );
      final allocatorFixtures = [
        'rar4-ppmd-allocator-solid',
        'rar4-ppmd-rescale',
        'rar4-ppmd-shrink-policy',
        'rar4-ppmd-glue-frontier',
        'rar4-ppmd-text-boundary',
        'rar4-ppmd-glue-cap',
      ];
      final allocatorBytes = [
        for (final name in allocatorFixtures)
          base64Encode(File('test/fixtures/$name.rar').readAsBytesSync()),
      ];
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
    for (final encoded in ${jsonEncode(allocatorBytes)}) {
      final archive = RarArchive.fromBytes(base64Decode(encoded));
      for (final entry in [...archive.entries.reversed, archive.entries.last]) {
        final bytes = entry.read();
        print('allocator \${entry.name} \${bytes.length} \${sha256.convert(bytes)}');
      }
    }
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
        final run = await Process.start('node', ['${directory.path}/main.js']);
        final stdout = run.stdout.transform(utf8.decoder).join();
        final stderr = run.stderr.transform(utf8.decoder).join();
        try {
          expect(
            await run.exitCode.timeout(const Duration(seconds: 60)),
            0,
            reason: '${await stdout}\n${await stderr}',
          );
        } finally {
          // A broken free-list traversal can loop without yielding to Dart.
          run.kill(ProcessSignal.sigkill);
          await run.exitCode;
        }
        final output = await stdout;
        expect(output, contains('audio 17684 9b5f62e7'));
        expect('audio 17684 9b5f62e7'.allMatches(output), hasLength(2));
        expect(
          output,
          contains(
            'ppmd e677db40cc2c19c8ae7b61045ce7b964b3cf851c7b8e692ba0b3c1dbecd62a96',
          ),
        );
        for (final name in allocatorFixtures) {
          final spec =
              jsonDecode(File('test/fixtures/$name.json').readAsStringSync())
                  as Map<String, dynamic>;
          final entries = spec['entries'] as List<dynamic>;
          expect(
            output,
            contains(
              [
                for (final entry in [...entries.reversed, entries.last])
                  'allocator ${entry['name']} ${entry['size']} ${entry['sha256']}',
              ].join('\n'),
            ),
          );
        }
        expect(output, contains('size 4294967419'));
        expect(output, contains('within false'));
        expect(output, contains('over true'));
      } finally {
        directory.deleteSync(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
