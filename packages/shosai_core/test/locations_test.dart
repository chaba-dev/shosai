import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';
import 'support/temp_store.dart';

void main() {
  test('a previewed comic whose Manga field is unknown is not read again '
      'until its listing changes', () async {
    final t = await TempLibrary.create();
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('cloud', 'Cloud');
    LocationEntry volume(String revision) => LocationEntry(
      key: 'id:v',
      name: 'Star v1.cbz',
      isDirectory: false,
      size: 30,
      revision: revision,
    );
    await locations.scan('cloud', generation, [volume('r1')]);
    await locations.savePreview(
      'cloud',
      generation,
      volume('r1'),
      const BookMetadata(
        publication: PublicationMetadata(
          comicSeries: 'Star',
          volume: '1',
          comicInspected: true,
        ),
      ),
      comicPreview: 2,
    );
    expect(await locations.unpreviewedFiles(['cloud']), isEmpty);
    // Other bytes listed at the key are previewed as any new file is.
    await locations.scan('cloud', generation, [volume('r2')]);
    expect(await locations.unpreviewedFiles(['cloud']), [
      (locationId: 'cloud', key: 'id:v'),
    ]);
  });

  group('the New mark', () {
    LocationEntry file(
      String key, {
      String name = 'Book.epub',
      String? revision = 'r1',
      int size = 10,
      String? sha256,
      String? dropbox,
      DateTime? added,
    }) => LocationEntry(
      key: key,
      name: name,
      isDirectory: false,
      size: size,
      revision: revision,
      sha256: sha256,
      dropboxContentHash: dropbox,
      addedAt: added,
    );
    Future<Map<String, bool>> marks(LibraryLocations locations) async => {
      for (final f in await locations.catalog()) f.entry.key: f.isNew,
    };
    Future<DateTime?> added(LibraryLocations locations, String key) async =>
        (await locations.catalog())
            .singleWhere((f) => f.entry.key == key)
            .entry
            .addedAt;
    final x = 'aa' * 32, y = 'bb' * 32;

    test('arrivals after the first complete scan are New until marked seen; '
        'renames keep the mark and replaced bytes get it back', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('cloud', 'Cloud');
      final uploaded = DateTime.utc(2026, 12, 20, 5, 10);
      // A scan that fails is not the first: its files mark nothing.
      await expectLater(
        locations.scan('cloud', generation, [
          for (var i = 0; i <= maxDiscoveredBooks; i++) file('id:$i'),
        ]),
        throwsA(isA<CoreException>()),
      );
      final first = [file('id:a', added: DateTime.utc(2025)), file('id:b')];
      await locations.scan('cloud', generation, first);
      expect(await marks(locations), {'id:a': false, 'id:b': false});
      expect(await added(locations, 'id:a'), DateTime.utc(2025));
      // A cloud listing that gives no time leaves it unknown.
      expect(await added(locations, 'id:b'), isNull);
      await locations.scan('cloud', generation, [
        ...first,
        file('id:c', name: 'New.epub', added: uploaded),
      ]);
      expect((await marks(locations))['id:c'], isTrue);
      expect(await added(locations, 'id:c'), uploaded);
      // Renamed, with a new provider version for the same bytes.
      await locations.scan('cloud', generation, [
        ...first,
        file('id:c', name: 'Renamed.epub', revision: 'r2', added: uploaded),
      ]);
      expect(await marks(locations), {
        'id:a': false,
        'id:b': false,
        'id:c': true,
      });
      await locations.markAllSeen();
      expect((await marks(locations))['id:c'], isFalse);
      await locations.scan('cloud', generation, [
        ...first,
        file('id:c', revision: 'r3', size: 11, added: uploaded),
      ]);
      expect((await marks(locations))['id:c'], isTrue);
    });

    test('a provider time holds while a listing omits it for the same '
        'revision; an undated new revision stays undated', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      final uploaded = DateTime.utc(2025, 9, 3);
      await locations.scan('drive', generation, [
        file('id:a', revision: '19', sha256: x, added: uploaded),
      ]);
      await locations.scan('drive', generation, [
        file('id:a', revision: '19', sha256: x),
      ]);
      expect(await added(locations, 'id:a'), uploaded);
      await locations.scan('drive', generation, [
        file('id:a', revision: '20', sha256: x),
      ]);
      expect(await added(locations, 'id:a'), isNull);
    });

    test('opening bytes clears a copy listed by their Dropbox hash without '
        'reading it, and a later copy of them is not New', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      // Over one Dropbox block, so the hash joins two block digests.
      final bytes = List<int>.generate(5 * 1024 * 1024, (i) => i * 7 % 251);
      final hashes = await _dropboxAndSha(bytes);
      expect(await dropboxContentHash(Stream.value(bytes)), hashes.dropbox);
      final generation = await locations.connect('dropbox', 'Dropbox');
      await locations.scan('dropbox', generation, []);
      await locations.scan('dropbox', generation, [
        file('id:a', size: bytes.length, dropbox: hashes.dropbox),
      ]);
      expect(await marks(locations), {'id:a': true});
      await locations.markOpened(
        hashes.sha256,
        size: bytes.length,
        dropboxHash: hashes.dropbox,
      );
      expect(await marks(locations), {'id:a': false});
      await locations.scan('dropbox', generation, [
        file('id:a', size: bytes.length, dropbox: hashes.dropbox),
        file('id:b', size: bytes.length, dropbox: hashes.dropbox),
      ]);
      expect(await marks(locations), {'id:a': false, 'id:b': false});
    });

    test('a provider digest decides whether bytes changed', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      await locations.scan('drive', generation, [
        file('id:a', revision: null, sha256: x),
      ]);
      await locations.scan('drive', generation, [
        file('id:a', revision: null, sha256: y),
      ]);
      expect(await marks(locations), {'id:a': true});
    });

    test('a folder file takes the time it was first listed, a touched file '
        'stays seen, and a new folder scans first', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('folder', 'Folder');
      final before = DateTime.now().toUtc();
      Future<void> scan(List<LocationEntry> entries) =>
          locations.scan('folder', generation, entries, stampFirstListed: true);
      await scan([file('a.epub')]);
      final seen = (await added(locations, 'a.epub'))!;
      expect(seen.isBefore(before), isFalse);
      // Touched: a new modification time, the same bytes.
      await scan([file('a.epub', revision: 'r2'), file('b.epub')]);
      expect(await added(locations, 'a.epub'), seen);
      expect(await marks(locations), {'a.epub': false, 'b.epub': true});
      await locations.clearCatalog(
        'folder',
        preferences: {'device.test': 'other folder'},
      );
      expect(await Preferences(t.store).get('device.test'), 'other folder');
      await scan([file('a.epub'), file('b.epub'), file('c.epub')]);
      expect(await marks(locations), {
        'a.epub': false,
        'b.epub': false,
        'c.epub': false,
      });
    });

    test('bytes the device has seen are not New when they arrive again, '
        'whatever the order of the listing', () async {
      for (final reversed in [false, true]) {
        final t = await TempLibrary.create();
        final locations = LibraryLocations(t.store);
        final generation = await locations.connect('drive', 'Drive');
        await locations.scan('drive', generation, [
          file('id:a', sha256: x),
          file('id:gone', dropbox: y),
        ]);
        // id:a is replaced as its old bytes arrive at id:b; id:gone leaves
        // and its bytes come back at id:back.
        final listing = [
          file('id:a', revision: 'r2', size: 11, sha256: y),
          file('id:b', sha256: x),
          file('id:back', dropbox: y.toUpperCase()),
        ];
        await locations.scan(
          'drive',
          generation,
          reversed ? listing.reversed.toList() : listing,
        );
        expect(await marks(locations), {
          // y was seen only as a Dropbox hash, which names other bytes.
          'id:a': true,
          'id:b': false,
          'id:back': false,
        }, reason: reversed ? 'reversed' : 'in order');
      }
    });

    test('seen bytes survive an empty listing, and copies of New bytes are '
        'New together', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('cloud', 'Cloud');
      await locations.scan('cloud', generation, [file('id:a', dropbox: x)]);
      await locations.scan('cloud', generation, []);
      await locations.scan('cloud', generation, [
        file('id:again', dropbox: x),
        file('id:n', dropbox: y),
      ]);
      await locations.scan('cloud', generation, [
        file('id:again', dropbox: x),
        file('id:n', dropbox: y),
        file('id:copy', dropbox: y),
      ]);
      // New belongs to the bytes: the later copy shows it, as one arrival.
      expect(await marks(locations), {
        'id:again': false,
        'id:n': true,
        'id:copy': true,
      });
    });

    test('bytes read into the library to be opened stay New until the reader '
        'opens them, under every name the device has for them', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('cloud', 'Cloud');
      await locations.scan('cloud', generation, []);
      final hash = sha256
          .convert(File(fixturePath('sample.epub')).readAsBytesSync())
          .toString();
      final dropbox = 'dd' * 32;
      // Two Dropbox copies of new bytes, and a Drive copy named by SHA-256.
      final a = file('id:a', dropbox: dropbox);
      final b = file('id:b', dropbox: dropbox);
      final c = file('id:c', sha256: hash);
      await locations.scan('cloud', generation, [a, b, c]);
      expect(await marks(locations), {
        'id:a': true,
        'id:b': true,
        'id:c': true,
      });
      // Opening reads the file into the library, then admits it; a cancelled
      // open or a dismissed password prompt goes no further.
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      expect(book.contentHash, hash);
      await locations.admit('cloud', generation, a, hash);
      expect(await locations.newContents(), {hash});
      // An empty listing forgets the files, not what is New.
      await locations.scan('cloud', generation, [b, c]);
      expect(await locations.newContents(), {hash});
      await locations.markOpened(hash);
      expect(await locations.newContents(), isEmpty);
      // The other copies clear too: by the Dropbox hash the admission tied
      // to these bytes, and by SHA-256.
      expect(await marks(locations), {'id:b': false, 'id:c': false});
      // Reading another copy into the library brings nothing back.
      await locations.admit('cloud', generation, b, hash);
      expect(await locations.newContents(), isEmpty);
    });

    test(
      'the shelf’s own entry, from the catalog, ties a Dropbox copy to '
      'the bytes read, and seen bytes keep a new name from looking New',
      () async {
        final t = await TempLibrary.create();
        final locations = LibraryLocations(t.store);
        final generation = await locations.connect('cloud', 'Cloud');
        await locations.scan('cloud', generation, []);
        final hash = sha256
            .convert(File(fixturePath('sample.epub')).readAsBytesSync())
            .toString();
        final dropbox = 'dd' * 32;
        await locations.scan('cloud', generation, [
          file('id:a', dropbox: dropbox),
          file('id:b', dropbox: dropbox),
        ]);
        final a = (await locations.catalog()).firstWhere(
          (f) => f.entry.key == 'id:a',
        );
        final book = await t.importBook(
          t.copyFixture('sample.epub', 'book.epub'),
        );
        await locations.admit('cloud', generation, a.entry, book.contentHash);
        expect(await locations.newContents(), {hash});
        await locations.markOpened(hash);
        expect(await marks(locations), {'id:b': false});
        // Another copy of the opened bytes, known first by a Dropbox hash no
        // file has had, then read.
        final location = _Location();
        final folder = await locations.connect(location.id, 'Folder');
        await locations.scan(location.id, folder, []);
        location.contents['copy.epub'] = File(
          fixturePath('sample.epub'),
        ).readAsBytesSync();
        await locations.scan(location.id, folder, [
          location.stats['copy.epub'] = LocationEntry(
            key: 'copy.epub',
            name: 'copy.epub',
            isDirectory: false,
            size: location.contents['copy.epub']!.length,
            revision: 'm1',
            dropboxContentHash: 'ee' * 32,
          ),
        ]);
        expect((await marks(locations))['copy.epub'], isTrue);
        await locations.readSeriesDigests(
          location,
          folder,
          keys: ['copy.epub'],
        );
        expect((await marks(locations))['copy.epub'], isFalse);
        expect(await locations.newContents(), isEmpty);
      },
    );

    test(
      'a replacement waiting to be read is settled by a digest from a '
      'later listing or an admission, and Mark all as seen ends it',
      () async {
        final t = await TempLibrary.create();
        final locations = LibraryLocations(t.store);
        final generation = await locations.connect('drive', 'Drive');
        final hash = sha256
            .convert(File(fixturePath('sample.epub')).readAsBytesSync())
            .toString();
        // Three files whose old bytes the device read.
        await locations.scan('drive', generation, [
          file('id:l', sha256: '11' * 32),
          file('id:a', sha256: '22' * 32),
          file('id:m', sha256: '33' * 32),
        ]);
        // Same size, new revisions, no digest in the listing.
        final replaced = [
          for (final key in ['id:l', 'id:a', 'id:m']) file(key, revision: 'r2'),
        ];
        await locations.scan('drive', generation, replaced);
        expect(await locations.unverifiedKeys('drive'), hasLength(3));
        // A later listing reports the new bytes' digest.
        await locations.scan('drive', generation, [
          file('id:l', revision: 'r2', sha256: 'ab' * 32),
          replaced[1],
          replaced[2],
        ]);
        expect((await marks(locations))['id:l'], isTrue);
        // Opening reads the replacement into the library.
        final book = await t.importBook(
          t.copyFixture('sample.epub', 'book.epub'),
        );
        await locations.admit(
          'drive',
          generation,
          replaced[1],
          book.contentHash,
        );
        expect(await locations.newContents(), {hash});
        // Marked seen before the last one is read: reading it later finds no
        // arrival.
        await locations.markAllSeen();
        expect(await locations.unverifiedKeys('drive'), isEmpty);
        expect(await marks(locations), {'id:l': false, 'id:m': false});
      },
    );

    test('removing an unopened New book retires its arrival', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      await locations.scan('drive', generation, []);
      final hash = sha256
          .convert(File(fixturePath('sample.epub')).readAsBytesSync())
          .toString();
      final listed = file('id:a', sha256: hash);
      await locations.scan('drive', generation, [listed]);
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit('drive', generation, listed, book.contentHash);
      expect(await locations.newContents(), {hash});
      await t.library.remove(book.id);
      await t.importBook(t.copyFixture('sample.epub', 'again.epub'));
      expect(await locations.newContents(), isEmpty);
    });

    test('a digestless arrival the size of bytes the device read is read, '
        'and the catalog stays fast with many New files', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      location.contents
        ..['a.epub'] = [1, 2, 3]
        ..['copy.epub'] = [1, 2, 3]
        ..['big.epub'] = [1, 2, 3, 4];
      await locations.scan(location.id, generation, [
        location.file('a.epub', 'm1', 3),
      ]);
      await locations.readSeriesDigests(location, generation, keys: ['a.epub']);
      await locations.scan(location.id, generation, [
        location.file('a.epub', 'm1', 3),
        location.file('copy.epub', 'm1', 3),
        location.file('big.epub', 'm1', 4),
      ]);
      // Only the file that could be bytes the device has is read.
      expect(await locations.unverifiedKeys(location.id), ['copy.epub']);

      final drive = await locations.connect('drive', 'Drive');
      await locations.scan('drive', drive, []);
      await locations.scan('drive', drive, [
        for (var i = 0; i < 4000; i++)
          file('id:$i', sha256: i.toRadixString(16).padLeft(64, '0')),
      ]);
      final clock = Stopwatch()..start();
      final listed = await locations.catalog();
      clock.stop();
      expect(
        listed.where((f) => f.locationId == 'drive' && f.isNew),
        hasLength(4000),
      );
      expect(clock.elapsedMilliseconds, lessThan(1000));
    });

    test(
      'an admitted Dropbox file replaced by other bytes of the same '
      'length is New, and a verified hash holds while a listing omits it',
      () async {
        final t = await TempLibrary.create();
        final locations = LibraryLocations(t.store);
        final location = _Location();
        final generation = await locations.connect(location.id, 'Dropbox');
        await locations.scan(location.id, generation, []);
        final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
        final hash = sha256.convert(bytes).toString();
        LocationEntry listed(String revision, String? dropbox) =>
            location.stats['a.epub'] = LocationEntry(
              key: 'a.epub',
              name: 'a.epub',
              isDirectory: false,
              size: bytes.length,
              revision: revision,
              dropboxContentHash: dropbox,
            );
        // New by its Dropbox hash, then listed unchanged by listings that
        // omit the hash and report it again.
        await locations.scan(location.id, generation, [
          listed('r1', 'd1' * 32),
        ]);
        final seen = <bool?>[];
        for (final dropbox in [null, 'd1' * 32, null]) {
          await locations.scan(location.id, generation, [
            listed('r1', dropbox),
          ]);
          seen.add((await marks(locations))['a.epub']);
        }
        expect(seen, [true, true, true]);
        // Opened: read into the library and admitted.
        final book = await t.importBook(
          t.copyFixture('sample.epub', 'book.epub'),
        );
        expect(book.contentHash, hash);
        await locations.admit(
          location.id,
          generation,
          listed('r1', 'd1' * 32),
          hash,
        );
        await locations.markOpened(hash);
        // Replaced by other bytes of the same length.
        final other = [...bytes]..[bytes.length - 1] ^= 0xff;
        location.contents['a.epub'] = other;
        await locations.scan(location.id, generation, [
          listed('r2', 'd2' * 32),
        ]);
        await locations.readSeriesDigests(
          location,
          generation,
          keys: await locations.unverifiedKeys(location.id),
        );
        expect(await marks(locations), {'a.epub': true});
      },
    );

    test('a replacement waiting to be read is judged without its own '
        'listing’s Dropbox hash', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Dropbox');
      await locations.scan(location.id, generation, []);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      LocationEntry listed(String revision, String? dropbox) =>
          location.stats['b.epub'] = LocationEntry(
            key: 'b.epub',
            name: 'b.epub',
            isDirectory: false,
            size: bytes.length,
            revision: revision,
            dropboxContentHash: dropbox,
          );
      await locations.scan(location.id, generation, [listed('r1', null)]);
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit(
        location.id,
        generation,
        listed('r1', null),
        book.contentHash,
      );
      await locations.markOpened(book.contentHash);
      location.contents['b.epub'] = [...bytes]..[0] ^= 0xff;
      await locations.scan(location.id, generation, [listed('r2', 'd3' * 32)]);
      await locations.readSeriesDigests(
        location,
        generation,
        keys: await locations.unverifiedKeys(location.id),
      );
      expect(await marks(locations), {'b.epub': true});
    });

    test('a pending arrival settled before the book is added survives an '
        'admission that fails and is retried', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      await locations.scan(location.id, generation, []);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      final hash = sha256.convert(bytes).toString();
      final entry = location.file('a.epub', 'm1', bytes.length);
      await locations.scan(location.id, generation, [entry]);
      await locations.readForOpening(
        location.id,
        generation,
        entry,
        fixturePath('sample.epub'),
      );
      // The book commits; the admission after it fails.
      await t.importBook(t.copyFixture('sample.epub', 'book.epub'));
      expect(await locations.newContents(), {hash});
      // The retry finds the book already there.
      await locations.readForOpening(
        location.id,
        generation,
        entry,
        fixturePath('sample.epub'),
      );
      await locations.admit(location.id, generation, entry, hash);
      expect(await locations.newContents(), {hash});
    });

    test('a renamed folder file is read and found to be seen bytes; reads '
        'advance past files that fail; a folder file keeps its first-listed '
        'time through an admission', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      Future<void> scan(List<LocationEntry> entries) => locations.scan(
        location.id,
        generation,
        entries,
        stampFirstListed: true,
      );
      location.contents['a.epub'] = [1, 2, 3];
      await scan([location.file('a.epub', 'm1', 3)]);
      await locations.readSeriesDigests(location, generation, keys: ['a.epub']);
      // Renamed: the old row leaves with the scan that lists the new name.
      location.contents['copy.epub'] = [1, 2, 3];
      await scan([location.file('copy.epub', 'm2', 3)]);
      expect(await locations.unverifiedKeys(location.id), ['copy.epub']);
      await locations.readSeriesDigests(
        location,
        generation,
        keys: ['copy.epub'],
      );
      expect(await marks(locations), {'copy.epub': false});

      // Three unreadable files before a readable one, two at a time.
      for (final key in ['b1.epub', 'b2.epub', 'b3.epub']) {
        location.failures[key] = LocationFailure.offline;
      }
      location.contents['z.epub'] = [1, 2, 3];
      await scan([
        location.file('copy.epub', 'm2', 3),
        for (final key in ['b1.epub', 'b2.epub', 'b3.epub', 'z.epub'])
          location.file(key, 'm1', 3),
      ]);
      final first = await locations.unverifiedKeys(location.id, limit: 2);
      final second = await locations.unverifiedKeys(
        location.id,
        after: first.last,
        limit: 2,
      );
      expect(
        [...first, ...second],
        ['b1.epub', 'b2.epub', 'b3.epub', 'z.epub'],
      );

      final stamped = (await added(locations, 'copy.epub'))!;
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit(
        location.id,
        generation,
        location.file('copy.epub', 'm2', 3),
        book.contentHash,
      );
      // Touched: its modification time changes, its bytes do not.
      await scan([location.file('copy.epub', 'm3', 3)]);
      expect(await added(locations, 'copy.epub'), stamped);
    });

    test('choosing files to read stays fast with many known sizes', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      await locations.scan('drive', generation, [
        for (var i = 0; i < 4000; i++)
          file('id:k$i', size: i, sha256: i.toRadixString(16).padLeft(64, '0')),
      ]);
      await locations.scan('drive', generation, [
        for (var i = 0; i < 4000; i++)
          file('id:k$i', size: i, sha256: i.toRadixString(16).padLeft(64, '0')),
        for (var i = 0; i < 4000; i++) file('id:n$i', size: 10000 + i),
      ]);
      final clock = Stopwatch()..start();
      expect(await locations.unverifiedKeys('drive'), isEmpty);
      clock.stop();
      expect(clock.elapsedMilliseconds, lessThan(200));
    });

    test('bytes opened by path are seen: a folder file holding them is read '
        'at the next scan and is not New', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      await locations.scan(location.id, generation, []);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      location.contents['a.epub'] = bytes;
      final entry = location.file('a.epub', 'm1', bytes.length);
      await locations.scan(location.id, generation, [entry]);
      expect(await marks(locations), {'a.epub': true});
      // The reader opened the same bytes from a path.
      await locations.markOpened(
        sha256.convert(bytes).toString(),
        size: bytes.length,
      );
      await locations.scan(location.id, generation, [entry]);
      await locations.readSeriesDigests(
        location,
        generation,
        keys: await locations.unverifiedKeys(location.id),
      );
      expect(await marks(locations), {'a.epub': false});
    });

    test('a replacement keeps waiting, without learning its own Dropbox '
        'hash, through a failed read; and a known Dropbox hash of the bytes '
        'before is compared with the one reported later', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Dropbox');
      await locations.scan(location.id, generation, []);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      LocationEntry listed(String key, String revision, String? dropbox) =>
          location.stats[key] = LocationEntry(
            key: key,
            name: key,
            isDirectory: false,
            size: bytes.length,
            revision: revision,
            dropboxContentHash: dropbox,
          );
      // a.epub: admitted with no Dropbox hash, so no alias is known.
      await locations.scan(location.id, generation, [
        listed('a.epub', 'r1', null),
        listed('b.epub', 'r1', 'b1' * 32),
      ]);
      await locations.markAllSeen();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit(
        location.id,
        generation,
        listed('a.epub', 'r1', null),
        book.contentHash,
      );
      await locations.markOpened(book.contentHash);
      location.contents['a.epub'] = [...bytes]..[0] ^= 0xff;
      location.failures['a.epub'] = LocationFailure.offline;
      location.failures['b.epub'] = LocationFailure.offline;
      final replaced = [
        listed('a.epub', 'r2', 'a2' * 32),
        // b.epub: its earlier Dropbox hash known; the replacement first
        // listed without one.
        listed('b.epub', 'r2', null),
      ];
      Future<void> scanAndRead(List<LocationEntry> entries) async {
        await locations.scan(location.id, generation, entries);
        await locations.readSeriesDigests(
          location,
          generation,
          keys: await locations.unverifiedKeys(location.id),
        );
      }

      await scanAndRead(replaced);
      expect(await locations.unverifiedKeys(location.id), ['a.epub', 'b.epub']);
      // Listed again unchanged, then read.
      location.failures.remove('a.epub');
      await scanAndRead([replaced[0], listed('b.epub', 'r2', 'b2' * 32)]);
      expect(await marks(locations), {'a.epub': true, 'b.epub': true});
    });

    test(
      'reconnecting a folder keeps an admitted file’s first-listed time',
      () async {
        final t = await TempLibrary.create();
        final locations = LibraryLocations(t.store);
        final location = _Location();
        var generation = await locations.connect(location.id, 'Folder');
        Future<void> scan(List<LocationEntry> entries) => locations.scan(
          location.id,
          generation,
          entries,
          stampFirstListed: true,
        );
        location.contents['a.epub'] = [1, 2, 3];
        await scan([location.file('a.epub', 'm1', 3)]);
        final stamped = (await added(locations, 'a.epub'))!;
        final book = await t.importBook(
          t.copyFixture('sample.epub', 'book.epub'),
        );
        await locations.admit(
          location.id,
          generation,
          location.file('a.epub', 'm1', 3),
          book.contentHash,
        );
        await locations.remove(location.id);
        await locations.clearCatalog(location.id);
        generation = await locations.connect('again', 'Folder');
        await locations.scan('again', generation, [
          location.file('a.epub', 'm1', 3),
        ]);
        await locations.scan('again', generation, [
          location.file('a.epub', 'm2', 3),
        ], stampFirstListed: true);
        expect(
          (await locations.catalog())
              .singleWhere((f) => f.entry.key == 'a.epub')
              .entry
              .addedAt,
          stamped,
        );
      },
    );

    test('bytes the device knows by one kind of name are recognized when a '
        'copy is read, by the other kind computed from its bytes', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      final hashes = await _dropboxAndSha(bytes);
      // A Dropbox baseline, known only by its Dropbox hash.
      final dropbox = await locations.connect('dropbox', 'Dropbox');
      await locations.scan('dropbox', dropbox, [
        file('id:base', size: bytes.length, dropbox: hashes.dropbox),
      ]);
      // A desktop copy of the same bytes arrives with no digest.
      final location = _Location();
      final folder = await locations.connect(location.id, 'Folder');
      await locations.scan(location.id, folder, []);
      location.contents['copy.epub'] = bytes;
      await locations.scan(location.id, folder, [
        location.file('copy.epub', 'm1', bytes.length),
      ]);
      expect((await marks(locations))['copy.epub'], isTrue);
      expect(await locations.unverifiedKeys(location.id), ['copy.epub']);
      await locations.readSeriesDigests(location, folder, keys: ['copy.epub']);
      expect((await marks(locations))['copy.epub'], isFalse);

      // The other way: bytes opened by path, known by SHA-256, arrive in
      // Dropbox under a Dropbox hash, read to tie the two.
      final other = [...bytes]..[0] ^= 0xff;
      final otherHashes = await _dropboxAndSha(other);
      await locations.markOpened(otherHashes.sha256, size: other.length);
      final box = _Location();
      final boxGeneration = await locations.connect(box.id, 'Box');
      await locations.scan(box.id, boxGeneration, []);
      box.contents['b.epub'] = other;
      await locations.scan(box.id, boxGeneration, [
        box.stats['b.epub'] = LocationEntry(
          key: 'b.epub',
          name: 'b.epub',
          isDirectory: false,
          size: other.length,
          revision: 'r1',
          dropboxContentHash: otherHashes.dropbox,
        ),
      ]);
      expect((await marks(locations))['b.epub'], isTrue);
      await locations.readSeriesDigests(
        box,
        boxGeneration,
        keys: await locations.unverifiedKeys(box.id),
      );
      expect((await marks(locations))['b.epub'], isFalse);
    });

    test('a replacement read while removed copies are looked for is judged '
        'by both names of its bytes', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Dropbox');
      await locations.scan(location.id, generation, []);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      final before = await _dropboxAndSha(bytes);
      LocationEntry listed(String revision, String? dropbox) =>
          location.stats['a.epub'] = LocationEntry(
            key: 'a.epub',
            name: 'a.epub',
            isDirectory: false,
            size: bytes.length,
            revision: revision,
            dropboxContentHash: dropbox,
          );
      await locations.scan(location.id, generation, [
        listed('r1', before.dropbox),
      ]);
      await locations.markAllSeen();
      // Other content of the same length was removed: the replacement is a
      // suspect, read by the removed-copy pass.
      await t.store.transaction(
        (db) => db.execute(
          'INSERT INTO library_removed_contents (content_hash, size) '
          'VALUES (?, ?)',
          ['ee' * 32, bytes.length],
        ),
      );
      location.contents['a.epub'] = [...bytes]..[0] ^= 0xff;
      await locations.scan(location.id, generation, [listed('r2', null)]);
      await locations.hideRemovedCopies(location, generation);
      expect(await marks(locations), {'a.epub': true});
    });

    test('a removed book’s folder file keeps its first-listed time when the '
        'reader offers it again', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      Future<void> scan(List<LocationEntry> entries) => locations.scan(
        location.id,
        generation,
        entries,
        stampFirstListed: true,
      );
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      final entry = location.file('a.epub', 'm1', bytes.length);
      await scan([entry]);
      final stamped = (await added(locations, 'a.epub'))!;
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit(location.id, generation, entry, book.contentHash);
      await t.library.remove(book.id);
      await locations.unhide((locationId: location.id, key: 'a.epub'));
      await scan([entry]);
      expect(await added(locations, 'a.epub'), stamped);
    });

    test('a Drive copy with a SHA-256 of bytes known only by a Dropbox hash '
        'is read to tie the two, and is not New', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      final hashes = await _dropboxAndSha(bytes);
      final dropbox = await locations.connect('dropbox', 'Dropbox');
      await locations.scan('dropbox', dropbox, [
        file('id:base', size: bytes.length, dropbox: hashes.dropbox),
      ]);
      final drive = _Location();
      final generation = await locations.connect(drive.id, 'Drive');
      await locations.scan(drive.id, generation, []);
      drive.contents['copy'] = bytes;
      drive.contents['other'] = [...bytes]..[0] ^= 0xff;
      final other = await _dropboxAndSha(drive.contents['other']!);
      await locations.scan(drive.id, generation, [
        drive.file('copy', 'r1', bytes.length, sha: hashes.sha256),
        drive.file('other', 'r1', bytes.length, sha: other.sha256),
      ]);
      expect(await marks(locations), {
        'id:base': false,
        'copy': true,
        'other': true,
      });
      await locations.readSeriesDigests(
        drive,
        generation,
        keys: await locations.unverifiedKeys(drive.id),
      );
      expect(await marks(locations), {
        'id:base': false,
        'copy': false,
        'other': true,
      });
    });

    test('Mark all as seen learns the bytes a replacement waiting to be '
        'read was listed with', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('box', 'Dropbox');
      await locations.scan('box', generation, [
        file('id:a', sha256: 'a1' * 32),
      ]);
      // Replaced at the same size; waiting to be read.
      await locations.scan('box', generation, [
        file('id:a', revision: 'r2', dropbox: 'a2' * 32),
      ]);
      expect(await locations.unverifiedKeys('box'), ['id:a']);
      await locations.markAllSeen();
      // The old key goes; exactly those bytes come back under another.
      await locations.scan('box', generation, []);
      await locations.scan('box', generation, [
        file('id:b', dropbox: 'a2' * 32),
      ]);
      expect(await marks(locations), {'id:b': false});
    });

    test('a hidden folder file keeps its first-listed time when touched, and '
        'when its content is admitted again from another copy', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      Future<void> scan(List<LocationEntry> entries) => locations.scan(
        location.id,
        generation,
        entries,
        stampFirstListed: true,
      );
      final bytes = File(fixturePath('sample.epub')).readAsBytesSync();
      final a = location.file('a.epub', 'm1', bytes.length);
      final b = location.file('b.epub', 'm1', bytes.length);
      await scan([a, b]);
      final stamped = {
        for (final key in ['a.epub', 'b.epub'])
          key: (await added(locations, key))!,
      };
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit(location.id, generation, a, book.contentHash);
      await locations.admit(location.id, generation, b, book.contentHash);
      await t.library.remove(book.id);
      location.contents['a.epub'] = bytes;
      location.contents['b.epub'] = bytes;
      // a is touched while hidden: read again, it is hidden again.
      final touched = location.file('a.epub', 'm2', bytes.length);
      await scan([touched, b]);
      await locations.hideRemovedCopies(location, generation);
      await locations.unhide((locationId: location.id, key: 'a.epub'));
      await scan([touched, b]);
      expect(await added(locations, 'a.epub'), stamped['a.epub']);
      // Adding a's content again admits hidden b once more; a touch later
      // keeps b's time.
      final again = await t.importBook(
        t.copyFixture('sample.epub', 'again.epub'),
      );
      await locations.admit(
        location.id,
        generation,
        touched,
        again.contentHash,
      );
      await scan([touched, location.file('b.epub', 'm2', bytes.length)]);
      expect(await added(locations, 'b.epub'), stamped['b.epub']);
    });

    test('a file New before its digest was known is judged by the digest '
        'read later', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      Future<void> scan(List<LocationEntry> entries) => locations.scan(
        location.id,
        generation,
        entries,
        stampFirstListed: true,
      );
      location.contents
        ..['a.epub'] = [1, 2, 3]
        ..['copy.epub'] = [1, 2, 3]
        ..['other.epub'] = [4, 5, 6];
      await scan([location.file('a.epub', 'm1', 3)]);
      await locations.readSeriesDigests(location, generation, keys: ['a.epub']);
      await scan([
        location.file('a.epub', 'm1', 3),
        location.file('copy.epub', 'm1', 3),
        location.file('other.epub', 'm1', 3),
      ]);
      expect(await marks(locations), {
        'a.epub': false,
        'copy.epub': true,
        'other.epub': true,
      });
      await locations.readSeriesDigests(
        location,
        generation,
        keys: ['copy.epub', 'other.epub'],
      );
      // The copy holds bytes the device had seen; the other file does not.
      expect(await marks(locations), {
        'a.epub': false,
        'copy.epub': false,
        'other.epub': true,
      });
    });

    test('a new revision at the same size is read to tell a touched file '
        'from a replaced one', () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect(location.id, 'Folder');
      Future<void> scanAndVerify(List<LocationEntry> entries) async {
        await locations.scan(location.id, generation, entries);
        await locations.readSeriesDigests(
          location,
          generation,
          keys: await locations.unverifiedKeys(location.id),
        );
      }

      location.contents
        ..['touched.epub'] = [1, 1, 1, 1]
        ..['replaced.epub'] = [2, 2, 2, 2];
      await locations.scan(location.id, generation, [
        location.file('touched.epub', 'm1', 4),
        location.file('replaced.epub', 'm1', 4),
      ]);
      await locations.readSeriesDigests(
        location,
        generation,
        keys: ['touched.epub', 'replaced.epub'],
      );
      // AAAA becomes BBBB at the same size; the other is only touched.
      location.contents['replaced.epub'] = [3, 3, 3, 3];
      await scanAndVerify([
        location.file('touched.epub', 'm2', 4),
        location.file('replaced.epub', 'm2', 4),
      ]);
      expect(await marks(locations), {
        'touched.epub': false,
        'replaced.epub': true,
      });
      expect(await locations.unverifiedKeys(location.id), isEmpty);
    });
  });

  test(
    'unpreviewed batches respect scope and advance past unread failures',
    () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('allowed', 'Allowed');
      await locations.connect('other', 'Other');
      final entries = [
        for (var i = 0; i < 121; i++)
          LocationEntry(
            key: '$i'.padLeft(3, '0'),
            name: '$i.cbz',
            isDirectory: false,
            size: i + 1,
            revision: 'v1',
          ),
      ];
      await locations.scan('allowed', generation, entries);
      await locations.scan('other', 1, [entries.first]);
      // A comic preview from before ComicInfo was read is read again.
      await locations.savePreview(
        'allowed',
        generation,
        entries.first,
        const BookMetadata(),
      );
      expect((await locations.unpreviewedFiles(['allowed'])).first, (
        locationId: 'allowed',
        key: '000',
      ));
      await locations.savePreview(
        'allowed',
        generation,
        entries.first,
        const BookMetadata(
          publication: PublicationMetadata(
            comicInspected: true,
            comicManga: false,
          ),
        ),
        comicPreview: 1,
      );
      final first = await locations.unpreviewedFiles(['allowed']);
      expect(first, hasLength(50));
      expect(first.first, (locationId: 'allowed', key: '001'));
      // None of this batch acquired a preview; a cursor must still progress.
      final second = await locations.unpreviewedFiles([
        'allowed',
      ], after: first.last);
      final last = await locations.unpreviewedFiles([
        'allowed',
      ], after: second.last);
      expect(second, hasLength(50));
      expect(last, hasLength(20));
      expect({...first, ...second, ...last}, hasLength(120));
      expect(last.last, (locationId: 'allowed', key: '120'));
      expect(
        await locations.unpreviewedFiles(['allowed'], after: last.last),
        isEmpty,
      );
      expect(await locations.unpreviewedFiles([]), isEmpty);
    },
  );

  test(
    'revalidation clears only failed links with identical full contents',
    () async {
      final t = await TempLibrary.create();
      final path = t.copyFixture('sample.epub', 'book.epub');
      final bytes = File(path).readAsBytesSync();
      final book = await t.importBook(path);
      final locations = LibraryLocations(t.store);
      var generation = await locations.connect('remote', 'Remote books');
      const keys = [
        'a-match',
        'b-changed',
        'c-short',
        'd-long',
        'e-missing',
        'f-offline',
        'g-denied',
      ];
      for (final key in keys) {
        await locations.locate(book.contentHash, (
          locationId: 'remote',
          key: key,
        ), generation: generation);
      }
      await locations.remove('remote');
      generation = await locations.connect('remote', 'Remote books');
      await locations.locate(book.contentHash, (
        locationId: 'remote',
        key: 'healthy',
      ), generation: generation);
      final otherGeneration = await locations.connect('other', 'Other books');
      await locations.locate(book.contentHash, (
        locationId: 'other',
        key: 'other',
      ), generation: otherGeneration);
      await locations.failed(
        book.contentHash,
        (locationId: 'other', key: 'other'),
        generation: otherGeneration,
        failure: LocationFailure.missing,
      );
      final changed = List<int>.of(bytes);
      changed[bytes.length ~/ 2] ^= 1;
      final adapter = _Location()
        ..contents.addAll({
          'a-match': bytes,
          'b-changed': changed,
          'c-short': bytes.sublist(0, bytes.length - 1),
          'd-long': [...bytes, 91],
        })
        ..failures.addAll({
          'e-missing': LocationFailure.missing,
          'f-offline': LocationFailure.offline,
          'g-denied': LocationFailure.revoked,
        });
      expect(await locations.revalidate(adapter, generation), (
        verified: 1,
        unavailable: 6,
      ));
      expect(
        {
          for (final copy in await locations.copies(book.contentHash))
            copy.locator: copy.failure,
        },
        {
          for (final key in keys)
            (locationId: 'remote', key: key): key == 'a-match'
                ? null
                : LocationFailure.revoked,
          (locationId: 'remote', key: 'healthy'): null,
          (locationId: 'other', key: 'other'): LocationFailure.missing,
        },
      );
      // A denied file must not invalidate the working connection, and a retry
      // must exclude the links already verified or healthy.
      adapter.failures.clear();
      for (final key in keys) {
        adapter.contents[key] = bytes;
      }
      expect(await locations.revalidate(adapter, generation), (
        verified: 6,
        unavailable: 0,
      ));
      expect(await locations.revalidate(adapter, generation), (
        verified: 0,
        unavailable: 0,
      ));
    },
  );

  for (final interruption in ['cancel', 'reconnect', 'remove']) {
    test(
      'revalidation cannot publish after $interruption during a read',
      () async {
        final t = await TempLibrary.create();
        final path = t.copyFixture('sample.epub', 'book.epub');
        final book = await t.importBook(path);
        final locations = LibraryLocations(t.store);
        final generation = await locations.connect('remote', 'Remote books');
        await locations.locate(book.contentHash, (
          locationId: 'remote',
          key: 'book',
        ), generation: generation);
        await locations.unavailable(
          'remote',
          generation,
          LocationFailure.offline,
        );
        final cancellation = CancellationToken();
        final adapter = _Location()
          ..contents['book'] = File(path).readAsBytesSync()
          ..started = Completer<void>()
          ..gate = Completer<void>();
        final pending = locations.revalidate(
          adapter,
          generation,
          cancellation: cancellation,
        );
        await adapter.started!.future;
        expect(
          (await locations.copies(book.contentHash)).single.failure,
          LocationFailure.offline,
        );
        if (interruption == 'cancel') cancellation.cancel();
        if (interruption == 'reconnect') {
          await locations.connect('remote', 'Remote books');
        }
        if (interruption == 'remove') await locations.remove('remote');
        final rejected = expectLater(
          pending,
          throwsA(
            isA<CoreException>().having(
              (e) => e.kind,
              'kind',
              CoreErrorKind.cancelled,
            ),
          ),
        );
        adapter.gate!.complete();
        await rejected;
        expect(
          (await locations.copies(book.contentHash)).single.failure,
          interruption == 'remove'
              ? LocationFailure.revoked
              : LocationFailure.offline,
        );
      },
    );
  }

  test(
    'removal keeps the content, reading state and notes across restart',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('files', 'My books');
      await locations.locate(book.contentHash, (
        locationId: 'files',
        key: 'opaque-document-id',
      ), generation: generation);
      await Bookmarks(t.store).toggle(book.id, 2, title: 'Read again');
      await ReadingState(t.store).save(
        book.id,
        const ReadingPosition(unit: 0, offset: 17, zoom: 1),
        unitCount: 1,
      );
      await Annotations(t.store).createNote(
        book.id,
        const BookAnchor(),
        'Keep this note when the folder is gone.',
      );
      await locations.remove('files');

      final unavailable = (await t.library.page()).books.single;
      expect(unavailable.id, book.id);
      expect(unavailable.contentHash, book.contentHash);
      expect(unavailable.locationFailure, LocationFailure.revoked);
      expect(
        (await Bookmarks(t.store).list(book.id)).single.title,
        'Read again',
      );
      expect(
        (await locations.copies(book.contentHash)).single.failure,
        LocationFailure.revoked,
      );
      final databasePath = t.store.path;
      await t.store.close();
      final reopened = await Store.open(databasePath);
      addTearDown(reopened.close);
      expect(
        (await LibraryLocations(
          reopened,
        ).copies(book.contentHash)).single.failure,
        LocationFailure.revoked,
      );
      expect(
        (await Bookmarks(reopened).list(book.id)).single.title,
        'Read again',
      );
      expect((await ReadingState(reopened).load(book.id))!.offset, 17);
      expect(
        (await Annotations(reopened).summary(book.id)).latest,
        'Keep this note when the folder is gone.',
      );
    },
  );

  test(
    'reads ranges and failures affect locators, never content identity',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('remote', 'Remote books');
      for (final key in ['a', 'b']) {
        await locations.locate(book.contentHash, (
          locationId: 'remote',
          key: key,
        ), generation: generation);
      }
      final adapter = _Location();
      expect(
        await locations
            .read(adapter, generation, book.contentHash, 'a', start: 1, end: 4)
            .expand((chunk) => chunk)
            .toList(),
        [7, 11, 19],
      );
      for (final failure in [
        LocationFailure.missing,
        LocationFailure.offline,
      ]) {
        adapter.failure = failure;
        await expectLater(
          locations
              .read(adapter, generation, book.contentHash, 'a')
              .drain<void>(),
          throwsA(
            isA<LocationException>().having(
              (e) => e.failure,
              'failure',
              failure,
            ),
          ),
        );
        final copies = await locations.copies(book.contentHash);
        expect(copies.first.failure, failure);
        expect(copies.last.failure, isNull);
        expect((await t.library.get(book.id))!.locationFailure, isNull);
      }
      await locations.unavailable(
        'remote',
        generation,
        LocationFailure.missing,
      );
      expect(
        (await locations.copies(book.contentHash)).map((copy) => copy.failure),
        everyElement(LocationFailure.missing),
      );
      adapter.failure = null;
      await locations
          .read(adapter, generation, book.contentHash, 'b')
          .drain<void>();
      expect(
        (await locations.copies(book.contentHash)).first.failure,
        LocationFailure.missing,
      );
      expect((await locations.copies(book.contentHash)).last.failure, isNull);
      adapter.failure = LocationFailure.revoked;
      await expectLater(
        locations
            .read(adapter, generation, book.contentHash, 'a')
            .drain<void>(),
        throwsA(isA<LocationException>()),
      );
      expect(
        (await locations.copies(book.contentHash)).map((e) => e.failure),
        everyElement(LocationFailure.revoked),
      );
      final unavailable = (await t.library.get(book.id))!;
      expect(unavailable.contentHash, book.contentHash);
      expect(unavailable.locationFailure, LocationFailure.revoked);
    },
  );

  test('old reads cannot restore a removed or reconnected grant', () async {
    final t = await TempLibrary.create();
    final book = await t.importBook(t.copyFixture('sample.epub', 'book.epub'));
    final locations = LibraryLocations(t.store);
    final oldGeneration = await locations.connect('remote', 'Remote books');
    await locations.locate(book.contentHash, (
      locationId: 'remote',
      key: 'a',
    ), generation: oldGeneration);
    final gate = Completer<void>();
    final started = Completer<void>();
    final adapter = _Location()
      ..gate = gate
      ..started = started;
    final reading = locations
        .read(adapter, oldGeneration, book.contentHash, 'a')
        .drain<void>();
    await started.future;
    await locations.remove('remote');
    final generation = await locations.connect('remote', 'Reconnected');
    gate.complete();
    await reading;
    expect(
      (await locations.copies(book.contentHash)).single.failure,
      LocationFailure.revoked,
    );
    await expectLater(
      locations.locate(book.contentHash, (
        locationId: 'remote',
        key: 'b',
      ), generation: oldGeneration),
      throwsA(isA<LocationException>()),
    );
    adapter.gate = null;
    await locations
        .read(adapter, generation, book.contentHash, 'a')
        .drain<void>();
    expect((await locations.copies(book.contentHash)).single.failure, isNull);

    final revokedGate = Completer<void>();
    final revokedStarted = Completer<void>();
    adapter
      ..gate = revokedGate
      ..started = revokedStarted;
    final staleSuccess = locations
        .read(adapter, generation, book.contentHash, 'a')
        .drain<void>();
    await revokedStarted.future;
    await expectLater(
      locations
          .read(
            _Location()..failure = LocationFailure.revoked,
            generation,
            book.contentHash,
            'a',
          )
          .drain<void>(),
      throwsA(isA<LocationException>()),
    );
    revokedGate.complete();
    await staleSuccess;
    expect(
      (await locations.copies(book.contentHash)).single.failure,
      LocationFailure.revoked,
    );
  });

  test('a reconnected folder lists its opened books as books again', () async {
    final t = await TempLibrary.create();
    final book = await t.importBook(t.copyFixture('sample.epub', 'book.epub'));
    final locations = LibraryLocations(t.store);
    const copy = LocationEntry(
      key: 'id:book',
      name: 'book.epub',
      isDirectory: false,
      size: 1234,
      revision: '3',
    );
    const other = LocationEntry(
      key: 'id:other',
      name: 'other.epub',
      isDirectory: false,
      size: 99,
      revision: '1',
    );
    final first = await locations.connect('first', 'Google Drive');
    await locations.scan('first', first, [copy, other]);
    await locations.admit('first', first, copy, book.contentHash);
    await locations.locate(book.contentHash, (
      locationId: 'first',
      key: copy.key,
    ), generation: first);
    await locations.remove('first');
    await locations.clearCatalog('first');
    expect(
      (await t.library.get(book.id))!.locationFailure,
      LocationFailure.revoked,
    );

    // The same file, unchanged, under a new grant is the book, not a new
    // candidate beside an unavailable book.
    final second = await locations.connect('second', 'Google Drive');
    expect(await locations.scan('second', second, [copy, other]), {copy.key});
    expect((await locations.catalog()).single.entry.key, other.key);
    expect((await t.library.get(book.id))!.locationFailure, isNull);
    final located = (await locations.copies(book.contentHash)).single;
    expect(located.locator, (locationId: 'second', key: copy.key));
    expect(located.failure, isNull);

    // A file changed since it was opened is a candidate again; the book stays
    // unavailable until its bytes are read.
    await locations.remove('second');
    await locations.clearCatalog('second');
    final changed = LocationEntry(
      key: copy.key,
      name: copy.name,
      isDirectory: false,
      size: copy.size,
      revision: '4',
    );
    final third = await locations.connect('third', 'Google Drive');
    expect(await locations.scan('third', third, [changed]), isEmpty);
    expect((await locations.catalog()).single.entry.key, copy.key);
    expect(
      (await t.library.get(book.id))!.locationFailure,
      LocationFailure.revoked,
    );
    expect(
      (await locations.copies(book.contentHash)).single.locator.locationId,
      'second',
    );
  });

  test(
    'a reconnected folder does not locate a book it only admitted',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      final locations = LibraryLocations(t.store);
      const copy = LocationEntry(
        key: 'id:book',
        name: 'book.epub',
        isDirectory: false,
        size: 1234,
        revision: '3',
      );
      // A local import owns its content: the folder copy is admitted as a
      // duplicate, never located.
      final first = await locations.connect('first', 'Google Drive');
      await locations.scan('first', first, [copy]);
      await locations.admit('first', first, copy, book.contentHash);
      expect(await locations.copies(book.contentHash), isEmpty);
      await locations.remove('first');
      await locations.clearCatalog('first');

      final second = await locations.connect('second', 'Google Drive');
      expect(await locations.scan('second', second, [copy]), {copy.key});
      expect(await locations.catalog(), isEmpty);
      expect(await locations.copies(book.contentHash), isEmpty);
      final kept = (await t.library.get(book.id))!;
      expect(kept.located, false);
      expect(kept.locationFailure, isNull);
    },
  );

  test('a reconnected folder keeps its removed books off the shelf', () async {
    final t = await TempLibrary.create();
    final book = await t.importBook(t.copyFixture('sample.epub', 'book.epub'));
    final locations = LibraryLocations(t.store);
    const copy = LocationEntry(
      key: 'id:book',
      name: 'book.epub',
      isDirectory: false,
      size: 1234,
      revision: '3',
    );
    final first = await locations.connect('first', 'Google Drive');
    await locations.admit('first', first, copy, book.contentHash);
    expect((await t.library.remove(book.id)).removed, true);
    await locations.remove('first');
    await locations.clearCatalog('first');
    expect(await locations.hidden(), isEmpty);

    final second = await locations.connect('second', 'Google Drive');
    expect(await locations.scan('second', second, [copy]), {copy.key});
    expect(await locations.catalog(), isEmpty);
    final hidden = (await locations.hidden()).single;
    expect(hidden.locationId, 'second');
    expect(hidden.entry.key, copy.key);
    expect(hidden.contentHash, book.contentHash);

    // Unhidden, the file is offered again from its new connection.
    await locations.unhide((locationId: 'second', key: copy.key));
    expect((await locations.catalog()).single.entry.key, copy.key);
  });

  test('changing a connection’s folder keeps its opened books known', () async {
    final t = await TempLibrary.create();
    final book = await t.importBook(t.copyFixture('sample.epub', 'book.epub'));
    final locations = LibraryLocations(t.store);
    const copy = LocationEntry(
      key: 'id:book',
      name: 'book.epub',
      isDirectory: false,
      size: 1234,
      revision: '3',
    );
    final generation = await locations.connect('drive', 'Google Drive');
    await locations.scan('drive', generation, [copy]);
    await locations.admit('drive', generation, copy, book.contentHash);
    await locations.locate(book.contentHash, (
      locationId: 'drive',
      key: copy.key,
    ), generation: generation);
    // The listing is forgotten with the folder; the book is not.
    await locations.clearCatalog('drive');
    expect(await locations.scan('drive', generation, [copy]), {copy.key});
    expect(await locations.catalog(), isEmpty);
    expect((await t.library.get(book.id))!.locationFailure, isNull);
    // A folder without the file loses its admission and marks it missing.
    expect(await locations.scan('drive', generation, []), isEmpty);
    expect(
      (await t.library.get(book.id))!.locationFailure,
      LocationFailure.missing,
    );
  });

  test(
    'a removed source book stays off the shelf until its file changes',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('remote', 'Remote books');
      const copy = LocationEntry(
        key: 'books/copy.epub',
        name: 'copy.epub',
        isDirectory: false,
        size: 1234,
        revision: 'r1',
      );
      const spare = LocationEntry(
        key: 'books/spare.epub',
        name: 'spare.epub',
        isDirectory: false,
        size: 1234,
        revision: 'r7',
      );
      await locations.admit('remote', generation, copy, book.contentHash);
      await locations.admit('remote', generation, spare, book.contentHash);
      await locations.locate(book.contentHash, (
        locationId: 'remote',
        key: copy.key,
      ), generation: generation);
      await Annotations(t.store).createNote(
        book.id,
        const BookAnchor(),
        'Keep this note across a removal.',
      );

      expect((await t.library.remove(book.id)).removed, true);
      expect((await t.library.page()).books, isEmpty);
      // The next complete scan sees both files unchanged and offers neither.
      expect(await locations.scan('remote', generation, [copy, spare]), {
        copy.key,
        spare.key,
      });
      expect(await locations.catalog(), isEmpty);
      expect(
        (await locations.hidden()).map((file) => file.entry.key),
        unorderedEquals([copy.key, spare.key]),
      );

      // Changed bytes at a hidden key are a new candidate; a file that is
      // gone is forgotten.
      final replaced = LocationEntry(
        key: copy.key,
        name: copy.name,
        isDirectory: false,
        size: 2345,
        revision: 'r2',
      );
      expect(await locations.scan('remote', generation, [replaced]), isEmpty);
      expect((await locations.catalog()).single.entry.key, copy.key);
      expect(await locations.hidden(), isEmpty);

      // Admitting the content again from the candidate brings the notes back.
      final again = await t.importBook(
        t.copyFixture('sample.epub', 'again.epub'),
      );
      expect(again.contentHash, book.contentHash);
      expect(
        (await Annotations(t.store).summary(again.id)).latest,
        'Keep this note across a removal.',
      );
      await locations.admit('remote', generation, replaced, again.contentHash);
      expect(await locations.catalog(), isEmpty);

      // Removing again hides the spare too once it is admitted, and unhiding
      // puts it back on the shelf as a candidate.
      await locations.admit('remote', generation, spare, again.contentHash);
      await t.library.remove(again.id);
      expect(await locations.scan('remote', generation, [replaced, spare]), {
        replaced.key,
        spare.key,
      });
      await locations.unhide((locationId: 'remote', key: spare.key));
      expect((await locations.catalog()).single.entry.key, spare.key);
      expect((await locations.hidden()).single.entry.key, copy.key);
      expect(await locations.scan('remote', generation, [replaced, spare]), {
        replaced.key,
      });
      expect((await locations.catalog()).single.entry.key, spare.key);
    },
  );

  test('a removed book stays hidden by content wherever it moves', () async {
    final t = await TempLibrary.create();
    final path = t.copyFixture('sample.epub', 'book.epub');
    final bytes = File(path).readAsBytesSync();
    final book = await t.importBook(path);
    final locations = LibraryLocations(t.store);
    final location = _Location();
    final generation = await locations.connect('remote', 'Remote books');
    final original = location.file('books/book.epub', 'r1', bytes.length);
    await locations.admit('remote', generation, original, book.contentHash);
    await Annotations(t.store).createNote(
      book.id,
      const BookAnchor(),
      'Keep this note across a removal.',
    );
    expect((await t.library.remove(book.id)).removed, true);

    // The same bytes moved, rewritten in place under a new revision, listed
    // without a size, and listed by a provider that reports their digest.
    final moved = location.file('archive/book.epub', 'r1', bytes.length);
    final touched = location.file('books/book.epub', 'r2', bytes.length);
    final unsized = location.file('elsewhere/book.epub', 'n1', null);
    final digested = location.file(
      'drive/book.epub',
      'd1',
      bytes.length,
      sha: book.contentHash.toUpperCase(),
    );
    // Other bytes of the same size, one unreadable now, and another size.
    final other = location.file('books/other.epub', 'o1', bytes.length);
    final unreadable = location.file('books/offline.epub', 'u1', bytes.length);
    final larger = location.file('books/larger.epub', 'l1', bytes.length + 1);
    location.contents
      ..[moved.key] = bytes
      ..[touched.key] = bytes
      ..[unsized.key] = bytes
      ..[other.key] = [...bytes.take(bytes.length - 1), bytes.last ^ 1]
      ..[larger.key] = [...bytes, 0];
    location.failures[unreadable.key] = LocationFailure.offline;
    final listing = [
      moved,
      touched,
      unsized,
      digested,
      other,
      unreadable,
      larger,
    ];

    expect(await locations.scan('remote', generation, listing), {digested.key});
    // Files that may be the removed content are not offered before they are
    // read.
    expect(
      (await locations.catalog()).map((file) => file.entry.key),
      unorderedEquals([larger.key]),
    );
    expect(await locations.hideRemovedCopies(location, generation), {
      moved.key,
      touched.key,
      unsized.key,
      unreadable.key,
    });
    expect(
      location.reads,
      unorderedEquals([
        moved.key,
        touched.key,
        unsized.key,
        other.key,
        unreadable.key,
      ]),
    );
    expect(
      (await locations.catalog()).map((file) => file.entry.key),
      unorderedEquals([other.key, larger.key]),
    );
    expect(
      {
        for (final hidden in await locations.hidden())
          hidden.entry.key: hidden.contentHash,
      },
      {
        moved.key: book.contentHash,
        touched.key: book.contentHash,
        unsized.key: book.contentHash,
        digested.key: book.contentHash,
      },
    );

    // The next scan reads only what it could not read before.
    location
      ..reads.clear()
      ..failures.clear()
      ..contents[unreadable.key] = bytes;
    expect(await locations.scan('remote', generation, listing), {
      moved.key,
      touched.key,
      unsized.key,
      digested.key,
    });
    expect(await locations.hideRemovedCopies(location, generation), {
      unreadable.key,
    });
    expect(location.reads, [unreadable.key]);

    // A digest the provider reports now outranks the one read before.
    final reported = location.file(
      other.key,
      other.revision!,
      bytes.length,
      sha: book.contentHash,
    );
    final relisted = [...listing.where((e) => e != other), reported];
    expect(
      await locations.scan('remote', generation, relisted),
      contains(other.key),
    );
    expect((await locations.catalog()).map((file) => file.entry.key), [
      larger.key,
    ]);

    // Added again, the content brings its notes back and is no longer
    // removed: a new copy is offered without being read.
    final again = await t.importBook(
      t.copyFixture('sample.epub', 'again.epub'),
    );
    expect(again.contentHash, book.contentHash);
    expect(
      (await Annotations(t.store).summary(again.id)).latest,
      'Keep this note across a removal.',
    );
    final copy = location.file('books/copy.epub', 'c1', bytes.length);
    location.reads.clear();
    await locations.scan('remote', generation, [...relisted, copy]);
    expect(await locations.hideRemovedCopies(location, generation), isEmpty);
    expect(location.reads, isEmpty);
    expect(
      (await locations.catalog()).map((file) => file.entry.key),
      contains(copy.key),
    );
  });

  test(
    'removed content replacing an admitted file retires that admission',
    () async {
      final t = await TempLibrary.create();
      final kept = await t.importBook(t.copyFixture('sample.epub', 'a.epub'));
      final pdf = t.copyFixture('sample.pdf', 'b.pdf');
      final pdfBytes = File(pdf).readAsBytesSync();
      final removed = await t.importBook(pdf);
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect('remote', 'Remote books');
      final first = location.file('shelf/book', 'r1', kept.fileSize);
      await locations.admit('remote', generation, first, kept.contentHash);
      await locations.locate(kept.contentHash, (
        locationId: 'remote',
        key: first.key,
      ), generation: generation);
      await t.library.remove(removed.id);

      // The removed book's bytes now sit where the kept one was admitted.
      final replaced = location.file(first.key, 'r2', pdfBytes.length);
      location.contents[replaced.key] = pdfBytes;
      await locations.scan('remote', generation, [replaced]);
      expect(await locations.hideRemovedCopies(location, generation), {
        replaced.key,
      });
      expect(
        (await locations.hidden()).single.contentHash,
        removed.contentHash,
      );
      // The kept book stays, missing at that key, and the file is not read
      // again while it is unchanged.
      expect(
        (await locations.copies(kept.contentHash)).single.failure,
        LocationFailure.missing,
      );
      expect((await t.library.get(kept.id))!.title, kept.title);
      location.reads.clear();
      expect(await locations.scan('remote', generation, [replaced]), {
        replaced.key,
      });
      expect(await locations.hideRemovedCopies(location, generation), isEmpty);
      expect(location.reads, isEmpty);
    },
  );

  test('unhiding offers one file and keeps its other copies hidden', () async {
    final t = await TempLibrary.create();
    final path = t.copyFixture('sample.epub', 'book.epub');
    final bytes = File(path).readAsBytesSync();
    final book = await t.importBook(path);
    final locations = LibraryLocations(t.store);
    final location = _Location();
    final generation = await locations.connect('remote', 'Remote books');
    await t.library.remove(book.id);
    final first = location.file('a.epub', 'a1', bytes.length);
    final second = location.file('b.epub', 'b1', bytes.length);
    location.contents
      ..[first.key] = bytes
      ..[second.key] = bytes;
    Future<List<String>> offered(List<LocationEntry> listing) async {
      await locations.scan('remote', generation, listing);
      await locations.hideRemovedCopies(location, generation);
      return [for (final file in await locations.catalog()) file.entry.key];
    }

    expect(await offered([first, second]), isEmpty);
    await locations.unhide((locationId: 'remote', key: first.key));
    expect(await offered([first, second]), [first.key]);
    expect((await locations.hidden()).single.entry.key, second.key);
    // Moved, the unhidden file is a copy like any other.
    final moved = location.file('c.epub', 'c1', bytes.length);
    location.contents[moved.key] = bytes;
    expect(await offered([moved, second]), isEmpty);
  });

  test('reading removed copies stops once the connection goes', () async {
    final t = await TempLibrary.create();
    final path = t.copyFixture('sample.epub', 'book.epub');
    final bytes = File(path).readAsBytesSync();
    final book = await t.importBook(path);
    final locations = LibraryLocations(t.store);
    final location = _Location();
    final generation = await locations.connect('remote', 'Remote books');
    await t.library.remove(book.id);
    final first = location.file('a.epub', 'a1', bytes.length);
    final second = location.file('b.epub', 'b1', bytes.length);
    location.contents
      ..[first.key] = bytes
      ..[second.key] = bytes;
    await locations.scan('remote', generation, [first, second]);
    // The first file goes while it is read, so it fails to verify.
    location.stats.remove(first.key);
    location
      ..gate = Completer<void>()
      ..started = Completer<void>();
    final reading = locations.hideRemovedCopies(location, generation);
    await location.started!.future;
    await locations.remove('remote');
    location.gate!.complete();
    await expectLater(
      reading,
      throwsA(
        isA<LocationException>().having(
          (error) => error.failure,
          'failure',
          LocationFailure.revoked,
        ),
      ),
    );
    expect(location.reads, [first.key]);
  });

  test('a revisionless hidden copy is read again, not trusted', () async {
    final t = await TempLibrary.create();
    final path = t.copyFixture('sample.epub', 'book.epub');
    final bytes = File(path).readAsBytesSync();
    final book = await t.importBook(path);
    final locations = LibraryLocations(t.store);
    final location = _Location();
    final generation = await locations.connect('remote', 'Remote books');
    await t.library.remove(book.id);
    final copy = LocationEntry(
      key: 'copy.epub',
      name: 'copy.epub',
      isDirectory: false,
      size: bytes.length,
    );
    location.stats[copy.key] = copy;
    location.contents[copy.key] = bytes;
    Future<List<String>> offered() async {
      await locations.scan('remote', generation, [copy]);
      await locations.hideRemovedCopies(location, generation);
      return [for (final file in await locations.catalog()) file.entry.key];
    }

    expect(await offered(), isEmpty);
    expect((await locations.hidden()).single.entry.key, copy.key);
    // Other bytes of the same length at the same key, still without a
    // revision, are offered once read.
    location.contents[copy.key] = [
      ...bytes.take(bytes.length - 1),
      bytes.last ^ 1,
    ];
    expect(await offered(), [copy.key]);
    expect(await locations.hidden(), isEmpty);
  });

  test(
    'a file unhidden before a re-add is hidden by the next removal',
    () async {
      final t = await TempLibrary.create();
      final path = t.copyFixture('sample.epub', 'book.epub');
      final bytes = File(path).readAsBytesSync();
      final book = await t.importBook(path);
      final locations = LibraryLocations(t.store);
      final location = _Location();
      final generation = await locations.connect('remote', 'Remote books');
      final copy = location.file('copy.epub', 'c1', bytes.length);
      location.contents[copy.key] = bytes;
      await t.library.remove(book.id);
      await locations.scan('remote', generation, [copy]);
      await locations.hideRemovedCopies(location, generation);
      expect(await locations.catalog(), isEmpty);

      // Added again from a local file, the folder copy is still hidden; the
      // reader unhides it, then removes the book once more.
      final again = await t.importBook(
        t.copyFixture('sample.epub', 'again.epub'),
      );
      await locations.unhide((locationId: 'remote', key: copy.key));
      await t.library.remove(again.id);
      await locations.scan('remote', generation, [copy]);
      await locations.hideRemovedCopies(location, generation);
      expect(await locations.catalog(), isEmpty);
      expect((await locations.hidden()).single.entry.key, copy.key);
    },
  );

  test(
    'a hidden file taken over from a removed connection retires the admission at its key',
    () async {
      final t = await TempLibrary.create();
      final kept = await t.importBook(t.copyFixture('sample.epub', 'a.epub'));
      final removed = await t.importBook(t.copyFixture('sample.pdf', 'b.pdf'));
      final locations = LibraryLocations(t.store);
      final old = await locations.connect('old', 'Old drive');
      final removedFile = LocationEntry(
        key: 'shelf/book',
        name: 'book',
        isDirectory: false,
        size: removed.fileSize,
        revision: 'r9',
      );
      await locations.admit('old', old, removedFile, removed.contentHash);
      await t.library.remove(removed.id);
      await locations.remove('old');

      final current = await locations.connect('new', 'New drive');
      final keptFile = LocationEntry(
        key: removedFile.key,
        name: 'book',
        isDirectory: false,
        size: kept.fileSize,
        revision: 'r1',
      );
      await locations.admit('new', current, keptFile, kept.contentHash);
      await locations.locate(kept.contentHash, (
        locationId: 'new',
        key: keptFile.key,
      ), generation: current);

      // The file at that key is now the removed connection's hidden one.
      expect(await locations.scan('new', current, [removedFile]), {
        removedFile.key,
      });
      final hidden = (await locations.hidden()).single;
      expect(hidden.locationId, 'new');
      expect(hidden.contentHash, removed.contentHash);
      expect(
        (await locations.copies(kept.contentHash)).single.failure,
        LocationFailure.missing,
      );
      // No admission names the kept book at that key any more.
      expect(await locations.scan('new', current, [keptFile]), isEmpty);
    },
  );

  test(
    'a file unhidden here is not taken over hidden from a removed connection',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      final locations = LibraryLocations(t.store);
      final first = await locations.connect('first', 'First');
      final second = await locations.connect('second', 'Second');
      final copy = LocationEntry(
        key: 'a',
        name: 'a.epub',
        isDirectory: false,
        size: book.fileSize,
        revision: 'r1',
        sha256: book.contentHash,
      );
      await t.library.remove(book.id);
      expect(await locations.scan('first', first, [copy]), {copy.key});
      expect(await locations.scan('second', second, [copy]), {copy.key});
      await locations.unhide((locationId: 'first', key: copy.key));
      await locations.remove('second');

      expect(await locations.scan('first', first, [copy]), isEmpty);
      expect(
        [for (final file in await locations.catalog()) file.locationId],
        ['first'],
      );
      // The removed connection keeps its own hidden record.
      expect(
        await t.store.read(
          (db) => db
              .select('SELECT location_id FROM library_hidden_source_files')
              .map((row) => row.columnAt(0))
              .toList(),
        ),
        ['second'],
      );
    },
  );

  test('a listed negative size is an unknown size', () async {
    final t = await TempLibrary.create();
    final path = t.copyFixture('sample.epub', 'book.epub');
    final bytes = File(path).readAsBytesSync();
    final book = await t.importBook(path);
    final locations = LibraryLocations(t.store);
    final location = _Location();
    final generation = await locations.connect('remote', 'Remote books');
    await t.library.remove(book.id);
    final copy = location.file('copy.epub', 'c1', -1);
    location.contents[copy.key] = bytes;
    await locations.scan('remote', generation, [copy]);
    expect(await locations.catalog(), isEmpty);
    expect(await locations.hideRemovedCopies(location, generation), {copy.key});
    expect((await locations.hidden()).single.entry.key, copy.key);
  });

  test(
    'removed contents carry over every hidden file of an older store',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      final before = await Store.open(
        path,
        migrations: schemaMigrations.where((m) => m.version <= 20).toList(),
      );
      final kept = 'd' * 64;
      await before.transaction((db) {
        db.execute(
          "INSERT INTO library_locations (id, label) VALUES ('l', 'L')",
        );
        db.execute(
          'INSERT INTO books (title, format, file_path, storage_kind, '
          'original_path, content_hash, file_size) '
          "VALUES ('Kept', 'epub', '/kept.epub', 'referenced', '/kept.epub', ?, 5)",
          [kept],
        );
        for (final (key, hash, size) in [
          ('unsized', 'a' * 64, null),
          ('invalid', 'b' * 64, -1),
          ('sized', 'c' * 64, 10),
          ('sized-again', 'c' * 64, 10),
          ('conflicting', 'e' * 64, 100),
          ('conflicting-again', 'e' * 64, 101),
          ('conflicting-invalid', 'e' * 64, -1),
          ('kept', kept, 5),
        ]) {
          db.execute(
            'INSERT INTO library_hidden_source_files '
            '(location_id, locator_key, content_hash, size, revision) '
            "VALUES ('l', ?, ?, ?, 'r')",
            [key, hash, size],
          );
        }
      });
      await before.close();

      final store = await Store.open(path);
      addTearDown(store.close);
      expect(
        await store.read(
          (db) => {
            for (final row in db.select(
              'SELECT content_hash, size FROM library_removed_contents',
            ))
              row.columnAt(0) as String: row.columnAt(1) as int?,
          },
        ),
        {'a' * 64: null, 'b' * 64: null, 'c' * 64: 10, 'e' * 64: null},
      );
    },
  );
}

