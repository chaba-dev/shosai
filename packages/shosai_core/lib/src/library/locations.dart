/// Persistent device-local associations between contents and capabilities.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../cancellation.dart';
import '../errors.dart';
import '../preferences.dart';
import '../store/store.dart';
import 'book.dart';
import 'editions.dart';
import 'files.dart';
import 'inspection.dart';
import 'location.dart';
import 'records.dart';

typedef LocatedContent = ({BookLocator locator, LocationFailure? failure});

/// What an unopened source file's contents said about it, read at the size
/// and revision it was listed with. Its cover is read separately, by
/// [LibraryLocations.previewCover].
final class SourcePreview {
  const SourcePreview({
    this.title,
    this.author,
    this.hasCover = false,
    this.comicPreview = 0,
    this.protection = BookProtection.none,
  });

  final BookProtection protection;
  final String? title;
  final String? author;
  final bool hasCover;
  // 0: legacy/other format, 1: ComicInfo read, 2: cover attempted too.
  final int comicPreview;

  static const _columns = '''title, author, cover IS NOT NULL AS has_cover,
    protection, comic_preview''';

  factory SourcePreview._fromRow(Row row) => SourcePreview(
    title: row['title'] as String?,
    author: row['author'] as String?,
    hasCover: row['has_cover'] == 1,
    protection: BookProtection.values.byName(row['protection'] as String),
    comicPreview: row['comic_preview'] as int,
  );

  bool get coverPending =>
      comicPreview == 1 && !hasCover && protection == BookProtection.none;
}

/// Location records are independent of notes and reading state. Removing a
/// connection keeps its books and locators, marking them unavailable, and
/// keeps what it admitted and hid. A later connection's scan recognizes a file
/// listed at the size and revision a removed connection admitted or hid it at,
/// and takes over that record (see [scan]); any other old file stays
/// unavailable until the adapter reads it.
///
/// The generation returned by [connect] belongs to one adapter/grant lifetime.
/// Completions from an older grant cannot restore availability after removal or
/// reconnection. This object holds only sendable database state, not adapters.
final class LibraryLocations {
  const LibraryLocations(this._store);

  final Store _store;

  /// Offer only files needing no identity/removal reconciliation. This
  /// read-only shortcut is conservative: ambiguous files wait for scan().
  Future<Set<String>> provisionalKeys(String id, List<LocationEntry> batch) =>
      _store.read(
        (db) => {
          for (final row in db.select(
            '''
          WITH candidates AS (SELECT value ->> 0 AS key, value ->> 1 AS size,
            value ->> 2 AS sha FROM json_each(?))
          SELECT key FROM candidates c WHERE NOT EXISTS (
            SELECT 1 FROM library_removed_contents r WHERE r.size IS NULL OR
            c.size IS NULL OR r.size = c.size OR r.content_hash = c.sha)
          AND NOT EXISTS (SELECT 1 FROM library_source_admissions a JOIN library_locations l
            ON l.id = a.location_id WHERE a.locator_key = c.key AND (l.id = ? OR l.removed = 1))
          AND NOT EXISTS (SELECT 1 FROM library_hidden_source_files h JOIN library_locations l
            ON l.id = h.location_id WHERE h.locator_key = c.key AND (l.id = ? OR l.removed = 1))
          ''',
            [
              jsonEncode([
                for (final e in batch) [e.key, e.size, _verifiedSha(e)],
              ]),
              id,
              id,
            ],
          ))
            row.columnAt(0) as String,
        },
      );

  /// Existing opaque file keys can identify a root-scoped source when fresh
  /// authorization cannot read the old account's identity.
  Future<List<String>> connectionKeys(String id) => _store.read(
    (db) => [
      for (final row in db.select(
        '''SELECT locator_key FROM book_locators WHERE location_id = ?
           UNION SELECT locator_key FROM library_source_files WHERE location_id = ?
           UNION SELECT locator_key FROM library_source_admissions WHERE location_id = ?
           UNION SELECT locator_key FROM library_hidden_source_files WHERE location_id = ?''',
        [id, id, id, id],
      ))
        row.columnAt(0) as String,
    ],
  );

  /// Metadata is stored per file, not in a size-limited preference value.
  /// A file that may be removed content stays out until [hideRemovedCopies]
  /// has read it.
  Future<List<({String locationId, LocationEntry entry})>> catalog({
    List<BookLocator>? locators,
  }) => _store.read(
    (db) => [
      for (final row in db.select(
        '''SELECT location_id, locator_key, name, size, revision, folder_name
           FROM library_source_files f WHERE NOT ($_unreadRemovedSuspect)
           ${locators == null ? '' : '''AND (location_id, locator_key) IN (
             SELECT json_extract(value, '\$[0]'), json_extract(value, '\$[1]')
             FROM json_each(?))'''}''',
        locators == null
            ? const []
            : [
                jsonEncode([
                  for (final l in locators) [l.locationId, l.key],
                ]),
              ],
      ))
        (
          locationId: row.columnAt(0) as String,
          entry: LocationEntry(
            key: row.columnAt(1) as String,
            name: row.columnAt(2) as String,
            isDirectory: false,
            size: row.columnAt(3) as int?,
            revision: row.columnAt(4) as String?,
            folderName: row.columnAt(5) as String?,
          ),
        ),
    ],
  );

  /// A keyset batch of eligible files whose current revision has no preview.
  /// The cursor lets a pass skip unreachable files without retaining them all.
  Future<List<BookLocator>> unpreviewedFiles(
    List<String> locationIds, {
    BookLocator? after,
  }) => _store.read(
    (db) => [
      for (final row in db.select(
        '''SELECT f.location_id, f.locator_key
      FROM library_source_files f
      JOIN library_locations l ON l.id = f.location_id AND l.removed = 0
      WHERE f.location_id IN (SELECT value FROM json_each(?))
        AND NOT ($_unreadRemovedSuspect)
        AND NOT EXISTS (SELECT 1 FROM library_source_previews p
          WHERE p.location_id = f.location_id AND p.locator_key = f.locator_key
            AND p.size IS f.size AND p.revision IS f.revision
            AND (p.comic_preview != 0 OR (lower(f.name) NOT LIKE '%.cbz'
              AND lower(f.name) NOT LIKE '%.cbr')))
        ${after == null ? '' : 'AND (f.location_id, f.locator_key) > (?, ?)'}
      ORDER BY f.location_id, f.locator_key LIMIT 50''',
        [
          jsonEncode(locationIds),
          if (after != null) ...[after.locationId, after.key],
        ],
      ))
        (locationId: row.columnAt(0) as String, key: row.columnAt(1) as String),
    ],
  );

