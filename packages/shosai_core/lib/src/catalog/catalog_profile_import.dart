/// Worker-isolate import of a Shōsai catalog profile snapshot (RFD 30) into
/// the catalog database. No library database is opened here.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../catalog.dart';
import 'catalog_database.dart' show finishCatalogImport;

typedef _Field = CatalogProfileField;

/// The tables a profile catalog adds to [catalogSchema]: the catalog's own
/// ID, title and a SHA-256 of the address its manifest came from, which
/// tells a moved manifest without keeping an address that may carry a key, and for each edition
/// whether its link hands over the file, the conversion it needs and the
/// other addresses that serve its bytes, as a JSON list in order. A merged
/// snapshot has neither table.
const catalogProfileSchema = '''
CREATE TABLE profile_catalog (
  id TEXT NOT NULL CHECK (length(id) BETWEEN 1 AND 64),
  title TEXT NOT NULL CHECK (length(trim(title)) > 0),
  manifest_fingerprint TEXT NOT NULL CHECK (length(manifest_fingerprint) = 64)
) STRICT;
CREATE TABLE profile_editions (
  source_id TEXT NOT NULL,
  source_edition_id TEXT NOT NULL,
  direct INTEGER NOT NULL CHECK (direct IN (0, 1)),
  conversion TEXT,
  alternates TEXT NOT NULL CHECK (json_type(alternates) = 'array'),
  PRIMARY KEY (source_id, source_edition_id),
  FOREIGN KEY (source_id, source_edition_id)
    REFERENCES editions(source_id, source_edition_id)
) STRICT;
''';

/// The ID of the profile catalog whose descriptor is at [address]: short,
/// stable for the address, and holding nothing the address says, such as a
/// key in it.
String catalogProfileId(Uri address) =>
    'catalog-${sha256.convert(utf8.encode(address.toString())).toString().substring(0, 32)}';

/// Builds `catalog.sqlite3` in [stage] from the profile snapshot that
/// [stage] holds under `files/`, each file at its manifest path, so that no
/// path a manifest names can be the database. [manifest] is the
/// address the manifest came from, after any redirect, and [fileUrls] the
/// address each file came from, against which the addresses in it
/// resolve; a file missing there resolves against [manifest]. [title] names the catalog and [address] is
/// where its descriptor is. The catalog's ID and the manifest's fingerprint
/// hold nothing of either address, so neither stores a key one carries;
/// addresses the publications give are stored as they resolve, and a
/// catalog whose links carry a credential needs the sign-in handling of a
/// catalog added by address (RFD 30, section 5). An
/// edition that names no source is credited to the catalog itself.
///
/// Every file is checked against the manifest before any is parsed, each
/// is at most 24 MiB, and fields the profile does not define are skipped.
/// A publication or edition without an identifier fails the import. Keys
/// are stored as the catalog writes its identifiers, never decoded: an
/// edition's `source_edition_id` is its whole profile identifier. What the
/// merged snapshot's columns cannot say, each edition's conversion, other
/// addresses and whether it downloads directly, and the catalog's own name
/// and ID, go in [catalogProfileSchema]'s tables.
void importCatalogProfile(
  String stage,
  String manifestText,
  Uri manifest, {
  required String title,
  required Uri address,
  Map<String, Uri> fileUrls = const {},
}) {
  final parsed = CatalogProfileManifest.parse(manifestText);
  for (final file in parsed.files) {
    final handle = File('$stage/files/${file.href}');
    if (handle.lengthSync() != file.sizeBytes) {
      throw FormatException('Catalog size mismatch: ${file.href}');
    }
    final bytes = handle.readAsBytesSync();
    if (sha256.convert(bytes).toString() != file.sha256) {
      throw FormatException('Catalog checksum mismatch: ${file.href}');
    }
  }
  final db = sqlite3.open('$stage/catalog.sqlite3');
  try {
    db.execute(catalogSchema);
    db.execute(catalogProfileSchema);
    db.execute('BEGIN');
    final id = catalogProfileId(address);
    db.execute('INSERT INTO profile_catalog VALUES (?, ?, ?)', [
      id,
      _text(title),
      _fingerprint(manifest),
    ]);
    final rows = _Rows(
      db,
      id,
      title,
      Uri(
        scheme: address.scheme,
        host: address.host,
        port: address.port,
        path: '/',
      ).toString(),
    );
    try {
      // The vocabulary first, since publications name its values.
      for (final file in [
        ...parsed.files.where((file) => file.rel == _Field.vocabulary),
        ...parsed.files.where((file) => file.rel != _Field.vocabulary),
      ]) {
        // Dart's JSON parser keeps its own stack, so deep nesting cannot
        // exhaust the thread's; each file is already bounded by its size.
        final json = jsonDecode(
          utf8.decode(File('$stage/files/${file.href}').readAsBytesSync()),
        );
        if (json is! Map) throw const FormatException('Expected an object');
        if (file.rel == _Field.vocabulary) {
          rows.vocabulary(json);
        } else {
          final publications = json['publications'];
          if (publications is! List || publications.isEmpty) {
            throw const FormatException('Expected publications');
          }
          final base = fileUrls[file.href] ?? manifest.resolve(file.href);
          for (final publication in publications) {
            rows.publication(publication, base, manifest, parsed.images);
          }
        }
      }
      rows.close();
    } on SqliteException catch (error) {
      throw FormatException('Invalid catalog rows: ${error.message}');
    }
    finishCatalogImport(db, manifestText, null);
  } finally {
    db.close();
  }
}

