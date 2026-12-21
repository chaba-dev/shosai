part of 'editions.dart';

/// A collection as the Collections view lists it (RFD 24).
final class CollectionSummary {
  const CollectionSummary(
    this.id,
    this.name,
    this.bookCount,
    this.covers, {
    this.sort = CollectionSort.initial,
  });

  final String id;

  /// The name in the reader's spelling.
  final String name;

  /// The cards the collection shows: its member files projected through the
  /// current edition groups, one card per group with a member file.
  final int bookCount;

  /// The collection's first cards in its [sort], at most
  /// [collectionCoverLimit], each holding only its member files.
  final List<BookEdition> covers;

  /// The sort the collection's page shows, the last the reader chose.
  final CollectionSort sort;

  /// This collection shown in [sort].
  CollectionSummary withSort(CollectionSort sort) =>
      CollectionSummary(id, name, bookCount, covers, sort: sort);
}

/// How a collection's page sorts its cards (RFD 24): by [by], ascending
/// unless [descending]. A card is read by its member files alone; ties fall
/// back to title and then the card, ascending either way, and books without
/// an author come last by author either way.
final class CollectionSort {
  const CollectionSort(this.by, {this.descending = false});

  /// The sort of a collection the reader has not sorted.
  static const initial = CollectionSort(LibrarySort.title);

  final LibrarySort by;
  final bool descending;

  @override
  bool operator ==(Object other) =>
      other is CollectionSort &&
      other.by == by &&
      other.descending == descending;

  @override
  int get hashCode => Object.hash(by, descending);
}

/// The longest collection name the reader can give, in characters.
const collectionNameLimit = 256;

/// The most covers a collection's card shows.
const collectionCoverLimit = 3;

/// The message of the conflict a change to a collection meets when the
/// books it names changed since the reader saw them.
const collectionChangedMessage = 'The collection changed. Look again.';

/// The message of the conflict a name already in use meets.
const collectionNameTakenMessage = 'A collection already has that name.';

/// The selected source must be verified by content before it can be added.
const collectionUnreadMessage =
    'The books must be verified before adding them.';

const _collectionNotFound = CoreException.notFound('Collection not found.');

/// Each membership of the collections [where] selects, with the shown file
/// it names and that file's card: a membership names a file by the file's
/// own key or by its content's. `c` is the collection_members row; [where]
/// is applied to both branches, so its arguments are passed twice.
/// The cards of the memberships `files` lists: each collection's editions
/// with a member file, with its member files' keys, the memberships' own
/// content keys, and whether it holds only some of the edition's files,
/// which have a row each in series_file_evidence.
const _collectionCards = '''cards AS MATERIALIZED (SELECT collection_id,
    edition_id, json_group_array(DISTINCT file_key) AS keys,
    json_group_array(DISTINCT member_key) AS members,
    count(DISTINCT file_key) < (SELECT count(*) FROM series_file_evidence e
      WHERE e.edition_id = files.edition_id) AS partial
  FROM files GROUP BY collection_id, edition_id)''';

/// A collection's cards in its sort (RFD 24), over a card's `sort_by`,
/// `descending`, keys and `card`: ties go by title and then the card,
/// ascending either way, and books without an author are last either way.
/// Each collection's terms but one pair are null, so they order nothing.
const _collectionOrder = '''
    CASE WHEN sort_by = 'title' AND NOT descending THEN title END,
    CASE WHEN sort_by = 'title' AND descending THEN title END DESC,
    CASE WHEN sort_by = 'author' THEN missing_author END,
    CASE WHEN sort_by = 'author' AND NOT descending THEN author END,
    CASE WHEN sort_by = 'author' AND descending THEN author END DESC,
    CASE WHEN sort_by = 'recent' AND NOT descending THEN recent END,
    CASE WHEN sort_by = 'recent' AND descending THEN recent END DESC,
    title, card''';