  /// Connections with eligible cached offers, without transferring those files.
  Future<Set<String>> catalogLocations() => _store.read(
    (db) => {
      for (final row in db.select('''SELECT DISTINCT f.location_id
        FROM library_source_files f
        JOIN library_locations l ON l.id = f.location_id AND l.removed = 0
        WHERE NOT ($_unreadRemovedSuspect)'''))
        row.columnAt(0) as String,
    },
  );

  /// Worker-local visibility for edition paging. Uses the same removed-content
  /// rule as [catalog], without sending the entire listing to the caller.
  static Iterable<BookLocator> catalogKeysInTransaction(
    Database db,
    List<String> locationIds, {
    BookLocator? locator,
  }) => db
      .select(
        '''SELECT f.location_id, f.locator_key FROM library_source_files f
       JOIN library_locations l ON l.id = f.location_id AND l.removed = 0
       WHERE f.location_id IN (SELECT value FROM json_each(?))
         AND NOT ($_unreadRemovedSuspect)
         ${locator == null ? '' : 'AND f.location_id = ? AND f.locator_key = ?'}''',
        [
          jsonEncode(locationIds),
          if (locator != null) ...[locator.locationId, locator.key],
        ],
      )
      .map(
        (row) => (
          locationId: row.columnAt(0) as String,
          key: row.columnAt(1) as String,
        ),
      );

  /// The stored previews of unopened source files, without their covers.
  /// A preview is kept only while its file is listed unchanged, so each
  /// belongs to the file now in the catalog.
  Future<Map<BookLocator, SourcePreview>> previews({
    List<BookLocator>? locators,
  }) => _store.read(
    (db) => {
      for (final row in db.select(
        '''SELECT location_id, locator_key, ${SourcePreview._columns}
           FROM library_source_previews p
           ${locators == null ? '' : '''WHERE (location_id, locator_key) IN (
             SELECT json_extract(value, '\$[0]'), json_extract(value, '\$[1]')
             FROM json_each(?))'''}''',
        locators == null
            ? const []
            : [
                jsonEncode([
                  for (final l in locators) [l.locationId, l.key],
                ]),
              ],
      ))
        (
          locationId: row['location_id'] as String,
          key: row['locator_key'] as String,
        ): SourcePreview._fromRow(
          row,
        ),
    },
  );

  /// The preview cover of the unopened file at [locator], or null.
  Future<Uint8List?> previewCover(BookLocator locator) => _store.read(
    (db) =>
        db
                .select(
                  '''SELECT cover FROM library_source_previews
                     WHERE location_id = ? AND locator_key = ?''',
                  [locator.locationId, locator.key],
                )
                .firstOrNull
                ?.columnAt(0)
            as Uint8List?,
  );

  /// Record what [entry]'s contents said about it, and return the preview as
  /// stored. Ignored, and reported as null, unless the connection is still in
  /// generation [generation] and the file is still listed, unopened, at the
  /// size and revision it was read at: a preview never outlives the file or
  /// the grant it came from. A comic reread with incomplete metadata does
  /// not replace a preview for the same listed bytes, but can fill in its cover.
  Future<SourcePreview?> savePreview(
    String id,
    int generation,
    LocationEntry entry,
    BookMetadata metadata, {
    int comicPreview = 0,
  }) {
    String? text(String? value) {
      final collapsed = value?.trim().replaceAll(RegExp(r'\s+'), ' ');
      return collapsed == null ||
              collapsed.isEmpty ||
              utf8.encode(collapsed).length > 4096
          ? null
          : collapsed;
    }

    final title = text(metadata.title);
    final author = text(metadata.author);
    var publication = metadata.publication.encode();
    final incompleteComic =
        comicPreview != 0 &&
        metadata.protection != BookProtection.drm &&
        !metadata.publication.comicInspected;
    final given = metadata.cover;
    final cover = given == null || given.isEmpty || given.length > maxCoverBytes
        ? null
        : given;
    return _store.transaction((db) {
      if (!_hasGeneration(db, id, generation)) return null;
      if (db
          .select(
            '''SELECT 1 FROM library_source_files
               WHERE location_id = ? AND locator_key = ?
                 AND size IS ? AND revision IS ?''',
            [id, entry.key, entry.size, entry.revision],
          )
          .isEmpty) {
        return null;
      }
      // A preview read again from the same revision keeps the catalog's
      // assertion (RFD 25) about those bytes.
      if (entry.revision != null) {
        final kept = db
            .select(
              '''SELECT publication_metadata FROM library_source_previews
               WHERE location_id = ? AND locator_key = ? AND size IS ?
                 AND revision = ?''',
              [id, entry.key, entry.size, entry.revision],
            )
            .firstOrNull;
        // Onto the file's facts as fitted for storage, not as read.
        if (kept != null) {
          final catalog = PublicationMetadata.decode(
            kept.columnAt(0) as String?,
          );
          if (catalog.catalogGenres != null || catalog.catalogSeries != null) {
            publication = PublicationMetadata.decode(
              publication,
            ).withCatalogOf(catalog).encode();
          }
        }
      }
      if (incompleteComic && comicPreview == 2) {
        // The cover is independent of ComicInfo. Keep the saved metadata.
        db.execute(
          '''UPDATE library_source_previews SET cover = coalesce(cover, ?), comic_preview = 2
             WHERE location_id = ? AND locator_key = ? AND size IS ? AND revision IS ?''',
          [cover, id, entry.key, entry.size, entry.revision],
        );
        if (db.updatedRows != 0) {
          return SourcePreview._fromRow(
            db
                .select(
                  '''SELECT ${SourcePreview._columns} FROM library_source_previews p
               WHERE location_id = ? AND locator_key = ?''',
                  [id, entry.key],
                )
                .single,
          );
        }
      }
      final saved = db
          .select(
            '''INSERT INTO library_source_previews
             (location_id, locator_key, size, revision, title, author, cover, publication_metadata, protection, comic_preview)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(location_id, locator_key) DO UPDATE SET
             size = excluded.size, revision = excluded.revision,
             title = excluded.title, author = excluded.author,
             cover = CASE WHEN excluded.comic_preview = 1
                           AND library_source_previews.size IS excluded.size
                           AND library_source_previews.revision IS excluded.revision
                          THEN library_source_previews.cover ELSE excluded.cover END,
             publication_metadata = excluded.publication_metadata,
             protection = excluded.protection,
             comic_preview = CASE WHEN library_source_previews.size IS excluded.size
                           AND library_source_previews.revision IS excluded.revision
                          THEN max(library_source_previews.comic_preview, excluded.comic_preview)
                          ELSE excluded.comic_preview END
           WHERE NOT ? OR library_source_previews.size IS NOT excluded.size
                       OR library_source_previews.revision IS NOT excluded.revision
           RETURNING cover IS NOT NULL, comic_preview''',
            [
              id,
              entry.key,
              entry.size,
              entry.revision,
              title,
              author,
              cover,
              publication,
              metadata.protection.name,
              comicPreview,
              incompleteComic ? 1 : 0,
            ],
          )
          .singleOrNull;
      if (saved == null) return null;
      return SourcePreview(
        title: title,
        author: author,
        hasCover: saved.columnAt(0) == 1,
        comicPreview: saved.columnAt(1) as int,
        protection: metadata.protection,
      );
    });
  }

