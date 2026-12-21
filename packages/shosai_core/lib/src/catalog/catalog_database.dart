/// Worker-isolate catalog import and reads. No library database is opened here.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../../catalog.dart';
import '../library/book.dart' show CatalogAcquisition;
import '../library/editions.dart'
    show CatalogSeriesEntry, CatalogWork, PublicationMetadata;
import '../search/case_fold.dart';

typedef CatalogBook = ({
  String id,
  String title,
  List<String> authors,
  String? coverUrl,
  List<String> sources,
});
typedef CatalogAuthor = ({String id, String name, int books});
typedef CatalogFilters = ({
  List<String> languages,
  List<({String id, String name})> sources,
});
typedef CatalogCategory = ({String id, String label, int books});

/// One file a catalog offers for a work. [catalogId] and [catalogName] name
/// the catalog it is read from, which the book page's actions and the
/// library's folder use (RFD 30); [sourceId] names who published it. In the
/// merged snapshot each source is a Shōsai catalog of its own, whose
/// identity is the source's ID. [rules] are what a profile catalog states
/// about the edition and the merged snapshot leaves to be inferred: null
/// there.
typedef CatalogEdition = ({
  String catalogId,
  String catalogName,
  String sourceId,
  String editionId,
  String sourceName,
  String sourceWebsite,
  String? catalogCredit,
  String? supportUrl,
  String variant,
  String language,
  String sourceUrl,
  String rights,
  String acquisitionUrl,
  String format,
  int? sizeBytes,
  String? coverUrl,
  CatalogEditionRules? rules,
});

/// What a profile catalog states about an edition (RFD 30): whether its
/// link hands over the file rather than selling or lending it, the
/// conversion it needs before it reads, and other addresses that serve the
/// same bytes, in the order to try them.
typedef CatalogEditionRules = ({
  bool direct,
  String? conversion,
  List<Uri> otherAddresses,
});

/// A work's author as the details page names them: the reading-order name
/// when the catalog supplies one, life years when known, and their book count.
typedef CatalogBookAuthor = ({
  String id,
  String name,
  int? birthYear,
  int? deathYear,
  int books,
});

/// One taxonomy value assigned to a work (RFD 25), with the catalog's labels.
/// [kind] is `genre`, `audience` or `form`.
typedef CatalogGenre = ({
  String id,
  String kind,
  String labelEn,
  String labelJa,
  bool primary,
});

/// One value of the catalog's genre taxonomy, with its labels.
typedef CatalogTaxonomyValue = ({
  String id,
  String kind,
  String labelEn,
  String labelJa,
});

/// A taxonomy value with the number of books a search finds with it chosen.
typedef CatalogFacet = ({
  String id,
  String kind,
  String labelEn,
  String labelJa,
  int books,
});

/// The books a search finds and the taxonomy values it can narrow them by.
typedef CatalogFacets = ({int books, List<CatalogFacet> values});

typedef CatalogBookDetails = ({
  CatalogBook book,
  List<CatalogEdition> editions,
  List<String> subjects,
  List<CatalogBookAuthor> authors,
  String? summary,
  int? readingEase,

  /// The long description, as plain paragraphs separated by blank lines.
  String? description,
  int? wordCount,

  /// The calendar date (`YYYY-MM-DD`) a source released its edition: never a
  /// publication year.
  String? released,

  /// The name of the source that released the edition on [released].
  String? releasedBy,

  /// The series the book belongs to, with its position when numbered.
  List<({String name, int? position})> series,

  /// The work's genres, audiences and form: the primary genre first, then
  /// in taxonomy order.
  List<CatalogGenre> genres,

  /// Up to [catalogMoreByAuthorLimit] other books by the first author.
  List<CatalogBook> moreByAuthor,
});

const catalogMoreByAuthorLimit = 12;

/// The audience of books restricted to readers 18 or older (RFD 25). Where
/// a query takes `adult: false`, books with it are left out.
const catalogAdultAudience = 'adult';

/// A condition that book [column] is not for adults only.
String _notAdult(String column) =>
    '''NOT EXISTS (SELECT 1 FROM book_genres ag WHERE ag.book_id=$column
    AND ag.genre_id='$catalogAdultAudience')''';

bool catalogMatches(String path, CatalogManifest candidate) {
  if (!File(path).existsSync()) return false;
  try {
    return _read(path, (db) {
      // An older catalog is never current, whatever its manifest says.
      if (db.userVersion != catalogDatabaseVersion) return false;
      // An intact manifest does not establish that the search pages survived.
      // This runs only on an eligible refresh, off the UI isolate.
      if (db
          .select('PRAGMA integrity_check')
          .any((row) => row.values.single != 'ok')) {
        return false;
      }
      final rows = db.select('SELECT manifest FROM catalog_metadata');
      if (rows.length != 1 || rows.single['manifest'] is! String) return false;
      final installed = CatalogManifest.parse(
        rows.single['manifest'] as String,
      );
      return installed.files.length == candidate.files.length &&
          installed.files.entries.every(
            (e) => candidate.files[e.key] == e.value,
          ) &&
          installed.sourceCounts.length == candidate.sourceCounts.length &&
          installed.sourceCounts.entries.every(
            (e) => candidate.sourceCounts[e.key] == e.value,
          );
    });
  } on SqliteException {
    return false;
  } on FormatException {
    return false;
  }
}

