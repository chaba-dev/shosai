import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:sqlite3/src/hook/assets.dart';
import 'package:sqlite3/src/hook/compile/description.dart';
import 'package:test/test.dart';

void main() {
  test('a cached library still needs its Nix input, and the bundled copy is '
      'a dependency', () async {
    final supplied = Platform.environment[nixArchivesVariable];
    expect(supplied, isNotNull, reason: 'run inside nix develop');
    final empty = Directory.systemTemp.createTempSync('sqlite3-empty-');
    addTearDown(() => empty.deleteSync(recursive: true));
    late Uri input, bundled;

    await testCodeBuildHook(
      mainMethod: (args) => build(args, (hookInput, output) async {
        final nix = PrecompiledFromNix(
          LibraryType.sqlite3,
          directory: Directory(supplied!),
        );
        final library = nix.resolveLibrary(hookInput.config.code);
        input = File('$supplied/${library.sourceFilename}').uri;
        bundled = (await nix.downloadIntoOutputDirectoryShared(
          hookInput,
          output,
          library,
        )).uri;
        // The shared copy is now cached and valid. Without the supplied file
        // the hook must still fail rather than reuse it.
        await expectLater(
          PrecompiledFromNix(
            LibraryType.sqlite3,
            directory: empty,
          ).downloadIntoOutputDirectoryShared(hookInput, output, library),
          throwsA(isA<FileSystemException>()),
        );
      }),
      check: (_, output) {
        expect(bundled.path, isNot(startsWith(supplied!)));
        expect(output.dependencies, containsAll([input, bundled]));
      },
    );
  });
}