  /// Forget the connection's listing. Its admissions and hidden files stay:
  /// they say which listed file is which book, so the next scan of the same
  /// files, by this connection or one that replaces it, offers no book that
  /// is already on the shelf. The scan forgets the files it no longer lists.
  Future<void> clearCatalog(String id) => _store.transaction((db) {
    db.execute('DELETE FROM library_source_files WHERE location_id = ?', [id]);
    db.execute('DELETE FROM library_source_previews WHERE location_id = ?', [
      id,
    ]);
  });

  /// Admission is separate from source ownership: a local duplicate keeps its
  /// working local path while this mapping suppresses its source candidate.
  /// Returns false if verified facts rejected the preview's chosen group;
  /// the file is still admitted, with its content kept separately.
  /// Disable [inheritPreview] when the adapter cannot verify a source revision.
  Future<bool> admit(
    String id,
    int generation,
    LocationEntry entry,
    String hash, {
    bool inheritPreview = true,
  }) => _store.transaction(
    (db) => _admit(db, id, generation, entry, hash, inheritPreview),
  );

  /// A published download must never commit a book without its durable locator.
  /// A retry can adopt the external file and repair an older partial admission
  /// while keeping the content identity, reading state and notes.
  Future<({Book book, bool existing})> importPublished(
    String path,
    BookFormat format,
    FileFingerprint fingerprint,
    BookMetadata metadata,
    String id,
    int generation,
    List<LocationEntry> entries, {
    CatalogAcquisition? acquisition,
  }) => _store.transaction((db) {
    if (entries.isEmpty) {
      throw const CoreException.invalidRequest('A published file is required.');
    }
    final result = LibraryRecords.commitPublishedInTransaction(
      db,
      canonicalBookPath(path),
      format,
      fingerprint,
      metadata,
    );
    for (final entry in entries) {
      _locate(db, fingerprint.hash, (
        locationId: id,
        key: entry.key,
      ), generation);
      _admit(db, id, generation, entry, fingerprint.hash, false);
    }
    if (acquisition != null) {
      LibraryRecords.recordCatalogAcquisitionInTransaction(
        db,
        fingerprint.hash,
        acquisition,
      );
    }
    return (book: result.book, existing: result.duplicate);
  });

  static bool _admit(
    Database db,
    String id,
    int generation,
    LocationEntry entry,
    String hash,
    bool inheritPreview,
  ) {
    if (!_hasGeneration(db, id, generation)) {
      throw const LocationException(LocationFailure.revoked);
    }
    db.execute(
      '''UPDATE books SET display_name = COALESCE(display_name, ?),
         source_folder = COALESCE(source_folder, ?) WHERE content_hash = ?''',
      [entry.name, entry.folderName, hash],
    );
    final grouped = admitEditionFile(
      db,
      sourceEditionKey(
        (locationId: id, key: entry.key),
        entry.size,
        entry.revision,
      ),
      hash,
      inheritPreview: inheritPreview,
    );
    db.execute(
      '''INSERT INTO library_source_admissions
          (location_id, locator_key, content_hash, size, revision) VALUES (?, ?, ?, ?, ?)
          ON CONFLICT(location_id, locator_key) DO UPDATE SET
          content_hash = excluded.content_hash, size = excluded.size, revision = excluded.revision''',
      [id, entry.key, hash, entry.size, entry.revision],
    );
    db.execute(
      'DELETE FROM library_source_files WHERE location_id = ? AND locator_key = ?',
      [id, entry.key],
    );
    // A preview of these very bytes (the same revision) already matched a
    // catalog work: the book keeps that assertion until the next catalog
    // pass matches its content, so Hide 18+ never shows it in between.
    if (entry.revision != null) {
      final preview = db
          .select(
            '''SELECT publication_metadata FROM library_source_previews
             WHERE location_id = ? AND locator_key = ? AND size IS ?
               AND revision = ?''',
            [id, entry.key, entry.size, entry.revision],
          )
          .firstOrNull;
      final catalog = preview == null
          ? null
          : PublicationMetadata.decode(preview.columnAt(0) as String?);
      if (catalog != null &&
          (catalog.catalogGenres != null || catalog.catalogSeries != null)) {
        for (final row in db.select(
          'SELECT id, publication_metadata FROM books WHERE content_hash = ?',
          [hash],
        )) {
          final encoded = row.columnAt(1) as String?;
          final publication = PublicationMetadata.decode(encoded);
          // Only what the book does not know yet comes from the preview.
          final updated = publication.withCatalogOf(
            PublicationMetadata(
              catalogGenres: publication.catalogGenres == null
                  ? catalog.catalogGenres
                  : null,
              catalogSeries: publication.catalogSeries == null
                  ? catalog.catalogSeries
                  : null,
            ),
          );
          if (!identical(updated, publication)) {
            db.execute(
              'UPDATE books SET publication_metadata = ? WHERE id = ?',
              [updated.encode(), row.columnAt(0)],
            );
          }
        }
      }
    }
    // The book's own record now shows the file.
    db.execute(
      'DELETE FROM library_source_previews WHERE location_id = ? AND locator_key = ?',
      [id, entry.key],
    );
    // The content is in the library again: its other hidden copies are
    // admitted copies once more, so they stay off the shelf as duplicates.
    db.execute(
      '''INSERT INTO library_source_admissions
           (location_id, locator_key, content_hash, size, revision)
         SELECT location_id, locator_key, content_hash, size, revision
         FROM library_hidden_source_files WHERE content_hash = ?
         ON CONFLICT(location_id, locator_key) DO NOTHING''',
      [hash],
    );
    db.execute(
      'DELETE FROM library_hidden_source_files WHERE content_hash = ?',
      [hash],
    );
    return grouped;
  }

  /// Source files whose books were removed from the library, newest first.
  /// Their files are untouched in their locations; a scan leaves them off the
  /// shelf while their bytes are unchanged.
  Future<List<({String locationId, LocationEntry entry, String contentHash})>>
  hidden() => _store.read(
    (db) => [
      for (final row in db.select(
        '''SELECT h.location_id, h.locator_key, h.content_hash, h.size, h.revision
           FROM library_hidden_source_files h
           JOIN library_locations l ON l.id = h.location_id AND l.removed = 0
           ORDER BY h.hidden_at DESC, h.location_id, h.locator_key''',
      ))
        (
          locationId: row.columnAt(0) as String,
          entry: LocationEntry(
            key: row.columnAt(1) as String,
            name: (row.columnAt(1) as String).split('/').last,
            isDirectory: false,
            size: row.columnAt(3) as int?,
            revision: row.columnAt(4) as String?,
          ),
          contentHash: row.columnAt(2) as String,
        ),
    ],
  );