/// Loads a verified snapshot that [stage] holds. Relative edition cover URLs
/// name inventoried thumbnails and are resolved against [root], the snapshot
/// URL the files came from.
void importCatalog(String stage, String manifestText, Uri root) {
  final manifest = CatalogManifest.parse(manifestText);
  // Verify even inventory entries that this version does not interpret.
  for (final entry in manifest.files.entries) {
    final bytes = File('$stage/${entry.key}').readAsBytesSync();
    if (bytes.length != entry.value.sizeBytes ||
        sha256.convert(bytes).toString() != entry.value.sha256) {
      throw FormatException('Catalog checksum mismatch: ${entry.key}');
    }
  }
  final db = sqlite3.open('$stage/catalog.sqlite3');
  try {
    db.execute(catalogSchema);
    db.execute('BEGIN');
    for (final entry in {
      ...catalogTables,
      // Earlier snapshots omit the descriptive tables; they then stay empty.
      for (final optional in optionalCatalogTables.entries)
        if (manifest.files.containsKey('${optional.key}/0.json'))
          optional.key: optional.value,
    }.entries) {
      final table = entry.key;
      final fields = db.select('PRAGMA table_info($table)');
      final columns = fields.map((row) => row['name'] as String).toList();
      final cover = table == 'editions' ? columns.indexOf('cover_url') : -1;
      final stmt = db.prepare(
        'INSERT INTO $table VALUES (${List.filled(columns.length, '?').join(',')})',
      );
      try {
        for (final part in entry.value.parts.split('')) {
          final rows = jsonDecode(
            File('$stage/$table/$part.json').readAsStringSync(),
          );
          if (rows is! List) {
            throw const FormatException('Expected catalog rows');
          }
          for (final row in rows) {
            // Newer snapshots may add columns; unknown ones are ignored and
            // absent ones are null, which NOT NULL columns then reject.
            if (row is! Map) {
              throw const FormatException('Invalid catalog columns');
            }
            for (final field in fields) {
              final value = row[field['name']];
              if ((value == null && field['notnull'] == 1) ||
                  (value != null &&
                      (field['type'] == 'TEXT'
                          ? value is! String
                          : value is! int))) {
                throw const FormatException('Invalid catalog column type');
              }
            }
            final values = [for (final column in columns) row[column]];
            if (cover >= 0) {
              values[cover] = _coverUrl(
                values[cover] as String?,
                manifest,
                root,
              );
            }
            stmt.execute(values);
          }
        }
      } finally {
        stmt.close();
      }
    }
    finishCatalogImport(db, manifestText, manifest.sourceCounts);
  } finally {
    db.close();
  }
}

/// Indexes and checks the rows inserted into [db] inside its open
/// transaction, records [manifestText] and commits. Editions are counted
/// against [sourceCounts] when the snapshot gives them.
void finishCatalogImport(
  Database db,
  String manifestText,
  Map<String, int>? sourceCounts,
) {
  db.execute('CREATE INDEX catalog_editions_book ON editions(book_id)');
  db.execute(
    'CREATE INDEX catalog_book_authors_author ON book_authors(author_id)',
  );
  final counts = {
    for (final row in db.select(
      'SELECT source_id, COUNT(*) AS n FROM editions GROUP BY source_id',
    ))
      row['source_id'] as String: row['n'] as int,
  };
  if (counts.isEmpty ||
      (sourceCounts != null &&
          (counts.length != sourceCounts.length ||
              !counts.entries.every((e) => sourceCounts[e.key] == e.value))) ||
      db.select('PRAGMA foreign_key_check').isNotEmpty ||
      // Only a genre can be primary, and a work has at most one form.
      db.select(
        '''SELECT 1 FROM book_genres bg JOIN genres g ON g.id=bg.genre_id
        WHERE bg.is_primary=1 AND g.kind<>'genre' LIMIT 1''',
      ).isNotEmpty ||
      db.select(
        '''SELECT 1 FROM book_genres bg JOIN genres g ON g.id=bg.genre_id
        WHERE g.kind='form' GROUP BY bg.book_id HAVING COUNT(*)>1
        LIMIT 1''',
      ).isNotEmpty ||
      db.select(
        '''SELECT 1 FROM books b WHERE NOT EXISTS
        (SELECT 1 FROM editions e WHERE e.book_id=b.id) LIMIT 1''',
      ).isNotEmpty) {
    throw const FormatException('Incomplete catalog relationships');
  }
  db.execute('''CREATE VIRTUAL TABLE catalog_search USING fts5(
    title, authors, tokenize='trigram case_sensitive 1')''');
  final insert = db.prepare(
    'INSERT INTO catalog_search(rowid, title, authors) VALUES (?, ?, ?)',
  );
  // Contributors credited only in an edition's label, such as the
  // translator of one of several translations, are searchable with the
  // work; they stay off its byline and its Authors.
  final credited = <String, Set<String>>{};
  for (final row in db.select(
    "SELECT book_id, variant_label FROM editions "
    "WHERE instr(variant_label, ' · ') > 0",
  )) {
    final parts = (row['variant_label'] as String).split(' · ');
    // The last part names the format, such as “EPUB3 with images”.
    for (final part in parts.take(parts.length - 1)) {
      final names = _credit.firstMatch(part)?.namedGroup('names');
      if (names != null) {
        (credited[row['book_id'] as String] ??= {}).add(names);
      }
    }
  }
  try {
    // Editions titled apart from their work, such as an older spelling
    // (トロツコ for トロッコ) or a translation, find it too.
    for (final row in db.select('''SELECT b.rowid, b.id, b.title,
      (SELECT group_concat(title, char(10)) FROM
        (SELECT DISTINCT e.title FROM editions e
         WHERE e.book_id=b.id AND e.title<>b.title)) AS editions,
      (SELECT group_concat(name, char(10)) FROM
        (SELECT a.name FROM book_authors ba JOIN authors a ON a.id=ba.author_id
         WHERE ba.book_id=b.id
         UNION ALL
         SELECT d.display_name FROM book_authors ba
         JOIN author_details d ON d.author_id=ba.author_id
         WHERE ba.book_id=b.id)) AS authors FROM books b''')) {
      insert.execute([
        row['rowid'],
        caseFold(
          [row['title'] as String, ?row['editions'] as String?].join('\n'),
        ),
        caseFold(
          [?row['authors'] as String?, ...?credited[row['id']]].join('\n'),
        ),
      ]);
    }
  } finally {
    insert.close();
  }
  db.execute("INSERT INTO catalog_search(catalog_search) VALUES ('optimize')");
  db.execute(
    "INSERT INTO catalog_search(catalog_search) VALUES ('integrity-check')",
  );
  db.execute('CREATE TABLE catalog_metadata(manifest TEXT NOT NULL) STRICT');
  db.execute('INSERT INTO catalog_metadata VALUES (?)', [manifestText]);
  db.execute('COMMIT');
  if (db.select('PRAGMA integrity_check').single.values.single != 'ok') {
    throw const FormatException('Invalid catalog database');
  }
}

