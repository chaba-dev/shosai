/// The library's database records. Every query the library makes is here.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../annotations/records.dart';
import '../errors.dart';
import '../store/store.dart';
import '../genres/genre_search.dart' show BookGenres, adultFileSql;
import 'book.dart';
import 'editions.dart' show PublicationMetadata, publicationOf;
import 'files.dart';
import 'inspection.dart';
import 'location.dart';
import 'locations.dart';

/// Library queries over the store.
///
/// Holds nothing but the [Store], so the bodies it sends to the store's
/// worker may capture it; the [Library] facade, which also holds locks and
/// inspectors, never builds a body itself.
final class LibraryRecords {
  const LibraryRecords(this._store);

  final Store _store;

  Future<Book?> book(int id) => _store.read((db) => _bookById(db, id));

  Future<Book?> bookWithContent(String hash) =>
      _store.read((db) => _bookByHash(db, hash));

  /// Records that the bytes [hash] were downloaded from [acquisition]. The
  /// latest acquisition of the same bytes stands.
  Future<void> recordCatalogAcquisition(
    String hash,
    CatalogAcquisition acquisition,
  ) => _store.transaction(
    (db) => recordCatalogAcquisitionInTransaction(db, hash, acquisition),
  );

  /// [recordCatalogAcquisition] inside the caller's transaction, so the
  /// record commits with the book it belongs to.
  static void recordCatalogAcquisitionInTransaction(
    Database db,
    String hash,
    CatalogAcquisition acquisition,
  ) => db.execute(
    '''INSERT INTO catalog_acquisitions
       (content_hash, source_id, source_edition_id, book_id)
       VALUES (?, ?, ?, ?)
       ON CONFLICT (content_hash) DO UPDATE SET
         source_id = excluded.source_id,
         source_edition_id = excluded.source_edition_id,
         book_id = excluded.book_id,
         acquired_at = excluded.acquired_at''',
    [hash, acquisition.sourceId, acquisition.editionId, acquisition.bookId],
  );

  /// The next books after [after], in id order, at most 50, with their
  /// stored publication facts and catalog acquisition (RFD 25); null when
  /// none are left.
  Future<
    ({
      int through,
      List<
        ({
          Book book,
          String? encoded,
          PublicationMetadata publication,
          CatalogAcquisition? acquisition,
        })
      >
      books,
    })?
  >
  catalogGenreWindow(int after, {int limit = 50}) => _store.read((db) {
    final rows = db.select(
      '''SELECT $bookColumns, publication_metadata,
           (SELECT json_array(source_id, source_edition_id, book_id)
            FROM catalog_acquisitions a
            WHERE a.content_hash = books.content_hash) AS acquisition
         FROM books WHERE id > ? ORDER BY id LIMIT ?''',
      [after, limit],
    );
    if (rows.isEmpty) return null;
    return (
      through: rows.last['id'] as int,
      books: [
        for (final row in rows)
          if (bookFromRow(row) case final book)
            (
              book: book,
              encoded: row['publication_metadata'] as String?,
              publication: publicationOf(
                row['publication_metadata'] as String?,
                book,
              ),
              acquisition: _acquisitionOf(row['acquisition']),
            ),
      ],
    );
  });

  /// The content [hash]'s genres as each source gives them (RFD 25): an
  /// opened book's publication, else an unopened source file's preview
  /// with that verified digest.
  Future<BookGenres> bookGenres(String hash) => _store.read((db) {
    final encoded =
        (db.select(
                  'SELECT publication_metadata FROM books WHERE content_hash = ?',
                  [hash],
                ).firstOrNull ??
                db
                    .select(
                      '''SELECT p.publication_metadata FROM library_source_files f
                     JOIN library_source_previews p
                       ON p.location_id = f.location_id
                      AND p.locator_key = f.locator_key
                      AND p.size IS f.size AND p.revision IS f.revision
                     WHERE f.content_hash = ? LIMIT 1''',
                      [hash],
                    )
                    .firstOrNull)?['publication_metadata']
            as String?;
    final publication = PublicationMetadata.decode(encoded);
    return BookGenres(
      file: publication.genres?.ids ?? const [],
      catalog: publication.catalogGenres,
      corrections: {
        for (final row in db.select(
          'SELECT kind, ids FROM genre_corrections WHERE file_key = ?',
          ['hash:$hash'],
        ))
          row['kind'] as String: (jsonDecode(row['ids'] as String) as List)
              .cast<String>(),
      },
    );
  });

