/// Synthetic only. Run from the repository root through `.agents/dev dart run`.
/// Usage: `scripts/benchmark_connections.dart source|admitted|catalog|covers|dropbox count new-directory`
/// Emits JSONL after every phase, so a killed run retains completed evidence.
/// Never opens an existing directory, real document, credential or network URL.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:shosai_core/catalog.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_flutter/core/dropbox_location.dart';

late String mode;
late int count;

void emit(String phase, Map<String, Object?> values) => stdout.writeln(
  jsonEncode({'mode': mode, 'count': count, 'phase': phase, ...values}),
);

Future<T> measure<T>(String phase, Future<T> Function() run) async {
  final wallStart = DateTime.now();
  final clock = Stopwatch()..start();
  var last = 0;
  var lag = 0;
  final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
    final now = clock.elapsedMicroseconds;
    lag = max(lag, now - last - 10000);
    last = now;
  });
  try {
    return await run();
  } finally {
    final elapsed = clock.elapsedMicroseconds;
    final wallElapsed = DateTime.now().difference(wallStart).inMicroseconds;
    // Let a timer delayed by synchronous caller-isolate work report its lag.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    timer.cancel();
    clock.stop();
    emit(phase, {
      'ms': elapsed / 1000,
      'wall_started_utc': wallStart.toUtc().toIso8601String(),
      'wall_ms': wallElapsed / 1000,
      'rss_bytes': ProcessInfo.currentRss,
      'peak_rss_bytes': ProcessInfo.maxRss,
      'caller_max_timer_lag_ms': lag / 1000,
    });
  }
}

String name(int i) =>
    'Manga ${i.toRadixString(16).padLeft(8, '0')} 第${i % 99 + 1}巻.cbz';
LocationEntry entry(int i) => LocationEntry(
  key: 'id:synthetic-${i.toString().padLeft(12, '0')}',
  name: name(i),
  isDirectory: false,
  size: 32 * 1024 * 1024 + i,
  revision: 'rev-${i.toRadixString(16)}',
  folderName: 'Synthetic collection ${i ~/ 100}',
);

Future<void> disk(Store store) async {
  await store.read((db) {
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  });
  emit('disk', {
    'database_bytes': await File(store.path).length(),
    'wal_bytes': await File('${store.path}-wal').length(),
    'schema_version': await store.read(
      (db) => db.select('PRAGMA user_version').single.columnAt(0),
    ),
  });
  emit(
    'objects',
    await store
        .read(
          (db) => [
            for (final row in db.select(
              'SELECT name, sum(pgsize) AS bytes FROM dbstat GROUP BY name ORDER BY bytes DESC',
            ))
              {'name': row['name'], 'bytes': row['bytes']},
          ],
        )
        .then((rows) => {'rows': rows}),
  );
}

