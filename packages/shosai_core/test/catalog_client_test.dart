import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:shosai_core/shosai_core.dart' show CoreException;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../tool/export_catalog_json.dart';
import 'support/temp_store.dart';

void main() {
  late Directory root;
  late Directory snapshot;
  late HttpServer server;
  late DateTime now;
  late CatalogClient client;
  late List<String> requests;
  late List<String?> agents;
  Future<void> Function(HttpRequest)? respond;

  setUp(() async {
    root = tempDataDirectory();
    snapshot = Directory('${root.path}/snapshot');
    _fixture(root, snapshot);
    now = DateTime.utc(2026, 11, 21);
    requests = [];
    agents = [];
    respond = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      requests.add(request.uri.path);
      agents.add(request.headers.value(HttpHeaders.userAgentHeader));
      if (respond != null) return respond!(request);
      final file = File('${snapshot.path}${request.uri.path}');
      if (file.existsSync()) {
        await request.response.addStream(file.openRead());
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    client = CatalogClient(
      '${root.path}/device/catalog',
      userAgent: 'Shosai-test (+https://github.com/chaba-dev/shosai/issues)',
      snapshot: Uri.parse('http://127.0.0.1:${server.port}/'),
      clock: () => now,
    );
  });

  test(
    'installs published JSON; searches locally, pages and preserves edition sources',
    () async {
      expect(await client.search(query: '猫'), isEmpty);
      expect(await client.book('cat'), isNull);
      expect(await client.categoryPreviews(categoryIds: ['fiction']), isEmpty);
      expect(await client.isInstalled, isFalse);
      expect(await client.refresh(), CatalogRefresh.installed);
      expect(await client.isInstalled, isTrue);
      // Thumbnails load when shown, not with the catalog.
      expect(requests.length, _files);
      expect(agents.toSet(), {client.userAgent});
      expect(
        (await client.book('cat'))!.book.coverUrl,
        'http://127.0.0.1:${server.port}/$_cover',
      );
      final before = requests.length;
      for (final query in ['猫', '吾輩', '吾輩は']) {
        expect((await client.search(query: query)).map((b) => b.id), ['cat']);
      }
      // The catalog heading and the display name on book cards both match.
      for (final query in ['AUSTEN', 'Austen, Jane', 'Jane Austen']) {
        expect((await client.search(query: query)).map((b) => b.id), ['pride']);
        expect((await client.authors(query: query)).map((a) => a.name), [
          'Austen, Jane',
        ]);
      }
      // A contributor credited only in an edition's label finds the work,
      // but is not one of its authors; the label's other words, including its
      // closing format (“With images”), find nothing.
      for (final (query, id) in [
        ('Chapman', 'pride'),
        ('R. W. Chapman', 'pride'),
        ('Weyl', 'symbols'),
      ]) {
        expect((await client.search(query: query)).map((b) => b.id), [id]);
        expect(await client.authors(query: query), isEmpty);
      }
      for (final query in ['Edited', 'With', 'images']) {
        expect(await client.search(query: query), isEmpty);
      }
      // An edition titled apart from its work, here a translation, finds it.
      for (final query in ['高慢と偏見', '偏見']) {
        expect((await client.search(query: query)).map((b) => b.id), ['pride']);
      }
      expect((await client.search(query: 'STRASSE')).map((b) => b.id), [
        'symbols',
      ]);
      for (final query in ['%', '_', '"or"', '100%_', 'OR NOT']) {
        expect(
          (await client.search(query: query)).map((b) => b.id),
          query == 'OR NOT' ? isEmpty : ['symbols'],
        );
      }
      expect(
        (await client.search(
          category: 'fiction',
          language: 'ja',
          source: 'aozora',
        )).map((b) => b.id),
        ['pride', 'cat'],
      );
      // Language and source must match the same edition, not two independent ones.
      expect(
        await client.search(
          query: 'Pride',
          language: 'ja',
          source: 'gutenberg',
        ),
        isEmpty,
      );
      expect((await client.search(limit: 1)).single.id, 'symbols');
      expect((await client.search(limit: 1, offset: 1)).single.id, 'pride');
      expect((await client.search(limit: 1, offset: 2)).single.id, 'cat');
      expect(await client.search(offset: 3), isEmpty);
      expect(await client.categories(), [
        (id: 'fiction', label: 'Fiction', books: 2),
      ]);
      expect(await client.categoryPreviews(categoryIds: []), isEmpty);
      expect(await client.categoryPreviews(categoryIds: ['missing']), isEmpty);
      final previews = await client.categoryPreviews(
        categoryIds: ['missing', 'fiction', 'fiction'],
      );
      expect(previews.keys, ['fiction']);
      expect(previews['fiction']!.map((b) => b.id), ['cat', 'pride']);
      expect(previews['fiction']!.last.title, 'Pride and Prejudice');
      // Book cards show an author's display name, not the catalog heading.
      expect(previews['fiction']!.last.authors, ['Jane Austen']);
      expect(previews['fiction']!.last.sources, ['Project Gutenberg', '青空文庫']);
      expect(await client.authors(query: 'AUSTEN'), [
        (id: 'austen', name: 'Austen, Jane', books: 1),
      ]);
      expect(await client.authors(query: '漱石'), [
        (id: 'soseki', name: '夏目漱石', books: 1),
      ]);
      expect(await client.authors(query: '%'), isEmpty);
      expect((await client.authors(limit: 1, offset: 1)).single.id, 'soseki');
      expect((await client.search(author: 'soseki')).map((b) => b.id), ['cat']);
      expect(await client.search(author: 'austen', language: 'de'), isEmpty);
      final filters = await client.filters();
      expect(filters.languages, ['de', 'en', 'ja']);
      expect(filters.sources, [
        (id: 'gutenberg', name: 'Project Gutenberg'),
        (id: 'aozora', name: '青空文庫'),
      ]);
      final book = (await client.book('pride'))!;
      expect(book.book.id, 'pride');
      expect(book.book.title, 'Pride and Prejudice');
      expect(book.book.authors, ['Jane Austen']);
      expect(book.book.sources, ['Project Gutenberg', '青空文庫']);
      expect(book.book.coverUrl, isNull);
      expect(book.subjects, ['Love stories']);
      expect(book.authors, [
        (
          id: 'austen',
          name: 'Jane Austen',
          birthYear: 1775,
          deathYear: 1817,
          books: 1,
        ),
      ]);
      expect((book.summary, book.readingEase), ('Courtship, at length.', 69));
      expect(
        (book.description, book.wordCount, book.released, book.releasedBy),
        ('A novel.\n\nOf manners.', 121533, '2022-01-01', '青空文庫'),
      );
      expect(book.series, [
        (name: 'Austen novels', position: 2),
        (name: 'Classics', position: null),
      ]);
      // The primary genre leads, ahead of a genre earlier in the taxonomy.
      expect(book.genres, [
        (
          id: 'romance',
          kind: 'genre',
          labelEn: 'Romance',
          labelJa: '恋愛',
          primary: true,
        ),
        (
          id: 'literary',
          kind: 'genre',
          labelEn: 'Literary fiction',
          labelJa: '純文学',
          primary: false,
        ),
        (
          id: 'novel',
          kind: 'form',
          labelEn: 'Novel',
          labelJa: '長編小説',
          primary: false,
        ),
      ]);
      expect(book.moreByAuthor, isEmpty);
      final cat = (await client.book('cat'))!;
      expect((cat.summary, cat.readingEase), (null, -13));
      expect(
        (cat.description, cat.wordCount, cat.released, cat.releasedBy),
        (null, null, null, null),
      );
      expect(cat.series, isEmpty);
      expect(cat.authors.single.name, '夏目漱石');
      expect(cat.book.authors, ['夏目漱石']);
      expect(cat.authors.single.birthYear, isNull);

      expect(
        book.editions.map(
          (e) => (e.sourceId, e.sourceName, e.variant, e.rights, e.sizeBytes),
        ),
        [
          (
            'gutenberg',
            'Project Gutenberg',
            'Edited by R. W. Chapman · With images',
            'Public domain in the USA',
            12345,
          ),
          (
            'aozora',
            '青空文庫',
            'Japanese translation',
            'Public domain in Japan',
            null,
          ),
        ],
      );
      // Each source of the merged snapshot is a catalog of its own.
      expect(book.editions.map((e) => (e.catalogId, e.catalogName)), [
        ('gutenberg', 'Project Gutenberg'),
        ('aozora', '青空文庫'),
      ]);
      expect(
        book.editions.first.acquisitionUrl,
        'https://www.gutenberg.org/ebooks/1342.epub3.images',
      );
      expect(book.editions.last.catalogCredit, 'Aozora catalog CC BY 4.0');
      expect(book.editions.last.supportUrl, 'https://example.org/support');
      expect(
        requests.length,
        before,
        reason: 'Local queries must never send search terms',
      );
      final db = sqlite3.open('${client.directory}/catalog.sqlite3');
      try {
        db.execute(
          "INSERT INTO categories(id,label) VALUES ('unrequested','Other')",
        );
        db.execute('''INSERT INTO book_categories(book_id,category_id)
          VALUES ('symbols','fiction'), ('symbols','unrequested')''');
      } finally {
        db.close();
      }
      final bounded = await client.categoryPreviews(categoryIds: ['fiction']);
      expect(bounded.keys, ['fiction']);
      expect(bounded['fiction']!.map((book) => book.id), ['cat', 'pride']);
    },
  );

  test(
    'installs snapshots with added columns; missing required data fails',
    () async {
      void rewrite(String path, void Function(Map<String, dynamic>) edit) {
        final file = File('${snapshot.path}/$path');
        final rows = (jsonDecode(file.readAsStringSync()) as List)
            .cast<Map<String, dynamic>>();
        rows.forEach(edit);
        file.writeAsStringSync(jsonEncode(rows));
        _reinventory(snapshot, path);
      }

      for (final part in catalogTables['editions']!.parts.split('')) {
        rewrite('editions/$part.json', (row) {
          row['future_column'] = 'ignored';
          row.remove('size_bytes');
        });
      }
      // A details row may carry nothing this build knows.
      for (final part in optionalCatalogTables['book_details']!.parts.split(
        '',
      )) {
        rewrite('book_details/$part.json', (row) {
          // Snapshots published before the release source omit it.
          row.remove('released_by');
          if (row['book_id'] == 'cat') {
            row
              ..clear()
              ..addAll({'book_id': 'cat', 'future_detail': 'x'});
          }
        });
      }
      expect(await client.refresh(), CatalogRefresh.installed);
      final pride = (await client.book('pride'))!;
      expect(pride.editions.map((e) => e.sizeBytes), [null, null]);
      expect((pride.released, pride.releasedBy), ('2022-01-01', null));
      expect(
        pride.editions.first.variant,
        'Edited by R. W. Chapman · With images',
      );

      final books = File('${snapshot.path}/books/0.json');
      final original = books.readAsBytesSync();
      rewrite('books/0.json', (row) => row.remove('title'));
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsFormatException);
      books.writeAsBytesSync(original);
      _reinventory(snapshot, 'books/0.json');
      for (final part in catalogTables['editions']!.parts.split('')) {
        rewrite('editions/$part.json', (row) => row['another_column'] = 1);
      }
      _writeManifest(snapshot, _manifest(snapshot)..remove('thumbnails'));
      now = now.add(const Duration(days: 1));
      // A relative cover must name an inventoried thumbnail, even one whose
      // name starts like a URL.
      await expectLater(client.refresh(), throwsFormatException);
      for (final part in catalogTables['editions']!.parts.split('')) {
        rewrite('editions/$part.json', (row) {
          if (row['cover_url'] != null) row['cover_url'] = 'http-cover.jpg';
        });
      }
      _writeManifest(
        snapshot,
        _manifest(snapshot)
          ..['thumbnails'] = {
            'thumbnails/${'d' * 40}.jpg': {'sizeBytes': 1, 'sha256': 'e' * 64},
          },
      );
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsFormatException);
      expect((await client.book('pride'))!.editions.first.sizeBytes, isNull);
    },
  );

  test(
    'a catalog installed before the details tables stays searchable until replaced',
    () async {
      expect(await client.refresh(), CatalogRefresh.installed);
      // Reduce the installed index to the version 1 layout.
      final db = sqlite3.open('${root.path}/device/catalog/catalog.sqlite3');
      db.execute('''DROP TABLE author_details; DROP TABLE book_details;
        PRAGMA user_version = 1''');
      db.close();
      expect((await client.search(query: 'Pride')).single.authors, [
        'Austen, Jane',
      ]);
      final book = (await client.book('pride'))!;
      expect(book.authors.single.name, 'Austen, Jane');
      expect((book.summary, book.readingEase), (null, null));
      expect(book.editions, hasLength(2));
      // An unchanged snapshot still replaces the older index.
      now = now.add(const Duration(days: 2));
      expect(await client.refresh(), CatalogRefresh.installed);
      expect((await client.book('pride'))!.summary, 'Courtship, at length.');
    },
  );

  test(
    'a version 2 catalog installed before descriptions and series still reads its details',
    () async {
      expect(await client.refresh(), CatalogRefresh.installed);
      // Reduce the installed index to the layout builds before #365 installed.
      final db = sqlite3.open('${root.path}/device/catalog/catalog.sqlite3');
      db.execute('''DROP TABLE book_series;
        CREATE TABLE old AS SELECT book_id, summary, reading_ease FROM book_details;
        DROP TABLE book_details;
        ALTER TABLE old RENAME TO book_details''');
      db.close();
      final book = (await client.book('pride'))!;
      expect((book.summary, book.readingEase), ('Courtship, at length.', 69));
      expect(
        (book.description, book.wordCount, book.released, book.releasedBy),
        (null, null, null, null),
      );
      expect(book.series, isEmpty);
      // A matched work there names no series.
      final [work] = (await client.workFacts([
        (
          acquisition: (
            sourceId: 'gutenberg',
            editionId: '1342',
            bookId: 'pride',
          ),
          identifiers: const [],
        ),
      ]))!;
      expect(work, isNotNull);
      expect(work!.series, isNull);
    },
  );

  test(
    'coalesces refreshes, persists daily throttle across restart; dates are not changes',
    () async {
      final results = await Future.wait([
        client.refresh(),
        client.refresh(),
        client.refresh(),
      ]);
      expect(results, everyElement(CatalogRefresh.installed));
      expect(requests.length, _files);
      final restarted = CatalogClient(
        client.directory,
        userAgent: client.userAgent,
        snapshot: client.snapshot,
        clock: () => now,
      );
      now = now.add(const Duration(hours: 23, minutes: 59));
      expect(await restarted.refresh(), CatalogRefresh.notDue);
      expect(requests.length, _files);
      now = now.add(const Duration(minutes: 1));
      final manifest = _manifest(snapshot)
        ..['builtAt'] = '2027-01-01T00:00:00.000Z';
      _writeManifest(snapshot, manifest);
      final bytes = File(
        '${client.directory}/catalog.sqlite3',
      ).readAsBytesSync();
      expect(await restarted.refresh(), CatalogRefresh.unchanged);
      expect(requests.length, _files + 1);
      expect(
        File('${client.directory}/catalog.sqlite3').readAsBytesSync(),
        bytes,
      );
    },
  );

  test(
    'a changed snapshot swaps only after validation; old catalog survives failed refreshes',
    () async {
      await client.refresh();
      final original = File(
        '${client.directory}/catalog.sqlite3',
      ).readAsBytesSync();
      final books = File('${snapshot.path}/books/0.json');
      final oldBytes = books.readAsBytesSync();
      books.writeAsStringSync(
        books.readAsStringSync().replaceAll(
          'Pride and Prejudice',
          'A changed title',
        ),
      );
      _reinventory(snapshot, 'books/0.json');
      books.writeAsStringSync(
        books.readAsStringSync().replaceAll('changed', 'damaged'),
      );
      now = now.add(const Duration(days: 1));
      // Same size is not sufficient; hashes are verified independently.
      await expectLater(client.refresh(), throwsA(isA<FormatException>()));
      expect(
        File('${client.directory}/catalog.sqlite3').readAsBytesSync(),
        original,
      );
      expect((await client.search(query: 'Pride')).single.id, 'pride');
      expect(await client.refresh(), CatalogRefresh.notDue);
      books.writeAsStringSync(
        books.readAsStringSync().replaceAll('damaged', 'changed'),
      );
      now = now.add(const Duration(days: 1));
      expect(await client.refresh(), CatalogRefresh.installed);
      // The editions keep their own title, which still finds the work.
      expect(
        (await client.search(query: 'Pride')).single.title,
        'A changed title',
      );
      expect((await client.search(query: 'changed')).single.id, 'pride');
      expect(
        Directory(client.directory).listSync().whereType<Directory>(),
        isEmpty,
      );
      books.writeAsBytesSync(oldBytes);
    },
  );

  test(
    'unsupported formats and HTTP failures retain offline data and throttle failures',
    () async {
      await client.refresh();
      final original = File(
        '${client.directory}/catalog.sqlite3',
      ).readAsBytesSync();
      now = now.add(const Duration(days: 1));
      _writeManifest(snapshot, _manifest(snapshot)..['formatVersion'] = 999);
      final before = requests.length;
      await expectLater(client.refresh(), throwsA(isA<FormatException>()));
      expect(requests.length, before + 1);
      expect(
        File('${client.directory}/catalog.sqlite3').readAsBytesSync(),
        original,
      );
      now = now.add(const Duration(days: 1));
      respond = (request) async {
        request.response.statusCode = 503;
        await request.response.close();
      };
      await expectLater(client.refresh(), throwsA(isA<FormatException>()));
      expect((await client.search(query: '吾輩')).single.id, 'cat');
      final restarted = CatalogClient(
        client.directory,
        userAgent: client.userAgent,
        snapshot: client.snapshot,
        clock: () => now,
      );
      expect(await restarted.refresh(), CatalogRefresh.notDue);
    },
  );

  test(
    'installs genre assignments and rejects a non-genre primary or a second form',
    () async {
      expect(await client.refresh(), CatalogRefresh.installed);
      List<List<Object?>> assignments() {
        final db = sqlite3.open(
          '${client.directory}/catalog.sqlite3',
          mode: OpenMode.readOnly,
        );
        try {
          return db
              .select(
                '''SELECT bg.book_id, g.id, g.kind, g.label_ja, bg.is_primary
                FROM book_genres bg JOIN genres g ON g.id=bg.genre_id
                ORDER BY bg.book_id, g.position''',
              )
              .map((row) => row.values)
              .toList();
        } finally {
          db.close();
        }
      }

      expect(assignments(), [
        ['cat', 'literary', 'genre', '純文学', 1],
        ['pride', 'literary', 'genre', '純文学', 0],
        ['pride', 'romance', 'genre', '恋愛', 1],
        ['pride', 'novel', 'form', '長編小説', 0],
      ]);

      // Rewrites every book_genres partition with [edit] applied to its rows.
      void rewrite(
        List<Map<String, dynamic>> Function(List<Map<String, dynamic>>) edit,
      ) {
        for (final part in optionalCatalogTables['book_genres']!.parts.split(
          '',
        )) {
          final path = 'book_genres/$part.json';
          final file = File('${snapshot.path}/$path');
          final rows = (jsonDecode(file.readAsStringSync()) as List)
              .cast<Map<String, dynamic>>();
          file.writeAsStringSync(jsonEncode(edit(rows)));
          _reinventory(snapshot, path);
        }
      }

      final originals = {
        for (final part in optionalCatalogTables['book_genres']!.parts.split(
          '',
        ))
          part: File(
            '${snapshot.path}/book_genres/$part.json',
          ).readAsBytesSync(),
      };
      void restore() {
        for (final MapEntry(key: part, value: bytes) in originals.entries) {
          File(
            '${snapshot.path}/book_genres/$part.json',
          ).writeAsBytesSync(bytes);
          _reinventory(snapshot, 'book_genres/$part.json');
        }
      }

      // A form cannot be the primary genre.
      rewrite(
        (rows) => [
          for (final row in rows)
            if (row['book_id'] == 'pride')
              {...row, 'is_primary': row['genre_id'] == 'novel' ? 1 : 0}
            else
              row,
        ],
      );
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsFormatException);
      restore();
      // A work has one form.
      rewrite(
        (rows) => [
          ...rows,
          if (rows.any((row) => row['book_id'] == 'pride'))
            {'book_id': 'pride', 'genre_id': 'short_stories', 'is_primary': 0},
        ],
      );
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsFormatException);
      // The installed catalog keeps its valid assignments.
      expect(assignments(), hasLength(4));
    },
  );

  test('a book is the work it was acquired as or names exactly', () async {
    CatalogIdentity ids(List<String> identifiers) =>
        (acquisition: null, identifiers: identifiers);
    CatalogIdentity acquired(
      String source,
      String edition,
      String work, [
      List<String> identifiers = const [],
    ]) => (
      acquisition: (sourceId: source, editionId: edition, bookId: work),
      identifiers: identifiers,
    );
    final books = [
      ids(['http://www.gutenberg.org/1342']),
      ids(['https://www.gutenberg.org/ebooks/42671']),
      // Another work's number begins with 1342, and 134 begins it.
      ids(['http://www.gutenberg.org/13420']),
      ids(['http://www.gutenberg.org/9999']),
      ids([
        'url:https://standardebooks.org/ebooks/jane-austen/pride-and-prejudice',
      ]),
      ids([
        'https://standardebooks.org/ebooks/jane-austen/pride-and-prejudice',
      ]),
      ids(['https://standardebooks.org/ebooks/jane-austen']),
      ids(['http://www.aozora.gr.jp/cards/000148/card789.html']),
      // Two identifiers of one work match it; of two works, neither.
      ids([
        'http://www.gutenberg.org/1342',
        'https://standardebooks.org/ebooks/jane-austen/pride-and-prejudice',
      ]),
      ids([
        'http://www.gutenberg.org/1342',
        'https://standardebooks.org/ebooks/jane-austen/emma',
      ]),
      ids([
        'urn:uuid:1342',
        'Pride and Prejudice',
        'gutenberg:1342',
        ' http://www.gutenberg.org/01342',
      ]),
      // A refiled edition is its new work; a dropped edition is the work it
      // was acquired as while that is listed, and else what it names.
      acquired('gutenberg', '5:epub.images', 'kept'),
      acquired('gutenberg', 'gone', 'kept', ['http://www.gutenberg.org/1342']),
      acquired('gutenberg', 'gone', 'gone', ['http://www.gutenberg.org/134']),
      acquired('gutenberg', '1342:epub.images', 'pride', [
        'https://standardebooks.org/ebooks/jane-austen/emma',
      ]),
      // A dropped Gutenberg variant is its ebook number's work now, as the
      // same package imported is.
      acquired('gutenberg', '77:images', 'pride', [
        'http://www.gutenberg.org/77',
      ]),
      ids(['http://www.gutenberg.org/77']),
    ];
    expect(await client.works(books), List.filled(books.length, null));
    _worksFixture('${root.path}/device/catalog/catalog.sqlite3');
    expect(await client.works(books), [
      'pride',
      'pride',
      'other',
      null,
      'pride',
      'pride',
      null,
      'cat',
      'pride',
      null,
      null,
      'moved',
      'kept',
      'other',
      'pride',
      'split',
      'split',
    ]);
    expect(await client.works(const []), isEmpty);
    // Genres first with the primary first, then audiences, then the form.
    final facts = await client.workFacts([
      ids(['http://www.gutenberg.org/1342']),
      ids(['http://www.aozora.gr.jp/cards/000148/card789.html']),
      ids(['urn:isbn:0']),
    ]);
    final genres = [for (final work in facts!) work?.genres];
    expect(genres.first?.bookId, 'pride');
    expect(genres.first?.ids, [
      'romance',
      'literary',
      'humor',
      'children',
      'novel',
    ]);
    expect(genres.first?.kinds, [
      'genre',
      'genre',
      'genre',
      'audience',
      'form',
    ]);
    expect(genres.first?.primary, 'romance');
    // A work with no values, and a book that is no work, have none.
    expect(genres.skip(1), [null, null]);
    // The work's series (RFD 24), in name order, with a position only where
    // the catalog gives one.
    expect(facts.first?.series?.bookId, 'pride');
    expect(facts.first?.series?.series, [
      (name: 'Austen novels', position: 2),
      (name: 'Classics', position: null),
    ]);
    expect(facts[1]?.series, isNull);
    expect(facts[2], isNull);
    // A catalog that names no primary genre has none: the genres keep
    // taxonomy order and none is promoted.
    final unranked = (await client.workFacts([books[12]]))!.single!.genres!;
    expect(
      [unranked.bookId, unranked.ids, unranked.primary],
      [
        'kept',
        ['literary', 'humor'],
        null,
      ],
    );
    File('${root.path}/device/catalog/catalog.sqlite3').deleteSync();
    expect(await client.workFacts([ids([])]), isNull);
  });

  test('a version 4 catalog installed before genres stays readable', () async {
    expect(await client.refresh(), CatalogRefresh.installed);
    final db = sqlite3.open('${root.path}/device/catalog/catalog.sqlite3');
    db.execute('''DROP TABLE book_genres; DROP TABLE genres;
        PRAGMA user_version = 4''');
    db.close();
    expect((await client.search(query: 'Pride')).single.id, 'pride');
    final pride = (await client.book('pride'))!;
    expect(pride.summary, 'Courtship, at length.');
    expect(pride.genres, isEmpty);
    final facets = await client.facets();
    expect(facets.books, 3);
    expect(facets.values, isEmpty);
    expect(await client.taxonomy(), isEmpty);
    expect(await client.search(genres: ['literary']), isEmpty);
  });

  test('genre filters match any value of a kind and every kind', () async {
    expect(await client.refresh(), CatalogRefresh.installed);
    Future<List<String>> ids(List<String> genres, {String query = ''}) async =>
        [
          for (final book in await client.search(query: query, genres: genres))
            book.id,
        ];
    expect(await ids(['romance']), ['pride']);
    expect(await ids(['literary', 'romance']), ['pride', 'cat']);
    expect(await ids(['literary', 'novel']), ['pride']);
    expect(await ids(['literary'], query: '吾輩'), ['cat']);
    // A value the catalog no longer has matches nothing.
    expect(await ids(['romance', 'retired']), isEmpty);

    // A kind's own choices do not narrow its counts; other kinds' do.
    String counts(CatalogFacets facets) => [
      facets.books,
      for (final value in facets.values) '${value.id}:${value.books}',
    ].join(' ');
    expect(counts(await client.facets()), '3 literary:2 romance:1 novel:1');
    expect(
      counts(await client.facets(genres: ['romance'])),
      '1 literary:2 romance:1 novel:1',
    );
    expect(
      counts(await client.facets(genres: ['novel'])),
      '1 literary:1 romance:1 novel:1',
    );
    expect(counts(await client.facets(query: '吾輩')), '1 literary:1');
    // A chosen value without books in scope is not offered.
    expect(counts(await client.facets(query: '吾輩', genres: ['novel'])), '0');
    expect(
      [for (final value in await client.taxonomy()) value.id],
      ['literary', 'romance', 'children', 'novel', 'short_stories'],
    );
    expect((await client.facets()).values.first, (
      id: 'literary',
      kind: 'genre',
      labelEn: 'Literary fiction',
      labelJa: '純文学',
      books: 2,
    ));
  });

  test('adult books are left out unless asked for', () async {
    expect(await client.refresh(), CatalogRefresh.installed);
    final db = sqlite3.open('${root.path}/device/catalog/catalog.sqlite3');
    db.execute('''INSERT INTO genres VALUES
        ('adult', 'audience', 'Adult', '成人向け', 5);
      INSERT INTO book_genres VALUES ('cat', 'adult', 0)''');
    db.close();
    Future<List<String>> ids({bool adult = false, String query = ''}) async => [
      for (final book in await client.search(query: query, adult: adult))
        book.id,
    ];
    expect(await ids(), ['symbols', 'pride']);
    expect(await ids(query: '吾輩'), isEmpty);
    expect(await ids(adult: true), ['symbols', 'pride', 'cat']);
    final hidden = await client.facets();
    expect(hidden.books, 2);
    expect([
      for (final value in hidden.values) value.id,
    ], isNot(contains('adult')));
    expect(
      [
        for (final value in (await client.facets(adult: true)).values)
          if (value.id == 'adult') value.books,
      ],
      [1],
    );
    expect((await client.categories()).single.books, 1);
    expect((await client.categories(adult: true)).single.books, 2);
    expect(
      (await client.categoryPreviews(
        categoryIds: ['fiction'],
      ))['fiction']!.map((book) => book.id),
      ['pride'],
    );
    expect(await client.authors(query: '夏目'), isEmpty);
    expect((await client.authors(query: '夏目', adult: true)).single.books, 1);
    // A link names the book, so its page opens either way.
    expect((await client.book('cat'))!.book.id, 'cat');
  });

  test(
    'the kana author index files authors by the row of their reading',
    () async {
      // Readings that sit on either side of a row's edge: voiced kana file
      // under their plain kana, katakana (half-width too) as hiragana, ヴ
      // under あ, and a precomposed voiced kana where its decomposed form is.
      expect(
        [
          for (final reading in [
            'ゴ',
            'ぱ',
            'ヴェ',
            'ゃ',
            'ろ',
            'わ',
            'ん',
            'の',
            'ま',
            'Ａ',
            '',
            'ヷ',
            'ワ\u3099',
            'ヸ',
            'ヹ',
            'ヺ',
            'ｶﾞ',
            'ゕ',
          ])
            catalogKanaRow(reading),
        ],
        [
          CatalogKanaRow.ka,
          CatalogKanaRow.ha,
          CatalogKanaRow.a,
          CatalogKanaRow.ya,
          CatalogKanaRow.ra,
          CatalogKanaRow.wa,
          CatalogKanaRow.wa,
          CatalogKanaRow.na,
          CatalogKanaRow.ma,
          CatalogKanaRow.other,
          CatalogKanaRow.other,
          CatalogKanaRow.wa,
          CatalogKanaRow.wa,
          CatalogKanaRow.wa,
          CatalogKanaRow.wa,
          CatalogKanaRow.wa,
          CatalogKanaRow.ka,
          CatalogKanaRow.ka,
        ],
      );
      expect(await client.kanaAuthors(CatalogKanaRow.na), isEmpty);
      expect(await client.kanaOrthographies(), isEmpty);
      expect(await client.refresh(), CatalogRefresh.installed);
      final db = sqlite3.open('${root.path}/device/catalog/catalog.sqlite3');
      String edition(String id, String book, String label, int order) =>
          "('aozora', '$id', '$book', 'T', '$label', $order, 'ja', "
          "'https://www.aozora.gr.jp/$id', 'R', "
          "'https://www.aozora.gr.jp/$id.html', 'xhtml', NULL, NULL)";
      db.execute('''INSERT INTO authors VALUES
        ('goto', '後藤 宙外', 'ごとうちゅうがい', 'ごとうちゅうがい'),
        ('kawai', '河井 酔茗', 'かわいすいめい', 'かわいすいめい'),
        ('poe', 'ポー エドガー・アラン', 'ぽーえどがーあらん', 'ポーエドガー・アラン'),
        ('verne', 'ヴェルヌ ジュール', 'うえるぬじゆーる', 'ヴェルヌジュール'),
        ('latin', 'Ａ', 'ａ', 'Ａ'),
        ('zulu', 'Zulu', 'Zulu', 'Zulu'), ('beta', 'beta', 'beta', 'beta'),
        ('blank', '名', '名', '');
      INSERT INTO books VALUES ('g1', 'G1'), ('g2', 'G2'), ('k1', 'K1'),
        ('p1', 'P1'), ('v1', 'V1'), ('l1', 'L1'), ('z1', 'Z1'), ('b1', 'B1'),
        ('n1', 'N1');
      INSERT INTO book_authors VALUES ('g1', 'goto', 0), ('g2', 'goto', 0),
        ('k1', 'kawai', 0), ('p1', 'poe', 0), ('v1', 'verne', 0),
        ('l1', 'latin', 0), ('z1', 'zulu', 0), ('b1', 'beta', 0),
        ('n1', 'blank', 0);
      INSERT INTO editions VALUES ${[edition('g1', 'g1', '旧字旧仮名', 0), edition('g2a', 'g2', '新字新仮名', 0), edition('g2b', 'g2', '旧字旧仮名', 1), edition('k1', 'k1', '旧字旧仮名', 0), edition('p1', 'p1', '新字新仮名', 0), edition('v1', 'v1', '新字旧仮名', 0), edition('l1', 'l1', 'その他', 0), edition('z1', 'z1', 'その他', 0), edition('b1', 'b1', 'その他', 0), edition('n1', 'n1', '旧字新仮名', 0)].join(', ')};
      INSERT INTO genres VALUES ('adult', 'audience', 'Adult', '成人向け', 5);
      INSERT INTO book_genres VALUES ('g1', 'adult', 0)''');
      db.close();
      Future<List<(String, int)>> row(
        CatalogKanaRow row, {
        String? orthography,
        bool adult = true,
        int offset = 0,
      }) async => [
        for (final a in await client.kanaAuthors(
          row,
          orthography: orthography,
          adult: adult,
          offset: offset,
        ))
          (a.id, a.books),
      ];
      // In reading order; an author without a reading, here Austen, is not
      // in the index.
      expect(await row(CatalogKanaRow.ka), [('kawai', 1), ('goto', 2)]);
      expect(await row(CatalogKanaRow.ka, offset: 1), [('goto', 2)]);
      expect(await row(CatalogKanaRow.ha), [('poe', 1)]);
      expect(await row(CatalogKanaRow.a), [('verne', 1)]);
      expect(await row(CatalogKanaRow.na), [('soseki', 1)]);
      // Sort keys compare without case, as the other author lists do; an
      // empty reading is no reading.
      expect(await row(CatalogKanaRow.other), [
        ('beta', 1),
        ('zulu', 1),
        ('latin', 1),
      ]);
      expect(await row(CatalogKanaRow.wa), isEmpty);
      // An orthography counts only the books with an edition in it, and
      // leaves out authors with none.
      expect(await row(CatalogKanaRow.ka, orthography: '新字新仮名'), [('goto', 1)]);
      expect(await row(CatalogKanaRow.ka, orthography: '旧字旧仮名'), [
        ('kawai', 1),
        ('goto', 2),
      ]);
      expect(
        [
          for (final a in await client.kanaAuthors(CatalogKanaRow.ka, limit: 1))
            a.id,
        ],
        ['kawai'],
      );
      // Adult books are left out unless asked for, and by default.
      expect(
        [
          for (final a in await client.kanaAuthors(CatalogKanaRow.ka))
            (a.id, a.books),
        ],
        [('kawai', 1), ('goto', 1)],
      );
      expect(await row(CatalogKanaRow.ka, adult: false), [
        ('kawai', 1),
        ('goto', 1),
      ]);
      // Aozora's order, modern spelling first and その他 last, not the
      // labels' code point order; the translation's label, whose author has
      // no reading, is not an orthography, nor is 旧字新仮名, held only by an
      // author whose reading is empty.
      expect(await client.kanaOrthographies(), [
        '新字新仮名',
        '新字旧仮名',
        '旧字旧仮名',
        'その他',
      ]);
    },
  );

  test(
    'a catalog from an earlier database version is replaced without waiting a day',
    () async {
      await client.refresh();
      final file = File('${client.directory}/catalog.sqlite3');
      final db = sqlite3.open(file.path);
      try {
        // Version 3 indexed only a work's own title, not those of editions
        // titled apart from it.
        db.execute('PRAGMA user_version = 3');
        db.execute('''UPDATE catalog_search SET title = 'pride and prejudice'
          WHERE rowid = (SELECT rowid FROM books WHERE id = 'pride')''');
      } finally {
        db.close();
      }
      // It stays readable until the refresh replaces it.
      expect((await client.search(query: 'Austen')).single.id, 'pride');
      expect(await client.search(query: '高慢と偏見'), isEmpty);
      // The previous version recorded its attempt under its own name.
      File(
        '${client.directory}/checked-at-v$catalogDatabaseVersion',
      ).renameSync('${client.directory}/checked-at-v3');
      now = now.add(const Duration(hours: 1));
      // The snapshot is unchanged, but the installed index is rebuilt.
      expect(await client.refresh(), CatalogRefresh.installed);
      expect((await client.book('pride'))!.readingEase, 69);
      expect((await client.search(query: '高慢と偏見')).single.id, 'pride');
      expect(await client.refresh(), CatalogRefresh.notDue);
    },
  );

  test(
    'refresh repairs a corrupt or incompatible public cache using a validated replacement',
    () async {
      await client.refresh();
      final file = File('${client.directory}/catalog.sqlite3');
      for (final damage in ['bytes', 'version', 'metadata', 'search-page']) {
        now = now.add(const Duration(days: 1));
        if (damage == 'bytes') {
          file.writeAsBytesSync([1, 2, 3, 4]);
        } else {
          final db = sqlite3.open(file.path);
          int? searchPage;
          final pageSize =
              db.select('PRAGMA page_size').single.values.single as int;
          try {
            if (damage == 'search-page') {
              searchPage =
                  db
                          .select(
                            "SELECT rootpage FROM sqlite_schema WHERE name='catalog_search_data'",
                          )
                          .single['rootpage']
                      as int;
            } else {
              db.execute(
                damage == 'version'
                    ? 'PRAGMA user_version = 999'
                    : 'DELETE FROM catalog_metadata',
              );
            }
          } finally {
            db.close();
          }
          if (searchPage != null) {
            final bytes = file.readAsBytesSync();
            bytes[(searchPage - 1) * pageSize] = 0;
            file.writeAsBytesSync(bytes);
            await expectLater(
              client.search(query: 'Pride'),
              throwsA(isA<SqliteException>()),
            );
          }
        }
        final damaged = file.readAsBytesSync();
        final partition = File('${snapshot.path}/books/0.json');
        final valid = partition.readAsBytesSync();
        partition.writeAsStringSync('invalid');
        await expectLater(client.refresh(), throwsA(isA<FormatException>()));
        expect(file.readAsBytesSync(), damaged);
        partition.writeAsBytesSync(valid);
        now = now.add(const Duration(days: 1));
        final before = requests.length;
        expect(await client.refresh(), CatalogRefresh.installed);
        expect(requests.length - before, _files);
        expect((await client.search(query: 'Pride')).single.id, 'pride');
      }
    },
  );

  test(
    'verified bytes with invalid relationships or inventory counts cannot replace installed data',
    () async {
      await client.refresh();
      final original = File(
        '${client.directory}/catalog.sqlite3',
      ).readAsBytesSync();
      final authors = File('${snapshot.path}/authors/0.json');
      final before = authors.readAsBytesSync();
      authors.writeAsStringSync('[]');
      _reinventory(snapshot, 'authors/0.json');
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsA(isA<SqliteException>()));
      expect(
        File('${client.directory}/catalog.sqlite3').readAsBytesSync(),
        original,
      );
      authors.writeAsBytesSync(before);
      _reinventory(snapshot, 'authors/0.json');
      final manifest = _manifest(snapshot);
      (manifest['sourceCounts'] as Map)['gutenberg'] = 100;
      _writeManifest(snapshot, manifest);
      now = now.add(const Duration(days: 1));
      await expectLater(client.refresh(), throwsA(isA<FormatException>()));
      expect(
        File('${client.directory}/catalog.sqlite3').readAsBytesSync(),
        original,
      );
    },
  );

  test(
    'shutdown cancels a blocked download and leaves personal and catalog data alone',
    () async {
      await client.refresh();
      final original = File(
        '${client.directory}/catalog.sqlite3',
      ).readAsBytesSync();
      final personal = File('${root.path}/device/library.sqlite3')
        ..writeAsStringSync('personal data');
      now = now.add(const Duration(days: 1));
      final started = Completer<void>();
      final release = Completer<void>();
      respond = (request) async {
        started.complete();
        await release.future;
        await request.response.close();
      };
      final refreshing = client.refresh();
      final failed = expectLater(refreshing, throwsA(isA<CoreException>()));
      await started.future;
      final competing = CatalogClient(
        '${client.directory}/.',
        userAgent: client.userAgent,
        snapshot: client.snapshot,
        clock: () => now,
      );
      // A second owner in the same process must not sweep the active staging
      // directory (POSIX permits that process to take its own lock again).
      await expectLater(competing.refresh(), throwsStateError);
      expect(
        Directory(client.directory).listSync().whereType<Directory>(),
        hasLength(1),
      );
      expect((await competing.search(query: 'Austen')).single.id, 'pride');
      await competing.close();
      await client.close();
      await failed;
      release.complete();
      expect(() => client.search(), throwsStateError);
      expect(
        File('${client.directory}/catalog.sqlite3').readAsBytesSync(),
        original,
      );
      expect(personal.readAsStringSync(), 'personal data');
      expect(
        Directory(client.directory).listSync().whereType<Directory>(),
        isEmpty,
      );
    },
  );

  test(
    'a refresh another process holds keeps its staging, also from a newer client',
    () async {
      await client.refresh();
      now = now.add(const Duration(days: 1));
      final active = Directory('${client.directory}/.staging-other')
        ..createSync();
      final script = File('${root.path}/hold_lock.dart')
        ..writeAsStringSync('''
import 'dart:io';
Future<void> main(List<String> args) async {
  final lock = await File(args.single).open(mode: FileMode.append);
  await lock.lock(FileLock.exclusive);
  stdout.writeln('locked');
  await stdin.drain<void>();
}
''');
      final process = await Process.start(Platform.resolvedExecutable, [
        script.path,
        '${client.directory}/refresh.lock',
      ]);
      addTearDown(process.kill);
      expect(
        await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first,
        'locked',
      );
      await expectLater(client.refresh(), throwsA(isA<FileSystemException>()));
      expect(active.existsSync(), isTrue);
    },
  );

  test(
    'next use cleans interrupted staging without discarding the installed catalog',
    () async {
      await client.refresh();
      final interrupted = Directory('${client.directory}/.staging-interrupted')
        ..createSync();
      File(
        '${interrupted.path}/incomplete.sqlite3',
      ).writeAsStringSync('partial data');
      expect(await client.refresh(), CatalogRefresh.notDue);
      expect(interrupted.existsSync(), isFalse);
      expect((await client.search(query: 'Austen')).single.id, 'pride');
    },
  );
}

