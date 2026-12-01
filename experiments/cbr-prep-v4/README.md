# Frozen CBR cold-traversal experiment

V4 tests faster RAR5 literal decoding without changing the V3 preparation scheduler or prefetch order. In three serial Linux AOT repeats, the large synthetic comic's cold page-two read fell from a median 5.936 to 3.412 seconds with the earlier fixes present. On otherwise unchanged main it fell from 21.508 to 4.480 seconds. These are encoded-image reads, not Pixel page turns; device validation is pending.

This preservation branch is directly based on `origin/main` at `54e016dac328c0d8eb9b70b212ccc244daf7ce59` and changes no application code. Reconstruct the measured experimental application from **`8faf79cc629df824ba7268a511e236b5940da56f` plus `frozen/source.patch`**, not from the application code on this branch. The standalone product candidate is `perf/rar5-literal-runs` at `69c1e506883314c9ce93aba013a6af824392331d`; it is also directly based on main, not stacked.

## Reconstruct the candidate before comparing it

Copy this directory outside the checkout before switching revisions. In a clean task-owned checkout at the exact frozen base, apply `frozen/source.patch` with `patch -p1 --fuzz=0`. From the reconstructed root, check the seven runtime files with `sha256sum -c /path/to/frozen/RUNTIME_SHA256SUMS`. Alternatively, `frozen/literal.patch` is only the decoder delta over the exact V3 runtime; do not apply both patches.

Copy `frozen/main.dart`, `worker.dart` and `priority.dart` together into `.amp/in/orb-backup/cbr-prep-v4/`. Build with `.agents/dev flutter build apk --release --target-platform android-arm64 --target .amp/in/orb-backup/cbr-prep-v4/main.dart --dart-define=SHOSAI_DROPBOX_APP_KEY=`. The runtime tag is `cbr-prep-lab-v4`. Worker, scheduler, 600 ms idle grace, known-geometry bypass, isolated application identity and schema are unchanged from V3.

The Pixel comparison uses the existing isolated test app, its existing signing key, and `adb install -r` only. Never replace the protected reader with this frozen app, downgrade an installed schema, uninstall, reset, clear data, change device settings, or access personal libraries or Dropbox. Publishing this packet grants no new device access.

The requested comparison is six fresh V3 large-CBR controls (off, unrestricted and foreground-priority preparation, twice), then 24 V4 runs (two sizes × CBR/CBZ × three modes × twice), one run at a time. Reuse the exact retained fixture archives, native action sequence, idle intervals, input-to-paint/raster calculations and cache verification from V3. Start each run without prepared data. Complete every worker and preserve all action timings, regressions, preparation duration/bytes, admission/overlap checks, source/cache hashes, memory and thermal/error logs. Illustrative recordings are separate from measured runs.

## Reproduce the cold read without preparation

Copy `checks/probe_cold.dart` into `.amp/in/orb-backup/cbr-prep-v4/` in the reconstructed source. Compile with `.agents/dev dart compile exe .amp/in/orb-backup/cbr-prep-v4/probe_cold.dart -o .amp/in/orb-backup/cbr-prep-v4/cold`. Run that executable with the fixture directory, `big500` or `unique200`, and `3` as arguments. Each repeat opens a fresh decoder and reads natural-order pages 1, 2, 3, 1, 4. Every returned JPEG is checked against the separate source hash manifest. Cold does not mean an empty OS file cache.

The large archive stores page two at zero-based entry 102, requiring 278,601,046 packed bytes after the cover; the small archive stores it at entry 111, requiring 50,312,844 bytes. Those counts are unchanged by literal batching. `checks/cold-before.jsonl` is unchanged V3, `cold-after.jsonl` is V4, and the `cold-small-*` files are the corresponding 200-page runs. `main-before.jsonl` and `main-literal.jsonl` isolate the same change on main. The small median changed from 1.245 to 0.913 seconds, with substantial after-run variation (0.823–1.027 seconds).

The V4 decoder passed 76 RAR tests, 32 comic archive tests, 87 reference-extractor matrix properties, 101 randomized properties (seeds 320–419 plus non-RAR input), and 24 explicit size/dictionary-boundary properties. The independent main-based candidate passed its 75 RAR tests, clean analysis and the same matrix/random properties. `checks/check_boundaries.dart`, copied beside the probe, uses the repository's differential harness and takes the RAR executable path as its argument; set `TMPDIR` to a disposable directory under `.amp/in/orb-backup/`. Properties compare actual decoded bytes to both original inputs and the reference extractor, including reversed solid reads. No independent review, PR, merge or deployment is represented by these checks.

## A nearby-history shortcut failed to establish safe state

`checks/rejected-window-recovery.patch` is a diagnostic prototype over V4, not part of the candidate. It tried decoding a bounded set of nearby entries while tracking which dictionary bytes still depended on missing history. The large fixture retained 368 unknown bytes before page two; the small fixture retained 50,521. Both correctly rejected the state and performed the full replay, adding work. The `bitmap-*.txt` logs retain those observations. This rejects that bounded attempt, not every possible random-access algorithm; it has not received the candidate's full validation and must not be applied as a fix.

## Fixtures remain synthetic

`fixtures/generate.py` uses Python 3.13 and Pillow 12.1.1 from the pinned Nix setup. Fetch RAR 6.24 Linux x64 separately from <https://www.rarlab.com/rar/rarlinux-x64-624.tar.gz> and verify SHA-256 `88e22a8e84125c947637bbf28c746e338a0a63279d80f9f9d7373603875db1eb`; its license prohibits bundling it here. The generator expects that binary at `rar/rar` relative to itself. Generate in a fresh disposable directory and check all 390 JPEGs against the frozen hash manifests without overwriting them. Archive timestamps can change whole-file hashes, which is why device comparisons reuse retained archives.

The root `SHA256SUMS` verifies this preservation packet. It omits compiled applications, generated comics, runtime caches, proprietary binaries, signing material, private device identifiers and device telemetry. The [audit](https://ampcode.com/artifacts/cbr-performance-audit-c6853f26-ca15-4daa-864c-326ec9159114) holds current findings and limitations; its access follows the thread, not this public repository.