Future<void> source(String root) async {
  var store = await measure(
    'open_fresh',
    () => Store.open('$root/library.sqlite3'),
  );
  final locations = LibraryLocations(store);
  final sources = <BookLocator>[];
  // Respect the production per-connection admission limit. Larger totals use
  // multiple connections, not a patched limit or a privately rewritten schema.
  await measure('first_scan_local', () async {
    for (var start = 0; start < count; start += maxDiscoveredBooks) {
      final id = 'synthetic-${start ~/ maxDiscoveredBooks}';
      final generation = await locations.connect(
        id,
        'Synthetic connection $id',
      );
      final entries = [
        for (var i = start; i < min(start + maxDiscoveredBooks, count); i++)
          entry(i),
      ];
      await locations.scan(id, generation, entries);
      sources.addAll([for (final e in entries) (locationId: id, key: e.key)]);
    }
  });
  await disk(store);
  await measure('unchanged_rescan_local', () async {
    for (var start = 0; start < count; start += maxDiscoveredBooks) {
      await locations.scan('synthetic-${start ~/ maxDiscoveredBooks}', 1, [
        for (var i = start; i < min(start + maxDiscoveredBooks, count); i++)
          entry(i),
      ]);
    }
  });
  if (count > maxDiscoveredBooks) {
    try {
      await locations.scan('synthetic-0', 1, [
        for (var i = 0; i <= maxDiscoveredBooks; i++) entry(i),
      ]);
      throw StateError('Oversized connection unexpectedly accepted');
    } on CoreException catch (e) {
      if (e.kind != CoreErrorKind.limitExceeded) rethrow;
      emit('single_connection_limit', {'rejected_at': maxDiscoveredBooks + 1});
    }
  }
  await store.close();
  store = await measure(
    'reopen_existing',
    () => Store.open('$root/library.sqlite3'),
  );
  final reopenedLocations = LibraryLocations(store);
  await measure('catalog_full_load', () async {
    final rows = await reopenedLocations.catalog();
    if (rows.length != count) throw StateError('Wrong catalog count');
    rows.sort(
      (a, b) =>
          a.entry.name.toLowerCase().compareTo(b.entry.name.toLowerCase()),
    );
  });
  final editions = LibraryEditions(store);
  Future<void> page(String phase, {String query = '', int offset = 0}) =>
      measure(phase, () async {
        final page = await editions.page(
          sources: sources,
          query: query,
          limit: 50,
          offset: offset,
        );
        if (page.bookCount != count) {
          throw StateError('Unexpected grouping: ${page.bookCount}');
        }
        if (query.isEmpty && page.editions.length != min(50, count - offset)) {
          throw StateError('Wrong page length');
        }
        if (query == 'no-such-title-xyz' && page.editions.isNotEmpty) {
          throw StateError('Wrong search');
        }
      });
  await page('edition_first_page');
  await page('edition_warm_page');
  await page('edition_deep_page', offset: count - 50);
  await page('edition_search_miss', query: 'no-such-title-xyz');
  await disk(store);
  await store.close();
}

Future<void> covers(String root) async {
  final store = await Store.open('$root/library.sqlite3');
  final locations = LibraryLocations(store);
  final generation = await locations.connect('synthetic', 'Synthetic');
  await locations.scan('synthetic', generation, [
    for (var i = 0; i < count; i++) entry(i),
  ]);
  await disk(store);
  // Exact byte-budget experiment, not an image/decoder or compression benchmark.
  await measure('save_16k_previews', () async {
    for (var i = 0; i < count; i++) {
      await locations.savePreview(
        'synthetic',
        generation,
        entry(i),
        BookMetadata(
          title: name(i),
          author: 'Synthetic artist ${i % 100}',
          cover: Uint8List(16 * 1024),
        ),
      );
    }
  });
  await disk(store);
  await measure('load_preview_metadata', () async {
    if ((await locations.previews()).length != count) {
      throw StateError('Missing previews');
    }
  });
  await measure('load_50_preview_blobs', () async {
    for (var i = 0; i < min(count, 50); i++) {
      if ((await locations.previewCover((
            locationId: 'synthetic',
            key: entry(i).key,
          )))?.length !=
          16384) {
        throw StateError('Missing cover');
      }
    }
  });
  await store.close();
}