/// Published files plus the manifest.
final _files =
    1 +
    [
      ...catalogTables.values,
      ...optionalCatalogTables.values,
    ].fold(0, (n, table) => n + table.parts.length);

void _worksFixture(String path) {
  Directory(File(path).parent.path).createSync(recursive: true);
  final db = sqlite3.open(path);
  try {
    db.execute(catalogSchema);
    String edition(String source, String id, String work, String url) =>
        "('$source', '$id', '$work', 'T', 'V', "
        "(SELECT count(*) FROM editions WHERE book_id='$work'), 'en', "
        "'$url', 'R', 'https://example.org/f', 'epub', NULL, NULL)";
    db.execute('''INSERT INTO sources VALUES
      ('gutenberg', 'G', 'https://www.gutenberg.org', NULL, NULL),
      ('standardebooks', 'S', 'https://standardebooks.org', NULL, NULL),
      ('aozora', 'A', 'https://www.aozora.gr.jp', NULL, NULL);
      INSERT INTO books VALUES ('pride', 'P'), ('other', 'P'), ('moved', 'M'),
        ('kept', 'K'), ('cat', 'C'), ('split', 'S');
      INSERT INTO genres VALUES ('novel', 'form', 'Novel', '長編小説', 0),
        ('children', 'audience', 'Children', '児童', 1),
        ('literary', 'genre', 'Literary', '純文学', 2),
        ('romance', 'genre', 'Romance', '恋愛', 3),
        ('humor', 'genre', 'Humor', 'ユーモア', 4);
      INSERT INTO book_genres VALUES ('pride', 'novel', 0),
        ('pride', 'children', 0), ('pride', 'literary', 0),
        ('pride', 'romance', 1), ('pride', 'humor', 0),
        ('kept', 'humor', 0), ('kept', 'literary', 0);
      INSERT INTO book_series VALUES ('pride', 'Classics', NULL),
        ('pride', 'Austen novels', 2);''');
    for (final row in [
      edition(
        'gutenberg',
        '1342:epub.images',
        'pride',
        'https://www.gutenberg.org/ebooks/1342',
      ),
      edition(
        'gutenberg',
        '1342:epub.noimages',
        'pride',
        'https://www.gutenberg.org/ebooks/1342',
      ),
      // A joined record keeps its own ebook number.
      edition(
        'gutenberg',
        '42671:epub.images',
        'pride',
        'https://www.gutenberg.org/ebooks/42671',
      ),
      edition(
        'gutenberg',
        '13420:epub.images',
        'other',
        'https://www.gutenberg.org/ebooks/13420',
      ),
      edition(
        'gutenberg',
        '134:epub.images',
        'other',
        'https://www.gutenberg.org/ebooks/134',
      ),
      edition(
        'standardebooks',
        'jane-austen/pride-and-prejudice',
        'pride',
        'https://standardebooks.org/ebooks/jane-austen/pride-and-prejudice',
      ),
      edition(
        'standardebooks',
        'jane-austen/emma',
        'other',
        'https://standardebooks.org/ebooks/jane-austen/emma',
      ),
      edition(
        'aozora',
        '789',
        'cat',
        'https://www.aozora.gr.jp/cards/000148/card789.html',
      ),
      edition(
        'gutenberg',
        '5:epub.images',
        'moved',
        'https://www.gutenberg.org/ebooks/5',
      ),
      // A record split off its work keeps one variant under its own.
      edition(
        'gutenberg',
        '77:noimages',
        'split',
        'https://www.gutenberg.org/ebooks/77',
      ),
    ]) {
      db.execute('INSERT INTO editions VALUES $row');
    }
  } finally {
    db.close();
  }
}