/// The inserts of one import, with the values publications share.
final class _Rows {
  _Rows(this.db, this.catalogSource, this.catalogName, this.catalogWebsite);

  final Database db;
  final String catalogSource;
  final String catalogName;
  final String catalogWebsite;
  final _sources = <String>{};
  final _authors = <String, List<Object?>>{};
  final _details = <String, List<Object?>>{};
  final _subjects = <String, String>{};
  final _editions = <String>{};
  final _statements = <String, PreparedStatement>{};

  void _insert(String table, List<Object?> values) =>
      (_statements[table] ??= db.prepare(
        'INSERT INTO $table VALUES '
        '(${List.filled(values.length, '?').join(',')})',
      )).execute(values);

  void close() {
    for (final statement in _statements.values) {
      statement.close();
    }
  }

  void vocabulary(Map json) {
    for (final source in _list(json['sources'])) {
      final id = _id(source['id']);
      _sources.add(id);
      _insert('sources', [
        id,
        _text(source['name']),
        _text(source['website']),
        _optionalText(source['credit']),
        _optionalText(source['support']),
      ]);
    }
    for (final category in _list(json['categories'])) {
      final label = category['label'];
      if (label is! String) throw const FormatException('Invalid category');
      _insert('categories', [_id(category['id']), label]);
    }
    for (final genre in _list(json['genres'])) {
      final label = genre['label'];
      final position = genre['position'];
      if (label is! Map || position is! int) {
        throw const FormatException('Invalid genre');
      }
      _insert('genres', [
        _id(genre['id']),
        genre['kind'],
        _text(label['en']),
        _text(label['ja']),
        position,
      ]);
    }
  }

  void publication(
    Object? item,
    Uri base,
    Uri manifest,
    Map<String, ({int sizeBytes, String sha256})> images,
  ) {
    if (item is! Map || item['metadata'] is! Map || item['links'] is! List) {
      throw const FormatException('Invalid publication');
    }
    final metadata = item['metadata'] as Map;
    final work = _identifier(metadata['identifier']);
    final title = _localized(metadata['title']);
    _insert('books', [work, title]);

    final authors = metadata['author'];
    for (final (position, author) in [
      for (final author in authors is List ? authors : [?authors]) author,
    ].indexed) {
      _insert('book_authors', [work, _author(author), position]);
    }
    for (final subject in _items(metadata['subject'])) {
      final String id, label;
      if (subject is String) {
        id = label = _text(subject);
      } else if (subject is Map) {
        label = _localized(subject['name']);
        id = subject['code'] is String ? _id(subject['code']) : label;
      } else {
        throw const FormatException('Invalid subject');
      }
      if (_subjects[id] case final known? when known != label) {
        throw FormatException('Conflicting subject: $id');
      }
      if (!_subjects.containsKey(id)) {
        _subjects[id] = label;
        _insert('subjects', [id, label]);
      }
      _insert('book_subjects', [work, id]);
    }
    for (final category in _ids(metadata[_Field.category])) {
      _insert('book_categories', [work, category]);
    }
    final primary = metadata[_Field.primaryGenre];
    final genres = {
      ..._ids(metadata[_Field.genre]),
      if (primary != null) _id(primary),
      ..._ids(metadata[_Field.audience]),
      if (metadata[_Field.form] case final form?) _id(form),
    };
    for (final genre in genres) {
      _insert('book_genres', [work, genre, genre == primary ? 1 : 0]);
    }
    final details = [
      _optionalText(metadata[_Field.summary]),
      _optionalInt(metadata[_Field.readingEase]),
      _optionalText(metadata['description']),
      _optionalInt(metadata[_Field.wordCount]),
      _optionalText(metadata[_Field.released]),
      _optionalText(metadata[_Field.releasedBy]),
    ];
    if (details.any((value) => value != null)) {
      _insert('book_details', [work, ...details]);
    }
    if (metadata['belongsTo'] case {'series': final Object series}) {
      for (final item in series is List ? series : [series]) {
        final (String name, Object? position) = switch (item) {
          final String name => (_text(name), null),
          final Map series => (_localized(series['name']), series['position']),
          _ => throw const FormatException('Invalid series'),
        };
        if (position != null && position is! int) {
          throw const FormatException('Invalid series position');
        }
        _insert('book_series', [work, name, position]);
      }
    }

    var order = 0;
    for (final link in item['links'] as List) {
      if (link is! Map || !_isAcquisition(link['rel'])) continue;
      final properties = link['properties'];
      final href = link['href'];
      final type = link['type'];
      if (properties is! Map || href is! String || type is! String) {
        throw const FormatException('Invalid edition');
      }
      final edition = _identifier(properties[_Field.identifier]);
      if (!_editions.add(edition)) {
        throw FormatException('Edition listed twice: $edition');
      }
      final source = switch (properties[_Field.source]) {
        null => _catalogSource(),
        final Object id => _id(id),
      };
      final acquisition = base.resolve(href).toString();
      final conversion = switch (properties[_Field.conversion]) {
        null => null,
        final Object value => _text(value),
      };
      final alternates = switch (properties[_Field.alternate]) {
        null => const <String>[],
        final List urls when urls.isNotEmpty => [
          for (final url in urls) _web(url),
        ],
        _ => throw const FormatException('Invalid other addresses'),
      };
      _insert('editions', [
        source,
        edition,
        work,
        _optionalText(properties[_Field.title]) ?? title,
        _optionalText(link['title']) ?? type,
        order++,
        _language(link['language'] ?? metadata['language']),
        _optionalText(properties[_Field.sourcePage]) ?? acquisition,
        _optionalText(properties[_Field.rights]) ?? '',
        acquisition,
        _format(type, conversion),
        _optionalInt(link['size']),
        _cover(properties[_Field.cover], manifest, images),
      ]);
      _insert('profile_editions', [
        source,
        edition,
        _isDirect(link['rel']) ? 1 : 0,
        conversion,
        jsonEncode(alternates),
      ]);
    }
    if (order == 0) throw FormatException('No edition: $work');
  }

