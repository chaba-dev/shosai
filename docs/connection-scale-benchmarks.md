# Synthetic connection benchmarks

Use these opt-in tools to distinguish SQLite storage/query costs from discovery,
whole-shelf grouping, UI rendering, previews and cloud latency. They do not change
application behavior or raise its 10,000-book / 50,000-entry per-source limits.

## Database and transport measurements

Run from the repository root in its Nix environment. Prefer the AOT bundle for
timing and RSS; `dart run` includes JIT/compiler memory and is not comparable.

```sh
mkdir -p .amp/in/orb-backup/connection-bench
.agents/dev dart build cli --target scripts/benchmark_connections.dart \
  --output .amp/in/orb-backup/connection-bench/aot
.amp/in/orb-backup/connection-bench/aot/bundle/bin/benchmark_connections \
  source 10000 .amp/in/orb-backup/connection-bench/source-10000
```

The final argument must be a **new, disposable directory**. Existing directories
are refused. Each phase emits JSONL immediately, with elapsed milliseconds,
current/peak process RSS and the largest delay of a 10 ms caller-isolate timer.
Elapsed time and timer delay use a monotonic stopwatch. UTC start and wall
elapsed are reported separately: a suspended orb can advance wall time without
doing work. Flag such trials instead of calling the suspension a UI freeze.
`disk` checkpoints the WAL and reports file bytes; `objects` reports SQLite
`dbstat` bytes per table/index. Database sizes include indexes and free pages.
The timer is a responsiveness diagnostic, not frame timing or CPU utilization.

| Mode | What it measures | What it excludes |
|---|---|---|
| `source` | Real `LibraryLocations.scan`, unchanged rescan, catalog load/sort, real edition first/warm/deep/search-miss pages | Provider/network, document admission and previews |
| `admitted` | Seeded books, admissions and locators; direct `Library.page` sorts/search/deep paging and query plans | Download/hash/inspection; these direct pages are not the production edition shelf |
| `covers` | Real preview persistence and reads with exactly 16 KiB per synthetic BLOB | Image decoding; these zero-filled BLOBs are byte-budget fixtures, not PNGs |
| `catalog` | Production schema plus synthetic work/edition rows and trigram FTS; real `CatalogClient.search` | Snapshot download/import/verification and richer authors/descriptions/categories |
| `dropbox` | Real Dropbox HTTP client and recursive pagination against a loopback synthetic server; 429 handling | Real credentials, Dropbox requests, Internet RTT, real rate limits and application discovery admission |

Run `source`, `admitted`, `catalog` and `dropbox` at 10,000, 100,000 and 1,000,000;
17,978 and 250,000 are useful additional comparison points. Run `covers` at up to
10,000. Source totals above 10,000 use multiple 10k connections (10 at 100k, 100
at 1M), so the real production limit remains intact. A separate check asserts
that a single 10,001-book scan is rejected. The admitted fixture seeds records
directly and is not evidence that discovery accepts that many in one source.

Synthetic file names have unique hex identifiers, Japanese volume labels and
distinct provider keys. They are mostly separate editions. Duplicate-heavy
metadata can cause substantially more grouping/candidate work and needs its own
fixture. Each edition measurement validates the total and returned page length;
negative queries must return no results. The catalog fixture has one edition
per work and omits optional metadata, so its byte cost is not a prediction for
the published catalog. It also bypasses the JSON transport's 24 MiB per-file and
512 MiB total admission limits. Its schema version is read from SQLite, not the
library Store's initial migration version.

`dropbox` uses exactly 2,000 items per simulated page. Real Dropbox pages are
approximate and include folders/other files. Its successful full listing bypasses
the application's book-count rejection; do not describe it as a successful
million-book connection. Its 429 case supplies `Retry-After: 2` and asserts the
current behavior: one attempt followed by an offline failure, not an automatic
retry. No real endpoint or credential is used.

## Comic preview accounting

```sh
.agents/dev dart build cli --target scripts/benchmark_cbz_preview.dart \
  --output .amp/in/orb-backup/connection-bench/preview-aot
.amp/in/orb-backup/connection-bench/preview-aot/bundle/bin/benchmark_cbz_preview
```

