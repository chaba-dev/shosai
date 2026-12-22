import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';

/// Exports a catalog database as one catalog in the Shōsai catalog profile
/// (RFD 30):
///
///     dart run tool/export_catalog_profile.dart <catalog.sqlite3> <output> <address>
///         [--source ID --title TITLE [--before DB] [--also-in SOURCE=ADDRESS]...]
///
/// Writes `descriptor.json` and `revisions/<revision>/` under [output], with
/// publications split into files under 16 MiB. Without `--source` it exports
/// every source as one catalog, for the round trip that shows the profile
/// holds every field. With it, it exports that source's catalog: see
/// [exportCatalogProfile].
void main(List<String> args) {
  final [database, output, address, ...rest] = args.length >= 3
      ? args
      : _usage();
  String? source, title, before, thumbnails;
  final alsoIn = <String, Uri>{};
  for (var i = 0; i < rest.length; i += 2) {
    if (i + 1 >= rest.length) _usage();
    final value = rest[i + 1];
    switch (rest[i]) {
      case '--source':
        source = value;
      case '--title':
        title = value;
      case '--before':
        before = value;
      case '--thumbnails':
        thumbnails = value;
      case '--also-in' when value.contains('='):
        final at = value.indexOf('=');
        alsoIn[value.substring(0, at)] = Uri.parse(value.substring(at + 1));
      default:
        _usage();
    }
  }
  if ((source == null) != (title == null) ||
      source == null && (before != null || alsoIn.isNotEmpty)) {
    _usage();
  }
  exportCatalogProfile(
    database,
    output,
    Uri.parse(address),
    source: source,
    title: title ?? 'Shōsai catalog',
    before: before,
    alsoIn: alsoIn,
    thumbnails: thumbnails,
  );
}

Never _usage() {
  stderr.writeln(
    'Usage: dart run tool/export_catalog_profile.dart '
    '<catalog.sqlite3> <new-output-directory> <catalog-address> '
    '[--thumbnails DIR] '
    '[--source ID --title TITLE [--before DB] [--also-in SOURCE=ADDRESS]...]',
  );
  exit(64);
}

const _partBytes = 16 * 1024 * 1024;

typedef _Field = CatalogProfileField;

final _thumbnailPath = RegExp(r'^thumbnails/[0-9a-f]{40}\.jpg$');