Future<void> catalog(String root) async {
  final store = await Store.open('$root/catalog.sqlite3', migrations: const []);
  final n = count;
  await measure(
    'catalog_seed_and_fts',
    () => store.read((db) {
      db.execute(catalogSchema);
      db.execute('BEGIN');
      db.execute(
        "INSERT INTO sources(id,name,website) VALUES ('synthetic','Synthetic','https://invalid.example')",
      );
      final book = db.prepare('INSERT INTO books(id,title) VALUES (?,?)');
      final edition = db.prepare(
        'INSERT INTO editions VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
      );
      try {
        for (var i = 0; i < n; i++) {
          final id = 'synthetic-$i';
          book.execute([id, name(i)]);
          edition.execute([
            'synthetic',
            id,
            id,
            name(i),
            'CBZ',
            0,
            'ja',
            'https://invalid.example/$i',
            'Synthetic only',
            'https://invalid.example/$i.cbz',
            'cbz',
            33554432,
            null,
          ]);
        }
      } finally {
        book.close();
        edition.close();
      }
      db.execute('CREATE INDEX catalog_editions_book ON editions(book_id)');
      db.execute(
        'CREATE INDEX catalog_book_authors_author ON book_authors(author_id)',
      );
      db.execute(
        "CREATE VIRTUAL TABLE catalog_search USING fts5(title,authors,tokenize='trigram case_sensitive 1')",
      );
      db.execute(
        "INSERT INTO catalog_search(rowid,title,authors) SELECT rowid,lower(title),'' FROM books",
      );
      db.execute(
        "INSERT INTO catalog_search(catalog_search) VALUES ('optimize')",
      );
      db.execute('COMMIT');
    }),
  );
  await disk(store);
  await store.close();
  final client = CatalogClient(
    root,
    userAgent: 'Synthetic benchmark (offline)',
  );
  for (final query in ['', '000000ff', 'no-such-title-xyz', 'zz']) {
    await measure(
      'catalog_search_${query.isEmpty ? 'browse' : query}',
      () async {
        final rows = await client.search(query: query);
        if ((query == 'no-such-title-xyz' || query == 'zz') &&
            rows.isNotEmpty) {
          throw StateError('Wrong search');
        }
        if (query.isEmpty && rows.length != 30) {
          throw StateError('Wrong browse page');
        }
      },
    );
  }
  await client.close();
}

Future<void> admitted(String root) async {
  final store = await Store.open('$root/library.sqlite3');
  final n = count;
  await measure(
    'seed_admitted_metadata',
    () => store.transaction((db) {
      db.execute(
        "INSERT INTO library_locations(id,label) VALUES ('synthetic','Synthetic')",
      );
      final book = db.prepare(
        '''INSERT INTO books(title,author,format,file_path,
      storage_kind,original_path,content_hash,file_size)
      VALUES (?,?,'cbz',?,'referenced',?,?,?)''',
      );
      final locator = db.prepare(
        'INSERT INTO book_locators(content_hash,location_id,locator_key) VALUES (?,\'synthetic\',?)',
      );
      final admission = db.prepare(
        'INSERT INTO library_source_admissions VALUES (\'synthetic\',?,?,?,?)',
      );
      try {
        for (var i = 0; i < n; i++) {
          final e = entry(i);
          final hash = i.toRadixString(16).padLeft(64, '0');
          book.execute([
            name(i),
            'Synthetic artist ${i % 100}',
            'synthetic/$i.cbz',
            name(i),
            hash,
            e.size,
          ]);
          locator.execute([hash, e.key]);
          admission.execute([e.key, hash, e.size, e.revision]);
        }
      } finally {
        book.close();
        locator.close();
        admission.close();
      }
    }),
  );
  await disk(store);
  final library = Library(store, managedDirectory: '$root/unused');
  for (final sort in LibrarySort.values) {
    await measure('direct_books_${sort.name}', () async {
      final page = await library.page(sort: sort, limit: 50);
      if (page.books.length != 50 || page.bookCount != count) {
        throw StateError('Wrong page');
      }
    });
  }
  await measure('direct_books_search_miss', () async {
    if ((await library.page(query: 'no-such-title-xyz')).books.isNotEmpty) {
      throw StateError('Wrong search');
    }
  });
  await measure('direct_books_deep_page', () async {
    final page = await library.page(offset: count - 50, limit: 50);
    if (page.books.length != 50 || page.hasMore) {
      throw StateError('Wrong deep page');
    }
  });
  emit(
    'query_plans',
    await store.read(
      (db) => {
        'rows': [
          for (final query in [
            'SELECT id FROM books ORDER BY last_read DESC,date_added DESC,id DESC LIMIT 50',
            'SELECT id FROM books ORDER BY title COLLATE unicode_nocase,id LIMIT 50',
            "SELECT id FROM books WHERE title LIKE '%missing%' OR author LIKE '%missing%'",
            "SELECT * FROM library_source_admissions WHERE content_hash='${'0' * 64}'",
          ])
            {
              'sql': query,
              'plan': [
                for (final row in db.select('EXPLAIN QUERY PLAN $query'))
                  row['detail'],
              ],
            },
        ],
      },
    ),
  );
  await store.close();
}