  /// Offer a hidden file on the shelf again. It is a candidate like a newly
  /// discovered file: opening it reads the bytes and brings the book, and the
  /// notes its content kept, back. Only this file is offered, while it holds
  /// that content at this key: its other copies, and this one moved, stay
  /// hidden until the content is in the library again.
  Future<void> unhide(BookLocator locator) => _store.transaction((db) {
    final row = db
        .select(
          '''SELECT content_hash, size, revision FROM library_hidden_source_files
             WHERE location_id = ? AND locator_key = ?''',
          [locator.locationId, locator.key],
        )
        .firstOrNull;
    if (row == null) {
      throw const CoreException.notFound('The file is not hidden.');
    }
    db.execute(
      '''INSERT INTO library_unhidden_source_files
           (location_id, locator_key, content_hash) VALUES (?, ?, ?)
         ON CONFLICT(location_id, locator_key) DO UPDATE SET
           content_hash = excluded.content_hash''',
      [locator.locationId, locator.key, row.columnAt(0)],
    );
    db.execute(
      '''INSERT INTO library_source_files
           (location_id, locator_key, name, size, revision, content_hash)
         VALUES (?, ?, ?, ?, ?, ?)
         ON CONFLICT(location_id, locator_key) DO NOTHING''',
      [
        locator.locationId,
        locator.key,
        locator.key.split('/').last,
        row.columnAt(1),
        row.columnAt(2),
        row.columnAt(0),
      ],
    );
    db.execute(
      'DELETE FROM library_hidden_source_files WHERE location_id = ? AND locator_key = ?',
      [locator.locationId, locator.key],
    );
  });

  /// Publish a complete bounded scan. Changed bytes at an admitted key become
  /// candidates again, without changing the old book identity or its notes.
  /// A hidden file (its book removed from the library) stays off the shelf
  /// while its bytes are unchanged; changed or gone, it is forgotten.
  /// Removal sticks by content, not by key: a file listed with removed
  /// content's provider-verified digest, or one read before as that content
  /// at the same revision, is hidden at its current key and returned as
  /// known. A file that may be removed content but has no digest yet is left
  /// for [hideRemovedCopies] to read.
  ///
  /// A file a removed connection admitted or hid, listed again at the same
  /// key, size and revision, is the same file reconnected: its record moves to
  /// this connection, so its book is located here and reads again, or stays
  /// off the shelf, without being offered as a new candidate.
  Future<Set<String>> scan(
    String id,
    int generation,
    List<LocationEntry> entries,
  ) => _store.transaction((db) {
    if (!_hasGeneration(db, id, generation)) {
      throw const LocationException(LocationFailure.revoked);
    }
    if (entries.length > maxDiscoveredBooks) {
      throw const CoreException.limitExceeded(
        'The source contains too many books.',
      );
    }
    final admitted = {
      for (final row in db.select(
        '''SELECT locator_key, size, revision, content_hash
           FROM library_source_admissions WHERE location_id = ?''',
        [id],
      ))
        row.columnAt(0) as String: (
          size: row.columnAt(1) as int?,
          revision: row.columnAt(2) as String?,
          hash: row.columnAt(3) as String,
        ),
    };
    final hidden = {
      for (final row in db.select(
        '''SELECT locator_key, size, revision, content_hash
           FROM library_hidden_source_files WHERE location_id = ?''',
        [id],
      ))
        row.columnAt(0) as String: (
          size: row.columnAt(1) as int?,
          revision: row.columnAt(2) as String?,
          hash: row.columnAt(3) as String,
        ),
    };
    // What removed connections admitted or hid, by file key: a file listed
    // again at the same size and revision is taken over below.
    final removedAdmitted = {
      for (final row in db.select(
        '''SELECT a.locator_key, a.location_id, a.content_hash, a.size, a.revision
           FROM library_source_admissions a
           JOIN library_locations l ON l.id = a.location_id AND l.removed = 1''',
      ))
        row.columnAt(0) as String: _RemovedRecord(
          locationId: row.columnAt(1) as String,
          contentHash: row.columnAt(2) as String,
          size: row.columnAt(3) as int?,
          revision: row.columnAt(4) as String?,
        ),
    };
    final removedHidden = {
      for (final row in db.select(
        '''SELECT h.locator_key, h.location_id, h.content_hash, h.size,
                  h.revision, h.hidden_at
           FROM library_hidden_source_files h
           JOIN library_locations l ON l.id = h.location_id AND l.removed = 1''',
      ))
        row.columnAt(0) as String: _RemovedRecord(
          locationId: row.columnAt(1) as String,
          contentHash: row.columnAt(2) as String,
          size: row.columnAt(3) as int?,
          revision: row.columnAt(4) as String?,
          hiddenAt: row.columnAt(5) as String,
        ),
    };
    // The content hashes read from files, reused while each is listed at the
    // same provider revision.
    final digests = {
      for (final row in db.select(
        '''SELECT locator_key, size, revision, content_hash FROM library_source_files
           WHERE location_id = ? AND content_hash IS NOT NULL''',
        [id],
      ))
        row.columnAt(0) as String: (
          size: row.columnAt(1) as int?,
          revision: row.columnAt(2) as String?,
          hash: row.columnAt(3) as String,
        ),
    };
    final known = <String>{};
    final present = entries.map((entry) => entry.key).toSet();
    db.execute(
      '''DELETE FROM library_source_files WHERE location_id = ?
         AND locator_key NOT IN (SELECT value FROM json_each(?))''',
      [id, jsonEncode(present.toList())],
    );
    final write = db.prepare('''INSERT INTO library_source_files
      (location_id, locator_key, name, size, revision, folder_name, content_hash)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(location_id, locator_key) DO UPDATE SET
        name = excluded.name, size = excluded.size, revision = excluded.revision,
        folder_name = excluded.folder_name, content_hash = excluded.content_hash
      WHERE name IS NOT excluded.name OR size IS NOT excluded.size
         OR revision IS NOT excluded.revision OR folder_name IS NOT excluded.folder_name
         OR content_hash IS NOT excluded.content_hash''');
    try {
      for (final listed in entries) {
        final entry = listed.withKnownSize();
        // A digest the provider reports now outranks every earlier record.
        final provided = _verifiedSha(entry);
        final admission = admitted[entry.key];
        final hiddenFile = hidden[entry.key];
        // A hidden file stays hidden only while its bytes are shown to be the
        // same: by its digest, or by an unchanged provider revision.
        final unchanged = admission != null
            ? admission.size == entry.size &&
                  admission.revision == entry.revision &&
                  (provided ?? admission.hash) == admission.hash
            : hiddenFile != null &&
                  _identifies(
                    hiddenFile.hash,
                    hiddenFile.size,
                    hiddenFile.revision,
                    entry,
                  );
        if (unchanged ||
            _reconnected(db, id, entry, removedAdmitted, removedHidden)) {
          known.add(entry.key);
          db.execute(
            'DELETE FROM library_source_files WHERE location_id = ? AND locator_key = ?',
            [id, entry.key],
          );
        } else {
          final read = digests[entry.key];
          write.execute([
            id,
            entry.key,
            entry.name,
            entry.size,
            entry.revision,
            entry.folderName,
            provided ??
                (read != null &&
                        entry.revision != null &&
                        read.size == entry.size &&
                        read.revision == entry.revision
                    ? read.hash
                    : null),
          ]);
        }
      }
    } finally {
      write.close();
    }
    // Adopt digests for series decisions before hiding their source rows.
    seriesListingScanned(db, id);
    // Removed content is hidden at whatever key or revision it is listed.
    known.addAll(hideRemovedSourceFiles(db, locationId: id));
    // A preview belongs to the bytes it was read from: one whose file went,
    // changed, or is now a known book is forgotten.
    db.execute(
      '''DELETE FROM library_source_previews WHERE location_id = ?
         AND NOT EXISTS (SELECT 1 FROM library_source_files f
           WHERE f.location_id = library_source_previews.location_id
             AND f.locator_key = library_source_previews.locator_key
             AND f.size IS library_source_previews.size
             AND f.revision IS library_source_previews.revision)''',
      [id],
    );
    for (final row in db.select(
      'SELECT locator_key FROM book_locators WHERE location_id = ?',
      [id],
    )) {
      final key = row.columnAt(0) as String;
      if (!present.contains(key)) {
        db.execute(
          """UPDATE book_locators SET failure = 'missing'
             WHERE location_id = ? AND locator_key = ? AND failure IS NOT 'missing'""",
          [id, key],
        );
      }
    }
    for (final key in admitted.keys.where((key) => !present.contains(key))) {
      db.execute(
        'DELETE FROM library_source_admissions WHERE location_id = ? AND locator_key = ?',
        [id, key],
      );
    }
    for (final key in hidden.keys.where((key) => !known.contains(key))) {
      db.execute(
        'DELETE FROM library_hidden_source_files WHERE location_id = ? AND locator_key = ?',
        [id, key],
      );
    }
    for (final row in db.select(
      'SELECT locator_key FROM library_unhidden_source_files WHERE location_id = ?',
      [id],
    )) {
      if (!present.contains(row.columnAt(0))) {
        db.execute(
          'DELETE FROM library_unhidden_source_files WHERE location_id = ? AND locator_key = ?',
          [id, row.columnAt(0)],
        );
      }
    }
    return known;
  });