  /// Sets the reader's values for each kind in [corrections] on every
  /// content in [hashes], in one transaction; a null value drops that
  /// correction, so the catalog's and the file's values stand again. A
  /// changed audience can change which books Hide 18+ leaves out, so it
  /// tells every cached shelf to read again.
  Future<void> setGenreCorrections(
    List<String> hashes,
    Map<String, List<String>?> corrections,
  ) => _store.transaction((db) {
    for (final hash in hashes) {
      for (final MapEntry(key: kind, value: ids) in corrections.entries) {
        if (ids == null) {
          db.execute(
            'DELETE FROM genre_corrections WHERE file_key = ? AND kind = ?',
            ['hash:$hash', kind],
          );
        } else {
          db.execute(
            '''INSERT INTO genre_corrections (file_key, kind, ids)
               VALUES (?, ?, ?)
               ON CONFLICT (file_key, kind) DO UPDATE SET
                 ids = excluded.ids, decided_at = excluded.decided_at''',
            ['hash:$hash', kind, jsonEncode(ids)],
          );
        }
      }
      // A digest read from a file with no revision is forgotten on each
      // scan, so the file is read again while a correction names it.
      db.execute(
        '''INSERT OR IGNORE INTO series_read_sources
        SELECT location_id, locator_key, content_hash FROM library_source_files
        WHERE content_hash = ? AND revision IS NULL''',
        [hash],
      );
    }
    if (corrections.containsKey('audience')) {
      db.execute('UPDATE edition_page_state SET generation = generation + 1');
    }
  });

  /// Up to 50 unopened source files' previews after rowid [after] whose
  /// publication could name a catalog work or holds a catalog assertion,
  /// for [Library.refreshCatalogWorks]; null when none are left.
  Future<
    ({
      int through,
      List<
        ({
          String location,
          String locator,
          int? size,
          String? revision,
          String encoded,
          PublicationMetadata publication,
          CatalogAcquisition? acquisition,
          bool comic,
        })
      >
      previews,
    })?
  >
  catalogPreviewWindow(int after) => _store.read((db) {
    final rows = db.select(
      '''SELECT p.rowid AS row, p.location_id, p.locator_key, p.size,
           p.revision, p.publication_metadata, p.comic_preview != 0 AS comic,
           (SELECT json_array(a.source_id, a.source_edition_id, a.book_id)
            FROM library_source_files f JOIN catalog_acquisitions a
              ON a.content_hash = f.content_hash
            WHERE f.location_id = p.location_id
              AND f.locator_key = p.locator_key
              AND f.size IS p.size AND f.revision IS p.revision) AS acquisition
         FROM library_source_previews p WHERE p.rowid > ?
         ORDER BY p.rowid LIMIT 50''',
      [after],
    );
    if (rows.isEmpty) return null;
    return (
      through: rows.last['row'] as int,
      previews: [
        for (final row in rows)
          if (row['publication_metadata'] case final String encoded)
            (
              location: row['location_id'] as String,
              locator: row['locator_key'] as String,
              size: row['size'] as int?,
              revision: row['revision'] as String?,
              encoded: encoded,
              publication: PublicationMetadata.decode(encoded),
              acquisition: _acquisitionOf(row['acquisition']),
              comic: row['comic'] == 1,
            ),
      ],
    );
  });

  /// The unopened files of [location], or only those of [keys], that have
  /// a preview and whose verified bytes were downloaded from the catalog
  /// (RFD 25), each as its location, locator and digest. When one first
  /// appears a catalog match is due: the work the bytes are now is the
  /// catalog's to say, not the one they were downloaded as.
  Future<Set<String>> acquiredPreviews(String location, {List<String>? keys}) =>
      _store.read(
        (db) => {
          for (final row in db.select(
            '''SELECT f.locator_key, f.content_hash
            FROM library_source_previews p
            JOIN library_source_files f ON f.location_id = p.location_id
              AND f.locator_key = p.locator_key AND f.size IS p.size
              AND f.revision IS p.revision
            JOIN catalog_acquisitions a ON a.content_hash = f.content_hash
            WHERE p.location_id = ?1
              ${keys == null ? '' : 'AND p.locator_key IN (SELECT value FROM json_each(?2))'}''',
            [location, if (keys != null) jsonEncode(keys)],
          ))
            jsonEncode([location, row.columnAt(0), row.columnAt(1)]),
        },
      );

  /// Store [publication] for the preview of [locator] in [location] while
  /// it still describes the listing at [size] and [revision] with
  /// [encoded]; false when a rescan or another writer changed it.
  Future<bool> updatePreviewPublication(
    String location,
    String locator,
    int? size,
    String? revision,
    String encoded,
    PublicationMetadata publication,
  ) => _store.transaction((db) {
    db.execute(
      '''UPDATE library_source_previews SET publication_metadata = ?
         WHERE location_id = ? AND locator_key = ? AND size IS ?
           AND revision IS ? AND publication_metadata IS ?''',
      [publication.encode(), location, locator, size, revision, encoded],
    );
    return db.updatedRows != 0;
  });

  /// The catalog edition the bytes [hash] were downloaded from, or null.
  Future<CatalogAcquisition?> catalogAcquisition(String hash) => _store.read(
    (db) => db
        .select(
          '''SELECT source_id, source_edition_id, book_id
             FROM catalog_acquisitions WHERE content_hash = ?''',
          [hash],
        )
        .map(
          (row) => (
            sourceId: row['source_id'] as String,
            editionId: row['source_edition_id'] as String,
            bookId: row['book_id'] as String,
          ),
        )
        .firstOrNull,
  );

  Future<void> updateProtection(
    int id,
    String hash,
    BookProtection protection,
  ) => _store.transaction(
    (db) => db.execute(
      '''UPDATE books SET protection = ?, protection_checked = 1
           WHERE id = ? AND content_hash = ?''',
      [protection.name, id, hash],
    ),
  );