  /// The source of an edition that names none: the catalog itself.
  String _catalogSource() {
    if (_sources.add(catalogSource)) {
      _insert('sources', [
        catalogSource,
        catalogName,
        catalogWebsite,
        null,
        null,
      ]);
    }
    return catalogSource;
  }

  String _author(Object? author) {
    final String id, name;
    final List<Object?> row;
    switch (author) {
      case final String text:
        name = _text(text);
        id = 'name:$name';
        row = [name, name, null];
      case final Map object:
        name = _localized(object['name']);
        id = object['identifier'] == null
            ? 'name:$name'
            : _identifier(object['identifier']);
        row = [
          name,
          object['sortAs'] == null ? name : _localized(object['sortAs']),
          _optionalText(object[_Field.reading]),
        ];
        final details = [
          _optionalText(object[_Field.readingOrderName]),
          _optionalInt(object[_Field.birthYear]),
          _optionalInt(object[_Field.deathYear]),
        ];
        if (details.any((value) => value != null)) {
          details[0] ??= name;
          if (_merge(_authors, id, row)) _insert('authors', [id, ...row]);
          if (_merge(_details, id, details)) {
            _insert('author_details', [id, ...details]);
          }
          return id;
        }
      default:
        throw const FormatException('Invalid author');
    }
    if (_merge(_authors, id, row)) _insert('authors', [id, ...row]);
    return id;
  }

  /// Keeps one row for an author named by several publications, which must
  /// agree on it; true when [row] is the first.
  static bool _merge(
    Map<String, List<Object?>> rows,
    String id,
    List<Object?> row,
  ) {
    if (rows[id] case final known?) {
      for (var i = 0; i < row.length; i++) {
        if (known[i] != row[i]) {
          throw FormatException('Conflicting author: $id');
        }
      }
      return false;
    }
    rows[id] = row;
    return true;
  }
}

const _acquisitions = {
  'acquisition',
  'borrow',
  'buy',
  'preview',
  'subscribe',
  'http://opds-spec.org/acquisition',
  'http://opds-spec.org/acquisition/buy',
  'http://opds-spec.org/acquisition/open-access',
  'http://opds-spec.org/acquisition/borrow',
  'http://opds-spec.org/acquisition/sample',
  'http://opds-spec.org/acquisition/subscribe',
};

bool _isAcquisition(Object? rel) =>
    _acquisitions.contains(rel) ||
    (rel is List && rel.any(_acquisitions.contains));

/// The relations that hand over the file itself, as opposed to buying,
/// borrowing, sampling or subscribing.
const _direct = {
  'acquisition',
  'http://opds-spec.org/acquisition',
  'http://opds-spec.org/acquisition/open-access',
};

bool _isDirect(Object? rel) =>
    _direct.contains(rel) || (rel is List && rel.any(_direct.contains));