  /// Read the files [scan] listed in [location] that may be content the
  /// reader removed: those without a digest whose size matches removed
  /// content, or whose size is unknown on either side. Each that is removed
  /// content is hidden at whatever key or revision it is now. Returns the keys
  /// not to offer: those hidden, and those that could not be read, or changed
  /// while read, which the next scan reads again. A file read as other content
  /// keeps its digest while its revision is unchanged, so it is not read again.
  /// Stops with [LocationFailure.revoked] once [generation] is stale.
  Future<Set<String>> hideRemovedCopies(
    LibraryLocation location,
    int generation, {
    CancellationToken? cancellation,
  }) async {
    final id = location.id;
    // Store callbacks run on its worker: results come back as return values.
    final (scans, suspects) = await _store.read((db) {
      if (!_hasGeneration(db, id, generation)) {
        throw const LocationException(LocationFailure.revoked);
      }
      return (
        seriesListingScans(db, id),
        [
          for (final row in db.select(
            '''SELECT locator_key, size, revision FROM library_source_files f
             WHERE location_id = ? AND $_unreadRemovedSuspect
             ORDER BY locator_key''',
            [id],
          ))
            (
              key: row.columnAt(0) as String,
              size: row.columnAt(1) as int?,
              revision: row.columnAt(2) as String?,
            ),
        ],
      );
    });
    final withheld = <String>{};
    for (final file in suspects) {
      cancellation.throwIfCancelled();
      if (!await _store.read((db) => _hasGeneration(db, id, generation))) {
        throw const LocationException(LocationFailure.revoked);
      }
      String? hash;
      try {
        hash = await _digest(location, file.key, file.size, cancellation);
        // The bytes are the listed file's only if it did not change while
        // they were read.
        final current = (await location.stat(
          file.key,
          cancellation: cancellation,
        )).withKnownSize();
        if (current.revision != file.revision ||
            (file.size != null && current.size != file.size)) {
          hash = null;
        }
      } on LocationException {
        hash = null;
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
        hash = null;
      }
      cancellation.throwIfCancelled();
      final digest = hash;
      if (digest == null) {
        withheld.add(file.key);
        continue;
      }
      final offered = await _store.transaction((db) {
        if (!_hasGeneration(db, id, generation)) {
          throw const LocationException(LocationFailure.revoked);
        }
        // Listed again while read: the bytes may not be the listed file's.
        if (seriesListingScans(db, id) != scans) return false;
        db.execute(
          '''UPDATE library_source_files SET content_hash = ?
             WHERE location_id = ? AND locator_key = ?
               AND size IS ? AND revision IS ?''',
          [digest, id, file.key, file.size, file.revision],
        );
        // Not updated: the listing changed while it was read.
        if (db.updatedRows == 0) return false;
        adoptSeriesDigest(
          db,
          (locationId: id, key: file.key),
          file.size,
          file.revision,
          digest,
        );
        if (!isRemovedSourceFile(db, id, file.key, digest)) return true;
        hideSourceFile(db, id, file.key, digest, file.size, file.revision);
        return false;
      });
      if (!offered) withheld.add(file.key);
    }
    if (!await _store.read((db) => _hasGeneration(db, id, generation))) {
      throw const LocationException(LocationFailure.revoked);
    }
    return withheld;
  }