  /// Replaces the file's facts about book [id] while it holds [hash]. The
  /// catalog's assertion (RFD 25) is about the same content, so it is kept.
  Future<void> updateMetadata(int id, String hash, BookMetadata metadata) =>
      _store.transaction((db) {
        final stored = db
            .select(
              '''SELECT publication_metadata FROM books
               WHERE id = ? AND content_hash = ?''',
              [id, hash],
            )
            .firstOrNull;
        // Onto the file's facts as fitted for storage, not as read, so a
        // large read never crowds out the catalog's own allowances.
        final publication = stored == null
            ? metadata.publication
            : PublicationMetadata.decode(
                metadata.publication.encode(),
              ).withCatalogOf(
                PublicationMetadata.decode(stored.columnAt(0) as String?),
              );
        db.execute(
          '''UPDATE books SET title = ?, author = ?, cover = ?,
             publication_metadata = ?, protection = ?, protection_checked = 1
           WHERE id = ? AND content_hash = ?''',
          [
            metadata.title,
            metadata.author,
            metadata.cover,
            publication.encode(),
            metadata.protection.name,
            id,
            hash,
          ],
        );
      });

  /// Scan up to 50 books after [after] before filtering for EPUBs and comics
  /// still pending for [aliases]. Advance even across an empty candidate list.
  Future<
    ({
      int through,
      List<({Book book, String? encoded, PublicationMetadata publication})>
      candidates,
    })?
  >
  genrePending(String aliases, int after) => _store.read((db) {
    final ids = [
      for (final row in db.select(
        'SELECT id FROM books WHERE id > ? ORDER BY id LIMIT 50',
        [after],
      ))
        row.columnAt(0) as int,
    ];
    if (ids.isEmpty) return null;
    // Another connection can change the books between these reads. Query
    // the selected IDs, not a range that new rows could expand.
    final placeholders = List.filled(ids.length, '?').join(', ');
    return (
      through: ids.last,
      candidates: [
        for (final row in db.select(
          '''SELECT $bookColumns, publication_metadata FROM books NOT INDEXED
           WHERE id IN ($placeholders) AND format IN ('epub', 'cbz', 'cbr')
             AND NOT EXISTS (SELECT 1 FROM json_each(publication_metadata, '\$.genres')
               WHERE value ->> 'source' = 'file' AND value ->> 'aliases' = ?)
             AND (publication_metadata ->> '\$.genre_strings' IS NOT NULL
               OR NOT EXISTS (SELECT 1 FROM book_locators
                 WHERE content_hash = books.content_hash))
           ORDER BY id''',
          [...ids, aliases],
        ))
          if (bookFromRow(row) case final book)
            (
              book: book,
              encoded: row['publication_metadata'] as String?,
              publication: publicationOf(
                row['publication_metadata'] as String?,
                book,
              ),
            ),
      ],
    );
  });

  /// Store [publication] for book [id] unless it no longer holds content
  /// [hash] or its publication metadata is no longer [encoded]; a deleted
  /// book's id can come back for another file. Leave the existing row intact
  /// if its raw genre entries cannot round-trip through this version.
  Future<bool> updatePublication(
    int id,
    String hash,
    String? encoded,
    PublicationMetadata publication,
  ) => _store.transaction((db) {
    final raw = encoded == null
        ? null
        : (jsonDecode(encoded) as Map)['genre_strings'];
    if (raw != null) {
      final kept = publication.genreStrings;
      if (raw is! List || kept == null || raw.length != kept.length) {
        return false;
      }
      for (final (i, entry) in raw.indexed) {
        if (entry is! Map ||
            entry.length != 2 ||
            entry['field'] != kept[i].field.name ||
            entry['value'] != kept[i].value) {
          return false;
        }
      }
    }
    db.execute(
      '''UPDATE books SET publication_metadata = ?
         WHERE id = ? AND content_hash = ? AND publication_metadata IS ?''',
      [publication.encode(), id, hash, encoded],
    );
    return db.updatedRows != 0;
  });

  Future<Uint8List?> cover(int id) => _store.read(
    (db) =>
        db
                .select('SELECT cover FROM books WHERE id = ?', [id])
                .firstOrNull
                ?.columnAt(0)
            as Uint8List?,
  );

  Future<LibraryPage> page(
    String? query,
    BookFormat? format,
    LibrarySort sort,
    int limit,
    int offset,
    bool hideAdult,
    Set<int>? bookIds,
  ) => _store.read(
    (db) =>
        _page(db, query, format?.name, sort, limit, offset, hideAdult, bookIds),
  );

  Future<Book?> continueReading({bool hideAdult = false}) =>
      _store.read((db) => _continueReading(db, hideAdult: hideAdult));

