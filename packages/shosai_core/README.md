# shosai_core

The Dart application core of the Shōsai reader: the SQLite store and the
records kept in it. It replaced the Rust core and its generated Flutter bridge
in RFD 12 milestone M3.0 (2026-10-21). The current application reaches this
package through the Dart adapters described in
[the architecture](../../docs/flutter-architecture.md). It is independent of
Flutter widgets, so its behaviour is tested with `dart test`.

## Catalog JSON export

From this package, run `dart run tool/export_catalog_json.dart INPUT.sqlite
NEW_DIRECTORY` on a catalog database, such as the Gutenberg importer's output.
Use a new directory in a private staging location; the exporter does not deploy
anything. Promote the staged export into `static/catalog/` in the
[maintainer-only catalog repository](https://github.com/chaba-dev/shosai-catalog)
using its [manual promotion and recovery instructions](https://github.com/chaba-dev/shosai-catalog#manual-promotion-and-recovery),
then commit the catalog-only proposal there, not as website or app bundle assets.
Readers can fetch the published
[catalog revision index](https://catalog.shosai.dev/revisions.json).
The catalog repository's [weekly refresh runbook](https://github.com/chaba-dev/shosai-catalog#scheduled-refresh-prs)
describes generation and publication safeguards. Import with `dart run tool/import_gutenberg.dart
DOWNLOADED_CSV_OR_CSV_GZ DOWNLOADED_RDF_TAR_BZ2 NEW.sqlite` before exporting;
catalog refresh automation must pin a merged Shōsai revision supporting this
three-path interface.
A plain `.rdf` file is also accepted for the second input. The importer joins
CSV search metadata with RDF-listed EPUB URLs, sizes and rights. Until Gutenberg
adds the formats it generates, a new release's RDF lists only its uploaded
`N-0.txt` or `N-h/N-h.htm`, though Gutenberg already serves its EPUBs. For a
record that lists nothing but uploads under `/files/N/` including one of those,
the importer infers the standard EPUB3-with-images and EPUB2-without-images
editions with unknown sizes. This is an inference from file names, not proof
that Gutenberg generated them. It omits other works without a listed EPUB,
such as TeX/PDF-only works, preserves each listed variant and prefers EPUB3
when available. Labels distinguish EPUB3 from the older EPUB2 variants. Missing sizes
stay unknown; missing rights retain the instruction to check Gutenberg.

The same RDF pass supplies descriptive details. A work's `marc520` summary and
the score in its `marc908` reading-ease note go into `book_details`; each
author's RDF name, birth year and death year go into `author_details`, with
the name in reading order (“Jane Austen”). Values the RDF does not supply stay
absent. Gutenberg's `dcterms:issued` is its own release date, not first
publication, so the catalog does not record a publication year.
The source row carries Gutenberg's donation page as `support_url`; a source
without one leaves it null, and the app then shows no Support action.

Gutenberg often lists one work under several ebook numbers: a new
transcription, an edited or illustrated release, another translation. Records
join one work when their titles, main authors and languages match. Titles are
compared after Unicode compatibility folding, case folding, and dropping
punctuation and a leading article; subtitles and volume numbers still count.
Main authors are the credits without a role such as `[Editor]` or
`[Translator]`. Records by Various, Anonymous or Unknown, and generic titles
such as “Poems” or “Works of …”, never join. The lowest ebook number names the
work and keeps its title, authors and details (a later record's details fill
in only when it has none); the work gains every record's subjects and
categories. Each record's editions follow in ebook order, and their variant
label leads with the credits that the work's other records lack (“Edited by
R. W. Chapman · EPUB3 with images”). When those credits do not tell the record
apart, because it has none or another record repeats them, its ebook number
follows them (“Ebook #1342 · EPUB3 with images”, or “Illustrated by Arthur
Rackham · Ebook #26998 · …” for one of two Rackham releases). Editions keep
their ebook number in `source_edition_id`. A joined record's credits leave the
catalog's authors: they no longer appear on the work's byline or under
Authors, but the app's catalog search indexes the names in edition-label
credits ([catalogCreditPhrases]), so a search for a translator or illustrator
still finds the work.

The Nix shell supplies `gzip` and `bzip2`. The importer reads the archive's
tar stream from `bzip2` without extracting files to disk, parses batches of
RDF documents on worker isolates and inserts their rows in archive order, so
the output matches a serial pass. Neither the importer nor the app crawls book
pages to discover variants. A malformed XML document, invalid EPUB URL or size,
or damaged compressed input fails without leaving a partial output database.

Standard Ebooks comes next, into the same database:
`GITHUB_TOKEN=… dart run tool/import_standard_ebooks.dart NEW.sqlite
NEW_WORK_DIRECTORY [--previous CHECKED_IN_DIRECTORY]`. It lists the
`standardebooks` GitHub organization's repositories (one GraphQL query per 25),
reads each book's `src/epub/content.opf` at the listed commit from
`raw.githubusercontent.com`, and checks every file against its Git blob ID. It
never requests standardebooks.org pages or their OPDS feeds. Every run reads
every book; the catalog keeps no state between runs. A book whose OPF names
exactly one Gutenberg ebook in `dc:source` that the catalog lists, and whose
work no other Standard Ebooks book names, joins that work as its first edition,
keeping Gutenberg's authors. The ebook is found through the Gutenberg editions'
`source_edition_id`, so a book citing a record that joined another work joins
that work. Its title, summary,
reading ease, long description, word count and release date replace
Gutenberg's. Other books are works of their own, including every book citing a Gutenberg
ebook that another Standard Ebooks book also cites, even among several
sources: that ebook may be a collection, as Gutenberg 31 (three Sophocles
plays) is. The download URL is
the OPF identifier plus `/downloads/`, the identifier's path with `/` replaced
by `_`, and `.epub?source=download`; repository names are sometimes truncated,
so they are not used. Genres map to existing Browse categories, `series`
collections go into `book_series`, and LCSH subjects into `subjects`. A
malformed OPF fails the whole import.

Aozora Bunko comes last, into the same database: `dart run
tool/import_aozora.dart NEW.sqlite list_person_all_extended_utf8.zip`, the
zip of Aozora's extended author and work list. It keeps the works whose
作品著作権フラグ is `なし` and whose XHTML is on `www.aozora.gr.jp`, as
`xhtml` editions labelled by their orthography (“新字新仮名”). Records join one
work when their title and subtitle readings and their credited people and
roles match and each has a different orthography, such as トロッコ and
トロツコ. Records repeating an orthography may be different texts from one
全集 and stay apart, as do different translations. Editions list modern
spelling first; the lowest work number names the work. Every credited role is
on the byline, authors first and then by Aozora's person ID, so the output does
not depend on row order; a person credited in two roles appears once there,
though both roles count toward joining. Names keep Aozora's surname-first
order: Japanese names without the space (芥川竜之介), foreign names as given
(アーヴィング ワシントン). NDC classes map onto the shared Browse categories (911
Poetry, 912 Plays, 913 Novels, 914 and 915 Essays, 289 Biographies, 100–199
Philosophy, and every `K` children's class). Life dates keep their year,
negative before the common era, and the publication date becomes the release
date. The source credits Aozora's catalog metadata, adapted, under CC BY 4.0
with the licence link. The list's ZIP entry must pass its CRC check, every row
of a work must repeat the same work fields, and a malformed record fails the
whole import.

Genres come after the imports (RFD 25): `TYPESAFE_API_KEY=… dart run
tool/classify_genres.dart NEW.sqlite taxonomy.json answers/ [--limit N]
[--aozora-evidence DIR]`, with
the catalog repository's `genres/taxonomy.json` and `genres/answers/`. Each
book's context (title, authors, categories, subjects and the whole summary or
description; Aozora works also their card and text URLs) is hashed, and stored
answers for an unchanged hash are reused. Aozora works add their card's NDC
class as words, 初出, blurb and the first 600 characters of the text when asked;
a second hash records everything Jev was shown, and answers given on different
evidence are never combined. Jev is asked only about new or changed books and
about questions without a valid stored answer, so a new taxonomy value asks one
question per book and reruns the primary choice. Answers are kept as
probabilities rounded to 0.01, with the value Jev chose for each choice,
partitioned like editions. The `genres` and `book_genres` tables are rebuilt
from the valid answers each book has: up to four genres at 0.5 or more, the
primary only when it is also tagged, audiences at 0.5 or more (adult at 0.8 or
more) and the chosen form, and nothing for a book whose information is judged insufficient. Without
a key, or when Jev or Aozora fails, stored answers stand and the book is retried
next run. Aozora is fetched at one request a second, retries included; a `Retry-After` holds every worker, and a wait over two minutes or a 429 or 503 after three retries ends Aozora fetching for the run; `--aozora-evidence` keeps each work's card and opening by its card and text URLs, as sixteen sorted JSON-lines files the catalog repository commits beside the answers, so a later run, such as one asking a new value, does not fetch them again. `--aozora-source DIR` also keeps everything each card and text say, extracted as text (every card table, the text's headings, body with ruby as `base《reading》`, and notes), one JSON line per work in `000.jsonl` to `999.jsonl` by work ID mod 1000; a kept work that lacks its source is fetched once more for it, and its stored answers stand. `--fill-aozora-source N` fetches only that, for up to N works, without asking Jev. `--limit` counts Jev calls. A malformed stored answer is dropped on reading: it is neither published nor written back, and is asked again.

The app's catalog search also indexes the titles of editions titled apart from
their work, so the older spelling or a translation's title finds it.

Covers become 300×450 JPEG thumbnails named by the blob ID of the book's
`images/cover.jpg`, written to `NEW_WORK_DIRECTORY/thumbnails`. Thumbnails
already in the previous snapshot are copied rather than downloaded again; the
encoder is deterministic, so a regenerated thumbnail has the same bytes.

Pass `--previous CHECKED_IN_DIRECTORY` after the two paths when regenerating,
and `--thumbnails NEW_WORK_DIRECTORY/thumbnails` when editions name relative
`thumbnails/…` covers.
The exporter compares counts, file paths, sizes and hashes, preserving the
previous build timestamp if nothing changed. An unchanged refresh therefore
produces byte-identical files, including the manifest. It never edits the
previous snapshot; CI can review the staged output before replacing it.

The snapshot has `manifest.json` plus 24 fixed `<table>/<part>.json` files
for `catalogTables`, and 35 more for `optionalCatalogTables`. Thumbnails sit
under `thumbnails/` with their own `thumbnails` inventory in the manifest; apps
verify and download `files` on each update but load a thumbnail only when
showing it, resolving the edition's relative `cover_url` against the snapshot.
Tables may gain nullable columns without a format change: apps load the
columns they know and ignore the rest. A manifest lists
every partition of a descriptive table or none of it, so snapshots published
before these tables still load, and earlier app versions verify the extra files
but ignore them. `genres` and `book_genres` carry the shared genre, audience
and form taxonomy of RFD 25: an import rejects a primary that is not a genre
and a work with more than one form. Each UTF-8 JSON array has one row per line, with rows ordered
by the table's `orderBy` keys. Editions, book details and book genres each occupy 16 partitions chosen by the first hex digit
of SHA-256 of their work ID; each other table occupies one file. Adding a book
does not move existing rows to another file. An export fails if any partition
exceeds 24 MiB rather than changing file boundaries to meet Pages' 25 MiB limit.

The manifest counts editions by source and records each file's size and SHA-256
over its JSON bytes before HTTP compression. Its format version is independent
of the SQLite schema version. The exporter preserves metadata as
imported; it fetches nothing and does not probe downloads. An RDF listing records
what Gutenberg offered at the feed date, not a guarantee of current availability
or permission in every jurisdiction.

Donation support is configured per source with the existing nullable
`sources.support_url`. Set it to the project's donation page when it accepts
donations; leave it null otherwise. The app shows “Support {project}” beside
“View at source” only for a configured URL, using the source's catalog name.
The Gutenberg importer sets `https://www.gutenberg.org/donate/`. Existing
snapshots retain their metadata until a regenerated snapshot is published and
downloaded; changing the importer does not publish a catalog or alter a cache.

## Store

`Store.open(path)` starts one worker isolate that owns the database's only
connection. Every query is a synchronous `StoreBody` the store sends to that
worker, so queries run one at a time in the order they were sent and the UI
isolate never blocks on SQLite. `Store.transaction` wraps a body in
`BEGIN IMMEDIATE … COMMIT` and rolls back on any exception.

A body is sent across an isolate boundary: it may capture plain values (and a
`Store` or an object holding nothing else), and it must return plain values.
A closure written in a method captures that method's object, so a facade that
also holds locks, inspectors or cancellation tokens keeps its queries in a
separate records class (as `Library` does with `LibraryRecords`). A write's
result is sent before its `COMMIT`, so a result that cannot be sent rolls the
write back. A body must be synchronous: an `async` body is refused, its
transaction rolled back and the store closed before its continuation runs.

The connection runs in WAL mode with `synchronous = NORMAL`, foreign keys on
and a five-second busy timeout for a second application instance. A process
killed mid-write loses only its open transaction; SQLite's WAL recovery
discards it on the next open (covered by the killed-writer test).

### Schema

`schemaMigrations` lists the ordered migrations. Each runs in its own
immediate transaction together with the `PRAGMA user_version` that records it.
The first migration also sets `PRAGMA application_id` to `shosaiApplicationId`.
The store refuses, without writing to it:

- a file that is not SQLite,
- a database with tables but without Shōsai's application id (for example
  one written by the retired Rust core; those are not migrated),
- a database whose `user_version` is newer than this build.

Each migration rereads `user_version` while it holds the write lock, so two
application instances opening the same older database apply it once.

Append a migration for every schema change; never edit one that has merged.

### SQLite binary

`package:sqlite3` (pinned to 3.5.2) bundles SQLite through its build hook: the
hook downloads the release's prebuilt library, checks it against the hashes
published with the package and ships it with the application, so no system
SQLite is used. `dart test` and `flutter build` run the hook. Version 3.5.2
bundles SQLite 3.53.4. It is the newest release the Flutter SDK resolves:
3.6 and later need `hooks` 2.2, whose `record_use` needs a newer `meta` than
the one Flutter pins.

## Records

| Module | Owns |
| --- | --- |
| `Preferences` | bounded key/value preferences (1 KiB keys, 64 KiB values, 1,024 rows, 1 MiB total) |
| `Library` | books, import, covers, progress and private copies (below) |
| `ReadingState` | each book's last position (unit, offset, zoom) and its library progress |
| `ReaderSettingsStore` | reading mode, theme, EPUB font size and line spacing, PDF zoom, over `Preferences` |
| `Bookmarks` | point bookmarks with an optional title and note (1,024 per book, 4 MiB Markdown export) |
| `Annotations` | highlights with an optional note, anchored in text and resolved against the open book (below) |
| `searchBook` | case-insensitive in-document search over the open book's unit texts (below) |

Reading state and bookmarks are keyed by the book's content hash, not its
library row, so they survive removing and re-importing the same book. The
store runs requests in the order they were sent, so the last reading-state
save sent is the one that persists; no revision counter is needed.

### Library

A book's identity is its content (SHA-256). Importing content that is already
in the library returns that book, so reading state follows the content: a
referenced book whose file moved is repointed to the new path, and a managed
import of a referenced book adopts it as a private copy.

- **Referenced** books stay where the person keeps them; removing one never
  touches the file.
- **Managed** books are copied into the managed directory as
  `<sha256>.<format>`. The copy is hashed while it is written, inspected, then
  published and committed under one lock, so a deletion never races an import
  that claims the same copy. A damaged copy is replaced on the next import.
  Removing a managed book deletes the copy after the commit; a deletion that
  fails is recorded in `managed_file_deletion_debt` and retried by
  `retryManagedFileDeletions` (at start-up), and a deletion only ever renames
  and unlinks a direct entry of the directory recorded when the copy was
  imported, never a symlink's target or a path a book uses.
- Publishing, claiming and deleting copies hold one lock per managed
  directory: in-isolate for every `Library` over it, keyed by the directory's
  resolved path so aliases share it (and taken before the lock file is
  opened), and an exclusive file lock on `.shosai-lock` across processes. A
  POSIX file lock belongs to the process, so two isolates of one process are
  not excluded from each other: use a managed directory from one isolate per
  process. A referenced import of a path inside the managed directory is
  refused.
- The managed directory's resolved path is recorded the first time it is
  used. If it later resolves elsewhere (it or a parent was replaced by a
  symlink), managed imports fail and nothing is published, swept or deleted
  there; removals still commit and leave the copy's deletion pending. The
  directory is checked again at selected points of an operation, but only as
  a best effort: nothing guards against it being replaced while an operation
  runs (`dart:io` has no directory-handle-relative operations), so the library
  assumes nothing replaces its private directory, or a parent of it, while it
  runs.
- Removing a book never needs the managed directory: the removal commits
  first, and only the copy's deletion needs the lock, so an unusable
  directory leaves it pending. Deletion debt recorded in another directory
  than the library's stays pending.
- `retryManagedFileDeletions` also sweeps what a crash left behind: a
  published copy no book or debt owns, set-aside damaged copies, and staging
  files older than a day (a heuristic for an import that is no longer
  running). Up to 100 unowned entries go per call; owned copies do not count
  against that.
- `verifiedPath` re-hashes the file before the reader opens it and fails with
  `conflict` when the content changed.
- Directory import follows symlinks only inside the chosen folder, visits each
  folder once and skips files that are not regular or not EPUB/PDF. Walks are
  bounded at 50,000 entries and 10,000 books; one selection is at most 256
  paths, and a book file at most 512 MiB.
- EPUB title, author and cover come from `shosai_epub`. PDF metadata comes
  from a `BookInspector` the host supplies with its PDF engine; without one
  the file name is the title. Covers are stored as PNG thumbnails of at most
  300×400 pixels and 512 KiB.
- An unopened EPUB in a connection gets a preview: `previewEpub` reads its
  title, author and cover through the location's byte ranges (the end of the
  archive, its directory, the container, the package and the cover image, at
  most 16 MiB and an 8 MiB cover), and `LibraryLocations` keeps it per
  connection, file, size and revision. A preview is not a book identity: it
  is forgotten when the file changes or goes, when the catalog is cleared, or
  once the file is opened. Other formats preview through a `BookPreviewer`
  the host supplies (the PDF engine's, for PDFs), reading the file through
  `PreviewRanges`: aligned 64 KiB blocks fetched once, at most 4 MiB per
  PDF. A file that needs more is recorded as not previewable.
- Import takes a `CancellationToken`, checked between file chunks and books;
  once a book's commit starts it finishes.

### Annotations

An annotation belongs to a document version, the content (SHA-256) it was
made on, and versions belong to a document. A book's first annotation creates
both, so annotations follow the content through removal and re-import like
reading state. `associate` brings another content's annotations (an earlier
edition, a re-exported file) to a book: into the book's document when it has
one, otherwise by adding the book's content to the source's document.
`associationSources` lists candidates of the same format whose documents have
live annotations, a page of at most 100 at a time with cursors both ways.

