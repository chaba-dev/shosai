# The Shōsai catalog profile, version 1

An indexed catalog is OPDS 2.0 publications that a reader downloads whole
and indexes on the device, reached through a small descriptor at the
catalog's address. This page names every field the profile adds and the
rules that are not in OPDS 2.0. It is for whoever publishes or reads such a
catalog. The decisions behind it are in
[RFD 30](https://github.com/chaba-dev/rfds/blob/main/rfd/0030/README.adoc).

To check a snapshot before publishing it:

```sh
.agents/dev python3 scripts/validate_catalog_profile.py path/to/descriptor.json \
  --other path/to/another/descriptor.json
```

Pass `--other` for every catalog an `alsoIn` pointer names. The script
prints one line for each problem and exits 1 when there is one.

To export a catalog database to the profile, import it back and compare
every row, from `packages/shosai_core`:

```sh
../../.agents/dev dart run tool/catalog_profile_round_trip.dart catalog.sqlite3 work-directory
```

To export one source's catalog, give its ID and title. For a source whose
works another source's import joins, such as Project Gutenberg's, pass the
database as it was before that import with `--before`, so each work keeps
its own source's title and description. Pass `--also-in` for each other
source whose editions such a work should point to:

```sh
../../.agents/dev dart run tool/export_catalog_profile.dart catalog.sqlite3 gutenberg \
  https://resources.shosai.dev/gutenberg/ --source gutenberg --title 'Project Gutenberg' \
  --before gutenberg-only.sqlite3 \
  --also-in standardebooks=https://resources.shosai.dev/standardebooks/
```

The export holds only the works with an edition from that source, each with
only that source's editions. It fails when a work that source started and
another source joined is missing from `--before`, and when a source ID is
unknown. Pass `--thumbnails` with the directory of the covers the database
names as `thumbnails/<sha1>.jpg`: the export copies each cover its editions
use into the revision and lists it in the manifest's `images`.

Keys come back as the profile writes them: an author key that is not a URI
as its encoded identifier, and an edition as its whole identifier,
`source:` and the encoded key. The comparison maps both back.

A reader keeps what the catalog database's columns cannot hold in two tables
of its own: the catalog's ID, its title and a fingerprint of the address its
manifest came from, and for each edition its conversion, its other addresses
in order, and whether its link hands over the file rather than selling or
lending it. The catalog's ID and the fingerprint are hashes that keep neither
the catalog's address nor the manifest's, so a key in either is not stored
there. The links a catalog's publications give, such as each edition's
address and cover, are stored as they resolve.

## Four documents make a catalog

```text
descriptor.json            at the catalog's address
  └─ #manifest link ─▶ revisions/<n>/manifest.json
                         ├─ #vocabulary ─▶ vocabulary.json        (at most one)
                         ├─ #publications ─▶ publications/<k>.json (one or more)
                         └─ images ─▶ covers named by a relative address
```

| Document | Schema | What it holds |
|---|---|---|
| Descriptor | [`descriptor.schema.json`](catalog-profile/descriptor.schema.json) | The catalog's title, `conformsTo` naming the profile, and a link whose `rel` is `…/1#manifest`. It is not an OPDS feed. |
| Manifest | [`manifest.schema.json`](catalog-profile/manifest.schema.json) | The revision, and every file with its role, size and SHA-256 before transport compression. |
| Vocabulary | [`vocabulary.schema.json`](catalog-profile/vocabulary.schema.json) | The sources, browse categories and genre values that publications name by ID. |
| Publications | [`publications.schema.json`](catalog-profile/publications.schema.json) | OPDS 2.0 publications, one for each work, with no `next` chain. |

A reader recognizes a descriptor by its metadata's `conformsTo`, whatever
media type the server sends, and before it tries the document as a feed.
A valid OPDS 2.0 feed with no descriptor is a live catalog, whether or not
it has a `next` link.

## Rules OPDS 2.0 does not have

- **Stable identifiers.** Every publication has `metadata.identifier`, and
  every edition, which is an acquisition link, has `…/1#identifier` in its
  `properties`. Both are URIs that stay the same from one revision to the
  next, and both are unique within the catalog. A snapshot that lacks one is
  not imported. An identifier is an RFC 3986 URI.
- **Two kinds of identifier.** A catalog keeps a native identifier exactly
  as its publisher wrote it, and nothing decodes it. Shōsai's own catalogs
  export keys from today's catalog database, such as the author key
  `gutenberg:A lady`, which are not all URIs. Every such key is encoded,
  whatever it holds: the prefix stays, and the rest is percent-encoded as
  UTF-8 wherever RFC 3986 does not allow the character in a path, `%`
  included. So `gutenberg:A lady` becomes `gutenberg:A%20lady`, and
  `gutenberg:A%20B` becomes `gutenberg:A%2520B`. Percent-decoding gives the
  key back exactly. `identifier_for` and `key_for` in the validator
  implement the rule.
- **Values the catalog stores as they are.** A language is one
  well-formed BCP 47 tag, private-use and grandfathered tags included, or a
  list of tags for a text in several languages, never tags joined in one
  string: today's `de; en` is `["de", "en"]`. A series position is a
  positive integer, and `released` is a real calendar date.
- **Limits.** Each file and each image is at most 24 MiB, and the files
  together are at most
  512 MiB. A reader verifies each file's size and SHA-256 against the
  manifest before importing any of it, and refuses a manifest whose
  declared sizes already exceed a limit before downloading anything. The
  publisher's validator also verifies every image the manifest lists; a
  reader fetches an image only when it shows it, never with an update.
- **Paths.** Every manifest path is relative to the manifest and stays
  under its directory: segments of letters, digits, `_`, `-` and `.`, none
  starting with `.`.
- **Unknown fields are skipped.** A field added later without changing an
  older one's meaning stays in version 1. A change an older reader would
  misread starts `https://shosai.dev/ns/catalog/2`.

## Added fields

Every name below is written in full as `https://shosai.dev/ns/catalog/1#`
followed by the name. Standard OPDS 2.0 carries the rest of a record: title,
`sortAs`, authors, language, description, subjects, series and position
(`belongsTo.series`), and each edition's address, media type (`type`), label
(`title`), language and size.

| Field | Where | Value |
|---|---|---|
| `genre`, `audience` | Publication metadata | IDs of vocabulary genres of that kind |
| `primaryGenre` | Publication metadata | One of the work's `genre` IDs |
| `form` | Publication metadata | The ID of a vocabulary genre of kind `form` |
| `category` | Publication metadata | IDs of vocabulary categories |
| `readingEase` | Publication metadata | A rounded Flesch score; may fall outside 0–100 |
| `wordCount` | Publication metadata | A positive integer |
| `summary` | Publication metadata | The source's summary as published |
| `released`, `releasedBy` | Publication metadata | A `YYYY-MM-DD` date and the source ID that released it; `releasedBy` needs `released` |
| `alsoIn` | Publication metadata | `[{"catalog": <descriptor address>, "edition": <edition identifier>}]`: the same work in another Shōsai catalog |
| `reading`, `readingOrderName`, `birthYear`, `deathYear` | An author object | Kana reading, name in reading order, life years; years before the common era are negative |
| `identifier` | Edition `properties` | Required; see above |
| `title` | Edition `properties` | The edition's own title, when it differs from the work's |
| `cover` | Edition `properties` | An absolute URL, or a path listed in the manifest's `images` |
| `rights` | Edition `properties` | The rights line shown for the edition |
| `source`, `sourcePage` | Edition `properties` | The vocabulary source that published it and its page there |
| `sha256` | Edition `properties` | The file's SHA-256, when known |
| `conversion` | Edition `properties` | The conversion the file needs before it reads, such as `aozora-xhtml-v2` |
| `alternate` | Edition `properties` | Other URLs that serve the same bytes, tried in order when the first does not answer |
| `manifest` | Descriptor link `rel` | The link to the snapshot's manifest |
| `vocabulary`, `publications` | Manifest file `rel` | Each file's role |

A reader that does not know `conversion`'s value lists the edition as a
format it cannot read. A shared work appears in each catalog under the same
publication identifier, with only that catalog's editions and that source's
own title and description.

## Fixtures

The fixtures in
[`packages/shosai_core/test/fixtures/catalog_profile`](../packages/shosai_core/test/fixtures/catalog_profile)
are checked by `make test-scripts` and the core package's tests.

- `snapshots/gutenberg` and `snapshots/standardebooks` share one work under
  one identifier, each with its own title and description; the first
  points to the second's edition with `alsoIn`.
- `snapshots/aozora` has an edition with `conversion` and an author with
  a kana reading.
- `descriptor.json` opens as an indexed catalog;
  `descriptor_other_profile.json` is refused.
- `feed_with_profile_fields.json` is a valid OPDS feed with profile fields,
  no descriptor and no `next` link, and opens as a live catalog.
- `invalid/` holds a publication and an edition without identifiers, and
  manifests that name another profile, exceed the file limit or leave their
  directory.
