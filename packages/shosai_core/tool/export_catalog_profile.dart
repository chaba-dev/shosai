import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';

/// Exports a catalog database as one catalog in the Shōsai catalog profile
/// (RFD 30), for the round trip that shows the profile holds every field:
///
///     dart run tool/export_catalog_profile.dart <catalog.sqlite3> <output> <address>
///
/// Writes `descriptor.json` and `revisions/<revision>/` under [output], with
/// publications split into files under 16 MiB.
void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln(
      'Usage: dart run tool/export_catalog_profile.dart '
      '<catalog.sqlite3> <new-output-directory> <catalog-address>',
    );
    exitCode = 64;
    return;
  }
  exportCatalogProfile(args[0], args[1], Uri.parse(args[2]));
}

const _partBytes = 16 * 1024 * 1024;

/// The profile identifier of a key from the catalog database: its prefix,
/// then the rest percent-encoded as UTF-8 wherever RFC 3986 does not allow
/// the character in a path, `%` included. The profile's validator,
/// `identifier_for`, writes the same identifiers.
String catalogProfileIdentifier(String key) {
  final colon = key.indexOf(':');
  if (colon < 1) throw FormatException('A catalog key needs a prefix: $key');
  final out = StringBuffer(key.substring(0, colon + 1));
  for (final byte in utf8.encode(key.substring(colon + 1))) {
    final char = String.fromCharCode(byte);
    if (byte < 0x80 && _safe.hasMatch(char)) {
      out.write(char);
    } else {
      out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return out.toString();
}

final _safe = RegExp(r"[A-Za-z0-9\-._~!$&'()*+,;=:@/]");

typedef _Field = CatalogProfileField;

void exportCatalogProfile(String database, String output, Uri address) {
  if (Directory(output).existsSync()) {
    throw FileSystemException('Output already exists', output);
  }
  final db = sqlite3.open(database, mode: OpenMode.readOnly);
  try {
    Iterable<Row> rows(String sql) => db.select(sql);
    Map<String, List<Row>> byBook(String sql) {
      final grouped = <String, List<Row>>{};
      for (final row in rows(sql)) {
        (grouped[row['book_id'] as String] ??= []).add(row);
      }
      return grouped;
    }

    final vocabulary = {
      'sources': [
        for (final row in rows('SELECT * FROM sources ORDER BY id'))
          {
            'id': row['id'],
            'name': row['name'],
            'website': row['website'],
            'credit': ?row['catalog_credit'],
            'support': ?row['support_url'],
          },
      ],
      'categories': [
        for (final row in rows('SELECT * FROM categories ORDER BY id'))
          {'id': row['id'], 'label': row['label']},
      ],
      'genres': [
        for (final row in rows('SELECT * FROM genres ORDER BY id'))
          {
            'id': row['id'],
            'kind': row['kind'],
            'label': {'en': row['label_en'], 'ja': row['label_ja']},
            'position': row['position'],
          },
      ],
    };

    final authors = {
      for (final row in rows('''SELECT a.*, d.display_name, d.birth_year,
          d.death_year, d.author_id IS NOT NULL AS detailed FROM authors a
          LEFT JOIN author_details d ON d.author_id=a.id'''))
        row['id'] as String: {
          'name': row['name'],
          'sortAs': row['sort_name'],
          'identifier': catalogProfileIdentifier(row['id'] as String),
          _Field.reading: ?row['name_reading'],
          if (row['detailed'] == 1) ...{
            _Field.readingOrderName: row['display_name'],
            _Field.birthYear: ?row['birth_year'],
            _Field.deathYear: ?row['death_year'],
          },
        },
    };
    final bookAuthors = byBook(
      'SELECT * FROM book_authors ORDER BY book_id, position',
    );
    final subjects = byBook('''SELECT bs.book_id, s.id, s.label
        FROM book_subjects bs JOIN subjects s ON s.id=bs.subject_id
        ORDER BY bs.book_id, s.id''');
    final categories = byBook(
      'SELECT * FROM book_categories ORDER BY book_id, category_id',
    );
    final genres = byBook('''SELECT bg.*, g.kind FROM book_genres bg
        JOIN genres g ON g.id=bg.genre_id ORDER BY bg.book_id, g.position''');
    final details = {
      for (final row in rows('SELECT * FROM book_details'))
        row['book_id'] as String: row,
    };
    final series = byBook('SELECT * FROM book_series ORDER BY book_id, series');
    final editions = byBook(
      'SELECT * FROM editions ORDER BY book_id, display_order',
    );

    final publications = <String>[];
    for (final book in rows('SELECT * FROM books ORDER BY id')) {
      final id = book['id'] as String;
      final title = book['title'] as String;
      final detail = details[id];
      final kinds = genres[id] ?? const [];
      List<Object?> ofKind(String kind) => [
        for (final row in kinds)
          if (row['kind'] == kind) row['genre_id'],
      ];
      final primary = kinds.where((row) => row['is_primary'] == 1);
      final languages = {
        for (final row in editions[id]!)
          ...(row['language'] as String).split('; '),
      }.toList();
      final language = languages.join('; ');
      publications.add(
        jsonEncode({
          'metadata': {
            'identifier': catalogProfileIdentifier(id),
            'title': title,
            'author': [
              for (final row in bookAuthors[id] ?? const <Row>[])
                authors[row['author_id']],
            ],
            'language': languages,
            'description': ?detail?['description'],
            'subject': [
              for (final row in subjects[id] ?? const <Row>[])
                {'name': row['label'], 'code': row['id']},
            ],
            if (series[id] case final list?)
              'belongsTo': {
                'series': [
                  for (final row in list)
                    {'name': row['series'], 'position': ?row['position']},
                ],
              },
            _Field.genre: ofKind('genre'),
            if (primary.isNotEmpty)
              _Field.primaryGenre: primary.single['genre_id'],
            _Field.audience: ofKind('audience'),
            if (ofKind('form') case [final form]) _Field.form: form,
            _Field.category: [
              for (final row in categories[id] ?? const <Row>[])
                row['category_id'],
            ],
            _Field.readingEase: ?detail?['reading_ease'],
            _Field.wordCount: ?detail?['word_count'],
            _Field.summary: ?detail?['summary'],
            _Field.released: ?detail?['released'],
            _Field.releasedBy: ?detail?['released_by'],
          }..removeWhere((_, value) => value is List && value.isEmpty),
          'links': [
            for (final row in editions[id]!) _edition(row, title, language),
          ],
        }),
      );
    }

    Directory('$output/revisions').createSync(recursive: true);
    final revision = Directory('$output/pending')..createSync();
    final files = <Map<String, Object>>[];
    void write(String href, String rel, List<int> bytes) {
      if (bytes.length > maxCatalogDocumentBytes) {
        throw StateError('$href is ${bytes.length} bytes');
      }
      File('${revision.path}/$href')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      files.add({
        'href': href,
        'rel': rel,
        'sizeBytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      });
    }

    write(
      'vocabulary.json',
      _Field.vocabulary,
      utf8.encode('${jsonEncode(vocabulary)}\n'),
    );
    var part = <String>[];
    var size = 0;
    void flush() {
      if (part.isEmpty) return;
      write(
        'publications/${files.length - 1}.json',
        _Field.publications,
        utf8.encode('{"publications":[\n${part.join(',\n')}\n]}\n'),
      );
      part = [];
      size = 0;
    }

    for (final publication in publications) {
      final bytes = utf8.encode(publication).length + 2;
      if (size + bytes > _partBytes) flush();
      part.add(publication);
      size += bytes;
    }
    flush();
    final name = sha256
        .convert(utf8.encode(files.map((f) => f['sha256']).join()))
        .toString()
        .substring(0, 12);
    File('${revision.path}/manifest.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({'conformsTo': catalogProfile, 'revision': name, 'files': files})}\n',
    );
    revision.renameSync('$output/revisions/$name');
    File('$output/descriptor.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({
        'metadata': {'title': 'Shōsai catalog', 'conformsTo': catalogProfile},
        'links': [
          {'rel': 'self', 'href': address.toString(), 'type': 'application/json'},
          {'rel': _Field.manifest, 'href': 'revisions/$name/manifest.json', 'type': 'application/json'},
        ],
      })}\n',
    );
  } finally {
    db.close();
  }
}

Map<String, Object?> _edition(Row row, String title, String language) {
  final source = row['source_id'] as String;
  final xhtml = row['acquisition_format'] == 'xhtml';
  return {
    'rel': 'http://opds-spec.org/acquisition/open-access',
    'href': row['acquisition_url'],
    'type': switch (row['acquisition_format']) {
      'epub' => 'application/epub+zip',
      'xhtml' => 'application/xhtml+xml',
      final other => throw FormatException('Unknown format: $other'),
    },
    'title': row['variant_label'],
    'size': ?row['size_bytes'],
    if (row['language'] != language)
      'language': (row['language'] as String).split('; '),
    'properties': {
      _Field.identifier: catalogProfileIdentifier(
        '$source:${row['source_edition_id']}',
      ),
      if (row['title'] != title) _Field.title: row['title'],
      _Field.cover: ?row['cover_url'],
      if ((row['rights_line'] as String).trim().isNotEmpty)
        _Field.rights: row['rights_line'],
      _Field.source: source,
      _Field.sourcePage: row['source_url'],
      if (xhtml) _Field.conversion: aozoraXhtmlConversion,
      if (_gutenbergMirror(source, row['acquisition_url'] as String)
          case final mirror?)
        _Field.alternate: [mirror],
    },
  };
}

/// The static mirror that serves the same bytes as a Project Gutenberg
/// EPUB, by the source's documented mapping, which the application's
/// legacy adapter also follows for the merged snapshot:
/// https://github.com/gutenbergtools/libgutenberg/blob/master/pg_archive_urls.py
String? _gutenbergMirror(String source, String acquisition) {
  if (source != 'gutenberg') return null;
  final match = RegExp(
    r'^https://www\.gutenberg\.org/ebooks/([0-9]+)\.(epub\.noimages|epub\.images|epub3\.images)$',
  ).firstMatch(acquisition);
  if (match == null) return null;
  final suffix = switch (match.group(2)) {
    'epub.noimages' => '',
    'epub.images' => '-images',
    _ => '-images-3',
  };
  final number = match.group(1);
  return 'https://gutenberg.pglaf.org/cache/epub/$number/pg$number$suffix.epub';
}
