# Frozen CBR checkpoint and prefetch experiment

This branch preserves V3 of the isolated Pixel 3 XL comparison. It is independently based on `origin/main` at `54e016dac328c0d8eb9b70b212ccc244daf7ce59`; it does not enable preparation in the product. Reproduce the experimental application from **`8faf79cc629df824ba7268a511e236b5940da56f` plus `frozen/source.patch`**, not the newer application code on this preservation branch.

V3 changes nearest-available checkpoint recovery and CBR-only forward-before-backward prefetch. The V2 preparation worker, priority scheduler, 600 ms idle period, geometry bypass, application identity and schema are unchanged. The runtime tag is `cbr-prep-lab-v3`. `PROTOCOL.md` specifies the physical-device comparison; publishing these files is not authorization to run it on another device or access a personal library.

## Restore the frozen source

Copy this directory outside the checkout before switching revisions. In a clean task-owned checkout at the exact experimental base, apply `frozen/source.patch` with `patch -p1 --fuzz=0`, and copy `frozen/*.dart` together into `.amp/in/orb-backup/cbr-prep-v3/`. Build with `.agents/dev flutter build apk --release --target-platform android-arm64 --target .amp/in/orb-backup/cbr-prep-v3/main.dart --dart-define=SHOSAI_DROPBOX_APP_KEY=`. The protocol requires the existing signing key, isolated identity and `adb install -r`; no uninstall, reset, schema downgrade or device-settings changes.

`frozen/PACKET_SHA256SUMS` identifies the original transferred packet files. Original packet SHA-256: `0cfa881f2905691cb596574e1d4b60fb38b4671d724da74315bd7349599e63d6`. The root `SHA256SUMS` checks the published files. The frozen Dart sources and patch are byte-for-byte copies of that packet.

## Reproduce the Linux read-order check

Copy `checks/probe_read_order.dart` into `.amp/in/orb-backup/cbr-prep-v3/` after restoring the frozen source. Compile with `.agents/dev dart compile exe .amp/in/orb-backup/cbr-prep-v3/probe_read_order.dart -o .amp/in/orb-backup/cbr-prep-v3/probe-read-order`. Run that executable with the fixture directory as its sole argument. Every read is checked against the original JPEG hashes.

`checks/read-order-before.jsonl` and `checks/read-order-after.jsonl` contain the same fresh-decoder probe before and after checkpoint recovery. The backward-first page-3 read was 6.38/6.32 seconds before and 1.02/1.06 seconds after. Forward-first reads stayed at 0.62 seconds before and 0.65/0.62 seconds after. These are Linux AOT archive reads, not Pixel page-turn timings. The first traversal remains slow.

`checks/checkpoint-fallback.patch` is the delta from the earlier checkpoint prototype; `checks/prefetch.patch` is the independent reader change. They are diagnostic diffs, not additional patches to apply over the complete frozen patch. `checks/generate_checkpoint_fixture.dart` recreates the small public-API regression fixture when copied to the original scratch path; its arguments are the RAR executable and a new output directory. `checks/summarize.py` and `check_intervals.py` recompute device-event metrics and scheduling checks; `check_summary.py` tests the summarizer's boundaries.

## Fixtures are synthetic and independently reproducible

`fixtures/generate.py` recreates the two Pixel fixtures using Python 3.13 and Pillow 12.1.1 from pinned Nix packages. It expects RAR 6.24 Linux x64 at `rar/rar`, fetched directly from <https://www.rarlab.com/rar/rarlinux-x64-624.tar.gz> and verified against SHA-256 `88e22a8e84125c947637bbf28c746e338a0a63279d80f9f9d7373603875db1eb`. The RAR license prohibits bundling that binary here. Generate in a fresh disposable directory; compare all output JPEGs with the separate frozen hash manifests, which the generator must not overwrite. Archive timestamps can change whole-file hashes. The Pixel protocol instead reuses its exact retained V2 archives.

Large comics, compiled apps, caches, signing keys and device identifiers are not committed. The [audit](https://ampcode.com/artifacts/cbr-performance-audit-c6853f26-ca15-4daa-864c-326ec9159114) holds the latest Pixel findings and limitations; its access follows the thread, not this public repository. This archive does not claim that the device comparison passed or that a production preparation feature was delivered.
