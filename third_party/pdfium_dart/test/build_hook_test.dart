import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:test/test.dart';

import '../hook/build.dart' as hook;

void main() {
  for (final (os, arch, target, filename) in [
    (OS.linux, Architecture.x64, 'linux-x64', 'libpdfium.so'),
    (OS.macOS, Architecture.arm64, 'mac-arm64', 'libpdfium.dylib'),
    (OS.android, Architecture.arm64, 'android-arm64', 'libpdfium.so'),
  ]) {
    test('bundles the $target input without network access', () async {
      final directory = Directory.systemTemp.createTempSync('pdfium-input-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final archive = Archive();
      final library = utf8.encode('library for $target');
      archive.addFile(ArchiveFile('lib/$filename', library.length, library));
      final bytes = GZipEncoder().encode(TarEncoder().encode(archive));
      final inputFile = File('${directory.path}/pdfium-$target.tgz')
        ..writeAsBytesSync(bytes);

      await HttpOverrides.runZoned(
        () => testCodeBuildHook(
          targetOS: os,
          targetArchitecture: arch,
          mainMethod: (args) => build(
            args,
            (input, output) => hook.buildPdfium(
              input,
              output,
              archivesDirectory: directory.path,
              archiveSha256: {target: sha256.convert(bytes).toString()},
            ),
          ),
          check: (input, output) {
            final asset = output.assets.code.single;
            expect(File.fromUri(asset.file!).readAsBytesSync(), library);
            expect(asset.file!.path, isNot(startsWith(directory.path)));
            expect(inputFile.readAsBytesSync(), bytes);
            expect(
              output.dependencies,
              unorderedEquals([
                input.packageRoot.resolve('hook/pdfium_archives.json'),
                inputFile.uri,
                asset.file!,
              ]),
            );
          },
        ),
        createHttpClient: (_) => throw StateError('Hook must not use network'),
      );
    });
  }

  test('requires Nix inputs with an actionable error', () async {
    await testCodeBuildHook(
      targetOS: OS.linux,
      targetArchitecture: Architecture.x64,
      mainMethod: (args) => build(args, (input, output) async {
        await expectLater(
          hook.buildPdfium(input, output, archivesDirectory: ''),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('nix develop'),
            ),
          ),
        );
      }),
      check: (_, output) => expect(output.assets.code, isEmpty),
    );
  });

  test(
    'iOS still uses the Flutter XCFramework without these archives',
    () async {
      await testCodeBuildHook(
        targetOS: OS.iOS,
        targetArchitecture: Architecture.arm64,
        mainMethod: (args) => build(
          args,
          (input, output) =>
              hook.buildPdfium(input, output, archivesDirectory: ''),
        ),
        check: (_, output) => expect(output.assets.code, isEmpty),
      );
    },
  );
}
