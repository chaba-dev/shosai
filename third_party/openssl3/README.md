# OpenSSL bindings with an iOS build without metadata probes

This is `openssl3` 3.5.8+4 from the published Dart package. Shōsai uses its incremental SHA-256 implementation for book fingerprints. Dart bindings and Android, Linux and macOS binaries are unchanged; iOS builds OpenSSL 3.5.8 from its checksum-pinned source archive instead of downloading the upstream binary.

The upstream iOS binary imports `stat`, `fstat` and `lstat`, but provides no privacy manifest. Those calls belong to certificate-directory lookup, configuration includes, random-seed files, device-random validation and the provider's file-URI loader—not the byte-based SHA-256 interface. Rather than claim a file-access reason for those unused features, this build removes the imports:

- `no-posix-io` excludes the certificate, configuration and seed-file metadata probes.
- `--with-rand-seed=getrandom` uses Apple's `CCRandomGenerateBytes` on iOS instead of the `/dev/urandom` fallback with `fstat` validation.
- A checked source patch makes the provider's file-URI opener return an unsupported error. Upstream does not guard that opener with `OPENSSL_NO_POSIX_IO`. BIO attachment remains available.
- Post-link verification rejects remaining filesystem metadata imports on iOS, in addition to upstream's ABI, required-symbol and dependency checks.

The source archive SHA-256 is `a8f84a39918ec6415ce765d9b429d313ba97b8143169c172e734b9514464f5b2`, recorded in `lib/src/manifest.dart`. The iOS build requires Xcode, Perl and Make. No system OpenSSL is used. The package's workspace resolution declaration was removed for this path dependency; its BSD license and OpenSSL's Apache license are retained.

The hook never downloads. `flake.nix` fetches the pinned release libraries (and, in the macOS development shell, the iOS source archive) from `hook/openssl3_archives.json` into the directory named by `NIX_SHOSAI_OPENSSL3_ARCHIVES`; the hook verifies each file against `lib/src/manifest.dart` and fails when the variable or a file is missing, even when an earlier build left a valid copy. The bundled copy is a hook dependency, so removing or changing it reruns the hook. iOS verifies the source tarball and extracts it into fresh directories on every run. The `url_pattern` user define is removed. Keep the JSON pins and the manifest in step (`scripts/tests/test_native_pins.py` checks them).

Local changes are confined to `hook/build.dart`, `hook/openssl3_archives.json`, `lib/src/hook/binary_source.dart`, `lib/src/hook/download.dart`, `lib/src/hook/local_build.dart`, `test/nix_hook_test.dart`, `pubspec.lock`, `lib/src/native_build/build.dart`, `lib/src/native_build/verify.dart`, and `pubspec.yaml`. Generated bindings are copied unchanged. When updating the package, re-audit the source and packaged iOS imports; do not replace this build with the upstream prebuilt library without resolving its privacy packaging.