String _collectionFiles(String where) =>
    '''SELECT c.collection_id, c.file_key AS member_key, f.edition_id,
      f.file_key, c.position
    FROM collection_members c JOIN series_file_evidence f
      ON f.file_key = c.file_key WHERE $where
    UNION ALL
    SELECT c.collection_id, c.file_key, f.edition_id, f.file_key, c.position
    FROM collection_members c JOIN series_file_evidence f
      ON f.hash_key = c.file_key AND f.file_key != c.file_key WHERE $where''';

/// The reader's collections (RFD 24): flat, reader-chosen labels over books,
/// kept in Shōsai and never written into files or storage. Membership is
/// kept per file by content, as series decisions are, so it survives
/// regrouping editions, moved files and removing a book; a collection shows
/// one card per edition with a member file, holding only those files.
extension LibraryCollections on LibraryEditions {
  /// Every collection, by name, with its card count and first covers as a
  /// shelf over [sourceLocations] shows them; [query] matches names.
  Future<List<CollectionSummary>> collections({
    required List<String> sourceLocations,
    String query = '',
    bool hideAdult = false,
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      final needle = _normalized(query);
      final named = db.select(
        '''SELECT id, name, sort, sort_descending FROM collections
        WHERE ?1 = '' OR instr(search_name, ?1) > 0 ORDER BY name_key, id''',
        [needle],
      );
      return _summaries(db, named, hideAdult);
    });
  }

  /// The summaries of the collections [named] lists, in its order: each
  /// with its card count and first covers in its sort.
  List<CollectionSummary> _summaries(
    Database db,
    List<Row> named,
    bool hideAdult,
  ) {
    if (named.isEmpty) return const <CollectionSummary>[];
    final counts = {
      for (final row in db.select(
        '''
        WITH files AS (${_collectionFiles('c.collection_id IN (SELECT value FROM json_each(?1))')})
        SELECT collection_id, count(DISTINCT edition_id) FROM files
        ${hideAdult ? 'WHERE edition_id NOT IN (${_adultIds(db)})' : ''}
        GROUP BY collection_id''',
        [
          jsonEncode([for (final row in named) row['id']]),
        ],
      ))
        row.columnAt(0) as String: row.columnAt(1) as int,
    };
    final covers = <String, List<Row>>{};
    for (final row in _collectionRows(
      db,
      [...counts.keys],
      columns: 'p.payload, k.keys',
      query: '',
      format: null,
      each: collectionCoverLimit,
      hideAdult: hideAdult,
    )) {
      (covers[row['collection'] as String] ??= []).add(row);
    }
    return [
      for (final row in named)
        if (row['id'] as String case final id)
          CollectionSummary(
            id,
            row['name'] as String,
            counts[id] ?? 0,
            List.unmodifiable(_memberEditions(covers[id] ?? const [])),
            sort: _sortOf(row),
          ),
    ];
  }

  /// [collectionId] as the Collections view lists it, for the header of its
  /// open page; null when it no longer exists.
  Future<CollectionSummary?> collection(
    String collectionId, {
    required List<String> sourceLocations,
    bool hideAdult = false,
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      final named = db.select(
        'SELECT id, name, sort, sort_descending FROM collections WHERE id = ?',
        [collectionId],
      );
      return _summaries(db, named, hideAdult).firstOrNull;
    });
  }

  /// [editionId]'s card in [collectionId] as the collection shows it: only
  /// its member files, so reading or choosing from the card never offers a
  /// file the reader did not add. Null when none of its files is a member.
  Future<BookEdition?> collectionEdition(
    String collectionId,
    String editionId, {
    required List<String> sourceLocations,
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      final keys = {
        for (final row in db.select(
          '''SELECT file_key FROM (${_collectionFiles('c.collection_id = ?1')})
          WHERE edition_id = ?2''',
          [collectionId, editionId],
        ))
          row.columnAt(0) as String,
      };
      final payload =
          db
                  .select('SELECT payload FROM edition_pages WHERE id = ?', [
                    editionId,
                  ])
                  .firstOrNull
                  ?.columnAt(0)
              as String?;
      return payload == null
          ? null
          : _memberEdition(
              _withPossibleMatches(db, _decodeEdition(payload)),
              keys,
            );
    });
  }

  /// One page of [collectionId]'s cards, as [LibraryEditions.page] pages the
  /// shelf over [sourceLocations], in the collection's sort, which
  /// [EditionPage.collectionSort] names. Each card holds
  /// only its member files, and [query], [format] and the sort read only
  /// those files. [EditionPage.bookCount] counts the collection's cards,
  /// whatever [query] and [format] show. [EditionPage.snapshot] names the
  /// shelf and the collection's membership as shown; a change to either
  /// changes it, and [removeFromCollection] takes it.
  Future<EditionPage> collectionPage(
    String collectionId, {
    required List<String> sourceLocations,
    String query = '',
    BookFormat? format,
    int limit = 50,
    int offset = 0,
    bool hideAdult = false,
  }) {
    if (limit < 1 || limit > 500 || offset < 0) {
      throw const CoreException.invalidRequest('Invalid edition page.');
    }
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      final sort = _savedSort(db, collectionId);
      final rows = _collectionRows(
        db,
        [collectionId],
        columns: 'p.payload, k.keys',
        query: query,
        format: format,
        limit: limit + 1,
        offset: offset,
        hideAdult: hideAdult,
      );
      final editions = _memberEditions(rows.take(limit));
      return EditionPage(
        List.unmodifiable(editions),
        newCards: Map.unmodifiable(_newCards(db, editions, const {}, const {})),
        seriesLines: Map.unmodifiable(
          _seriesLines(
            db,
            [for (final edition in editions) edition.id],
            // A card holds only its member files; its line reads them.
            memberFiles: {
              for (final edition in editions)
                edition.id: {for (final file in edition.files) file.key},
            },
            hideAdult: hideAdult,
          ),
        ),
        hasMore: rows.length > limit,
        listings: Map.unmodifiable(_seriesListings(db)),
        snapshot: _collectionSnapshot(db, collectionId),
        collectionSort: sort,
        bookCount:
            db
                    .select(
                      '''WITH files AS (${_collectionFiles('c.collection_id = ?')})
                SELECT count(DISTINCT edition_id) FROM files
                ${hideAdult ? 'WHERE edition_id NOT IN (${_adultIds(db)})' : ''}''',
                      [collectionId, collectionId],
                    )
                    .single
                    .columnAt(0)
                as int,
      );
    });
  }

  /// Every card [collectionId]'s page lists with [query] and [format], in
  /// its sort and unbounded by paging, for Select all: each with the content
  /// keys of its memberships, which decisions name, and the [snapshot] they
  /// were read under, as [EditionPage.snapshot] names it.
  Future<({Map<String, SeriesFiles> books, String snapshot})> collectionBooks(
    String collectionId, {
    required List<String> sourceLocations,
    String query = '',
    BookFormat? format,
    bool hideAdult = false,
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _checkCollection(db, collectionId);
      final rows = _collectionRows(
        db,
        [collectionId],
        columns: 'k.edition_id, k.members',
        query: query,
        format: format,
        hideAdult: hideAdult,
      );
      return (
        books: {
          for (final row in rows)
            row.columnAt(0) as String: (
              keys: (jsonDecode(row.columnAt(1) as String) as List)
                  .cast<String>(),
              unread: const <UnreadSeriesFile>[],
            ),
        },
        snapshot: _collectionSnapshot(db, collectionId),
      );
    });
  }

  /// Sort [collectionId]'s page by [sort] from now on. Membership and the
  /// snapshot pages name are unchanged.
  Future<void> sortCollection(String collectionId, CollectionSort sort) =>
      _store.transaction((db) {
        _checkCollection(db, collectionId);
        db.execute(
          'UPDATE collections SET sort = ?, sort_descending = ? WHERE id = ?',
          [sort.by.name, sort.descending ? 1 : 0, collectionId],
        );
      });

  /// [columns] of the cards of [collectionIds] that [query], [format] and
  /// [hideAdult] show, each collection's in its sort, at most [each] of
  /// them where given: `k` is the card, as [_collectionCards] names it, and
  /// `p` its edition page. Each row also has its `collection`. A null
  /// [limit] reads every one.
  ResultSet _collectionRows(
    Database db,
    List<String> collectionIds, {
    required String columns,
    required String query,
    required BookFormat? format,
    int? limit,
    int offset = 0,
    int? each,
    required bool hideAdult,
  }) {
    final ids = jsonEncode(collectionIds);
    final needle = _normalized(query);
    _deriveFileKeys(db, ids);
    if (needle.isNotEmpty) _reconcileSeries(db);
    final conditions = <String>[
      if (hideAdult) 'k.edition_id NOT IN (${_adultIds(db)})',
    ];
    final arguments = <Object?>[];
    // A card holding every file of its edition reads the edition's own
    // keys; one holding only some reads those files' keys.
    const member =
        'm.collection_id = k.collection_id AND m.edition_id = k.edition_id';
    if (format != null) {
      conditions.add('''CASE WHEN k.partial THEN EXISTS (SELECT 1 FROM members m
            WHERE $member AND m.format = ?)
          ELSE (p.formats & ?) != 0 END''');
      arguments.addAll([format.index, 1 << format.index]);
    }
    if (needle.isNotEmpty) {
      conditions.add(
        '''(CASE WHEN k.partial THEN EXISTS (SELECT 1 FROM members m
            WHERE $member AND instr(m.search, ?) > 0)
          OR EXISTS (SELECT 1 FROM members m
            JOIN series_file_assertions f USING (edition_id, file_key)
            JOIN series_evidence e USING (edition_id, identity)
            WHERE $member AND instr(e.search_name, ?) > 0)
          OR EXISTS (SELECT 1 FROM members m
            JOIN series_file_members s USING (edition_id, file_key)
            WHERE $member AND s.series_id IN ($_matchingSeriesIds))
          ELSE k.edition_id IN (SELECT id FROM edition_page_search
            WHERE instr(text, ?) > 0) OR ${_seriesNameMatch('k.edition_id')} END)''',
      );
      arguments.addAll(List.filled(10, needle));
    }
    return db.select(
      '''WITH files AS (${_collectionFiles('c.collection_id IN (SELECT value FROM json_each(?))')}),
        $_collectionCards,
        members AS MATERIALIZED (SELECT k.collection_id, x.* FROM cards k
          JOIN collection_file_keys x ON x.edition_id = k.edition_id
          WHERE k.partial AND x.file_key IN (SELECT value FROM json_each(k.keys))),
        shows AS (SELECT * FROM (SELECT collection_id, edition_id, title, author,
            missing_author, max(recent) OVER (PARTITION BY collection_id,
              edition_id) AS recent,
            row_number() OVER (PARTITION BY collection_id, edition_id
              ORDER BY quality DESC, ordinal) AS shown FROM members)
          WHERE shown = 1),
        keyed AS (SELECT $columns, k.collection_id AS collection,
          k.edition_id AS card, c.sort AS sort_by,
          c.sort_descending AS descending,
          iif(k.partial, s.title, p.title) AS title,
          iif(k.partial, s.author, p.author) AS author,
          iif(k.partial, s.missing_author, p.missing_author) AS missing_author,
          iif(k.partial, s.recent, p.recent) AS recent
        FROM cards k JOIN edition_pages p ON p.id = k.edition_id
        JOIN collections c ON c.id = k.collection_id
        LEFT JOIN shows s ON s.collection_id = k.collection_id
          AND s.edition_id = k.edition_id
        ${conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}'}),
        ranked AS (SELECT *, row_number() OVER (PARTITION BY collection
          ORDER BY $_collectionOrder) AS rank FROM keyed)
        SELECT * FROM ranked WHERE ? < 0 OR rank <= ?
        ORDER BY collection, rank LIMIT ? OFFSET ?''',
      [
        ids,
        ids,
        ...arguments,
        // SQLite reads a negative limit as none.
        each ?? -1,
        each ?? -1,
        limit ?? -1,
        offset,
      ],
    );
  }

  /// The keys of every file [collectionId] holds, as [seriesFiles] names
  /// them, for _Add from library_: a book whose files are all here is in it
  /// already. A source listed by its revision whose digest is now known to
  /// be one of them is too, by its source key: the revision is never
  /// reused, so the key a reader chose it by still names those bytes.
  Future<Set<String>> collectionFiles(String collectionId) => _store.read((db) {
    _checkCollection(db, collectionId);
    return {
      for (final row in db.select(
        '''WITH held AS (SELECT file_key FROM collection_members
          WHERE collection_id = ?)
        SELECT file_key FROM held
        UNION SELECT 'source:' || json_array(f.location_id, f.locator_key,
            f.size, f.revision)
          FROM library_source_files f
          WHERE f.revision IS NOT NULL AND f.content_hash IS NOT NULL
            AND 'hash:' || f.content_hash IN held
        UNION SELECT 'source:' || json_array(a.location_id, a.locator_key,
            a.size, a.revision)
          FROM library_source_admissions a
          WHERE a.revision IS NOT NULL AND 'hash:' || a.content_hash IN held''',
        [collectionId],
      ))
        row.columnAt(0) as String,
    };
  });

  /// The collections that already hold every one of [files], as
  /// [seriesFiles] names them, for the checks beside _Add to collection_:
  /// adding them there would change nothing. A collection holding only some
  /// of them, or another file of their edition, is not one.
  Future<Set<String>> collectionsOf(List<String> files) {
    final keys = files.toSet().toList();
    if (keys.isEmpty) return Future.value(const {});
    return _store.read(
      (db) => {
        for (final row in db.select(
          '''SELECT collection_id FROM collection_members
          WHERE file_key IN (SELECT value FROM json_each(?))
          GROUP BY collection_id HAVING count(*) = ?''',
          [jsonEncode(keys), keys.length],
        ))
          row.columnAt(0) as String,
      },
    );
  }

  /// Name a new collection and add [files], as [seriesFiles] names them, in
  /// that order; returns its id. A name in use, under Unicode canonical
  /// caseless matching, is refused with a conflict.
  Future<String> createCollection(
    String name, {
    List<String> files = const [],
  }) => _store.transaction((db) {
    final trimmed = _collectionName(name);
    _checkNameFree(db, trimmed, null);
    final id = 'collection:${newUuid()}';
    db.execute(
      '''INSERT INTO collections (id, name, name_key, search_name, created_at)
      VALUES (?, ?, ?, ?, ?)''',
      [
        id,
        trimmed,
        bookNameKey(trimmed),
        _normalized(trimmed),
        DateTime.now().toUtc().toIso8601String(),
      ],
    );
    if (files.isNotEmpty) _addMembers(db, id, files);
    return id;
  });

  /// Rename [collectionId]; only its spelling may match its own name.
  Future<void> renameCollection(String collectionId, String name) =>
      _store.transaction((db) {
        final trimmed = _collectionName(name);
        _checkCollection(db, collectionId);
        _checkNameFree(db, trimmed, collectionId);
        db.execute(
          '''UPDATE collections SET name = ?, name_key = ?, search_name = ?
          WHERE id = ?''',
          [trimmed, bookNameKey(trimmed), _normalized(trimmed), collectionId],
        );
      });

  /// Delete [collectionId] and its memberships. No book, note, offline copy
  /// or file is touched, and adding the books again does not bring it back.
  Future<void> deleteCollection(String collectionId) =>
      _store.transaction((db) {
        _checkCollection(db, collectionId);
        db.execute('DELETE FROM collection_members WHERE collection_id = ?', [
          collectionId,
        ]);
        db.execute('DELETE FROM collections WHERE id = ?', [collectionId]);
      });

  /// Append [files], as [seriesFiles] names them, to [collectionId] in the
  /// order given; a file already in it keeps its place. Files that changed
  /// since they were shown, or whose content is still unidentified, are
  /// refused with a conflict.
  Future<void> addToCollection(String collectionId, List<String> files) =>
      _store.transaction((db) {
        _checkCollection(db, collectionId);
        _addMembers(db, collectionId, files);
      });

  /// Take the cards [editionIds] out of [collectionId]: every membership
  /// that puts one of their files in it. Their other collections, the books
  /// and their files stay. The change is refused with a conflict unless the
  /// collection is as [snapshot], from the [collectionPage] that showed
  /// the cards, names it.
  Future<void> removeFromCollection(
    String collectionId,
    List<String> editionIds, {
    required String snapshot,
    required List<String> sourceLocations,
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _checkCollection(db, collectionId);
      _checkSnapshot(db, collectionId, snapshot);
      final ids = editionIds.toSet().toList();
      _checkShown(db, ids);
      db.execute(
        '''DELETE FROM collection_members WHERE collection_id = ?1
        AND file_key IN (SELECT member_key FROM (${_collectionFiles('c.collection_id = ?1')})
          WHERE edition_id IN (SELECT value FROM json_each(?2)))''',
        [collectionId, jsonEncode(ids)],
      );
      _changed(db, collectionId);
    });
  }
}