  /// Scan at most 50 book IDs, even when none need inspection. With [only],
  /// just that book, as a reader that has its bytes at hand asks: a connected
  /// book is then a candidate without a copy kept on the device.
  Future<
    ({
      int through,
      List<({Book book, String? encoded, bool connected})> candidates,
    })?
  >
  booksMissingSeries(int after, {int? only}) => _store.read((db) {
    final ids = [
      for (final row in db.select(
        only == null
            ? 'SELECT id FROM books WHERE id > ? ORDER BY id LIMIT 50'
            : 'SELECT id FROM books WHERE id = ?',
        [only ?? after],
      ))
        row.columnAt(0) as int,
    ];
    if (ids.isEmpty) return null;
    final placeholders = List.filled(ids.length, '?').join(', ');
    return (
      through: ids.last,
      candidates: [
        for (final row in db.select(
          '''SELECT $bookColumns, publication_metadata,
            EXISTS (SELECT 1 FROM book_locators WHERE content_hash = books.content_hash) AS connected
          FROM books NOT INDEXED
          WHERE id IN ($placeholders) AND (
            (format = 'epub' AND (
              json_type(publication_metadata, '\$.epub_series') IS NOT 'array'
              OR json_type(publication_metadata, '\$.epub_series_complete') IS NOT 'true'))
            OR (format IN ('cbz', 'cbr') AND (
              -- Read before ComicInfo was kept, or before its Manga field was.
              (publication_metadata ->> '\$.comic_inspected') IS NOT 1
              OR (publication_metadata ->> '\$.comic_manga') IS NULL)))
          AND (${only != null ? '1' : '0'} OR NOT connected OR EXISTS (SELECT 1 FROM book_file_cache WHERE content_hash = books.content_hash))
          ORDER BY id''',
          ids,
        ))
          (
            book: bookFromRow(row),
            encoded: row['publication_metadata'] as String?,
            connected: row['connected'] == 1,
          ),
      ],
    );
  });

  /// Record a referenced import of [path], or ask for its metadata first.
  Future<CommitOutcome> commitReferenced(
    String path,
    BookFormat format,
    FileFingerprint fingerprint,
    BookMetadata? metadata,
  ) => _store.transaction(
    (db) => _commitReferenced(db, path, format, fingerprint, metadata),
  );

  /// Join a verified referenced import to its durable provider associations.
  /// The caller owns the enclosing transaction and supplies inspected metadata.
  static Committed commitPublishedInTransaction(
    Database db,
    String path,
    BookFormat format,
    FileFingerprint fingerprint,
    BookMetadata metadata,
  ) => _commitReferenced(db, path, format, fingerprint, metadata) as Committed;

  /// Throw unless [destination] is free for a private copy of [hash].
  Future<void> checkDestinationOwner(String destination, String hash) =>
      _store.read((db) => _checkDestinationOwner(db, destination, hash));

  /// Record a managed import published at [destination].
  Future<CommitOutcome> commitManaged(
    String source,
    String destination,
    BookFormat format,
    FileFingerprint fingerprint,
    BookMetadata? metadata, {
    bool replaceCopies = false,
    CatalogAcquisition? acquisition,
  }) => _store.transaction((db) {
    final outcome = _commitManaged(
      db,
      source,
      destination,
      format,
      fingerprint,
      metadata,
    );
    if (acquisition != null && outcome is Committed) {
      recordCatalogAcquisitionInTransaction(db, fingerprint.hash, acquisition);
    }
    if (replaceCopies && outcome is Committed) {
      _dropCopies(db, fingerprint.hash);
      return Committed(
        _bookById(db, outcome.book.id)!,
        duplicate: outcome.duplicate,
      );
    }
    return outcome;
  });

  /// Make the book with [contentHash] open from its private copy: its
  /// recorded copies elsewhere are dropped. Source admissions stay, so a scan
  /// recognizes those files without making them its copies again.
  Future<Book> replaceCopies(String contentHash) => _store.transaction((db) {
    _dropCopies(db, contentHash);
    return _bookByHash(db, contentHash)!;
  });

  /// Returns the number of books updated (0 or 1).
  Future<int> updateProgress(int id, double progress) =>
      _store.transaction((db) {
        db.execute(
          '''UPDATE books SET progress = ?,
           last_read = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
         WHERE id = ?''',
          [progress, id],
        );
        return db.updatedRows;
      });

  /// Delete book [id], recording its private copy (if any) as deletion debt.
  Future<Book?> remove(int id) =>
      _store.transaction((db) => _removeBook(db, id));

  /// Record [canonical] as the resolved path of the managed directory
  /// configured as [configured] the first time, and report whether it still
  /// is. Each configured path is recorded separately (under a hash of it, so
  /// the key stays within the preference limits), so a library configured
  /// with a new directory starts afresh while one whose directory was
  /// redirected is caught.
  Future<bool> claimManagedDirectory(String configured, String canonical) {
    final key =
        '$_managedDirectoryKey.${sha256.convert(utf8.encode(configured))}';
    return _store.transaction((db) {
      final recorded = db
          .select('SELECT value FROM preferences WHERE key = ?', [key])
          .firstOrNull
          ?.columnAt(0);
      if (recorded == null) {
        db.execute('INSERT INTO preferences (key, value) VALUES (?, ?)', [
          key,
          canonical,
        ]);
        return true;
      }
      return recorded == canonical;
    });
  }

