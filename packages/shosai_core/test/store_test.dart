import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shosai_core/shosai_core.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:test/test.dart';

import 'support/temp_store.dart';

const _testMigrations = [
  Migration(
    1,
    'notes',
    'CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT;',
  ),
];

void main() {
  test(
    'opening creates parent directories and configures the connection',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/nested/data/library.sqlite3';

      final store = await Store.open(path);
      addTearDown(store.close);

      expect(File(path).existsSync(), isTrue);
      expect(store.schemaVersion, schemaMigrations.last.version);
      final pragmas = await store.read(
        (db) => [
          db.select('PRAGMA journal_mode').first.columnAt(0),
          db.select('PRAGMA foreign_keys').first.columnAt(0),
          db.select('PRAGMA application_id').first.columnAt(0),
          db.select('PRAGMA user_version').first.columnAt(0),
        ],
      );
      expect(pragmas, [
        'wal',
        1,
        shosaiApplicationId,
        schemaMigrations.last.version,
      ]);
    },
  );

  test('schema 24 upgrades paging generation without losing sources', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final migrations = schemaMigrations.where((m) => m.version <= 24).toList();
    final old = await Store.open(path, migrations: migrations);
    final locations = LibraryLocations(old);
    await locations.connect('test', 'Test');
    // As a scan at schema 24 lists the file.
    await old.transaction(
      (db) => db.execute('''INSERT INTO library_source_files
           (location_id, locator_key, name, size, revision)
           VALUES ('test', 'one', 'One.cbz', 20, 'v1')'''),
    );
    await Preferences(old).set('device.test', 'preserved');
    await old.close();
    final upgraded = await Store.open(path);
    expect(upgraded.schemaVersion, schemaMigrations.last.version);
    expect(await Preferences(upgraded).get('device.test'), 'preserved');
    final page = await LibraryEditions(
      upgraded,
    ).page(sourceLocations: ['test']);
    expect(page.editions.single.displayFile.title, 'One');
    expect(page.snapshot, isNotNull);
    await upgraded.close();
    await expectLater(
      Store.open(path, migrations: migrations),
      throwsA(isA<CoreException>()),
    );
    final reopened = await Store.open(path);
    addTearDown(reopened.close);
    expect(
      (await LibraryEditions(
        reopened,
      ).page(sourceLocations: ['test'])).snapshot,
      page.snapshot,
    );
  });

  test('the schema 30 upgrade keeps the runs merged by hand', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 29).toList(),
    );
    var sequence = 0;
    String hash() => (++sequence).toRadixString(16).padLeft(64, '0');
    String meta({String? volume, String? number, bool? manga}) =>
        PublicationMetadata(
          title: 'T',
          contributors: const ['Ada Lee'],
          comicSeries: 'Star',
          volume: volume,
          comicNumber: number,
          comicManga: manga,
          comicInspected: true,
        ).encode();
    Future<String> book(String title, String metadata) async {
      final h = hash();
      await old.transaction(
        (db) => db.execute(
          '''INSERT INTO books(title, author, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata)
          VALUES (?, 'Ada Lee', 'cbz', ?, 'referenced', ?, ?, 20, ?)''',
          [title, '/b/$h.cbz', '/b/$h.cbz', h, metadata],
        ),
      );
      return h;
    }

    await book('Star v1', meta(volume: '1'));
    final removed = await book('Star v1 removed', meta(volume: '1'));
    final companion = await book(
      'Companion',
      const PublicationMetadata().encode(),
    );
    await book('Star 1', meta(number: '1'));
    await book('Star 2', meta(number: '2'));
    // Run 3: one of its files the reader placed in runless Star and then
    // took out of it again.
    final run3 = await book('Star v3', meta(volume: '3'));
    await book('Star v3 b', meta(volume: '3'));
    // Two unopened files of run 1 in connected storage, one whose digest is
    // known and which the reader removed by it. The shelf was never built
    // for the connection: the cache is out of date and out of scope.
    final locations = LibraryLocations(old);
    final generation = await locations.connect('cloud', 'Cloud');
    final removedSource = hash();
    final listed = [
      const LocationEntry(
        key: 'id:a',
        name: 'Star v1 a.cbz',
        isDirectory: false,
        size: 30,
        revision: 'r1',
      ),
      LocationEntry(
        key: 'id:b',
        name: 'Star v1 b.cbz',
        isDirectory: false,
        size: 31,
        revision: 'r1',
        sha256: removedSource,
      ),
      // Listed without a revision, so not known to be the bytes read.
      const LocationEntry(
        key: 'id:c',
        name: 'Star v1 c.cbz',
        isDirectory: false,
        size: 32,
      ),
    ];
    // As a scan at schema 29 lists the files.
    await old.transaction((db) {
      for (final entry in listed) {
        db.execute(
          '''INSERT INTO library_source_files
             (location_id, locator_key, name, size, revision, content_hash)
             VALUES ('cloud', ?, ?, ?, ?, ?)''',
          [entry.key, entry.name, entry.size, entry.revision, entry.sha256],
        );
      }
      db.execute("INSERT INTO series_listings VALUES ('cloud', 1)");
    });
    for (final entry in listed) {
      await locations.savePreview(
        'cloud',
        generation,
        entry,
        BookMetadata(
          publication: PublicationMetadata.decode(meta(volume: '1')),
        ),
        comicPreview: 1,
      );
    }
    final run1 = jsonEncode([
      'comicinfo',
      'star',
      ['ada lee'],
      '1',
    ]);
    final runless = jsonEncode([
      'comicinfo',
      'star',
      ['ada lee'],
      '',
    ]);
    String moon(String run) => jsonEncode([
      'comicinfo',
      'moon',
      ['bo'],
      run,
    ]);
    await old.transaction((db) {
      db.execute('INSERT INTO series_file_corrections VALUES (?, ?, 1, 4)', [
        'hash:$run3',
        runless,
      ]);
      // Runs 1 and 2 of another name merged, then the result merged into a
      // series the reader named: v29 kept only the flattened aliases.
      for (final run in ['1', '2']) {
        db.execute('INSERT INTO series_aliases VALUES (?, ?)', [
          moon(run),
          'manual:m',
        ]);
      }
      db.execute('INSERT INTO series_file_corrections VALUES (?, ?, 0, 1)', [
        'hash:$companion',
        run1,
      ]);
      for (final key in ['hash:$removed', 'hash:$removedSource']) {
        db.execute('INSERT INTO series_file_corrections VALUES (?, ?, 1, 2)', [
          key,
          run1,
        ]);
      }
    });
    await old.close();

    final store = await Store.open(path);
    addTearDown(store.close);
    final shelf = LibraryEditions(store);
    Future<List<int>> counts() async => [
      for (final s in (await shelf.page(
        sourceLocations: ['cloud'],
        groupSeries: true,
      )).series.values)
        s.memberCount,
    ]..sort();
    expect(await counts(), [2, 2, 4]);
    expect(
      await store.read(
        (db) => {
          for (final row in db.select(
            'SELECT identity FROM series_runs_joined',
          ))
            row.columnAt(0) as String,
        },
      ),
      {moon('1'), moon('2')},
    );
    // Removing the run 3 file from runless Star again keeps it in run 3:
    // the earlier removal kept ComicInfo out of runless Star by the run
    // only, never out of the run.
    final run3Series = jsonEncode([
      'comicinfo',
      'star',
      ['ada lee'],
      '3',
    ]);
    Future<int> inRun3() async => (await shelf.page(
      sourceLocations: ['cloud'],
      seriesId: run3Series,
    )).editions.length;
    expect(await inRun3(), 2);
    await shelf.removeFromSeries(runless, ['hash:$run3']);
    expect(await inRun3(), 2);
  });

  test('the schema 44 upgrade marks nothing New in an existing library, and '
      'a connection without a kept listing scans first', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 43).toList(),
    );
    await old.transaction((db) {
      db.execute(
        "INSERT INTO library_locations (id, label) VALUES ('scanned', 'A'), "
        "('empty', 'B'), ('fresh', 'C')",
      );
      db.execute(
        '''INSERT INTO library_source_files (location_id, locator_key, name)
           VALUES ('scanned', 'id:a', 'a.epub')''',
      );
      // A completed scan that listed nothing, which nothing tells from a
      // folder chosen and not yet scanned.
      db.execute("INSERT INTO series_listings VALUES ('empty', 1)");
      // Never scanned: an admission alone says nothing of the folder.
      db.execute(
        '''INSERT INTO books (title, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES ('T', 'epub', '/b.epub', 'referenced', '/b.epub', ?, 1)''',
        ['ab' * 32],
      );
      db.execute(
        '''INSERT INTO library_source_admissions
             (location_id, locator_key, content_hash) VALUES ('fresh', 'k', ?)''',
        ['ab' * 32],
      );
    });
    await old.close();
    final store = await Store.open(path);
    addTearDown(store.close);
    final locations = LibraryLocations(store);
    final entry = LocationEntry(
      key: 'id:b',
      name: 'b.epub',
      isDirectory: false,
      size: 1,
      revision: 'r1',
    );
    for (final id in ['scanned', 'empty', 'fresh']) {
      await locations.scan(id, 1, [entry]);
    }
    expect(
      {for (final f in await locations.catalog()) f.locationId: f.isNew},
      {'scanned': true, 'empty': false, 'fresh': false},
    );
  });

  test(
    'the schema 41 upgrade writes earlier removals in the current form',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      final old = await Store.open(
        path,
        migrations: schemaMigrations.where((m) => m.version <= 40).toList(),
      );
      String comic(String name, String run) => jsonEncode([
        'comicinfo',
        name,
        ['ada lee'],
        run,
      ]);
      final star1 = comic('star', '1');
      final moon2 = comic('moon', '2');
      final runless = comic('star', '');
      await old.transaction((db) {
        final insert = db.prepare(
          '''INSERT INTO series_file_corrections (file_key, series_id, removed,
        decided, covers, suppressed, suppressed_comicinfo)
        VALUES (?, ?, ?, ?, ?, ?, NULL)''',
        );
        // Before schema 30: covers only. Of what it covered, the ComicInfo
        // runs were kept out, by ComicInfo.
        insert.execute([
          'hash:a',
          'manual:m',
          1,
          1,
          jsonEncode(['epub3:x', 'manual:m', moon2, runless, star1]),
          null,
        ]);
        // Schemas 30 to 39: what it suppressed, with no source.
        insert.execute([
          'hash:b',
          runless,
          1,
          2,
          jsonEncode([runless]),
          jsonEncode([runless, 'epub3:y']),
        ]);
        // A placement records neither.
        insert.execute(['hash:c', star1, 0, 3, null, null]);
        // No covers recorded: it covers its own series, a ComicInfo run.
        insert.execute(['hash:d', star1, 1, 4, null, null]);
        insert.close();
        // Schema 40: its source is kept as it is.
        db.execute(
          '''INSERT INTO series_file_corrections VALUES
          ('hash:e', ?, 1, 5, ?, ?, '[]')''',
          [
            runless,
            jsonEncode([runless]),
            jsonEncode([runless]),
          ],
        );
      });
      await old.close();

      final store = await Store.open(path);
      addTearDown(store.close);
      final rows = await store.read(
        (db) => {
          for (final row in db.select(
            '''SELECT file_key, suppressed, suppressed_comicinfo
          FROM series_file_corrections''',
          ))
            row.columnAt(0) as String: (row.columnAt(1), row.columnAt(2)),
        },
      );
      expect(rows, {
        'hash:a': (jsonEncode([moon2, star1]), jsonEncode([moon2, star1])),
        'hash:b': (
          jsonEncode([runless, 'epub3:y']),
          jsonEncode([runless, 'epub3:y']),
        ),
        'hash:c': (null, null),
        'hash:d': (jsonEncode([star1]), jsonEncode([star1])),
        'hash:e': (jsonEncode([runless]), '[]'),
      });
    },
  );

  test('the schema 40 upgrade drops series moves and keeps names given to '
      'each part of a joined series', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 39).toList(),
    );
    await old.transaction((db) {
      for (final (title, number) in [('Star 1', '1'), ('Star 2', '2')]) {
        final h = number.padLeft(64, '0');
        db.execute(
          '''INSERT INTO books(title, author, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata)
          VALUES (?, 'Ada Lee', 'cbz', ?, 'referenced', ?, ?, 20, ?)''',
          [
            title,
            '/b/$h.cbz',
            '/b/$h.cbz',
            h,
            PublicationMetadata(
              title: title,
              contributors: const ['Ada Lee'],
              comicSeries: 'Star',
              comicNumber: number,
              comicInspected: true,
            ).encode(),
          ],
        );
      }
      final star = jsonEncode([
        'comicinfo',
        'star',
        ['ada lee'],
        '',
      ]);
      // A name given to a series joined of two parts, on each of them.
      for (final part in [star, 'manual:m']) {
        db.execute(
          '''INSERT INTO series_given_names VALUES (?, 'North', 'north', ?,
          '2026-12-01T00:00:00.000Z')''',
          [
            part,
            jsonEncode(['manual:m', star]),
          ],
        );
      }
      db.execute('INSERT INTO series_parts VALUES (?, ?)', ['manual:m', star]);
      db.execute("INSERT INTO series_premove_files VALUES ('hash:x')");
    });
    await old.close();

    final store = await Store.open(path);
    addTearDown(store.close);
    final names = await store.read(
      (db) => {
        for (final row in db.select(
          '''SELECT name FROM sqlite_schema WHERE name IN ('series_premove_files',
          'series_premove_digest', 'series_premove_digest_insert',
          'series_moves_undone', 'series_gains', 'series_parts',
          'series_moved_names', 'series_split_kept')''',
        ))
          row.columnAt(0) as String,
      },
    );
    expect(names, isEmpty);
    final shelf = LibraryEditions(store);
    final series = (await shelf.page(
      sources: [],
      groupSeries: true,
    )).series.values.single;
    expect((series.name, series.named, series.memberCount), ('North', true, 2));
    // A name written now is the series' own.
    await shelf.renameSeries(await shelf.seriesNaming(series.id), 'South');
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.single.name,
      'South',
    );
  });

  test('schema 28 series chapters are derived again on upgrade', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 28).toList(),
    );
    // Chapters derived under schema 28's correction rule look current.
    await old.transaction(
      (db) => db.execute(
        'UPDATE series_generation SET value = '
        '(SELECT generation FROM edition_page_state)',
      ),
    );
    final current = await old.read(
      (db) => db
          .select(
            'SELECT value = (SELECT generation FROM edition_page_state) '
            'FROM series_generation',
          )
          .single
          .columnAt(0),
    );
    expect(current, 1);
    await old.close();
    final upgraded = await Store.open(path);
    addTearDown(upgraded.close);
    expect(
      await upgraded.read(
        (db) =>
            db.select('SELECT value FROM series_generation').single.columnAt(0),
      ),
      -1,
    );
  });

  test('migrations are idempotent and data survives reopening', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final first = await Store.open(path);
    await first.transaction(
      (db) => db.execute(
        "INSERT INTO preferences (key, value) VALUES ('kept', 'yes')",
      ),
    );
    await first.close();

    final second = await Store.open(path);
    addTearDown(second.close);

    expect(second.schemaVersion, first.schemaVersion);
    expect(await Preferences(second).get('kept'), 'yes');
  });

  test(
    'per-paper fit migration preserves existing positions and defaults',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      final old = await Store.open(
        path,
        migrations: schemaMigrations.where((m) => m.version <= 15).toList(),
      );
      await old.transaction((db) {
        db.execute(
          "INSERT INTO preferences (key, value) VALUES ('reader.pdf_fit', 'fitWidth')",
        );
        db.execute('''INSERT INTO reading_state
        (content_hash, unit, location_offset, zoom, pdf_y, pdf_x)
        VALUES (printf('%064d', 0), 4, 17, 1.5, 28.5, 316.0)''');
      });
      await old.close();
      final upgraded = await Store.open(path);
      addTearDown(upgraded.close);
      expect(await Preferences(upgraded).get('reader.pdf_fit'), 'fitWidth');
      expect(
        await upgraded.read((db) {
          final row = db
              .select(
                'SELECT unit, location_offset, zoom, pdf_y, pdf_x, pdf_fit FROM reading_state',
              )
              .single;
          return [for (var i = 0; i < 6; i++) row.columnAt(i)];
        }),
        [4, 17, 1.5, 28.5, 316.0, null],
      );
    },
  );

  test('the comic migration keeps every book and the rows that reference it', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 21).toList(),
    );
    final hash = 'a' * 64;
    await old.transaction((db) {
      db.execute(
        '''INSERT INTO books (id, title, format, file_path,
            storage_kind, original_path, content_hash, file_size, progress,
            source_folder, protection, protection_checked)
          VALUES (7, 'Kept', 'pdf', '/b.pdf', 'referenced', '/b.pdf', ?, 9,
            0.5, 'Shelf', 'password', 1)''',
        [hash],
      );
      db.execute(
        "INSERT INTO library_locations (id, label) VALUES ('loc', 'Folder')",
      );
      db.execute(
        "INSERT INTO book_locators (content_hash, location_id, locator_key) VALUES (?, 'loc', 'b.pdf')",
        [hash],
      );
      db.execute(
        "INSERT INTO library_source_admissions (location_id, locator_key, content_hash) VALUES ('loc', 'b.pdf', ?)",
        [hash],
      );
      db.execute(
        "INSERT INTO book_file_cache (content_hash, format, size, kept, accessed) VALUES (?, 'pdf', 9, 1, 3)",
        [hash],
      );
      db.execute(
        'INSERT INTO reading_state (content_hash, unit, zoom) VALUES (?, 2, 1)',
        [hash],
      );
      // A removed book's content, which outlives its book row.
      db.execute(
        "INSERT INTO library_removed_contents (content_hash, size, removed_at) VALUES (?, 12, '2026-11-01T00:00:00.000Z')",
        ['b' * 64],
      );
    });
    await old.close();

    final store = await Store.open(path);
    addTearDown(store.close);
    expect(
      await store.read(
        (db) => db
            .select(
              'SELECT content_hash, size, removed_at FROM library_removed_contents',
            )
            .single
            .values,
      ),
      ['b' * 64, 12, '2026-11-01T00:00:00.000Z'],
    );
    int count(Database db, String table) =>
        db.select('SELECT count(*) FROM $table').single.columnAt(0) as int;
    expect(
      await store.read(
        (db) => [
          ...db
              .select(
                'SELECT id, title, progress, source_folder, protection FROM books',
              )
              .single
              .values,
          for (final table in [
            'book_locators',
            'library_source_admissions',
            'book_file_cache',
            'reading_state',
          ])
            count(db, table),
        ],
      ),
      [7, 'Kept', 0.5, 'Shelf', 'password', 1, 1, 1, 1],
    );
    // Comics are admitted, and removing a book still cascades.
    expect(
      await store.transaction((db) {
        db.execute(
          '''INSERT INTO books (title, format, file_path,
              storage_kind, original_path, content_hash, file_size)
            VALUES ('Comic', 'cbz', '/c.cbz', 'referenced', '/c.cbz', ?, 1)''',
          ['c' * 64],
        );
        db.execute('DELETE FROM books WHERE id = 7');
        return [
          count(db, 'books'),
          count(db, 'book_locators'),
          count(db, 'library_source_admissions'),
          count(db, 'book_file_cache'),
        ];
      }),
      [1, 0, 0, 0],
    );
  });

  test('RAR migration preserves existing comics, cache and reading choices', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 22).toList(),
    );
    final hash = 'd' * 64;
    await old.transaction((db) {
      db.execute(
        '''INSERT INTO books (id, title, format, file_path, storage_kind, original_path, content_hash, file_size, progress)
        VALUES (17, 'Kept comic', 'cbz', '/kept.cbz', 'referenced', '/kept.cbz', ?, 99, 0.4)''',
        [hash],
      );
      db.execute(
        '''INSERT INTO book_file_cache (content_hash, format, size, kept, accessed)
        VALUES (?, 'cbz', 99, 1, 8)''',
        [hash],
      );
      db.execute(
        '''INSERT INTO reading_state (content_hash, unit, zoom, right_to_left, two_pages, continuous)
        VALUES (?, 3, 1.2, 1, 0, 1)''',
        [hash],
      );
      db.execute(
        "INSERT INTO library_locations (id, label) VALUES ('shelf', 'Shelf')",
      );
      db.execute(
        "INSERT INTO book_locators (content_hash, location_id, locator_key) VALUES (?, 'shelf', 'kept.cbz')",
        [hash],
      );
    });
    await old.close();
    final store = await Store.open(path);
    addTearDown(store.close);
    expect(
      await store.read(
        (db) => db
            .select('SELECT id, title, format, progress FROM books')
            .single
            .values,
      ),
      [17, 'Kept comic', 'cbz', 0.4],
    );
    expect(
      await store.read(
        (db) => db
            .select('SELECT format, size, kept, accessed FROM book_file_cache')
            .single
            .values,
      ),
      ['cbz', 99, 1, 8],
    );
    expect(
      await store.read(
        (db) => db
            .select(
              'SELECT unit, zoom, right_to_left, two_pages, continuous FROM reading_state',
            )
            .single
            .values,
      ),
      [3, 1.2, 1, 0, 1],
    );
    expect(
      await store.read((db) => db.select('PRAGMA foreign_key_check').length),
      0,
    );
    await store.transaction((db) {
      db.execute(
        '''INSERT INTO books (title, format, file_path, storage_kind, original_path, content_hash, file_size)
        VALUES ('RAR comic', 'cbr', '/new.cbr', 'managed', '/new.cbr', ?, 12)''',
        ['e' * 64],
      );
      db.execute(
        "INSERT INTO book_file_cache (content_hash, format, size, kept, accessed) VALUES (?, 'cbr', 12, 0, 9)",
        ['e' * 64],
      );
      db.execute('DELETE FROM books WHERE id = 17');
    });
    expect(
      await store.read(
        (db) => db.select('SELECT locator_key FROM book_locators'),
      ),
      isEmpty,
    );
    expect(
      await store.read(
        (db) =>
            db.select('SELECT format FROM book_file_cache').single.columnAt(0),
      ),
      'cbr',
    );
  });

  test(
    'schema 46 preserves library records and admits reflowable text',
    () async {
      final path = '${tempDataDirectory().path}/library.sqlite3';
      final old = await Store.open(
        path,
        migrations: schemaMigrations.where((m) => m.version <= 45).toList(),
      );
      await old.transaction((db) {
        db.execute(
          '''INSERT INTO books
          (id, title, format, file_path, storage_kind, original_path, content_hash, file_size, progress)
          VALUES (17, 'Fixture', 'epub', '/old.epub', 'referenced', '/old.epub', ?, 32, 0.4)''',
          ['a' * 64],
        );
        db.execute('INSERT INTO book_file_cache VALUES (?, ?, 32, 1, 9)', [
          'a' * 64,
          'epub',
        ]);
        db.execute('INSERT INTO annotation_documents VALUES (?, ?)', [
          'd' * 36,
          'epub',
        ]);
        db.execute(
          '''INSERT INTO annotation_document_versions
          (id, document_id, format, content_hash, title) VALUES (?, ?, 'epub', ?, 'Fixture')''',
          ['v' * 36, 'd' * 36, 'a' * 64],
        );
        for (final (key, body) in [('z', 'First note'), ('n', 'Second note')]) {
          db.execute(
            '''INSERT INTO annotations
            (id, version_id, format, kind, anchor_version, body, epub_spine_index, epub_scalar_start, created_at)
            VALUES (?, ?, 'epub', 'page', 1, ?, 2, 7, '2026-12-22T00:00:00Z')''',
            [key * 36, 'v' * 36, body],
          );
        }
        db.execute('INSERT INTO hybrid_clock VALUES (1, 293, 2)');
        db.execute(
          '''INSERT INTO added_catalogs
          (id, kind, stamp_ms, stamp_counter, stamp_device, sort_key, sort_ms, sort_counter, sort_device)
          VALUES ('fixture', 'shosai', 293, 1, ?, 'a', 293, 2, ?)''',
          [
            '12345678-1234-1234-1234-123456789abc',
            '12345678-1234-1234-1234-123456789abc',
          ],
        );
      });
      const tables = [
        'books',
        'book_file_cache',
        'annotation_documents',
        'annotation_document_versions',
        'annotations',
        'hybrid_clock',
        'added_catalogs',
      ];
      final before = await old.read(
        (db) => {
          for (final table in tables)
            table: db
                .select('SELECT * FROM $table')
                .map((row) => row.values.toList())
                .toList(),
        },
      );
      expect((await Annotations(old).summary(17)).latest, 'Second note');
      await old.close();
      // Exercise the upgrade with SQLite scanning unordered copies backwards.
      final migration = schemaMigrations.singleWhere((m) => m.version == 46);
      final store = await Store.open(
        path,
        migrations: [
          ...schemaMigrations.where((m) => m.version < 46),
          Migration(
            migration.version,
            migration.name,
            'PRAGMA reverse_unordered_selects = ON;\n${migration.sql}\n'
            'PRAGMA reverse_unordered_selects = OFF;',
            rebuildsReferencedTables: migration.rebuildsReferencedTables,
          ),
        ],
      );
      addTearDown(store.close);
      expect(store.schemaVersion, greaterThanOrEqualTo(46));
      expect((await Annotations(store).summary(17)).latest, 'Second note');
      final after = await store.read(
        (db) => {
          for (final table in tables)
            table: db
                .select('SELECT * FROM $table')
                .map((row) => row.values.toList())
                .toList(),
        },
      );
      expect(after, before);
      await store.transaction((db) {
        for (final (index, format) in ['fb2', 'txt', 'markdown'].indexed) {
          final id = index + 20;
          final hash = id.toRadixString(16).padLeft(64, '0');
          final document = 'd$id'.padRight(36, '0');
          final version = 'v$id'.padRight(36, '0');
          db.execute(
            '''INSERT INTO books
            (id, title, format, file_path, storage_kind, original_path, content_hash, file_size)
            VALUES (?, 'Fixture', ?, ?, 'referenced', ?, ?, 23)''',
            [id, format, '$id.$format', '$id.$format', hash],
          );
          db.execute('INSERT INTO book_file_cache VALUES (?, ?, 23, 0, 12)', [
            hash,
            format,
          ]);
          db.execute('INSERT INTO annotation_documents VALUES (?, ?)', [
            document,
            format,
          ]);
          db.execute(
            '''INSERT INTO annotation_document_versions
            (id, document_id, format, content_hash, title) VALUES (?, ?, ?, ?, 'Fixture')''',
            [version, document, format, hash],
          );
          db.execute(
            '''INSERT INTO annotations
            (id, version_id, format, kind, anchor_version, body, epub_spine_index, epub_scalar_start)
            VALUES (?, ?, ?, 'page', 1, 'New note', 3, 11)''',
            ['n$id'.padRight(36, '0'), version, format],
          );
        }
      });
      for (final (sql, error) in const [
        (
          "UPDATE annotations SET epub_scalar_start = NULL WHERE format = 'txt'",
          'CHECK constraint failed',
        ),
        (
          "UPDATE annotations SET format = 'fb2' WHERE format = 'markdown'",
          'FOREIGN KEY constraint failed',
        ),
      ]) {
        await expectLater(
          store.transaction((db) => db.execute(sql)),
          throwsA(
            isA<CoreException>().having(
              (e) => e.message,
              'message',
              contains(error),
            ),
          ),
        );
      }
      expect(
        await store.read((db) => db.select('PRAGMA foreign_key_check').length),
        0,
      );
      expect(
        await store.read(
          (db) => db.select('PRAGMA integrity_check').single.columnAt(0),
        ),
        'ok',
      );
    },
  );

  test('later migrations apply in order on an older database', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    await (await Store.open(path, migrations: _testMigrations)).close();

    final store = await Store.open(
      path,
      migrations: [
        ..._testMigrations,
        const Migration(2, 'tags', 'ALTER TABLE notes ADD COLUMN tag TEXT;'),
      ],
    );
    addTearDown(store.close);

    expect(store.schemaVersion, 2);
    await store.transaction(
      (db) => db.execute("INSERT INTO notes (body, tag) VALUES ('a', 'b')"),
    );
  });

  test(
    'a failed migration rolls back and keeps the previous version',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      await (await Store.open(path, migrations: _testMigrations)).close();

      await expectLater(
        Store.open(
          path,
          migrations: [
            ..._testMigrations,
            const Migration(2, 'broken', '''
            CREATE TABLE half_done (id INTEGER PRIMARY KEY);
            THIS IS NOT SQL;
          '''),
          ],
        ),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.storage,
          ),
        ),
      );

      final db = sqlite3.open(path);
      addTearDown(db.close);
      expect(db.select('PRAGMA user_version').first.columnAt(0), 1);
      expect(
        db.select("SELECT name FROM sqlite_schema WHERE name = 'half_done'"),
        isEmpty,
      );
    },
  );

  test(
    'a database from another application is refused and left untouched',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/shosai.db';
      final foreign = sqlite3.open(path);
      foreign.execute('CREATE TABLE _sqlx_migrations (version INTEGER)');
      foreign.close();
      final before = File(path).readAsBytesSync();

      await expectLater(
        Store.open(path),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.malformed,
          ),
        ),
      );

      expect(File(path).readAsBytesSync(), before);
    },
  );

  test(
    'a database from a newer schema is refused and left untouched',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      await (await Store.open(path)).close();
      final db = sqlite3.open(path);
      db.execute('PRAGMA journal_mode = DELETE');
      db.execute('PRAGMA user_version = 999');
      db.close();
      final before = File(path).readAsBytesSync();

      await expectLater(
        Store.open(path),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.malformed,
          ),
        ),
      );

      expect(File(path).readAsBytesSync(), before);
      final after = sqlite3.open(path);
      addTearDown(after.close);
      expect(after.select('PRAGMA journal_mode').first.columnAt(0), 'delete');
    },
  );

  test('a failed first migration leaves a fresh file unclaimed', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';

    await expectLater(
      Store.open(
        path,
        migrations: const [
          Migration(1, 'broken', '''
            CREATE TABLE half_done (id INTEGER PRIMARY KEY);
            THIS IS NOT SQL;
          '''),
        ],
      ),
      throwsA(isA<CoreException>()),
    );

    final db = sqlite3.open(path);
    expect(db.select('PRAGMA application_id').first.columnAt(0), 0);
    expect(db.select('PRAGMA user_version').first.columnAt(0), 0);
    expect(db.select('SELECT name FROM sqlite_schema'), isEmpty);
    db.close();
    final store = await Store.open(path, migrations: _testMigrations);
    addTearDown(store.close);
    expect(store.schemaVersion, 1);
  });

  test(
    'two instances opening an older database apply a migration once',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      await (await Store.open(path, migrations: _testMigrations)).close();
      final migrations = [
        ..._testMigrations,
        const Migration(
          2,
          'seed',
          "INSERT INTO notes (body) VALUES ('migrated');",
        ),
      ];
      // Hold the write lock so both instances are admitted at version 1 and
      // then queue for the migration's lock.
      final holder = sqlite3.open(path);
      holder.execute('BEGIN IMMEDIATE');
      final opening = [
        Store.open(path, migrations: migrations),
        Store.open(path, migrations: migrations),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 500));
      holder.execute('COMMIT');
      holder.close();

      final stores = await Future.wait(opening);
      for (final store in stores) {
        addTearDown(store.close);
        expect(store.schemaVersion, 2);
      }
      expect(
        await stores.first.read(
          (db) => db.select('SELECT COUNT(*) FROM notes').first.columnAt(0),
        ),
        1,
      );
    },
  );

  test('instances racing to create a fresh database all open it', () async {
    final directory = tempDataDirectory();
    for (var round = 0; round < 150; round++) {
      final path = '${directory.path}/race-$round.sqlite3';
      final stores = await Future.wait([
        for (var i = 0; i < 4; i++) Store.open(path),
      ]);
      for (final store in stores) {
        expect(store.schemaVersion, schemaMigrations.last.version);
        await store.close();
      }
    }
  });

  test(
    'a database locked by another writer is inaccessible, not malformed',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      await (await Store.open(path)).close();
      final holder = sqlite3.open(path);
      addTearDown(holder.close);
      holder.execute('PRAGMA journal_mode = DELETE');
      holder.execute('BEGIN EXCLUSIVE');
      addTearDown(() {
        if (!holder.autocommit) holder.execute('ROLLBACK');
      });

      await expectLater(
        Store.open(path),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.inaccessible,
          ),
        ),
      );
    },
  );

  test('a write whose commit fails reports it and keeps nothing', () async {
    final directory = tempDataDirectory();
    final store = await Store.open(
      '${directory.path}/library.sqlite3',
      migrations: [
        ..._testMigrations,
        const Migration(2, 'links', '''
          CREATE TABLE links (
            note_id INTEGER NOT NULL
              REFERENCES notes (id) DEFERRABLE INITIALLY DEFERRED
          ) STRICT;
        '''),
      ],
    );
    addTearDown(store.close);

    // The deferred foreign key fails at COMMIT, after the result was staged.
    await expectLater(
      store.transaction((db) {
        db.execute('INSERT INTO links (note_id) VALUES (42)');
        return 'staged';
      }),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.storage,
        ),
      ),
    );
    expect(
      await store.read(
        (db) => db.select('SELECT COUNT(*) FROM links').first.columnAt(0),
      ),
      0,
    );
    expect(await store.transaction((db) => 'next'), 'next');
  });

  test('a file that is not SQLite is refused', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    File(
      path,
    ).writeAsStringSync('not a database, just text that is long enough' * 20);

    await expectLater(
      Store.open(path),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.malformed,
        ),
      ),
    );
  });

  test(
    'a throwing transaction rolls back and rethrows core errors unchanged',
    () async {
      final store = await tempStore();

      await expectLater(
        store.transaction((db) {
          db.execute(
            "INSERT INTO preferences (key, value) VALUES ('lost', 'x')",
          );
          throw const CoreException.limitExceeded('too much');
        }),
        throwsA(const CoreException.limitExceeded('too much')),
      );

      expect(await Preferences(store).get('lost'), isNull);
    },
  );

  test('SQLite failures surface as storage errors', () async {
    final store = await tempStore();

    await expectLater(
      store.read((db) => db.select('SELECT * FROM missing_table')),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.storage,
        ),
      ),
    );
    // The connection stays usable after a failed statement.
    expect(
      await store.read((db) => db.select('SELECT 1').first.columnAt(0)),
      1,
    );
  });

  test('requests run one at a time in the order they were sent', () async {
    final store = await tempStore();
    final writes = [
      for (var index = 0; index < 50; index++)
        store.transaction(
          (db) => db.execute(
            'INSERT INTO preferences (key, value) VALUES (?, ?)',
            ['key-$index', '$index'],
          ),
        ),
    ];
    final read = store.read(
      (db) => db.select('SELECT COUNT(*) FROM preferences').first.columnAt(0),
    );

    await Future.wait(writes);
    expect(await read, 50);
  });

  test('a body may capture the store and plain data', () async {
    final store = await tempStore();
    final preferences = Preferences(store);
    const key = 'captured';

    await store.transaction((db) {
      // Referencing the facade checks that it can be sent with the body.
      final sent = preferences.runtimeType.toString();
      db.execute('INSERT INTO preferences (key, value) VALUES (?, ?)', [
        key,
        '$sent ${store.path}',
      ]);
    });

    expect(await preferences.get(key), 'Preferences ${store.path}');
  });

  test('a result that cannot be sent is reported instead of hanging', () async {
    final store = await tempStore();

    await expectLater(
      store.read((db) => ReceivePortHolder()),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.storage,
        ),
      ),
    );
  });

  test('a write whose result cannot be sent is rolled back', () async {
    final store = await tempStore();

    await expectLater(
      store.transaction((db) {
        db.execute("INSERT INTO preferences (key, value) VALUES ('lost', 'x')");
        return ReceivePortHolder();
      }),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.storage,
        ),
      ),
    );

    expect(await Preferences(store).get('lost'), isNull);
  });

  test(
    'an async body is refused, persists nothing and stops the store',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      final store = await Store.open(path);

      final refused = store.transaction((db) async {
        db.execute(
          "INSERT INTO preferences (key, value) VALUES ('before', 'x')",
        );
        await Future<void>.delayed(Duration.zero);
        db.execute(
          "INSERT INTO preferences (key, value) VALUES ('after', 'x')",
        );
      });
      final queued = store.read((db) => 1);

      await expectLater(
        refused,
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.storage,
          ),
        ),
      );
      await expectLater(queued, throwsA(isA<CoreException>()));
      await store.close();

      final reopened = await Store.open(path);
      addTearDown(reopened.close);
      expect(await Preferences(reopened).getAll(), isEmpty);
    },
  );

  test('concurrent and repeated closes all settle', () async {
    final directory = tempDataDirectory();
    final store = await Store.open('${directory.path}/library.sqlite3');

    await Future.wait([store.close(), store.close()]);
    await store.close();
  });

  test('closing finishes queued work and then refuses new requests', () async {
    final directory = tempDataDirectory();
    final store = await Store.open('${directory.path}/library.sqlite3');
    final queued = store.transaction(
      (db) => db.execute(
        "INSERT INTO preferences (key, value) VALUES ('queued', 'x')",
      ),
    );

    await store.close();
    await queued;

    await expectLater(
      store.read((db) => 1),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.storage,
        ),
      ),
    );
    final reopened = await Store.open(store.path);
    addTearDown(reopened.close);
    expect(await Preferences(reopened).get('queued'), 'x');
  });

  test(
    'a killed writer leaves committed data, discards its open transaction and no lock',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      await (await Store.open(path)).close();

      final writer = await Process.start(_python!, [
        'test/support/crash_writer.py',
        path,
      ]);
      final stderr = StringBuffer();
      writer.stderr.transform(utf8.decoder).listen(stderr.write);
      await writer.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((line) => line == 'in-transaction')
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () => throw StateError('writer did not start: $stderr'),
          );
      expect(File('$path-wal').lengthSync(), greaterThan(0));

      writer.kill(ProcessSignal.sigkill);
      await writer.exitCode;

      final store = await Store.open(path);
      addTearDown(store.close);
      final preferences = Preferences(store);
      expect(await preferences.getAll(), {'committed': 'yes'});
      await preferences.set('after-recovery', 'ok');
      expect(await preferences.get('after-recovery'), 'ok');
    },
    skip: _python == null || Platform.isWindows
        ? 'needs python3 and POSIX signals'
        : false,
  );
}

/// A Python 3 interpreter for the out-of-process writer, if one is installed.
final String? _python = () {
  for (final name in ['python3', 'python']) {
    try {
      final result = Process.runSync(name, ['-c', 'import sqlite3']);
      if (result.exitCode == 0) return name;
    } on ProcessException {
      // Try the next name.
    }
  }
  return null;
}();

/// A value that cannot cross an isolate boundary.
@pragma('vm:isolate-unsendable')
final class ReceivePortHolder {}