  /// Read the files of [location] whose content is still unidentified, so
  /// series decisions and collections name their bytes: [keys] while the
  /// reader chooses them, those with a revision too, since a collection
  /// holds only content; else those with neither a provider digest nor a
  /// revision that such decisions or collections already name, whose digest
  /// each scan forgets. A file read at a revision keeps its digest while the
  /// revision stands. A file that cannot be read, or changes while read,
  /// stays unidentified. Stops with [LocationFailure.revoked] once
  /// [generation] is stale.
  Future<void> readSeriesDigests(
    LibraryLocation location,
    int generation, {
    List<String>? keys,
    CancellationToken? cancellation,
  }) async {
    final id = location.id;
    final chosen = keys == null ? null : jsonEncode(keys);
    final (scans, files) = await _store.transaction((db) {
      if (!_hasGeneration(db, id, generation)) {
        throw const LocationException(LocationFailure.revoked);
      }
      // A marker lasts while a decision names its digest, even while the
      // file is briefly absent; only files listed now are read.
      if (chosen == null) {
        db.execute(
          '''DELETE FROM series_read_sources WHERE location_id = ?1 AND
          'hash:' || content_hash NOT IN (SELECT file_key FROM series_file_corrections
            ${_hasTable(db, 'collection_members') ? 'UNION ALL SELECT file_key FROM collection_members' : ''}
            ${_hasTable(db, 'series_rejections') ? 'UNION ALL SELECT file_key FROM series_rejections' : ''}
            ${_hasTable(db, 'series_split_members') ? 'UNION ALL SELECT file_key FROM series_split_members' : ''}
            ${_hasTable(db, 'genre_corrections') ? 'UNION ALL SELECT file_key FROM genre_corrections' : ''})''',
          [id],
        );
      }
      return (
        seriesListingScans(db, id),
        [
          for (final row in db.select(
            '''SELECT locator_key, size, revision FROM library_source_files
          WHERE location_id = ?1 AND content_hash IS NULL
            AND ${chosen == null ? 'revision IS NULL AND locator_key IN (SELECT locator_key FROM series_read_sources WHERE location_id = ?1)' : 'locator_key IN (SELECT value FROM json_each(?2))'}
          ORDER BY locator_key''',
            [id, ?chosen],
          ))
            (
              key: row.columnAt(0) as String,
              size: row.columnAt(1) as int?,
              revision: row.columnAt(2) as String?,
            ),
        ],
      );
    });
    for (final file in files) {
      cancellation.throwIfCancelled();
      String? hash;
      try {
        hash = await _digest(location, file.key, file.size, cancellation);
        final current = (await location.stat(
          file.key,
          cancellation: cancellation,
        )).withKnownSize();
        if (current.revision != file.revision ||
            (file.size != null && current.size != file.size)) {
          hash = null;
        }
      } on LocationException {
        hash = null;
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
        hash = null;
      }
      final digest = hash;
      if (digest == null) continue;
      final stale = await _store.transaction((db) {
        if (!_hasGeneration(db, id, generation)) {
          throw const LocationException(LocationFailure.revoked);
        }
        // Listed again while read: other bytes may be at this place now, and
        // that listing's files are read by the next call.
        if (seriesListingScans(db, id) != scans) return true;
        db.execute(
          '''UPDATE library_source_files SET content_hash = ?
          WHERE location_id = ? AND locator_key = ? AND size IS ?
            AND revision IS ? AND content_hash IS NULL''',
          [digest, id, file.key, file.size, file.revision],
        );
        if (db.updatedRows > 0) {
          // Decisions that named the file by its revision now name it by
          // its content.
          adoptSeriesDigest(
            db,
            (locationId: id, key: file.key),
            file.size,
            file.revision,
            digest,
          );
          db.execute(
            'UPDATE edition_page_state SET generation = generation + 1',
          );
        }
        return false;
      });
      if (stale) return;
    }
  }

  /// Adopt a connection generation and its optional preference changes in one
  /// transaction, so credential replacement cannot leave a half-connected source.
  Future<int> connect(
    String id,
    String label, {
    Map<String, String> preferences = const {},
  }) {
    _checkText(id, 1024);
    _checkText(label, 1024);
    return _store.transaction((db) {
      if (preferences.isNotEmpty) {
        Preferences.setAllInTransaction(db, preferences);
      }
      db.execute(
        '''INSERT INTO library_locations (id, label) VALUES (?, ?)
           ON CONFLICT(id) DO UPDATE SET label = excluded.label,
             generation = generation + 1, removed = 0''',
        [id, label],
      );
      return db
              .select('SELECT generation FROM library_locations WHERE id = ?', [
                id,
              ])
              .first
              .columnAt(0)
          as int;
    });
  }

  /// Renames a source while keeping its generation, so a scan, download or
  /// admission already under way for it stays valid. Writes [preferences] in
  /// the same transaction.
  Future<void> rename(
    String id,
    String label, {
    Map<String, String> preferences = const {},
  }) {
    _checkText(label, 1024);
    return _store.transaction((db) {
      if (preferences.isNotEmpty) {
        Preferences.setAllInTransaction(db, preferences);
      }
      db.execute('UPDATE library_locations SET label = ? WHERE id = ?', [
        label,
        id,
      ]);
    });
  }

  /// Associate already identified content with another device-local copy.
  /// The book must exist; keys never become content identities.
  Future<void> locate(
    String contentHash,
    BookLocator locator, {
    required int generation,
  }) async {
    _checkText(locator.key, 16384);
    final accepted = await _store.transaction((db) {
      if (!_hasGeneration(db, locator.locationId, generation)) return false;
      _locate(db, contentHash, locator, generation);
      return true;
    });
    if (!accepted) throw const LocationException(LocationFailure.revoked);
  }

  static void _locate(
    Database db,
    String contentHash,
    BookLocator locator,
    int generation,
  ) {
    _checkText(locator.key, 16384);
    if (!_hasGeneration(db, locator.locationId, generation)) {
      throw const LocationException(LocationFailure.revoked);
    }
    if (db.select('SELECT 1 FROM books WHERE content_hash = ?', [
      contentHash,
    ]).isEmpty) {
      throw const CoreException.notFound('The content is not in the library.');
    }
    db.execute(
      '''INSERT INTO book_locators
             (content_hash, location_id, locator_key, failure)
           VALUES (?, ?, ?, NULL)
           ON CONFLICT(content_hash, location_id, locator_key)
           DO UPDATE SET failure = NULL''',
      [contentHash, locator.locationId, locator.key],
    );
  }

  Future<List<LocatedContent>> copies(String contentHash) => _store.read(
    (db) => [
      for (final row in db.select(
        '''SELECT location_id, locator_key, failure FROM book_locators
           WHERE content_hash = ? ORDER BY location_id, locator_key''',
        [contentHash],
      ))
        (
          locator: (
            locationId: row.columnAt(0) as String,
            key: row.columnAt(1) as String,
          ),
          failure: switch (row.columnAt(2)) {
            null => null,
            final String name => LocationFailure.values.byName(name),
            _ => throw const CoreException.malformed('Invalid location state.'),
          },
        ),
    ],
  );