Each anchor keeps layered evidence: the unit (EPUB spine index and resource
path, or PDF page and rectangles), the Unicode-scalar range it covered, and a
quote normalized by the `shosai-quote-v1` profile with 32 scalars of context
on each side. `list` resolves every anchor against the book's text as the
format engine supplies it through `UnitTextSource`:

- **exact**: the stored range still holds the quote, on the content the
  annotation was made on;
- **recovered**: the quote occurs once (or once in its context) elsewhere in
  the unit;
- **ambiguous**: it occurs more than once and context cannot decide;
- **orphaned**: it no longer occurs, the spine item holds another resource,
  or the page is gone. A PDF annotation without text resolves only on its own
  content.

`shosai-quote-v1` pins Unicode 17.0.0 (RFD 16). NFC comes from `unorm_dart`
0.3.2, pinned exactly: it carries Unicode 17.0.0 data, and 0.3.3 moved to
Unicode 18. Grapheme clusters come from the package's own UAX #29 segmenter
(`lib/src/annotations/graphemes.dart`), because `characters`, which the
Flutter SDK pins at 1.4.1, implements Unicode 16; its table is generated from
the Unicode 17.0.0 Character Database by
`scripts/generate-quote-unicode-tables.py` (`--check` verifies it), and
`test/unicode_test.dart` runs the official conformance file and fails if
either part changes Unicode version. Selectors are checked where they enter
resolution and when records read them: limits in scalars, fields already
normalized, and an original quote that normalizes to the exact one.

