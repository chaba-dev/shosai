/// Search across the library: book text and notes (RFD 16, Notes and search).
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:isolate';
import 'dart:typed_data';

import '../annotations/annotation.dart';
import '../annotations/records.dart';
import '../cancellation.dart';
import '../errors.dart';
import '../genres/genre_aliases.dart';
import '../genres/genre_search.dart';
import '../library/book.dart';
import '../library/editions.dart' show storedCatalogGenres;
import '../library/records.dart';
import '../store/store.dart';
import '../unit_text.dart';
import 'search.dart';

/// Most text matches one book's results keep; [BookTextHits.more] says when
/// the book has others.
const maxLibraryTextMatchesPerBook = 100;

/// Most notes one search returns, across every book it covers.
const maxLibraryNoteHits = 500;

/// Most notes one search reads.
const maxLibraryNotesSearched = 65536;

/// UTF-8 bytes of one book's text that library search keeps and searches:
/// what one in-book search covers.
const maxLibraryTextBytes = 8 * 1024 * 1024;

/// Longest text version name, in UTF-8 bytes.
const maxTextVersionBytes = 256;

/// UTF-16 code units of note text one matching batch holds, about: notes
/// are read and matched a few books at a time, so a search that finds its
/// [maxLibraryNoteHits] early leaves later books' notes unread.
const _noteBatchUnits = 1024 * 1024;

/// Matches kept in one note's quote or body.
const _maxMatchesPerNoteField = 16;

/// Which words of a note matched.
enum NoteField { quote, body }

/// One match in a note: [length] Unicode scalars of its [field] from
/// [offset].
final class NoteMatch {
  const NoteMatch(this.field, this.offset, this.length);

  final NoteField field;
  final int offset;
  final int length;

  @override
  bool operator ==(Object other) =>
      other is NoteMatch &&
      other.field == field &&
      other.offset == offset &&
      other.length == length;

  @override
  int get hashCode => Object.hash(field, offset, length);

  @override
  String toString() => 'NoteMatch(${field.name}, $offset, $length)';
}

/// A note whose quote or body holds the query.
final class NoteHit {
  const NoteHit(this.note, this.matches);

  final NoteEntry note;

  /// In field order, then text order.
  final List<NoteMatch> matches;
}

/// One book's notes that hold the query, in reading order.
final class BookNoteHits {
  const BookNoteHits(this.book, this.hits);

  final Book book;
  final List<NoteHit> hits;
}

/// One book's text matches, in reading order, or why the book could not be
/// searched.
final class BookTextHits {
  const BookTextHits(
    this.book,
    this.matches, {
    this.more = false,
    this.partial = false,
    this.error,
  });

  /// A book that could not be read: its file is missing, say.
  const BookTextHits.failed(this.book, CoreException this.error)
    : matches = const [],
      more = false,
      partial = false;

  final Book book;

  /// At most [maxLibraryTextMatchesPerBook].
  final List<SearchMatch> matches;

  /// Whether the book holds matches beyond [matches].
  final bool more;

  /// Whether only the first [maxLibraryTextBytes] of the book's text were
  /// searched.
  final bool partial;
  final CoreException? error;
}

/// Opens [book] and calls [read] with its text, then closes it. Supplied by
/// the application, which owns the document engines.
typedef BookTextReader =
    Future<void> Function(
      Book book,
      Future<void> Function(UnitTextSource text) read,
    );

/// Book text and notes across the library, or within one book.
///
/// A book's text is read through the application's [BookTextReader] the
/// first time it is searched and saved, compressed, so later searches read
/// it from the store. [textVersions] name each format's text extraction: a
/// book saved under another name is read again, and a book removed from the
/// library loses its saved text.
final class LibrarySearch {
  LibrarySearch(Store store, {required this.textVersions})
    : _records = LibrarySearchRecords(store) {
    for (final version in textVersions.values) {
      final bytes = utf8.encode(version).length;
      if (bytes < 1 || bytes > maxTextVersionBytes) {
        throw const CoreException.invalidRequest(
          'A text version is 1 to $maxTextVersionBytes bytes.',
        );
      }
    }
  }

  final LibrarySearchRecords _records;
  final Map<BookFormat, String> textVersions;

