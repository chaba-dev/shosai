import 'package:shosai_flutter/core/library_connection.dart';
import 'package:crypto/crypto.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/library/controller.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

final class _Pdf implements PdfEngine {
  @override
  Future<PdfEngineDocument> open(String path) => throw UnimplementedError();
}

/// Collections (RFD 24) through the library controller over a real store:
/// member-only cards, view switches during loads, a collection gone from
/// under its page, a series opened from a collection, and disposal while a
/// name is saved.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ShosaiCore data;
  late ApplicationBridge bridge;
  late LibraryController c;
  late core.LibraryEditions shelf;
  Future<void> idle() async {
    for (var i = 0; i < 500 && (!c.model.loaded || c.model.busy); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(c.model.busy, false);
  }

  List<String>? pickerFiles;
  bool goSeries = false;
  String? offered;
  late Completer<String?> name;
  final namings = <(bool, String?)>[];
  String? second;
  setUp(() async {
    name = Completer<String?>();
    namings.clear();
    second = null;
    dir = Directory.systemTemp.createTempSync('shosai-review-');
    data = await ShosaiCore.open(dir.path, pdfEngine: _Pdf());
    await data.store.transaction((db) {
      for (final (i, f) in ['epub', 'pdf'].indexed) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind, original_path, content_hash, file_size, protection_checked) VALUES (?,?,?,'referenced',?,?,1024,1)''',
          [
            'Item $i',
            f,
            '/books/$i.$f',
            '/books/$i.$f',
            '${i + 1}'.padLeft(64, '0'),
          ],
        );
      }
    });
    shelf = core.LibraryEditions(data.store);
    final es = (await shelf.page(sourceLocations: [])).editions;
    final member = es.singleWhere(
      (e) => e.displayFile.format == core.BookFormat.epub,
    );
    final other = es.singleWhere(
      (e) => e.displayFile.format == core.BookFormat.pdf,
    );
    final keys = (await shelf.seriesFiles([
      member.id,
    ], sourceLocations: []))[member.id]!.keys.toList();
    await shelf.createCollection('Research', files: keys);
    await shelf.group(other.id, member.id, sources: []);
    await shelf.createSeries('Volumes', keys);
    bridge = ApplicationBridge(data);
    c = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      nameCollection: (_, {required creating, refusal}) {
        namings.add((creating, refusal));
        return namings.length == 1 ? name.future : Future.value(second);
      },
      pickEdition: (edition, _, {series}) async {
        pickerFiles = edition.files.map((f) => f.format.name).toList();
        offered = series?.name;
        return goSeries && series != null
            ? const EditionChoice(EditionAction.openSeries)
            : null;
      },
    );
    c.dispatch(const LibraryStarted());
    await idle();
    c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
    await idle();
  });
  tearDown(() async {
    c.dispose();
    await bridge.drain();
    await data.close();
    dir.deleteSync(recursive: true);
    goSeries = false;
  });
  Future<void> enter() async {
    c.dispatch(LibraryCollectionSelected(c.model.collections!.single));
    await idle();
  }

  test('collection picker lists only the member EPUB', () async {
    await enter();
    final card = c.model.editions!.single;
    expect(card.files.map((f) => f.format.name), ['epub']);
    c.dispatch(LibraryEditionOpened(card, choose: true));
    await idle();
    expect(pickerFiles, ['epub']);
  });
  test(
    'switching during a books refresh keeps collections available',
    () async {
      c.dispatch(const LibraryViewChanged(FlutterLibraryView.books));
      c.dispatch(const LibraryRefreshed());
      c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
      await idle();
      expect(c.model.view, FlutterLibraryView.collections);
      expect(c.model.collections, isNotNull);
    },
  );
  test('missing collection returns to grid', () async {
    await enter();
    await shelf.deleteCollection(c.model.activeCollection!.id);
    c.dispatch(const LibraryRefreshed());
    await idle();
    expect(c.model.showingCollections, true);
  });
  test('open series from the collection opens the series', () async {
    await enter();
    goSeries = true;
    c.dispatch(LibraryEditionOpened(c.model.editions!.single, choose: true));
    await idle();
    expect(offered, 'Volumes');
    expect(c.model.activeSeries?.name, 'Volumes');
  });
  test('a taken name asks again for the new collection', () async {
    second = 'Fresh';
    c.dispatch(const LibraryCollectionCreateRequested());
    name.complete('research');
    await idle();
    expect(namings, [
      (true, null),
      (true, 'A collection already has that name.'),
    ]);
    expect(c.model.collections!.map((c) => c.name), ['Fresh', 'Research']);
  });
  test('disposed during create drains the bridge', () async {
    c.dispatch(const LibraryCollectionCreateRequested());
    name.complete('Late');
    // Let the controller submit its create to the store, then close it before the worker replies.
    await Future.microtask(() {});
    c.dispose();
    expect(
      (await shelf.collections(sourceLocations: [])).map((c) => c.name),
      contains('Late'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(bridge.isDisposed, true);
  });

  for (final removed in [true, false]) {
    test('a Read queued on a collection page opens the admitted file only '
        'while it is a member (removed=$removed)', () async {
      final dir = Directory.systemTemp.createTempSync('shosai-queued-');
      final data = await ShosaiCore.open(dir.path, pdfEngine: _Pdf());
      final source = Directory('${dir.path}/source')..createSync();
      final file = File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${source.path}/first.epub');
      await data.folders.add(
        LibraryConnection('source', 'Books', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      await data.folders.discover();
      // The unopened file's content is known, as a verified source is.
      await _seedDigest(
        data.store,
        sha256.convert(file.readAsBytesSync()).toString(),
      );
      final shelf = core.LibraryEditions(data.store);
      final locations = await data.folders.sourceLocations();
      final before = (await shelf.page(sourceLocations: locations))
          .editions
          .single;
      final id = await shelf.createCollection(
        'Mine',
        files: (await shelf.seriesFiles([
          before.id,
        ], sourceLocations: locations)).values.single.keys,
      );
      final dismissed = Completer<void>();
      final saved = Completer<void>();
      final reopened = Completer<void>();
      final opened = <int>[];
      final bridge = ApplicationBridge(data);
      final c = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (book) {
          opened.add(book.bookId);
          return opened.length == 1 ? dismissed.future : reopened.future;
        },
        drainReaderSaves: (_) => saved.future,
      );
      addTearDown(() async {
        c.dispose();
        for (final pending in [dismissed, saved, reopened]) {
          if (!pending.isCompleted) pending.complete();
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await bridge.drain();
        await data.close();
        dir.deleteSync(recursive: true);
      });
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 500 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(done(), isTrue);
      }

      c.dispatch(const LibraryStarted());
      await until(() => c.model.loaded && !c.model.busy);
      c.dispatch(const LibraryViewChanged(FlutterLibraryView.collections));
      await until(() => !c.model.busy);
      c.dispatch(LibraryCollectionSelected(c.model.collections!.single));
      await until(() => !c.model.busy);
      final shown = c.model.editions!.single;
      expect(shown.files.single.book, isNull);
      c.dispatch(LibraryEditionOpened(shown));
      await until(() => opened.isNotEmpty);
      dismissed.complete();
      await until(() => c.model.savingReader);
      // Read again while the reader's saves drain: it is queued.
      c.dispatch(LibraryEditionOpened(shown));
      if (removed) {
        final now = await shelf.collectionPage(id, sourceLocations: locations);
        await shelf.removeFromCollection(
          id,
          [now.editions.single.id],
          snapshot: now.snapshot!,
          sourceLocations: locations,
        );
      }
      saved.complete();
      await until(
        () => opened.length > 1 || (!removed ? false : !c.model.busy),
      );
      expect(opened, removed ? hasLength(1) : hasLength(2));
    });
  }
}

/// Records [hash] as every source file's content, as a verified source does,
/// in a closure the store's isolate can take.
Future<void> _seedDigest(core.Store store, String hash) =>
    store.transaction((db) {
      db.execute('UPDATE library_source_files SET content_hash = ?', [hash]);
      db.execute('UPDATE edition_page_state SET generation = generation + 1');
    });