/// An absolute HTTP(S) cover stays as published; any other must name an
/// inventoried thumbnail, which is resolved against the snapshot.
String? _coverUrl(String? url, CatalogManifest manifest, Uri root) {
  if (url == null) return null;
  final uri = Uri.tryParse(url);
  if (uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty) {
    return url;
  }
  if (manifest.thumbnails.containsKey(url)) return root.resolve(url).toString();
  throw FormatException('Catalog cover is not inventoried: $url');
}

T _read<T>(String path, T Function(Database) body) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final version = db.userVersion;
    if (version >= 1 && version < catalogDatabaseVersion) {
      // Catalogs installed before the genre tables (versions 1 to 4) read
      // as having no genres until a refresh replaces them. The temporary
      // tables are private to this read-only connection.
      db.execute('''CREATE TEMP TABLE genres(id TEXT, kind TEXT,
        label_en TEXT, label_ja TEXT, position INTEGER);
        CREATE TEMP TABLE book_genres(book_id TEXT, genre_id TEXT,
        is_primary INTEGER)''');
    }
    switch (version) {
      case catalogDatabaseVersion || 4:
        break;
      case 2 || 3:
        // These have every other table; only their search index lacks the
        // contributors credited in edition labels (2) or the titles of
        // editions titled apart from their work (2 and 3). They stay readable
        // until a refresh rebuilds them.
        break;
      case 1:
        // A catalog installed before the details tables stays searchable until
        // a refresh replaces it. Empty temporary tables (private to this
        // read-only connection) stand in for the details it does not have.
        db.execute('''CREATE TEMP TABLE author_details(author_id TEXT,
          display_name TEXT, birth_year INTEGER, death_year INTEGER);
          CREATE TEMP TABLE book_details(book_id TEXT, summary TEXT,
          reading_ease INTEGER)''');
      default:
        throw const FormatException('Unsupported installed catalog');
    }
    return body(db);
  } finally {
    db.close();
  }
}

CatalogBook _book(Database db, Row row) => (
  id: row['id'] as String,
  title: row['title'] as String,
  coverUrl:
      db.select(
            'SELECT cover_url FROM editions WHERE book_id=? ORDER BY display_order LIMIT 1',
            [row['id']],
          ).single['cover_url']
          as String?,
  sources: List.unmodifiable(
    db
        .select(
          'SELECT DISTINCT s.name FROM editions e JOIN sources s ON s.id=e.source_id WHERE e.book_id=? ORDER BY s.name',
          [row['id']],
        )
        .map((r) => r['name'] as String),
  ),
  authors: List.unmodifiable(
    db
        .select(
          '''SELECT COALESCE(d.display_name, a.name) AS name FROM book_authors ba
    JOIN authors a ON a.id=ba.author_id
    LEFT JOIN author_details d ON d.author_id=a.id
    WHERE ba.book_id=? ORDER BY ba.position''',
          [row['id']],
        )
        .map((row) => row['name'] as String),
  ),
);

/// A credit part of an edition label: one of [catalogCreditPhrases], or a
/// role and a colon, then the names.
final _credit = RegExp(
  '^(?:(?:${catalogCreditPhrases.values.map(RegExp.escape).join('|')}) '
  r'|[^:]+: )(?<names>.+)$',
);

List<CatalogBook> searchCatalog(
  String path,
  String query,
  String? category,
  String? language,
  String? source,
  String? author,
  List<String> genres,
  int limit,
  int offset, {
  required bool adult,
  Map<String, String> genreKinds = const {},
}) {
  if (!File(path).existsSync()) return const [];
  return _read(path, (db) {
    final (from, values) = _scope(
      db,
      query,
      category,
      language,
      source,
      author,
      genres,
      adult: adult,
      genreKinds: genreKinds,
    );
    final rows = db.select(
      'SELECT b.id, b.title $from '
      'ORDER BY b.title COLLATE NOCASE, b.id LIMIT ? OFFSET ?',
      [...values, limit, offset],
    );
    return List.unmodifiable(rows.map((row) => _book(db, row)));
  });
}

List<CatalogTaxonomyValue> catalogTaxonomyOf(Database db) => [
  for (final row in db.select(
    'SELECT id, kind, label_en, label_ja FROM genres ORDER BY position, id',
  ))
    (
      id: row['id'] as String,
      kind: row['kind'] as String,
      labelEn: row['label_en'] as String,
      labelJa: row['label_ja'] as String,
    ),
];