  /// Distinct title/author matches, without hydrating and paging every book.
  /// Uses the same literal substring matching as the library shelf.
  Future<Set<int>> matchingTitleBooks(String query) {
    firstMatches(const [], query, maxMatches: 1);
    return _records.matchingTitleBooks(query);
  }

  /// Books with a passage match, without building per-book result lists.
  /// Batch saved texts so large libraries do not spawn an isolate per book.
  /// Uncached books use the usual engine, bounds and saved-text versioning.
  Future<Set<int>> matchingTextBooks(
    String query, {
    required Set<int> bookIds,
    required BookTextReader read,
    CancellationToken? cancellation,
  }) async {
    firstMatches(const [], query, maxMatches: 1);
    if (query.isEmpty) return {};
    cancellation.throwIfCancelled();
    await _records.forgetRemoved();
    final found = <int>{};
    final batch = <(int, List<(int, Uint8List)>)>[];
    var bytes = 0;
    Future<void> flush() async {
      if (batch.isEmpty) return;
      found.addAll(
        await _inIsolate(_matchingSavedBooks, List.of(batch), query),
      );
      cancellation.throwIfCancelled();
      batch.clear();
      bytes = 0;
    }

    for (final book in await _records.books(null, textVersions.keys.toList())) {
      cancellation.throwIfCancelled();
      if (!bookIds.contains(book.id)) continue;
      final version = textVersions[book.format]!;
      final saved = await _records.savedText(book.contentHash, version);
      cancellation.throwIfCancelled();
      if (saved != null) {
        // Bound expanded text, not compressed blobs: highly compressible
        // books must not become one long non-cancellable isolate run.
        if (bytes + saved.bytes > 1024 * 1024) await flush();
        batch.add((book.id, saved.units));
        bytes += saved.bytes;
        // An oversized single book runs alone, as in the result search.
        if (bytes >= 1024 * 1024 || batch.length >= 100) await flush();
      } else {
        try {
          final hits = await _searchBook(
            book,
            version,
            query,
            read,
            cancellation,
          );
          if (hits.matches.isNotEmpty) found.add(book.id);
        } on CoreException catch (error) {
          if (error.kind == CoreErrorKind.cancelled) rethrow;
          // Same as text(): an inaccessible book contributes no matches.
        }
      }
    }
    await flush();
    cancellation.throwIfCancelled();
    return found;
  }

  /// The visible personal books and their file assertions. This also works
  /// before a catalog is downloaded; labels come from the bundled taxonomy.
  Future<LibraryGenreIndex> genreIndex(
    List<GenreTaxonomyValue> taxonomy, {
    bool hideAdult = false,
    bool notesOnly = false,
    CancellationToken? cancellation,
  }) async {
    cancellation.throwIfCancelled();
    final books = await _records.genreBooks(notesOnly: notesOnly);
    cancellation.throwIfCancelled();
    final kindOf = {for (final value in taxonomy) value.id: value.kind};
    return LibraryGenreIndex(
      taxonomy: taxonomy,
      books: Map.unmodifiable({
        for (final entry in books.entries)
          if (!hideAdult ||
              !entry.value.values('audience', kindOf).contains('adult'))
            entry.key: entry.value.ids(kindOf),
      }),
    );
  }

