/// Synthetic only. Run from the repository root through `.agents/dev dart run`.
/// Usage: `scripts/benchmark_connections.dart source|catalog|covers count new-directory`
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

late String mode;
late int count;

void emit(String phase, Map<String, Object?> values) => stdout.writeln(
  jsonEncode({'mode': mode, 'count': count, 'phase': phase, ...values}),
);

Future<T> measure<T>(String phase, Future<T> Function() run) async {
  var last = DateTime.now();
  var lag = 0;
  final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
    final now = DateTime.now();
    lag = max(lag, now.difference(last).inMicroseconds - 10000);
    last = now;
  });
  final clock = Stopwatch()..start();
  try {
    return await run();
  } finally {
    clock.stop();
    // Let a timer delayed by synchronous caller-isolate work report its lag.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    timer.cancel();
    emit(phase, {
      'ms': clock.elapsedMicroseconds / 1000,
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
    'schema_version': store.schemaVersion,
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

Future<void> main(List<String> args) async {
  if (args.length != 3 || !['source', 'catalog', 'covers'].contains(args[0])) {
    throw ArgumentError(
      'Expected <source|catalog|covers> <count> <new-directory>',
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
    case 'covers':
      await covers(root.path);
    case 'catalog':
      await catalog(root.path);
  }
}
