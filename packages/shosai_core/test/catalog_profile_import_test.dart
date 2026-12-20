import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../tool/catalog_profile_round_trip.dart';
import '../tool/export_catalog_profile.dart';

const _snapshots = 'test/fixtures/catalog_profile/snapshots';

/// Copies [name]'s revision into a fresh stage and returns it with the
/// manifest's text.
(Directory, String) _stage(String name) {
  final stage = Directory.systemTemp.createTempSync('profile-import-');
  addTearDown(() => stage.deleteSync(recursive: true));
  final revision = Directory('$_snapshots/$name/revisions/1');
  for (final file in revision.listSync(recursive: true).whereType<File>()) {
    final path = file.path.substring(revision.path.length + 1);
    File('${stage.path}/files/$path')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(file.readAsBytesSync());
  }
  return (stage, File('${stage.path}/files/manifest.json').readAsStringSync());
}

void _import(Directory stage, String manifest, String name) =>
    importCatalogProfile(
      stage.path,
      manifest,
      Uri.parse('https://resources.shosai.dev/$name/revisions/1/manifest.json'),
      title: name,
      address: Uri.parse('https://resources.shosai.dev/$name/'),
    );

/// Rewrites [path] in [stage] with [change] and reseals the manifest.
String _edit(Directory stage, String path, void Function(Map) change) {
  final file = File('${stage.path}/files/$path');
  final json = jsonDecode(file.readAsStringSync()) as Map;
  change(json);
  file.writeAsStringSync(jsonEncode(json));
  final manifest =
      jsonDecode(File('${stage.path}/files/manifest.json').readAsStringSync())
          as Map;
  for (final entry in manifest['files'] as List) {
    final bytes = File(
      '${stage.path}/files/${entry['href']}',
    ).readAsBytesSync();
    entry['sizeBytes'] = bytes.length;
    entry['sha256'] = sha256.convert(bytes).toString();
  }
  return jsonEncode(manifest);
}

List<Map<String, Object?>> _rows(Directory stage, String sql) {
  final db = sqlite3.open(
    '${stage.path}/catalog.sqlite3',
    mode: OpenMode.readOnly,
  );
  try {
    return [for (final row in db.select(sql)) Map.of(row)];
  } finally {
    db.close();
  }
}