  /// Writes [preferences] in the same transaction, so a connection's saved
  /// configuration never outlives or predates its removal.
  Future<void> remove(
    String id, {
    Map<String, String> preferences = const {},
  }) => _store.transaction((db) {
    if (preferences.isNotEmpty) {
      Preferences.setAllInTransaction(db, preferences);
    }
    db.execute(
      '''UPDATE library_locations SET removed = 1, generation = generation + 1
         WHERE id = ?''',
      [id],
    );
    db.execute(
      "UPDATE book_locators SET failure = 'revoked' WHERE location_id = ?",
      [id],
    );
  });

  /// Reconcile a complete metadata scan, without claiming to verify bytes.
  /// Return identified keys so discovery never invents identities for files
  /// that have not been read. Missing files retain their books and notes.
  Future<Set<String>> reconcile(
    String id,
    int generation,
    Set<String> present,
  ) => _store.transaction((db) {
    if (!_hasGeneration(db, id, generation)) {
      throw const LocationException(LocationFailure.revoked);
    }
    final keys = <String>{};
    for (final row in db.select(
      'SELECT locator_key FROM book_locators WHERE location_id = ?',
      [id],
    )) {
      final key = row.columnAt(0) as String;
      keys.add(key);
      if (!present.contains(key)) {
        db.execute(
          "UPDATE book_locators SET failure = 'missing' WHERE location_id = ? AND locator_key = ?",
          [id, key],
        );
      }
    }
    return keys;
  });

  /// A failed folder listing or grant acquisition affects the connection as a
  /// whole. A successful metadata listing does not validate any book's bytes.
  Future<void> unavailable(
    String id,
    int generation,
    LocationFailure failure,
  ) => _store.transaction(
    (db) => _connectionFailure(db, id, generation, failure),
  );

  /// An adapter can lose its grant before it opens a stream (for example a
  /// desktop folder disappearing). Record that failure with the same lifetime
  /// guards as streamed reads; it must not bypass availability accounting.
  Future<void> failed(
    String contentHash,
    BookLocator locator, {
    required int generation,
    required LocationFailure failure,
  }) => _observed(
    locator.locationId,
    generation,
    contentHash,
    locator.key,
    failure,
  );

  /// Check failed links against their original content identity, without
  /// admitting files, replacing cached copies or reconciling the catalog.
  /// Streams full contents with a size bound; only verified, still-current
  /// links lose their failure. A failed check leaves its old record intact.
  Future<({int verified, int unavailable})> revalidate(
    LibraryLocation location,
    int generation, {
    CancellationToken? cancellation,
  }) async {
    cancellation.throwIfCancelled();
    final id = location.id;
    final copies = await _store.read(
      (db) => [
        for (final row in db.select(
          '''SELECT l.content_hash, l.locator_key, b.file_size
           FROM book_locators l JOIN books b ON b.content_hash = l.content_hash
           WHERE l.location_id = ? AND l.failure IS NOT NULL
           ORDER BY l.content_hash, l.locator_key''',
          [id],
        ))
          (
            hash: row.columnAt(0) as String,
            key: row.columnAt(1) as String,
            size: row.columnAt(2) as int,
          ),
      ],
    );
    var verified = 0;
    var unavailable = 0;
    for (final copy in copies) {
      cancellation.throwIfCancelled();
      if (!await _store.read((db) => _hasGeneration(db, id, generation))) {
        throw const CoreException.cancelled();
      }
      try {
        if (!await _matchesContents(location, copy, cancellation)) {
          unavailable++;
          continue;
        }
        cancellation.throwIfCancelled();
        if (!await _observed(id, generation, copy.hash, copy.key, null)) {
          throw const CoreException.cancelled();
        }
        verified++;
      } on LocationException {
        // One inaccessible file must not erase another file's successful
        // verification or invalidate a working source's authorization.
        unavailable++;
      }
    }
    cancellation.throwIfCancelled();
    if (!await _store.read((db) => _hasGeneration(db, id, generation))) {
      throw const CoreException.cancelled();
    }
    return (verified: verified, unavailable: unavailable);
  }

  /// Read just the requested file/range; record expected availability failures
  /// without removing the book or changing any of its annotations.
  Stream<List<int>> read(
    LibraryLocation location,
    int generation,
    String contentHash,
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) async* {
    if (start < 0 || (end != null && end < start)) {
      throw const CoreException.invalidRequest('Invalid byte range.');
    }
    cancellation.throwIfCancelled();
    // Capture only records in StoreBody, never the platform adapter.
    final id = location.id;
    final accepted = await _store.read((db) {
      if (!_hasGeneration(db, id, generation)) return false;
      if (db
          .select(
            '''SELECT 1 FROM book_locators WHERE content_hash = ?
           AND location_id = ? AND locator_key = ?''',
            [contentHash, id, key],
          )
          .isEmpty) {
        throw const CoreException.notFound('The book locator is not recorded.');
      }
      return true;
    });
    if (!accepted) throw const LocationException(LocationFailure.revoked);
    cancellation.throwIfCancelled();
    try {
      await for (final chunk in location.read(
        key,
        start: start,
        end: end,
        cancellation: cancellation,
      )) {
        cancellation.throwIfCancelled();
        yield chunk;
      }
      cancellation.throwIfCancelled();
      await _observed(id, generation, contentHash, key, null);
    } on LocationException catch (error) {
      await _observed(id, generation, contentHash, key, error.failure);
      rethrow;
    }
  }

  Future<bool> _observed(
    String id,
    int generation,
    String hash,
    String key,
    LocationFailure? failure,
  ) => _store.transaction((db) {
    // A revoked grant affects all its files, not merely the requested one.
    if (failure == LocationFailure.revoked) {
      _connectionFailure(db, id, generation, failure!);
    } else {
      db.execute(
        '''UPDATE book_locators SET failure = ?
           WHERE content_hash = ? AND location_id = ? AND locator_key = ?
           AND EXISTS (SELECT 1 FROM library_locations
             WHERE id = ? AND generation = ? AND removed = 0)''',
        [failure?.name, hash, id, key, id, generation],
      );
    }
    return db.updatedRows > 0;
  });
}

// Keep stream callbacks (and their cancellation token) out of the lexical
// context of StoreBody closures sent to the database isolate.
Future<bool> _matchesContents(
  LibraryLocation location,
  ({String hash, String key, int size}) copy,
  CancellationToken? cancellation,
) async {
  var size = 0;
  final digest = await sha256
      .bind(
        location.read(copy.key, cancellation: cancellation).map((chunk) {
          cancellation.throwIfCancelled();
          size += chunk.length;
          if (size > copy.size) {
            throw const LocationException(LocationFailure.missing);
          }
          return chunk;
        }),
      )
      .single;
  cancellation.throwIfCancelled();
  return size == copy.size && digest.toString() == copy.hash;
}

