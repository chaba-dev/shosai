import json,pathlib
root=pathlib.Path(__file__).resolve().parent
rows=json.loads((root/'summary.json').read_text())
lookup={(r['phase'],r['file']):r for r in rows}
lines=['''# Large comic opening

**CBZ needs the small ZIP header-worker fix before v0.1.0.** It reduces a typical 200-page deflated volume from 3.76 to 1.49 seconds and a 1,000-page volume from 18.57 to 7.53 seconds to the first raster. Large-volume opening remains slow because snapshot hashing dominates. Keep CBR optimization separate from this release fix.

The fix is pushed as [`085c4c8b`](https://github.com/chaba-dev/shosai/commit/085c4c8b540936ddb0002f49a4e1dfef7f3f047c), branch `perf/cbz-header-worker`, directly based on `origin/main` at [`8c7f42d3`](https://github.com/chaba-dev/shosai/commit/8c7f42d3). No independent review or PR has been started; nothing is merged or deployed. Darwin must explicitly approve starting the required GPT-6.2 Astra high review here. Opening a PR and merging each require a later, separate approval.

## CBZ opens faster without changing geometry

Seconds to first raster, including production snapshot copying and SHA-256, archive admission/metadata, engine opening and the first image decode. CBZ figures are medians of three fresh processes per case.

| Synthetic volume | ZIP | Size (MiB) | Before (s) | Header worker (s) | Engine open before → after (s) |
|---|---|---:|---:|---:|---:|''']
labels={'unique200':'200 pages','big500':'190 large pages (~500 MiB)','unique1000':'1,000 pages'}
for label in labels:
 for compression in ['stored','deflated']:
  name=f'{label}-{compression}.cbz'; a=lookup['baseline',name]; b=lookup['worker',name]
  lines.append(f"| {labels[label]} | {compression} | {a['bytes']/2**20:.1f} | {a['firstPageMs']/1000:.2f} | {b['firstPageMs']/1000:.2f} | {a['engineOpenMs']/1000:.3f} → {b['engineOpenMs']/1000:.3f} |")
lines.append('''
The same all-page geometry scan runs in a short-lived isolate using a second handle to the immutable snapshot. This keeps exact dimensions, landscape/spread detection, unreadable-page fallback and admission limits. RAR keeps its existing worker and solid-stream state. Cost: an extra ZIP index/open; no lazy geometry or new cache.

```{ .diff file="lib/reader/cbz/engine.dart" }
-      final sizes = <CbzImageSize?>[];
-      for (var page = 0; page < archive.pages.length; page++) {
-        try {
-          sizes.add(await archive.pageSize(page));
-        } on CbzFormatError {
-          sizes.add(null);
-        }
-      }
// @annotation Keep exact geometry rather than introducing lazy layout; leave solid RAR's existing worker state alone.
+      final sizes = signature == 'Rar!'
+          ? await _measurePages(archive)
+          : await Isolate.run(() => _measureComic(path));
// @endannotation
```

## CBZ page requests stay short; memory does not hold the volume

Final-worker results. Turns are the median of 15 requests (pages 2–6 across three runs); far and back are medians of three. RSS is the median of each process's lifetime peak, not incremental document memory.

| Volume / ZIP | Turn (ms) | Worst turn (ms) | Far jump (ms) | Back (ms) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|---:|''')
for label in labels:
 for compression in ['stored','deflated']:
  b=lookup['worker',f'{label}-{compression}.cbz']
  lines.append(f"| {labels[label]} / {compression} | {b['turnMedianMs']:.1f} | {b['turnMaxMs']:.1f} | {b['farMs']:.1f} | {b['backMs']:.1f} | {b['rssPeak']/2**20:.1f} |")
