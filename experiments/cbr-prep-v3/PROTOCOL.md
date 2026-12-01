# Pixel CBR checkpoint recovery and prefetch comparison

Darwin requested: “Fix checkpoint fallback and prefetch ordering, then rerun the Pixel comparison.” Run through the existing Android lab on its reserved Pixel 3 XL. Use only the isolated `dev.shosai.cbrpreplab` package and the four retained synthetic fixtures. Return raw evidence and findings to https://ampcode.com/threads/T-31fa9855-60f8-432c-8ba7-3fe7e63be84e. No new threads, review, PR or merge is authorized.

## Exact source and scope

Reconstruct chaba-dev/shosai at `8faf79cc629df824ba7268a511e236b5940da56f` in a task-owned checkout and apply this packet's complete `source.patch`. Do not use current main or apply it over a V1/V2 patch. Copy the packet's Dart files together to `.amp/in/orb-backup/cbr-prep-v3/`. Check the packet SHA256SUMS before building. The only runtime changes from V2 are nearest-available solid checkpoint recovery, forward-before-backward CBR prefetch, and build identity `cbr-prep-lab-v3`. The preparation worker and priority scheduler are unchanged. No schema, cache policy, fixture geometry or UI changes are included.

Build with `.agents/dev flutter build apk --release --target-platform android-arm64 --target .amp/in/orb-backup/cbr-prep-v3/main.dart --dart-define=SHOSAI_DROPBOX_APP_KEY=`. Verify package identity, scoped providers, isolated task/component, disabled auth callback and the lab's existing signing certificate SHA-256 `6b121cd437f98bc14d0e6c2ec10e74479432bd25498d6acbcd9a75534cd046b7`. Record compiled manifest, source hashes and APK hash. Install only with `adb install -r`, using the existing key. There are no production credentials or defines.

The protected application and all personal libraries/Dropbox remain out of scope. Never uninstall, reset, clear app data, change device settings, or install an older library schema. Stop for the lab's locked-device, account/security, new-certificate/registration or library-risk gates. The isolated experimental schema is identical to V2. Keep the installed test package and its synthetic data at handback.

## Same fixtures and same physical actions

Reuse the exact V2 four archives from the lab's `.amp/in/cbr-prep-v1/fixtures/`, not regenerated local-orb archives. Check host/device hashes against the lab's retained V2 upload receipts. The packet contains the same 390 JPEG reference hashes. `unique200` has 200 pages; `big500` has 190. CBZ remains a contention control which cannot use the prepared cache. All conditions still bypass all-page geometry scanning, so these are reading-contention measurements, not production opening-speed or display-scanout results.

Reuse the V2 `lab.py` and `runs.py` native actions, fresh-process startup, safety gates and analysis definitions. Give this round a fresh evidence namespace and adapt only paths/build identity; preserve the original V2 evidence. HTTP remains device-loopback port 38743 through an owned forward. Smoke-test cover/counter/paint and a real next-page action before measurements. In priority mode also verify permits pause/resume, reader/pointer counts return to zero and preparation finishes.

Before installing V3, rerun six fresh-process V2 `big500` CBR controls using the retained installed V2 APK (verify its known hash and build tag). Modes are `off, on, priority, priority, on, off`. They control for the material variation in earlier runs. Use the same 12 actions, menu and passive wait described below; prefix these baseline results distinctly. If the isolated package is no longer V2, reinstall the retained same-schema/same-key V2 APK with `adb install -r` only after the usual identity checks. This does not authorize changes to the protected application.

After installing V3, run the full 24-trial matrix serially: `unique200` then `big500`; CBR then CBZ; for each fixture/format, `off, on, priority, priority, on, off`. Same APK for all 24. Keep power/display settings unchanged, observe battery/thermal state read-only, and allow natural cooling if necessary. No recording during primary runs.

For every run, wait for actual cover paint before `/begin`. Perform eight next-page actions alternating tap and swipe, then previous, previous, next, next; retain the one-second post-paint pacing, native pointer events, labels and 75-second per-action bound from V2. Do not flood inputs during a slow read. Preserve every slow turn, error and timeout. Open/close the same menu afterward with the established 800 ms toolbar-reveal delay. Keep menu events outside turn metrics. Mark `reading-end`, then wait without further input for the worker to finish, sampling state once per second. A 240-second warning does not terminate a progressing worker. Run to completion unless a safety gate or evidenced hang intervenes.

Hash every prepared JPEG after timed reading and completion. Collect `/results`, final results, driver/meta, native memory/logcat, thermal/battery observations, preparation count/bytes at reading-end and remaining passive time. Do not run hashing or uploads during primary timing. Keep process peak RSS separate from sampled reading-interval RSS.

## Comparisons and evidence

Report per-action pointer-down-to-paint and matching raster-finish proxy, not only medians. Compare V3 big500 CBR against the six same-session V2 controls and the previous V2 matrix separately. Include the first cold turn and all later stalls; neither fix is expected to remove the first solid traversal. For CBZ and smaller CBR compare all three V3 modes. More than 20% AND 50 ms added latency remains a diagnostic warning, not an accepted threshold. Preserve build/raster frames over 16.7/33.3 ms, worst frame, errors and exclusions.

Recheck all eight V3 priority runs for overlapping preparation-entry/foreground-acquired intervals, unsafe grants, admission waits, balanced readers/pointers and eventual completion. Check CBR encoded-read traces after page 2: the forward page should finish before backward prefetch starts. Cached-page reads and user-directed backward turns must be distinguished from prefetch; do not infer a cache-hit rate without associating the displayed image with its read.

After primary measurements, record separate illustrative `big500` CBR off/on/priority flows through the same native UI, excluded from primary aggregates. Capture the first and second turns and enough later turns to reveal stalls. Inspect the recordings against page counters and events, and keep shareable clips below 20 MiB. No user-visible visual redesign is intended.

Return all raw observations and the exact source/APK/fixture identities, with comparisons and uncertainty. Retain the V2 baseline separately from V3 rather than merging version labels. Stop the test app, return Home, and remove owned helpers/forwards/remote recordings once workers finish. Confirm the protected app/settings were untouched. Transfer the evidence and clips back to the source thread; no acknowledgment loop is needed.
