import 'dart:math';

import 'package:shosai_core/shosai_core.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;
import 'package:test/test.dart';

import 'support/temp_store.dart';

void main() {
  late Store store;
  late AddedCatalogs catalogs;
  const device = '6f1c2a90-3b4d-4e5f-8a6b-7c8d9e0f1a2b';
  var now = DateTime.utc(2026, 12, 21, 12);
  setUp(() async {
    now = DateTime.utc(2026, 12, 21, 12);
    store = await tempStore();
    catalogs = AddedCatalogs(store, deviceId: device, clock: () => now);
  });

  Future<List<Map<String, Object?>>> rows() => store.read(
    (db) => [
      for (final row in db.select('SELECT * FROM added_catalogs ORDER BY id'))
        {...row},
    ],
  );

  test('catalogs keep the order they were added in, and a Shōsai catalog '
      'added again after its removal goes last with a new stamp', () async {
    await catalogs.addShosai('gutenberg');
    final feed = await catalogs.addByAddress(
      '  Home server ',
      'https://books.example/opds',
    );
    await catalogs.addShosai('aozora');
    expect(
      [for (final c in await catalogs.list()) c.id],
      ['gutenberg', feed, 'aozora'],
    );
    final first = (await catalogs.list()).first;
    await catalogs.addShosai('gutenberg');
    expect((await catalogs.list()).first.stamp, first.stamp);

    await catalogs.remove('gutenberg');
    expect([for (final c in await catalogs.list()) c.id], [feed, 'aozora']);
    expect(await rows(), hasLength(3), reason: 'the removal is a tombstone');

    await catalogs.addShosai('gutenberg');
    final listed = await catalogs.list();
    expect([for (final c in listed) c.id], [feed, 'aozora', 'gutenberg']);
    expect(listed[0].name, 'Home server');
    expect(listed.last.name, isNull);
    expect(listed.last.created, isNull);
    expect([
      for (final c in listed) c.sortKey,
    ], orderedEquals([...listed.map((c) => c.sortKey)]..sort()));
  });

  test('stamps keep rising when the wall clock goes back, and a rename '
      'moves only the record stamp', () async {
    final feed = await catalogs.addByAddress(
      'Feed',
      'https://books.example/opds',
    );
    final added = (await catalogs.list()).single;
    final ms = now.millisecondsSinceEpoch;
    expect(added.created, (wallMs: ms, counter: 0, device: device));
    expect(added.stamp, added.created);
    expect(added.sortStamp, added.created);

    now = now.subtract(const Duration(hours: 1));
    await catalogs.rename(feed, 'Shelf');
    final renamed = (await catalogs.list()).single;
    expect(renamed.name, 'Shelf');
    expect(renamed.stamp, (wallMs: ms, counter: 1, device: device));
    expect(renamed.created, added.created);
    expect(renamed.sortKey, added.sortKey);
    expect(renamed.sortStamp, added.sortStamp);

    await catalogs.addShosai('aozora');
    expect((await catalogs.list()).last.stamp, (
      wallMs: ms,
      counter: 2,
      device: device,
    ));
    now = now.add(const Duration(hours: 2));
    await catalogs.remove(feed);
    final removed = (await rows()).firstWhere((r) => r['id'] == feed);
    expect(removed['removed'], 1);
    expect(removed['stamp_ms'], now.millisecondsSinceEpoch);
    expect(removed['stamp_counter'], 0);
    expect(removed['created_ms'], ms);
  });

  test('adding an address already listed returns that catalog, and after '
      'its removal makes a new one', () async {
    final a = await catalogs.addByAddress('A', 'https://books.example/opds');
    now = now.add(const Duration(minutes: 1));
    for (final same in [
      'https://books.example/opds',
      'HTTPS://Books.EXAMPLE:443/opds',
    ]) {
      expect(await catalogs.addByAddress('B', same), a, reason: same);
    }
    final listed = (await catalogs.list()).single;
    expect(listed.name, 'A');
    expect(listed.stamp, listed.created, reason: 'nothing was restamped');

    // Only the scheme, the host, a default port and an empty path normalize.
    final root = await catalogs.addByAddress('R', 'http://Books.example');
    expect(await catalogs.addByAddress('R', 'http://books.example:80/'), root);
    final others = [
      'https://books.example/opds/',
      'https://books.example/OPDS',
      'https://books.example/opds?x=1',
      'https://books.example:8443/opds',
      'http://books.example/opds',
      'https://books.example/%41',
      'https://books.example/A',
    ];
    // A port is compared by value, and an empty one is the default.
    final shelf = await catalogs.addByAddress('S', 'HTTPS://Shelf.EXAMPLE:443');
    for (final same in [
      'https://shelf.example/',
      'https://shelf.example:0443/',
      'https://shelf.example:/',
    ]) {
      expect(await catalogs.addByAddress('S', same), shelf, reason: same);
    }
    final port = await catalogs.addByAddress(
      'P',
      'https://shelf.example:8443/',
    );
    expect(port, isNot(shelf));
    // Any other port is kept as written.
    final zero = await catalogs.addByAddress(
      'P',
      'https://shelf.example:08443/',
    );
    expect(zero, isNot(port));
    for (final bad in [
      'https://shelf.example:books/',
      'https://shelf.example:70000/',
      'https://:443/',
    ]) {
      await expectLater(
        catalogs.addByAddress('B', bad),
        throwsA(isA<CoreException>()),
        reason: bad,
      );
    }
    final ids = {a, root, shelf, port, zero};
    for (final other in others) {
      ids.add(await catalogs.addByAddress('O', other));
    }
    expect(ids, hasLength(others.length + 5));
    expect(
      (await catalogs.list()).map((c) => c.address),
      containsAll([
        'http://Books.example',
        'https://books.example/%41',
        'HTTPS://Shelf.EXAMPLE:443',
        'https://shelf.example:8443/',
      ]),
      reason: 'kept as given',
    );

    await catalogs.remove(a);
    final again = await catalogs.addByAddress(
      'A',
      'https://books.example/opds',
    );
    expect(again, isNot(a));
  });

  test('a source ID is never spelled as an address catalog\'s UUID', () async {
    final feed = await catalogs.addByAddress('F', 'https://e.example/');
    await catalogs.remove(feed);
    await expectLater(catalogs.addShosai(feed), throwsArgumentError);
    expect(await catalogs.list(), isEmpty);
    expect(
      () => AddedCatalogs(store, deviceId: device.toUpperCase()),
      throwsArgumentError,
    );
  });

  test('a clock before 1970 still stamps the first add', () async {
    now = DateTime.utc(1969, 12, 31, 23, 59, 59, 999);
    await catalogs.addShosai('aozora');
    expect((await catalogs.list()).single.stamp, (
      wallMs: 0,
      counter: 0,
      device: device,
    ));
  });

  test(
    'appends respace the list once a key would pass 32 characters',
    () async {
      final added = <String>[];
      for (var i = 0; i < 400; i++) {
        added.add(await catalogs.addByAddress('$i', 'https://e.example/$i'));
      }
      final listed = await catalogs.list();
      expect([for (final c in listed) c.id], added);
      expect(
        listed.map((c) => c.sortKey.length),
        everyElement(lessThanOrEqualTo(32)),
      );
      expect(listed.map((c) => c.sortKey).toSet(), hasLength(400));
      // The respace wrote each earlier catalog's key with a newer stamp.
      expect(listed.first.sortStamp, isNot(listed.first.created));
      expect(listed.first.stamp, listed.first.created);
    },
  );

  test(
    'a rename and a removal need a listed catalog of the right kind',
    () async {
      await catalogs.addShosai('aozora');
      await expectLater(
        catalogs.rename('aozora', 'Mine'),
        throwsA(isA<CoreException>()),
      );
      await expectLater(
        catalogs.remove('gutenberg'),
        throwsA(isA<CoreException>()),
      );
      final feed = await catalogs.addByAddress('F', 'https://e.example/');
      await expectLater(
        catalogs.rename(feed, '   '),
        throwsA(isA<CoreException>()),
      );
      await catalogs.remove(feed);
      await expectLater(
        catalogs.rename(feed, 'G'),
        throwsA(isA<CoreException>()),
      );
      await expectLater(catalogs.remove(feed), throwsA(isA<CoreException>()));
      await expectLater(
        catalogs.addByAddress('F', 'books/opds'),
        throwsA(isA<CoreException>()),
      );
    },
  );

  test('a catalog keeps its identity, address and creation stamp', () async {
    final feed = await catalogs.addByAddress(
      'Feed',
      'https://books.example/opds',
    );
    for (final change in [
      "address = 'https://other.example/opds'",
      'created_ms = created_ms + 1',
      'created_counter = 7',
      "created_device = '00000000-0000-4000-8000-000000000000'",
      "kind = 'shosai', name = NULL, address = NULL, created_ms = NULL, "
          'created_counter = NULL',
      "id = '${'0' * 8}-0000-4000-8000-${'0' * 12}'",
    ]) {
      await expectLater(
        store.transaction(
          (db) => db.execute('UPDATE added_catalogs SET $change WHERE id = ?', [
            feed,
          ]),
        ),
        throwsA(anyOf(isA<SqliteException>(), isA<CoreException>())),
        reason: change,
      );
    }
    expect(
      (await catalogs.list()).single.address,
      'https://books.example/opds',
    );
  });

  test('the schema keeps each kind of record to its own shape', () async {
    Future<void> insert(String columns, List<Object?> values) =>
        store.transaction(
          (db) => db.execute(
            'INSERT INTO added_catalogs (id, kind, stamp_ms, stamp_counter, '
            'stamp_device, sort_key, sort_ms, sort_counter, sort_device'
            '$columns) VALUES '
            '(${List.filled(values.length, '?').join(', ')})',
            values,
          ),
        );
    const uuid = '0f8fad5b-d9cb-469f-a165-70867728950e';
    List<Object?> base(
      String id,
      String kind, [
      String key = 'V',
      String? by = device,
    ]) => [id, kind, 1, 0, by, key, 1, 0, by];
    for (final (columns, values) in [
      // A Shōsai catalog carries no name, address or creation stamp.
      (', name', [...base('aozora', 'shosai'), 'Aozora']),
      (', created_ms, created_counter', [...base('aozora', 'shosai'), 1, 0]),
      ('', base('Aozora', 'shosai')),
      // A catalog added by address carries all of them, under a UUID.
      (
        ', name, address',
        [...base(uuid, 'address'), 'F', 'https://e.example/'],
      ),
      (
        ', name, address, created_ms, created_counter',
        [...base('aozora', 'address'), 'F', 'https://e.example/', 1, 0],
      ),
      (
        ', name, address, created_ms, created_counter',
        [
          ...base(uuid.toUpperCase(), 'address'),
          'F',
          'https://e.example/',
          1,
          0,
        ],
      ),
      // A UUID spelling belongs to catalogs added by address.
      ('', base(uuid, 'shosai')),
      // Every stamp names its device by a lowercase UUID.
      ('', base('aozora', 'shosai', 'V', null)),
      ('', base('aozora', 'shosai', 'V', device.toUpperCase())),
      (
        ', name, address, created_ms, created_counter',
        [...base(uuid, 'address'), 'F', 'https://e.example/', 1, 0],
      ),
      // Sort keys are letters and digits.
      ('', base('aozora', 'shosai', 'a-b')),
      ('', base('aozora', 'shosai', '')),
    ]) {
      await expectLater(
        insert(columns, values),
        throwsA(anyOf(isA<SqliteException>(), isA<CoreException>())),
        reason: '$columns $values',
      );
    }
    await insert('', base('aozora', 'shosai'));
    await insert(
      ', name, address, created_ms, created_counter, created_device',
      [...base(uuid, 'address'), 'F', 'https://e.example/', 1, 0, device],
    );
    expect(await rows(), hasLength(2));
  });

  group('sortKeyBetween', () {
    test('writes the shortest key between its bounds', () {
      expect(sortKeyBetween(null, null), 'V');
      expect(sortKeyBetween('V', null), 'l');
      expect(sortKeyBetween('z', null), 'zV');
      expect(sortKeyBetween(null, 'V'), 'F');
      expect(sortKeyBetween(null, '1'), '0V');
      expect(sortKeyBetween('a', 'b'), 'aV');
      expect(sortKeyBetween('ab', 'b'), 'ao');
      expect(sortKeyBetween('a', 'a1'), 'a0V');
      expect(sortKeyBetween('a', 'c'), 'b');
    });

    test('finds no key between equal keys or below a run of zeros', () {
      for (final (low, high) in [
        ('a', 'a'),
        ('b', 'a'),
        ('a', 'a0'),
        ('a', 'a00'),
        (null, '0'),
      ]) {
        expect(
          () => sortKeyBetween(low, high),
          throwsArgumentError,
          reason: '$low $high',
        );
      }
    });

    test('agrees with every key of up to two characters', () {
      const digits =
          '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
      final short = [
        for (final a in digits.split('')) ...[
          if (a != '0') a,
          for (final b in digits.split(''))
            if (b != '0') '$a$b',
        ],
      ];
      final random = Random(30);
      String pick() => short[random.nextInt(short.length)];
      for (var i = 0; i < 400; i++) {
        var low = i % 5 == 0 ? null : pick();
        var high = i % 7 == 0 ? null : pick();
        if (low != null && high != null) {
          if (low == high) continue;
          if (low.compareTo(high) > 0) (low, high) = (high, low);
        }
        bool fits(String k) =>
            (low == null || low.compareTo(k) < 0) &&
            (high == null || k.compareTo(high) < 0);
        final key = sortKeyBetween(low, high);
        expect(fits(key), isTrue, reason: '$low < $key < $high');
        expect(key.endsWith('0'), isFalse);
        final shortest = short.where(fits).map((k) => k.length).fold(3, min);
        expect(key.length, shortest, reason: '$low $high');
      }
    });
  });
}