/// The content hash of the file at [key] if it holds exactly [size] bytes,
/// or any number up to the book limit when [size] is unknown, else null.
/// Stops reading at the first chunk past that.
Future<String?> _digest(
  LibraryLocation location,
  String key,
  int? size,
  CancellationToken? cancellation,
) async {
  final limit = size ?? maxBookInputBytes;
  var read = 0;
  final digest = await sha256
      .bind(
        location.read(key, cancellation: cancellation).map((chunk) {
          cancellation.throwIfCancelled();
          read += chunk.length;
          if (read > limit) {
            throw const LocationException(LocationFailure.missing);
          }
          return chunk;
        }),
      )
      .single;
  return size == null || read == size ? digest.toString() : null;
}

/// The SHA-256 its provider verified for [entry], or null.
String? _verifiedSha(LocationEntry entry) {
  final sha = entry.sha256?.toLowerCase();
  return sha != null && _sha256Hex.hasMatch(sha) ? sha : null;
}

final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// A listed file, aliased `f`, that may be removed content and has not been
/// read: no digest yet, and a size that matches removed content or is not
/// known on one side. Kept off the shelf until [LibraryLocations.hideRemovedCopies]
/// has read it.
const _unreadRemovedSuspect = '''(f.content_hash IS NULL AND EXISTS (
    SELECT 1 FROM library_removed_contents r
    WHERE r.size IS NULL OR f.size IS NULL OR r.size = f.size))''';

/// What a removed connection admitted or hid: the file's key, size and
/// revision, the book it was, and when it was hidden.
class _RemovedRecord {
  const _RemovedRecord({
    required this.locationId,
    required this.contentHash,
    required this.size,
    required this.revision,
    this.hiddenAt,
  });

  final String locationId;
  final String contentHash;
  final int? size;
  final String? revision;
  final String? hiddenAt;

  bool matches(LocationEntry entry) =>
      _identifies(contentHash, size, revision, entry);
}

/// Whether [entry] is shown to hold content [hash], recorded at [size] and
/// [revision]: the same size, and its provider's digest is [hash] or, without
/// one, its revision is the same known revision. Equal unknown revisions
/// prove nothing.
bool _identifies(
  String hash,
  int? size,
  String? revision,
  LocationEntry entry,
) =>
    size == entry.size &&
    switch (_verifiedSha(entry)) {
      final sha? => sha == hash,
      null => revision != null && revision == entry.revision,
    };

/// Move the record a removed connection kept of [entry], listed by [id] at the
/// size and revision it was admitted or hidden at, to [id]. An admitted file
/// keeps its admission; where the removed connection also located its book,
/// that locator moves to [id] and reads again. A hidden file stays off the
/// shelf. Reports whether such a record was found.
bool _reconnected(
  Database db,
  String id,
  LocationEntry entry,
  Map<String, _RemovedRecord> removedAdmitted,
  Map<String, _RemovedRecord> removedHidden,
) {
  final admission = removedAdmitted[entry.key];
  if (admission != null && admission.matches(entry)) {
    db.execute(
      '''INSERT INTO library_source_admissions
           (location_id, locator_key, content_hash, size, revision)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(location_id, locator_key) DO UPDATE SET
           content_hash = excluded.content_hash, size = excluded.size,
           revision = excluded.revision''',
      [id, entry.key, admission.contentHash, entry.size, entry.revision],
    );
    // Admission and location are separate: a book that was only admitted
    // from the removed connection (its working source is a local import) is
    // not made to depend on this one.
    db.execute(
      '''INSERT INTO book_locators
           (content_hash, location_id, locator_key, failure)
         SELECT content_hash, ?, locator_key, NULL FROM book_locators
         WHERE content_hash = ? AND location_id = ? AND locator_key = ?
         ON CONFLICT(content_hash, location_id, locator_key)
         DO UPDATE SET failure = NULL''',
      [id, admission.contentHash, admission.locationId, entry.key],
    );
    // The file is a book here now, not a hidden file this connection once
    // knew at other bytes.
    db.execute(
      'DELETE FROM library_hidden_source_files WHERE location_id = ? AND locator_key = ?',
      [id, entry.key],
    );
    db.execute(
      'DELETE FROM library_source_admissions WHERE location_id = ? AND locator_key = ?',
      [admission.locationId, entry.key],
    );
    db.execute(
      '''DELETE FROM book_locators
         WHERE content_hash = ? AND location_id = ? AND locator_key = ?''',
      [admission.contentHash, admission.locationId, entry.key],
    );
    return true;
  }
  final hidden = removedHidden[entry.key];
  if (hidden == null || !hidden.matches(entry)) return false;
  // The reader unhid this file here: it is offered, not taken over hidden.
  if (db
      .select(
        '''SELECT 1 FROM library_unhidden_source_files
           WHERE location_id = ? AND locator_key = ? AND content_hash = ?''',
        [id, entry.key, hidden.contentHash],
      )
      .isNotEmpty) {
    return false;
  }
  // Hidden here like any other file, keeping when it was first hidden.
  hideSourceFile(
    db,
    id,
    entry.key,
    hidden.contentHash,
    entry.size,
    entry.revision,
  );
  db.execute(
    '''UPDATE library_hidden_source_files SET hidden_at = ?
       WHERE location_id = ? AND locator_key = ?''',
    [hidden.hiddenAt, id, entry.key],
  );
  db.execute(
    'DELETE FROM library_hidden_source_files WHERE location_id = ? AND locator_key = ?',
    [hidden.locationId, entry.key],
  );
  return true;
}

void _connectionFailure(
  Database db,
  String id,
  int generation,
  LocationFailure failure,
) {
  db.execute(
    '''UPDATE book_locators SET failure = ? WHERE location_id = ?
       AND EXISTS (SELECT 1 FROM library_locations
         WHERE id = ? AND generation = ? AND removed = 0)''',
    [failure.name, id, id, generation],
  );
  if (failure == LocationFailure.revoked) {
    db.execute(
      '''UPDATE library_locations SET generation = generation + 1, removed = 1
         WHERE id = ? AND generation = ? AND removed = 0''',
      [id, generation],
    );
  }
}

bool _hasGeneration(Database db, String id, int generation) => db
    .select(
      '''SELECT 1 FROM library_locations
       WHERE id = ? AND generation = ? AND removed = 0''',
      [id, generation],
    )
    .isNotEmpty;

void _checkText(String value, int maxLength) {
  if (value.isEmpty || value.length > maxLength || value.contains('\u0000')) {
    throw const CoreException.invalidRequest('Invalid location identifier.');
  }
}

// A store opened at an older schema lacks later tables.
bool _hasTable(Database db, String name) => db.select(
  'SELECT 1 FROM sqlite_schema WHERE type = ? AND name = ?',
  ['table', name],
).isNotEmpty;
