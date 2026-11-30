# Frozen unrestricted CBR preparation experiment

This branch preserves the Pixel 3 XL V1 experiment; it does not enable preparation in the application. It is independently based on `origin/main` at `54e016dac328c0d8eb9b70b212ccc244daf7ce59`. The measured application used **`8faf79cc629df824ba7268a511e236b5940da56f` plus `frozen/source.patch`**, not this branch's newer application code.

The Dart sources, patch, fixture generator and JPEG manifests are byte-for-byte copies of the tested packet. `PROTOCOL.md` preserves the historical procedure with the private device identifier and signing-key owner removed; it is not permission to run another device test. `frozen/PACKET_SHA256SUMS` identifies the original packet contents. The root `SHA256SUMS` checks the files actually published here. Original packet SHA-256: `7a1389ca485281b7af2522be4a2690214fd3bb6f4230525a3b730f3ce3f5ffdf`.

## Reproduce the measured source, not current main

Copy this directory outside the checkout before switching revisions. In a clean, task-owned checkout at the exact measured base, copy `frozen/main.dart` and `frozen/worker.dart` into `.amp/in/orb-backup/cbr-prep-lab/`, then apply `frozen/source.patch` using `patch -p1 --fuzz=0`. The patch includes both decoder prototypes and the isolated application identity. It must not be applied over another experiment or interpreted as a product fix.

Build from that checkout using `.agents/dev flutter build apk --release --target-platform android-arm64 --target .amp/in/orb-backup/cbr-prep-lab/main.dart --dart-define=SHOSAI_DROPBOX_APP_KEY=`. Consult the protocol for application-identity, signing and schema checks before any separately authorized device run. Never uninstall, reset, clear application data, change device settings, or touch a personal library.

## Recreate synthetic fixtures

Use `frozen/generate.py` in a fresh disposable directory with Python 3.13 and Pillow 12.1.1 from the repository's pinned Nix packages. The generator expects RAR 6.24 Linux x64 under `rar/rar`. Obtain the original archive directly from <https://www.rarlab.com/rar/rarlinux-x64-624.tar.gz> and verify SHA-256 `88e22a8e84125c947637bbf28c746e338a0a63279d80f9f9d7373603875db1eb` before extracting it. The RAR license prohibits bundling it inside another software package, so that binary is deliberately absent here.

Compare every generated JPEG with the supplied `*-page-hashes.json` before measuring. Generation overwrites hash manifests, so keep the reference copies separate. Archive timestamps can change whole-file hashes. Large archives, extracted pages, APKs and runtime caches are reproducible outputs and are not committed.

## Inspect the recorded result

The 16-run comparison found 1.43–1.75 seconds of added latency on two large-CBR turns in both repeats. Aggregate medians hid those stalls. The retained JPEG cache used 497.2 MiB for the large comic; no eviction policy was implemented. These tests bypassed all-page geometry scanning and do not establish production opening performance.

Run `python3 check_summary.py` in this directory for the analysis boundary checks. `python3 summarize.py RESULTS.json ...` recomputes pointer-to-paint and matching raster-finish intervals from raw app events. [The audit](https://ampcode.com/artifacts/cbr-performance-audit-c6853f26-ca15-4daa-864c-326ec9159114) retains the V1/V2 findings and linked device evidence; artifact access follows its thread, not this public repository.