  /// The paths among [paths] that no book or deletion debt owns. A private
  /// copy's name (see [privateCopyName]) is owned by the book with its
  /// content wherever that book is recorded, so a copy is never taken for an
  /// orphan while its book points somewhere else.
  Future<List<String>> unowned(List<String> paths) {
    if (paths.isEmpty) return Future.value(const []);
    final candidates = List.of(paths);
    return _store.read((db) {
      final marks = List.filled(candidates.length, '?').join(', ');
      final owned = {
        for (final row in db.select(
          '''SELECT file_path FROM books WHERE file_path IN ($marks)
             UNION
             SELECT file_path FROM managed_file_deletion_debt
             WHERE file_path IN ($marks)
             UNION
             SELECT content_hash FROM books WHERE content_hash IN ($marks)''',
          [
            ...candidates,
            ...candidates,
            for (final path in candidates) privateCopyHash(path),
          ],
        ))
          row.columnAt(0) as String,
      };
      return [
        for (final path in candidates)
          if (!owned.contains(path) && !owned.contains(privateCopyHash(path)))
            path,
      ];
    });
  }

  /// Whether a book or a deletion debt owns [path] (see [unowned]).
  Future<bool> isOwned(String path) => _store.read(
    (db) => db
        .select(
          '''SELECT 1 FROM books WHERE file_path = ?1
         UNION ALL
         SELECT 1 FROM managed_file_deletion_debt WHERE file_path = ?1
         UNION ALL
         SELECT 1 FROM books WHERE content_hash = ?2''',
          [path, privateCopyHash(path)],
        )
        .isNotEmpty,
  );

  /// Managed books whose private copy is recorded outside [root].
  Future<List<Book>> managedOutside(String root) => _store.read(
    (db) => [
      for (final book
          in db
              .select(
                "SELECT $bookColumns FROM books WHERE storage_kind = 'managed'",
              )
              .map(bookFromRow))
        if (p.dirname(book.path) != root) book,
    ],
  );

  /// Record managed book [id]'s copy at [to] instead of [from], unless the
  /// book has changed since or another book is recorded at [to]. Returns
  /// whether it moved.
  Future<bool> moveManagedCopy(int id, String from, String to) =>
      _store.transaction((db) {
        if (_bookByPath(db, to) != null) return false;
        db.execute(
          """UPDATE books SET file_path = ?
             WHERE id = ? AND file_path = ? AND storage_kind = 'managed'""",
          [to, id, from],
        );
        if (db.updatedRows == 0) return false;
        // The copy at its new path is in use, not a removed one.
        db.execute(
          'DELETE FROM managed_file_deletion_debt WHERE file_path = ?',
          [to],
        );
        return true;
      });

  /// Deletion debts recorded in a managed directory other than [root].
  Future<List<({String path, String directory})>> debtsOutside(String root) =>
      _store.read(
        (db) => [
          for (final row in db.select(
            '''SELECT file_path, managed_dir FROM managed_file_deletion_debt
               WHERE managed_dir != ?''',
            [root],
          ))
            (
              path: row.columnAt(0) as String,
              directory: row.columnAt(1) as String,
            ),
        ],
      );

  /// Record the debt at [from] as one at [to], in managed directory [root].
  Future<void> moveDeletionDebt(String from, String to, String root) =>
      _store.transaction((db) {
        db.execute(
          'DELETE FROM managed_file_deletion_debt WHERE file_path = ?',
          [from],
        );
        _recordDeletionDebt(db, to, root);
      });

  /// Record a private copy at [path], in [managedDirectory], to delete.
  Future<void> recordDeletionDebt(String path, String managedDirectory) =>
      _store.transaction(
        (db) => _recordDeletionDebt(db, path, managedDirectory),
      );

  /// Up to [limit] debt paths, least-tried first, each counted as tried.
  Future<List<String>> claimDeletionRetries(int limit) =>
      _store.transaction((db) {
        final paths = [
          for (final row in db.select(
            '''SELECT file_path FROM managed_file_deletion_debt
               ORDER BY retry_count, created_at, file_path LIMIT ?''',
            [limit],
          ))
            row.columnAt(0) as String,
        ];
        for (final path in paths) {
          db.execute(
            '''UPDATE managed_file_deletion_debt
               SET retry_count = retry_count + 1 WHERE file_path = ?''',
            [path],
          );
        }
        return paths;
      });

  /// The deletion debt at [path]: whether a book owns the path or its
  /// hash-named content, and the managed directory recorded with the debt
  /// (null when there is none).
  Future<({bool inUse, String? directory})> deletionDebt(
    String path,
  ) => _store.read((db) {
    final used = db.select(
      'SELECT 1 FROM books WHERE file_path = ? OR content_hash = ?',
      [path, privateCopyHash(path)],
    );
    final directory =
        db
                .select(
                  'SELECT managed_dir FROM managed_file_deletion_debt WHERE file_path = ?',
                  [path],
                )
                .firstOrNull
                ?.columnAt(0)
            as String?;
    return (inUse: used.isNotEmpty, directory: directory);
  });

  Future<void> clearDeletionDebt(String path) => _store.transaction(
    (db) => db.execute(
      'DELETE FROM managed_file_deletion_debt WHERE file_path = ?',
      [path],
    ),
  );
}

const _managedDirectoryKey = 'library.managed_directory';

/// The name of a published private copy: `<sha256>.<format>`, named by its
/// content.
final privateCopyName = RegExp(
  '^([0-9a-f]{64})\\.(${BookFormat.values.map((f) => f.name).join('|')})\$',
);

