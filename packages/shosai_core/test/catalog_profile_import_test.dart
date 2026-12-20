import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../tool/catalog_profile_round_trip.dart';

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
  test('an edition keeps its rules, and the catalog its own name', () async {
    final (stage, manifest) = _stage('gutenberg');
    _import(stage, manifest, 'gutenberg');
    // The client reads the database a refresh would have renamed in.
    Directory('${stage.path}/device').createSync();
    File(
      '${stage.path}/catalog.sqlite3',
    ).renameSync('${stage.path}/device/catalog.sqlite3');
    final device = CatalogClient(
      '${stage.path}/device',
      userAgent: 'Shosai-test',
    );
    addTearDown(device.close);
    final editions = (await device.book(
      'gutenberg:102',
      adult: true,
    ))!.editions;
    final first = editions.first;
    expect(
      first.catalogId,
      catalogProfileId(Uri.parse('https://resources.shosai.dev/gutenberg/')),
    );
    expect(first.catalogId.length, lessThanOrEqualTo(64));
    expect(first.catalogId, isNot(contains('resources.shosai.dev')));
    expect(first.catalogName, 'gutenberg');
    expect(first.sourceName, 'Project Gutenberg');
    expect(first.rules!.direct, isTrue);
    expect(first.rules!.conversion, isNull);
    expect(first.rules!.otherAddresses, [
      Uri.parse(
        'https://gutenberg.pglaf.org/cache/epub/102/pg102-images-3.epub',
      ),
    ]);
    expect(editions.last.rules!.otherAddresses, isEmpty);
  });

  test('a library book finds its work in a profile catalog', () async {
    for (final name in const ['gutenberg', 'aozora']) {
      final (stage, manifest) = _stage(name);
      _import(stage, manifest, name);
      Directory('${stage.path}/device').createSync();
      File(
        '${stage.path}/catalog.sqlite3',
      ).renameSync('${stage.path}/device/catalog.sqlite3');
      final device = CatalogClient(
        '${stage.path}/device',
        userAgent: 'Shosai-test',
      );
      addTearDown(device.close);
      final works = await device.works(switch (name) {
        'gutenberg' => [
          // By the ebook number in its package.
          (
            acquisition: null,
            identifiers: ['https://www.gutenberg.org/ebooks/102'],
          ),
          // Acquired from the merged snapshot, under its legacy key.
          (
            acquisition: (
              sourceId: 'gutenberg',
              editionId: '102:noimages',
              bookId: 'gone',
            ),
            identifiers: const <String>[],
          ),
          // A variant the catalog dropped is still its ebook number.
          (
            acquisition: (
              sourceId: 'gutenberg',
              editionId: '102:epub2-images',
              bookId: 'gone',
            ),
            identifiers: const <String>[],
          ),
        ],
        _ => [
          (
            acquisition: (
              sourceId: 'aozora',
              editionId: '043014',
              bookId: 'gone',
            ),
            identifiers: const <String>[],
          ),
        ],
      });
      expect(works, switch (name) {
        'gutenberg' => ['gutenberg:102', 'gutenberg:102', 'gutenberg:102'],
        _ => ['aozora:000015'],
      }, reason: name);
    }
  });

  for (final (source, kept, moved) in const [
    ('press', 'urn:sample', 'press:urn:sample'),
    ('gutenberg', 'gutenberg:102:part-a', 'gutenberg:102:part-b'),
  ]) {
    test('a native $source edition ID is never read as a legacy key', () async {
      Future<List<String?>> work(
        void Function(List publications) revise,
      ) async {
        final (stage, _) = _stage('aozora');
        _edit(stage, 'vocabulary.json', (json) {
          (json['sources'] as List).single['id'] = source;
        });
        final manifest = _edit(stage, 'publications/0.json', (json) {
          final publications = json['publications'] as List;
          final first = publications.single as Map;
          first['metadata']['identifier'] = 'urn:first';
          first['metadata'][CatalogProfileField.releasedBy] = source;
          final link = first['links'][0] as Map;
          link['properties'][CatalogProfileField.source] = source;
          link['properties'][CatalogProfileField.identifier] = kept;
          revise(publications);
        });
        _import(stage, manifest, 'aozora');
        Directory('${stage.path}/device').createSync();
        File(
          '${stage.path}/catalog.sqlite3',
        ).renameSync('${stage.path}/device/catalog.sqlite3');
        final device = CatalogClient(
          '${stage.path}/device',
          userAgent: 'Shosai-test',
        );
        addTearDown(device.close);
        return device.works([
          (
            acquisition: (
              sourceId: source,
              editionId: kept,
              bookId: 'urn:first',
            ),
            identifiers: const <String>[],
          ),
        ]);
      }

      expect(await work((_) {}), ['urn:first']);
      // The next revision drops that edition from the work, which stays, and
      // gives another work a distinct edition that a legacy reading of the
      // first would find.
      expect(
        await work((publications) {
          final first = publications.single as Map;
          final second = jsonDecode(jsonEncode(first)) as Map;
          first['links'][0]['properties'][CatalogProfileField.identifier] =
              'urn:other';
          second['metadata']['identifier'] = 'urn:second';
          second['links'][0]['properties'][CatalogProfileField.identifier] =
              moved;
          publications.add(second);
        }),
        ['urn:first'],
      );
    });
  }

  test('a catalog titled apart from its source keeps both names', () async {
    final (stage, _) = _stage('aozora');
    final manifest = _edit(stage, 'vocabulary.json', (json) {
      (json['sources'] as List).single['name'] = 'The Press';
    });
    importCatalogProfile(
      stage.path,
      manifest,
      Uri.parse(
        'https://example.org/list/revisions/1/manifest.json?sig=signed',
      ),
      title: 'Reading List',
      address: Uri.parse('https://example.org/list/?key=secret'),
    );
    expect(_rows(stage, 'SELECT id, title FROM profile_catalog'), [
      {
        'id': catalogProfileId(
          Uri.parse('https://example.org/list/?key=secret'),
        ),
        'title': 'Reading List',
      },
    ]);
    expect(_rows(stage, 'SELECT name FROM sources'), [
      {'name': 'The Press'},
    ]);
    // Nothing stored carries the address's key.
    final bytes = File(
      '${stage.path}/catalog.sqlite3',
    ).readAsStringSync(encoding: latin1);
    expect(bytes, isNot(contains('secret')));
    expect(bytes, isNot(contains('signed')));
  });

  test('an edition with no source is credited to a short catalog ID', () {
    final (stage, _) = _stage('aozora');
    final manifest = _edit(stage, 'publications/0.json', (json) {
      final link = (json['publications'] as List).single['links'][0] as Map;
      (link['properties'] as Map).remove(CatalogProfileField.source);
    });
    _import(stage, manifest, 'aozora');
    final rows = _rows(stage, 'SELECT source_id FROM editions');
    expect(rows.single['source_id'], startsWith('catalog-'));
    expect((rows.single['source_id'] as String).length, lessThanOrEqualTo(64));
  });

  test('identifiers that share a tail stay apart under one source', () {
    final (stage, _) = _stage('aozora');
    final manifest = _edit(stage, 'publications/0.json', (json) {
      final publication = (json['publications'] as List).single as Map;
      final link = publication['links'][0] as Map;
      final other = jsonDecode(jsonEncode(link)) as Map;
      link['properties'][CatalogProfileField.identifier] = 'aozora:urn:sample';
      other['properties'][CatalogProfileField.identifier] = 'urn:sample';
      (publication['links'] as List).add(other);
    });
    _import(stage, manifest, 'aozora');
    expect(_rows(stage, 'SELECT source_edition_id FROM editions ORDER BY 1'), [
      {'source_edition_id': 'aozora:urn:sample'},
      {'source_edition_id': 'urn:sample'},
    ]);
  });

  test('a bought EPUB is not direct, and a PDF is a PDF', () {
    final (stage, _) = _stage('aozora');
    final manifest = _edit(stage, 'publications/0.json', (json) {
      final publication = (json['publications'] as List).single as Map;
      final link = publication['links'][0] as Map;
      link['type'] = 'application/epub+zip';
      link['rel'] = 'http://opds-spec.org/acquisition/buy';
      (link['properties'] as Map).remove(CatalogProfileField.conversion);
      final pdf = jsonDecode(jsonEncode(link)) as Map
        ..['rel'] = 'http://opds-spec.org/acquisition/open-access'
        ..['type'] = 'application/pdf';
      pdf['properties'][CatalogProfileField.identifier] = 'aozora:pdf';
      (publication['links'] as List).add(pdf);
    });
    _import(stage, manifest, 'aozora');
    expect(
      _rows(
        stage,
        'SELECT acquisition_format, direct FROM editions '
        'JOIN profile_editions USING (source_id, source_edition_id) '
        'ORDER BY display_order',
      ),
      [
        {'acquisition_format': 'epub', 'direct': 0},
        {'acquisition_format': 'pdf', 'direct': 1},
      ],
    );
  });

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
    late Map<String, String> redirect;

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
      redirect = {};
      server.listen((request) async {
        requests.add(request.uri.path);
        if (redirect[request.uri.path] case final location?) {
          request.response.statusCode = 301;
          request.response.headers.set(HttpHeaders.locationHeader, location);
          await request.response.close();
          return;
        }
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

    test('addresses resolve against where a redirect led', () async {
      final redirected = CatalogClient(
        Directory.systemTemp.createTempSync('profile-redirect-').path,
        userAgent: 'Shosai-test',
        profile: Uri.parse('http://127.0.0.1:${server.port}/shelf'),
        clock: () => now,
      );
      addTearDown(redirected.close);
      redirect['/shelf'] = '/shelf/';
      served.renameSync('${served.path}-shelf');
      Directory(served.path).createSync();
      Directory('${served.path}-shelf').renameSync('${served.path}/shelf');
      expect(await redirected.refresh(), CatalogRefresh.installed);
      expect(requests, [
        '/shelf',
        '/shelf/',
        '/shelf/revisions/1/manifest.json',
        '/shelf/revisions/1/vocabulary.json',
        '/shelf/revisions/1/publications/0.json',
      ]);
    });

    test('a redirected file resolves against where it led', () async {
      final path = '${served.path}/revisions/1/publications/0.json';
      final json = jsonDecode(File(path).readAsStringSync()) as Map;
      ((json['publications'] as List).single['links'] as List)[1]['href'] =
          'plain.epub';
      Directory('${served.path}/editions').createSync();
      File(
        '${served.path}/editions/0.json',
      ).writeAsStringSync(jsonEncode(json));
      final bytes = File('${served.path}/editions/0.json').readAsBytesSync();
      final manifestFile = File('${served.path}/revisions/1/manifest.json');
      final manifest = jsonDecode(manifestFile.readAsStringSync()) as Map;
      for (final entry in manifest['files'] as List) {
        if (entry['href'] == 'publications/0.json') {
          entry['sizeBytes'] = bytes.length;
          entry['sha256'] = sha256.convert(bytes).toString();
        }
      }
      manifestFile.writeAsStringSync(jsonEncode(manifest));
      redirect['/revisions/1/publications/0.json'] = '/editions/0.json';
      expect(await client.refresh(), CatalogRefresh.installed);
      final editions = (await client.book(
        'gutenberg:102',
        adult: true,
      ))!.editions;
      expect(
        editions.last.acquisitionUrl,
        'http://127.0.0.1:${server.port}/editions/plain.epub',
      );
    });

    test('a moved manifest or a new title installs again', () async {
      expect(await client.refresh(), CatalogRefresh.installed);
      Directory(
        '${served.path}/revisions/1',
      ).renameSync('${served.path}/revisions/2');
      final descriptor = File('${served.path}/descriptor.json');
      descriptor.writeAsStringSync(
        descriptor
            .readAsStringSync()
            .replaceFirst('revisions/1/', 'revisions/2/')
            .replaceFirst('"Project Gutenberg"', '"Gutenberg"'),
      );
      now = now.add(const Duration(days: 1));
      expect(await client.refresh(), CatalogRefresh.installed);
      final edition = (await client.book(
        'gutenberg:102',
        adult: true,
      ))!.editions.first;
      expect(edition.catalogName, 'Gutenberg');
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
        'source_edition_id': 'gutenberg:102:images',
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
        'source_edition_id': 'gutenberg:102:noimages',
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
        {'acquisition_format': 'xhtml', 'source_edition_id': 'aozora:043014'},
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
    expect(
      _rows(
        stage,
        'SELECT acquisition_format, conversion FROM editions '
        'JOIN profile_editions USING (source_id, source_edition_id)',
      ),
      [
        {
          'acquisition_format': 'application/xhtml+xml',
          'conversion': 'aozora-xhtml-v9',
        },
      ],
    );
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