void main() {
  test('every field of today\'s catalog comes back from the profile', () {
    final work = Directory.systemTemp.createTempSync('profile-round-trip-');
    addTearDown(() => work.deleteSync(recursive: true));
    _merged('${work.path}/merged.sqlite3');
    final result = catalogProfileRoundTrip(
      '${work.path}/merged.sqlite3',
      '${work.path}/trip',
    );
    expect(result.differences, isEmpty);
    expect(result.sizes['files'], 2);
    // Author keys come back as the profile's identifiers.
    final db = sqlite3.open(
      '${work.path}/trip/stage/catalog.sqlite3',
      mode: OpenMode.readOnly,
    );
    addTearDown(db.close);
    expect(
      db.select('SELECT id FROM authors ORDER BY id').map((r) => r['id']),
      [
        'aozora:000879',
        'gutenberg:100%25%20sure%3F%23',
        'gutenberg:A.%20V.%20K.%20%5BTranslator%5D',
      ],
    );
    expect(catalogProfileIdentifier('gutenberg:A%20B'), 'gutenberg:A%2520B');
  });

  group('a profile catalog over HTTP', () {
    late Directory served;
    late HttpServer server;
    late DateTime now;
    late CatalogClient client;
    late List<String> requests;

    setUp(() async {
      served = Directory.systemTemp.createTempSync('profile-served-');
      addTearDown(() => served.deleteSync(recursive: true));
      for (final file in Directory(
        '$_snapshots/gutenberg',
      ).listSync(recursive: true).whereType<File>()) {
        File(file.path.replaceFirst('$_snapshots/gutenberg', served.path))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(file.readAsBytesSync());
      }
      requests = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requests.add(request.uri.path);
        final path = request.uri.path.endsWith('/')
            ? '${request.uri.path}descriptor.json'
            : request.uri.path;
        final file = File('${served.path}$path');
        if (file.existsSync()) {
          await request.response.addStream(file.openRead());
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      now = DateTime.utc(2026, 12, 20);
      final device = Directory.systemTemp.createTempSync('profile-device-');
      addTearDown(() => device.deleteSync(recursive: true));
      client = CatalogClient(
        device.path,
        userAgent: 'Shosai-test',
        profile: Uri.parse('http://127.0.0.1:${server.port}/'),
        clock: () => now,
      );
      addTearDown(client.close);
    });

    test('installs once, then finds nothing to fetch', () async {
      expect(await client.refresh(), CatalogRefresh.installed);
      expect(
        (await client.search(query: 'Shared', adult: true)).map((b) => b.id),
        ['gutenberg:102'],
      );
      expect(requests, [
        '/',
        '/revisions/1/manifest.json',
        '/revisions/1/vocabulary.json',
        '/revisions/1/publications/0.json',
      ]);
      now = now.add(const Duration(days: 1));
      expect(await client.refresh(), CatalogRefresh.unchanged);
      expect(requests.skip(4), ['/', '/revisions/1/manifest.json']);
    });

    test('a broken update leaves the installed catalog searchable', () async {
      expect(await client.refresh(), CatalogRefresh.installed);
      // A new revision whose file differs from what its manifest says.
      final manifest = File('${served.path}/revisions/1/manifest.json');
      manifest.writeAsStringSync(
        manifest.readAsStringSync().replaceFirst(
          '"revision": "1"',
          '"revision": "2"',
        ),
      );
      File('${served.path}/revisions/1/publications/0.json').writeAsStringSync(
        File(
          '${served.path}/revisions/1/publications/0.json',
        ).readAsStringSync().replaceFirst('Shared', 'Shored'),
      );
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsFormatException);
      expect(
        (await client.search(query: 'Shared', adult: true)).map((b) => b.id),
        ['gutenberg:102'],
      );
    });

    test('a descriptor of another profile installs nothing', () async {
      File('${served.path}/descriptor.json').writeAsBytesSync(
        File(
          'test/fixtures/catalog_profile/descriptor_other_profile.json',
        ).readAsBytesSync(),
      );
      await expectLater(client.refresh(), throwsFormatException);
      expect(await client.isInstalled, isFalse);
      expect(requests, ['/']);
    });
  });

  test('a profile snapshot fills the catalog database a reader searches', () {
    final (stage, manifest) = _stage('gutenberg');
    _import(stage, manifest, 'gutenberg');
    expect(_rows(stage, 'SELECT * FROM editions ORDER BY display_order'), [
      {
        'source_id': 'gutenberg',
        'source_edition_id': '102:images',
        'book_id': 'gutenberg:102',
        'title': 'The Shared Work',
        'variant_label': 'EPUB3 with images',
        'display_order': 0,
        'language': 'en; la',
        'source_url': 'https://www.gutenberg.org/ebooks/102',
        'rights_line': 'Public domain in the USA.',
        'acquisition_url': 'https://www.gutenberg.org/ebooks/102.epub3.images',
        'acquisition_format': 'epub',
        'size_bytes': 412345,
        'cover_url':
            'https://www.gutenberg.org/cache/epub/102/pg102.cover.medium.jpg',
      },
      {
        'source_id': 'gutenberg',
        'source_edition_id': '102:noimages',
        'book_id': 'gutenberg:102',
        'title': 'The Shared Work (plain)',
        'variant_label': 'EPUB2 without images',
        'display_order': 1,
        'language': 'en; la',
        'source_url': 'https://www.gutenberg.org/ebooks/102',
        'rights_line': 'Public domain in the USA.',
        'acquisition_url': 'https://www.gutenberg.org/ebooks/102.epub.noimages',
        'acquisition_format': 'epub',
        'size_bytes': null,
        'cover_url': null,
      },
    ]);
    expect(_rows(stage, 'SELECT * FROM book_genres ORDER BY genre_id'), [
      {'book_id': 'gutenberg:102', 'genre_id': 'adult', 'is_primary': 0},
      {'book_id': 'gutenberg:102', 'genre_id': 'adventure', 'is_primary': 0},
      {'book_id': 'gutenberg:102', 'genre_id': 'literary', 'is_primary': 1},
      {'book_id': 'gutenberg:102', 'genre_id': 'novel', 'is_primary': 0},
    ]);
    expect(_rows(stage, 'SELECT * FROM author_details'), [
      {
        'author_id': 'gutenberg:Twain,%20Mark,%201835-1910',
        'display_name': 'Mark Twain',
        'birth_year': 1835,
        'death_year': 1910,
      },
    ]);
    expect(_rows(stage, 'SELECT * FROM book_details'), [
      {
        'book_id': 'gutenberg:102',
        'summary': 'A short summary as the source published it.',
        'reading_ease': 78,
        'description':
            "Project Gutenberg's own description of the shared work.",
        'word_count': 61234,
        'released': null,
        'released_by': null,
      },
    ]);
    expect(_rows(stage, 'SELECT * FROM book_series'), [
      {'book_id': 'gutenberg:102', 'series': 'Collected Tales', 'position': 2},
    ]);
    expect(_rows(stage, 'SELECT count(*) AS n FROM catalog_search'), [
      {'n': 1},
    ]);
  });

  test('an Aozora page keeps its conversion and a cover resolves', () {
    final (aozora, manifest) = _stage('aozora');
    _import(aozora, manifest, 'aozora');
    expect(
      _rows(
        aozora,
        'SELECT acquisition_format, source_edition_id FROM editions',
      ),
      [
        {'acquisition_format': 'xhtml', 'source_edition_id': '043014'},
      ],
    );
    final (standard, text) = _stage('standardebooks');
    _import(standard, text, 'standardebooks');
    expect(_rows(standard, 'SELECT cover_url FROM editions'), [
      {
        'cover_url':
            'https://resources.shosai.dev/standardebooks/revisions/1/covers/the-shared-work.jpg',
      },
    ]);
  });

  test('a conversion Shōsai does not know stays unreadable', () {
    final (stage, _) = _stage('aozora');
    final manifest = _edit(stage, 'publications/0.json', (json) {
      final link = (json['publications'] as List).single['links'][0] as Map;
      link['properties'][CatalogProfileField.conversion] = 'aozora-xhtml-v9';
      link['https://example.com/unknown'] = true;
    });
    _import(stage, manifest, 'aozora');
    expect(_rows(stage, 'SELECT acquisition_format FROM editions'), [
      {
        'acquisition_format':
            'application/xhtml+xml;conversion=aozora-xhtml-v9',
      },
    ]);
  });

  test('a snapshot that breaks a rule is refused', () {
    final cases = <String, String Function(Directory)>{
      'a file that differs from its manifest': (stage) {
        final file = File('${stage.path}/files/publications/0.json');
        file.writeAsStringSync(
          file.readAsStringSync().replaceFirst('見本', '別本'),
        );
        return File('${stage.path}/files/manifest.json').readAsStringSync();
      },
      'an edition without an identifier': (stage) => _edit(
        stage,
        'publications/0.json',
        (json) {
          final link = (json['publications'] as List).single['links'][0] as Map;
          (link['properties'] as Map).remove(CatalogProfileField.identifier);
        },
      ),
      'a publication without an identifier': (stage) =>
          _edit(stage, 'publications/0.json', (json) {
            ((json['publications'] as List).single['metadata'] as Map).remove(
              'identifier',
            );
          }),
      'a source the vocabulary lacks': (stage) => _edit(
        stage,
        'publications/0.json',
        (json) {
          final link = (json['publications'] as List).single['links'][0] as Map;
          link['properties'][CatalogProfileField.source] = 'elsewhere';
        },
      ),
    };
    for (final MapEntry(key: reason, value: breakIt) in cases.entries) {
      final (stage, _) = _stage('aozora');
      final manifest = breakIt(stage);
      expect(
        () => _import(stage, manifest, 'aozora'),
        throwsFormatException,
        reason: reason,
      );
    }
  });

  test('a manifest over a limit is refused before anything is read', () {
    final manifest =
        jsonDecode(
              File(
                '$_snapshots/aozora/revisions/1/manifest.json',
              ).readAsStringSync(),
            )
            as Map;
    final file = (manifest['files'] as List).last as Map;
    expect(
      () => CatalogProfileManifest.parse(
        jsonEncode({
          ...manifest,
          'files': [
            for (var i = 0; i < 22; i++)
              {
                ...file,
                'href': 'publications/$i.json',
                'sizeBytes': maxCatalogDocumentBytes,
              },
          ],
        }),
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Catalog exceeds download limits',
        ),
      ),
    );
    expect(
      () => CatalogProfileManifest.parse(
        jsonEncode({
          ...manifest,
          'files': [
            {...file, 'sizeBytes': maxCatalogDocumentBytes + 1},
          ],
        }),
      ),
      throwsFormatException,
    );
  });
}