/// The content hash in the name of the private copy at [path], or null when
/// the name is not a private copy's.
String? privateCopyHash(String path) =>
    privateCopyName.firstMatch(p.basename(path))?.group(1);

const bookColumns = '''id, title, author, format, file_path, storage_kind,
  original_path, content_hash, file_size, cover IS NOT NULL, progress,
  date_added, last_read,
  CASE WHEN EXISTS (SELECT 1 FROM book_file_cache
    WHERE content_hash = books.content_hash) THEN NULL ELSE
  (SELECT CASE min(CASE coalesce(failure, '')
      WHEN '' THEN 0 WHEN 'offline' THEN 1 WHEN 'revoked' THEN 2 ELSE 3 END)
    WHEN 1 THEN 'offline' WHEN 2 THEN 'revoked' WHEN 3 THEN 'missing' END
   FROM book_locators WHERE content_hash = books.content_hash) END,
  EXISTS (SELECT 1 FROM book_locators WHERE content_hash = books.content_hash),
  EXISTS (SELECT 1 FROM book_file_cache WHERE content_hash = books.content_hash AND kept = 1),
  protection, protection_checked''';

Book bookFromRow(Row row) => Book(
  id: row.columnAt(0) as int,
  title: row.columnAt(1) as String,
  author: row.columnAt(2) as String?,
  format: BookFormat.fromDatabase(row.columnAt(3) as String),
  path: row.columnAt(4) as String,
  storageKind: StorageKind.fromDatabase(row.columnAt(5) as String),
  originalPath: row.columnAt(6) as String,
  contentHash: row.columnAt(7) as String,
  fileSize: row.columnAt(8) as int,
  hasCover: row.columnAt(9) == 1,
  progress: row.columnAt(10) as double,
  dateAdded: row.columnAt(11) as String,
  lastRead: row.columnAt(12) as String?,
  locationFailure: switch (row.columnAt(13)) {
    final String name => LocationFailure.values.byName(name),
    _ => null,
  },
  located: row.columnAt(14) == 1,
  keptOnDevice: row.columnAt(15) == 1,
  protection: BookProtection.values.byName(row.columnAt(16) as String),
  protectionChecked: row.columnAt(17) == 1,
);

Book? _bookById(Database db, int id) => db
    .select('SELECT $bookColumns FROM books WHERE id = ?', [id])
    .map(bookFromRow)
    .firstOrNull;

Book? _bookByPath(Database db, String path) => db
    .select('SELECT $bookColumns FROM books WHERE file_path = ?', [path])
    .map(bookFromRow)
    .firstOrNull;

Book? _bookByHash(Database db, String hash) => db
    .select('SELECT $bookColumns FROM books WHERE content_hash = ?', [hash])
    .map(bookFromRow)
    .firstOrNull;

LibraryPage _page(
  Database db,
  String? query,
  String? format,
  LibrarySort sort,
  int limit,
  int offset,
  bool hideAdult,
  Set<int>? bookIds,
) {
  final notAdult = _notAdultBook;
  final where = <String>[
    if (hideAdult) notAdult,
    if (bookIds != null) 'id IN (SELECT value FROM json_each(?))',
  ];
  final arguments = <Object?>[
    if (bookIds != null) jsonEncode(bookIds.toList()),
  ];
  if (query != null && query.isNotEmpty) {
    final pattern =
        '%${query.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%';
    where.add(r"(title LIKE ? ESCAPE '\' OR author LIKE ? ESCAPE '\')");
    arguments.addAll([pattern, pattern]);
  }
  if (format != null) {
    where.add('format = ?');
    arguments.add(format);
  }
  final rows = db.select(
    '''SELECT $bookColumns FROM books
       ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
       ORDER BY ${_orders[sort]}
       LIMIT ? OFFSET ?''',
    [...arguments, limit + 1, offset],
  );
  final books = rows.take(limit).map(bookFromRow).toList();
  return LibraryPage(
    books,
    hasMore: rows.length > limit,
    bookCount:
        db
                .select(
                  'SELECT count(*) FROM books${hideAdult ? ' WHERE $notAdult' : ''}',
                )
                .first
                .columnAt(0)
            as int,
    continueReading: _continueReading(db, hideAdult: hideAdult),
  );
}

// The audience that stands for a personal book decides whether it is adult.
final _notAdultBook =
    'NOT ${adultFileSql("'hash:' || books.content_hash", 'books.publication_metadata')}';

Book? _continueReading(Database db, {bool hideAdult = false}) => db
    .select('''SELECT $bookColumns FROM books
  WHERE last_read IS NOT NULL AND progress < 1.0
  ${hideAdult ? 'AND $_notAdultBook' : ''}
  ORDER BY last_read DESC, id DESC LIMIT 1''')
    .map(bookFromRow)
    .firstOrNull;

/// Each [LibrarySort] as an `ORDER BY` clause. Every one ends on the id, so
/// paging through equal keys neither repeats nor skips a book.
const _orders = {
  LibrarySort.recent: 'last_read DESC, date_added DESC, id DESC',
  LibrarySort.title: 'title COLLATE unicode_nocase, id',
  LibrarySort.author:
      'author IS NULL, author COLLATE unicode_nocase, '
      'title COLLATE unicode_nocase, id',
};

sealed class CommitOutcome {
  const CommitOutcome();
}