  /// The notes of every library book, or of book [bookId], whose quote or
  /// body holds [query], with the same case-insensitive matching as book
  /// search. Books come most recently read first, and at most
  /// [maxLibraryNoteHits] notes in all.
  Future<List<BookNoteHits>> notes(
    String query, {
    int? bookId,
    Set<int>? bookIds,
    CancellationToken? cancellation,
  }) async {
    // Checks the query before reading anything.
    firstMatches(const [], query, maxMatches: 1);
    if (query.isEmpty) return const [];
    cancellation.throwIfCancelled();
    final documents = await _records.noteDocuments(bookId);
    cancellation.throwIfCancelled();
    final results = <BookNoteHits>[];
    var hitCount = 0;
    var read = 0;
    final batch = <(Book, List<NoteEntry>)>[];
    var batchNotes = 0;
    var batchUnits = 0;
    Future<void> flush() async {
      if (batch.isEmpty) return;
      final work = List.of(batch);
      batch.clear();
      batchNotes = 0;
      batchUnits = 0;
      final notes = [
        for (final (_, entries) in work)
          for (final note in entries) (note.quote, note.body),
      ];
      final found = await _inIsolate(_matchNotes, (
        notes: notes,
        limit: maxLibraryNoteHits - hitCount,
      ), query);
      cancellation.throwIfCancelled();
      hitCount += found.length;
      var index = 0;
      var next = 0;
      for (final (book, entries) in work) {
        final hits = <NoteHit>[];
        for (final note in entries) {
          if (next < found.length && found[next].$1 == index) {
            hits.add(NoteHit(note, found[next].$2));
            next++;
          }
          index++;
        }
        if (hits.isNotEmpty) results.add(BookNoteHits(book, hits));
      }
    }

    for (final (book, document) in documents) {
      cancellation.throwIfCancelled();
      if (bookIds != null && !bookIds.contains(book.id)) continue;
      final entries = await _records.entries(document);
      cancellation.throwIfCancelled();
      if (entries.isEmpty) continue;
      read += entries.length;
      if (read > maxLibraryNotesSearched) {
        throw const CoreException.limitExceeded(
          'The library has more than $maxLibraryNotesSearched notes to search.',
        );
      }
      batch.add((book, entries));
      batchNotes += entries.length;
      for (final note in entries) {
        batchUnits += (note.quote?.length ?? 0) + (note.body?.length ?? 0);
      }
      // Match once the batch is large, or holds enough notes to fill the
      // results; stop reading once they are full.
      if (batchUnits >= _noteBatchUnits ||
          batchNotes >= maxLibraryNoteHits - hitCount) {
        await flush();
        if (hitCount >= maxLibraryNoteHits) break;
      }
    }
    await flush();
    cancellation.throwIfCancelled();
    return results;
  }

  /// Distinct books with a matching live note, without the result list's
  /// hit cap. Facet counts must not lose later books after 500 early hits.
  Future<Set<int>> matchingNoteBooks(
    String query, {
    required Set<int> bookIds,
    CancellationToken? cancellation,
  }) async {
    firstMatches(const [], query, maxMatches: 1);
    final found = <int>{};
    var searched = 0;
    final batch = <(int, String?, String?)>[];
    var units = 0;
    Future<void> flush() async {
      if (batch.isEmpty) return;
      final matches = await _inIsolate(_matchNotes, (
        notes: [for (final (_, quote, body) in batch) (quote, body)],
        limit: batch.length,
      ), query);
      for (final (index, _) in matches) {
        found.add(batch[index].$1);
      }
      cancellation.throwIfCancelled();
      batch.clear();
      units = 0;
    }

    for (final (book, document) in await _records.noteDocuments(null)) {
      cancellation.throwIfCancelled();
      if (!bookIds.contains(book.id)) continue;
      final entries = await _records.entries(document);
      searched += entries.length;
      if (searched > maxLibraryNotesSearched) {
        throw const CoreException.limitExceeded(
          'The library has more than $maxLibraryNotesSearched notes to search.',
        );
      }
      for (final note in entries) {
        batch.add((book.id, note.quote, note.body));
        units += (note.quote?.length ?? 0) + (note.body?.length ?? 0);
        if (units >= _noteBatchUnits || batch.length >= 500) await flush();
      }
    }
    await flush();
    cancellation.throwIfCancelled();
    return found;
  }

