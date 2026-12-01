# On-device encryption benchmark

This measures what encrypting a reader's library on the device would cost, before RFD 11 (sync) and RFD 12 (stored books) commit to it. It is a separate entry point, `benchmark/encryption/main.dart`, built with the application's own native libraries. It opens no library, source or account, and it is not part of the shipped application.

## What it measures

Each pass runs several times, interleaved, and reports the median with its lowest and highest run.

- **In memory, MiB/s.** SHA-256 as the baseline the application already pays when it fingerprints a book, then AES-256-GCM and ChaCha20-Poly1305 over 64 KiB and 1 MiB chunks. "Reused ctx" keeps one cipher context for the whole file (`chunk_cipher.dart`). "Package API" calls `Aead.seal` and `Aead.open` from `package:openssl3` once per chunk, which is what the application gets with no new native code.
- **File on device storage, MiB/s.** Write and flush; copy with SHA-256, which is what importing a book costs today; then read, seal or open in 64 KiB chunks, and write. Reads come from files the run just wrote, so the page cache may serve them. Compare these passes with one another, not with a cold read.
- **Small operations, microseconds each.** Sealing and opening a 256-byte record, deriving a key with HKDF, unlocking a library key with a recovery key, and the X25519 steps behind pairing a device.

Before timing, the run checks that the reused-context loop produces the same bytes as the package's `Aead`, that both round-trip, and that a changed chunk, a moved chunk and a falsely ended file are all refused. Every timed open is compared with the plaintext. A failed check is printed as `CHECKS FAILED` and makes the numbers invalid.

The report also prints the processor features libcrypto found (`CPUINFO`). A build without assembly reports none and its AES is several times slower, so read that line before comparing devices.

## Running it

Only a release build describes the shipped application; the report says so when it is not one. The run starts two seconds after launch and takes a few minutes. Keep the application in the foreground: the report says `INTERRUPTED` if it was hidden.

The result is shown on screen, logged line by line behind `SHOSAI_BENCH| `, and written as `report.json` under the application's temporary directory.

| Define | Default | Meaning |
| --- | --- | --- |
| `SHOSAI_BENCH_MEMORY_MIB` | 128 | Bytes each in-memory pass processes; a multiple of 8 |
| `SHOSAI_BENCH_FILE_MIB` | 256 | Size of the file passes; needs about three times this free, 0 skips them |
| `SHOSAI_BENCH_REPEATS` | 3 | Runs of every pass |
| `SHOSAI_BENCH_EXIT_WHEN_DONE` | false | Exit once the report is logged, for an unattended desktop run |
| `SHOSAI_BENCH_APPLICATION_ID` | none | Android only: install under this application ID, beside the reader |

### Android

`SHOSAI_BENCH_APPLICATION_ID` gives the build its own application ID and the label "Shōsai Bench", and stops it claiming the Dropbox sign-in callback the reader claims. The build refuses the reader's own IDs.

```sh
flutter build apk --release --target-platform android-arm64 \
  --target benchmark/encryption/main.dart \
  --dart-define=SHOSAI_BENCH_APPLICATION_ID=dev.shosai.encbench
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell am start -n dev.shosai.encbench/dev.shosai.shosai.MainActivity
adb logcat -d -s flutter | grep 'SHOSAI_BENCH|'
```

### iOS

Build without a `--dart-define-from-file`, so the build claims no Google sign-in callback, and override the bundle ID and label so it installs beside the reader:

```sh
flutter build ios --release --config-only --no-codesign \
  --target benchmark/encryption/main.dart
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Release -sdk iphoneos -destination generic/platform=iOS \
  SHOSAI_APP_ID=dev.shosai.encbench SHOSAI_APP_LABEL='Shosai Bench' \
  build
```

Sign it for the device as any development build is signed. A new bundle ID needs a provisioning profile that covers it.

### Linux

```sh
flutter build linux --release --target benchmark/encryption/main.dart \
  --dart-define=SHOSAI_BENCH_EXIT_WHEN_DONE=true
xvfb-run -a build/linux/x64/release/bundle/shosai_flutter
```
