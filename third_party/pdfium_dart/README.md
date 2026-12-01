# pdfium_dart 0.2.5, patched

This is [pdfium_dart](https://pub.dev/packages/pdfium_dart) 0.2.5 as
published (`lib/`, `hook/build.dart`, `hook/link.dart`, `pubspec.yaml`,
`LICENSE`), with two changes:

- `hook/build.dart` checks each PDFium archive it downloads from
  [bblanchon/pdfium-binaries](https://github.com/bblanchon/pdfium-binaries)
  against the SHA-256 pinned in `hook/pdfium_archives.dart`, and fails the
  build on a mismatch or an unpinned target. Upstream pins the release but
  verifies nothing. `hook/verified_archive.dart` keeps the verified archive
  beside the library and hashes it again each time the hook runs,
  downloading it again when it no longer matches, and always takes the
  library from it, so a cached library is never trusted for merely
  existing; both are written under a temporary name and renamed into place.
  The hook declares both files as dependencies, so the hooks runner, which
  otherwise reuses the hook's last output without running it, runs it again
  when either changes. They live in a directory named after the archive's
  hash, so a pin change never reuses another archive's files. `test/`
  covers it (`make test-app` runs it).
- `NOTICES` replaces `LICENSE` in the application's license notices: Flutter
  reads a package's `NOTICES` in preference to its `LICENSE`, so the bundled
  PDFium's license and the licenses of the third-party code compiled into it
  (FreeType, ICU, libjpeg-turbo, OpenJPEG, zlib and the rest, as the archives
  list them under `licenses/`) appear on the about screen and in `NOTICES.Z`
  beside this package's own.

The downloader makes at most four attempts, with a 60-second timeout per
attempt including the response body. It retries transport failures, timeouts,
HTTP 408/429/500/502/503/504/618, and HTTP 403 only with a rate-limit signal.
HTTP 618 from GitHub's release CDN retries the original release URL to obtain
another signed redirect.
Peer termination during a TLS handshake is retried; certificate validation
and other TLS failures remain terminal. Error statuses are classified from
headers without waiting for an error body.
Backoff is 2/4/8 seconds, extended by a valid `Retry-After` delay or HTTP date.
If the server requests more than 30 seconds, the build fails rather than
retrying early or waiting indefinitely. Checksum mismatches are never retried.
Diagnostics include the attempt, HTTP status, selected request/cache headers
and retry delay; they omit response bodies, signed redirect URLs and credentials.

CI caches only `pdfium.tgz` files under the hook's shared build directories,
keyed by runner OS/architecture and the complete pins file. No broad fallback
keys, generated hook outputs or extracted libraries are restored. A fresh hook
therefore hashes the restored archive before extraction; a corrupt archive is
downloaded again and must still match the pin. The first successful job seeds
the immutable cache; simultaneous cold jobs may still download independently.
The test matrix uses a separate key because it populates both app-root and
vendored-package hook directories; host/packaged jobs populate only app-root.

Nix supplies the toolchain and the test-only PDFium override. The native-asset
hook still downloads the pinned archive for app bundles; `nix develop` does not
make this nested download a Nix fixed-output derivation. The CI archive cache
reduces that network dependency without changing which library ships.

`tool/pin_pdfium.py <release>` downloads every archive the hook can fetch for
a pdfium-binaries release and rewrites both `hook/pdfium_archives.dart` and
`NOTICES`; run it when the release changes. The hashes are those of the
chromium/7811 archives as GitHub served them on 2026-10-22.

On iOS PDFium comes from `pdfium_flutter`'s XCFramework instead, whose
podspec already pins the download's SHA-256. That XCFramework is a build of
the same chromium/7811 PDFium and ships no license files, so these notices
stand for it too.

The pubspec drops upstream's `resolution: workspace`, its dev dependencies
other than `test`, and its ffigen configuration (the generated bindings are
kept as published) so it resolves outside the upstream repository, and adds
`crypto` for the hash.
Remove this directory and the `dependency_overrides` entry in
`pubspec.yaml` if upstream verifies its downloads and ships the
notices itself.