  /// The text matches of [query] in every library book, or in book [bookId],
  /// one book at a time, most recently read first; books without matches
  /// are left out, unless only part of their text could be searched.
  ///
  /// A book whose text is not saved yet is opened through [read], and its
  /// text saved. A book that cannot be read yields a [BookTextHits.failed]
  /// and the search goes on. Cancelling [cancellation] ends the stream with
  /// [CoreErrorKind.cancelled].
  Stream<BookTextHits> text(
    String query, {
    int? bookId,
    Set<int>? bookIds,
    required BookTextReader read,
    CancellationToken? cancellation,
  }) async* {
    firstMatches(const [], query, maxMatches: 1);
    if (query.isEmpty) return;
    cancellation.throwIfCancelled();
    await _records.forgetRemoved();
    final books = await _records.books(bookId, textVersions.keys.toList());
    for (final book in books) {
      cancellation.throwIfCancelled();
      if (bookIds != null && !bookIds.contains(book.id)) continue;
      final version = textVersions[book.format];
      if (version == null) continue;
      final BookTextHits hits;
      try {
        hits = await _searchBook(book, version, query, read, cancellation);
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
        cancellation.throwIfCancelled();
        yield BookTextHits.failed(book, error);
        continue;
      }
      cancellation.throwIfCancelled();
      // A book searched only in part may hold matches past what was read.
      if (hits.matches.isNotEmpty || hits.partial) yield hits;
    }
  }

  Future<BookTextHits> _searchBook(
    Book book,
    String version,
    String query,
    BookTextReader read,
    CancellationToken? cancellation,
  ) async {
    final saved = await _records.savedText(book.contentHash, version);
    cancellation.throwIfCancelled();
    if (saved != null) {
      final (matches, more) = await _inIsolate(
        _searchSaved,
        saved.units,
        query,
      );
      return BookTextHits(book, matches, more: more, partial: saved.truncated);
    }
    _ReadText? opened;
    try {
      await read(book, (source) async {
        opened = await _readText(source, cancellation);
      });
    } on CoreException {
      rethrow;
    } on Exception catch (error) {
      throw CoreException(
        CoreErrorKind.inaccessible,
        'The book could not be read: $error',
      );
    }
    cancellation.throwIfCancelled();
    final text =
        opened ??
        (throw const CoreException(
          CoreErrorKind.inaccessible,
          'The book could not be read.',
        ));
    final (matches, more, compressed) = await _inIsolate(
      _searchAndCompress,
      text.units,
      query,
    );
    cancellation.throwIfCancelled();
    await _records.saveText(
      book.contentHash,
      version,
      unitCount: text.unitCount,
      bytes: text.bytes,
      truncated: text.truncated,
      units: compressed,
    );
    return BookTextHits(book, matches, more: more, partial: text.truncated);
  }
}

/// [work] of [input] and [query] in another isolate. Top level so the
/// closure sent there captures only its arguments, never a caller's context.
Future<R> _inIsolate<T, R>(
  R Function(T input, String query) work,
  T input,
  String query,
) => Isolate.run(() => work(input, query));

typedef _ReadText = ({
  int unitCount,
  List<(int, String)> units,
  int bytes,
  bool truncated,
});

/// [source]'s unit texts, up to [maxLibraryTextBytes] in all: a unit that
/// would go past it, and every later one, is left out.
Future<_ReadText> _readText(
  UnitTextSource source,
  CancellationToken? cancellation,
) async {
  final units = <(int, String)>[];
  var bytes = 0;
  var truncated = false;
  for (var unit = 0; unit < source.unitCount; unit++) {
    cancellation.throwIfCancelled();
    final text = await source.unitText(unit, cancellation: cancellation);
    if (text == null || text.text.isEmpty) continue;
    final length = utf8Length(text.text);
    if (bytes + length > maxLibraryTextBytes) {
      truncated = true;
      break;
    }
    bytes += length;
    units.add((unit, text.text));
  }
  return (
    unitCount: source.unitCount,
    units: units,
    bytes: bytes,
    truncated: truncated,
  );
}

(List<SearchMatch>, bool, List<(int, Uint8List)>) _searchAndCompress(
  List<(int, String)> units,
  String query,
) {
  final (matches, more) = firstMatches(
    units,
    query,
    maxMatches: maxLibraryTextMatchesPerBook,
  );
  final codec = ZLibCodec();
  return (
    matches,
    more,
    [
      for (final (unit, text) in units)
        (unit, Uint8List.fromList(codec.encode(utf8.encode(text)))),
    ],
  );
}

(List<SearchMatch>, bool) _searchSaved(
  List<(int, Uint8List)> units,
  String query, {
  int maxMatches = maxLibraryTextMatchesPerBook,
}) {
  final codec = ZLibCodec();
  return firstMatches(
    [for (final (unit, text) in units) (unit, utf8.decode(codec.decode(text)))],
    query,
    maxMatches: maxMatches,
  );
}

