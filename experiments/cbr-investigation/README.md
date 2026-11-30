# Preserved CBR performance investigations

This is an independent preservation branch from `origin/main` at `54e016dac328c0d8eb9b70b212ccc244daf7ce59`. It adds experiment inputs and measurements only; it does not change the application or fix the checkpoint/prefetch problem. `SHA256SUMS` covers the published files. Existing scripts and measurements are copied without changing their behavior or historical output.

## The read-order probe reproduces excess solid replay

The Linux AOT probe reads pages 1 and 2, then requests either page 3 before page 1 or page 1 before page 3. Each case starts with a fresh decoder and checks every returned JPEG against its source hash. The saved observations are:

| Request order after page 2 | Page-3 read, repeat 1 / 2 |
| --- | --- |
| Page 3, then page 1 | 0.623 / 0.685 s |
| Page 1, then page 3 | 6.311 / 6.487 s |

This demonstrates the read-order replay problem without background preparation, not exact causality for every Pixel stall. It uses the original checkpoint and lookahead prototypes; the missing-checkpoint fallback is deliberately unfixed.

Copy this directory outside the checkout before switching revisions. Restore a clean task-owned checkout at **`8faf79cc629df824ba7268a511e236b5940da56f`**, then apply `read-order/decoder.patch` with `patch -p1 --fuzz=0`. Copy `read-order/probe_read_order.dart` into `.amp/in/orb-backup/cbr-prep-v2/`, compile it with `.agents/dev dart compile exe .amp/in/orb-backup/cbr-prep-v2/probe_read_order.dart -o .amp/in/orb-backup/cbr-prep-v2/probe-read-order`, and run the executable with the synthetic fixture directory as its sole argument. That directory must contain `big500-solid.cbr` and the frozen `big500-page-hashes.json`. No Flutter UI or device is required.

`read-order/read-order-results.jsonl` is the original output, not a new measurement. `decoder.patch` is the combined checkpoint/lookahead diff from the exact measured base. It reconstructs the decoder used by both frozen Pixel packets without the app instrumentation.

## Fixture recipes and earlier measurements remain available

`preparation/generate.py` creates the two Pixel fixtures. `comic-bench/unique.py` creates the earlier 200-page, approximately 500 MiB and 1,000-page fixtures, in solid/non-solid RAR5 and stored/deflated ZIP forms. Use Python 3.13 and Pillow 12.1.1 from pinned Nix packages. Both recipes require RAR 6.24 Linux x64 at `rar/rar`, obtained directly from <https://www.rarlab.com/rar/rarlinux-x64-624.tar.gz> with SHA-256 `88e22a8e84125c947637bbf28c746e338a0a63279d80f9f9d7373603875db1eb`. Its license forbids bundling the RAR binary here. Generate in a fresh disposable directory; the scripts overwrite manifests and RAR updates existing archives. Keep the frozen page-hash references separately and compare all generated JPEGs before testing.

`comic-bench/results/` contains the original 51 CBR renderer runs. The top-level `visible-*.log` and `prepared-*.log` files contain the 57 later visible-only/prepared controls. `summary-cbr.py` reconstructs CBR aggregates and the interactive chart; run it on a disposable copy to preserve the recorded outputs. `prepared.dart`, `visible.dart`, `profile.dart`, `replay.dart` and `verify_rar.dart` preserve the measurement and integrity probes. `run.sh` and `candidates.sh` expect the original `.amp/in/orb-backup/comic-bench/` paths and separately compiled phase-specific release bundles; they are not one-command runs against current main.

The decoder audit baseline was `9d156077dddc7a87111fda5846da65e893d9cf11`. Its four independent candidates remain at [physical probes](https://github.com/chaba-dev/shosai/commit/65b98b4b5c55e61fe04fb71a2b9b7d8fb8d42f88), [checkpoints](https://github.com/chaba-dev/shosai/commit/0ebcb80b3df5463c6621e5860576530399865812), [prefix decoding](https://github.com/chaba-dev/shosai/commit/efb1d46f6370891dea1c7ef3fd7f8375b1d8263a), and [Huffman lookahead](https://github.com/chaba-dev/shosai/commit/3218e445e1b9b523f23ee2e413cf4d4d24328991). The [audit](https://ampcode.com/artifacts/cbr-performance-audit-c6853f26-ca15-4daa-864c-326ec9159114) identifies the comparisons, limitations and linked evidence bundles. Its access follows the thread, not this public repository.

The older `generate.py`, `report.py`, `summarize.py`, `summary.*`, `raw-results.json` and `final.patch` under `comic-bench/` came from the preceding CBZ investigation. They are preserved as historical inputs, not current CBR findings or delivery status. Use `unique.py`, `results/`, `measurements.csv` and `summary-cbr.py` for the CBR decoder audit. The repeated-page generator was rejected and did not produce the final measured fixtures.

## Preparation analysis stays separate from device automation

`preparation/summarize.py` derives pointer-to-paint and matched raster-finish intervals from raw app events; `check_summary.py` checks its event-order and boundary handling. `check_intervals.py` verifies priority permits, foreground/background intervals and completion. Run the latter only on priority runs. The separate `experiment/cbr-prep-v1` and `experiment/cbr-prep-v2` branches preserve each complete app harness and patch independently; neither is a parent of this branch.

No RAR binary, generated comic, compiled app, personal device identifier, signing key or device automation is included. Original device telemetry and recordings remain in the linked thread evidence, rather than being republished in this public repository. No device run, review, PR, merge or production release was performed to preserve these sources.