final class Committed extends CommitOutcome {
  const Committed(this.book, {required this.duplicate});

  final Book book;
  final bool duplicate;
}

/// The import has to insert a new book and needs its metadata first.
final class NeedsMetadata extends CommitOutcome {
  const NeedsMetadata();
}

CommitOutcome _commitReferenced(
  Database db,
  String path,
  BookFormat format,
  FileFingerprint fingerprint,
  BookMetadata? metadata,
) {
  final atPath = _bookByPath(db, path);
  if (atPath != null) {
    if (atPath.contentHash != fingerprint.hash) {
      throw CoreException.conflict(
        'The file contents no longer match the library book at $path.',
      );
    }
    return Committed(atPath, duplicate: true);
  }
  final sameContent = _bookByHash(db, fingerprint.hash);
  if (sameContent != null) {
    if (sameContent.managed || File(sameContent.path).existsSync()) {
      return Committed(sameContent, duplicate: true);
    }
    // The referenced file moved: follow the content to its new place.
    db.execute(
      'UPDATE books SET file_path = ?, original_path = ? WHERE id = ?',
      [path, path, sameContent.id],
    );
    return Committed(_bookById(db, sameContent.id)!, duplicate: true);
  }
  if (metadata == null) return const NeedsMetadata();
  return Committed(
    _insertBook(
      db,
      metadata,
      format,
      path,
      StorageKind.referenced,
      path,
      fingerprint,
    ),
    duplicate: false,
  );
}

void _checkDestinationOwner(Database db, String destination, String hash) {
  final owner = _bookByPath(db, destination);
  if (owner != null && (!owner.managed || owner.contentHash != hash)) {
    throw const CoreException.conflict(
      'The private copy location belongs to another library book.',
    );
  }
}

void _dropCopies(Database db, String contentHash) => db.execute(
  'DELETE FROM book_locators WHERE content_hash = ?',
  [contentHash],
);

CommitOutcome _commitManaged(
  Database db,
  String source,
  String destination,
  BookFormat format,
  FileFingerprint fingerprint,
  BookMetadata? metadata,
) {
  _checkDestinationOwner(db, destination, fingerprint.hash);
  // A removed copy at this path is in use again.
  db.execute('DELETE FROM managed_file_deletion_debt WHERE file_path = ?', [
    destination,
  ]);
  final sameContent = _bookByHash(db, fingerprint.hash);
  if (sameContent != null) {
    if (!sameContent.managed || sameContent.path != destination) {
      db.execute(
        '''UPDATE books SET file_path = ?, storage_kind = 'managed', original_path = ?
           WHERE id = ?''',
        [destination, source, sameContent.id],
      );
      if (sameContent.managed) {
        // The copy moved to a new managed directory; the old one goes.
        _recordDeletionDebt(db, sameContent.path, p.dirname(sameContent.path));
      }
    }
    return Committed(_bookById(db, sameContent.id)!, duplicate: true);
  }
  if (metadata == null) return const NeedsMetadata();
  return Committed(
    _insertBook(
      db,
      metadata,
      format,
      destination,
      StorageKind.managed,
      source,
      fingerprint,
    ),
    duplicate: false,
  );
}

Book _insertBook(
  Database db,
  BookMetadata metadata,
  BookFormat format,
  String path,
  StorageKind storage,
  String originalPath,
  FileFingerprint fingerprint,
) {
  db.execute(
    '''INSERT INTO books (title, author, format, file_path, storage_kind,
         original_path, content_hash, file_size, cover, publication_metadata, protection,
         protection_checked)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)''',
    [
      metadata.title,
      metadata.author,
      format.name,
      path,
      storage.name,
      originalPath,
      fingerprint.hash,
      fingerprint.size,
      metadata.cover,
      metadata.publication.encode(),
      metadata.protection.name,
    ],
  );
  final book = _bookById(db, db.lastInsertRowId)!;
  // The content is in the library again; its files are no longer removed.
  for (final table in [
    'library_removed_contents',
    'library_unhidden_source_files',
  ]) {
    db.execute('DELETE FROM $table WHERE content_hash = ?', [fingerprint.hash]);
  }
  adoptPendingBookmarkNotes(
    db,
    hash: fingerprint.hash,
    format: format.name,
    title: book.title,
  );
  return book;
}

Book? _removeBook(Database db, int id) {
  final book = _bookById(db, id);
  if (book == null) return null;
  // Deleting the book cascades its source admissions, and a later scan would
  // offer the same files again. Hide them instead; the files stay untouched.
  db.execute(
    '''INSERT INTO library_hidden_source_files
         (location_id, locator_key, content_hash, size, revision, added_at)
       SELECT location_id, locator_key, content_hash, size, revision, added_at
       FROM library_source_admissions WHERE content_hash = ?
       ON CONFLICT(location_id, locator_key) DO UPDATE SET
         content_hash = excluded.content_hash, size = excluded.size,
         revision = excluded.revision,
         added_at = coalesce(excluded.added_at, added_at),
         hidden_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')''',
    [book.contentHash],
  );
  // The removal sticks by content: a copy listed at another key or revision
  // stays off the shelf too (see LibraryLocations.scan).
  db.execute(
    '''INSERT INTO library_removed_contents (content_hash, size)
       SELECT content_hash, file_size FROM books WHERE id = ?
       ON CONFLICT(content_hash) DO UPDATE SET size = excluded.size,
         removed_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')''',
    [id],
  );
  db.execute('DELETE FROM books WHERE id = ?', [id]);
  // Removed bytes are New no longer (RFD 29): adding them again later is an
  // add, not their old arrival.
  LibraryLocations.retireNewContentInTransaction(db, book.contentHash);
  // A file unhidden at an earlier removal is not an exception to this one.
  db.execute(
    'DELETE FROM library_unhidden_source_files WHERE content_hash = ?',
    [book.contentHash],
  );
  hideRemovedSourceFiles(db);
  // The copy's directory as recorded at import (its canonical path then),
  // never a fresh resolution of the configured directory.
  if (book.managed) _recordDeletionDebt(db, book.path, p.dirname(book.path));
  return book;
}