Set<int> _matchingSavedBooks(
  List<(int, List<(int, Uint8List)>)> books,
  String query,
) => {
  for (final (id, units) in books)
    if (_searchSaved(units, query, maxMatches: 1).$1.isNotEmpty) id,
};

/// The notes of [input] (quote, body) that hold [query], by index, until
/// its limit are found.
List<(int, List<NoteMatch>)> _matchNotes(
  ({List<(String?, String?)> notes, int limit}) input,
  String query,
) {
  final found = <(int, List<NoteMatch>)>[];
  for (final (index, (quote, body)) in input.notes.indexed) {
    final matches = <NoteMatch>[];
    for (final (field, text) in [
      (NoteField.quote, quote),
      (NoteField.body, body),
    ]) {
      if (text == null || text.isEmpty) continue;
      final (fieldMatches, _) = firstMatches(
        [(0, text)],
        query,
        maxMatches: _maxMatchesPerNoteField,
      );
      for (final match in fieldMatches) {
        matches.add(NoteMatch(field, match.offset, match.length));
      }
    }
    if (matches.isEmpty) continue;
    found.add((index, matches));
    if (found.length >= input.limit) break;
  }
  return found;
}

/// A book's saved text: its units' compressed texts.
typedef SavedText = ({List<(int, Uint8List)> units, bool truncated, int bytes});

/// Library search's queries over the store. Holds nothing but the [Store],
/// so the bodies it sends may capture it.
final class LibrarySearchRecords {
  const LibrarySearchRecords(this._store);

  final Store _store;

  Future<Set<int>> matchingTitleBooks(String query) {
    final pattern =
        '%${query.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%';
    return _store.read(
      (db) => {
        for (final row in db.select(
          r'''SELECT id FROM books
            WHERE title LIKE ? ESCAPE '\' OR author LIKE ? ESCAPE '\' ''',
          [pattern, pattern],
        ))
          row['id'] as int,
      },
    );
  }

  Future<Map<int, BookGenres>> genreBooks({
    bool notesOnly = false,
  }) => _store.read(
    (db) => {
      for (final row in db.select(
        '''SELECT id,
          (SELECT json_group_array(DISTINCT i.value)
           FROM json_each(publication_metadata, '\$.genres') g,
                json_each(g.value, '\$.ids') i
           WHERE g.value ->> 'source' = 'file') AS genres,
          (SELECT g.value FROM json_each(publication_metadata, '\$.genres') g
           WHERE g.value ->> 'source' = 'catalog'
             AND json_type(g.value, '\$.kinds') = 'array' LIMIT 1) AS catalog,
          (SELECT json_group_object(kind, json(ids)) FROM genre_corrections
           WHERE file_key = 'hash:' || books.content_hash) AS corrections
          FROM books
          WHERE NOT ? OR EXISTS (
            SELECT 1 FROM annotation_document_versions v
            WHERE v.content_hash = books.content_hash
              AND NOT EXISTS (SELECT 1 FROM annotation_document_versions uv
                WHERE uv.document_id = v.document_id AND NOT (${supportedFingerprint('uv')}))
              AND EXISTS (SELECT 1 FROM annotations a
                JOIN annotation_document_versions nv ON nv.id = a.version_id
                WHERE nv.document_id = v.document_id AND a.deleted_at IS NULL)
          )''',
        [notesOnly ? 1 : 0],
      ))
        row['id'] as int: BookGenres(
          file: (jsonDecode(row['genres'] as String) as List).cast<String>(),
          catalog: switch (row['catalog']) {
            final String encoded => storedCatalogGenres(jsonDecode(encoded)),
            _ => null,
          },
          corrections: {
            for (final MapEntry(:key, :value)
                in (jsonDecode(row['corrections'] as String) as Map).entries)
              key as String: (value as List).cast<String>(),
          },
        ),
    },
  );

  /// Searchable books, or book [bookId], most recently read first.
  Future<List<Book>> books(int? bookId, List<BookFormat> formats) =>
      _store.read((db) => _books(db, bookId, formats));