/// The catalog's taxonomy values (RFD 25) in taxonomy order: the labels of
/// chosen filters, and which chosen IDs a catalog update retired.
List<CatalogTaxonomyValue> catalogTaxonomy(String path) {
  if (!File(path).existsSync()) return const [];
  return _read(path, (db) => List.unmodifiable(catalogTaxonomyOf(db)));
}

/// How many books a search finds, and for each taxonomy value how many of
/// them it would find with that value chosen too (RFD 25, Search filters).
/// Values of one kind are counted with the other kinds' choices applied and
/// without their own kind's, since chosen values of a kind add books. Values
/// with no books are left out; the rest are in taxonomy order.
CatalogFacets catalogFacets(
  String path,
  String query,
  String? category,
  String? language,
  String? source,
  String? author,
  List<String> genres, {
  required bool adult,
  Map<String, String> genreKinds = const {},
}) {
  if (!File(path).existsSync()) return (books: 0, values: const []);
  return _read(path, (db) {
    final (from, values) = _scope(
      db,
      query,
      category,
      language,
      source,
      author,
      genres,
      adult: adult,
      genreKinds: genreKinds,
    );
    final books =
        db.select('SELECT COUNT(*) AS n $from', values).single['n'] as int;
    final counted = <CatalogFacet>[];
    for (final kind in const ['genre', 'audience', 'form']) {
      final (from, values) = _scope(
        db,
        query,
        category,
        language,
        source,
        author,
        genres,
        adult: adult,
        exceptKind: kind,
        genreKinds: genreKinds,
      );
      counted.addAll(
        db
            .select(
              '''SELECT g.id, g.kind, g.label_en, g.label_ja, COUNT(*) AS n
              FROM book_genres bg JOIN genres g ON g.id=bg.genre_id
              WHERE g.kind=? AND bg.book_id IN (SELECT b.id $from)
              GROUP BY g.id''',
              [kind, ...values],
            )
            .map(
              (row) => (
                id: row['id'] as String,
                kind: row['kind'] as String,
                labelEn: row['label_en'] as String,
                labelJa: row['label_ja'] as String,
                books: row['n'] as int,
              ),
            ),
      );
    }
    final order = {
      for (final (position, value) in catalogTaxonomyOf(db).indexed)
        value.id: position,
    };
    counted.sort((a, b) => order[a.id]!.compareTo(order[b.id]!));
    return (books: books, values: List.unmodifiable(counted));
  });
}