/// The format the catalog database records: a format the library reads by
/// its media type, `xhtml` for a page that needs the conversion Shōsai
/// knows, or else the media type itself, which the application lists as a
/// format it cannot read.
String _format(String type, String? conversion) => switch ((
  type.split(';').first.trim().toLowerCase(),
  conversion,
)) {
  ('application/epub+zip', null) => 'epub',
  ('application/pdf', null) => 'pdf',
  ('application/vnd.comicbook+zip' || 'application/x-cbz', null) => 'cbz',
  ('application/vnd.comicbook-rar' || 'application/x-cbr', null) => 'cbr',
  ('application/xhtml+xml' || 'text/html', aozoraXhtmlConversion) => 'xhtml',
  _ => type,
};

/// An absolute HTTP(S) address.
String _web(Object? value) {
  final text = _text(value);
  final uri = Uri.tryParse(text);
  if (uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty) {
    return text;
  }
  throw FormatException('Not a web address: $text');
}

/// An absolute HTTP(S) cover stays as published; a relative one must be an
/// image the manifest lists, and resolves against the manifest.
String? _cover(
  Object? cover,
  Uri manifest,
  Map<String, ({int sizeBytes, String sha256})> images,
) {
  if (cover == null) return null;
  final text = _text(cover);
  final uri = Uri.tryParse(text);
  if (uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty) {
    return text;
  }
  if (images.containsKey(text)) return manifest.resolve(text).toString();
  throw FormatException('Catalog cover is not in the manifest: $text');
}

/// One language, or several joined as today's catalog records them.
String _language(Object? value) => switch (value) {
  null => 'und',
  final String tag => _text(tag),
  final List tags when tags.isNotEmpty => tags.map(_text).join('; '),
  _ => throw const FormatException('Invalid language'),
};

List<Map> _list(Object? value) => switch (value) {
  null => const [],
  final List items when items.every((item) => item is Map) => items.cast(),
  _ => throw const FormatException('Expected a list of objects'),
};

List<Object?> _items(Object? value) => switch (value) {
  null => const [],
  final List items => items,
  final Object item => [item],
};

Iterable<String> _ids(Object? value) => switch (value) {
  null => const [],
  final List ids => ids.map(_id),
  _ => throw const FormatException('Expected a list of IDs'),
};

String _identifier(Object? value) {
  if (value is String &&
      value.isNotEmpty &&
      !value.contains(RegExp(r'\s')) &&
      Uri.tryParse(value)?.hasScheme == true) {
    return value;
  }
  throw FormatException('Invalid identifier: $value');
}

String _id(Object? value) => value is String && value.isNotEmpty
    ? value
    : throw const FormatException('Invalid ID');

String _text(Object? value) => value is String && value.trim().isNotEmpty
    ? value
    : throw const FormatException('Invalid text');

String? _optionalText(Object? value) => value == null ? null : _text(value);

int? _optionalInt(Object? value) => switch (value) {
  null => null,
  final int number => number,
  _ => throw const FormatException('Invalid number'),
};

/// A title or name as a string, or the first of a map of languages.
String _localized(Object? value) => switch (value) {
  final String text => _text(text),
  final Map languages when languages.isNotEmpty => _text(
    languages.values.first,
  ),
  _ => throw const FormatException('Invalid title'),
};

/// Whether the catalog at [path] was built by this version from
/// [candidate], fetched from [manifest] for the catalog at [address] titled
/// [title], so an update has nothing to fetch.
bool catalogProfileMatches(
  String path,
  CatalogProfileManifest candidate, {
  required Uri manifest,
  required Uri address,
  required String title,
}) {
  if (!File(path).existsSync()) return false;
  try {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      if (db.userVersion != catalogDatabaseVersion ||
          db
              .select('PRAGMA integrity_check')
              .any((row) => row.values.single != 'ok')) {
        return false;
      }
      if (db
          .select(
            "SELECT 1 FROM sqlite_master WHERE type='table' "
            "AND name='profile_catalog'",
          )
          .isEmpty) {
        return false;
      }
      final catalog = db.select('SELECT * FROM profile_catalog');
      final rows = db.select('SELECT manifest FROM catalog_metadata');
      return catalog.length == 1 &&
          catalog.single['id'] == catalogProfileId(address) &&
          catalog.single['title'] == title &&
          catalog.single['manifest_fingerprint'] == _fingerprint(manifest) &&
          rows.length == 1 &&
          rows.single['manifest'] is String &&
          CatalogProfileManifest.parse(
            rows.single['manifest'] as String,
          ).sameAs(candidate);
    } finally {
      db.close();
    }
  } on SqliteException {
    return false;
  } on FormatException {
    return false;
  }
}

String _fingerprint(Uri manifest) =>
    sha256.convert(utf8.encode(manifest.toString())).toString();
