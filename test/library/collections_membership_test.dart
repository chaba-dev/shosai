import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' as core;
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

/// Adding books to collections, taking them out and moving them (RFD 24),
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

  Future<void> start() async {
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
      pickCollection: (collections, {required containing, required books}) {
        picked.add(([for (final c in collections) c.name], containing, books));
        return Future.value(pick);
      },
      nameCollection: (_, {required creating, refusal}) async => name,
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

  test('the book menu adds a book at the end of the collection picked, '
      'with those it is in checked', () async {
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

  test('removing and moving change the open collection, and its books '
      'stay in the library', () async {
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
    // The first card cannot move earlier, nor the last later.
    expect(c.model.collectionMove(card('Alpha').id, later: false), isNull);
    expect(c.model.collectionMove(card('Gamma').id, later: true), isNull);
    await choose('Alpha', EditionAction.moveLater);
    expect(await titlesIn(collection), ['Gamma', 'Alpha']);
    await choose('Alpha', EditionAction.moveEarlier);
    expect(await titlesIn(collection), ['Alpha', 'Gamma']);
  });

  test('a move against a collection changed since its page showed is '
      'refused and moves nothing', () async {
    await start();
    c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
    await idle();
    c.dispatch(LibraryCollectionSelected(c.model.collections!.single));
    await idle();
    final now = await shelf.collectionPage(collection, sourceLocations: []);
    await shelf.moveInCollection(
      collection,
      now.editions.last.id,
      before: now.editions.first.id,
      snapshot: now.snapshot!,
      sourceLocations: [],
    );
    await choose('Alpha', EditionAction.moveLater);
    expect(c.model.error, 'The collection changed. Look again.');
    expect(await titlesIn(collection), ['Gamma', 'Alpha', 'Beta']);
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

  test('a filtered move passes only the card shown next, and hidden cards '
      'keep their place', () async {
    await shelf.addToCollection(collection, await zulu());
    await start();
    await openCollection();
    c.dispatch(const LibraryFormatChanged(FlutterBookFormat.epub));
    await idle();
    expect(c.model.editions!.map((x) => x.displayFile.title), [
      'Alpha',
      'Beta',
      'Gamma',
    ]);
    await choose('Beta', EditionAction.moveLater);
    expect(await titlesIn(collection), ['Alpha', 'Gamma', 'Beta', 'Zulu']);
    await choose('Beta', EditionAction.moveEarlier);
    expect(await titlesIn(collection), ['Alpha', 'Beta', 'Gamma', 'Zulu']);
  });

  test('a removal cancelled before it is written removes nothing', () async {
    await start();
    await openCollection();
    final snapshot = (await shelf.collectionPage(
      collection,
      sourceLocations: [],
    )).snapshot!;
    c.dispatch(
      LibraryCollectionRemoveRequested(card('Alpha').id, (
        collection: collection,
        snapshot: snapshot,
      )),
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
    expect(titles.take(3), ['Alpha', 'Beta', 'Gamma']);
  });
}