/// The FROM and WHERE clauses, over `books b`, and their values for a
/// search. Chosen [genres] match any value of their kind and every kind
/// chosen, except [exceptKind]; an ID the catalog does not know matches
/// nothing. Without [adult], adult books are left out, so the adult value
/// counts no books and is not offered. The search index is joined only for
/// a query.
(String, List<Object?>) _scope(
  Database db,
  String query,
  String? category,
  String? language,
  String? source,
  String? author,
  List<String> genres, {
  required bool adult,
  String? exceptKind,
  Map<String, String> genreKinds = const {},
}) {
  final folded = caseFold(query.trim());
  final where = <String>[if (!adult) _notAdult('b.id')];
  final values = <Object?>[];
  if (folded.isNotEmpty) {
    if (folded.runes.length >= 3) {
      where.add('catalog_search MATCH ?');
      values.add('"${folded.replaceAll('"', '""')}"');
    } else {
      where.add(
        '(instr(catalog_search.title, ?) > 0 OR instr(catalog_search.authors, ?) > 0)',
      );
      values.addAll([folded, folded]);
    }
  }
  if (category != null) {
    where.add(
      'EXISTS (SELECT 1 FROM book_categories bc WHERE bc.book_id=b.id AND bc.category_id=?)',
    );
    values.add(category);
  }
  if (author != null) {
    where.add(
      'EXISTS (SELECT 1 FROM book_authors ba WHERE ba.book_id=b.id AND ba.author_id=?)',
    );
    values.add(author);
  }
  if (language != null || source != null) {
    where.add('''EXISTS (SELECT 1 FROM editions e WHERE e.book_id=b.id
      ${language == null ? '' : 'AND e.language=?'}
      ${source == null ? '' : 'AND e.source_id=?'})''');
    if (language != null) values.add(language);
    if (source != null) values.add(source);
  }
  if (genres.isNotEmpty) {
    final kinds = <String?, List<String>>{};
    final known = {
      for (final row in db.select(
        'SELECT id, kind FROM genres WHERE id IN '
        '(${List.filled(genres.length, '?').join(', ')})',
        genres,
      ))
        row['id'] as String: row['kind'] as String,
      ...genreKinds,
    };
    for (final id in genres) {
      (kinds[known[id]] ??= []).add(id);
    }
    for (final MapEntry(key: kind, value: ids) in kinds.entries) {
      if (kind != null && kind == exceptKind) continue;
      where.add('''EXISTS (SELECT 1 FROM book_genres bg WHERE bg.book_id=b.id
        AND bg.genre_id IN (${List.filled(ids.length, '?').join(', ')}))''');
      values.addAll(ids);
    }
  }
  return (
    'FROM books b '
        '${folded.isEmpty ? '' : 'JOIN catalog_search ON catalog_search.rowid=b.rowid '}'
        '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}',
    values,
  );
}

List<CatalogCategory> catalogCategories(String path, {required bool adult}) {
  if (!File(path).existsSync()) return const [];
  return _read(
    path,
    (db) => List.unmodifiable(
      db
          .select('''SELECT c.id, c.label, COUNT(*) AS n
    FROM categories c JOIN book_categories bc ON bc.category_id=c.id
    ${adult ? '' : 'WHERE ${_notAdult('bc.book_id')}'}
    GROUP BY c.id ORDER BY c.label COLLATE NOCASE, c.id''')
          .map(
            (row) => (
              id: row['id'] as String,
              label: row['label'] as String,
              books: row['n'] as int,
            ),
          ),
    ),
  );
}

/// Two real members of each requested category. Limit on the membership index
/// before joining books; bundled artwork needs no member lookup at all.
Map<String, List<CatalogBook>> catalogCategoryPreviews(
  String path,
  List<String> categoryIds, {
  required bool adult,
}) {
  if (!File(path).existsSync()) return const {};
  return _read(path, (db) {
    final previews = <String, List<CatalogBook>>{};
    for (final id in categoryIds.toSet()) {
      final rows = db.select(
        '''SELECT b.id, b.title FROM (
        SELECT book_id FROM book_categories WHERE category_id=?
        ${adult ? '' : 'AND ${_notAdult('book_categories.book_id')}'}
        ORDER BY book_id LIMIT 2
      ) bc JOIN books b ON b.id=bc.book_id ORDER BY b.id''',
        [id],
      );
      if (rows.isNotEmpty) {
        previews[id] = [for (final row in rows) _book(db, row)];
      }
    }
    return Map.unmodifiable({
      for (final entry in previews.entries)
        entry.key: List<CatalogBook>.unmodifiable(entry.value),
    });
  });
}

List<CatalogAuthor> catalogAuthors(
  String path,
  String query,
  int limit,
  int offset, {
  required bool adult,
}) {
  if (!File(path).existsSync()) return const [];
  return _read(path, (db) {
    // Author names are small enough to filter outside FTS, using the same
    // Unicode case folding as title search rather than SQLite's ASCII lower().
    final folded = caseFold(query.trim());
    // Either the catalog heading or the display name shown on book cards
    // finds an author; the list keeps the heading, whose dates disambiguate.
    final rows = db.select('''SELECT a.id, a.name, d.display_name,
      COUNT(*) AS n FROM authors a
      JOIN book_authors ba ON ba.author_id=a.id
      LEFT JOIN author_details d ON d.author_id=a.id
      ${adult ? '' : 'WHERE ${_notAdult('ba.book_id')}'} GROUP BY a.id
      ORDER BY a.sort_name COLLATE NOCASE, a.id''');
    return List.unmodifiable(
      rows
          .where(
            (r) =>
                caseFold(r['name'] as String).contains(folded) ||
                caseFold(r['display_name'] as String? ?? '').contains(folded),
          )
          .skip(offset)
          .take(limit)
          .map(
            (r) => (
              id: r['id'] as String,
              name: r['name'] as String,
              books: r['n'] as int,
            ),
          ),
    );
  });
}

/// The rows of a kana author index (RFD 23): あ, か, さ, た, な, は, ま, や,
/// ら and わ, then [other] for a reading that starts with no kana.
enum CatalogKanaRow { a, ka, sa, ta, na, ha, ma, ya, ra, wa, other }

/// The row [reading] files under. Katakana, half-width included, file as
/// hiragana, and voiced, semi-voiced and small kana under their plain kana:
/// ゴ and ｺﾞ under か, ぱ under は, ゃ under や, ヴ under あ, ヷ and ん under
/// わ.
CatalogKanaRow catalogKanaRow(String reading) {
  if (reading.isEmpty) return CatalogKanaRow.other;
  // Compatibility decomposition takes the voicing mark off a precomposed
  // kana (ヷ to ワ) and widens a half-width one (ｶ to カ).
  var c = unorm.nfkd(String.fromCharCode(reading.runes.first)).runes.first;
  // Katakana ァ to ヶ sit 0x60 above their hiragana.
  if (c >= 0x30a1 && c <= 0x30f6) c -= 0x60;
  return switch (c) {
    >= 0x3041 && <= 0x304a => CatalogKanaRow.a,
    >= 0x304b && <= 0x3054 || 0x3095 || 0x3096 => CatalogKanaRow.ka,
    >= 0x3055 && <= 0x305e => CatalogKanaRow.sa,
    >= 0x305f && <= 0x3069 => CatalogKanaRow.ta,
    >= 0x306a && <= 0x306e => CatalogKanaRow.na,
    >= 0x306f && <= 0x307d => CatalogKanaRow.ha,
    >= 0x307e && <= 0x3082 => CatalogKanaRow.ma,
    >= 0x3083 && <= 0x3088 => CatalogKanaRow.ya,
    >= 0x3089 && <= 0x308d => CatalogKanaRow.ra,
    >= 0x308e && <= 0x3093 => CatalogKanaRow.wa,
    _ => CatalogKanaRow.other,
  };
}

/// The authors with a kana reading whose reading files under [row], in the
/// catalog's sort order. Only Aozora Bunko gives authors a reading, so this
/// is its author index. With [orthography], an author counts only the books
/// with an edition in it, such as 新字新仮名, and appears only with one.
List<CatalogAuthor> catalogKanaAuthors(
  String path,
  CatalogKanaRow row, {
  String? orthography,
  required int limit,
  required int offset,
  required bool adult,
}) {
  if (!File(path).existsSync()) return const [];
  return _read(path, (db) {
    final rows = db.select(
      '''SELECT a.id, a.name, a.name_reading,
      COUNT(*) AS n FROM authors a
      JOIN book_authors ba ON ba.author_id=a.id
      WHERE a.name_reading <> ''
      ${adult ? '' : 'AND ${_notAdult('ba.book_id')}'}
      ${orthography == null ? '' : '''AND EXISTS (SELECT 1 FROM editions e
        WHERE e.book_id=ba.book_id AND e.variant_label=?)'''}
      GROUP BY a.id ORDER BY a.sort_name COLLATE NOCASE, a.id''',
      [?orthography],
    );
    return List.unmodifiable(
      rows
          .where((r) => catalogKanaRow(r['name_reading'] as String) == row)
          .skip(offset)
          .take(limit)
          .map(
            (r) => (
              id: r['id'] as String,
              name: r['name'] as String,
              books: r['n'] as int,
            ),
          ),
    );
  });
}

/// The orthographies the kana author index can filter by: the Aozora Bunko
/// orthographies that label an edition of a work by an author with a kana
/// reading, in [aozoraOrthographies] order, modern spelling first.
List<String> catalogKanaOrthographies(String path) {
  if (!File(path).existsSync()) return const [];
  return _read(path, (db) {
    final found = {
      for (final r in db.select('''SELECT DISTINCT e.variant_label
            FROM editions e WHERE EXISTS (SELECT 1 FROM book_authors ba
              JOIN authors a ON a.id=ba.author_id
              WHERE ba.book_id=e.book_id AND a.name_reading <> '')'''))
        r['variant_label'] as String,
    };
    return List.unmodifiable(aozoraOrthographies.where(found.contains));
  });
}

CatalogFilters catalogFilters(String path) {
  if (!File(path).existsSync()) return (languages: const [], sources: const []);
  return _read(
    path,
    (db) => (
      languages: List.unmodifiable(
        db
            .select('SELECT DISTINCT language FROM editions ORDER BY language')
            .map((r) => r['language'] as String),
      ),
      sources: List.unmodifiable(
        db
            .select('SELECT id, name FROM sources ORDER BY name')
            .map((r) => (id: r['id'] as String, name: r['name'] as String)),
      ),
    ),
  );
}

/// What says which catalog work a personal book is (RFD 25): the edition
/// its bytes were downloaded from, when they were, and its package's own
/// identifiers.
typedef CatalogIdentity = ({
  CatalogAcquisition? acquisition,
  List<String> identifiers,
});

final _gutenbergIdentifier = RegExp(
  r'^https?://www\.gutenberg\.org/(?:ebooks/)?([1-9][0-9]{0,8})$',
);
const _standardEbooksPrefix = 'https://standardebooks.org/ebooks/';
final _aozoraCard = RegExp(
  r'^https?://www\.aozora\.gr\.jp(/cards/[0-9]+/card[0-9]+\.html)$',
);

/// The catalog work each of [books] is, in order, or null. A book acquired
/// from the catalog is the work its edition is filed under now, or the work
/// it was acquired as while the catalog still lists it. Any other book
/// matches only on an exact identifier in its package: a Gutenberg ebook
/// number, a Standard Ebooks URL or an Aozora Bunko card URL, and only when
/// its identifiers name one work. No title or author is compared.
List<String?> catalogWorks(String path, List<CatalogIdentity> books) {
  if (books.isEmpty) return const [];
  if (!File(path).existsSync()) return List.filled(books.length, null);
  return _read(path, (db) => _works(db, books));
}

/// The catalog work each of [books] is, as [catalogWorks] finds it, with
/// what the catalog says about it. Its genres, audiences and form (RFD 25):
/// genres first, the primary first when the catalog names one, then
/// audiences, then the form, each kind in taxonomy order; null when it has
/// none. Its series (RFD 24), by name, with their positions where the
/// catalog gives them; null when it names none or the catalog has no series
/// table. Null for a book that is no work; null as a whole when no catalog
/// is installed, so nothing is known either way.
List<CatalogWork?>? catalogWorkFacts(String path, List<CatalogIdentity> books) {
  if (!File(path).existsSync()) return null;
  if (books.isEmpty) return const [];
  return _read(path, (db) {
    final values = db.prepare(
      '''SELECT g.id, g.kind, bg.is_primary FROM book_genres bg
      JOIN genres g ON g.id=bg.genre_id
      WHERE bg.book_id=? ORDER BY CASE g.kind WHEN 'genre' THEN 0
        WHEN 'audience' THEN 1 ELSE 2 END, bg.is_primary DESC, g.position, g.id''',
    );
    final series =
        db
            .select(
              "SELECT 1 FROM sqlite_master WHERE type='table' AND name='book_series'",
            )
            .isEmpty
        ? null
        : db.prepare('''SELECT series, position FROM book_series WHERE book_id=?
            ORDER BY series LIMIT ${PublicationMetadata.maxCatalogSeries}''');
    try {
      return [
        for (final work in _works(db, books))
          if (work == null)
            null
          else
            (
              genres: switch (values.select([work])) {
                final rows when rows.isEmpty => null,
                final rows => (
                  bookId: work,
                  ids: List<String>.unmodifiable([
                    for (final row in rows) row['id'] as String,
                  ]),
                  kinds: List<String>.unmodifiable([
                    for (final row in rows) row['kind'] as String,
                  ]),
                  // Only a genre the catalog marks primary is; none is
                  // invented when it marks none.
                  primary: rows
                      .where(
                        (r) => r['kind'] == 'genre' && r['is_primary'] == 1,
                      )
                      .map((r) => r['id'] as String)
                      .firstOrNull,
                ),
              },
              series: switch (series?.select([work])) {
                null => null,
                final rows when rows.isEmpty => null,
                final rows => (
                  bookId: work,
                  series: List<CatalogSeriesEntry>.unmodifiable([
                    for (final row in rows)
                      (
                        name: row['series'] as String,
                        position: row['position'] as int?,
                      ),
                  ]),
                ),
              },
            ),
      ];
    } finally {
      values.close();
      series?.close();
    }
  });
}

List<String?> _works(Database db, List<CatalogIdentity> books) {
  final edition = db.prepare(
    'SELECT book_id FROM editions WHERE source_id=? AND source_edition_id=?',
  );
  final work = db.prepare('SELECT 1 FROM books WHERE id=?');
  // Gutenberg edition IDs are the ebook number, a colon and the variant;
  // a Shōsai profile catalog writes them as `gutenberg:` and that key
  // (RFD 30), which both ranges find through the primary key.
  final gutenberg = db.prepare(
    '''SELECT DISTINCT book_id FROM editions WHERE source_id='gutenberg'
    AND ((source_edition_id >= ?1 || ':' AND source_edition_id < ?1 || ';')
      OR (source_edition_id >= 'gutenberg:' || ?1 || ':'
        AND source_edition_id < 'gutenberg:' || ?1 || ';'))''',
  );
  try {
    // Standard Ebooks and Aozora editions are found by their source URL,
    // which has no index: look every book's URLs up in one pass.
    final urls = <String>{};
    final keys = [
      for (final book in books)
        {for (final raw in book.identifiers) ?_identifierKey(raw.trim())},
    ];
    for (final keyed in keys) {
      for (final (source, key) in keyed) {
        if (source != 'gutenberg') urls.add(key);
      }
    }
    final byUrl = <String, Set<String>>{};
    if (urls.isNotEmpty) {
      for (final row in db.select(
        '''SELECT source_id, source_url, book_id FROM editions
        WHERE source_id IN ('standardebooks', 'aozora')
          AND source_url IN (SELECT value FROM json_each(?))''',
        [jsonEncode(urls.toList())],
      )) {
        (byUrl['${row['source_id']}\n${row['source_url']}'] ??= {}).add(
          row['book_id'] as String,
        );
      }
    }
    return [
      for (final (index, book) in books.indexed)
        _acquiredWork(edition, work, gutenberg, book.acquisition) ??
            switch ({
              for (final (source, key) in keys[index])
                ...source == 'gutenberg'
                    ? gutenberg
                          .select([key])
                          .map((row) => row['book_id'] as String)
                    : byUrl['$source\n$key'] ?? const <String>{},
            }) {
              final works when works.length == 1 => works.single,
              _ => null,
            },
    ];
  } finally {
    edition.close();
    work.close();
    gutenberg.close();
  }
}

String? _acquiredWork(
  PreparedStatement edition,
  PreparedStatement work,
  PreparedStatement gutenberg,
  CatalogAcquisition? acquisition,
) {
  if (acquisition == null) return null;
  // A book acquired from the merged snapshot recorded its legacy key, which
  // a Shōsai profile catalog writes as the source and the encoded key. No
  // legacy key begins with a URI scheme; a key that does is a profile
  // identifier already and is only ever matched exactly.
  for (final key in {
    acquisition.editionId,
    if (!_uriScheme.hasMatch(acquisition.editionId))
      catalogProfileIdentifier(
        '${acquisition.sourceId}:${acquisition.editionId}',
      ),
  }) {
    final filed = edition.select([acquisition.sourceId, key]);
    if (filed.isNotEmpty) return filed.first['book_id'] as String;
  }
  // A Gutenberg variant the catalog dropped is still its ebook number, which
  // the catalog may now file under another work.
  final number = acquisition.sourceId == 'gutenberg'
      ? _gutenbergEdition.firstMatch(acquisition.editionId)?.group(1)
      : null;
  if (number != null) {
    final works = {
      for (final row in gutenberg.select([number])) row['book_id'] as String,
    };
    if (works.length == 1) return works.single;
  }
  return work.select([acquisition.bookId]).isEmpty ? null : acquisition.bookId;
}

final _uriScheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:');

// Only a bare legacy key names an ebook number; a profile identifier such
// as `gutenberg:102:part-a` is opaque and matched exactly.
final _gutenbergEdition = RegExp(r'^([1-9][0-9]{0,8}):');

/// The source an identifier names an edition of, and the key it is found
/// by: a Gutenberg ebook number, or the edition's source URL.
(String, String)? _identifierKey(String identifier) {
  if (_gutenbergIdentifier.firstMatch(identifier) case final match?) {
    return ('gutenberg', match[1]!);
  }
  // Standard Ebooks once wrote its identifier with a `url:` scheme.
  final url = identifier.startsWith('url:')
      ? identifier.substring(4)
      : identifier;
  if (url.startsWith(_standardEbooksPrefix) &&
      url.length > _standardEbooksPrefix.length &&
      !url.contains(RegExp(r'[?#\s]'))) {
    return ('standardebooks', url);
  }
  if (_aozoraCard.firstMatch(identifier) case final match?) {
    return ('aozora', 'https://www.aozora.gr.jp${match[1]}');
  }
  return null;
}

/// Book [id]'s details. An adult book is found either way, as a link to it
/// names it; without [adult], other adult books are left out of
/// `moreByAuthor` and the author's book counts.
CatalogBookDetails? catalogBook(String path, String id, {required bool adult}) {
  if (!File(path).existsSync()) return null;
  return _read(path, (db) {
    final rows = db.select('SELECT id, title FROM books WHERE id=?', [id]);
    if (rows.isEmpty) return null;
    final authors = db.select(
      '''SELECT a.id, a.name, d.display_name, d.birth_year, d.death_year,
      (SELECT COUNT(*) FROM book_authors x WHERE x.author_id=a.id
        ${adult ? '' : 'AND ${_notAdult('x.book_id')}'}) AS n
      FROM book_authors ba JOIN authors a ON a.id=ba.author_id
      LEFT JOIN author_details d ON d.author_id=a.id
      WHERE ba.book_id=? ORDER BY ba.position''',
      [id],
    );
    // A version 2 catalog installed before these details existed lacks their
    // columns and the series table; it reads as having none of them.
    final columns = {
      for (final row in db.select('PRAGMA table_info(book_details)'))
        row['name'] as String,
    };
    final described = db.select(
      'SELECT ${[
        for (final column in ['summary', 'reading_ease', 'description', 'word_count', 'released']) columns.contains(column) ? column : 'NULL AS $column',
        columns.contains('released_by') ? '(SELECT name FROM sources WHERE id=released_by) AS released_by' : 'NULL AS released_by',
      ].join(', ')} FROM book_details WHERE book_id=?',
      [id],
    ).firstOrNull;
    final hasSeries = db
        .select(
          "SELECT 1 FROM sqlite_master WHERE type='table' AND name='book_series'",
        )
        .isNotEmpty;
    // A profile catalog names itself; in the merged snapshot each source
    // is a catalog.
    final profile =
        db
            .select(
              "SELECT 1 FROM sqlite_master WHERE type='table' "
              "AND name='profile_catalog'",
            )
            .isEmpty
        ? null
        : db.select('SELECT id, title FROM profile_catalog').single;
    return (
      book: _book(db, rows.single),
      editions: List<CatalogEdition>.unmodifiable(
        db
            .select(
              '''SELECT e.*, s.name,
        s.website, s.catalog_credit, s.support_url${profile == null ? '' : ', p.direct, p.conversion, p.alternates'}
        FROM editions e JOIN sources s ON s.id=e.source_id${profile == null ? '' : '''
        JOIN profile_editions p ON p.source_id=e.source_id
          AND p.source_edition_id=e.source_edition_id'''}
        WHERE e.book_id=? ORDER BY e.display_order''',
              [id],
            )
            .map(
              (row) => (
                catalogId: (profile?['id'] ?? row['source_id']) as String,
                catalogName: (profile?['title'] ?? row['name']) as String,
                sourceId: row['source_id'] as String,
                editionId: row['source_edition_id'] as String,
                sourceName: row['name'] as String,
                sourceWebsite: row['website'] as String,
                catalogCredit: row['catalog_credit'] as String?,
                supportUrl: row['support_url'] as String?,
                variant: row['variant_label'] as String,
                language: row['language'] as String,
                sourceUrl: row['source_url'] as String,
                rights: row['rights_line'] as String,
                acquisitionUrl: row['acquisition_url'] as String,
                format: row['acquisition_format'] as String,
                sizeBytes: row['size_bytes'] as int?,
                coverUrl: row['cover_url'] as String?,
                rules: profile == null
                    ? null
                    : (
                        direct: row['direct'] == 1,
                        conversion: row['conversion'] as String?,
                        otherAddresses: List<Uri>.unmodifiable([
                          for (final url
                              in jsonDecode(row['alternates'] as String)
                                  as List)
                            Uri.parse(url as String),
                        ]),
                      ),
              ),
            ),
      ),
      subjects: List<String>.unmodifiable(
        db
            .select(
              '''SELECT s.label FROM subjects s
        JOIN book_subjects bs ON bs.subject_id=s.id WHERE bs.book_id=? ORDER BY s.label''',
              [id],
            )
            .map((row) => row['label'] as String),
      ),
      authors: List<CatalogBookAuthor>.unmodifiable(
        authors.map(
          (row) => (
            id: row['id'] as String,
            name: (row['display_name'] ?? row['name']) as String,
            birthYear: row['birth_year'] as int?,
            deathYear: row['death_year'] as int?,
            books: row['n'] as int,
          ),
        ),
      ),
      summary: described?['summary'] as String?,
      readingEase: described?['reading_ease'] as int?,
      description: described?['description'] as String?,
      wordCount: described?['word_count'] as int?,
      released: described?['released'] as String?,
      releasedBy: described?['released_by'] as String?,
      series: !hasSeries
          ? const []
          : List.unmodifiable(
              db
                  .select(
                    'SELECT series, position FROM book_series WHERE book_id=? ORDER BY series',
                    [id],
                  )
                  .map(
                    (row) => (
                      name: row['series'] as String,
                      position: row['position'] as int?,
                    ),
                  ),
            ),
      genres: List<CatalogGenre>.unmodifiable(
        db
            .select(
              '''SELECT g.id, g.kind, g.label_en, g.label_ja, bg.is_primary
              FROM book_genres bg JOIN genres g ON g.id=bg.genre_id
              WHERE bg.book_id=? ORDER BY bg.is_primary DESC, g.position''',
              [id],
            )
            .map(
              (row) => (
                id: row['id'] as String,
                kind: row['kind'] as String,
                labelEn: row['label_en'] as String,
                labelJa: row['label_ja'] as String,
                primary: row['is_primary'] == 1,
              ),
            ),
      ),
      moreByAuthor: authors.isEmpty
          ? const []
          : List<CatalogBook>.unmodifiable(
              db
                  .select(
                    '''SELECT b.id, b.title FROM book_authors ba
              JOIN books b ON b.id=ba.book_id
              WHERE ba.author_id=? AND ba.book_id<>?
              ${adult ? '' : 'AND ${_notAdult('b.id')}'}
              ORDER BY b.title COLLATE NOCASE, b.id LIMIT ?''',
                    [authors.first['id'], id, catalogMoreByAuthorLimit],
                  )
                  .map((row) => _book(db, row)),
            ),
    );
  });
}
