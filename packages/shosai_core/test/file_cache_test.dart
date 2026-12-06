import 'dart:async';
import 'dart:io';

import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

void main() {
  Future<Book> book(TempLibrary t, int size) async {
    final file = File(
      t.path('$size.pdf'),
    )..writeAsBytesSync([...'%PDF-'.codeUnits, ...List.filled(size - 5, size)]);
    return t.importBook(file.path);
  }

  Future<List<int>> read(BookFileCache cache, Book book, {bool keep = false}) =>
      cache.withFile(
        book,
        () => File(book.path).openRead(),
        (path) => File(path).readAsBytes(),
        keep: keep,
      );

  test('cached inspection leaves unrelated files to maintenance', () async {
    final t = await TempLibrary.create();
    final target = await book(t, 10), unrelated = await book(t, 20);
    final cache = BookFileCache(t.store, t.path('cache'));
    await read(cache, target, keep: true);
    await read(cache, unrelated, keep: true);
    final root = Directory(cache.directory).resolveSymbolicLinksSync();
    final orphan = File('$root/${'a' * 64}.pdf')..writeAsStringSync('orphan');
    final zone = Zone.current;
    final visited = <String>[];
    final bytes = await IOOverrides.runZoned(
      () => cache.inspectCached(target, (path) => File(path).readAsBytes()),
      createFile: (path) {
        if (path == '$root/${unrelated.contentHash}.pdf') visited.add(path);
        return zone.run(() => File(path));
      },
    );
    expect(bytes, File(target.path).readAsBytesSync());
    expect(visited, isEmpty);
    expect(orphan.existsSync(), isTrue);

    File('$root/${target.contentHash}.pdf').deleteSync();
    expect(
      await cache.inspectCached(target, (_) async => fail('missing file')),
      isNull,
    );
    await cache.sweep();
    expect(orphan.existsSync(), isFalse);
  });

  test('queued inspection cancels without waiting for a fetch', () async {
    final t = await TempLibrary.create();
    final target = await book(t, 10), blocker = await book(t, 20);
    final cache = BookFileCache(t.store, t.path('cache'));
    await read(cache, target, keep: true);
    final started = Completer<void>();
    final release = Completer<void>();
    final fetching = cache.withFile(blocker, () async* {
      started.complete();
      await release.future;
      yield File(blocker.path).readAsBytesSync();
    }, (path) => File(path).length());
    await started.future;
    final cancellation = CancellationToken();
    final cancelled = expectLater(
      cache.inspectCached(
        target,
        (_) async => fail('cancelled inspection ran'),
        cancellation: cancellation,
      ),
      throwsCoreError(CoreErrorKind.cancelled),
    );
    cancellation.cancel();
    try {
      await cancelled.timeout(const Duration(seconds: 2));
      expect(release.isCompleted, isFalse);
    } finally {
      release.complete();
      expect(await fetching, 20);
    }
    expect(
      await cache.inspectCached(target, (path) => File(path).length()),
      10,
    );
  });

  test(
    'cancellation during the cached file check prevents inspection',
    () async {
      final t = await TempLibrary.create();
      final target = await book(t, 10);
      final cache = BookFileCache(t.store, t.path('cache'));
      await read(cache, target, keep: true);
      final root = Directory(cache.directory).resolveSymbolicLinksSync();
      final zone = Zone.current;
      final cancellation = CancellationToken();
      await expectLater(
        IOOverrides.runZoned(
          () => cache.inspectCached(
            target,
            (_) async => fail('inspected after cancellation'),
            cancellation: cancellation,
          ),
          createFile: (path) {
            if (path == '$root/${target.contentHash}.pdf') {
              cancellation.cancel();
            }
            return zone.run(() => File(path));
          },
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      expect(
        await cache.inspectCached(target, (path) => File(path).length()),
        10,
      );
    },
  );

  test(
    'redirected cache roots cannot delete unrelated files, even after restart',
    () async {
      final t = await TempLibrary.create();
      final cache = BookFileCache(t.store, t.path('cache'));
      await cache.sweep();
      Directory(cache.directory).deleteSync(recursive: true);
      final external = Directory(t.path('unrelated'))..createSync();
      final sentinel = File('${external.path}/${'a' * 64}.epub')
        ..writeAsStringSync('not a cache file');
      Link(cache.directory).createSync(external.path);
      for (final instance in [cache, BookFileCache(t.store, cache.directory)]) {
        await expectLater(
          instance.sweep(),
          throwsCoreError(CoreErrorKind.inaccessible),
        );
        expect(sentinel.readAsStringSync(), 'not a cache file');
      }
    },
  );

  test(
    'byte-bounded eviction is LRU, not import order; a hit survives offline',
    () async {
      final t = await TempLibrary.create();
      final a = await book(t, 10), b = await book(t, 20), c = await book(t, 30);
      final cache = BookFileCache(t.store, t.path('cache'), capacity: 50);
      await read(cache, a);
      await read(cache, b);
      await read(cache, a); // b, not a, is now the oldest.
      await read(cache, c);
      File(a.path).deleteSync();
      File(b.path).deleteSync();
      expect(await read(cache, a), hasLength(10));
      await expectLater(read(cache, b), throwsA(isA<FileSystemException>()));
      expect((await t.library.page()).bookCount, 3);
    },
  );

  test(
    'kept bytes survive restart and pressure, releasing never removes notes',
    () async {
      final t = await TempLibrary.create();
      final a = await book(t, 30), b = await book(t, 20);
      var cache = BookFileCache(t.store, t.path('cache'), capacity: 20);
      await Annotations(
        t.store,
      ).createNote(a.id, const BookAnchor(), 'Keep my note');
      await read(cache, a, keep: true); // larger than the automatic budget
      await read(cache, b);
      File(a.path).deleteSync();
      cache = BookFileCache(t.store, t.path('cache'), capacity: 0);
      expect(await read(cache, a), hasLength(30));
      await cache.release(a);
      await expectLater(read(cache, a), throwsA(isA<FileSystemException>()));
      expect((await Annotations(t.store).summary(a.id)).latest, 'Keep my note');
      expect((await t.library.get(a.id))!.contentHash, a.contentHash);
    },
  );

  test(
    'oversized files are transient and cancelled or changed bytes never publish',
    () async {
      final t = await TempLibrary.create();
      final a = await book(t, 30);
      final cache = BookFileCache(t.store, t.path('cache'), capacity: 20);
      expect(await read(cache, a), hasLength(30));
      expect(
        Directory(cache.directory).listSync().whereType<File>(),
        hasLength(1),
      ); // lock only
      final cancellation = CancellationToken();
      Stream<List<int>> cancelled() async* {
        yield [1, 2];
        cancellation.cancel();
        yield [3];
      }

      await expectLater(
        cache.withFile(
          a,
          cancelled,
          (_) async => fail('consumed cancelled bytes'),
          keep: true,
          cancellation: cancellation,
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      await expectLater(
        cache.withFile(
          a,
          () => Stream.value(List.filled(30, 0)),
          (_) async => fail('consumed changed bytes'),
          keep: true,
        ),
        throwsA(isA<LocationException>()),
      );
      expect(
        Directory(cache.directory).listSync().whereType<File>(),
        hasLength(1),
      );
    },
  );

  test(
    'an active consumer keeps its file until completion; missing/corrupt files refetch',
    () async {
      final t = await TempLibrary.create();
      final a = await book(t, 10), b = await book(t, 20);
      final cache = BookFileCache(t.store, t.path('cache'), capacity: 20);
      final entered = Completer<String>(), done = Completer<void>();
      final first = cache.withFile(a, () => File(a.path).openRead(), (
        path,
      ) async {
        entered.complete(path);
        await done.future;
        expect(await File(path).length(), 10);
      });
      final path = await entered.future;
      final second = read(cache, b);
      expect(await File(path).exists(), isTrue);
      done.complete();
      await first;
      await second;
      await read(cache, a, keep: true);
      File(path).writeAsBytesSync(List.filled(10, 0));
      expect(await read(cache, a), File(a.path).readAsBytesSync());
      final noAutomaticCache = BookFileCache(
        t.store,
        cache.directory,
        capacity: 0,
      );
      final source = File(a.path).readAsBytesSync();
      File(a.path).deleteSync();
      expect(
        await read(noAutomaticCache, a),
        source,
        reason: 'repairing a kept copy must not silently unpin it',
      );
      File(a.path).writeAsBytesSync(source);
      File(path).deleteSync();
      expect(await read(cache, a), File(a.path).readAsBytesSync());
    },
  );

  test('a chosen download limit replaces the default budget and is reported '
      'beside the bytes automatic files take', () async {
    final t = await TempLibrary.create();
    final a = await book(t, 30), b = await book(t, 10);
    final cache = BookFileCache(t.store, t.path('cache'), capacity: 20);
    expect(await cache.storage(), (limit: 20, removeUnread: true, used: 0));
    await read(cache, a); // over the 20-byte default: read, not retained
    await read(cache, b, keep: true); // kept copies never count
    expect((await cache.storage()).used, 0);
    expect(() => cache.setLimit(1000), throwsArgumentError);

    await cache.setLimit(downloadLimits[1]);
    await read(cache, a);
    final restarted = BookFileCache(t.store, cache.directory, capacity: 20);
    expect(await restarted.storage(), (
      limit: downloadLimits[1],
      removeUnread: true,
      used: 30,
    ));
    File(a.path).deleteSync();
    expect(await read(restarted, a), hasLength(30));
  });

  test(
    'only automatic files whose book has gone unread for 30 days are removed, '
    'a never-read file counting from its fetch, and only while removal is on',
    () async {
      final t = await TempLibrary.create();
      final now = DateTime.utc(2026, 12, 1, 12);
      final readLongAgo = await book(t, 11),
          readRecently = await book(t, 12),
          fetchedLongAgo = await book(t, 13),
          fetchedRecently = await book(t, 14),
          keptLongAgo = await book(t, 15),
          readRecentlyFetchedLongAgo = await book(t, 16),
          readLongAgoFetchedRecently = await book(t, 17);
      final cache = BookFileCache(t.store, t.path('cache'), now: () => now);
      for (final book in [
        readLongAgo,
        readRecently,
        fetchedLongAgo,
        fetchedRecently,
        readRecentlyFetchedLongAgo,
        readLongAgoFetchedRecently,
      ]) {
        await read(cache, book);
      }
      await read(cache, keptLongAgo, keep: true);
      await _setLastRead(t.store, {
        for (final (book, age) in [
          (readLongAgo, const Duration(days: 31)),
          (readRecently, const Duration(days: 29)),
          (keptLongAgo, const Duration(days: 90)),
          (readRecentlyFetchedLongAgo, const Duration(days: 1)),
          (readLongAgoFetchedRecently, const Duration(days: 45)),
        ])
          book.id: now.subtract(age).toIso8601String(),
      });
      File cached(Book book) =>
          File('${cache.directory}/${book.contentHash}.${book.format.name}');
      final longAgo = now.subtract(const Duration(days: 31));
      for (final book in [
        readLongAgo,
        readRecently,
        fetchedLongAgo,
        keptLongAgo,
        readRecentlyFetchedLongAgo,
      ]) {
        cached(book).setLastModifiedSync(longAgo);
      }
      for (final book in [fetchedRecently, readLongAgoFetchedRecently]) {
        cached(
          book,
        ).setLastModifiedSync(now.subtract(const Duration(days: 29)));
      }

      await cache.setRemoveUnread(false);
      await BookFileCache(t.store, cache.directory, now: () => now).sweep();
      expect(
        (await cache.storage()).used,
        11 + 12 + 13 + 14 + 16 + 17,
        reason: 'nothing is removed while removal is off',
      );

      await cache.setRemoveUnread(true);
      final remaining = {
        for (final book in [
          readLongAgo,
          readRecently,
          fetchedLongAgo,
          fetchedRecently,
          keptLongAgo,
          readRecentlyFetchedLongAgo,
          readLongAgoFetchedRecently,
        ])
          if (cached(book).existsSync()) book.fileSize,
      };
      // A search fetch of a book read 45 days ago does not keep it.
      expect(remaining, {12, 14, 15, 16});
      expect((await cache.storage()).used, 12 + 14 + 16);
      expect((await t.library.page()).bookCount, 7);
    },
  );

  test('a download the system will not delete stays counted and does not '
      'stop the cache from starting', () async {
    final t = await TempLibrary.create();
    final now = DateTime.utc(2026, 12, 1);
    final a = await book(t, 11), b = await book(t, 12);
    final cache = BookFileCache(t.store, t.path('cache'), now: () => now);
    await read(cache, a);
    await read(cache, b);
    final longAgo = now.subtract(const Duration(days: 31));
    for (final book in [a, b]) {
      File(
        '${cache.directory}/${book.contentHash}.${book.format.name}',
      ).setLastModifiedSync(longAgo);
    }
    final root = Directory(cache.directory);
    // Readable and lockable, but nothing in it can be deleted.
    Process.runSync('chmod', ['a-w', root.path]);
    addTearDown(() => Process.runSync('chmod', ['u+w', root.path]));
    final restarted = BookFileCache(t.store, cache.directory, now: () => now);
    await restarted.sweep();
    expect((await restarted.storage()).used, 11 + 12);

    Process.runSync('chmod', ['u+w', root.path]);
    await restarted.sweep();
    expect(
      (await restarted.storage()).used,
      0,
      reason: 'the next start retries',
    );
  });

  test('a lower limit the files cannot be trimmed to is not saved, and the '
      'cache still starts and changes limit', () async {
    final t = await TempLibrary.create();
    final a = await book(t, 11);
    final cache = BookFileCache(t.store, t.path('cache'));
    await cache.setLimit(downloadLimits[1]);
    await read(cache, a);
    // Stands in for a download over the lowest limit without writing one.
    final over = downloadLimits[0] + 1;
    await t.store.transaction(
      (db) => db.execute('UPDATE book_file_cache SET size = ?', [over]),
    );
    final root = Directory(cache.directory);
    Process.runSync('chmod', ['a-w', root.path]);
    addTearDown(() => Process.runSync('chmod', ['u+w', root.path]));

    await expectLater(
      cache.setLimit(downloadLimits[0]),
      throwsA(isA<FileSystemException>()),
    );
    final restarted = BookFileCache(t.store, cache.directory);
    await restarted.sweep();
    expect(await restarted.storage(), (
      limit: downloadLimits[1],
      removeUnread: true,
      used: over,
    ));
    await restarted.setLimit(downloadLimits[2]);
    await restarted.setLimit(downloadLimits[1]);

    Process.runSync('chmod', ['u+w', root.path]);
    await restarted.setLimit(downloadLimits[0]);
    expect(await restarted.storage(), (
      limit: downloadLimits[0],
      removeUnread: true,
      used: 0,
    ));
  });
}

Future<void> _setLastRead(Store store, Map<int, String> lastRead) =>
    store.transaction((db) {
      for (final MapEntry(key: id, value: stamp) in lastRead.entries) {
        db.execute('UPDATE books SET last_read = ? WHERE id = ?', [stamp, id]);
      }
    });
