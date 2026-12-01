import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

import 'verified_archive.dart';

const _assetName = 'libpdfium';

void main(List<String> args) async {
  await build(args, (input, output) => buildPdfium(input, output));
}

/// Bundles a verified local archive supplied by the Nix development shell.
Future<void> buildPdfium(
  BuildInput input,
  BuildOutputBuilder output, {
  String? archivesDirectory,
  Map<String, String>? archiveSha256,
}) async {
  if (!input.config.buildCodeAssets) return;
  if (input.config.code.targetOS == OS.iOS) return;

  // hooks explicitly forwards NIX_* variables and invalidates cached outputs
  // when they change. No generated pubspec or network fallback is needed.
  archivesDirectory ??= Platform.environment['NIX_SHOSAI_PDFIUM_ARCHIVES'];
  if (archivesDirectory == null || archivesDirectory.isEmpty) {
    throw StateError(
      'PDFium archives are supplied by Nix. Run this build with '
      'nix develop --command <build command>.',
    );
  }
  final manifestFile = File.fromUri(
    input.packageRoot.resolve('hook/pdfium_archives.json'),
  );
  final manifest =
      jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
  final release = manifest['release'] as String;
  archiveSha256 ??= (manifest['sha256'] as Map).cast<String, String>();
  final target = _PdfiumTarget.fromCodeConfig(input.config.code);
  final expectedSha256 = archiveSha256[target.archiveName];
  if (expectedSha256 == null) {
    throw UnsupportedError(
      'No pinned PDFium archive for ${target.archiveName}; '
      'see tool/pin_pdfium.py.',
    );
  }
  // Keep extracted files in the writable hook output, never the Nix store.
  final outputSubdir = release.replaceAll('%2F', '_');
  final outputFile = input.outputDirectoryShared.resolve(
    '$outputSubdir/${target.archiveName}-${expectedSha256.substring(0, 16)}/${target.libraryFileName}',
  );
  final archiveFile = File(
    '$archivesDirectory/pdfium-${target.archiveName}.tgz',
  );

  await extractVerifiedPdfium(
    archive: archiveFile,
    library: File.fromUri(outputFile),
    expectedSha256: expectedSha256,
    libraryPath: target.archiveLibraryPath,
  );

  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: _assetName,
      linkMode: DynamicLoadingBundled(),
      file: outputFile,
    ),
  );
  // The runner reuses this output without running the hook until a declared
  // dependency changes, so a cached file changed after the build sends the
  // next build back through the verification above.
  output.dependencies
    ..add(manifestFile.uri)
    ..add(archiveFile.uri)
    ..add(outputFile);
}

final class _PdfiumTarget {
  const _PdfiumTarget({
    required this.archivePlatform,
    required this.archiveArch,
    required this.archiveLibraryPath,
    required this.libraryFileName,
  });

  final String archivePlatform;
  final String archiveArch;
  final String archiveLibraryPath;
  final String libraryFileName;

  String get archiveName => '$archivePlatform-$archiveArch';

  static _PdfiumTarget fromCodeConfig(CodeConfig config) {
    final arch = switch (config.targetArchitecture) {
      Architecture.ia32 => 'x86',
      Architecture.x64 => 'x64',
      Architecture.arm => 'arm',
      Architecture.arm64 => 'arm64',
      _ => throw UnsupportedError(
        'Unsupported PDFium architecture: ${config.targetArchitecture}',
      ),
    };

    return switch (config.targetOS) {
      OS.android => _PdfiumTarget(
        archivePlatform: 'android',
        archiveArch: arch,
        archiveLibraryPath: 'lib/libpdfium.so',
        libraryFileName: 'libpdfium.so',
      ),
      OS.windows => _PdfiumTarget(
        archivePlatform: 'win',
        archiveArch: arch,
        archiveLibraryPath: 'bin/pdfium.dll',
        libraryFileName: 'pdfium.dll',
      ),
      OS.linux => _PdfiumTarget(
        archivePlatform: 'linux',
        archiveArch: arch,
        archiveLibraryPath: 'lib/libpdfium.so',
        libraryFileName: 'libpdfium.so',
      ),
      OS.macOS => _PdfiumTarget(
        archivePlatform: 'mac',
        archiveArch: arch,
        archiveLibraryPath: 'lib/libpdfium.dylib',
        libraryFileName: 'libpdfium.dylib',
      ),
      _ => throw UnsupportedError(
        'Unsupported PDFium platform: ${config.targetOS}',
      ),
    };
  }
}