Future<void> main(List<String> args) async {
  if (args.length != 3 ||
      ![
        'source',
        'admitted',
        'catalog',
        'covers',
        'dropbox',
      ].contains(args[0])) {
    throw ArgumentError(
      'Expected <source|admitted|catalog|covers|dropbox> <count> <new-directory>',
    );
  }
  mode = args[0];
  count = int.parse(args[1]);
  if (count < 50 ||
      count > 1000000 ||
      (mode == 'covers' && count > maxDiscoveredBooks)) {
    throw ArgumentError(
      'Count must be 50..1000000; covers <= $maxDiscoveredBooks',
    );
  }
  final root = Directory(args[2]);
  if (await root.exists()) throw ArgumentError('Refusing existing directory');
  await root.create(recursive: true);
  emit('environment', {
    'os': Platform.operatingSystem,
    'dart': Platform.version,
    'processors': Platform.numberOfProcessors,
    'synthetic': true,
  });
  switch (mode) {
    case 'source':
      await source(root.path);
    case 'admitted':
      await admitted(root.path);
    case 'covers':
      await covers(root.path);
    case 'catalog':
      await catalog(root.path);
    case 'dropbox':
      await dropbox();
  }
}

Future<void> dropbox() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var calls = 0;
  var responseBytes = 0;
  var rateLimit = false;
  server.listen((request) async {
    calls++;
    if (rateLimit) {
      request.response.statusCode = 429;
      request.response.headers.set('Retry-After', '2');
      await request.drain<void>();
      await request.response.close();
      return;
    }
    final body = jsonDecode(await utf8.decodeStream(request)) as Map;
    final start = body['cursor'] == null
        ? 0
        : int.parse(body['cursor'] as String);
    final stop = min(start + 2000, count);
    final bytes = utf8.encode(
      jsonEncode({
        'entries': [
          for (var i = start; i < stop; i++)
            {
              '.tag': 'file',
              'id': entry(i).key,
              'name': name(i),
              'path_lower': '/${name(i).toLowerCase()}',
              'size': entry(i).size,
              'rev': entry(i).revision,
            },
        ],
        'has_more': stop < count,
        'cursor': '$stop',
      }),
    );
    responseBytes += bytes.length;
    request.response.headers.contentType = ContentType.json;
    request.response.add(bytes);
    await request.response.close();
  });
  final client = DropboxClient(
    accessToken: ({bool renew = false}) async => 'synthetic-not-a-token',
    api: Uri.parse('http://127.0.0.1:${server.port}/'),
  );
  try {
    await measure('dropbox_loopback_full_listing', () async {
      var received = 0;
      await for (final page in DropboxLocation(
        'synthetic',
        client,
      ).listRecursive()) {
        received += page.length;
      }
      if (received != count || calls != (count / 2000).ceil()) {
        throw StateError('Incorrect pagination');
      }
    });
    emit('dropbox_calls', {
      'listing_calls': calls,
      'response_bytes': responseBytes,
      'synthetic_page_size': 2000,
    });
    calls = 0;
    rateLimit = true;
    try {
      await client.rpc('files/list_folder', {'path': ''});
      throw StateError('Rate limit unexpectedly succeeded');
    } on LocationException catch (e) {
      if (e.failure != LocationFailure.offline || calls != 1) rethrow;
      emit('dropbox_429', {
        'attempts': calls,
        'result': e.failure.name,
        'retry_after_seconds': 2,
      });
    }
  } finally {
    await server.close(force: true);
  }
}
