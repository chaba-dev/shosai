import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:openssl3/src/hook/binary_source.dart';
import 'package:openssl3/src/hook/download.dart';
import 'package:openssl3/src/manifest.dart';
import 'package:test/test.dart';

void main() {
  test('a cached library still needs its Nix input, and the bundled copy is '
      'a dependency', () async {
    final supplied = Platform.environment[nixArchivesVariable];
    expect(supplied, isNotNull, reason: 'run inside nix develop');
    final empty = Directory.systemTemp.createTempSync('openssl3-empty-');
    addTearDown(() => empty.deleteSync(recursive: true));
    late Uri input, bundled;

    await testCodeBuildHook(
      mainMethod: (args) => build(args, (hookInput, output) async {
        final target = resolveTarget(hookInput);
        input = File('$supplied/${target.releaseFileName}').uri;
        bundled = (await obtainBundledLibrary(
          hookInput,
          output,
          NixArchives(Directory(supplied!), manifest: compiledInManifest),
          target,
        ))!.uri;
        // The shared copy is now cached and valid. Without the supplied file
        // the hook must still fail rather than reuse it.
        await expectLater(
          obtainBundledLibrary(
            hookInput,
            output,
            NixArchives(empty, manifest: compiledInManifest),
            target,
          ),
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