This creates a deterministic geometric RGB PNG and a 100-page CBZ entirely in
memory, then uses the production comic previewer through an instrumented ranged
source. It checks the title and cover and reports archive, page, fetched-range
and thumbnail bytes. The fixture has no real artwork. Its compression ratio and
range count must not be generalized to all comics. Cover storage scenarios
should state their assumed encoded bytes explicitly; 512 KiB is the permitted
per-cover maximum, not an expected size.

## Production Grid/List build measurements

```sh
.agents/dev sh -c '
  export GDK_BACKEND=x11
  export __EGL_VENDOR_LIBRARY_FILENAMES="$SHOSAI_TEST_EGL_VENDOR"
  xvfb-run -a -s "-screen 0 1280x800x24" \
    flutter drive --driver integration_test/driver.dart \
    --target integration_test/connection_scale_test.dart -d linux --profile
'
```

The integration test mounts the real `LibraryCollection` with N unopened source
records and a 50-edition page. It tests both Grid and List, first-page and
late-page source lookups, and scrolls in both directions. It emits
`CONNECTION_RENDER` JSON with mount time, scroll build/raster percentiles and
RSS. Mount frame timings are drained before scroll measurement. Set
`SHOSAI_SCALE_ARTIFACTS` to an owned directory for the 10k Grid/List screenshots.
No application data directory, platform connection or real source is opened.

These are collection-only costs: they exclude controller discovery, SQL,
grouping, preview traffic, decoded image covers and accumulated scrolling beyond
one page. Xvfb/software or unavailable GL can report near-zero raster durations;
such a run establishes build-side work only, **not FPS, GPU performance or a
device frame budget**. Inspect screenshots and renderer warnings. Do not combine
numbers from different render backends or compare them with physical-device FPS.

Run performance trials serially on otherwise idle hosts for release decisions.
Record host, build mode, revision, fixture, repetitions and competing workloads;
single shared-orb trials are diagnostic scaling evidence, not latency guarantees.
For devices, use a separate synthetic test sandbox and the lab's backup and
schema-compatibility rules. Never point these tools at a personal library or
uninstall a user's app to make a test run.

## Keep a comparable performance record

Recheck this matrix when changing connection discovery, edition grouping,
collection rendering, preview scheduling or catalog import/query code. These
are opt-in checks, not an automatically scheduled task or a new CI requirement.

| Area | Compare across revisions | Important control |
|---|---|---|
| Source shelf | 10k, 17,978, 100k, 1M; first, warm, deep and negative-search pages | Record connection limits separately; split totals do not prove a single large connection works |
| Grouping | Distinct files, confirmed duplicate metadata and ambiguous names | Check edition/member counts and suggestions, not just returned page length |
| Presentation | Grid/List, first/tail pages, mount and scroll separately | Keep backend and viewport fixed; software raster is not device GPU evidence |
| Previews | Serial versus bounded concurrency; bytes, peak RSS and stored covers | Separate synthetic image compression from realistic cover assumptions |
| Providers | Full and unchanged scans; page/request counts; interrupted listing | Use loopback fixtures; never use a personal account to benchmark rate limits |
| Catalog | Browse, trigram and short queries; export, install and replacement | SQL seeding bypasses JSON caps; measure publication and refresh too |

For a comparison, keep the baseline executable and its revision, build the
candidate before timing, then run one process at a time. Use at least three
fresh-process trials for a release decision; report medians and ranges, and
retain slower results. A new process is not a flushed filesystem cache. Warm
page repetitions within one process are a separate measurement. Do not pool
interrupted, suspended or overlapping runs into uninterrupted timing results.

Preserve the commands, executable hash, fixture description and raw JSONL beside
CPU-time/RSS samples and simultaneous database/WAL/staging sizes. State whether
a peak is a kernel/process high-water or a sampled lower bound. Report absolute
latency and bytes alongside speedup ratios, plus unmeasured device/network costs.
An indexed read-model probe that omits grouping is not an end-to-end shelf result.
Keep the current findings and remaining gaps in the same investigation record
so later revisions can be compared without reconstructing a work diary.

The tools deliberately leave their owned databases for inspection. After saving
JSONL evidence, remove only those synthetic directories and build bundles.