String _collectionName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty || trimmed.runes.length > collectionNameLimit) {
    throw const CoreException.invalidRequest('Invalid collection name.');
  }
  return trimmed;
}

void _checkCollection(Database db, String id) {
  if (db.select('SELECT 1 FROM collections WHERE id = ?', [id]).isEmpty) {
    throw _collectionNotFound;
  }
}

void _checkNameFree(Database db, String name, String? except) {
  if (db.select(
    'SELECT 1 FROM collections WHERE name_key = ? AND id IS NOT ?',
    [bookNameKey(name), except],
  ).isNotEmpty) {
    throw const CoreException.conflict(collectionNameTakenMessage);
  }
}

/// Refuse with a conflict unless every card of [ids] is still shown.
void _checkShown(Database db, List<String> ids) {
  final found =
      db
              .select(
                '''SELECT count(*) FROM edition_pages
        WHERE id IN (SELECT value FROM json_each(?))''',
                [jsonEncode(ids)],
              )
              .single
              .columnAt(0)
          as int;
  if (found != ids.length) {
    throw const CoreException.conflict(collectionChangedMessage);
  }
}

/// Append the current keys of [files] to [collectionId], each once.
void _addMembers(Database db, String collectionId, List<String> files) {
  final keys = _currentFiles(db, files);
  if (keys.any((key) => !key.startsWith('hash:'))) {
    throw const CoreException.conflict(collectionUnreadMessage);
  }
  var next =
      db
              .select(
                '''SELECT coalesce(max(position) + 1, 0)
          FROM collection_members WHERE collection_id = ?''',
                [collectionId],
              )
              .single
              .columnAt(0)
          as int;
  final insert = db.prepare(
    'INSERT OR IGNORE INTO collection_members VALUES (?, ?, ?)',
  );
  try {
    final first = next;
    for (final key in keys) {
      insert.execute([collectionId, key, next]);
      if (db.updatedRows > 0) next++;
    }
    if (next > first) _changed(db, collectionId);
  } finally {
    insert.close();
  }
}

