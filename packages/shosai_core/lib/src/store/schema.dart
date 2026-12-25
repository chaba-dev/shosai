/// The Dart core's SQLite schema, as ordered migrations.
///
/// Written fresh for the Dart core (RFD 12, M3.0): databases written by the
/// retired Rust core are not migrated. Append a migration for every change;
/// never edit one that has merged.
library;

import 'store.dart';

/// Every migration, oldest first.
const schemaMigrations = <Migration>[
  Migration(1, 'preferences', '''
CREATE TABLE preferences (
    key        TEXT PRIMARY KEY NOT NULL,
    value      TEXT NOT NULL,
    updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
) STRICT;
'''),
  Migration(2, 'library', '''
CREATE TABLE books (
    id            INTEGER PRIMARY KEY,
    title         TEXT NOT NULL
                  CHECK (length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    author        TEXT
                  CHECK (author IS NULL OR length(CAST(author AS BLOB)) BETWEEN 1 AND 4096),
    format        TEXT NOT NULL CHECK (format IN ('epub', 'pdf')),
    file_path     TEXT NOT NULL UNIQUE
                  CHECK (length(CAST(file_path AS BLOB)) BETWEEN 1 AND 16384),
    storage_kind  TEXT NOT NULL CHECK (storage_kind IN ('referenced', 'managed')),
    original_path TEXT NOT NULL
                  CHECK (length(CAST(original_path AS BLOB)) BETWEEN 1 AND 16384),
    content_hash  TEXT NOT NULL UNIQUE
                  CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    file_size     INTEGER NOT NULL CHECK (file_size >= 0),
    cover         BLOB CHECK (cover IS NULL OR length(cover) BETWEEN 1 AND 524288),
    progress      REAL NOT NULL DEFAULT 0 CHECK (progress >= 0 AND progress <= 1),
    date_added    TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    last_read     TEXT
) STRICT;

CREATE INDEX books_library_order_idx
    ON books(last_read DESC, date_added DESC, id DESC);
CREATE INDEX books_format_library_order_idx
    ON books(format, last_read DESC, date_added DESC, id DESC);

-- A removed book's private copy whose deletion has not finished yet.
CREATE TABLE managed_file_deletion_debt (
    file_path   TEXT PRIMARY KEY NOT NULL
                CHECK (length(CAST(file_path AS BLOB)) BETWEEN 1 AND 16384),
    managed_dir TEXT NOT NULL
                CHECK (length(CAST(managed_dir AS BLOB)) BETWEEN 1 AND 16384),
    created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    retry_count INTEGER NOT NULL DEFAULT 0 CHECK (retry_count >= 0)
) STRICT;
'''),
  Migration(3, 'reading state', '''
-- Where the reader left each book. Keyed by content, so it survives removing
-- and re-importing the book.
CREATE TABLE reading_state (
    content_hash    TEXT PRIMARY KEY NOT NULL
                    CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    unit            INTEGER NOT NULL CHECK (unit >= 0),
    location_offset INTEGER CHECK (location_offset IS NULL OR location_offset >= 0),
    zoom            REAL NOT NULL CHECK (zoom > 0 AND zoom <= 1e300),
    updated_at      TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
) STRICT, WITHOUT ROWID;
'''),
  Migration(4, 'bookmarks', '''
-- Point bookmarks, keyed by content like the reading state. AUTOINCREMENT
-- keeps a deleted bookmark's id from being reused, so a late request for it
-- cannot reach a newer bookmark.
CREATE TABLE bookmarks (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    content_hash    TEXT NOT NULL
                    CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    unit            INTEGER NOT NULL CHECK (unit >= 0),
    location_offset INTEGER CHECK (location_offset IS NULL OR location_offset >= 0),
    title           TEXT CHECK (title IS NULL OR length(CAST(title AS BLOB)) <= 4096),
    note            TEXT CHECK (note IS NULL OR length(CAST(note AS BLOB)) <= 65536),
    color           TEXT NOT NULL DEFAULT 'yellow'
                    CHECK (length(CAST(color AS BLOB)) BETWEEN 1 AND 64),
    created_at      TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
) STRICT;

CREATE INDEX bookmarks_book_order_idx
    ON bookmarks(content_hash, unit, coalesce(location_offset, 0), created_at, id);
'''),
  Migration(5, 'annotations', '''
-- A work that annotations belong to. Its versions are the contents (by hash)
-- it has been read in; annotations made on one version resolve against the
-- others by quote (RFD 16).
CREATE TABLE annotation_documents (
    id     TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    format TEXT NOT NULL CHECK (format IN ('epub', 'pdf')),
    UNIQUE (id, format)
) STRICT;

CREATE TABLE annotation_document_versions (
    id                         TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    document_id                TEXT NOT NULL,
    format                     TEXT NOT NULL CHECK (format IN ('epub', 'pdf')),
    content_hash               TEXT NOT NULL UNIQUE
                               CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    -- The book's title when this version was first annotated, to describe it
    -- after the book is gone.
    title                      TEXT NOT NULL
                               CHECK (length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    associated_from_version_id TEXT REFERENCES annotation_document_versions(id),
    associated_at              TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    UNIQUE (id, format),
    FOREIGN KEY (document_id, format) REFERENCES annotation_documents(id, format)
) STRICT;

CREATE INDEX annotation_document_versions_document_idx
    ON annotation_document_versions(document_id);

CREATE TABLE annotations (
    id                    TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    -- The version whose text and geometry the anchor was captured from; the
    -- annotation has that version's format.
    version_id            TEXT NOT NULL,
    format                TEXT NOT NULL CHECK (format IN ('epub', 'pdf')),
    anchor_version        INTEGER NOT NULL CHECK (anchor_version = 1),
    original_quote        TEXT CHECK (original_quote IS NULL OR length(original_quote) <= 65536),
    normalization_profile TEXT CHECK (normalization_profile IS NULL
                                      OR normalization_profile = 'shosai-quote-v1'),
    normalized_exact      TEXT CHECK (normalized_exact IS NULL
                                      OR length(normalized_exact) BETWEEN 1 AND 65536),
    normalized_prefix     TEXT CHECK (normalized_prefix IS NULL OR length(normalized_prefix) <= 32),
    normalized_suffix     TEXT CHECK (normalized_suffix IS NULL OR length(normalized_suffix) <= 32),
    color                 TEXT NOT NULL
                          CHECK (color IN ('yellow', 'green', 'blue', 'pink', 'purple')),
    body                  TEXT CHECK (body IS NULL OR length(body) <= 65536),
    source_system         TEXT CHECK (source_system IS NULL
                                      OR length(CAST(source_system AS BLOB)) BETWEEN 1 AND 256),
    source_id             TEXT CHECK (source_id IS NULL
                                      OR length(CAST(source_id AS BLOB)) BETWEEN 1 AND 4096),
    epub_spine_index      INTEGER CHECK (epub_spine_index IS NULL OR epub_spine_index >= 0),
    epub_resource_path    TEXT CHECK (epub_resource_path IS NULL
                                      OR length(CAST(epub_resource_path AS BLOB)) BETWEEN 1 AND 4096),
    epub_scalar_start     INTEGER CHECK (epub_scalar_start IS NULL OR epub_scalar_start >= 0),
    epub_scalar_end       INTEGER,
    pdf_page              INTEGER CHECK (pdf_page IS NULL OR pdf_page >= 0),
    pdf_char_start        INTEGER CHECK (pdf_char_start IS NULL OR pdf_char_start >= 0),
    pdf_char_end          INTEGER,
    -- Little-endian float32 (left, top, right, bottom) quadruples in page space.
    pdf_rectangles        BLOB CHECK (pdf_rectangles IS NULL
                                      OR (length(pdf_rectangles) BETWEEN 16 AND 262144
                                          AND length(pdf_rectangles) % 16 = 0)),
    created_at            TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    modified_at           TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    deleted_at            TEXT,
    -- A CHECK that evaluates to NULL passes, so nullable columns are tested
    -- with IS NOT NULL before they are compared.
    CHECK (
        (format = 'epub'
         AND epub_spine_index IS NOT NULL AND epub_resource_path IS NOT NULL
         AND epub_scalar_start IS NOT NULL AND epub_scalar_end IS NOT NULL
         AND epub_scalar_end > epub_scalar_start
         AND normalized_exact IS NOT NULL
         AND pdf_page IS NULL AND pdf_char_start IS NULL AND pdf_char_end IS NULL
         AND pdf_rectangles IS NULL)
        OR
        (format = 'pdf'
         AND pdf_page IS NOT NULL AND pdf_rectangles IS NOT NULL
         AND epub_spine_index IS NULL AND epub_resource_path IS NULL
         AND epub_scalar_start IS NULL AND epub_scalar_end IS NULL
         AND ((pdf_char_start IS NULL AND pdf_char_end IS NULL AND normalized_exact IS NULL)
              OR (pdf_char_start IS NOT NULL AND pdf_char_end IS NOT NULL
                  AND pdf_char_end > pdf_char_start AND normalized_exact IS NOT NULL)))
    ),
    CHECK (
        (normalization_profile IS NULL AND normalized_exact IS NULL
         AND normalized_prefix IS NULL AND normalized_suffix IS NULL AND original_quote IS NULL)
        OR
        (normalization_profile IS NOT NULL AND normalized_exact IS NOT NULL
         AND normalized_prefix IS NOT NULL AND normalized_suffix IS NOT NULL)
    ),
    CHECK (source_id IS NULL OR source_system IS NOT NULL),
    FOREIGN KEY (version_id, format) REFERENCES annotation_document_versions(id, format)
) STRICT;

CREATE INDEX annotations_version_live_idx
    ON annotations(version_id, deleted_at, created_at, id);
'''),
  Migration(6, 'page and book notes', '''
-- Page notes and book notes are annotations too (RFD 16, Notes and search): a
-- page note is anchored at a place (an EPUB spine item's scalar offset or a
-- PDF page) and a book note at nothing. Neither has a color or a quote, and
-- both have a note. SQLite cannot change a table's CHECK, so the table is
-- rebuilt with the same rows, all highlights.
CREATE TABLE annotations_v6 (
    id                    TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    version_id            TEXT NOT NULL,
    format                TEXT NOT NULL CHECK (format IN ('epub', 'pdf')),
    kind                  TEXT NOT NULL CHECK (kind IN ('highlight', 'page', 'book')),
    anchor_version        INTEGER NOT NULL CHECK (anchor_version = 1),
    original_quote        TEXT CHECK (original_quote IS NULL OR length(original_quote) <= 65536),
    normalization_profile TEXT CHECK (normalization_profile IS NULL
                                      OR normalization_profile = 'shosai-quote-v1'),
    normalized_exact      TEXT CHECK (normalized_exact IS NULL
                                      OR length(normalized_exact) BETWEEN 1 AND 65536),
    normalized_prefix     TEXT CHECK (normalized_prefix IS NULL OR length(normalized_prefix) <= 32),
    normalized_suffix     TEXT CHECK (normalized_suffix IS NULL OR length(normalized_suffix) <= 32),
    color                 TEXT CHECK (color IS NULL
                                      OR color IN ('yellow', 'green', 'blue', 'pink', 'purple')),
    body                  TEXT CHECK (body IS NULL OR length(body) <= 65536),
    source_system         TEXT CHECK (source_system IS NULL
                                      OR length(CAST(source_system AS BLOB)) BETWEEN 1 AND 256),
    source_id             TEXT CHECK (source_id IS NULL
                                      OR length(CAST(source_id AS BLOB)) BETWEEN 1 AND 4096),
    epub_spine_index      INTEGER CHECK (epub_spine_index IS NULL OR epub_spine_index >= 0),
    epub_resource_path    TEXT CHECK (epub_resource_path IS NULL
                                      OR length(CAST(epub_resource_path AS BLOB)) BETWEEN 1 AND 4096),
    -- A highlight's range, or a page note's place (start alone).
    epub_scalar_start     INTEGER CHECK (epub_scalar_start IS NULL OR epub_scalar_start >= 0),
    epub_scalar_end       INTEGER,
    pdf_page              INTEGER CHECK (pdf_page IS NULL OR pdf_page >= 0),
    pdf_char_start        INTEGER CHECK (pdf_char_start IS NULL OR pdf_char_start >= 0),
    pdf_char_end          INTEGER,
    -- Little-endian float32 (left, top, right, bottom) quadruples in page space.
    pdf_rectangles        BLOB CHECK (pdf_rectangles IS NULL
                                      OR (length(pdf_rectangles) BETWEEN 16 AND 262144
                                          AND length(pdf_rectangles) % 16 = 0)),
    created_at            TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    modified_at           TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    deleted_at            TEXT,
    -- A CHECK that evaluates to NULL passes, so nullable columns are tested
    -- with IS NOT NULL before they are compared.
    CHECK (
        (kind = 'highlight' AND color IS NOT NULL
         AND ((format = 'epub'
               AND epub_spine_index IS NOT NULL AND epub_resource_path IS NOT NULL
               AND epub_scalar_start IS NOT NULL AND epub_scalar_end IS NOT NULL
               AND epub_scalar_end > epub_scalar_start
               AND normalized_exact IS NOT NULL
               AND pdf_page IS NULL AND pdf_char_start IS NULL AND pdf_char_end IS NULL
               AND pdf_rectangles IS NULL)
              OR
              (format = 'pdf'
               AND pdf_page IS NOT NULL AND pdf_rectangles IS NOT NULL
               AND epub_spine_index IS NULL AND epub_resource_path IS NULL
               AND epub_scalar_start IS NULL AND epub_scalar_end IS NULL
               AND ((pdf_char_start IS NULL AND pdf_char_end IS NULL AND normalized_exact IS NULL)
                    OR (pdf_char_start IS NOT NULL AND pdf_char_end IS NOT NULL
                        AND pdf_char_end > pdf_char_start AND normalized_exact IS NOT NULL)))))
        OR
        (kind IN ('page', 'book') AND color IS NULL
         AND body IS NOT NULL AND length(body) > 0
         AND normalization_profile IS NULL
         AND epub_scalar_end IS NULL AND pdf_char_start IS NULL AND pdf_char_end IS NULL
         AND pdf_rectangles IS NULL
         AND ((kind = 'book'
               AND epub_spine_index IS NULL AND epub_resource_path IS NULL
               AND epub_scalar_start IS NULL AND pdf_page IS NULL)
              OR
              (kind = 'page' AND format = 'epub'
               AND epub_spine_index IS NOT NULL AND epub_scalar_start IS NOT NULL
               AND pdf_page IS NULL)
              OR
              (kind = 'page' AND format = 'pdf'
               AND pdf_page IS NOT NULL AND epub_spine_index IS NULL
               AND epub_resource_path IS NULL AND epub_scalar_start IS NULL)))
    ),
    CHECK (
        (normalization_profile IS NULL AND normalized_exact IS NULL
         AND normalized_prefix IS NULL AND normalized_suffix IS NULL AND original_quote IS NULL)
        OR
        (normalization_profile IS NOT NULL AND normalized_exact IS NOT NULL
         AND normalized_prefix IS NOT NULL AND normalized_suffix IS NOT NULL)
    ),
    CHECK (source_id IS NULL OR source_system IS NOT NULL),
    FOREIGN KEY (version_id, format) REFERENCES annotation_document_versions(id, format)
) STRICT;

INSERT INTO annotations_v6 (id, version_id, format, kind, anchor_version,
    original_quote, normalization_profile, normalized_exact, normalized_prefix,
    normalized_suffix, color, body, source_system, source_id,
    epub_spine_index, epub_resource_path, epub_scalar_start, epub_scalar_end,
    pdf_page, pdf_char_start, pdf_char_end, pdf_rectangles,
    created_at, modified_at, deleted_at)
  SELECT id, version_id, format, 'highlight', anchor_version,
    original_quote, normalization_profile, normalized_exact, normalized_prefix,
    normalized_suffix, color, body, source_system, source_id,
    epub_spine_index, epub_resource_path, epub_scalar_start, epub_scalar_end,
    pdf_page, pdf_char_start, pdf_char_end, pdf_rectangles,
    created_at, modified_at, deleted_at
  FROM annotations ORDER BY rowid;

DROP TABLE annotations;
ALTER TABLE annotations_v6 RENAME TO annotations;

CREATE INDEX annotations_version_live_idx
    ON annotations(version_id, deleted_at, created_at, id);
'''),
  Migration(7, 'book texts', '''
-- Each book's text as library search reads it, saved the first time the book
-- is searched so later searches need not open it. Keyed by content like the
-- reading state; text_version names the extraction that produced it, and a
-- book whose extraction changed is read again.
CREATE TABLE book_texts (
    content_hash TEXT PRIMARY KEY NOT NULL
                 CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    text_version TEXT NOT NULL CHECK (length(CAST(text_version AS BLOB)) BETWEEN 1 AND 256),
    unit_count   INTEGER NOT NULL CHECK (unit_count >= 0),
    -- UTF-8 bytes of the text kept, at most what one search covers.
    text_bytes   INTEGER NOT NULL CHECK (text_bytes BETWEEN 0 AND 8388608),
    -- Whether the book has more text than was kept.
    truncated    INTEGER NOT NULL CHECK (truncated IN (0, 1)),
    indexed_at   TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
) STRICT, WITHOUT ROWID;

-- One unit's text, zlib-compressed UTF-8. Units without text have no row.
CREATE TABLE book_text_units (
    content_hash TEXT NOT NULL REFERENCES book_texts(content_hash) ON DELETE CASCADE,
    unit         INTEGER NOT NULL CHECK (unit >= 0),
    text         BLOB NOT NULL CHECK (length(text) BETWEEN 1 AND 16777216),
    PRIMARY KEY (content_hash, unit)
) STRICT;
'''),
  Migration(8, 'bookmark notes become page notes', '''
-- Bookmarks are places without notes (RFD 16, Notes and search): each
-- bookmark note becomes a page note where the bookmark is, and the bookmark
-- stays. A content without an annotation document gets one, described by
-- its library book. A note whose content is in neither waits in
-- pending_bookmark_notes until a book with that content is imported and says
-- its format; the bookmark itself was kept too. An EPUB bookmark never recorded its chapter's path, so its note
-- follows the spine index alone.
CREATE TEMP TABLE noted_contents AS
  SELECT DISTINCT b.content_hash, k.format, k.title
  FROM bookmarks b JOIN books k ON k.content_hash = b.content_hash
  WHERE b.note IS NOT NULL AND length(b.note) > 0
    AND NOT EXISTS (SELECT 1 FROM annotation_document_versions v
                    WHERE v.content_hash = b.content_hash);
ALTER TABLE noted_contents ADD COLUMN document_id TEXT;
ALTER TABLE noted_contents ADD COLUMN version_id TEXT;
UPDATE noted_contents SET document_id = $_uuid, version_id = $_uuid;

INSERT INTO annotation_documents (id, format)
  SELECT document_id, format FROM noted_contents;
INSERT INTO annotation_document_versions
    (id, document_id, format, content_hash, title)
  SELECT version_id, document_id, format, content_hash, title
  FROM noted_contents;
DROP TABLE noted_contents;

INSERT INTO annotations (id, version_id, format, kind, anchor_version, body,
    epub_spine_index, epub_scalar_start, pdf_page, created_at, modified_at)
  SELECT $_uuid, v.id, v.format, 'page', 1, b.note,
    CASE v.format WHEN 'epub' THEN b.unit END,
    CASE v.format WHEN 'epub' THEN coalesce(b.location_offset, 0) END,
    CASE v.format WHEN 'pdf' THEN b.unit END,
    b.created_at, b.created_at
  FROM bookmarks b
  JOIN annotation_document_versions v ON v.content_hash = b.content_hash
  WHERE b.note IS NOT NULL AND length(b.note) > 0
  ORDER BY b.id;

CREATE TABLE pending_bookmark_notes (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    content_hash    TEXT NOT NULL
                    CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    unit            INTEGER NOT NULL CHECK (unit >= 0),
    location_offset INTEGER CHECK (location_offset IS NULL OR location_offset >= 0),
    note            TEXT NOT NULL CHECK (length(CAST(note AS BLOB)) BETWEEN 1 AND 65536),
    created_at      TEXT NOT NULL
) STRICT;
CREATE INDEX pending_bookmark_notes_content_idx
    ON pending_bookmark_notes(content_hash, id);
INSERT INTO pending_bookmark_notes
    (content_hash, unit, location_offset, note, created_at)
  SELECT b.content_hash, b.unit, b.location_offset, b.note, b.created_at
  FROM bookmarks b
  WHERE b.note IS NOT NULL AND length(b.note) > 0
    AND NOT EXISTS (SELECT 1 FROM annotation_document_versions v
                    WHERE v.content_hash = b.content_hash)
  ORDER BY b.id;

ALTER TABLE bookmarks DROP COLUMN note;
'''),
  Migration(9, 'device library locations', '''
-- No credentials or portable paths: these rows describe this device only.
CREATE TABLE library_locations (
    id TEXT PRIMARY KEY NOT NULL CHECK (length(id) BETWEEN 1 AND 1024),
    label TEXT NOT NULL CHECK (length(label) BETWEEN 1 AND 1024),
    generation INTEGER NOT NULL DEFAULT 1,
    removed INTEGER NOT NULL DEFAULT 0 CHECK (removed IN (0, 1))
) STRICT;
CREATE TABLE book_locators (
    content_hash TEXT NOT NULL REFERENCES books(content_hash) ON DELETE CASCADE,
    location_id TEXT NOT NULL REFERENCES library_locations(id),
    locator_key TEXT NOT NULL CHECK (length(locator_key) BETWEEN 1 AND 16384),
    failure TEXT CHECK (failure IN ('offline', 'revoked', 'missing')),
    PRIMARY KEY (content_hash, location_id, locator_key)
) STRICT;
CREATE INDEX book_locators_location_idx ON book_locators(location_id);
'''),
  Migration(10, 'device book file cache', '''
CREATE TABLE book_file_cache (
    content_hash TEXT PRIMARY KEY NOT NULL REFERENCES books(content_hash) ON DELETE CASCADE,
    format TEXT NOT NULL CHECK (format IN ('epub', 'pdf')),
    size INTEGER NOT NULL CHECK (size BETWEEN 0 AND 536870912),
    kept INTEGER NOT NULL CHECK (kept IN (0, 1)),
    accessed INTEGER NOT NULL CHECK (accessed > 0)
) STRICT;
CREATE INDEX book_file_cache_lru_idx ON book_file_cache(kept, accessed);
'''),
  Migration(11, 'source discovery and admissions', '''
CREATE TABLE library_source_files (
    location_id TEXT NOT NULL REFERENCES library_locations(id),
    locator_key TEXT NOT NULL,
    name TEXT NOT NULL,
    size INTEGER,
    revision TEXT,
    PRIMARY KEY (location_id, locator_key)
) STRICT;
CREATE TABLE library_source_admissions (
    location_id TEXT NOT NULL REFERENCES library_locations(id),
    locator_key TEXT NOT NULL,
    content_hash TEXT NOT NULL REFERENCES books(content_hash) ON DELETE CASCADE,
    size INTEGER,
    revision TEXT,
    PRIMARY KEY (location_id, locator_key)
) STRICT;
'''),
  Migration(12, 'hidden source files', '''
-- A source file whose book was removed from the library. Removing deletes the
-- book and, with it, the file's admission, so a scan would offer the file
-- again; this row keeps it off the shelf while its bytes are unchanged. No
-- foreign key to books: the row outlives the book, and the file's bytes are
-- never deleted (RFD 12, outcome 6). Cleared when the file changes or goes,
-- or when its content is admitted again.
CREATE TABLE library_hidden_source_files (
    location_id  TEXT NOT NULL REFERENCES library_locations(id),
    locator_key  TEXT NOT NULL,
    content_hash TEXT NOT NULL
                 CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    size         INTEGER,
    revision     TEXT,
    hidden_at    TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    PRIMARY KEY (location_id, locator_key)
) STRICT;
CREATE INDEX library_hidden_source_files_content_idx
    ON library_hidden_source_files(content_hash);
'''),
  Migration(13, 'source file previews', '''
-- What an unopened source file's own contents say about it, read through
-- byte ranges so the shelf can show its cover, title and author. Not a book
-- identity: the row names a device-local locator and the size and revision
-- it was read at, and is forgotten when the file changes or goes, when its
-- connection's catalog is cleared, or once its content is admitted. A row
-- without title, author or cover records a file that was read and gave none,
-- so it is not read again while it is unchanged.
CREATE TABLE library_source_previews (
    location_id TEXT NOT NULL REFERENCES library_locations(id),
    locator_key TEXT NOT NULL,
    size        INTEGER,
    revision    TEXT,
    title       TEXT
                CHECK (title IS NULL OR length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    author      TEXT
                CHECK (author IS NULL OR length(CAST(author AS BLOB)) BETWEEN 1 AND 4096),
    cover       BLOB CHECK (cover IS NULL OR length(cover) BETWEEN 1 AND 524288),
    PRIMARY KEY (location_id, locator_key)
) STRICT;
'''),
  Migration(14, 'PDF reading height', '''
ALTER TABLE reading_state ADD COLUMN pdf_y REAL
    CHECK (pdf_y IS NULL OR (pdf_y >= 0 AND pdf_y <= 1e300));
'''),
  Migration(15, 'PDF horizontal reading anchor', '''
ALTER TABLE reading_state ADD COLUMN pdf_x REAL
    CHECK (pdf_x IS NULL OR (pdf_x >= 0 AND pdf_x <= 1e300));
'''),
  Migration(16, 'per-paper PDF fit', '''
ALTER TABLE reading_state ADD COLUMN pdf_fit TEXT
    CHECK (pdf_fit IS NULL OR pdf_fit IN ('columns', 'fitWidth', 'fitPage'));
'''),
  Migration(17, 'reversible edition shelf', '''
ALTER TABLE books ADD COLUMN publication_metadata TEXT;
ALTER TABLE books ADD COLUMN display_name TEXT;
ALTER TABLE library_source_previews ADD COLUMN publication_metadata TEXT;
-- Cached previews predate publication facts; reread them through the existing
-- bounded background preview pass. No source file or user record is removed.
DELETE FROM library_source_previews;
CREATE TABLE shelf_editions (
    id TEXT PRIMARY KEY NOT NULL,
    preferred_key TEXT
) STRICT;
CREATE TABLE shelf_members (
    file_key TEXT PRIMARY KEY NOT NULL,
    edition_id TEXT NOT NULL REFERENCES shelf_editions(id),
    manual INTEGER NOT NULL DEFAULT 0 CHECK (manual IN (0, 1))
) STRICT;
CREATE INDEX shelf_members_edition_idx ON shelf_members(edition_id);
CREATE TABLE annotation_projections (
    annotation_id TEXT NOT NULL REFERENCES annotations(id),
    target_hash TEXT NOT NULL,
    resolver TEXT NOT NULL,
    resolution TEXT NOT NULL CHECK (resolution IN ('recovered', 'ambiguous', 'orphaned')),
    fragments TEXT NOT NULL,
    PRIMARY KEY(annotation_id, target_hash, resolver)
) STRICT;
'''),
  Migration(18, 'edition source folder evidence', '''
ALTER TABLE library_source_files ADD COLUMN folder_name TEXT;
ALTER TABLE books ADD COLUMN source_folder TEXT;
'''),
  Migration(19, 'book protection', '''
ALTER TABLE books ADD COLUMN protection TEXT NOT NULL DEFAULT 'none'
    CHECK (protection IN ('none', 'drm', 'password'));
ALTER TABLE books ADD COLUMN protection_checked INTEGER NOT NULL DEFAULT 0
    CHECK (protection_checked IN (0, 1));
ALTER TABLE library_source_previews ADD COLUMN protection TEXT NOT NULL DEFAULT 'none'
    CHECK (protection IN ('none', 'drm', 'password'));
-- Cached previews predate DRM inspection; the bounded preview pass rereads them.
DELETE FROM library_source_previews;
'''),
  Migration(20, 'versioned annotation fingerprints', '''
-- An annotated version's content_hash is its content fingerprint; the
-- fingerprint names its algorithm and version beside it, like the anchor
-- version and normalization profile (RFD 16, anchor contract version 1).
-- Version 1 is the lowercase hexadecimal SHA-256 of the file's bytes, which
-- every existing hash already is, so existing rows take it as they are.
ALTER TABLE annotation_document_versions ADD COLUMN fingerprint_algorithm TEXT
    NOT NULL DEFAULT 'sha256' CHECK (fingerprint_algorithm = 'sha256');
ALTER TABLE annotation_document_versions ADD COLUMN fingerprint_version INTEGER
    NOT NULL DEFAULT 1 CHECK (fingerprint_version = 1);
'''),
  Migration(21, 'removed contents', '''
-- Content the reader removed from the library. A removal sticks by content
-- (RFD 12, outcome 6): a source file with these bytes, at any key or
-- revision and in any connection, stays off the shelf as a hidden file. A
-- listed file that may be this content is offered only once its bytes are
-- read and differ; the size, when known, only narrows which files are read.
-- No foreign key to books: the row outlives the book. Cleared when the
-- content is in the library again.
CREATE TABLE library_removed_contents (
    content_hash TEXT PRIMARY KEY NOT NULL
                 CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    size         INTEGER CHECK (size IS NULL OR size >= 0),
    removed_at   TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
) STRICT;
CREATE INDEX library_removed_contents_size_idx ON library_removed_contents(size);
-- Hidden files name content removed before this record existed. Their listed
-- size is the content's size when every valid size reported for it agrees;
-- otherwise it is unknown.
INSERT INTO library_removed_contents (content_hash, size, removed_at)
SELECT content_hash,
       CASE WHEN count(DISTINCT CASE WHEN size >= 0 THEN size END) = 1
            THEN max(CASE WHEN size >= 0 THEN size END) END,
       min(hidden_at)
FROM library_hidden_source_files h
WHERE NOT EXISTS (SELECT 1 FROM books b WHERE b.content_hash = h.content_hash)
GROUP BY content_hash;
-- A hidden file the reader offered again. It alone is offered at this key
-- while its bytes are this content; other copies stay hidden. Cleared when
-- the content is in the library again or the key is no longer listed.
CREATE TABLE library_unhidden_source_files (
    location_id  TEXT NOT NULL REFERENCES library_locations(id),
    locator_key  TEXT NOT NULL,
    content_hash TEXT NOT NULL
                 CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    PRIMARY KEY (location_id, locator_key)
) STRICT;
CREATE INDEX library_unhidden_source_files_content_idx
    ON library_unhidden_source_files(content_hash);
-- The content hash of a listed file's bytes, once read or reported by its
-- provider at its listed size and revision; null until then.
ALTER TABLE library_source_files ADD COLUMN content_hash TEXT
    CHECK (content_hash IS NULL OR
           (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'));
'''),
  Migration(22, 'comic archives', '''
-- CBZ comics join the library (RFD 10). SQLite cannot change a CHECK, so the
-- tables that name formats are rebuilt with the same rows; foreign keys are
-- off meanwhile, so dropping a parent does not cascade into its children.
CREATE TABLE books_v22 (
    id                   INTEGER PRIMARY KEY,
    title                TEXT NOT NULL
                         CHECK (length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    author               TEXT
                         CHECK (author IS NULL OR length(CAST(author AS BLOB)) BETWEEN 1 AND 4096),
    format               TEXT NOT NULL CHECK (format IN ('epub', 'pdf', 'cbz')),
    file_path            TEXT NOT NULL UNIQUE
                         CHECK (length(CAST(file_path AS BLOB)) BETWEEN 1 AND 16384),
    storage_kind         TEXT NOT NULL CHECK (storage_kind IN ('referenced', 'managed')),
    original_path        TEXT NOT NULL
                         CHECK (length(CAST(original_path AS BLOB)) BETWEEN 1 AND 16384),
    content_hash         TEXT NOT NULL UNIQUE
                         CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    file_size            INTEGER NOT NULL CHECK (file_size >= 0),
    cover                BLOB CHECK (cover IS NULL OR length(cover) BETWEEN 1 AND 524288),
    progress             REAL NOT NULL DEFAULT 0 CHECK (progress >= 0 AND progress <= 1),
    date_added           TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    last_read            TEXT,
    publication_metadata TEXT,
    display_name         TEXT,
    source_folder        TEXT,
    protection           TEXT NOT NULL DEFAULT 'none'
                         CHECK (protection IN ('none', 'drm', 'password')),
    protection_checked   INTEGER NOT NULL DEFAULT 0
                         CHECK (protection_checked IN (0, 1))
) STRICT;
INSERT INTO books_v22 SELECT id, title, author, format, file_path, storage_kind,
    original_path, content_hash, file_size, cover, progress, date_added,
    last_read, publication_metadata, display_name, source_folder, protection,
    protection_checked FROM books;
DROP TABLE books;
ALTER TABLE books_v22 RENAME TO books;
CREATE INDEX books_library_order_idx
    ON books(last_read DESC, date_added DESC, id DESC);
CREATE INDEX books_format_library_order_idx
    ON books(format, last_read DESC, date_added DESC, id DESC);

CREATE TABLE book_file_cache_v22 (
    content_hash TEXT PRIMARY KEY NOT NULL REFERENCES books(content_hash) ON DELETE CASCADE,
    format TEXT NOT NULL CHECK (format IN ('epub', 'pdf', 'cbz')),
    size INTEGER NOT NULL CHECK (size BETWEEN 0 AND 536870912),
    kept INTEGER NOT NULL CHECK (kept IN (0, 1)),
    accessed INTEGER NOT NULL CHECK (accessed > 0)
) STRICT;
INSERT INTO book_file_cache_v22 SELECT content_hash, format, size, kept, accessed
    FROM book_file_cache;
DROP TABLE book_file_cache;
ALTER TABLE book_file_cache_v22 RENAME TO book_file_cache;
CREATE INDEX book_file_cache_lru_idx ON book_file_cache(kept, accessed);

-- A comic's own reading direction, spreads and scrolling; null follows the
-- reader settings (and, for the direction, the book's manga mark).
ALTER TABLE reading_state ADD COLUMN right_to_left INTEGER
    CHECK (right_to_left IN (0, 1));
ALTER TABLE reading_state ADD COLUMN two_pages INTEGER
    CHECK (two_pages IN (0, 1));
ALTER TABLE reading_state ADD COLUMN continuous INTEGER
    CHECK (continuous IN (0, 1));
''', rebuildsReferencedTables: true),
  Migration(23, 'RAR comics', '''
CREATE TABLE books_v23 (
    id                   INTEGER PRIMARY KEY,
    title                TEXT NOT NULL
                         CHECK (length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    author               TEXT
                         CHECK (author IS NULL OR length(CAST(author AS BLOB)) BETWEEN 1 AND 4096),
    format               TEXT NOT NULL CHECK (format IN ('epub', 'pdf', 'cbz', 'cbr')),
    file_path            TEXT NOT NULL UNIQUE
                         CHECK (length(CAST(file_path AS BLOB)) BETWEEN 1 AND 16384),
    storage_kind         TEXT NOT NULL CHECK (storage_kind IN ('referenced', 'managed')),
    original_path        TEXT NOT NULL
                         CHECK (length(CAST(original_path AS BLOB)) BETWEEN 1 AND 16384),
    content_hash         TEXT NOT NULL UNIQUE
                         CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    file_size            INTEGER NOT NULL CHECK (file_size >= 0),
    cover                BLOB CHECK (cover IS NULL OR length(cover) BETWEEN 1 AND 524288),
    progress             REAL NOT NULL DEFAULT 0 CHECK (progress >= 0 AND progress <= 1),
    date_added           TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    last_read            TEXT,
    publication_metadata TEXT,
    display_name         TEXT,
    source_folder        TEXT,
    protection           TEXT NOT NULL DEFAULT 'none'
                         CHECK (protection IN ('none', 'drm', 'password')),
    protection_checked   INTEGER NOT NULL DEFAULT 0
                         CHECK (protection_checked IN (0, 1))
) STRICT;
INSERT INTO books_v23 SELECT id, title, author, format, file_path, storage_kind,
    original_path, content_hash, file_size, cover, progress, date_added,
    last_read, publication_metadata, display_name, source_folder, protection,
    protection_checked FROM books;
DROP TABLE books;
ALTER TABLE books_v23 RENAME TO books;
CREATE INDEX books_library_order_idx
    ON books(last_read DESC, date_added DESC, id DESC);
CREATE INDEX books_format_library_order_idx
    ON books(format, last_read DESC, date_added DESC, id DESC);

CREATE TABLE book_file_cache_v23 (
    content_hash TEXT PRIMARY KEY NOT NULL REFERENCES books(content_hash) ON DELETE CASCADE,
    format TEXT NOT NULL CHECK (format IN ('epub', 'pdf', 'cbz', 'cbr')),
    size INTEGER NOT NULL CHECK (size BETWEEN 0 AND 536870912),
    kept INTEGER NOT NULL CHECK (kept IN (0, 1)),
    accessed INTEGER NOT NULL CHECK (accessed > 0)
) STRICT;
INSERT INTO book_file_cache_v23 SELECT content_hash, format, size, kept, accessed
    FROM book_file_cache;
DROP TABLE book_file_cache;
ALTER TABLE book_file_cache_v23 RENAME TO book_file_cache;
CREATE INDEX book_file_cache_lru_idx ON book_file_cache(kept, accessed);
''', rebuildsReferencedTables: true),
  Migration(24, 'persistent edition paging prototype', '''
-- Derived, rebuildable state; source records and manual decisions stay owners.
CREATE TABLE edition_page_state (
    dirty INTEGER NOT NULL, scope TEXT NOT NULL, all_visible INTEGER NOT NULL,
    book_count INTEGER NOT NULL);
INSERT INTO edition_page_state VALUES(1, '', 0, 0);
CREATE TABLE edition_pages (
    id TEXT PRIMARY KEY, title BLOB, author BLOB, missing_author INTEGER,
    recent TEXT, formats INTEGER, payload TEXT);
CREATE INDEX edition_pages_title ON edition_pages(title, id);
CREATE INDEX edition_pages_author ON edition_pages(missing_author, author, title, id);
CREATE INDEX edition_pages_recent ON edition_pages(recent DESC, title, id);
CREATE TABLE edition_page_files(location TEXT, locator TEXT, id TEXT,
    PRIMARY KEY(location, locator));
CREATE INDEX edition_page_files_id ON edition_page_files(id);
CREATE TABLE edition_page_keys(key TEXT, id TEXT, PRIMARY KEY(key, id));
CREATE INDEX edition_page_keys_id ON edition_page_keys(id);
CREATE TABLE edition_page_search(id TEXT, text TEXT);
CREATE INDEX edition_page_search_id ON edition_page_search(id);
CREATE TABLE edition_page_dirty(location TEXT, locator TEXT,
    PRIMARY KEY(location, locator));
'''),
  Migration(25, 'edition page snapshot generation', '''
ALTER TABLE edition_page_state ADD COLUMN generation INTEGER NOT NULL DEFAULT 0;
'''),
  Migration(26, 'series membership and shelf summaries', '''
ALTER TABLE library_source_previews ADD COLUMN comic_preview INTEGER NOT NULL DEFAULT 0;
CREATE TABLE series_evidence (
    edition_id TEXT NOT NULL, identity TEXT NOT NULL, name TEXT NOT NULL,
    search_name TEXT NOT NULL,
    position TEXT, position_key TEXT, first_title BLOB NOT NULL,
    content_key TEXT NOT NULL, last_read TEXT, finished INTEGER NOT NULL,
    PRIMARY KEY(edition_id, identity)
);
CREATE TABLE series_aliases (identity TEXT PRIMARY KEY, target TEXT NOT NULL);
CREATE TABLE series_chapters (
    series_id TEXT NOT NULL, edition_id TEXT NOT NULL, position TEXT,
    position_key TEXT, missing_position INTEGER NOT NULL, title BLOB NOT NULL,
    content_key TEXT NOT NULL, last_read TEXT, finished INTEGER NOT NULL,
    PRIMARY KEY(series_id, edition_id)
);
CREATE INDEX series_chapters_order ON series_chapters(
    series_id, missing_position, position_key, title, content_key, edition_id);
CREATE TABLE series_cards (
    id TEXT PRIMARY KEY, name TEXT NOT NULL, representative TEXT NOT NULL,
    assigned_count INTEGER NOT NULL, member_count INTEGER NOT NULL,
    finished INTEGER NOT NULL, title BLOB NOT NULL, author BLOB NOT NULL,
    missing_author INTEGER NOT NULL, recent TEXT NOT NULL
);
CREATE INDEX series_cards_title ON series_cards(title, id);
CREATE INDEX series_cards_author ON series_cards(missing_author, author, title, id);
CREATE INDEX series_cards_recent ON series_cards(recent DESC, title, id);
CREATE TABLE series_standalone (
    id TEXT PRIMARY KEY, title BLOB, author BLOB, missing_author INTEGER, recent TEXT
);
CREATE INDEX series_standalone_title ON series_standalone(title, id);
CREATE INDEX series_standalone_author ON series_standalone(missing_author, author, title, id);
CREATE INDEX series_standalone_recent ON series_standalone(recent DESC, title, id);
CREATE TABLE series_generation (value INTEGER NOT NULL);
INSERT INTO series_generation VALUES (-1);
CREATE TRIGGER series_evidence_delete AFTER DELETE ON edition_pages BEGIN
    DELETE FROM series_evidence WHERE edition_id = old.id;
END;
UPDATE edition_page_state SET dirty = 1;
'''),
  Migration(27, 'accepted creator-less series', '''
-- The reader's decisions to group a ComicInfo series name asserted without
-- creators (RFD 24). Kept across rebuilds of the derived series tables.
CREATE TABLE series_accepted (
    identity    TEXT PRIMARY KEY NOT NULL,
    accepted_at TEXT NOT NULL
) STRICT;
-- Rebuild so creator-less evidence, not recorded before, is materialized.
UPDATE edition_page_state SET dirty = 1;
'''),
  Migration(28, 'manual series corrections', '''
-- Names the reader's series decisions keep (RFD 24): series the reader named,
-- with ids 'manual:<uuid>' and members only in series_file_corrections, and
-- ComicInfo series that placements or merges target, so those keep their
-- name once their own books leave the library. creators keeps a ComicInfo
-- series' creators as its books spell them ('' when none), so namesakes stay
-- told apart; NULL for a series the reader named.
CREATE TABLE series_names (
    id          TEXT PRIMARY KEY NOT NULL,
    name        TEXT NOT NULL CHECK (length(name) > 0),
    search_name TEXT NOT NULL,
    created_at  TEXT NOT NULL,
    creators    TEXT
) STRICT;
-- The reader's per-file series corrections (RFD 24), kept across rescans and
-- rebuilds. file_key names content wherever it is known: an opened book's
-- 'hash:', or an unopened source's provider-verified digest as 'hash:'. A
-- source without a digest is its 'source:' key with size and revision, so
-- changed bytes never inherit a decision, and verified admission moves its
-- corrections to the hash. A source with neither is read for its digest. removed = 0 places the file in series_id instead
-- of what its metadata asserts; removed = 1 keeps it out of series_id.
-- decided orders the reader's decisions: where two disagree about one file,
-- the later stands.
CREATE TABLE series_file_corrections (
    file_key  TEXT NOT NULL,
    series_id TEXT NOT NULL,
    removed   INTEGER NOT NULL CHECK (removed IN (0, 1)),
    decided   INTEGER NOT NULL,
    PRIMARY KEY (file_key, series_id)
) STRICT;
CREATE INDEX series_file_corrections_series ON series_file_corrections(series_id);
-- Sources with neither a provider digest nor a revision whose read digest a
-- decision names. Each scan forgets their digest, so each refresh reads them
-- again while a decision still names content_hash, and a decision follows
-- only the bytes it was made about. Kept while the file is briefly absent.
CREATE TABLE series_read_sources (
    location_id  TEXT NOT NULL,
    locator_key  TEXT NOT NULL,
    content_hash TEXT NOT NULL,
    PRIMARY KEY (location_id, locator_key, content_hash)
) STRICT;
-- Counts each connection's listing scans. A file shown with neither a digest
-- nor a revision is known only by the listing that showed it, so once a later
-- scan may have listed other bytes at its place, a decision about it is
-- refused. A connection with no row has had no listing scan yet.
CREATE TABLE series_listings (
    location_id TEXT PRIMARY KEY NOT NULL,
    scans       INTEGER NOT NULL
) STRICT;
CREATE INDEX series_evidence_identity ON series_evidence(identity, name);
-- Each edition's ComicInfo Number whatever series it asserts, so a book the
-- reader places in a series sorts by its own Number. Derived like
-- series_evidence.
CREATE TABLE edition_numbers (
    edition_id TEXT PRIMARY KEY, position TEXT NOT NULL, position_key TEXT
);
CREATE TRIGGER edition_numbers_delete AFTER DELETE ON edition_pages BEGIN
    DELETE FROM edition_numbers WHERE edition_id = old.id;
END;
UPDATE edition_page_state SET dirty = 1;
'''),
  Migration(29, 'series corrections only from shown copies', '''
-- Series chapters built before corrections about removed copies stopped
-- counting are derived again on next use.
UPDATE series_generation SET value = -1;
'''),
  Migration(30, 'comic volumes and chapters', '''
-- RFD 24 reads a comic's Volume by its own Manga field: the collected volume
-- when it says yes, else the run. Every file was read before with Volume as
-- the run, and series the reader corrected then move onto the new reading
-- with the files that were in them; what each removal covered stays as it
-- was. A manga series shows its volumes and chapters on separate shelves.
-- The files with Volume in the library before this reading, by every key a
-- decision or an edition may name them with: only an assertion of one of
-- them put a book in a series under the earlier reading. Read from the
-- books and listed previews themselves, not from the cached shelf, which
-- may cover only some connections or be out of date.
CREATE TABLE series_premove_files (file_key TEXT PRIMARY KEY NOT NULL) STRICT;
INSERT OR IGNORE INTO series_premove_files
  SELECT 'hash:' || content_hash FROM books
  WHERE publication_metadata ->> '\$.volume' IS NOT NULL;
-- A source key names the same bytes later only by its provider revision,
-- which is never reused; a file listed without one is known by its digest.
INSERT OR IGNORE INTO series_premove_files
  SELECT 'source:' || json_array(f.location_id, f.locator_key, f.size, f.revision)
  FROM library_source_files f JOIN library_source_previews p
    ON p.location_id = f.location_id AND p.locator_key = f.locator_key
      AND p.size IS f.size AND p.revision = f.revision
  WHERE p.publication_metadata ->> '\$.volume' IS NOT NULL;
INSERT OR IGNORE INTO series_premove_files
  SELECT 'hash:' || f.content_hash
  FROM library_source_files f JOIN library_source_previews p
    ON p.location_id = f.location_id AND p.locator_key = f.locator_key
      AND p.size IS f.size AND p.revision IS f.revision
  WHERE f.content_hash IS NOT NULL
    AND p.publication_metadata ->> '\$.volume' IS NOT NULL;
-- A digest learned later for those very bytes, the same listed revision,
-- names the same file.
CREATE TRIGGER series_premove_digest AFTER UPDATE OF content_hash
    ON library_source_files WHEN new.content_hash IS NOT NULL
    AND new.revision IS NOT NULL BEGIN
  INSERT OR IGNORE INTO series_premove_files
  SELECT 'hash:' || new.content_hash WHERE EXISTS (
    SELECT 1 FROM series_premove_files WHERE file_key = 'source:'
      || json_array(new.location_id, new.locator_key, new.size, new.revision));
END;
CREATE TRIGGER series_premove_digest_insert AFTER INSERT
    ON library_source_files WHEN new.content_hash IS NOT NULL
    AND new.revision IS NOT NULL BEGIN
  INSERT OR IGNORE INTO series_premove_files
  SELECT 'hash:' || new.content_hash WHERE EXISTS (
    SELECT 1 FROM series_premove_files WHERE file_key = 'source:'
      || json_array(new.location_id, new.locator_key, new.size, new.revision));
END;
-- A removal covers the identities its series held when the book was
-- removed (covers), and suppresses the file's assertions that then named
-- one of them, under whatever identity they name later (suppressed). Both
-- are JSON arrays of identities, NULL for a placement. A removal made
-- before this reading keeps suppressed NULL: it suppresses the file's
-- assertion as the earlier reading named it, its run where it has Volume,
-- when that is an identity it covers.
ALTER TABLE series_file_corrections ADD COLUMN covers TEXT;
ALTER TABLE series_file_corrections ADD COLUMN suppressed TEXT;
UPDATE series_file_corrections SET covers = (SELECT json_group_array(id) FROM (
    SELECT series_file_corrections.series_id AS id
    UNION SELECT identity FROM series_aliases
      WHERE target = series_file_corrections.series_id))
  WHERE removed = 1;
-- Runs the reader merged by hand with Edit series, by identity: their
-- Volume is read as the collected volume, whatever series holds them.
CREATE TABLE series_runs_joined (
    identity  TEXT PRIMARY KEY NOT NULL,
    joined_at TEXT NOT NULL
) STRICT;
-- Every alias target holds itself and the identities aliased to it; v29
-- flattened its aliases, so the identities one series holds are the record.
INSERT OR IGNORE INTO series_runs_joined
  WITH held AS (SELECT identity AS id, target FROM series_aliases
    UNION SELECT target, target FROM series_aliases)
  SELECT h.id, strftime('%Y-%m-%dT%H:%M:%fZ', 'now') FROM held h
  WHERE h.id GLOB '[[]*' AND json_extract(h.id, '\$[0]') = 'comicinfo'
    AND EXISTS (SELECT 1 FROM held o WHERE o.target = h.target
      AND o.id GLOB '[[]*' AND json_extract(o.id, '\$[0]') = 'comicinfo'
      AND json_extract(o.id, '\$[1]') = json_extract(h.id, '\$[1]')
      AND json(json_extract(o.id, '\$[2]')) = json(json_extract(h.id, '\$[2]'))
      AND json_extract(o.id, '\$[3]') != json_extract(h.id, '\$[3]'));
-- Derived with series_chapters, durable so every connection reads the
-- same inputs: the standing decisions about each shown file, each file's
-- placement, and each file's membership.
CREATE TABLE series_corrected (
    edition_id TEXT NOT NULL, file_key TEXT NOT NULL,
    series_id TEXT NOT NULL, removed INTEGER NOT NULL,
    decided INTEGER NOT NULL, covers TEXT NOT NULL, suppressed TEXT);
CREATE INDEX series_corrected_file ON series_corrected(edition_id, file_key);
CREATE TABLE series_placed (
    edition_id TEXT NOT NULL, file_key TEXT NOT NULL,
    series_id TEXT NOT NULL, PRIMARY KEY (edition_id, file_key));
CREATE TABLE series_file_members (
    series_id TEXT NOT NULL, part_id TEXT NOT NULL, edition_id TEXT NOT NULL,
    file_key TEXT NOT NULL, identity TEXT, name TEXT,
    manga INTEGER NOT NULL, unit TEXT, unit_position TEXT, unit_key TEXT,
    position TEXT, position_key TEXT, first_title BLOB NOT NULL,
    last_read TEXT, finished INTEGER NOT NULL);
CREATE INDEX series_file_members_file ON series_file_members(edition_id, file_key);
CREATE INDEX series_file_members_series ON series_file_members(series_id);
-- Derived from the edition rows already materialized, made again on next
-- use (series_evidence_pending asks for that, without regrouping editions):
-- each edition's series evidence, and each file's, with whether it says
-- Manga yes, its identity under the earlier reading and the unit and value
-- it takes in a manga series; series_chapters keeps the unit its shelf uses.
DROP TRIGGER series_evidence_delete;
DROP TABLE series_evidence;
CREATE TABLE series_evidence (
    edition_id TEXT NOT NULL, identity TEXT NOT NULL, name TEXT NOT NULL,
    search_name TEXT NOT NULL, first_title BLOB NOT NULL,
    content_key TEXT NOT NULL, last_read TEXT, finished INTEGER NOT NULL,
    PRIMARY KEY(edition_id, identity)
);
CREATE INDEX series_evidence_identity ON series_evidence(identity, name);
-- One row per file of each edition, so the reader's decisions and series
-- membership apply file by file. hash_key is the 'hash:' key a decision
-- about the file may use. identity is NULL where the file asserts no series;
-- run_identity reads Volume as the run, as before; volume_identity reads it
-- as the collected volume, both NULL where the file has no Volume.
CREATE TABLE series_file_evidence (
    edition_id TEXT NOT NULL, file_key TEXT NOT NULL, hash_key TEXT,
    identity TEXT, run_identity TEXT, volume_identity TEXT, name TEXT,
    position TEXT, position_key TEXT, manga INTEGER NOT NULL,
    unit TEXT, unit_position TEXT, unit_key TEXT,
    PRIMARY KEY(edition_id, file_key)
);
CREATE INDEX series_file_evidence_key ON series_file_evidence(file_key);
CREATE INDEX series_file_evidence_hash ON series_file_evidence(hash_key)
    WHERE hash_key IS NOT NULL;
CREATE INDEX series_file_evidence_identity ON series_file_evidence(identity);
CREATE INDEX series_file_evidence_run ON series_file_evidence(run_identity)
    WHERE run_identity IS NOT NULL;
CREATE TRIGGER series_evidence_delete AFTER DELETE ON edition_pages BEGIN
    DELETE FROM series_evidence WHERE edition_id = old.id;
    DELETE FROM series_file_evidence WHERE edition_id = old.id;
END;
-- Each file's Number is now in series_file_evidence.
DROP TRIGGER edition_numbers_delete;
DROP TABLE edition_numbers;
DROP TABLE series_chapters;
CREATE TABLE series_chapters (
    series_id TEXT NOT NULL, edition_id TEXT NOT NULL, position TEXT,
    position_key TEXT, missing_position INTEGER NOT NULL, title BLOB NOT NULL,
    content_key TEXT NOT NULL, last_read TEXT, finished INTEGER NOT NULL,
    unit TEXT, unit_rank INTEGER NOT NULL,
    PRIMARY KEY(series_id, edition_id)
);
CREATE INDEX series_chapters_order ON series_chapters(series_id, unit_rank,
    missing_position, position_key, title, content_key, edition_id);
DELETE FROM series_cards;
DELETE FROM series_standalone;
UPDATE series_generation SET value = -1;
CREATE TABLE series_evidence_pending (pending INTEGER NOT NULL);
INSERT INTO series_evidence_pending VALUES (1);
-- The reader's _Treat as one series_ (RFD 24): for a normalized ComicInfo
-- series name and creators (the JSON array of the identity), the run is left
-- out and Volume is read as the collected volume. accepted records that the
-- same tap grouped the creator-less name, so undoing it ungroups it too.
CREATE TABLE series_runs_merged (
    name     TEXT NOT NULL,
    creators TEXT NOT NULL,
    accepted INTEGER NOT NULL CHECK (accepted IN (0, 1)),
    PRIMARY KEY (name, creators)
) STRICT;
-- Series the reader moved back with _Use source metadata_: they gain no
-- identity from the new reading again.
CREATE TABLE series_moves_undone (
    series_id TEXT PRIMARY KEY NOT NULL,
    undone_at TEXT NOT NULL
) STRICT;
-- Derived with series_chapters: the identities corrected series gain under
-- the new reading, each moved series' part and the series it shows as, and
-- the name a moved series shows, the one its files give.
CREATE TABLE series_gains (
    series_id TEXT NOT NULL, identity TEXT NOT NULL,
    PRIMARY KEY (series_id, identity)
);
CREATE INDEX series_gains_identity ON series_gains(identity);
CREATE TABLE series_parts (part_id TEXT PRIMARY KEY, series_id TEXT NOT NULL);
CREATE INDEX series_parts_series ON series_parts(series_id);
CREATE TABLE series_moved_names (id TEXT PRIMARY KEY, name TEXT NOT NULL);
-- Derived with series_chapters: the creator-less ComicInfo series several
-- books assert, which the shelf offers to group (RFD 24).
CREATE TABLE series_group_offers (
    identity TEXT PRIMARY KEY, name TEXT NOT NULL, run TEXT NOT NULL,
    books INTEGER NOT NULL, adult INTEGER NOT NULL
);
-- Derived with series_chapters: the names and creators asserted under two or
-- more runs that _Treat as one series_ is offered for, with whether any of
-- their books is adult, so a shelf page only reads them.
CREATE TABLE series_run_offers (
    key_name TEXT NOT NULL, creators TEXT NOT NULL, name TEXT NOT NULL,
    runs INTEGER NOT NULL, books INTEGER NOT NULL, adult INTEGER NOT NULL,
    PRIMARY KEY (key_name, creators)
);
'''),
  Migration(31, 'series names after a move', '''
-- Names the reader gives a series (RFD 24), kept on each series they were
-- recorded on. A name given to a joined series is recorded on every part it
-- had then, in place of any name there; parts lists those parts, sorted, or
-- only series_id for a series that was not joined. The name shows while the
-- series is as it was named, and stays on each part after the move is
-- undone. A name the reader cleared is NULL: the series stays one they
-- corrected.
CREATE TABLE series_given_names (
    series_id   TEXT PRIMARY KEY NOT NULL,
    name        TEXT CHECK (name IS NULL OR length(name) > 0),
    search_name TEXT,
    parts       TEXT NOT NULL,
    given_at    TEXT NOT NULL
) STRICT;
-- A series that moved now shows the name its files give, also where the
-- reader named it before the move; its card is derived again on next use.
UPDATE series_generation SET value = -1;
'''),
  Migration(32, 'collections', '''
-- The reader's collections (RFD 24): flat labels kept in Shōsai, never
-- written into files or storage. name keeps the reader's spelling;
-- name_key is it under Unicode canonical caseless matching, so no two
-- collections share a name; search_name is what the filter matches.
CREATE TABLE collections (
    id          TEXT PRIMARY KEY NOT NULL,
    name        TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 256),
    name_key    TEXT NOT NULL UNIQUE,
    search_name TEXT NOT NULL,
    created_at  TEXT NOT NULL,
    -- Counts changes to membership and order, so a page of the collection
    -- names the state it showed and a change written against an older one
    -- is refused.
    revision    INTEGER NOT NULL DEFAULT 0
) STRICT;
-- Each member names the content of an opened book or a verified source. So
-- membership survives regrouping editions, moved files and removing a book,
-- and identical bytes added again are members again. position orders the
-- collection: the order members were added in.
CREATE TABLE collection_members (
    collection_id TEXT NOT NULL,
    file_key      TEXT NOT NULL CHECK (length(file_key) = 69 AND file_key GLOB 'hash:*'
                       AND substr(file_key, 6) NOT GLOB '*[^0-9a-f]*'),
    position      INTEGER NOT NULL,
    PRIMARY KEY (collection_id, file_key)
) STRICT, WITHOUT ROWID;
CREATE INDEX collection_members_order ON collection_members(collection_id, position);
CREATE INDEX collection_members_file ON collection_members(file_key);
-- Adding a book looks up the sources that hold its content.
CREATE INDEX library_source_files_content_hash ON library_source_files(content_hash)
    WHERE content_hash IS NOT NULL;
-- Derived, made on demand for the editions collections show: each file's
-- sort and search keys, so a collection filters and sorts a card by its
-- member files alone. quality and ordinal pick the file a card shows, as
-- an edition does. Gone with its edition row, made again on next use.
CREATE TABLE collection_file_keys (
    edition_id     TEXT NOT NULL,
    file_key       TEXT NOT NULL,
    quality        INTEGER NOT NULL,
    ordinal        INTEGER NOT NULL,
    title          BLOB NOT NULL,
    author         BLOB NOT NULL,
    missing_author INTEGER NOT NULL,
    recent         TEXT NOT NULL,
    format         INTEGER NOT NULL,
    search         TEXT NOT NULL,
    PRIMARY KEY (edition_id, file_key)
);
CREATE TRIGGER collection_file_keys_delete AFTER DELETE ON edition_pages BEGIN
    DELETE FROM collection_file_keys WHERE edition_id = old.id;
END;
'''),
  Migration(33, 'manual comic zoom', '''
ALTER TABLE reading_state ADD COLUMN manual_zoom INTEGER NOT NULL DEFAULT 0
    CHECK (manual_zoom IN (0, 1));
'''),
  Migration(34, 'EPUB series assertions', '''
-- series_file_evidence remains one row per file, including files with no
-- series. Collections and correction lookup keep using its keys and indexes.
-- A file can assert several series, and EPUB 3 and calibre can disagree.
-- These rows are derived from stored publication facts, never personal data.
CREATE TABLE series_file_assertions (
    edition_id TEXT NOT NULL, file_key TEXT NOT NULL, hash_key TEXT,
    identity TEXT NOT NULL, run_identity TEXT, volume_identity TEXT, name TEXT NOT NULL,
    position TEXT, position_key TEXT, manga INTEGER NOT NULL,
    unit TEXT, unit_position TEXT, unit_key TEXT,
    source TEXT NOT NULL, ordinal INTEGER NOT NULL, position_kind TEXT,
    PRIMARY KEY(edition_id, file_key, source, ordinal)
);
CREATE INDEX series_file_assertions_identity ON series_file_assertions(identity);
CREATE TRIGGER series_file_assertions_delete AFTER DELETE ON edition_pages BEGIN
    DELETE FROM series_file_assertions WHERE edition_id = old.id;
END;
ALTER TABLE series_file_members ADD COLUMN position_kind TEXT;
ALTER TABLE series_chapters ADD COLUMN order_unresolved INTEGER NOT NULL DEFAULT 0;
-- Keep the parsed position for gaps when incompatible conventions require
-- clearing the sorting key and falling back to title order.
ALTER TABLE series_chapters ADD COLUMN parsed_position_key TEXT;
INSERT INTO series_evidence_pending VALUES (1);
UPDATE series_generation SET value = -1;
'''),
  Migration(35, 'collection sort', '''
-- A collection's page sorts its books (RFD 24, amended 2026-12-06); the
-- reader arranges none. Each collection keeps the last sort chosen for it,
-- by title ascending until one is. Members' position is only the order
-- they were added in.
ALTER TABLE collections ADD COLUMN sort TEXT NOT NULL DEFAULT 'title'
    CHECK (sort IN ('recent', 'title', 'author'));
ALTER TABLE collections ADD COLUMN sort_descending INTEGER NOT NULL DEFAULT 0
    CHECK (sort_descending IN (0, 1));
'''),
  Migration(36, 'rejected series assertions', '''
-- The reader's rejections of one source's series assertion (RFD 24), kept
-- across rescans and rebuilds. file_key names the content as
-- series_file_corrections does. source is the assertion's own: ComicInfo,
-- EPUB 3 or calibre metadata, or a catalog acquisition. identity is the
-- series identity it named when it was rejected; a ComicInfo assertion
-- whose Volume is read again later stays rejected under the identity it
-- names then. Only that assertion is suppressed; the file's others still
-- count.
CREATE TABLE series_rejections (
    file_key    TEXT NOT NULL,
    source      TEXT NOT NULL
                CHECK (source IN ('comicinfo', 'epub3', 'calibre', 'catalog')),
    identity    TEXT NOT NULL,
    rejected_at TEXT NOT NULL,
    PRIMARY KEY (file_key, source, identity)
) STRICT;
-- A series' name now comes from the assertions the reader did not reject,
-- read per identity.
DROP INDEX series_file_assertions_identity;
CREATE INDEX series_file_assertions_identity_name
    ON series_file_assertions(identity, name);
'''),
  Migration(37, 'series positions the reader sets', '''
-- Positions the reader set for a book in a series (RFD 24), kept across
-- rescans and rebuilds. file_key names the content as
-- series_file_corrections does. series_id is the series, or the part of a
-- joined series, the book was a member of when the position was set: it
-- applies wherever that series shows now, its merges followed, and where
-- several apply to one book they all show until the reader sets one.
-- identity is the series identity of the assertion that put the book in
-- the series, NULL for a book the reader placed: while no position applies
-- through its series, it follows that assertion to the series it names.
-- kind is the ordering the reader chose; position_key and position_kind are
-- its parsed sort key and kind, as an assertion's are. decided orders it
-- with the reader's other series decisions.
CREATE TABLE series_positions (
    file_key      TEXT NOT NULL,
    series_id     TEXT NOT NULL,
    identity      TEXT,
    position      TEXT NOT NULL CHECK (length(position) BETWEEN 1 AND 32),
    kind          TEXT NOT NULL CHECK (kind IN ('decimal', 'component')),
    position_key  TEXT NOT NULL,
    position_kind TEXT NOT NULL,
    decided       INTEGER NOT NULL,
    PRIMARY KEY (file_key, series_id, decided)
) STRICT;
'''),
  Migration(38, 'series splits', '''
-- Series the reader split (RFD 24). identities are those the series held
-- when it was split, of every part, gained ones and aliases included: while
-- the split stands they are protected, so no series gains one, no file
-- that names one is placed by it, and what the reader recorded on those
-- series about membership and position is set aside. decided orders the
-- split with the reader's other series decisions.
CREATE TABLE series_splits (
    id         TEXT PRIMARY KEY NOT NULL,
    series_id  TEXT NOT NULL,
    identities TEXT NOT NULL,
    decided    INTEGER NOT NULL
) STRICT;
-- Where a split put each file of the series: series_id is the series the
-- reader assigned it to, merges followed. file_key is the content's key. The
-- other columns are the unit and position the file showed in the series
-- that was split, one row for each value of a conflict, and manga whether
-- that series was a manga series. identity is the series identity of the
-- assertion that made the file a member, NULL for a book the reader placed,
-- and sources a JSON array of the sources that asserted it: those
-- assertions place the file nowhere while the split stands, however Volume
-- reads later; another source's assertions still count.
CREATE TABLE series_split_members (
    split_id      TEXT NOT NULL REFERENCES series_splits(id) ON DELETE CASCADE,
    file_key      TEXT NOT NULL,
    series_id     TEXT NOT NULL,
    identity      TEXT,
    sources       TEXT,
    manga         INTEGER NOT NULL,
    unit          TEXT,
    unit_position TEXT,
    unit_key      TEXT,
    position      TEXT,
    position_key  TEXT,
    position_kind TEXT
) STRICT;
CREATE INDEX series_split_members_file ON series_split_members(file_key);
-- The series each split made, as it made them: a split is cleared through
-- any of them, also after the reader merged one into another series.
-- The placements a split recorded (RFD 24): where it kept a corrected
-- series from gaining the identity a file's ComicInfo assertion names now,
-- the file stays in that series by its assertion's unit and number, and the
-- assertion puts it nowhere else. file_key is the content's key, identity
-- the one the assertion names.
CREATE TABLE series_split_kept (
    split_id  TEXT NOT NULL REFERENCES series_splits(id) ON DELETE CASCADE,
    file_key  TEXT NOT NULL,
    series_id TEXT NOT NULL,
    identity  TEXT NOT NULL,
    PRIMARY KEY (file_key, series_id, identity)
) STRICT;
CREATE TABLE series_split_results (
    series_id TEXT PRIMARY KEY NOT NULL,
    split_id  TEXT NOT NULL REFERENCES series_splits(id) ON DELETE CASCADE
) STRICT;
CREATE INDEX series_split_members_series ON series_split_members(series_id);
'''),
  Migration(39, 'drop series positions the reader set', '''
-- The reader no longer sets a book's position in a series: its metadata
-- gives it. No release or screen ever set one, so the table is empty.
DROP TABLE series_positions;
'''),
  Migration(40, 'drop series moves', '''
-- RFD 24 no longer moves series the reader corrected onto the Manga reading
-- of Volume, joins them, or reads comics again to learn their Manga field:
-- a comic's series is what its metadata says now. Series that were joined
-- come apart; names given to a joined series stay on each of its parts.
-- What the moves recorded goes, and the shelf is derived again.
DROP TRIGGER series_premove_digest;
DROP TRIGGER series_premove_digest_insert;
DROP TABLE series_premove_files;
DROP TABLE series_moves_undone;
DROP TABLE series_gains;
DROP TABLE series_parts;
DROP TABLE series_moved_names;
DROP TABLE series_split_kept;
ALTER TABLE series_given_names DROP COLUMN parts;
ALTER TABLE series_file_members DROP COLUMN part_id;
-- Of the identities a removal suppressed, those the file's own ComicInfo
-- assertion put it in the series under: only these keep that assertion out
-- under the other reading of its Volume later, so another source's
-- assertion of the series never keeps ComicInfo out of a run. NULL for a
-- removal made before, whose suppressed identities each match either
-- reading.
ALTER TABLE series_file_corrections ADD COLUMN suppressed_comicinfo TEXT;
ALTER TABLE series_corrected ADD COLUMN suppressed_comicinfo TEXT;
UPDATE series_generation SET value = -1;
'''),
  Migration(41, 'removals in one form', '''
-- Every removal now records what it suppressed and which of that the file's
-- ComicInfo put it there under, so the shelf reads one form only. Each
-- earlier form converts to what it already meant:
-- * made before schema 30 (suppressed NULL), it kept the file's ComicInfo
--   out by its run where that was an identity it covered: it suppressed the
--   covered ComicInfo runs, as ComicInfo;
-- * made at schemas 30 to 39 (suppressed_comicinfo NULL), each identity it
--   suppressed kept ComicInfo out under either reading of Volume.
UPDATE series_file_corrections SET suppressed = (
    SELECT json_group_array(value) FROM (
      -- A removal with no covers recorded covers its own series.
      SELECT value FROM json_each(coalesce(covers, json_array(series_id)))
      WHERE value GLOB '[[]*' AND json_extract(value, '\$[0]') = 'comicinfo'
        AND json_extract(value, '\$[3]') != ''
      ORDER BY value))
  WHERE removed = 1 AND suppressed IS NULL;
UPDATE series_file_corrections SET suppressed_comicinfo = suppressed
  WHERE removed = 1 AND suppressed_comicinfo IS NULL;
UPDATE series_generation SET value = -1;
'''),
  Migration(42, 'catalog acquisitions', '''
-- The catalog edition a book's bytes were downloaded from (RFD 25): the
-- verified acquisition identity. Keyed by content like the reading state, so
-- it survives removing and adding the book again, and the replaceable
-- catalog database never holds it. book_id is the catalog's work when the
-- book was added; a later snapshot may file the edition under another work.
CREATE TABLE catalog_acquisitions (
    content_hash      TEXT PRIMARY KEY NOT NULL
                      CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    source_id         TEXT NOT NULL CHECK (length(source_id) BETWEEN 1 AND 64),
    source_edition_id TEXT NOT NULL CHECK (length(source_edition_id) BETWEEN 1 AND 1024),
    book_id           TEXT NOT NULL CHECK (length(book_id) BETWEEN 1 AND 1024),
    acquired_at       TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
) STRICT, WITHOUT ROWID;
'''),
  Migration(43, 'genre corrections', '''
-- The reader's genre corrections (RFD 25), in RFD 24's correction overlay:
-- kept across rescans, catalog refreshes and removing the book, never
-- derived. file_key names content as series_file_corrections does; only an
-- opened book's 'hash:' key is corrected. ids is the JSON array of taxonomy
-- values the reader chose for the kind, genres with the primary first; an
-- empty array says the book has none. A correction replaces what the
-- catalog and the file say for its kind only.
CREATE TABLE genre_corrections (
    file_key   TEXT NOT NULL CHECK (length(file_key) = 69 AND file_key GLOB 'hash:*'),
    kind       TEXT NOT NULL CHECK (kind IN ('genre', 'audience', 'form')),
    ids        TEXT NOT NULL CHECK (json_valid(ids) AND json_type(ids) = 'array'),
    decided_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    PRIMARY KEY (file_key, kind)
) STRICT, WITHOUT ROWID;
'''),
  Migration(44, 'the New mark', '''
-- RFD 29. first_scanned_at is when the connection's first complete scan was
-- published: files in it are not New, and files that arrive after it are.
-- NULL until then, and again once its listing is cleared.
ALTER TABLE library_locations ADD COLUMN first_scanned_at TEXT;
-- added_at is the time the file's source gives for its arrival: Dropbox's
-- server_modified, Google Drive's createdTime, or when this device first
-- listed a file in a folder; NULL when a cloud listing gives none.
-- dropbox_content_hash is Dropbox's hash of the listed revision's bytes,
-- when the listing reports one. is_new marks a file that arrived after the
-- first complete scan before any digest of it was known; once one is, New
-- belongs to its bytes (library_new_digests). prior_hash and
-- prior_dropbox_hash name the bytes a file held before its revision changed
-- at the same size, until a read shows whether its bytes changed.
ALTER TABLE library_source_files ADD COLUMN added_at TEXT;
ALTER TABLE library_source_files ADD COLUMN is_new INTEGER NOT NULL DEFAULT 0
    CHECK (is_new IN (0, 1));
ALTER TABLE library_source_files ADD COLUMN dropbox_content_hash TEXT
    CHECK (dropbox_content_hash IS NULL OR (length(dropbox_content_hash) = 64
           AND dropbox_content_hash NOT GLOB '*[^0-9a-f]*'));
ALTER TABLE library_source_files ADD COLUMN prior_hash TEXT
    CHECK (prior_hash IS NULL OR
           (length(prior_hash) = 64 AND prior_hash NOT GLOB '*[^0-9a-f]*'));
ALTER TABLE library_source_files ADD COLUMN prior_dropbox_hash TEXT
    CHECK (prior_dropbox_hash IS NULL OR (length(prior_dropbox_hash) = 64
           AND prior_dropbox_hash NOT GLOB '*[^0-9a-f]*'));
-- Every digest this device has learned for a listed or admitted file, typed:
-- bytes named here that arrive again are not New. A name matches only a
-- name of its own kind. size is the bytes' length when known: a file of
-- that length with no digest yet may be them, and is read to tell. Kept
-- when files change or go; books and removed content are consulted where
-- they are.
CREATE TABLE library_seen_digests (
    kind   TEXT NOT NULL CHECK (kind IN ('sha256', 'dropbox')),
    digest TEXT NOT NULL
           CHECK (length(digest) = 64 AND digest NOT GLOB '*[^0-9a-f]*'),
    size   INTEGER CHECK (size IS NULL OR size >= 0),
    PRIMARY KEY (kind, digest)
) STRICT, WITHOUT ROWID;
CREATE INDEX library_seen_digests_size ON library_seen_digests(size)
    WHERE size IS NOT NULL;
-- The first-listed time of a folder file admitted to open it, or hidden
-- after its book was removed, kept for when the same file is listed again.
ALTER TABLE library_source_admissions ADD COLUMN added_at TEXT;
ALTER TABLE library_hidden_source_files ADD COLUMN added_at TEXT;
-- Bytes that arrived New and that the reader has neither opened nor marked
-- as seen, by the names they arrived with. Every copy of them is New, also
-- once one is read into the library, until the book is opened.
CREATE TABLE library_new_digests (
    kind   TEXT NOT NULL CHECK (kind IN ('sha256', 'dropbox')),
    digest TEXT NOT NULL
           CHECK (length(digest) = 64 AND digest NOT GLOB '*[^0-9a-f]*'),
    PRIMARY KEY (kind, digest)
) STRICT, WITHOUT ROWID;
-- A SHA-256 and a Dropbox hash this device learned for the same bytes, so
-- opening them under one name clears them under the other.
CREATE TABLE library_digest_pairs (
    sha256  TEXT NOT NULL
            CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
    dropbox TEXT NOT NULL
            CHECK (length(dropbox) = 64 AND dropbox NOT GLOB '*[^0-9a-f]*'),
    PRIMARY KEY (sha256, dropbox)
) STRICT, WITHOUT ROWID;
CREATE INDEX library_digest_pairs_dropbox ON library_digest_pairs(dropbox);
INSERT OR IGNORE INTO library_seen_digests (kind, digest, size)
  SELECT 'sha256', content_hash, max(size) FROM library_source_files
  WHERE content_hash IS NOT NULL GROUP BY content_hash;
-- An existing library migrates with nothing New. A kept listing shows that
-- its connection's current folder had a complete scan. Earlier schemas
-- leave nothing that tells a completed scan that found no unopened files
-- from a folder chosen but not yet scanned, so any other connection scans
-- first again: an arrival may be missed once, and no folder floods.
UPDATE library_locations SET first_scanned_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
  WHERE removed = 0 AND EXISTS (SELECT 1 FROM library_source_files f
                                WHERE f.location_id = library_locations.id);
'''),
  Migration(45, 'added catalogs', '''
-- This device's hybrid logical clock (RFD 11): the last stamp it gave, so
-- the next is greater even when the wall clock goes back. One row.
CREATE TABLE hybrid_clock (
    id      INTEGER PRIMARY KEY CHECK (id = 1),
    wall_ms INTEGER NOT NULL CHECK (wall_ms >= 0),
    counter INTEGER NOT NULL CHECK (counter >= 0)
) STRICT;
-- The catalogs the reader added (RFD 30), stored as RFD 11 synchronizes a
-- table before sync exists. A Shōsai catalog is named by its source ID; a
-- catalog added by address by a UUID minted at the add, with its name, its
-- address and the stamp of that add, which never change. An address with a
-- key in it stays on its device and has no record here, and whether an
-- indexed catalog is downloaded is this device's own state, also not here.
-- Each stamp is (wall time in ms, counter, device id) compared in that
-- order; the device id is the lowercase UUID of the device that gave it.
-- stamp is the newest add, rename or
-- removal, and removed is its tombstone: the row stays so an older change
-- cannot bring the catalog back. sort_key places the catalog in the
-- reader's order, compared as text, with equal keys ordered by id, and
-- sort_stamp is the newest write of the key alone.
CREATE TABLE added_catalogs (
    id              TEXT PRIMARY KEY NOT NULL,
    kind            TEXT NOT NULL CHECK (kind IN ('shosai', 'address')),
    name            TEXT CHECK (length(name) BETWEEN 1 AND 256),
    address         TEXT CHECK (length(address) BETWEEN 1 AND 4096),
    created_ms      INTEGER CHECK (created_ms >= 0),
    created_counter INTEGER CHECK (created_counter >= 0),
    created_device  TEXT CHECK (created_device GLOB '$_deviceGlob'),
    stamp_ms        INTEGER NOT NULL CHECK (stamp_ms >= 0),
    stamp_counter   INTEGER NOT NULL CHECK (stamp_counter >= 0),
    stamp_device    TEXT NOT NULL CHECK (stamp_device GLOB '$_deviceGlob'),
    removed         INTEGER NOT NULL DEFAULT 0 CHECK (removed IN (0, 1)),
    sort_key        TEXT NOT NULL CHECK (length(sort_key) BETWEEN 1 AND 256
                    AND sort_key NOT GLOB '*[^0-9A-Za-z]*'),
    sort_ms         INTEGER NOT NULL CHECK (sort_ms >= 0),
    sort_counter    INTEGER NOT NULL CHECK (sort_counter >= 0),
    sort_device     TEXT NOT NULL CHECK (sort_device GLOB '$_deviceGlob'),
    CHECK (kind = 'shosai' AND length(id) BETWEEN 1 AND 64
           AND id NOT GLOB '*[^a-z0-9-]*' AND id NOT GLOB '$_uuid4Glob'
           AND name IS NULL AND address IS NULL AND created_ms IS NULL
           AND created_counter IS NULL AND created_device IS NULL
        OR kind = 'address' AND id GLOB '$_uuid4Glob'
           AND name IS NOT NULL AND address IS NOT NULL
           AND created_ms IS NOT NULL AND created_counter IS NOT NULL
           AND created_device IS NOT NULL)
) STRICT, WITHOUT ROWID;
CREATE INDEX added_catalogs_order ON added_catalogs(sort_key, id)
    WHERE removed = 0;
-- A catalog's identity, address and creation stamp never change: a new
-- address is a new catalog.
CREATE TRIGGER added_catalogs_identity BEFORE UPDATE
    OF id, kind, address, created_ms, created_counter, created_device
    ON added_catalogs
    WHEN OLD.id IS NOT NEW.id OR OLD.kind IS NOT NEW.kind
      OR OLD.address IS NOT NEW.address OR OLD.created_ms IS NOT NEW.created_ms
      OR OLD.created_counter IS NOT NEW.created_counter
      OR OLD.created_device IS NOT NEW.created_device
BEGIN
    SELECT RAISE(ABORT, 'an added catalog keeps its identity');
END;
'''),
  Migration(46, 'reflowable text formats', '''
-- Keep the actual file format as the library and annotation identity.
-- FB2, TXT and Markdown use the same scalar anchors as EPUB.
CREATE TABLE books_new (
    id                   INTEGER PRIMARY KEY,
    title                TEXT NOT NULL
                         CHECK (length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    author               TEXT
                         CHECK (author IS NULL OR length(CAST(author AS BLOB)) BETWEEN 1 AND 4096),
    format               TEXT NOT NULL CHECK (format IN ($_readableFormatKeys)),
    file_path            TEXT NOT NULL UNIQUE
                         CHECK (length(CAST(file_path AS BLOB)) BETWEEN 1 AND 16384),
    storage_kind         TEXT NOT NULL CHECK (storage_kind IN ('referenced', 'managed')),
    original_path        TEXT NOT NULL
                         CHECK (length(CAST(original_path AS BLOB)) BETWEEN 1 AND 16384),
    content_hash         TEXT NOT NULL UNIQUE
                         CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    file_size            INTEGER NOT NULL CHECK (file_size >= 0),
    cover                BLOB CHECK (cover IS NULL OR length(cover) BETWEEN 1 AND 524288),
    progress             REAL NOT NULL DEFAULT 0 CHECK (progress >= 0 AND progress <= 1),
    date_added           TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    last_read            TEXT,
    publication_metadata TEXT,
    display_name         TEXT,
    source_folder        TEXT,
    protection           TEXT NOT NULL DEFAULT 'none'
                         CHECK (protection IN ('none', 'drm', 'password')),
    protection_checked   INTEGER NOT NULL DEFAULT 0
                         CHECK (protection_checked IN (0, 1))
) STRICT;
INSERT INTO books_new SELECT id, title, author, format, file_path, storage_kind,
    original_path, content_hash, file_size, cover, progress, date_added, last_read,
    publication_metadata, display_name, source_folder, protection, protection_checked
    FROM books;

CREATE TABLE book_file_cache_new (
    content_hash TEXT PRIMARY KEY NOT NULL REFERENCES books(content_hash) ON DELETE CASCADE,
    format TEXT NOT NULL CHECK (format IN ($_readableFormatKeys)),
    size INTEGER NOT NULL CHECK (size BETWEEN 0 AND 536870912),
    kept INTEGER NOT NULL CHECK (kept IN (0, 1)),
    accessed INTEGER NOT NULL CHECK (accessed > 0)
) STRICT;
INSERT INTO book_file_cache_new SELECT content_hash, format, size, kept, accessed
    FROM book_file_cache;

CREATE TABLE annotation_documents_new (
    id     TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    format TEXT NOT NULL CHECK (format IN ($_annotationFormatKeys)),
    UNIQUE (id, format)
) STRICT;
INSERT INTO annotation_documents_new SELECT id, format FROM annotation_documents;

CREATE TABLE annotation_document_versions_new (
    id                         TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    document_id                TEXT NOT NULL,
    format                     TEXT NOT NULL CHECK (format IN ($_annotationFormatKeys)),
    content_hash               TEXT NOT NULL UNIQUE
                               CHECK (length(content_hash) = 64 AND content_hash NOT GLOB '*[^0-9a-f]*'),
    -- The book's title when this version was first annotated, to describe it
    -- after the book is gone.
    title                      TEXT NOT NULL
                               CHECK (length(CAST(title AS BLOB)) BETWEEN 1 AND 4096),
    associated_from_version_id TEXT REFERENCES annotation_document_versions(id),
    associated_at              TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    fingerprint_algorithm      TEXT NOT NULL DEFAULT 'sha256' CHECK (fingerprint_algorithm = 'sha256'),
    fingerprint_version        INTEGER NOT NULL DEFAULT 1 CHECK (fingerprint_version = 1),
    UNIQUE (id, format),
    FOREIGN KEY (document_id, format) REFERENCES annotation_documents(id, format)
) STRICT;
INSERT INTO annotation_document_versions_new SELECT id, document_id, format,
    content_hash, title, associated_from_version_id, associated_at,
    fingerprint_algorithm, fingerprint_version FROM annotation_document_versions;

CREATE TABLE annotations_new (
    id                    TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 36),
    version_id            TEXT NOT NULL,
    format                TEXT NOT NULL CHECK (format IN ($_annotationFormatKeys)),
    kind                  TEXT NOT NULL CHECK (kind IN ('highlight', 'page', 'book')),
    anchor_version        INTEGER NOT NULL CHECK (anchor_version = 1),
    original_quote        TEXT CHECK (original_quote IS NULL OR length(original_quote) <= 65536),
    normalization_profile TEXT CHECK (normalization_profile IS NULL
                                      OR normalization_profile = 'shosai-quote-v1'),
    normalized_exact      TEXT CHECK (normalized_exact IS NULL
                                      OR length(normalized_exact) BETWEEN 1 AND 65536),
    normalized_prefix     TEXT CHECK (normalized_prefix IS NULL OR length(normalized_prefix) <= 32),
    normalized_suffix     TEXT CHECK (normalized_suffix IS NULL OR length(normalized_suffix) <= 32),
    color                 TEXT CHECK (color IS NULL
                                      OR color IN ('yellow', 'green', 'blue', 'pink', 'purple')),
    body                  TEXT CHECK (body IS NULL OR length(body) <= 65536),
    source_system         TEXT CHECK (source_system IS NULL
                                      OR length(CAST(source_system AS BLOB)) BETWEEN 1 AND 256),
    source_id             TEXT CHECK (source_id IS NULL
                                      OR length(CAST(source_id AS BLOB)) BETWEEN 1 AND 4096),
    epub_spine_index      INTEGER CHECK (epub_spine_index IS NULL OR epub_spine_index >= 0),
    epub_resource_path    TEXT CHECK (epub_resource_path IS NULL
                                      OR length(CAST(epub_resource_path AS BLOB)) BETWEEN 1 AND 4096),
    -- A highlight's range, or a page note's place (start alone).
    epub_scalar_start     INTEGER CHECK (epub_scalar_start IS NULL OR epub_scalar_start >= 0),
    epub_scalar_end       INTEGER,
    pdf_page              INTEGER CHECK (pdf_page IS NULL OR pdf_page >= 0),
    pdf_char_start        INTEGER CHECK (pdf_char_start IS NULL OR pdf_char_start >= 0),
    pdf_char_end          INTEGER,
    -- Little-endian float32 (left, top, right, bottom) quadruples in page space.
    pdf_rectangles        BLOB CHECK (pdf_rectangles IS NULL
                                      OR (length(pdf_rectangles) BETWEEN 16 AND 262144
                                          AND length(pdf_rectangles) % 16 = 0)),
    created_at            TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    modified_at           TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    deleted_at            TEXT,
    -- A CHECK that evaluates to NULL passes, so nullable columns are tested
    -- with IS NOT NULL before they are compared.
    CHECK (
        (kind = 'highlight' AND color IS NOT NULL
         AND ((format IN ($_reflowableFormatKeys)
               AND epub_spine_index IS NOT NULL AND epub_resource_path IS NOT NULL
               AND epub_scalar_start IS NOT NULL AND epub_scalar_end IS NOT NULL
               AND epub_scalar_end > epub_scalar_start
               AND normalized_exact IS NOT NULL
               AND pdf_page IS NULL AND pdf_char_start IS NULL AND pdf_char_end IS NULL
               AND pdf_rectangles IS NULL)
              OR
              (format = 'pdf'
               AND pdf_page IS NOT NULL AND pdf_rectangles IS NOT NULL
               AND epub_spine_index IS NULL AND epub_resource_path IS NULL
               AND epub_scalar_start IS NULL AND epub_scalar_end IS NULL
               AND ((pdf_char_start IS NULL AND pdf_char_end IS NULL AND normalized_exact IS NULL)
                    OR (pdf_char_start IS NOT NULL AND pdf_char_end IS NOT NULL
                        AND pdf_char_end > pdf_char_start AND normalized_exact IS NOT NULL)))))
        OR
        (kind IN ('page', 'book') AND color IS NULL
         AND body IS NOT NULL AND length(body) > 0
         AND normalization_profile IS NULL
         AND epub_scalar_end IS NULL AND pdf_char_start IS NULL AND pdf_char_end IS NULL
         AND pdf_rectangles IS NULL
         AND ((kind = 'book'
               AND epub_spine_index IS NULL AND epub_resource_path IS NULL
               AND epub_scalar_start IS NULL AND pdf_page IS NULL)
              OR
              (kind = 'page' AND format IN ($_reflowableFormatKeys)
               AND epub_spine_index IS NOT NULL AND epub_scalar_start IS NOT NULL
               AND pdf_page IS NULL)
              OR
              (kind = 'page' AND format = 'pdf'
               AND pdf_page IS NOT NULL AND epub_spine_index IS NULL
               AND epub_resource_path IS NULL AND epub_scalar_start IS NULL)))
    ),
    CHECK (
        (normalization_profile IS NULL AND normalized_exact IS NULL
         AND normalized_prefix IS NULL AND normalized_suffix IS NULL AND original_quote IS NULL)
        OR
        (normalization_profile IS NOT NULL AND normalized_exact IS NOT NULL
         AND normalized_prefix IS NOT NULL AND normalized_suffix IS NOT NULL)
    ),
    CHECK (source_id IS NULL OR source_system IS NOT NULL),
    FOREIGN KEY (version_id, format) REFERENCES annotation_document_versions(id, format)
) STRICT;
-- Readers break equal creation times by rowid. Preserve their order.
INSERT INTO annotations_new SELECT id, version_id, format, kind, anchor_version,
    original_quote, normalization_profile, normalized_exact, normalized_prefix,
    normalized_suffix, color, body, source_system, source_id, epub_spine_index,
    epub_resource_path, epub_scalar_start, epub_scalar_end, pdf_page,
    pdf_char_start, pdf_char_end, pdf_rectangles, created_at, modified_at, deleted_at
    FROM annotations ORDER BY rowid;

DROP TABLE annotations;
DROP TABLE annotation_document_versions;
DROP TABLE annotation_documents;
DROP TABLE book_file_cache;
DROP TABLE books;
ALTER TABLE books_new RENAME TO books;
ALTER TABLE book_file_cache_new RENAME TO book_file_cache;
ALTER TABLE annotation_documents_new RENAME TO annotation_documents;
ALTER TABLE annotation_document_versions_new RENAME TO annotation_document_versions;
ALTER TABLE annotations_new RENAME TO annotations;
CREATE INDEX books_format_library_order_idx
    ON books(format, last_read DESC, date_added DESC, id DESC);
CREATE INDEX books_library_order_idx
    ON books(last_read DESC, date_added DESC, id DESC);
CREATE INDEX book_file_cache_lru_idx ON book_file_cache(kept, accessed);
CREATE INDEX annotation_document_versions_document_idx
    ON annotation_document_versions(document_id);
CREATE INDEX annotations_version_live_idx
    ON annotations(version_id, deleted_at, created_at, id);
''', rebuildsReferencedTables: true),
];

// Fixed for migration 46, independent of which formats the running app opens.
const _reflowableFormatKeys = "'epub', 'fb2', 'txt', 'markdown'";
const _annotationFormatKeys = "$_reflowableFormatKeys, 'pdf'";
const _readableFormatKeys = "$_annotationFormatKeys, 'cbz', 'cbr'";

/// A lowercase UUID of any version, as a device id is written.
const _deviceGlob =
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-'
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-'
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]'
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]';

/// A lowercase version 4 UUID, the spelling of a catalog added by address.
const _uuid4Glob =
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-'
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-4[0-9a-f][0-9a-f][0-9a-f]-'
    '[89ab][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]'
    '[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]';

/// A random version 4 UUID, evaluated once per row.
const _uuid = '''lower(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4'
    || substr(hex(randomblob(2)), 2) || '-'
    || substr('89ab', 1 + (abs(random()) % 4), 1)
    || substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))''';