final class _Location implements LibraryLocation {
  LocationFailure? failure;
  final contents = <String, List<int>>{};
  final failures = <String, LocationFailure>{};
  final reads = <String>[];
  final stats = <String, LocationEntry>{};
  Completer<void>? gate;

  /// A listed file, which [stat] reports as listed.
  LocationEntry file(String key, String revision, int? size, {String? sha}) =>
      stats[key] = LocationEntry(
        key: key,
        name: key.split('/').last,
        isDirectory: false,
        size: size,
        revision: revision,
        sha256: sha,
      );
  Completer<void>? started;

  @override
  String get id => 'remote';

  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) async* {
    reads.add(key);
    if (failures[key] ?? failure case final failure?) {
      throw LocationException(failure);
    }
    if (started?.isCompleted == false) started!.complete();
    await gate?.future;
    yield (contents[key] ?? [3, 7, 11, 19, 23]).sublist(start, end);
  }

  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();

  @override
  Future<LocationEntry> stat(
    String key, {
    CancellationToken? cancellation,
  }) async =>
      stats[key] ?? (throw const LocationException(LocationFailure.missing));

  @override
  Future<LocationEntry> write(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();
}

/// SHA-256 and Dropbox's content hash of [bytes], computed independently of
/// the code under test.
Future<({String sha256, String dropbox})> _dropboxAndSha(
  List<int> bytes,
) async {
  const block = 4 * 1024 * 1024;
  final parts = <int>[];
  for (var i = 0; i < bytes.length; i += block) {
    parts.addAll(
      sha256.convert(bytes.sublist(i, min(i + block, bytes.length))).bytes,
    );
  }
  return (
    sha256: sha256.convert(bytes).toString(),
    dropbox: sha256.convert(parts).toString(),
  );
}