/// Exports [database] to [output] as the catalog at [address].
///
/// With [source], the catalog holds only the works with an edition from that
/// source, each with only that source's editions, and its vocabulary names
/// only that source and the categories its works name. A work this source started that another source's
/// import joined takes its title, details, subjects, categories and series
/// from [before], the database as it was before that import, and the
/// export fails when [before] lacks it; every other work keeps the merged
/// database's. An unknown [source] or [alsoIn] source fails the export. Each edition of such a work from a source in
/// [alsoIn] becomes a pointer to that source's catalog.
///
/// An exported edition whose cover is a relative `thumbnails/<sha1>.jpg`
/// path takes that file from [thumbnails] into the revision, listed in the
/// manifest's images; without the file the export fails.
void exportCatalogProfile(
  String database,
  String output,
  Uri address, {
  String? source,
  String title = 'Shōsai catalog',
  String? before,
  Map<String, Uri> alsoIn = const {},
  String? thumbnails,
}) {
  if (Directory(output).existsSync()) {
    throw FileSystemException('Output already exists', output);
  }
  // Built beside [output] and renamed into place, so a failed export leaves
  // nothing behind and can be retried.
  // Everything opened or created is released in one place, so a database
  // that cannot be opened leaves no staging directory or open handle.
  Database? opened, openedBefore;
  Directory? stage;
  try {
    final db = opened = sqlite3.open(database, mode: OpenMode.readOnly);
    final earlier = openedBefore = before == null
        ? null
        : sqlite3.open(before, mode: OpenMode.readOnly);
    final parent = Directory(output).parent..createSync(recursive: true);
    final staging = stage = parent.createTempSync('.export-catalog-profile-');
    Iterable<Row> rows(String sql) => db.select(sql);
    Map<String, List<Row>> byBookIn(Database db, String sql) {
      final grouped = <String, List<Row>>{};
      for (final row in db.select(sql)) {
        (grouped[row['book_id'] as String] ??= []).add(row);
      }
      return grouped;
    }

    Map<String, List<Row>> byBook(String sql) => byBookIn(db, sql);

    final known = {
      for (final row in rows('SELECT id FROM sources')) row['id'] as String,
    };
    for (final id in [?source, ...alsoIn.keys]) {
      if (!known.contains(id)) throw ArgumentError('Unknown source: $id');
    }
    if (alsoIn.containsKey(source)) {
      throw ArgumentError('A catalog cannot point to itself: $source');
    }
    final vocabulary = {
      'sources': [
        for (final row in rows('SELECT * FROM sources ORDER BY id'))
          if (source == null || row['id'] == source)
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
    const subjectsSql = '''SELECT bs.book_id, s.id, s.label
        FROM book_subjects bs JOIN subjects s ON s.id=bs.subject_id
        ORDER BY bs.book_id, s.id''';
    const categoriesSql =
        'SELECT * FROM book_categories ORDER BY book_id, category_id';
    const seriesSql = 'SELECT * FROM book_series ORDER BY book_id, series';
    final mergedSubjects = byBook(subjectsSql);
    final mergedCategories = byBook(categoriesSql);
    final genres = byBook('''SELECT bg.*, g.kind FROM book_genres bg
        JOIN genres g ON g.id=bg.genre_id ORDER BY bg.book_id, g.position''');
    final details = {
      for (final row in rows('SELECT * FROM book_details'))
        row['book_id'] as String: row,
    };
    final mergedSeries = byBook(seriesSql);
    final allEditions = byBook(
      'SELECT * FROM editions ORDER BY book_id, display_order',
    );
    final editions = source == null
        ? allEditions
        : {
            for (final MapEntry(:key, :value) in allEditions.entries)
              if (value.where((row) => row['source_id'] == source).toList()
                  case final own when own.isNotEmpty)
                key: own,
          };
    // What each work said before the build merged the sources.
    final ({
      Map<String, String> titles,
      Map<String, Row?> details,
      Map<String, List<Row>> subjects,
      Map<String, List<Row>> categories,
      Map<String, List<Row>> series,
    })?
    unmerged = earlier == null
        ? null
        : (
            titles: {
              for (final row in earlier.select('SELECT id, title FROM books'))
                row['id'] as String: row['title'] as String,
            },
            details: {
              for (final row in earlier.select('SELECT * FROM book_details'))
                row['book_id'] as String: row,
            },
            subjects: byBookIn(earlier, subjectsSql),
            categories: byBookIn(earlier, categoriesSql),
            series: byBookIn(earlier, seriesSql),
          );

    final publications = <String>[];
    // The categories this catalog's publications name. A source's catalog
    // lists only these, so another source's categories never change it.
    final usedCategories = <Object?>{};
    for (final book in rows('SELECT * FROM books ORDER BY id')) {
      final id = book['id'] as String;
      if (!editions.containsKey(id)) continue;
      // A work this source started and another source's import joined lost
      // its own text in the merge, so it must come from [before]. Any other
      // work's text is its own in the merged database.
      final joined =
          source != null &&
          id.startsWith('$source:') &&
          allEditions[id]!.any((row) => row['source_id'] != source);
      if (joined && !(unmerged?.titles.containsKey(id) ?? false)) {
        throw StateError(
          before == null
              ? '$id was joined by another source; pass --before'
              : '$id was joined by another source but is not in $before',
        );
      }
      final own = joined ? unmerged : null;
      final title = own?.titles[id] ?? book['title'] as String;
      final detail = own == null ? details[id] : own.details[id];
      final subjects = own?.subjects ?? mergedSubjects;
      final categories = own?.categories ?? mergedCategories;
      final series = own?.series ?? mergedSeries;
      for (final row in categories[id] ?? const <Row>[]) {
        usedCategories.add(row['category_id']);
      }
      final pointers = [
        for (final row in allEditions[id]!)
          if (alsoIn[row['source_id']] case final catalog?)
            {
              'catalog': catalog.toString(),
              'edition': catalogProfileIdentifier(
                '${row['source_id']}:${row['source_edition_id']}',
              ),
            },
      ];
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
            _Field.alsoIn: pointers,
          }..removeWhere((_, value) => value is List && value.isEmpty),
          'links': [
            for (final row in editions[id]!) _edition(row, title, language),
          ],
        }),
      );
    }

    Directory('${staging.path}/revisions').createSync();
    final revision = Directory('${staging.path}/pending')..createSync();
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

    final images = <Map<String, Object>>[];
    for (final cover in {
      for (final list in editions.values)
        for (final row in list)
          if (row['cover_url'] case final String cover) cover,
    }.toList()..sort()) {
      final uri = Uri.tryParse(cover);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty) {
        continue;
      }
      if (thumbnails == null || !_thumbnailPath.hasMatch(cover)) {
        throw FormatException('Unexpected cover path: $cover');
      }
      final file = File('$thumbnails/${cover.substring('thumbnails/'.length)}');
      bool fits(int length) => length >= 1 && length <= maxCatalogDocumentBytes;
      if (!fits(file.lengthSync())) {
        throw StateError('$cover is ${file.lengthSync()} bytes');
      }
      final bytes = file.readAsBytesSync();
      if (!fits(bytes.length)) {
        throw StateError('$cover is ${bytes.length} bytes');
      }
      File('${revision.path}/$cover')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      images.add({
        'href': cover,
        'sizeBytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      });
    }

    write(
      'vocabulary.json',
      _Field.vocabulary,
      utf8.encode(
        '${jsonEncode({
          ...vocabulary,
          if (source != null) 'categories': [for (final category in vocabulary['categories']!)
              if (usedCategories.contains(category['id'])) category],
        })}\n',
      ),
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
        .convert(
          // The file hashes alone, as before images, so a catalog without
          // covers keeps its revision name.
          utf8.encode(
            files.map((f) => f['sha256']).join() +
                images.map((f) => '${f['href']}:${f['sha256']}').join(),
          ),
        )
        .toString()
        .substring(0, 12);
    File('${revision.path}/manifest.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({'conformsTo': catalogProfile, 'revision': name, 'files': files, if (images.isNotEmpty) 'images': images})}\n',
    );
    revision.renameSync('${staging.path}/revisions/$name');
    File('${staging.path}/descriptor.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({
        'metadata': {'title': title, 'conformsTo': catalogProfile},
        'links': [
          {'rel': 'self', 'href': address.toString(), 'type': 'application/json'},
          {'rel': _Field.manifest, 'href': 'revisions/$name/manifest.json', 'type': 'application/json'},
        ],
      })}\n',
    );
    staging.renameSync(output);
  } finally {
    opened?.close();
    openedBefore?.close();
    if (stage != null && stage.existsSync()) stage.deleteSync(recursive: true);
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
      'pdf' => 'application/pdf',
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