  /// The books with annotation documents, or book [bookId] if it has one,
  /// most recently read first, with their documents' ids.
  Future<List<(Book, String)>> noteDocuments(int? bookId) =>
      _store.read((db) => _noteDocuments(db, bookId));

  /// Document [documentId]'s live notes, in reading order.
  Future<List<NoteEntry>> entries(String documentId) =>
      _store.read((db) => inSnapshot(db, () => noteEntries(db, documentId)));

  /// Forget the saved texts of contents no longer in the library.
  Future<void> forgetRemoved() => _store.transaction(_forgetRemoved);

  Future<SavedText?> savedText(String contentHash, String version) =>
      _store.read((db) => _savedText(db, contentHash, version));

  /// Save a book's text, replacing any saved before.
  Future<void> saveText(
    String contentHash,
    String version, {
    required int unitCount,
    required int bytes,
    required bool truncated,
    required List<(int, Uint8List)> units,
  }) => _store.transaction(
    (db) =>
        _saveText(db, contentHash, version, unitCount, bytes, truncated, units),
  );
}

const _recent = 'last_read DESC, date_added DESC, id DESC';

List<Book> _books(Database db, int? bookId, List<BookFormat> formats) => db
    .select(
      '''SELECT $bookColumns FROM books
       WHERE (?1 IS NULL OR id = ?1)
         AND format IN (SELECT value FROM json_each(?2)) ORDER BY $_recent''',
      [
        bookId,
        jsonEncode([for (final format in formats) format.name]),
      ],
    )
    .map(bookFromRow)
    .toList();

List<(Book, String)> _noteDocuments(Database db, int? bookId) => [
  for (final row in db.select(
    '''SELECT $bookColumns,
         (SELECT v.document_id FROM annotation_document_versions v
          WHERE v.content_hash = books.content_hash) AS document
       FROM books
       WHERE document IS NOT NULL AND (?1 IS NULL OR id = ?1)
         -- A document saved with an unknown fingerprint is not read.
         AND NOT EXISTS (SELECT 1 FROM annotation_document_versions uv
           WHERE uv.document_id = document AND NOT (${supportedFingerprint('uv')}))
       ORDER BY $_recent''',
    [bookId],
  ))
    (bookFromRow(row), row['document'] as String),
];

void _forgetRemoved(Database db) => db.execute('''DELETE FROM book_texts
     WHERE content_hash NOT IN (SELECT content_hash FROM books)''');

SavedText? _savedText(Database db, String contentHash, String version) {
  // One statement, so the version and the units come from one snapshot.
  final rows = db.select(
    '''SELECT t.truncated, u.unit, u.text, t.text_bytes FROM book_texts t
       LEFT JOIN book_text_units u ON u.content_hash = t.content_hash
       WHERE t.content_hash = ? AND t.text_version = ?
       ORDER BY u.unit''',
    [contentHash, version],
  );
  if (rows.isEmpty) return null;
  return (
    units: [
      for (final row in rows)
        if (row.columnAt(1) case final int unit)
          (unit, row.columnAt(2) as Uint8List),
    ],
    truncated: rows.first.columnAt(0) == 1,
    bytes: rows.first.columnAt(3) as int,
  );
}

void _saveText(
  Database db,
  String contentHash,
  String version,
  int unitCount,
  int bytes,
  bool truncated,
  List<(int, Uint8List)> units,
) {
  db.execute('DELETE FROM book_texts WHERE content_hash = ?', [contentHash]);
  // The book left the library while it was being read.
  if (db.select('SELECT 1 FROM books WHERE content_hash = ?', [
    contentHash,
  ]).isEmpty) {
    return;
  }
  db.execute(
    '''INSERT INTO book_texts
         (content_hash, text_version, unit_count, text_bytes, truncated)
       VALUES (?, ?, ?, ?, ?)''',
    [contentHash, version, unitCount, bytes, truncated ? 1 : 0],
  );
  final insert = db.prepare(
    'INSERT INTO book_text_units (content_hash, unit, text) VALUES (?, ?, ?)',
  );
  try {
    for (final (unit, text) in units) {
      insert.execute([contentHash, unit, text]);
    }
  } finally {
    insert.close();
  }
}