/// Every kind of value today's catalog holds, in each of its shapes.
void _merged(String path) {
  final db = sqlite3.open(path);
  try {
    db.execute(catalogSchema);
    db.execute('''BEGIN;
      INSERT INTO sources VALUES
        ('aozora', '青空文庫', 'https://www.aozora.gr.jp/', 'Credit CC BY 4.0', NULL),
        ('gutenberg', 'Project Gutenberg', 'https://www.gutenberg.org/', NULL,
         'https://www.gutenberg.org/donate/'),
        ('standardebooks', 'Standard Ebooks', 'https://standardebooks.org/', NULL, NULL);
      INSERT INTO books VALUES ('aozora:000015', '見本の作品'),
        ('gutenberg:102', 'A Shared Work'), ('gutenberg:7', 'Polyglot');
      INSERT INTO authors VALUES
        ('aozora:000879', '見本 太郎', 'みほんたろう', 'ミホンタロウ'),
        ('gutenberg:A. V. K. [Translator]', 'A. V. K.', 'A. V. K.', NULL),
        ('gutenberg:100% sure?#', 'Sure', 'Sure', NULL);
      INSERT INTO book_authors VALUES ('aozora:000015', 'aozora:000879', 0),
        ('gutenberg:102', 'gutenberg:A. V. K. [Translator]', 0),
        ('gutenberg:102', 'gutenberg:100% sure?#', 1),
        ('gutenberg:7', 'gutenberg:100% sure?#', 0);
      INSERT INTO author_details VALUES ('aozora:000879', '見本太郎', 1892, 1927),
        ('gutenberg:A. V. K. [Translator]', 'A. V. K.', NULL, NULL);
      INSERT INTO subjects VALUES ('lcsh:Fiction', 'Fiction'),
        ('lcsh:"Fram" Expedition', '"Fram" Expedition');
      INSERT INTO book_subjects VALUES ('gutenberg:102', 'lcsh:Fiction'),
        ('gutenberg:102', 'lcsh:"Fram" Expedition'), ('gutenberg:7', 'lcsh:Fiction');
      INSERT INTO categories VALUES ('gutenberg:Adventure', 'Adventure'),
        ('gutenberg:Empty', 'Empty');
      INSERT INTO book_categories VALUES ('gutenberg:102', 'gutenberg:Adventure');
      INSERT INTO genres VALUES ('literary', 'genre', 'Literary', '純文学', 0),
        ('adventure', 'genre', 'Adventure', '冒険', 1),
        ('children', 'audience', 'Children', '児童', 2),
        ('novel', 'form', 'Novel', '長編小説', 3);
      INSERT INTO book_genres VALUES ('gutenberg:102', 'literary', 0),
        ('gutenberg:102', 'adventure', 1), ('gutenberg:102', 'children', 0),
        ('gutenberg:102', 'novel', 0), ('aozora:000015', 'literary', 0);
      INSERT INTO book_details VALUES
        ('gutenberg:102', 'Summary.', -13, 'Line one.

Line two.', 61234, '2019-03-04', 'standardebooks'),
        ('aozora:000015', NULL, NULL, NULL, NULL, '2005-02-06', 'aozora');
      INSERT INTO book_series VALUES ('gutenberg:102', 'Tales', 2),
        ('gutenberg:102', 'Classics', NULL);
      INSERT INTO editions VALUES
        ('aozora', '043014', 'aozora:000015', '見本の作品', '新字新仮名', 0, 'ja',
         'https://www.aozora.gr.jp/cards/000879/card43014.html',
         'Public domain in Japan.',
         'https://www.aozora.gr.jp/cards/000879/files/43014_17430.html',
         'xhtml', NULL, NULL),
        ('gutenberg', '102:images', 'gutenberg:102', 'A Shared Work',
         'EPUB3 with images', 0, 'en', 'https://www.gutenberg.org/ebooks/102',
         'Public domain in the USA.',
         'https://www.gutenberg.org/ebooks/102.epub3.images', 'epub', 412345,
         'https://www.gutenberg.org/cache/epub/102/pg102.cover.medium.jpg'),
        ('standardebooks', 'mark-twain/a-shared-work', 'gutenberg:102',
         'A Shared Work, Revised', 'Standard Ebooks edition', 1, 'en',
         'https://standardebooks.org/ebooks/mark-twain/a-shared-work', '',
         'https://standardebooks.org/ebooks/mark-twain/a-shared-work.epub',
         'epub', NULL, NULL),
        ('gutenberg', '7:noimages', 'gutenberg:7', 'Polyglot',
         'EPUB2 without images', 0, 'de; en', 'https://www.gutenberg.org/ebooks/7',
         'Public domain in the USA.', 'https://www.gutenberg.org/ebooks/7.epub.noimages',
         'epub', NULL, NULL);
      COMMIT;''');
  } finally {
    db.close();
  }
}
