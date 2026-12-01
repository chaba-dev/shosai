# pdfium_dart 0.2.5, patched

This vendored [pdfium_dart](https://pub.dev/packages/pdfium_dart) 0.2.5 bundles
PDFium archives supplied by the repository's Nix shell. Build through
`nix develop --command <build command>` (or `.agents/dev <build command>`).
The Dart hook has no downloader or network fallback.

## Nix acquires; the hook verifies and bundles

| Stage | Responsibility |
| --- | --- |
| `flake.nix` | Fetch hash-pinned upstream archives into the Nix store, using Nix's fetcher retries and cache |
| `NIX_SHOSAI_PDFIUM_ARCHIVES` | Pass the archive directory through Dart's documented `NIX_*` hook environment allowlist |
| `hook/build.dart` | Verify the selected archive, extract into writable build output, register the bundled native asset |
| CI | Cache only PDFium's fixed-output Nix archive in GitHub Actions; do not restore generated hook state or extracted libraries |

`hook/pdfium_archives.json` is the single release/hash manifest for Nix and
the hook. The default shell supplies the host and Android arm/arm64/x64
archives; Darwin also supplies both macOS architectures. The CI shell
supplies only the host archive. `nix build .#pdfium-archives` fetches that
host archive without the rest of the development toolchain.

Missing inputs or checksum mismatches fail without downloading or modifying
the Nix input. The hook repairs a changed extracted library from verified
bytes, replacing it atomically. It declares the manifest, archive and library
as dependencies, so changes invalidate cached hook output. Tests run under
`make test-app`.

Nix fetches the upstream archives without patching them. Bundled library
bytes and PDFium pins remain unchanged; end users need neither Nix nor its
store. The separate Nix-provided PDFium used by unit tests remains a test
override, not the shipped library. The shared CI action uses `nix copy` to
save only the pinned bundling archive in a small local binary cache, restored
by `actions/cache` and supplied to Nix as a substituter. The key includes OS, architecture and
the complete manifest, with no fallback keys. It excludes the toolchain and
shell closure to avoid per-store-path GitHub cache requests. A cold cache can
still encounter upstream download failures after Nix's bounded retries.

## Releases and notices

`tool/pin_pdfium.py <release>` is the release-maintenance command: it downloads
the archives to compute new pins and collect licenses, then rewrites
`hook/pdfium_archives.json` and `NOTICES`. It is not used during builds. The
current hashes are those of chromium/7811 as served on 2026-10-22.

Flutter reads `NOTICES` in preference to `LICENSE`, including PDFium's and
its bundled third-party licenses beside this package's own in the about
screen and `NOTICES.Z`.

On iOS the Dart hook remains a no-op: `pdfium_flutter` supplies its existing
SHA-256-pinned CocoaPods XCFramework, outside this Nix archive path. It uses
the same chromium/7811 PDFium and ships no licenses, so these notices cover it
too. Native Windows builds are not provided by this repository's Nix shells.

The pubspec drops upstream's `resolution: workspace`, its dev dependencies
other than `test`, and its ffigen configuration (the generated bindings are
kept as published) so it resolves outside the upstream repository. It adds
`crypto` for verification and drops the unused `http` dependency. Keep this
override until upstream supports verified local inputs and ships notices.