void _fixture(Directory root, Directory snapshot) {
  final db = sqlite3.open('${root.path}/upstream.sqlite3');
  try {
    db.execute(catalogSchema);
    db.execute(
      '''INSERT INTO sources VALUES
      ('gutenberg', 'Project Gutenberg', 'https://www.gutenberg.org', NULL, NULL),
      ('aozora', '青空文庫', 'https://www.aozora.gr.jp', 'Aozora catalog CC BY 4.0', 'https://example.org/support');
      INSERT INTO books VALUES ('pride', 'Pride and Prejudice'), ('cat', '吾輩は猫である'),
        ('symbols', '100%_ "or" Straße');
      INSERT INTO authors VALUES ('austen', 'Austen, Jane', 'Austen', NULL),
        ('soseki', '夏目漱石', '夏目', 'なつめ');
      INSERT INTO book_authors VALUES ('pride', 'austen', 0), ('cat', 'soseki', 0);
      INSERT INTO author_details VALUES ('austen', 'Jane Austen', 1775, 1817);
      INSERT INTO book_details VALUES ('pride', 'Courtship, at length.', 69,
        'A novel.

Of manners.', 121533, '2022-01-01', 'aozora'),
        ('cat', NULL, -13, NULL, NULL, NULL, NULL);
      INSERT INTO book_series VALUES ('pride', 'Austen novels', 2), ('pride', 'Classics', NULL);
      INSERT INTO genres VALUES ('romance', 'genre', 'Romance', '恋愛', 1),
        ('literary', 'genre', 'Literary fiction', '純文学', 0),
        ('children', 'audience', 'Children', '児童', 2),
        ('novel', 'form', 'Novel', '長編小説', 3),
        ('short_stories', 'form', 'Short stories', '短編・短編集', 4);
      INSERT INTO book_genres VALUES ('pride', 'romance', 1), ('pride', 'literary', 0),
        ('pride', 'novel', 0), ('cat', 'literary', 1);
      INSERT INTO subjects VALUES ('love', 'Love stories');
      INSERT INTO book_subjects VALUES ('pride', 'love');
      INSERT INTO categories VALUES ('fiction', 'Fiction');
      INSERT INTO book_categories VALUES ('pride', 'fiction'), ('cat', 'fiction');
      INSERT INTO editions VALUES
        ('gutenberg', '1342', 'pride', 'Pride and Prejudice', 'Edited by R. W. Chapman · With images', 0, 'en',
         'https://www.gutenberg.org/ebooks/1342', 'Public domain in the USA',
         'https://www.gutenberg.org/ebooks/1342.epub3.images', 'epub', 12345, NULL),
        ('aozora', 'translation', 'pride', '高慢と偏見', 'Japanese translation', 1, 'ja',
         'https://www.aozora.gr.jp/translation', 'Public domain in Japan',
         'https://www.aozora.gr.jp/translation.html', 'xhtml', NULL, NULL),
        ('aozora', 'cat', 'cat', '吾輩は猫である', '新字新仮名', 0, 'ja',
         'https://www.aozora.gr.jp/cat', 'Public domain in Japan',
         'https://www.aozora.gr.jp/cat.html', 'xhtml', NULL, '$_cover'),
        ('gutenberg', 'symbols', 'symbols', 'Symbols', 'With Hermann Weyl · With images', 0, 'de',
         'https://www.gutenberg.org/ebooks/1', 'Public domain in the USA',
         'https://www.gutenberg.org/ebooks/1.epub3.images', 'epub', NULL, NULL);''',
    );
  } finally {
    db.close();
  }
  final thumbnails = Directory('${root.path}/thumbnails')..createSync();
  File('${thumbnails.path}/${_cover.substring(11)}').writeAsBytesSync([1, 2]);
  exportCatalogJson(
    '${root.path}/upstream.sqlite3',
    snapshot.path,
    thumbnails: thumbnails.path,
  );
}

final _cover = 'thumbnails/${'c' * 40}.jpg';

Map<String, dynamic> _manifest(Directory snapshot) =>
    jsonDecode(File('${snapshot.path}/manifest.json').readAsStringSync())
        as Map<String, dynamic>;

void _writeManifest(Directory snapshot, Map<String, dynamic> manifest) => File(
  '${snapshot.path}/manifest.json',
).writeAsStringSync(jsonEncode(manifest));

void _reinventory(Directory snapshot, String path) {
  final manifest = _manifest(snapshot);
  final bytes = File('${snapshot.path}/$path').readAsBytesSync();
  (manifest['files'] as Map)[path] = {
    'sizeBytes': bytes.length,
    'sha256': sha256.convert(bytes).toString(),
  };
  _writeManifest(snapshot, manifest);
}