Resolution runs in another isolate, in batches of about 4 MiB of text, and is
bounded at 64M work units and 1,024-scalar graphemes, so a hostile book fails
with `limitExceeded` instead of stalling. Cancellation is checked between
steps (each unit's text, each batch, before returning), so a cancelled
listing returns nothing; the work inside one batch is not interrupted.
PDF rectangles are stored as float32 and checked after rounding, so none is
stored infinite or empty. A document holds at most 1,024 live
annotations, 65,536 PDF rectangles and an estimated 8 MiB, and spans at most
128 versions; deletion leaves a tombstone for synchronization.

### Search

`searchBook` finds every occurrence of a query in the unit texts a
`UnitTextSource` supplies, in unit order, with offsets and lengths in Unicode
scalars and up to 40 scalars of context on each side. Matching uses Unicode
full case folding (`tool/generate_case_fold.py` regenerates the table from
Python's `str.casefold`), so "STRASSE" finds "Straße", and a match covers
whole characters only: "s" never matches half of "ß". The search is one
linear Knuth-Morris-Pratt pass per unit, run in other isolates about 1 MiB of
text at a time with cancellation checked between runs and after each unit
is read; a cancelled search fails with `cancelled` rather than returning
results. The 1 MiB is a soft target: a unit is never split, so cancellation
can wait for one whole unit, up to the 8 MiB of text a search covers. A query
is at most 4 KiB, one search covers at most 8 MiB of text and returns at most
10,000 matches and 8 MiB of results; past a limit it fails with
`limitExceeded` instead of returning a truncated list.

Errors are `CoreException`s whose `CoreErrorKind` the controllers map to
their own messages.

## Tests

```sh
dart pub get
dart test
```

The killed-writer test runs a Python 3 SQLite writer in a separate process and
kills it with `SIGKILL`; it is skipped where Python 3 or POSIX signals are
unavailable.
