/// The `local_build: true` user define: compile libcrypto from source on the
/// consumer's machine with the same pipeline CI uses.
///
/// Needs Perl 5, `make` (or `nmake`) and the platform C toolchain; takes a few
/// minutes. Sources come from `source_path` (an OpenSSL tree such as this
/// repository's submodule) or, by default, the pinned upstream release
/// tarball that Nix supplies, verified against `Manifest.sourceTarballSha256`
/// (fail closed, ADR-0007).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:path/path.dart' as p;

import '../native_build/build.dart';
import '../native_build/targets.dart';
import 'binary_source.dart';
import 'download.dart';

/// The manifest records no size for the source tarball (3.5.x is ~55 MB), so
/// bound the copy generously instead: enough for any OpenSSL release.
const _maxTarballBytes = 256 * 1024 * 1024;

Future<File> buildLocally(
  BuildInput input,
  BuildOutputBuilder output,
  LocalBuild source,
  SupportedTarget target,
) async {
  final shared = Directory.fromUri(
    input.outputDirectoryShared.resolve('local_build/'),
  )..createSync(recursive: true);

  final version = source.manifest.opensslVersion;
  final Directory tree;
  if (source.sourcePath != null) {
    tree = source.sourcePath!;
    if (!File(p.join(tree.path, 'Configure')).existsSync()) {
      throw FileSystemException(
        'openssl3: source_path is not an OpenSSL source tree (no Configure)',
        tree.path,
      );
    }
    output.dependencies.add(tree.uri.resolve('VERSION.dat'));
  } else {
    tree = await _fetchSourceTarball(
      Directory(p.join(shared.path, 'src-${target.id}')),
      output,
      version: version,
      expectedSha256: source.manifest.sourceTarballSha256,
      releaseTag: source.manifest.releaseTag,
    );
  }

  if (target.os == OS.iOS) {
    // OpenSSL's no-posix-io guards the configuration, certificate-directory
    // and random-seed-file probes, but not the provider's file URI loader.
    // Reject file URI opening outright; attaching an existing BIO is intact.
    final file = File(
      p.join(tree.path, 'providers/implementations/storemgmt/file_store.c'),
    );
    var text = file.readAsStringSync();
    const before = 'static void *file_open(void *provctx, const char *uri)\n{';
    const after = '''static void *file_open(void *provctx, const char *uri)
{
#ifdef OPENSSL_NO_POSIX_IO
    ERR_raise(ERR_LIB_PROV, ERR_R_UNSUPPORTED);
    return NULL;
#else''';
    const endBefore = '    return ctx;\n}\n\nvoid *file_attach(';
    const endAfter = '    return ctx;\n#endif\n}\n\nvoid *file_attach(';
    if (!text.contains(after)) {
      if (before.allMatches(text).length != 1 ||
          endBefore.allMatches(text).length != 1) {
        throw StateError('OpenSSL iOS file-loader patch does not match');
      }
      text = text.replaceFirst(before, after).replaceFirst(endBefore, endAfter);
      file.writeAsStringSync(text);
    }
  }

  stdout.writeln(
    'openssl3: local_build requested; compiling OpenSSL $version for '
    '${target.id} from ${tree.path}. This needs Perl and a C toolchain and '
    'takes a few minutes.',
  );
  final outDir = Directory(p.join(shared.path, 'out-${target.id}'));
  final result = await buildTarget(
    BuildOptions(
      target: BuildTarget.forSupported(target),
      source: tree,
      buildDir: Directory(p.join(shared.path, 'build-${target.id}')),
      outDir: outDir,
      packageRoot: Directory.fromUri(input.packageRoot),
      // A tree extracted from the verified tarball is built from scratch; a
      // previous build directory is not evidence of what it was built from.
      reuseBuildDir: source.sourcePath != null,
      jobs: Platform.numberOfProcessors,
    ),
  );
  // The hook must hand out the *installed* file name (identical across
  // architectures, which Apple packaging requires).
  final installed = File(p.join(outDir.path, target.installedFileName));
  result.library.copySync(installed.path);
  // The bundler reads this file after the hook; a removed or changed copy must
  // rerun the hook. The hook runner caches the finished asset otherwise.
  output.dependencies.add(installed.uri);
  return installed;
}

/// Copies `openssl-<version>.tar.gz` from [nixArchives] into a fresh
/// [directory] while verifying it, extracts it there and returns the source
/// tree. Every run verifies the archive again: nothing extracted by an earlier
/// run is reused.
Future<Directory> _fetchSourceTarball(
  Directory directory,
  BuildOutputBuilder output, {
  required String version,
  required String? expectedSha256,
  required String? releaseTag,
}) async {
  if (expectedSha256 == null) {
    throw StateError(
      'openssl3: local_build needs the sha256 of openssl-$version.tar.gz, '
      'which this build of the package does not carry '
      '(manifest.sourceTarballSha256 is null'
      '${releaseTag == null ? ', no release yet' : ''}). '
      'Point `source_path` at an OpenSSL $version source tree instead.',
    );
  }
  final from = File(p.join(nixArchives().path, 'openssl-$version.tar.gz'));
  output.dependencies.add(from.uri);
  if (!from.existsSync()) {
    throw FileSystemException(
      'openssl3: the Nix archives have no OpenSSL $version source tarball; '
      'build iOS in the Darwin development shell',
      from.path,
    );
  }
  if (directory.existsSync()) directory.deleteSync(recursive: true);
  directory.createSync(recursive: true);
  // Extract the copy whose bytes were hashed, not the original again.
  final tarball = File(p.join(directory.path, 'openssl-$version.tar.gz'));
  final written = await writeVerified(
    from.openRead().map(Uint8List.fromList),
    tarball,
    limit: _maxTarballBytes,
  );
  if (written.sha256 != expectedSha256) {
    throw DigestMismatchException(
      fileName: p.basename(tarball.path),
      expected: expectedSha256,
      actual: written.sha256,
      source: from.uri,
    );
  }
  final result = await Process.run('tar', [
    'xzf',
    tarball.path,
    '-C',
    directory.path,
  ]);
  if (result.exitCode != 0) {
    throw ProcessException(
      'tar',
      ['xzf', tarball.path],
      '${result.stderr}',
      result.exitCode,
    );
  }
  final tree = Directory(p.join(directory.path, 'openssl-$version'));
  if (!tree.existsSync()) {
    throw FileSystemException('openssl3: tarball did not contain', tree.path);
  }
  return tree;
}
