import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

import '../support/production_shell_harness.dart';

final class _UnusedPdf implements PdfEngine {
  @override
  Future<PdfEngineDocument> open(String path) => throw UnimplementedError();
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

// Keep the worker callback separate from the controller test's async context.
Future<void> _addPrecedingEditions(core.Store store, int count) =>
    store.transaction((db) {
      for (var i = 0; i < count; i++) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind,
          original_path, content_hash, file_size, protection_checked)
          VALUES (?, 'pdf', ?, 'referenced', ?, ?, 20, 1)''',
          [
            'A $i',
            '/books/preceding-$i.pdf',
            '/books/preceding-$i.pdf',
            (100 + i).toRadixString(16).padLeft(64, '0'),
          ],
        );
      }
    });

void main() {
  late Directory directory;
  late ShosaiCore data;
  late core.LibraryEditions shelf;
  var dataClosed = false;
  setUpAll(loadHarnessFonts);
  setUp(() async {
    dataClosed = false;
    directory = Directory.systemTemp.createTempSync('edition_picker_');
    data = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
    shelf = core.LibraryEditions(data.store);
    await data.store.transaction((db) {
      for (var i = 1; i <= 4; i++) {
        final format = i == 1 || i == 4 ? 'epub' : 'pdf';
        final name =
            'AI_Agents_and_Applications${i == 3 ? '_print' : ''}.$format';
        db.execute(
          '''INSERT INTO books(title, author, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata, display_name,
          protection_checked)
          VALUES (?, 'Ada Lee', ?, ?, 'referenced', ?, ?, ?, ?, ?, 1)''',
          [
            i == 4
                ? 'AI Agents and Applications — Second Edition'
                : 'AI Agents and Applications',
            format,
            '/books/$i.$format',
            '/books/$name',
            '$i'.padLeft(64, '0'),
            i * 1024 * 1024,
            core.PublicationMetadata(
              title: 'AI Agents and Applications',
              contributors: ['Ada Lee'],
              language: 'en',
              edition: i == 4 ? '2' : '1',
            ).encode(),
            name,
          ],
        );
      }
    });
  });
  tearDown(() async {
    if (!dataClosed) await data.close();
    directory.deleteSync(recursive: true);
  });

  test(
    'source pages retain only loaded files and preview appended pages',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      final source = Directory('${directory.path}/source')..createSync();
      for (var i = 0; i < 121; i++) {
        File(
          '${source.path}/Synthetic ${i.toString().padLeft(3, '0')}.cbz',
        ).writeAsBytesSync(const []);
      }
      await data.folders.add(
        LibraryConnection('synthetic', 'Synthetic', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      Future<void> ready(int visible) async {
        for (var i = 0; i < 500; i++) {
          final model = controller.model;
          if (model.loaded &&
              !model.loading &&
              !model.busy &&
              model.editions?.length == visible &&
              model.sourceFiles.every((file) => file.preview != null)) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Page/previews did not settle: ${controller.model.error}');
      }

      controller.dispatch(const LibraryStarted());
      await ready(libraryPageSize);
      expect(controller.model.bookCount, 121);
      expect(controller.model.sourceFiles, hasLength(libraryPageSize));
      expect((await data.locations.previews()), hasLength(libraryPageSize));
      final first = controller.model.editions!.first.id;
      final appendStates = <LibraryCollectionState>[];
      void observeAppend() =>
          appendStates.add(controller.model.collectionState);
      controller.addListener(observeAppend);
      controller.dispatch(const LibraryMoreRequested());
      await ready(libraryPageSize * 2);
      controller.removeListener(observeAppend);
      expect(appendStates, isNotEmpty);
      expect(appendStates, everyElement(LibraryCollectionState.ready));
      expect(controller.model.editions!.first.id, first);
      expect(controller.model.sourceFiles, hasLength(libraryPageSize * 2));
      expect((await data.locations.previews()), hasLength(libraryPageSize * 2));
      controller.dispatch(const LibraryQueryChanged('Synthetic 11'));
      await ready(10);
      expect(controller.model.sourceFiles, hasLength(10));
      expect(controller.model.editions!.map((e) => e.displayFile.title), [
        for (var i = 110; i < 120; i++) 'Synthetic $i',
      ]);
      expect(controller.model.hasMore, isFalse);
      final cachedCounts = <int>[];
      void observeCached() {
        if (controller.model.showingScanShelf) {
          cachedCounts.add(controller.model.sourceFiles.length);
        }
      }

      controller.addListener(observeCached);
      controller.dispatch(const LibraryRefreshed());
      await ready(10);
      controller.removeListener(observeCached);
      expect(cachedCounts, isNotEmpty);
      expect(cachedCounts, everyElement(10));
      expect(controller.model.sourceFiles, hasLength(10));
    },
  );

  test(
    'controller resumes chosen file and removes only that copy without getting stuck',
    () async {
      final opened = <int>[];
      var choices = 0;
      var action = EditionAction.read;
      final controller = LibraryController(
        bridge: ApplicationBridge(data),
        confirmRemoval: (_) async => true,
        pickImport: () async => null,
        openBook: (book) async {
          opened.add(book.bookId);
        },
        drainReaderSaves: (_) async {},
        pickEdition: (edition, _) async {
          choices++;
          return EditionChoice(action, edition.files[2].key);
        },
      );
      addTearDown(controller.dispose);
      Future<void> ready() async {
        for (var attempt = 0; attempt < 200; attempt++) {
          if (controller.model.loaded &&
              !controller.model.loading &&
              !controller.model.busy) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Library did not become ready');
      }

      controller.dispatch(const LibraryStarted());
      await ready();
      expect(controller.model.bookCount, 2);
      var edition = controller.model.editions!.singleWhere(
        (e) => e.files.length == 3,
      );
      controller.dispatch(LibraryEditionOpened(edition));
      for (var i = 0; opened.isEmpty && i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await ready();
      expect(opened, [3]);
      expect(choices, 1);
      edition = (await shelf.page(
        sources: [],
      )).editions.singleWhere((e) => e.files.length == 3);
      controller.dispatch(LibraryEditionOpened(edition));
      for (var i = 0; opened.length < 2 && i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(opened, [3, 3]);
      expect(choices, 1);
      await ready();
      action = EditionAction.remove;
      controller.dispatch(LibraryEditionOpened(edition, choose: true));
      for (var i = 0; i < 200 && await data.library.get(3) != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await ready();
      expect(await data.library.get(3), isNull, reason: controller.model.error);
      expect(await data.library.get(1), isNotNull);
      expect(await data.library.get(2), isNotNull);
      expect(controller.model.bookCount, 2);
      expect(
        controller.model.editions!
            .singleWhere((e) => e.files.length == 2)
            .files
            .length,
        2,
      );
    },
  );

  for (final (layout, spanningRefresh) in [
    for (final layout in FlutterLibraryLayout.values)
      for (final spanningRefresh in [false, true]) (layout, spanningRefresh),
  ]) {
    testWidgets(
      'Read during close save: $layout spans refresh=$spanningRefresh',
      (tester) async {
        final dismissed = Completer<void>();
        final saved = Completer<void>();
        final reopened = Completer<void>();
        final opened = <int>[];
        var draining = false;
        final controller = LibraryController(
          bridge: ApplicationBridge(data),
          confirmRemoval: (_) async => true,
          pickImport: () async => null,
          openBook: (book) {
            opened.add(book.bookId);
            return opened.length == 1 ? dismissed.future : reopened.future;
          },
          drainReaderSaves: (_) {
            draining = true;
            return saved.future;
          },
        );
        addTearDown(
          () => tester.runAsync(() async {
            controller.dispose();
            if (!dismissed.isCompleted) dismissed.complete();
            if (!saved.isCompleted) saved.complete();
            if (!reopened.isCompleted) reopened.complete();
            await Future<void>.delayed(Duration.zero);
          }),
        );
        final widget = productionShell(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => LibraryCollection(
                model: controller.model,
                openBook: (book) =>
                    controller.dispatch(LibraryBookOpened(book)),
                openEdition: (edition, choose) => controller.dispatch(
                  LibraryEditionOpened(edition, choose: choose),
                ),
                openNotes: () {},
                removeBook: (_) {},
                loadMore: () {},
                retryPaging: () {},
                loadCover: (_) => false,
                retry: () {},
                addFirstBooks: () {},
                cancelImport: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          await data.store.transaction((db) {
            db.execute("UPDATE books SET last_read = '2026-11-09T11:00:00Z'");
            db.execute(
              "UPDATE books SET last_read = '2026-11-08T11:00:00Z' WHERE id = 4",
            );
          });
          controller.dispatch(const LibraryStarted());
          controller.dispatch(const LibraryQueryChanged('AI Agents'));
          // Complete the real query debounce before exercising close/reopen.
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await renderHarnessState(
          tester,
          widget,
          ready: () => controller.model.loaded && !controller.model.busy,
        );
        controller.dispatch(LibraryLayoutChanged(layout));
        await renderHarnessState(
          tester,
          widget,
          ready: () => !controller.model.busy,
        );
        expect(controller.model.layout, layout);
        final edition = controller.model.editions!.singleWhere(
          (edition) => edition.files.length == 1,
        );
        final card = find.byKey(ValueKey('edition-${edition.id}'));
        await tester.ensureVisible(card);
        await tester.runAsync(() => tester.tap(card));
        await renderHarnessState(
          tester,
          widget,
          ready: () => opened.length == 1,
        );
        await tester.runAsync(
          () => data.store.transaction((db) {
            db.execute(
              "UPDATE books SET last_read = '2026-11-10T11:00:00Z' WHERE id = 4",
            );
          }),
        );
        dismissed.complete();
        await renderHarnessState(tester, widget, ready: () => draining);
        // Saving only is held: no worker or reader operation is paused.
        if (spanningRefresh) {
          await captureHarnessArtifact(
            tester,
            'edition-${layout.name}-before-refresh',
          );
          final before = tester.getCenter(card);
          final touch = await tester.startGesture(before);
          saved.complete();
          await renderHarnessState(
            tester,
            widget,
            ready: () => !controller.model.busy,
          );
          expect(
            tester.getCenter(card),
            before,
            reason: 'refresh must not move a card under an active touch',
          );
          await touch.up();
          await renderHarnessState(
            tester,
            widget,
            ready: () => opened.length == 2,
          );
          expect(
            layout == FlutterLibraryLayout.grid
                ? tester.getCenter(card).dx
                : tester.getCenter(card).dy,
            isNot(layout == FlutterLibraryLayout.grid ? before.dx : before.dy),
            reason: 'Recent order must actually move the touched card or row',
          );
          await captureHarnessArtifact(
            tester,
            'edition-${layout.name}-after-refresh',
          );
        } else {
          await tester.tap(card);
          await tester.tap(card);
          await pumpHarnessFrames(tester, frames: 4);
          expect(opened, [
            4,
          ], reason: 'writes must finish before another reader');
          saved.complete();
        }
        await renderHarnessState(
          tester,
          widget,
          ready: () => opened.length == 2,
        );
        expect(opened, [
          4,
          4,
        ], reason: 'one pending Read survives the close save');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final layout in FlutterLibraryLayout.values) {
    for (final scroll in [false, true]) {
      testWidgets('scrolled close refresh with paging: $layout drag=$scroll', (
        tester,
      ) async {
        const HarnessView(size: Size(390, 844)).apply(tester);
        final rows = [
          for (var i = 0; i < 75; i++)
            core.BookEdition('$i', [
              core.EditionFile(
                key: '$i',
                title: 'Title $i',
                author: null,
                format: core.BookFormat.epub,
                name: '$i.epub',
                source: 'Shelf',
                size: 100,
                hasCover: false,
                publication: const core.PublicationMetadata(),
              ),
            ]),
        ];
        final model = ValueNotifier(
          LibraryModel(
            loaded: true,
            layout: layout,
            editions: rows,
            busy: true,
            savingReader: true,
          ),
        );
        addTearDown(model.dispose);
        final opened = <String>[];
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ValueListenableBuilder(
                valueListenable: model,
                builder: (_, current, _) => LibraryCollection(
                  model: current,
                  openBook: (_) {},
                  openEdition: (edition, _) => opened.add(edition.id),
                  openNotes: () {},
                  removeBook: (_) {},
                  loadMore: () {
                    if (!model.value.hasMore || model.value.loading) return;
                    // A real append disables Read until the next page arrives.
                    // It must not start using the held page's scroll extent.
                    model.value = model.value.copyWith(
                      busy: true,
                      loading: true,
                      loadingMore: true,
                    );
                  },
                  retryPaging: () {},
                  loadCover: (_) => false,
                  retry: () {},
                  addFirstBooks: () {},
                  cancelImport: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final target = find.byKey(const ValueKey('edition-74'));
        await tester.scrollUntilVisible(
          target,
          360,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        final touch = await tester.startGesture(tester.getCenter(target));
        final refreshed = [rows.last, ...rows.take(49)];
        model.value = model.value.copyWith(loading: true);
        await tester.pump();
        model.value = model.value.copyWith(
          editions: refreshed,
          busy: false,
          savingReader: false,
          loading: false,
          hasMore: true,
        );
        await tester.pumpAndSettle();
        expect(
          target,
          findsOneWidget,
          reason: 'the pressed item must survive a move outside the viewport',
        );
        if (scroll) await touch.moveBy(const Offset(0, -120));
        await touch.up();
        await tester.pumpAndSettle();
        expect(opened, scroll ? isEmpty : ['74']);
        expect(
          target,
          findsNothing,
          reason: 'after touch ends, the deferred move to index 0 applies',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  test(
    'a first source Read queued during close reopens its admitted book',
    () async {
      final source = Directory('${directory.path}/source')..createSync();
      File(
        'packages/shosai_core/test/fixtures/sample.epub',
      ).copySync('${source.path}/first.epub');
      await data.folders.add(
        LibraryConnection('source', 'Books', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final dismissed = Completer<void>();
      final saved = Completer<void>();
      final reopened = Completer<void>();
      final opened = <int>[];
      final controller = LibraryController(
        bridge: ApplicationBridge(data),
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (book) {
          opened.add(book.bookId);
          return opened.length == 1 ? dismissed.future : reopened.future;
        },
        drainReaderSaves: (_) => saved.future,
      );
      addTearDown(() async {
        controller.dispose();
        if (!dismissed.isCompleted) dismissed.complete();
        if (!saved.isCompleted) saved.complete();
        reopened.complete();
        await Future<void>.delayed(Duration.zero);
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final before = controller.model.editions!.singleWhere(
        (edition) =>
            edition.files.length == 1 && edition.files.single.book == null,
      );
      controller.dispatch(LibraryEditionOpened(before));
      await _until(() => opened.isNotEmpty);
      dismissed.complete();
      await _until(() => controller.model.savingReader);
      controller.dispatch(LibraryEditionOpened(before));
      saved.complete();
      await _until(() => !controller.model.busy || opened.length == 2);
      expect(opened, [opened.first, opened.first]);
      expect(controller.model.error, isNull);
      final after = controller.model.editions!.singleWhere(
        (edition) => edition.files.any((file) => file.book?.id == opened.first),
      );
      expect(after.id, isNot(before.id));
      expect(after.files.single.key, isNot(before.files.single.key));
    },
  );

  for (final (firstSource, preceding, cancelRefresh, editQuery) in [
    (false, 0, false, false),
    (false, 49, false, false),
    (false, 50, false, false),
    (true, 0, false, false),
    (false, 0, true, false),
    (false, 0, false, true),
  ]) {
    test(
      'grouped Read respects refreshed selection: source=$firstSource before=$preceding cancel=$cancelRefresh query=$editQuery',
      () async {
        await _addPrecedingEditions(data.store, preceding);
        if (firstSource) {
          final source = Directory('${directory.path}/source')..createSync();
          File(
            'packages/shosai_core/test/fixtures/sample.epub',
          ).copySync('${source.path}/first.epub');
          await data.folders.add(
            LibraryConnection('source', 'Books', 'folder', {
              'kind': 'path',
              'grant': source.path,
            }),
          );
        }
        final sources = [
          for (final file in await data.folders.discover()) file.locator,
        ];
        final editions = await shelf.all(sources: sources);
        final pdf = editions.singleWhere(
          (edition) => edition.files.any((file) => file.book?.id == 2),
        );
        final pdfFile = pdf.files.singleWhere((file) => file.book?.id == 2);
        if (firstSource) {
          final source = editions.singleWhere(
            (edition) => edition.files.any((file) => file.book == null),
          );
          await shelf.group(source.id, pdf.id, sources: sources);
        }
        await shelf.prefer(pdf.id, pdfFile.key);
        final dismissed = Completer<void>();
        final saved = Completer<void>();
        final reopened = Completer<void>();
        final opened = <FlutterBookFormat>[];
        final controller = LibraryController(
          bridge: ApplicationBridge(data),
          confirmRemoval: (_) async => false,
          pickImport: () async => null,
          pickEdition: (edition, filter) async => EditionChoice(
            EditionAction.read,
            edition.files
                .firstWhere(
                  (file) => filter == FlutterBookFormat.pdf
                      ? file.book?.id == 2
                      : firstSource
                      ? file.book == null
                      : file.format == core.BookFormat.epub,
                )
                .key,
          ),
          openBook: (book) {
            opened.add(book.format);
            return opened.length == 1 ? dismissed.future : reopened.future;
          },
          drainReaderSaves: (_) => saved.future,
        );
        addTearDown(() async {
          controller.dispose();
          if (!dismissed.isCompleted) dismissed.complete();
          if (!saved.isCompleted) saved.complete();
          reopened.complete();
          await Future<void>.delayed(Duration.zero);
        });
        controller.dispatch(const LibraryStarted());
        await _until(() => controller.model.loaded && !controller.model.busy);
        controller.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
        await _until(() => !controller.model.busy);
        if (controller.model.hasMore) {
          controller.dispatch(const LibraryMoreRequested());
          await _until(() => !controller.model.busy);
        }
        final before = controller.model.editions!.singleWhere(
          (edition) => edition.id == pdf.id,
        );
        expect(before.preferred?.format, core.BookFormat.pdf);
        controller.dispatch(LibraryEditionOpened(before, choose: true));
        await _until(() => opened.isNotEmpty);
        expect(opened, [FlutterBookFormat.epub]);
        dismissed.complete();
        await _until(() => controller.model.savingReader);
        if (!firstSource && !editQuery) {
          controller.dispatch(LibraryEditionOpened(before));
        }
        var cancelled = false;
        var editedQuery = false;
        controller.addListener(() {
          if (cancelRefresh &&
              !cancelled &&
              controller.model.loading &&
              controller.canCancel) {
            cancelled = true;
            scheduleMicrotask(
              () => controller.dispatch(const LibraryOperationCancelled()),
            );
          }
          if (editQuery &&
              !editedQuery &&
              controller.model.loading &&
              controller.model.savingReader) {
            editedQuery = true;
            scheduleMicrotask(() {
              controller.dispatch(const LibraryQueryChanged('AI Agents'));
              controller.dispatch(LibraryEditionOpened(before));
            });
          }
        });
        saved.complete();
        if (firstSource) {
          await _until(() => !controller.model.busy);
          controller.dispatch(
            const LibraryFormatChanged(FlutterBookFormat.pdf),
          );
          await _until(() => !controller.model.busy);
          final refreshed = controller.model.editions!.singleWhere(
            (edition) => edition.id == pdf.id,
          );
          controller.dispatch(LibraryEditionOpened(refreshed));
        }
        await _until(() => opened.length == 2);
        expect(cancelled, cancelRefresh);
        expect(editedQuery, editQuery);
        expect(opened, [
          FlutterBookFormat.epub,
          firstSource ? FlutterBookFormat.pdf : FlutterBookFormat.epub,
        ]);
        final stored = (await shelf.all(
          sources: sources,
        )).singleWhere((edition) => edition.id == pdf.id);
        expect(
          stored.preferred?.format,
          firstSource ? core.BookFormat.pdf : core.BookFormat.epub,
        );
        expect(controller.model.error, isNull);
      },
    );
  }

  test(
    'cancelled edition opening reloads committed changes without navigation',
    () async {
      final picker = Completer<EditionChoice?>();
      final opened = <int>[];
      final controller = LibraryController(
        bridge: ApplicationBridge(data),
        confirmRemoval: (_) async => true,
        pickImport: () async => null,
        openBook: (book) async => opened.add(book.bookId),
        drainReaderSaves: (_) async {},
        pickEdition: (_, _) => picker.future,
      );
      addTearDown(controller.dispose);
      controller.dispatch(const LibraryStarted());
      for (var i = 0; i < 200 && !controller.model.loaded; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.model.bookCount, 2);
      final edition = controller.model.editions!.first;
      controller.dispatch(LibraryEditionOpened(edition, choose: true));
      expect(controller.model.busy, isTrue);
      // A cancelled operation may already have committed an admission. Its
      // completion must still refresh the shelf, but may never open the reader.
      final imported = await data.library.importFile(
        'packages/shosai_core/test/fixtures/sample.epub',
        managed: false,
      );
      expect(imported.error, isNull);
      controller.dispatch(const LibraryOperationCancelled());
      picker.complete(null);
      for (var i = 0; i < 200 && controller.model.bookCount != 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.model.bookCount, 3);
      expect(controller.model.busy, isFalse);
      expect(opened, isEmpty);
    },
  );

  testWidgets('an unavailable file can be retried after its source returns', (
    tester,
  ) async {
    HarnessView(size: const Size(1024, 900)).apply(tester);
    final bridge = ApplicationBridge(data);
    final result = (await tester.runAsync(() async {
      final source = Directory('${directory.path}/source')..createSync();
      final file = File(
        'packages/shosai_core/test/fixtures/sample.epub',
      ).copySync('${source.path}/chosen.epub');
      final bytes = file.readAsBytesSync();
      await data.folders.add(
        LibraryConnection('source', 'Books', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final entry = (await data.folders.browse('source')).entries.single;
      final book = await data.folders.importEntry('source', entry);
      await data.fileCache.discardUnkept(book.contentHash, book.format);
      file.deleteSync();
      await expectLater(
        bridge.openLibraryBook(
          bookId: book.id,
          cancellationId: bridge.createCancellation(),
        ),
        throwsA(anything),
      );
      file.writeAsBytesSync(bytes);
      final edition = (await shelf.page(
        sources: [],
      )).editions.singleWhere((e) => e.files.any((f) => f.book?.id == book.id));
      expect(edition.files.single.unavailable, isTrue);
      return (edition, book.id);
    }))!;
    final (edition, bookId) = result;
    EditionChoice? choice;
    await tester.pumpWidget(
      productionShell(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                choice = await showShadDialog<EditionChoice>(
                  context: context,
                  builder: (_) => LibraryQuickPicker(edition: edition),
                );
              },
              child: const Text('Retry file'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Retry file'));
    await tester.pumpAndSettle();
    await captureHarnessArtifact(tester, 'editions-unavailable-retry');
    await tester.tap(find.text('chosen.epub'));
    await tester.pumpAndSettle();
    expect(choice?.action, EditionAction.read);
    expect(choice?.fileKey, edition.files.single.key);
    await tester.runAsync(() async {
      final opened = await bridge.openLibraryBook(
        bookId: bookId,
        cancellationId: bridge.createCancellation(),
      );
      expect(opened.bookId, bookId);
      bridge.releaseDocument(handle: opened.handle);
      expect((await data.library.get(bookId))!.locationFailure, isNull);
      bridge.dispose();
      await bridge.drain();
    });
  });

  testWidgets('a list row names its edition action and opens the picker', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    HarnessView(size: const Size(1440, 900)).apply(tester);
    await tester.runAsync(
      () => core.LibrarySettingsStore(
        data.store,
      ).saveLayout(core.LibraryLayout.list),
    );
    final actions = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('edition-read-as-'),
    );
    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => ApplicationBridge(data)),
      ready: () => actions.evaluate().length == 2,
    );
    // The tooltip's popup is not an accessible name: the button carries it.
    final named = find.bySemanticsLabel('Read as…');
    expect(named, findsNWidgets(2));
    expect(
      tester.getSemantics(named.first),
      isSemantics(isButton: true, hasTapAction: true),
    );
    final grouped = tester
        .widget<LibraryCollection>(find.byType(LibraryCollection))
        .model
        .editions!
        .singleWhere((edition) => edition.files.length == 3);
    // An assistive tap on the named action opens the picker.
    final node = tester.getSemantics(
      find.byKey(ValueKey('edition-read-as-${grouped.id}')),
    );
    node.owner!.performAction(node.id, ui.SemanticsAction.tap);
    await pumpHarnessFrames(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LibraryQuickPicker), findsOneWidget);
    semantics.dispose();
  });

  for (final state in [
    (390.0, false, 1.0),
    (1024.0, false, 1.0),
    (1440.0, false, 1.0),
    (1024.0, true, 1.0),
    (390.0, false, 2.0),
  ]) {
    final (width, dark, textScale) = state;
    final suffix =
        '${width.toInt()}${dark ? '-dark' : ''}${textScale == 1 ? '' : '-200pct'}';
    testWidgets('production grouped shelf and Quick picker at $suffix', (
      tester,
    ) async {
      HarnessView(size: Size(width, 900), textScale: textScale).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.library.updateProgress(1, .23);
        await data.library.updateProgress(2, .68);
        final edition = (await shelf.page(
          sources: [],
        )).editions.singleWhere((e) => e.files.length == 3);
        if (textScale == 1) {
          await shelf.prefer(
            edition.id,
            core.contentEditionKey('1'.padLeft(64, '0')),
          );
        } else {
          await data.store.transaction((db) {
            db.execute(
              "UPDATE books SET last_read = '2026-11-09T10:00:00Z' WHERE id = 1",
            );
            db.execute(
              "UPDATE books SET last_read = '2026-11-09T11:00:00Z' WHERE id = 2",
            );
          });
        }
      });
      final actions = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('edition-read-as-'),
      );
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => ApplicationBridge(data)),
        ready: () => actions.evaluate().length == 2,
      );
      await captureHarnessArtifact(tester, 'editions-shelf-$suffix');
      expect(actions, findsNWidgets(2));
      final grouped = tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model
          .editions!
          .singleWhere((edition) => edition.files.length == 3);
      final card = find.byKey(ValueKey('edition-${grouped.id}'));
      expect(
        find.descendant(
          of: card,
          matching: find.text(textScale == 1 ? '23%' : '68%'),
        ),
        findsOneWidget,
        reason: 'Show one file’s progress, never combine positions or reset it',
      );
      await tester.tap(find.byKey(ValueKey('edition-read-as-${grouped.id}')));
      // The library deliberately keeps its busy indicator while its owned
      // picker is open, so this state has no animation-free settle point.
      await pumpHarnessFrames(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LibraryQuickPicker), findsOneWidget);
      expect(find.text('AI_Agents_and_Applications.epub'), findsOneWidget);
      expect(find.text('AI_Agents_and_Applications.pdf'), findsOneWidget);
      expect(find.text('AI_Agents_and_Applications_print.pdf'), findsOneWidget);
      await captureHarnessArtifact(tester, 'editions-picker-$suffix');
      expect(tester.takeException(), isNull);
      if (width == 1024 && !dark) {
        // A legacy file without edition metadata needs explicit confirmation.
        // The known second edition must never be offered as a valid target.
        await tester.runAsync(
          () => data.store.transaction((db) {
            db.execute(
              '''INSERT INTO books(title, format, file_path, storage_kind,
              original_path, content_hash, file_size, display_name)
              VALUES ('AI Agents and Applications', 'pdf', '/books/5.pdf',
              'referenced', '/books/AI_Agents_and_Applications_ebook.pdf', ?, 1024,
              'AI_Agents_and_Applications_ebook.pdf')''',
              ['5'.padLeft(64, '0')],
            );
          }),
        );
        await tester.tap(find.text('Group with…'));
        final target = find.widgetWithText(
          ListTile,
          'AI Agents and Applications',
        );
        for (
          var attempt = 0;
          attempt < 8 && target.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)),
          );
          await pumpHarnessFrames(tester, frames: 4);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(target, findsOneWidget);
        expect(
          find.widgetWithText(
            ListTile,
            'AI Agents and Applications — Second Edition',
          ),
          findsNothing,
        );
        expect(find.byType(ShadInput), findsWidgets);
        await captureHarnessArtifact(tester, 'editions-group-dialog-1024');
        expect(tester.takeException(), isNull);
        await tester.tap(target);
        for (var attempt = 0; attempt < 20; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await pumpHarnessFrames(tester, frames: 4);
          final model = tester
              .widget<LibraryCollection>(find.byType(LibraryCollection))
              .model;
          if (!model.busy && model.editions!.any((e) => e.files.length == 4)) {
            break;
          }
        }
        final model = tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model;
        expect(model.error, isNull);
        expect(model.busy, isFalse);
        expect(
          model.editions!.map((e) => e.files.length),
          unorderedEquals([4, 1]),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      // Drain callbacks created in the fake clock before leaving it; teardown
      // alone cannot advance their microtasks after a grouping reload.
      var closed = false;
      unawaited(data.close().then((_) => closed = true));
      for (var attempt = 0; attempt < 30 && !closed; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(closed, isTrue);
      dataClosed = closed;
    });
  }

  testWidgets('Quick picker returns the distinct PDF and allows separation', (
    tester,
  ) async {
    HarnessView(size: const Size(1024, 900)).apply(tester);
    final edition = await tester.runAsync(() async {
      final locations = core.LibraryLocations(data.store);
      final generation = await locations.connect('dropbox', 'Dropbox');
      final entries = [
        for (final key in ['id:original', 'id:backup'])
          core.LocationEntry(
            key: key,
            name: 'AI_Agents_and_Applications.epub',
            isDirectory: false,
            size: 1024,
            revision: 'r1',
          ),
      ];
      await locations.scan('dropbox', generation, entries);
      for (final entry in entries) {
        await locations.admit(
          'dropbox',
          generation,
          entry,
          '1'.padLeft(64, '0'),
        );
        await locations.locate('1'.padLeft(64, '0'), (
          locationId: 'dropbox',
          key: entry.key,
        ), generation: generation);
      }
      return (await shelf.page(
        sources: [],
      )).editions.singleWhere((e) => e.files.length == 3);
    });
    EditionChoice? choice;
    await tester.pumpWidget(
      productionShell(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                choice = await showShadDialog<EditionChoice>(
                  context: context,
                  builder: (_) => LibraryQuickPicker(edition: edition!),
                );
              },
              child: const Text('Choose file'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 locations'));
    await tester.pumpAndSettle();
    expect(find.text('id:original'), findsOneWidget);
    expect(find.text('id:backup'), findsOneWidget);
    await captureHarnessArtifact(tester, 'editions-locations-1024');
    await tester.tap(find.text('2 locations'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI_Agents_and_Applications_print.pdf'));
    await tester.pumpAndSettle();
    expect(choice?.action, EditionAction.read);
    expect(choice?.fileKey, core.contentEditionKey('3'.padLeft(64, '0')));
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File actions').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Separate from group'));
    await tester.pumpAndSettle();
    expect(choice?.action, EditionAction.separate);
    expect(choice?.fileKey, core.contentEditionKey('1'.padLeft(64, '0')));
  });

  for (final (width, dark) in [
    (390.0, false),
    (1024.0, false),
    (1440.0, false),
    (1024.0, true),
  ]) {
    testWidgets('uncertain matches require confirmation at $width dark=$dark', (
      tester,
    ) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(
        () => data.store.transaction((db) {
          db.execute('DELETE FROM books');
          for (var i = 1; i <= 3; i++) {
            final pdf = i == 2;
            final title = pdf
                ? 'Elixir.book'
                : i == 3
                ? 'Elixir in Action, Second Edition'
                : 'Elixir in Action';
            final name = i == 3
                ? 'Elixir_in_Action_Second_Edition.epub'
                : 'Elixir_in_Action.${pdf ? 'pdf' : 'epub'}';
            db.execute(
              '''INSERT INTO books(title, author, format, file_path, storage_kind,
            original_path, content_hash, file_size, publication_metadata, display_name, source_folder)
            VALUES (?, ?, ?, ?, 'referenced', ?, ?, 1024, ?, ?, ?)''',
              [
                title,
                pdf ? 'Dottie' : 'Saša Jurić',
                pdf ? 'pdf' : 'epub',
                '/books/$i',
                '/books/$name',
                '$i'.padLeft(64, '0'),
                core.PublicationMetadata(
                  title: title,
                  contributors: [pdf ? 'Dottie' : 'Saša Jurić'],
                  edition: pdf
                      ? null
                      : i == 3
                      ? '2'
                      : '1',
                ).encode(),
                name,
                i == 3
                    ? 'Elixir in Action, Second Edition'
                    : 'Elixir in Action, First Edition',
              ],
            );
          }
        }),
      );
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => ApplicationBridge(data)),
        ready: () =>
            find
                .byWidgetPredicate(
                  (w) =>
                      w.key is ValueKey<String> &&
                      (w.key as ValueKey<String>).value.startsWith(
                        'edition-read-as-',
                      ),
                )
                .evaluate()
                .length ==
            3,
      );
      // A normal first open surfaces uncertainty; reading remains an option.
      await tester.tap(find.text('Elixir in Action').last);
      await pumpHarnessFrames(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LibraryQuickPicker), findsOneWidget);
      expect(find.text('Review possible matches (1)'), findsOneWidget);
      final suffix = '${width.toInt()}${dark ? '-dark' : ''}';
      await captureHarnessArtifact(
        tester,
        'automatic-uncertain-picker-$suffix',
      );
      await tester.tap(find.text('Review possible matches (1)'));
      final target = find.widgetWithText(ListTile, 'Elixir.book');
      for (
        var attempt = 0;
        attempt < 12 && target.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await pumpHarnessFrames(tester, frames: 4);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Possible matches'), findsOneWidget);
      expect(target, findsOneWidget);
      expect(find.textContaining('Matching filename'), findsOneWidget);
      expect(find.textContaining('Title or author differs'), findsOneWidget);
      expect(
        find.widgetWithText(ListTile, 'Elixir in Action, Second Edition'),
        findsNothing,
      );
      expect(
        (await tester.runAsync(() => shelf.page(sources: [])))!.bookCount,
        3,
      );
      await captureHarnessArtifact(tester, 'automatic-review-$suffix');
      expect(tester.takeException(), isNull);
      await tester.tap(target);
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await pumpHarnessFrames(tester, frames: 4);
        final model = tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model;
        if (!model.busy && model.bookCount == 2) break;
      }
      expect(
        tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model
            .bookCount,
        2,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      var closed = false;
      unawaited(data.close().then((_) => closed = true));
      for (var attempt = 0; attempt < 30 && !closed; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(closed, isTrue);
      dataClosed = closed;
    });
  }
}
