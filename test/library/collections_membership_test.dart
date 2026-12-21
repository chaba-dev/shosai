import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_epub/shosai_epub.dart' show EpubSeriesSource;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/library/controller.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

final class _Pdf implements PdfEngine {
  @override
  Future<PdfEngineDocument> open(String path) => throw UnimplementedError();
}

/// Adds Delta, Epsilon and Zeta beside the three books every test starts
/// with, then gives each book in [metadata], as [encoded, title], its
/// publication facts. A top-level function, so the transaction the store
/// sends to its isolate holds plain values alone.
Future<void> _addWithSeries(ShosaiCore data, List<List<String>> metadata) =>
    data.store.transaction((db) {
      for (final (i, title) in ['Delta', 'Epsilon', 'Zeta'].indexed) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES (?,'epub',?,'referenced',?,?,1024,1)''',
          [
            title,
            '/books/${i + 3}.epub',
            '/books/${i + 3}.epub',
            '${i + 4}'.padLeft(64, '0'),
          ],
        );
      }
      for (final row in metadata) {
        db.execute(
          'UPDATE books SET publication_metadata = ? WHERE title = ?',
          row,
        );
      }
      db.execute('UPDATE edition_page_state SET dirty = 1');
    });

/// Adding books to collections and taking them out (RFD 24),
/// through the library controller over a real store.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ShosaiCore data;
  late ApplicationBridge bridge;
  late LibraryController c;
  late core.LibraryEditions shelf;
  late String collection;
  EditionChoice? choice;
  Completer<void>? showing;
  Completer<EditionChoice?>? dialog;
  CollectionPick? pick;
  String? name;
  final picked = <(List<String>, Set<String>, int)>[];

  Future<void> idle() async {
    for (var i = 0; i < 500 && (!c.model.loaded || c.model.busy); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(c.model.busy, false);
  }

  Future<List<String>> keysOf(String title, List<String> locations) async {
    final edition = (await shelf.page(sourceLocations: locations)).editions
        .singleWhere((e) => e.displayFile.title == title);
    return (await shelf.seriesFiles([
      edition.id,
    ], sourceLocations: locations)).values.single.keys;
  }

  Future<List<String>> titlesIn(String id, [List<String>? locations]) async => [
    for (final e in (await shelf.collectionPage(
      id,
      sourceLocations: locations ?? await data.folders.sourceLocations(),
    )).editions)
      e.displayFile.title,
  ];

  Future<void> start({bool dialogs = true}) async {
    bridge = ApplicationBridge(data);
    c = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      pickEdition: (_, _, {series}) async {
        showing?.complete();
        return dialog == null ? choice : await dialog!.future;
      },
      pickCollection: dialogs
          ? (collections, {required containing, required books}) {
              picked.add((
                [for (final c in collections) c.name],
                containing,
                books,
              ));
              return Future.value(pick);
            }
          : null,
      nameCollection: dialogs
          ? (_, {required creating, refusal}) async => name
          : null,
    );
    c.dispatch(const LibraryStarted());
    await idle();
  }

  core.BookEdition card(String title) =>
      c.model.editions!.singleWhere((e) => e.displayFile.title == title);

  Future<void> choose(String title, EditionAction action) async {
    choice = EditionChoice(action);
    c.dispatch(LibraryEditionOpened(card(title), choose: true));
    await idle();
  }

  setUp(() async {
    picked.clear();
    showing = null;
    dialog = null;
    choice = null;
    pick = null;
    name = null;
    dir = Directory.systemTemp.createTempSync('shosai-membership-');
    data = await ShosaiCore.open(dir.path, pdfEngine: _Pdf());
    await data.store.transaction((db) {
      for (final (i, title) in ['Alpha', 'Beta', 'Gamma'].indexed) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES (?,'epub',?,'referenced',?,?,1024,1)''',
          [
            title,
            '/books/$i.epub',
            '/books/$i.epub',
            '${i + 1}'.padLeft(64, '0'),
          ],
        );
      }
    });
    shelf = core.LibraryEditions(data.store);
    collection = await shelf.createCollection(
      'Shelf',
      files: [
        for (final title in ['Alpha', 'Beta', 'Gamma'])
          ...await keysOf(title, []),
      ],
    );
  });
  tearDown(() async {
    c.dispose();
    await bridge.drain();
    await data.close();
    dir.deleteSync(recursive: true);
  });

  test('the book menu adds a book to the collection picked, with those it '
      'is in checked', () async {
    final other = await shelf.createCollection(
      'Other',
      files: await keysOf('Beta', []),
    );
    await start();
    pick = (id: other);
    await choose('Gamma', EditionAction.addToCollection);
    expect(c.model.error, isNull);
    expect(picked.single.$1, ['Other', 'Shelf']);
    expect(picked.single.$2, {collection});
    expect(picked.single.$3, 1);
    expect(await titlesIn(other), ['Beta', 'Gamma']);
    // Added again, it keeps its place.
    await choose('Beta', EditionAction.addToCollection);
    expect(picked.last.$2, {collection, other});
    expect(await titlesIn(other), ['Beta', 'Gamma']);
  });

  test('New collection… names a collection holding the book, and a '
      'dismissed picker changes nothing', () async {
    await start();
    await choose('Beta', EditionAction.addToCollection);
    expect((await shelf.collections(sourceLocations: [])).map((c) => c.name), [
      'Shelf',
    ]);
    pick = (id: null);
    name = 'Fresh';
    await choose('Beta', EditionAction.addToCollection);
    final fresh = (await shelf.collections(sourceLocations: []))
        .singleWhere((c) => c.name == 'Fresh');
    expect(await titlesIn(fresh.id), ['Beta']);
  });

  test('removing changes the open collection, and its books stay in the '
      'library', () async {
    await start();
    c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
    await idle();
    c.dispatch(LibraryCollectionSelected(c.model.collections!.single));
    await idle();
    await choose('Beta', EditionAction.removeFromCollection);
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), ['Alpha', 'Gamma']);
    expect((await shelf.page(sourceLocations: [])).editions, hasLength(3));
    expect(
      [for (final e in c.model.editions!) e.displayFile.title],
      ['Alpha', 'Gamma'],
    );
  });

  Future<void> openCollection() async {
    c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
    await idle();
    c.dispatch(
      LibraryCollectionSelected(
        c.model.collections!.singleWhere((x) => x.id == collection),
      ),
    );
    await idle();
  }

  /// Adds a PDF titled Zulu to the library.
  Future<List<String>> zulu() async {
    await data.store.transaction((db) {
      db.execute(
        '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES ('Zulu','pdf','/books/z.pdf','referenced','/books/z.pdf',?,1024,1)''',
        ['9'.padLeft(64, '0')],
      );
    });
    return keysOf('Zulu', []);
  }

  /// Groups Zulu's PDF with Alpha's EPUB into one edition.
  Future<void> groupZuluWithAlpha() async {
    final editions = (await shelf.page(sourceLocations: [])).editions;
    await shelf.group(
      editions.singleWhere((x) => x.displayFile.title == 'Zulu').id,
      editions.singleWhere((x) => x.displayFile.title == 'Alpha').id,
      sources: [],
    );
  }

  test('a destination holding only another file of the card\'s edition is '
      'not checked, and takes the add', () async {
    final alpha = await keysOf('Alpha', []);
    final other = await shelf.createCollection('Other', files: await zulu());
    await groupZuluWithAlpha();
    await start();
    await openCollection();
    // The card in Shelf holds only Alpha's EPUB.
    final partial = c.model.editions!.singleWhere(
      (x) => x.files.any((f) => f.key == alpha.single),
    );
    expect(partial.files.map((f) => f.key), alpha);
    pick = (id: other);
    choice = const EditionChoice(EditionAction.addToCollection);
    c.dispatch(LibraryEditionOpened(partial, choose: true));
    await idle();
    expect(picked.single.$2, {collection});
    expect(c.model.error, isNull);
    expect(
      (await shelf.collectionEdition(
        other,
        partial.id,
        sourceLocations: [],
      ))?.files,
      hasLength(2),
    );
  });

  test('a removal cancelled before it is written removes nothing', () async {
    await start();
    await openCollection();
    final snapshot = (await shelf.collectionPage(
      collection,
      sourceLocations: [],
    )).snapshot!;
    c.dispatch(
      LibraryCollectionRemoveRequested(
        [card('Alpha').id],
        (collection: collection, snapshot: snapshot),
      ),
    );
    c.dispatch(const LibraryOperationCancelled());
    await idle();
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), ['Alpha', 'Beta', 'Gamma']);
  });

  test('a removal chosen while the shelf reads again is made', () async {
    await start();
    await openCollection();
    showing = Completer<void>();
    dialog = Completer<EditionChoice?>();
    c.dispatch(const LibraryQueryChanged('a'));
    c.dispatch(LibraryEditionOpened(card('Alpha'), choose: true));
    await showing!.future;
    void chooseDuringRead() {
      if (c.model.loading && !dialog!.isCompleted) {
        dialog!.complete(
          const EditionChoice(EditionAction.removeFromCollection),
        );
      }
    }

    c.addListener(chooseDuringRead);
    await dialog!.future.timeout(const Duration(seconds: 5));
    await idle();
    c.removeListener(chooseDuringRead);
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), ['Beta', 'Gamma']);
  });

  test('a removal chosen from a menu checks the page that opened it, not '
      'one loaded while it was open', () async {
    final alpha = await keysOf('Alpha', []);
    final pdf = await zulu();
    await groupZuluWithAlpha();
    await start();
    await openCollection();
    final partial = c.model.editions!.singleWhere(
      (x) => x.files.any((f) => f.key == alpha.single),
    );
    expect(partial.files, hasLength(1));
    showing = Completer<void>();
    dialog = Completer<EditionChoice?>();
    c.dispatch(const LibraryQueryChanged('a'));
    c.dispatch(LibraryEditionOpened(partial, choose: true));
    await showing!.future;
    // The PDF joins while the menu is open, and the page reloads with it.
    await shelf.addToCollection(collection, pdf);
    for (
      var i = 0;
      i < 300 && !c.model.editions!.any((e) => e.files.length == 2);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(c.model.editions!.any((e) => e.files.length == 2), isTrue);
    while (c.model.loading) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    dialog!.complete(const EditionChoice(EditionAction.removeFromCollection));
    await idle();
    expect(c.model.error, 'The collection changed. Look again.');
    expect(
      (await shelf.collectionEdition(
        collection,
        partial.id,
        sourceLocations: [],
      ))?.files,
      hasLength(2),
    );
  });

  test('a series card adds every book on its page', () async {
    final series = await shelf.createSeries('Run', [
      for (final title in ['Gamma', 'Alpha']) ...await keysOf(title, []),
    ]);
    final empty = await shelf.createCollection('Empty');
    await start();
    final summary = c.model.series.values.singleWhere((s) => s.id == series);
    pick = (id: empty);
    c.dispatch(LibraryCollectSeriesRequested(summary));
    await idle();
    expect(c.model.error, isNull);
    expect(picked.single.$3, 2);
    expect(await titlesIn(empty), ['Alpha', 'Gamma']);
  });

  test('a series card adds every book on its page, also one that folds '
      'into a bigger series', () async {
    core.EpubSeriesAssertion named(String name, String position) => (
      source: EpubSeriesSource.epub3,
      name: name,
      position: position,
      identifier: null,
    );
    String metadata(String title, List<core.EpubSeriesAssertion> series) =>
        core.PublicationMetadata(
          title: title,
          contributors: const ['Kim'],
          epubSeries: series,
        ).encode();
    // Gamma's file names both series, and folds into Big, the one with
    // more books.
    final books = {
      'Alpha': [named('Run', '1')],
      'Beta': [named('Run', '2')],
      'Gamma': [named('Run', '3'), named('Big', '1')],
      'Delta': [named('Big', '2')],
      'Epsilon': [named('Big', '3')],
      'Zeta': [named('Big', '4')],
    };
    await _addWithSeries(data, [
      for (final MapEntry(key: title, value: series) in books.entries)
        [metadata(title, series), title],
    ]);
    final empty = await shelf.createCollection('Empty');
    await start();
    final summary = c.model.series.values.singleWhere((s) => s.name == 'Run');
    // Run's card stands for Alpha and Beta alone; its page lists Gamma too.
    expect(summary.assignedCount, 2);
    expect(summary.memberCount, 3);
    pick = (id: empty);
    c.dispatch(LibraryCollectSeriesRequested(summary));
    await idle();
    expect(c.model.error, isNull);
    expect(picked.single.$3, 3);
    expect(await titlesIn(empty), ['Alpha', 'Beta', 'Gamma']);
  });

  test('select mode adds the chosen books and ends', () async {
    final empty = await shelf.createCollection('Empty');
    await start();
    final shelfOrder = [for (final e in c.model.editions!) e.id];
    c.dispatch(LibrarySelectionStarted(shelfOrder.last));
    c.dispatch(LibrarySelectionToggled(shelfOrder.first));
    pick = (id: empty);
    c.dispatch(const LibraryCollectionAddRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(c.model.selection, isNull);
    expect(
      await titlesIn(empty),
      [
        for (final id in [shelfOrder.first, shelfOrder.last])
          c.model.editions!.singleWhere((e) => e.id == id).displayFile.title,
      ]..sort(),
    );
  });

  test('Select all then Collection adds every book the shelf lists', () async {
    final empty = await shelf.createCollection('Empty');
    await start();
    c.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await idle();
    c.dispatch(const LibrarySelectionStarted());
    c.dispatch(const LibrarySelectAllRequested());
    await idle();
    expect(c.model.selection, hasLength(3));
    pick = (id: empty);
    c.dispatch(const LibraryCollectionAddRequested());
    await idle();
    expect(await titlesIn(empty), ['Alpha', 'Beta', 'Gamma']);
  });

  group('Add from library', () {
    late String target;

    Future<void> addFromLibrary() async {
      c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
      await idle();
      c.dispatch(
        LibraryCollectionSelected(
          c.model.collections!.singleWhere((each) => each.id == target),
        ),
      );
      await idle();
      c.dispatch(const LibraryCollectionAddFromLibraryRequested());
      await idle();
    }

    setUp(() async {
      // A series would fold Alpha and Gamma into one card on All books.
      await shelf.createSeries('Aaa', [
        ...await keysOf('Alpha', []),
        ...await keysOf('Gamma', []),
      ]);
      target = await shelf.createCollection(
        'Target',
        files: await keysOf('Gamma', []),
      );
    });

    test('shows every book, keeps those the collection holds unchosen, and '
        'adds the chosen ones there without asking', () async {
      await start();
      await addFromLibrary();
      expect(c.model.addingTo?.id, target);
      expect(c.model.activeCollection, isNull);
      expect(c.model.selection, isEmpty);
      expect(c.model.series, isEmpty);
      expect([for (final e in c.model.editions!) e.displayFile.title]..sort(), [
        'Alpha',
        'Beta',
        'Gamma',
      ]);
      expect(c.model.holds(card('Gamma')), isTrue);
      expect(c.model.holds(card('Alpha')), isFalse);
      c.dispatch(LibrarySelectionToggled(card('Gamma').id));
      expect(c.model.selection, isEmpty);
      c.dispatch(const LibrarySelectAllRequested());
      await idle();
      expect(c.model.selection, {card('Alpha').id, card('Beta').id});
      c.dispatch(const LibraryCollectionAddRequested());
      await idle();
      expect(c.model.error, isNull);
      expect(picked, isEmpty);
      expect(await titlesIn(target), ['Alpha', 'Beta', 'Gamma']);
      // The add returns to the collection's page.
      expect(c.model.activeCollection?.id, target);
      expect(c.model.addingTo, isNull);
      expect(c.model.selection, isNull);
      expect(
        [for (final e in c.model.editions!) e.displayFile.title],
        ['Alpha', 'Beta', 'Gamma'],
      );
    });

    test('a range leaves out the books the collection holds', () async {
      await start();
      c.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
      await idle();
      await addFromLibrary();
      // Title order on the unfolded shelf: Alpha, Beta, Gamma.
      c.dispatch(LibrarySelectionToggled(card('Alpha').id));
      c.dispatch(const LibrarySelectThroughRequested());
      c.dispatch(LibrarySelectionToggled(card('Gamma').id));
      expect(c.model.selection, {card('Alpha').id, card('Beta').id});
    });

    test(
      'a book the collection gains while chosen leaves the selection',
      () async {
        await start();
        await addFromLibrary();
        c.dispatch(LibrarySelectionToggled(card('Beta').id));
        expect(c.model.selectionAnchor, card('Beta').id);
        // Another writer adds it meanwhile.
        await shelf.addToCollection(target, await keysOf('Beta', []));
        c.dispatch(const LibraryRefreshed());
        await idle();
        expect(c.model.holds(card('Beta')), isTrue);
        expect(c.model.selection, isEmpty);
        expect(c.model.selectionAnchor, isNull);
      },
    );

    for (final offPage in [false, true]) {
      test(
        'a folder book chosen by its listing leaves the selection once its '
        'bytes join the collection (${offPage ? 'off' : 'on'} the page)',
        () async {
          final source = Directory('${dir.path}/source')..createSync();
          File('packages/shosai_core/test/fixtures/sample.epub')
              .copySync('${source.path}/listed.epub');
          await data.folders.add(
            LibraryConnection('listed', 'Listed', 'folder', {
              'kind': 'path',
              'grant': source.path,
            }),
          );
          await start();
          await addFromLibrary();
          final listed = c.model.editions!.singleWhere(
            (e) => e.files.single.key.startsWith('source:'),
          );
          final chosenBy = listed.files.single.key;
          c.dispatch(LibrarySelectionToggled(listed.id));
          c.dispatch(LibrarySelectionToggled(card('Beta').id));
          if (offPage) {
            // A filter hides the chosen book; the selection keeps it.
            c.dispatch(const LibraryQueryChanged('Beta'));
            await Future<void>.delayed(const Duration(milliseconds: 300));
            await idle();
            expect(c.model.editions!.any((e) => e.id == listed.id), isFalse);
          }
          // Its digest is read, and another writer adds its bytes.
          await data.folders.readSeriesFiles([
            (locationId: 'listed', key: 'listed.epub'),
          ]);
          await shelf.addToCollection(target, [chosenBy]);
          c.dispatch(const LibraryRefreshed());
          await idle();
          if (!offPage) {
            final now = c.model.editions!.singleWhere((e) => e.id == listed.id);
            // Its card is named by its bytes now, not its listing.
            expect(
              core.seriesFilesOf(now, const {}).keys.single,
              startsWith('hash:'),
            );
            expect(c.model.holds(now), isTrue);
          }
          expect(c.model.selection, {card('Beta').id});
          // The add still names the books by the files they were chosen by.
          c.dispatch(const LibraryCollectionAddRequested());
          await idle();
          expect(c.model.error, isNull);
          expect(await titlesIn(target), contains('Beta'));
        },
      );
    }

    test(
      'a folder scanned while adding shows no rows that open a reader',
      () async {
        await start();
        await addFromLibrary();
        var provisional = false;
        void watch() {
          if (c.model.addingTo != null && c.model.provisional.isNotEmpty) {
            provisional = true;
          }
        }

        c.addListener(watch);
        addTearDown(() => c.removeListener(watch));
        final source = Directory('${dir.path}/source')..createSync();
        File('packages/shosai_core/test/fixtures/sample.epub')
            .copySync('${source.path}/new.epub');
        await data.folders.add(
          LibraryConnection('new', 'New', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        c.dispatch(const LibraryRefreshed());
        await idle();
        expect(c.model.addingTo?.id, target);
        expect(provisional, isFalse);
      },
    );

    for (final hide in [false, true]) {
      test('a first scan ${hide ? 'withholds' : 'shows'} provisional rows '
          'with Hide 18+ ${hide ? 'on' : 'off'}', () async {
        await data.librarySettings.saveHideAdult(hide);
        await start();
        var provisional = false;
        void watch() {
          if (c.model.provisional.isNotEmpty) provisional = true;
        }

        c.addListener(watch);
        addTearDown(() => c.removeListener(watch));
        final source = Directory('${dir.path}/source')..createSync();
        File('packages/shosai_core/test/fixtures/sample.epub')
            .copySync('${source.path}/new.epub');
        await data.folders.add(
          LibraryConnection('new', 'New', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        c.dispatch(const LibraryRefreshed());
        await idle();
        expect(provisional, !hide);
      });
    }

    test('adds without the picker and namer the add does not use', () async {
      await start(dialogs: false);
      await addFromLibrary();
      c.dispatch(LibrarySelectionToggled(card('Beta').id));
      c.dispatch(const LibraryCollectionAddRequested());
      await idle();
      expect(c.model.error, isNull);
      expect(await titlesIn(target), ['Beta', 'Gamma']);
      expect(c.model.activeCollection?.id, target);
    });

    test('Cancel returns to the collection and adds nothing', () async {
      await start();
      await addFromLibrary();
      c.dispatch(LibrarySelectionToggled(card('Beta').id));
      c.dispatch(const LibrarySelectionCancelled());
      await idle();
      expect(c.model.addingTo, isNull);
      expect(c.model.activeCollection?.id, target);
      expect(c.model.selection, isNull);
      expect(await titlesIn(target), ['Gamma']);
    });
  });

  test('books chosen past the loaded pages join once the shelf reloads its '
      'first page', () async {
    await data.store.transaction((db) {
      for (var i = 0; i < 60; i++) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES (?,'epub',?,'referenced',?,?,1024,1)''',
          [
            'Later ${i.toString().padLeft(3, '0')}',
            '/bulk/$i.epub',
            '/bulk/$i.epub',
            (i + 100).toRadixString(16).padLeft(64, '0'),
          ],
        );
      }
    });
    final empty = await shelf.createCollection('Empty');
    await start();
    c.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await idle();
    c.dispatch(const LibraryMoreRequested());
    await idle();
    final last = c.model.editions!.last;
    final previous = c.model.editions![c.model.editions!.length - 2];
    expect(
      [previous.displayFile.title, last.displayFile.title],
      ['Later 058', 'Later 059'],
    );
    // Chosen, then the shelf reloads its first page.
    c.dispatch(LibrarySelectionStarted(last.id));
    c.dispatch(LibrarySelectionToggled(previous.id));
    c.dispatch(const LibraryRefreshed());
    await idle();
    expect(c.model.editions, hasLength(50));
    expect(c.model.selection, {last.id, previous.id});
    pick = (id: empty);
    c.dispatch(const LibraryCollectionAddRequested());
    await idle();
    expect(await titlesIn(empty), ['Later 058', 'Later 059']);
  });

  test('a book chosen under a filter joins once the filter clears', () async {
    final empty = await shelf.createCollection('Empty');
    await start();
    c.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await idle();
    c.dispatch(const LibraryQueryChanged('Gamma'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await idle();
    expect(c.model.editions!.single.displayFile.title, 'Gamma');
    c.dispatch(LibrarySelectionStarted(card('Gamma').id));
    c.dispatch(const LibraryQueryChanged(''));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await idle();
    expect(c.model.editions!.map((e) => e.displayFile.title), [
      'Alpha',
      'Beta',
      'Gamma',
    ]);
    c.dispatch(LibrarySelectionToggled(card('Beta').id));
    expect(c.model.selection, {card('Beta').id, card('Gamma').id});
    pick = (id: empty);
    c.dispatch(const LibraryCollectionAddRequested());
    await idle();
    expect(await titlesIn(empty), ['Beta', 'Gamma']);
  });

  test('a book chosen again after Select all on a folded shelf keeps its '
      'place on the shelf', () async {
    await zulu();
    await shelf.createSeries('Aaa', [
      ...await keysOf('Alpha', []),
      ...await keysOf('Zulu', []),
    ]);
    final empty = await shelf.createCollection('Empty');
    await start();
    c.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await idle();
    // The series card leads the shelf.
    expect(c.model.series.containsKey(c.model.editions!.first.id), isTrue);
    c.dispatch(const LibrarySelectionStarted());
    c.dispatch(const LibrarySelectAllRequested());
    await idle();
    final beta = card('Beta').id;
    c.dispatch(LibrarySelectionToggled(beta));
    c.dispatch(LibrarySelectionToggled(beta));
    expect(c.model.selection, {beta, card('Gamma').id});
    pick = (id: empty);
    c.dispatch(const LibraryCollectionAddRequested());
    await idle();
    expect(await titlesIn(empty), ['Beta', 'Gamma']);
  });

  test('a book standing for a series card is not counted as shown', () async {
    await shelf.createSeries('Aaa', [
      ...await keysOf('Alpha', []),
      ...await keysOf('Gamma', []),
    ]);
    final empty = await shelf.createCollection('Empty');
    await start();
    c.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await idle();
    final representative = c.model.series.keys.single;
    c.dispatch(const LibraryFormatChanged(FlutterBookFormat.epub));
    await idle();
    final title = c.model.editions!
        .singleWhere((e) => e.id == representative)
        .displayFile
        .title;
    c.dispatch(LibrarySelectionStarted(representative));
    c.dispatch(LibrarySelectionToggled(card('Beta').id));
    // Folded again, the book stands for the series card.
    c.dispatch(const LibraryFormatChanged(null));
    await idle();
    expect(c.model.series.containsKey(c.model.editions!.first.id), isTrue);
    pick = (id: empty);
    c.dispatch(const LibraryCollectionAddRequested());
    await idle();
    expect(await titlesIn(empty), ['Beta', title]..sort());
  });

  test(
    'the books chosen when Collection is pressed are the ones added',
    () async {
      final empty = await shelf.createCollection('Empty');
      await start();
      c.dispatch(LibrarySelectionStarted(card('Alpha').id));
      pick = (id: empty);
      c.dispatch(const LibraryCollectionAddRequested());
      // Chosen otherwise while the add prepares.
      c.dispatch(LibrarySelectionToggled(card('Alpha').id));
      c.dispatch(LibrarySelectionToggled(card('Beta').id));
      await idle();
      expect(picked.single.$3, 1);
      expect(await titlesIn(empty), ['Alpha']);
    },
  );

  test('an unopened book from a folder, listed by its revision, is read '
      'and added', () async {
    final source = Directory('${dir.path}/source')..createSync();
    File('packages/shosai_core/test/fixtures/sample.epub')
        .copySync('${source.path}/first.epub');
    await data.folders.add(
      LibraryConnection('source', 'Books', 'folder', {
        'kind': 'path',
        'grant': source.path,
      }),
    );
    await data.folders.discover();
    await start();
    final unopened = c.model.editions!.singleWhere(
      (e) => e.files.single.book == null,
    );
    // Known only by its listing until it is read.
    expect(
      core.seriesFilesOf(unopened, const {}).keys.single,
      startsWith('source:'),
    );
    pick = (id: collection);
    choice = const EditionChoice(EditionAction.addToCollection);
    c.dispatch(LibraryEditionOpened(unopened, choose: true));
    await idle();
    expect(c.model.error, isNull);
    final titles = await titlesIn(collection);
    expect(titles, hasLength(4));
    expect(titles, containsAll(['Alpha', 'Beta', 'Gamma']));
  });

  int revisionOf(String? snapshot) => int.parse(snapshot!.split('.').last);

  test('select mode in a collection removes the chosen books together, '
      'leaves them in the library and ends', () async {
    final other = await shelf.createCollection(
      'Other',
      files: [...await keysOf('Alpha', []), ...await keysOf('Gamma', [])],
    );
    await start();
    await openCollection();
    final before = (await shelf.collectionPage(
      collection,
      sourceLocations: [],
    )).snapshot;
    // Chosen against the collection's order.
    c.dispatch(LibrarySelectionStarted(card('Gamma').id));
    c.dispatch(LibrarySelectionToggled(card('Alpha').id));
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(c.model.selection, isNull);
    expect(await titlesIn(collection), ['Beta']);
    expect(c.model.editions!.map((e) => e.displayFile.title), ['Beta']);
    expect((await shelf.page(sourceLocations: [])).editions, hasLength(3));
    expect(await titlesIn(other), ['Alpha', 'Gamma']);
    // One change, not one per book.
    final after = (await shelf.collectionPage(
      collection,
      sourceLocations: [],
    )).snapshot;
    expect(revisionOf(after), revisionOf(before) + 1);
  });

  test('Select all in a collection chooses every card it lists past the '
      'loaded page, and only those its filter shows', () async {
    await data.store.transaction((db) {
      for (var i = 0; i < 60; i++) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES (?,'epub',?,'referenced',?,?,1024,1)''',
          [
            'Later ${i.toString().padLeft(3, '0')}',
            '/bulk/$i.epub',
            '/bulk/$i.epub',
            (i + 100).toRadixString(16).padLeft(64, '0'),
          ],
        );
      }
    });
    final all = await shelf.shelfBooks(sourceLocations: []);
    final everything = await shelf.createCollection(
      'Everything',
      files: [for (final f in all.values) ...f.keys],
    );
    collection = everything;
    await start();
    await openCollection();
    expect(c.model.editions, hasLength(50));
    c.dispatch(const LibraryQueryChanged('Later 00'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await idle();
    c.dispatch(const LibrarySelectionStarted());
    c.dispatch(const LibrarySelectAllRequested());
    await idle();
    expect(c.model.selection, hasLength(10));
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    final left = [
      for (final e in (await shelf.collectionPage(
        everything,
        sourceLocations: [],
        limit: 500,
      )).editions)
        e.displayFile.title,
    ];
    expect(left, hasLength(53));
    expect(left.where((t) => t.startsWith('Later 00')), isEmpty);
    c.dispatch(const LibraryQueryChanged(''));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await idle();
    c.dispatch(const LibrarySelectionStarted());
    c.dispatch(const LibrarySelectAllRequested());
    await idle();
    expect(c.model.selection, hasLength(53));
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(await titlesIn(everything), isEmpty);
    expect(await shelf.shelfBooks(sourceLocations: []), hasLength(63));
  });

  /// Adds Zulu to the end of the collection, as another change would.
  Future<void> changeElsewhere() async =>
      shelf.addToCollection(collection, await zulu());

  test('a collection sorted elsewhere since its first page is read again '
      'from the start in that sort, not appended to', () async {
    await data.store.transaction((db) {
      for (var i = 0; i < 60; i++) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES (?,'epub',?,'referenced',?,?,1024,1)''',
          [
            'Later ${i.toString().padLeft(3, '0')}',
            '/bulk/$i.epub',
            '/bulk/$i.epub',
            (i + 100).toRadixString(16).padLeft(64, '0'),
          ],
        );
      }
    });
    final all = await shelf.shelfBooks(sourceLocations: []);
    collection = await shelf.createCollection(
      'Everything',
      files: [for (final f in all.values) ...f.keys],
    );
    await start();
    await openCollection();
    expect(c.model.editions, hasLength(50));
    expect(c.model.editions!.first.displayFile.title, 'Alpha');
    // Another writer sorts it Z to A; membership is unchanged.
    const descending = core.CollectionSort(
      core.LibrarySort.title,
      descending: true,
    );
    await shelf.sortCollection(collection, descending);
    c.dispatch(const LibraryMoreRequested());
    await idle();
    final titles = [for (final e in c.model.editions!) e.displayFile.title];
    expect(titles, hasLength(63));
    expect(titles.toSet(), hasLength(63));
    expect(titles.take(2), ['Later 059', 'Later 058']);
    expect(c.model.activeCollection!.sort, descending);
  });

  test('sort choices made while one is saved keep the last', () async {
    await start();
    await openCollection();
    c.dispatch(
      const LibraryCollectionSortChanged(
        core.CollectionSort(core.LibrarySort.recent, descending: true),
      ),
    );
    c.dispatch(
      const LibraryCollectionSortChanged(
        core.CollectionSort(core.LibrarySort.recent),
      ),
    );
    c.dispatch(
      const LibraryCollectionSortChanged(
        core.CollectionSort(core.LibrarySort.author, descending: true),
      ),
    );
    const last = core.CollectionSort(core.LibrarySort.author, descending: true);
    expect(c.model.activeCollection!.sort, last);
    Future<core.CollectionSort> saved() async =>
        (await shelf.collection(collection, sourceLocations: []))!.sort;
    for (var i = 0; i < 200 && await saved() != last; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await idle();
    expect(await saved(), last);
    expect(c.model.activeCollection!.sort, last);
    expect(c.model.error, isNull);
  });

  group('a sort choice whose save fails', () {
    // The store refuses to save Recent.
    setUp(
      () => data.store.transaction(
        (db) => db.execute('''CREATE TRIGGER no_recent
          BEFORE UPDATE OF sort ON collections WHEN NEW.sort = 'recent'
          BEGIN SELECT RAISE(ABORT, 'refused'); END'''),
      ),
    );
    Future<core.CollectionSort> saved() async =>
        (await shelf.collection(collection, sourceLocations: []))!.sort;

    test('says so and shows the sort saved when it is the latest', () async {
      await start();
      await openCollection();
      c.dispatch(
        const LibraryCollectionSortChanged(
          core.CollectionSort(core.LibrarySort.recent, descending: true),
        ),
      );
      for (var i = 0; i < 200 && c.model.error == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await idle();
      expect(c.model.error, isNotNull);
      expect(await saved(), core.CollectionSort.initial);
      expect(c.model.activeCollection!.sort, core.CollectionSort.initial);
    });

    Future<void> failRecent() async {
      c.dispatch(
        const LibraryCollectionSortChanged(
          core.CollectionSort(core.LibrarySort.recent, descending: true),
        ),
      );
      for (var i = 0; i < 200 && c.model.error == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await idle();
      expect(c.model.error, isNotNull);
    }

    Future<void> sortByAuthor() async {
      const author = core.CollectionSort(core.LibrarySort.author);
      c.dispatch(const LibraryCollectionSortChanged(author));
      for (var i = 0; i < 200 && await saved() != author; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await idle();
      expect(c.model.activeCollection!.sort, author);
    }

    test('is ended by the next sort saved there', () async {
      await start();
      await openCollection();
      await failRecent();
      await sortByAuthor();
      expect(c.model.error, isNull);
    });

    test('leaves a later failure of another kind showing', () async {
      await start();
      await openCollection();
      await failRecent();
      final sortFailure = c.model.error;
      // A removal checked against a page that is gone fails on its own.
      c.dispatch(
        LibraryCollectionRemoveRequested(
          [card('Alpha').id],
          (collection: collection, snapshot: 'gone'),
        ),
      );
      await idle();
      final removal = c.model.error;
      expect(removal, allOf(isNotNull, isNot(sortFailure)));
      await sortByAuthor();
      expect(c.model.error, removal);
    });

    test('leaves a reader failure after it showing', () async {
      await start();
      await openCollection();
      await failRecent();
      final sortFailure = c.model.error;
      // Another writer takes the shown book out before the reader opens it.
      final alpha = card('Alpha');
      await shelf.removeFromCollection(
        collection,
        [alpha.id],
        snapshot: (await shelf.collectionPage(
          collection,
          sourceLocations: [],
        )).snapshot!,
        sourceLocations: [],
      );
      c.dispatch(LibraryEditionOpened(alpha));
      for (var i = 0; i < 200 && c.model.error == sortFailure; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await idle();
      final reader = c.model.error;
      expect(reader, allOf(isNotNull, isNot(sortFailure)));
      await sortByAuthor();
      expect(c.model.error, reader);
    });

    test('ends when a series is opened from the collection', () async {
      await shelf.createSeries('Run', await keysOf('Alpha', []));
      await start();
      await openCollection();
      await failRecent();
      await choose('Alpha', EditionAction.openSeries);
      expect(c.model.activeSeries?.name, 'Run');
      expect(c.model.activeCollection, isNull);
      expect(c.model.error, isNull);
    });

    test('is silent when a later choice follows it', () async {
      await start();
      await openCollection();
      c.dispatch(
        const LibraryCollectionSortChanged(
          core.CollectionSort(core.LibrarySort.recent, descending: true),
        ),
      );
      const author = core.CollectionSort(core.LibrarySort.author);
      c.dispatch(const LibraryCollectionSortChanged(author));
      for (var i = 0; i < 200 && await saved() != author; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await idle();
      expect(await saved(), author);
      expect(c.model.activeCollection!.sort, author);
      expect(c.model.error, isNull);
    });
  });

  test('closed while a sort is saved, the controller still lets its bridge '
      'go', () async {
    await start();
    await openCollection();
    const author = core.CollectionSort(core.LibrarySort.author);
    c.dispatch(const LibraryCollectionSortChanged(author));
    c.dispose();
    for (var i = 0; i < 200 && !bridge.isDisposed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      (await shelf.collection(collection, sourceLocations: []))!.sort,
      author,
    );
    expect(bridge.isDisposed, isTrue);
  });

  test('books chosen on a collection page that changed since are not '
      'removed, and the reader chooses again', () async {
    await start();
    await openCollection();
    c.dispatch(LibrarySelectionStarted(card('Alpha').id));
    c.dispatch(LibrarySelectionToggled(card('Beta').id));
    await changeElsewhere();
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, 'The collection changed. Look again.');
    expect(await titlesIn(collection), ['Alpha', 'Beta', 'Gamma', 'Zulu']);
    // Select mode stays, with nothing chosen, over the page read again.
    expect(c.model.selection, isEmpty);
    expect(c.model.editions!.map((e) => e.displayFile.title), [
      'Alpha',
      'Beta',
      'Gamma',
      'Zulu',
    ]);
    c.dispatch(LibrarySelectionToggled(card('Alpha').id));
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), ['Beta', 'Gamma', 'Zulu']);
  });

  test('a collection page read again under another snapshot empties the '
      'selection made on the page before', () async {
    await start();
    await openCollection();
    c.dispatch(LibrarySelectionStarted(card('Alpha').id));
    c.dispatch(LibrarySelectionToggled(card('Beta').id));
    await changeElsewhere();
    c.dispatch(const LibraryRefreshed());
    await idle();
    expect(c.model.selection, isEmpty);
    expect(c.model.error, 'The collection changed. Look again.');
    // Choices made on the page shown now are removed against it.
    c.dispatch(LibrarySelectionToggled(card('Beta').id));
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), ['Alpha', 'Gamma', 'Zulu']);
  });

  test('books chosen through a range into an emptied selection are removed '
      'against the page shown when they were chosen', () async {
    await start();
    await openCollection();
    c.dispatch(LibrarySelectionStarted(card('Alpha').id));
    c.dispatch(LibrarySelectionToggled(card('Alpha').id));
    expect(c.model.selection, isEmpty);
    await changeElsewhere();
    c.dispatch(const LibraryRefreshed());
    await idle();
    expect(c.model.editions!.map((e) => e.displayFile.title), [
      'Alpha',
      'Beta',
      'Gamma',
      'Zulu',
    ]);
    // Select through, then a book: chosen on the page shown now.
    c.dispatch(const LibrarySelectThroughRequested());
    c.dispatch(LibrarySelectionToggled(card('Beta').id));
    final chosen = {...c.model.selection!};
    expect(chosen, contains(card('Beta').id));
    final kept = [
      for (final title in ['Alpha', 'Beta', 'Gamma', 'Zulu'])
        if (!chosen.contains(card(title).id)) title,
    ];
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), kept);
  });

  test('Select all read under another page than the one shown is refused, '
      'and the page reads again before it is chosen', () async {
    final pdf = await zulu();
    await groupZuluWithAlpha();
    await start();
    await openCollection();
    // Alpha's card shows its EPUB alone; then its grouped PDF joins.
    expect(card('Alpha').files, hasLength(1));
    await shelf.addToCollection(collection, pdf);
    c.dispatch(const LibrarySelectionStarted());
    c.dispatch(const LibrarySelectAllRequested());
    await idle();
    expect(c.model.selection, isEmpty);
    expect(c.model.error, 'The collection changed. Look again.');
    expect(card('Alpha').files, hasLength(2));
    // Chosen on the page shown now, Select all removes what it listed.
    c.dispatch(const LibrarySelectAllRequested());
    await idle();
    expect(c.model.selection, hasLength(3));
    c.dispatch(LibrarySelectionToggled(card('Alpha').id));
    c.dispatch(LibrarySelectionToggled(card('Alpha').id));
    c.dispatch(const LibraryCollectionRemoveRequested());
    await idle();
    expect(c.model.error, isNull);
    expect(await titlesIn(collection), isEmpty);
  });
}