lines.append('''
The maximum individual CBZ process peak was 266.1 MiB both before and after (rounded). RSS includes the Flutter runtime, codecs, image buffers and the temporary isolate; it does not include a fully populated application library or GPU accounting.

## Hashing explains most remaining large-volume opening time

For the 497.2 MiB stored ZIP, an isolated control measured the equivalent 64 KiB synchronous copy plus flush without hashing at **0.697 s**, versus **6.187 s** for pure-Dart SHA-256. An external OpenSSL command took **0.570 s** and produced exactly the same digest; all three size controls matched. This is evidence for a separate accelerated-SHA-256 follow-up, not a measured production implementation or a prediction of device speed. Do not remove snapshotting, identity verification or safety limits.

Archive-only AOT controls scanned 1,000 ZIP headers in 0.225 s stored / 0.747 s deflated, versus 4.767 / 12.068 s inside the baseline Flutter engine. Moving the identical scan to its own isolate reduced the latter to 0.233 / 0.851 s. That controlled comparison attributes the excess to running the asynchronous scan on Flutter's root isolate, rather than archive indexing or JPEG decoding.

A smaller-prefix experiment reduced deflated header work but left stored ZIP opening almost unchanged (1,000-page stored engine open 4.767 → 4.655 s). It is not included in the fix; the single header-worker change handles both ZIP methods without changing probing semantics.

## CBR needs separate work, especially solid groups

One fresh release process per case; these are observations, not stable percentile estimates. CBR code is unchanged.

| Volume / RAR5 | First raster (s) | Median / worst turn (s) | Far / back (s) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|''')
for label in labels:
 for solid in ['nonsolid','solid']:
  b=lookup['baseline',f'{label}-{solid}.cbr']
  lines.append(f"| {labels[label]} / {solid} | {b['firstPageMs']/1000:.2f} | {b['turnMedianMs']/1000:.3f} / {b['turnMaxMs']/1000:.3f} | {b['farMs']/1000:.3f} / {b['backMs']/1000:.3f} | {b['rssPeak']/2**20:.1f} |")
lines.append('''
RAR header probes currently extract complete entries. A counted solid-200 control consumed 86.5 MiB in physical archive order versus 217.9 MiB in natural page order, taking 8.12 versus 19.19 s. A separate solid-1,000 control read 48.4 MiB to obtain page 2's 0.45 MiB JPEG, and 289.3 MiB for page 901. These controls isolate replay and extraction, without image decoding; their timings are not interchangeable with the end-to-end table.

The smallest separate CBR candidate is batch header probing in physical archive order, then mapping dimensions back to natural order. It would not solve subsequent solid seeking. Genuine prefix extraction and seek checkpoints need decoder work and new measurements. Neither is implemented here. All CBR benchmarks completed; none hit the existing 60-second **per-request** timeout, even though total opening exceeded 60 seconds. This does not establish that arbitrary solid archives cannot time out.

## Measurement boundary and validation

- Linux x64 orb, two Xeon 2.6 GHz vCPUs, approximately 4 GiB RAM; Nix-provided Flutter 3.41.5, release AOT, Xvfb. This is not a phone, tablet or Mac measurement.
- Deterministic, distinct grayscale JPEG pages with ink/panels and scan-like noise. Typical: 1600 × 2400, around 0.46 MiB/page; big: 2400 × 3600, around 2.62 MiB/page. Every seventeenth page is landscape. ZIP stored/deflate and RAR5 m3 solid/non-solid use the same page bytes. RAR uses a 1 MiB dictionary and lexical archive order deliberately differing from natural reading order. No ComicInfo.xml.
- First raster is production snapshot/hash + archive admission + engine open + decoded RGBA at scale 0.5. It is **not tap-to-screen paint**. Import/download, library enumeration, widget frames, UI prefetch/caches and GPU memory are excluded. File-cache state was not forced cold. Uncached turns request pages 2–6, then page 181 / 172 / 901 (90% index), then page 1.
- 18 baseline CBZ, 18 prefix-experiment CBZ, 18 final-worker CBZ and 6 baseline CBR runs completed without errors or the harness's 180-second guard. Every final-worker page's portrait/landscape geometry was checked; all requested rasters had complete pixel buffers.
- Final source: 28 controller tests, 3 comic-reader chrome tests, 32 archive-package tests and one scratch safety test passed. The scratch test covers stored/deflated ZIP geometry, unreadable fallback, actual small-image decoding, oversize rejection, all-unreadable rejection, and unchanged RAR4/5 metadata. `flutter analyze lib/reader/cbz/engine.dart`: no issues. Formatting unchanged. GitHub found no CI checks for the pushed commit; local results are not a CI pass. No appearance change; no visual claims are made.
- No devices, personal library, real Dropbox, certificates or registrations were touched. Device and real-app paint timings remain unmeasured. No CBR fix or hash implementation was mixed into the branch.

Raw logs, manifests, harnesses, fixture recipes and the exact patch are retained in the evidence bundle. The generator uses pinned Nix Pillow 12.1.1 and RAR 6.24 (authoring only); runtime decoding uses the repository's Dart implementation. RAR tarball SHA-256: `88e22a8e84125c947637bbf28c746e338a0a63279d80f9f9d7373603875db1eb`.
''')
(root/'findings.md').write_text('\n'.join(lines))