/// Move the listed source files whose read bytes are removed content to the
/// hidden files, in connection [locationId] or in every connection, and
/// return their keys. A file the reader unhid at its key is left offered.
/// Their files are untouched.
Set<String> hideRemovedSourceFiles(Database db, {String? locationId}) {
  final rows = db.select(
    '''SELECT f.location_id, f.locator_key, f.content_hash, f.size, f.revision
       FROM library_source_files f
       JOIN library_removed_contents r ON r.content_hash = f.content_hash
       WHERE ${locationId == null ? '1' : 'f.location_id = ?'}
         AND NOT EXISTS (SELECT 1 FROM library_unhidden_source_files u
           WHERE u.location_id = f.location_id AND u.locator_key = f.locator_key
             AND u.content_hash = f.content_hash)''',
    [?locationId],
  );
  for (final row in rows) {
    hideSourceFile(
      db,
      row.columnAt(0) as String,
      row.columnAt(1) as String,
      row.columnAt(2) as String,
      row.columnAt(3) as int?,
      row.columnAt(4) as String?,
    );
  }
  return {for (final row in rows) row.columnAt(1) as String};
}

/// Whether the file listed at [key] in [locationId], read as [hash], is
/// removed content the reader has not unhid there.
bool isRemovedSourceFile(
  Database db,
  String locationId,
  String key,
  String hash,
) => db
    .select(
      '''SELECT 1 FROM library_removed_contents r WHERE r.content_hash = ?1
     AND NOT EXISTS (SELECT 1 FROM library_unhidden_source_files u
       WHERE u.location_id = ?2 AND u.locator_key = ?3 AND u.content_hash = ?1)''',
      [hash, locationId, key],
    )
    .isNotEmpty;

/// Hide the file listed at [key] in [locationId] as content [hash]. Its key
/// no longer holds what an earlier admission there named: that admission
/// goes, and the earlier book, with its notes, is missing at this key.
void hideSourceFile(
  Database db,
  String locationId,
  String key,
  String hash,
  int? size,
  String? revision,
) {
  db.execute(
    '''INSERT INTO library_hidden_source_files
         (location_id, locator_key, content_hash, size, revision, added_at)
       VALUES (?1, ?2, ?3, ?4, ?5, coalesce(
         (SELECT added_at FROM library_source_files
          WHERE location_id = ?1 AND locator_key = ?2),
         (SELECT added_at FROM library_source_admissions
          WHERE location_id = ?1 AND locator_key = ?2)))
       ON CONFLICT(location_id, locator_key) DO UPDATE SET
         content_hash = excluded.content_hash, size = excluded.size,
         revision = excluded.revision,
         added_at = coalesce(excluded.added_at, added_at),
         hidden_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')''',
    [locationId, key, hash, size, revision],
  );
  for (final table in [
    'library_source_files',
    'library_source_previews',
    'library_source_admissions',
  ]) {
    db.execute('DELETE FROM $table WHERE location_id = ? AND locator_key = ?', [
      locationId,
      key,
    ]);
  }
  db.execute(
    '''UPDATE book_locators SET failure = 'missing'
       WHERE location_id = ? AND locator_key = ? AND content_hash != ?''',
    [locationId, key, hash],
  );
}

void _recordDeletionDebt(Database db, String path, String managedDirectory) {
  db.execute(
    '''INSERT INTO managed_file_deletion_debt (file_path, managed_dir) VALUES (?, ?)
       ON CONFLICT(file_path) DO UPDATE SET managed_dir = excluded.managed_dir''',
    [path, managedDirectory],
  );
}

/// The content hash of book [bookId], for records keyed by content.
String bookContentHash(Database db, int bookId) {
  final row = db.select('SELECT content_hash FROM books WHERE id = ?', [
    bookId,
  ]).firstOrNull;
  if (row == null) {
    throw const CoreException.notFound('The book is not in the library.');
  }
  return row.columnAt(0) as String;
}

/// A catalog acquisition stored as `[source, edition, book]` JSON.
CatalogAcquisition? _acquisitionOf(Object? stored) => switch (stored) {
  final String encoded => switch (jsonDecode(encoded)) {
    [final String source, final String edition, final String id] => (
      sourceId: source,
      editionId: edition,
      bookId: id,
    ),
    _ => null,
  },
  _ => null,
};
