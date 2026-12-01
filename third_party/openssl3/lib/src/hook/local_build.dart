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
import 'package:crypto/crypto.dart';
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
      shared,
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
      reuseBuildDir: true,
      jobs: Platform.numberOfProcessors,
    ),
  );
  // The hook must hand out the *installed* file name (identical across
  // architectures, which Apple packaging requires).
  final installed = File(p.join(outDir.path, target.installedFileName));
  result.library.copySync(installed.path);
  return installed;
}

/// Copies `openssl-<version>.tar.gz` from [nixArchives], verifies it, extracts
/// it once into [shared] and returns the source tree.
Future<Directory> _fetchSourceTarball(
  Directory shared,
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
  final tree = Directory(p.join(shared.path, 'openssl-$version'));
  final marker = File(p.join(tree.path, '.openssl3-verified-$expectedSha256'));
  if (marker.existsSync()) return tree;

  final tarball = File(p.join(shared.path, 'openssl-$version.tar.gz'));
  if (!tarball.existsSync() ||
      (await sha256.bind(tarball.openRead()).first).toString() !=
          expectedSha256) {
    final from = File(p.join(nixArchives().path, 'openssl-$version.tar.gz'));
    output.dependencies.add(from.uri);
    if (!from.existsSync()) {
      throw FileSystemException(
        'openssl3: the Nix archives have no OpenSSL $version source tarball; '
        'build iOS in the Darwin development shell',
        from.path,
      );
    }
    // Unique temporary name, renamed into place only once verified; a failed
    // or oversized copy never leaves bytes under the tarball's name.
    final tmp = File('${tarball.path}.$pid.tmp');
    try {
      final written = await writeVerified(
        from.openRead().map(Uint8List.fromList),
        tmp,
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
      tmp.renameSync(tarball.path);
    } catch (_) {
      if (tmp.existsSync()) tmp.deleteSync();
      rethrow;
    }
  }

  if (tree.existsSync()) tree.deleteSync(recursive: true);
  final result = await Process.run('tar', [
    'xzf',
    tarball.path,
    '-C',
    shared.path,
  ]);
  if (result.exitCode != 0) {
    throw ProcessException(
      'tar',
      ['xzf', tarball.path],
      '${result.stderr}',
      result.exitCode,
    );
  }
  if (!tree.existsSync()) {
    throw FileSystemException('openssl3: tarball did not contain', tree.path);
  }
  marker.writeAsStringSync('ok\n');
  return tree;
}
