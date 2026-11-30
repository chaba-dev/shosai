# Frozen foreground-priority CBR preparation experiment

This branch preserves the Pixel 3 XL V2 experiment; it does not enable preparation in the application. It is independently based on `origin/main` at `54e016dac328c0d8eb9b70b212ccc244daf7ce59`. The measured application used **`8faf79cc629df824ba7268a511e236b5940da56f` plus `frozen/source.patch`**, not this branch's newer application code and not an already-patched V1 checkout.

All Dart sources, the complete patch and the JPEG manifests are byte-for-byte copies of the tested packet. `PROTOCOL.md` preserves the historical procedure with the private device identifier and signing-key owner removed; it does not authorize another device run. `frozen/PACKET_SHA256SUMS` identifies the original packet contents; the root `SHA256SUMS` checks the published files. Original packet SHA-256: `cce950a07c5033401943e9d0643427bb3c2847a41f73bd1dddc097df33c8781c`.

## Reproduce the measured source

Copy this directory outside the checkout before switching revisions. In a clean, task-owned checkout at the exact measured base, copy `frozen/*.dart` together into `.amp/in/orb-backup/cbr-prep-v2/`, then apply `frozen/source.patch` using `patch -p1 --fuzz=0`. It includes both decoder prototypes, instrumentation and the isolated application identity. Application code on this preservation branch remains unchanged.

Build with `.agents/dev flutter build apk --release --target-platform android-arm64 --target .amp/in/orb-backup/cbr-prep-v2/main.dart --dart-define=SHOSAI_DROPBOX_APP_KEY=`. The protocol specifies signing, application identity, schema and safety gates. No protected library, credentials, uninstall, reset or settings changes are part of the experiment.

The three modes are off, unrestricted (`on`) and foreground-priority (`priority`). Priority admits one physical-order entry at a time, blocks new permits while a reader render or gesture is active, and resumes after 600 ms idle. It cannot preempt the entry already decoding. All modes bypass full header scanning using the same known synthetic dimensions.

## Regenerate fixtures without depending on the V1 branch

The V1 fixture recipe and size manifest are included under `fixtures/`; JPEG reference hashes are under `frozen/`. Run `fixtures/generate.py` in a fresh disposable directory using Python 3.13 and Pillow 12.1.1 from the repository's pinned Nix packages. It expects RAR 6.24 Linux x64 at `rar/rar`. Fetch <https://www.rarlab.com/rar/rarlinux-x64-624.tar.gz> directly and check SHA-256 `88e22a8e84125c947637bbf28c746e338a0a63279d80f9f9d7373603875db1eb`. RAR's license prohibits bundling it in another software package; no RAR binary is committed.

Compare every generated JPEG against the frozen reference manifests, not the regenerated manifests. Whole-archive hashes can vary with timestamps. Large fixtures, compiled APKs and runtime caches are reproducible outputs, not committed inputs.

## Check evidence without a device

`python3 check_summary.py` validates the common pointer/frame summarizer. `python3 summarize.py RESULTS.json ...` recomputes intervals. `python3 check_intervals.py PRIORITY_RESULTS.json ...` checks entry/foreground overlap, permits, balanced reader counts and completion. After restoring the measured source, `check_priority.dart` exercises scheduling and cache hashes using synthetic fixtures; its arguments are fixture directory, fixture label and a new disposable cache directory.

The 24-run Pixel comparison verified safe scheduling but not consistently fast reading: a large-CBR second turn still took 14.355 seconds before preparation had started. Preparation took 76.6–90.0 seconds with priority versus about 34.5 seconds unrestricted. The retained cache still used 497.2 MiB; eviction is not implemented. [The audit](https://ampcode.com/artifacts/cbr-performance-audit-c6853f26-ca15-4daa-864c-326ec9159114) links all findings and device evidence; its access follows the thread, not this public repository. No review, PR or production change is implied by preservation.