/// Count a change to [collectionId]'s membership or order.
void _changed(Database db, String collectionId) => db.execute(
  'UPDATE collections SET revision = revision + 1 WHERE id = ?',
  [collectionId],
);

/// The shelf's generation and [collectionId]'s revision, which a page of
/// the collection names.
String _collectionSnapshot(Database db, String collectionId) {
  final generation = db
      .select('SELECT generation FROM edition_page_state')
      .single
      .columnAt(0);
  final revision = db
      .select('SELECT revision FROM collections WHERE id = ?', [collectionId])
      .single
      .columnAt(0);
  return '$generation.$revision';
}

void _checkSnapshot(Database db, String collectionId, String snapshot) {
  if (_collectionSnapshot(db, collectionId) != snapshot) {
    throw const CoreException.conflict(collectionChangedMessage);
  }
}

/// Make the sort and search keys of every file of the editions where a
/// collection of [ids], a JSON list, holds only some files and that have
/// none yet, from their stored rows, a bounded batch at a time.
void _deriveFileKeys(Database db, String ids) {
  final missing = [
    for (final row in db.select(
      '''WITH files AS (${_collectionFiles('c.collection_id IN (SELECT value FROM json_each(?))')}),
      $_collectionCards
      SELECT DISTINCT edition_id FROM cards WHERE partial
        AND edition_id NOT IN (SELECT edition_id FROM collection_file_keys)''',
      [ids, ids],
    ))
      row.columnAt(0) as String,
  ];
  if (missing.isEmpty) return;
  final insert = db.prepare(
    'INSERT OR REPLACE INTO collection_file_keys VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  );
  try {
    for (var start = 0; start < missing.length; start += 500) {
      for (final row in db.select(
        '''SELECT payload FROM edition_pages
        WHERE id IN (SELECT value FROM json_each(?))''',
        [jsonEncode(missing.sublist(start, min(start + 500, missing.length)))],
      )) {
        final edition = _decodeEdition(row.columnAt(0) as String);
        for (final (ordinal, file) in edition.files.indexed) {
          insert.execute([
            edition.id,
            file.key,
            BookEdition._quality(file),
            ordinal,
            _sortBytes(_normalized(file.title)),
            _sortBytes(_normalized(file.author ?? '')),
            (file.author ?? '').isEmpty ? 1 : 0,
            file.book?.lastRead ?? file.book?.dateAdded ?? '',
            file.format.index,
            _normalized('${file.title}\n${file.author ?? ''}\n${file.name}'),
          ]);
        }
      }
    }
  } finally {
    insert.close();
  }
}

/// The member editions of [rows], read with `p.payload, k.keys`.
List<BookEdition> _memberEditions(Iterable<Row> rows) => [
  for (final row in rows)
    ?_memberEdition(
      _decodeEdition(row['payload'] as String),
      (jsonDecode(row['keys'] as String) as List).cast<String>().toSet(),
    ),
];

/// [collectionId]'s saved sort; a collection that is gone is not found.
CollectionSort _savedSort(Database db, String collectionId) => _sortOf(
  db.select('SELECT sort, sort_descending FROM collections WHERE id = ?', [
        collectionId,
      ]).firstOrNull ??
      (throw _collectionNotFound),
);

CollectionSort _sortOf(Row row) => CollectionSort(
  LibrarySort.values.byName(row['sort'] as String),
  descending: row['sort_descending'] == 1,
);

/// [edition] holding only the files [keys] names, or null when none is
/// shown.
BookEdition? _memberEdition(BookEdition? edition, Set<String> keys) {
  if (edition == null) return null;
  final files = [
    for (final file in edition.files)
      if (keys.contains(file.key)) file,
  ];
  if (files.isEmpty) return null;
  return BookEdition(
    edition.id,
    files,
    preferredKey: edition.preferredKey,
    possibleMatches: edition.possibleMatches,
  );
}
