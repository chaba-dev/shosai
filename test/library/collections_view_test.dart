import 'dart:io';

import 'dart:ui' show CheckedState, SemanticsAction, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show ShadButton;
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

import '../support/production_shell_harness.dart';

final class _UnusedPdf implements PdfEngine {
  @override
  Future<PdfEngineDocument> open(String path) => throw UnimplementedError();
}

/// Collections (RFD 24) on the production shell over a real store: the view
/// switch, the grid, a collection's page, and naming and deleting.
void main() {
  late Directory directory;
  late ShosaiCore data;
  late core.LibraryEditions shelf;
  var closed = false;
  setUpAll(loadHarnessFonts);
  setUp(() async {
    closed = false;
    directory = Directory.systemTemp.createTempSync('collections_view_');
    data = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
    shelf = core.LibraryEditions(data.store);
    await data.store.transaction((db) {
      for (final (i, (title, author)) in const [
        ('Meditations', 'Marcus Aurelius'),
        ('The Warden', 'Anthony Trollope'),
        ('Middlemarch', 'George Eliot'),
        ('こころ', '夏目漱石'),
      ].indexed) {
        db.execute(
          '''INSERT INTO books(title, author, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata,
          protection_checked)
          VALUES (?, ?, 'epub', ?, 'referenced', ?, ?, 1024, ?, 1)''',
          [
            title,
            author,
            '/books/$i.epub',
            '/books/$i.epub',
            '${i + 1}'.padLeft(64, '0'),
            core.PublicationMetadata(
              title: title,
              contributors: [author],
              language: 'en',
            ).encode(),
          ],
        );
      }
    });
  });
  tearDown(() async {
    if (!closed) await data.close();
    directory.deleteSync(recursive: true);
  });

  /// The keys of the books titled [titles], in that order.
  Future<List<String>> files(List<String> titles) async {
    final editions = (await shelf.page(sourceLocations: [])).editions;
    final ids = [
      for (final title in titles)
        editions.singleWhere((e) => e.displayFile.title == title).id,
    ];
    final keys = await shelf.seriesFiles(ids, sourceLocations: []);
    return [for (final id in ids) ...keys[id]!.keys];
  }

  Future<void> close(WidgetTester tester, ApplicationBridge bridge) =>
      tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        closed = true;
      });

  Future<void> until(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 60 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await pumpHarnessFrames(tester, frames: 4);
    }
    expect(ready(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      await tester.tap(finder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    });
    await pumpHarnessFrames(tester, frames: 4);
  }

  Future<void> type(WidgetTester tester, Key field, String text) =>
      tester.runAsync(() async {
        await tester.enterText(
          find.descendant(
            of: find.byKey(field),
            matching: find.byType(EditableText),
          ),
          text,
        );
        await tester.pump();
      });

  Finder viewOption(String label) => find.descendant(
    of: find.byKey(const ValueKey('library-view')),
    matching: find.text(label),
  );

  void apply(WidgetTester tester, bool dark, double width) {
    HarnessView(size: Size(width, width < 600 ? 844 : 900)).apply(tester);
    if (width < 600) {
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    }
    tester.platformDispatcher.platformBrightnessTestValue = dark
        ? Brightness.dark
        : Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  }

  for (final (dark, width) in [
    (false, 390.0),
    (true, 390.0),
    (false, 1280.0),
    (true, 1280.0),
  ]) {
    final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}';
    testWidgets('Collections lists, opens, renames and deletes collections '
        '($suffix)', (tester) async {
      apply(tester, dark, width);
      await tester.runAsync(() async {
        await shelf.createCollection(
          'Holiday reading',
          files: await files(['Middlemarch', 'Meditations', 'こころ']),
        );
        await shelf.createCollection('Book club');
      });
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => viewOption('Collections').evaluate().isNotEmpty,
      );
      await tap(tester, viewOption('Collections'));
      LibraryModel grid() => tester
          .widget<LibraryCollectionsGrid>(find.byType(LibraryCollectionsGrid))
          .model;
      await until(
        tester,
        () =>
            find.byType(LibraryCollectionsGrid).evaluate().isNotEmpty &&
            grid().collections != null &&
            !grid().busy,
      );
      // By name, each with its count; the empty one says so in its frame.
      expect(grid().collections!.map((c) => c.name), [
        'Book club',
        'Holiday reading',
      ]);
      // ignore: avoid_print
      print(
        'COVERS ${grid().collections![1].covers.map((e) => e.coverFile.book?.id)} ${grid().collectionBooks.keys}',
      );
      expect(find.text('3 books'), findsOneWidget);
      // A card is one button named by its name and count; its covers are
      // silent.
      final semantics = tester.ensureSemantics();
      await pumpHarnessFrames(tester, frames: 2);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Holiday reading\n3 books')),
        matchesSemantics(
          label: 'Holiday reading\n3 books',
          isButton: true,
          hasTapAction: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          hasFocusAction: true,
        ),
      );
      semantics.dispose();
      expect(find.text('No books yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('library-collection-new')), findsOne);
      // The switch is remembered on the device.
      var saved = core.LibraryView.books;
      for (var i = 0; i < 40 && saved != core.LibraryView.collections; i++) {
        saved = (await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return core.LibrarySettingsStore(data.store).loadView();
        }))!;
      }
      expect(saved, core.LibraryView.collections);
      // The phone's switch spans the content width.
      if (width < 600) {
        expect(
          tester.getSize(find.byKey(const ValueKey('library-view'))).width,
          width - 32,
        );
      }
      await captureHarnessArtifact(tester, 'collections-grid-$suffix');

      await tap(tester, find.text('Holiday reading').first);
      LibraryModel page() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            page().activeCollection?.name == 'Holiday reading' &&
            !page().busy &&
            (page().editions?.length ?? 0) == 3,
      );
      // By title until the reader picks another sort.
      List<String> titles() => [
        for (final e in page().editions!) e.displayFile.title,
      ];
      expect(titles(), ['Meditations', 'Middlemarch', 'こころ']);
      expect(page().continueBook, isNull);
      expect(find.byKey(const ValueKey('library-view')), findsNothing);
      await captureHarnessArtifact(tester, 'collections-page-$suffix');
      // The direction flips the page, and the collection keeps it.
      Future<core.CollectionSort> savedSort() async => (await tester.runAsync(
        () =>
            shelf.collection(page().activeCollection!.id, sourceLocations: []),
      ))!.sort;
      await tap(tester, find.byTooltip('Z to A'));
      await until(tester, () => !page().busy && titles().first == 'こころ');
      expect(titles(), ['こころ', 'Middlemarch', 'Meditations']);
      expect(
        await savedSort(),
        const core.CollectionSort(core.LibrarySort.title, descending: true),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-page-z-to-a-$suffix');
      // Another target starts in its own direction: Recent, newest first.
      await tap(tester, find.text('Recent'));
      await until(
        tester,
        () =>
            !page().busy &&
            page().activeCollection?.sort.by == core.LibrarySort.recent,
      );
      expect(
        await savedSort(),
        const core.CollectionSort(core.LibrarySort.recent, descending: true),
      );
      expect(find.byTooltip('Newest first'), findsOneWidget);
      await tap(tester, find.text('Title'));
      await until(
        tester,
        () => !page().busy && titles().first == 'Meditations',
      );
      expect(await savedSort(), core.CollectionSort.initial);

      // A name in use is asked for again, saying so.
      await tap(
        tester,
        find.byKey(const ValueKey('library-collection-actions')),
      );
      await tap(
        tester,
        find.byKey(const ValueKey('library-collection-rename')),
      );
      await type(tester, const ValueKey('collection-name'), 'book CLUB');
      await tap(tester, find.byKey(const ValueKey('collection-name-save')));
      await until(
        tester,
        () => find
            .text('A collection already has that name.')
            .evaluate()
            .isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-rename-taken-$suffix');
      await type(tester, const ValueKey('collection-name'), 'Summer reading');
      await tap(tester, find.byKey(const ValueKey('collection-name-save')));
      await until(
        tester,
        () => page().activeCollection?.name == 'Summer reading' && !page().busy,
      );

      // Deleting returns to Collections; the books stay.
      await tap(
        tester,
        find.byKey(const ValueKey('library-collection-actions')),
      );
      await tap(
        tester,
        find.byKey(const ValueKey('library-collection-delete')),
      );
      await captureHarnessArtifact(tester, 'collections-delete-$suffix');
      await tap(
        tester,
        find.byKey(const ValueKey('collection-delete-confirm')),
      );
      await until(
        tester,
        () =>
            find.byType(LibraryCollectionsGrid).evaluate().isNotEmpty &&
            !grid().busy &&
            grid().collections?.map((c) => c.name).join() == 'Book club',
      );
      expect(
        (await tester.runAsync(() => shelf.page(sourceLocations: [])))!
            .editions
            .length,
        4,
      );
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });
  }

  for (final (dark, width) in [
    (false, 390.0),
    (true, 390.0),
    (false, 1280.0),
    (true, 1280.0),
  ]) {
    final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}';
    testWidgets("a book's menu adds it to a collection, and a collection's "
        'cards leave it ($suffix)', (tester) async {
      apply(tester, dark, width);
      late String holiday;
      late String club;
      await tester.runAsync(() async {
        holiday = await shelf.createCollection(
          'Holiday reading',
          files: await files(['Middlemarch', 'Meditations', 'こころ']),
        );
        club = await shelf.createCollection('Book club');
      });
      Future<List<String>> titlesIn(String id) async => [
        for (final e in (await tester.runAsync(
          () => shelf.collectionPage(id, sourceLocations: []),
        ))!.editions)
          e.displayFile.title,
      ];
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => viewOption('Collections').evaluate().isNotEmpty,
      );
      LibraryModel shelfModel() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> menuOf(String title) async {
        final edition = shelfModel().editions!.singleWhere(
          (e) => e.displayFile.title == title,
        );
        await tap(
          tester,
          find.byKey(ValueKey('edition-read-as-${edition.id}')),
        );
        // The menu opens once the book is read from the store.
        await until(
          tester,
          () => find
              .byKey(const ValueKey('edition-add-to-collection'))
              .evaluate()
              .isNotEmpty,
        );
      }

      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            !shelfModel().busy &&
            (shelfModel().editions?.length ?? 0) == 4,
      );
      await menuOf('Middlemarch');
      await tap(
        tester,
        find.byKey(const ValueKey('edition-add-to-collection')),
      );
      await until(
        tester,
        () => find
            .byKey(ValueKey('collection-picker-$club'))
            .evaluate()
            .isNotEmpty,
      );
      // The collection the book is in is checked and not offered again.
      final semantics = tester.ensureSemantics();
      await pumpHarnessFrames(tester, frames: 2);
      final checked = tester.getSemantics(
        find.byKey(ValueKey('collection-picker-$holiday')),
      );
      expect(checked.flagsCollection.isChecked, CheckedState.isTrue);
      expect(checked.getSemanticsData().hasAction(SemanticsAction.tap), false);
      semantics.dispose();
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-add-picker-$suffix');
      await tap(tester, find.byKey(ValueKey('collection-picker-$club')));
      await until(tester, () => !shelfModel().busy);
      for (var i = 0; i < 40; i++) {
        if ((await titlesIn(club)).isNotEmpty) break;
        await pumpHarnessFrames(tester, frames: 2);
      }
      expect(await titlesIn(club), ['Middlemarch']);

      await tap(tester, viewOption('Collections'));
      await until(
        tester,
        () => find.text('Holiday reading').evaluate().isNotEmpty,
      );
      await tap(tester, find.text('Holiday reading').first);
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            shelfModel().activeCollection?.id == holiday &&
            !shelfModel().busy &&
            (shelfModel().editions?.length ?? 0) == 3,
      );
      // A collection has no order to arrange: even a middle book's menu
      // offers no moves.
      await menuOf('Meditations');
      expect(
        find.byKey(const ValueKey('edition-remove-from-collection')),
        findsOneWidget,
      );
      expect(find.text('Move earlier'), findsNothing);
      expect(find.text('Move later'), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-book-menu-$suffix');
      await tap(
        tester,
        find.byKey(const ValueKey('edition-remove-from-collection')),
      );
      await until(
        tester,
        () => !shelfModel().busy && shelfModel().editions?.length == 2,
      );
      expect(await titlesIn(holiday), ['Middlemarch', 'こころ']);
      // Removing from a collection keeps the book in the library.
      expect(
        (await tester.runAsync(() => shelf.page(sourceLocations: [])))!
            .editions
            .length,
        4,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-after-remove-$suffix');
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });
  }

  for (final (dark, width) in [
    (false, 390.0),
    (true, 390.0),
    (false, 1280.0),
    (true, 1280.0),
  ]) {
    final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}';
    testWidgets('a series card and select mode add books to a collection '
        '($suffix)', (tester) async {
      apply(tester, dark, width);
      late String club;
      await tester.runAsync(() async {
        await shelf.createSeries(
          'Barsetshire',
          await files(['The Warden', 'Middlemarch']),
        );
        club = await shelf.createCollection('Book club');
      });
      Future<List<String>> titlesIn(String id) async => [
        for (final e in (await tester.runAsync(
          () => shelf.collectionPage(id, sourceLocations: []),
        ))!.editions)
          e.displayFile.title,
      ];
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => viewOption('Collections').evaluate().isNotEmpty,
      );
      LibraryModel shelfModel() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            !shelfModel().busy &&
            shelfModel().series.isNotEmpty,
      );
      final series = shelfModel().series.values.single;
      await tap(tester, find.byKey(ValueKey('series-actions-${series.id}')));
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-series-menu-$suffix');
      await tap(tester, find.byKey(const ValueKey('card-add-to-collection')));
      await until(
        tester,
        () => find
            .byKey(ValueKey('collection-picker-$club'))
            .evaluate()
            .isNotEmpty,
      );
      expect(find.text('Add 2 books to a collection'), findsOneWidget);
      await tap(tester, find.byKey(ValueKey('collection-picker-$club')));
      for (var i = 0; i < 40; i++) {
        if ((await titlesIn(club)).length == 2) break;
        await pumpHarnessFrames(tester, frames: 2);
      }
      // The series page's order: a manual series by title.
      expect(await titlesIn(club), ['Middlemarch', 'The Warden']);
      await until(tester, () => !shelfModel().busy);

      // Select mode: choose two books, then Collection.
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            !shelfModel().busy,
      );
      final books = [
        for (final e in shelfModel().editions!)
          if (!shelfModel().series.containsKey(e.id)) e,
      ];
      expect(books, hasLength(2));
      await tap(tester, find.text('Select').first);
      await until(tester, () => shelfModel().selection != null);
      for (final book in books) {
        await tap(tester, find.byKey(ValueKey('edition-${book.id}')));
      }
      await until(tester, () => shelfModel().selection?.length == 2);
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(
        tester,
        'collections-select-capsule-$suffix',
      );
      await tap(
        tester,
        find.byKey(const ValueKey('library-selection-collect')),
      );
      await until(
        tester,
        () => find
            .byKey(ValueKey('collection-picker-$club'))
            .evaluate()
            .isNotEmpty,
      );
      await tap(tester, find.byKey(ValueKey('collection-picker-$club')));
      await until(
        tester,
        () => !shelfModel().busy && shelfModel().selection == null,
      );
      expect(
        await titlesIn(club),
        [
          'Middlemarch',
          'The Warden',
          books.first.displayFile.title,
          books.last.displayFile.title,
        ]..sort(),
      );
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });
  }

  for (final (dark, width) in [
    (false, 390.0),
    (true, 390.0),
    (false, 1280.0),
    (true, 1280.0),
  ]) {
    final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}';
    testWidgets('select mode in a collection removes two chosen books '
        'together, and the library and other collections keep them '
        '($suffix)', (tester) async {
      apply(tester, dark, width);
      late String holiday;
      late String club;
      await tester.runAsync(() async {
        holiday = await shelf.createCollection(
          'Holiday reading',
          files: await files(['Middlemarch', 'Meditations', 'こころ']),
        );
        club = await shelf.createCollection(
          'Book club',
          files: await files(['こころ', 'Middlemarch']),
        );
      });
      Future<List<String>> titlesIn(String id) async => [
        for (final e in (await tester.runAsync(
          () => shelf.collectionPage(id, sourceLocations: []),
        ))!.editions)
          e.displayFile.title,
      ];
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => viewOption('Collections').evaluate().isNotEmpty,
      );
      LibraryModel shelfModel() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await tap(tester, viewOption('Collections'));
      await until(
        tester,
        () => find.text('Holiday reading').evaluate().isNotEmpty,
      );
      await tap(tester, find.text('Holiday reading').first);
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            shelfModel().activeCollection?.id == holiday &&
            !shelfModel().busy &&
            (shelfModel().editions?.length ?? 0) == 3,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-page-select-$suffix');
      await tap(
        tester,
        find.byKey(const ValueKey('library-collection-select')),
      );
      await until(tester, () => shelfModel().selection != null);
      String id(String title) => shelfModel().editions!
          .singleWhere((e) => e.displayFile.title == title)
          .id;
      // Chosen against the collection's order: its last book first.
      for (final title in ['こころ', 'Middlemarch']) {
        await tap(tester, find.byKey(ValueKey('edition-${id(title)}')));
      }
      await until(tester, () => shelfModel().selection?.length == 2);
      // A screen reader hears which books are chosen and can press Remove.
      final semantics = tester.ensureSemantics();
      await pumpHarnessFrames(tester, frames: 2);
      bool announcedSelected(String title) =>
          tester
              .getSemantics(
                find
                    .descendant(
                      of: find.byKey(ValueKey('edition-${id(title)}')),
                      matching: find.byType(ShadButton),
                    )
                    .first,
              )
              .getSemanticsData()
              .flagsCollection
              .isSelected ==
          Tristate.isTrue;
      expect(announcedSelected('Middlemarch'), isTrue);
      expect(announcedSelected('こころ'), isTrue);
      expect(announcedSelected('Meditations'), isFalse);
      final remove = tester
          .getSemantics(find.byKey(const ValueKey('library-selection-action')))
          .getSemanticsData();
      expect(remove.label, contains('Remove'));
      expect(remove.hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-select-remove-$suffix');
      await tap(tester, find.byKey(const ValueKey('library-selection-action')));
      await until(
        tester,
        () =>
            !shelfModel().busy &&
            shelfModel().selection == null &&
            shelfModel().editions?.length == 1,
      );
      expect(await titlesIn(holiday), ['Meditations']);
      expect(await titlesIn(club), ['Middlemarch', 'こころ']);
      expect(
        (await tester.runAsync(() => shelf.page(sourceLocations: [])))!
            .editions
            .length,
        4,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(
        tester,
        'collections-after-select-remove-$suffix',
      );
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });
  }

  for (final (dark, width) in [
    (false, 390.0),
    (true, 390.0),
    (false, 1280.0),
    (true, 1280.0),
  ]) {
    final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}';
    testWidgets('Add from library chooses books on the shelf, past those the '
        'collection holds, and returns to it with them ($suffix)', (
      tester,
    ) async {
      apply(tester, dark, width);
      late String holiday;
      await tester.runAsync(() async {
        holiday = await shelf.createCollection(
          'Holiday reading',
          files: await files(['Meditations', 'Middlemarch']),
        );
      });
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => viewOption('Collections').evaluate().isNotEmpty,
      );
      LibraryModel shelfModel() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await tap(tester, viewOption('Collections'));
      await until(
        tester,
        () => find.text('Holiday reading').evaluate().isNotEmpty,
      );
      await tap(tester, find.text('Holiday reading').first);
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            shelfModel().activeCollection?.id == holiday &&
            !shelfModel().busy &&
            (shelfModel().editions?.length ?? 0) == 2,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-add-entry-$suffix');
      await tap(
        tester,
        find.byKey(const ValueKey('library-collection-add-from-library')),
      );
      await until(
        tester,
        () =>
            shelfModel().addingTo?.id == holiday &&
            !shelfModel().busy &&
            shelfModel().editions?.length == 4,
      );
      expect(find.text('Add to Holiday reading'), findsOneWidget);
      expect(find.byKey(const ValueKey('library-view')), findsNothing);
      expect(find.text('In this collection'), findsNWidgets(2));
      String id(String title) => shelfModel().editions!
          .singleWhere((e) => e.displayFile.title == title)
          .id;
      // A book the collection holds is not chosen.
      await tap(tester, find.byKey(ValueKey('edition-${id('Meditations')}')));
      expect(shelfModel().selection, isEmpty);
      // A held book still ends a range from a chosen one, without joining.
      await tap(tester, find.byKey(ValueKey('edition-${id('The Warden')}')));
      await tap(tester, find.byKey(const ValueKey('library-select-through')));
      expect(shelfModel().selectingThrough, isTrue);
      await tap(tester, find.byKey(ValueKey('edition-${id('Meditations')}')));
      expect(shelfModel().selectingThrough, isFalse);
      expect(shelfModel().selection, contains(id('The Warden')));
      expect(shelfModel().selection, isNot(contains(id('Meditations'))));
      expect(shelfModel().selection, isNot(contains(id('Middlemarch'))));
      if (!shelfModel().selection!.contains(id('こころ'))) {
        await tap(tester, find.byKey(ValueKey('edition-${id('こころ')}')));
      }
      await until(tester, () => shelfModel().selection?.length == 2);
      final semantics = tester.ensureSemantics();
      await pumpHarnessFrames(tester, frames: 2);
      final add = tester
          .getSemantics(find.byKey(const ValueKey('library-selection-action')))
          .getSemanticsData();
      expect(add.label, contains('Add 2 books'));
      expect(add.hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-add-chosen-$suffix');
      await tap(tester, find.byKey(const ValueKey('library-selection-action')));
      await until(
        tester,
        () =>
            !shelfModel().busy &&
            shelfModel().activeCollection?.id == holiday &&
            shelfModel().editions?.length == 4,
      );
      expect(shelfModel().addingTo, isNull);
      expect(shelfModel().selection, isNull);
      await tester.pump(const Duration(milliseconds: 400));
      await captureHarnessArtifact(tester, 'collections-add-after-$suffix');
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });
  }

  for (final (dark, width) in [(false, 390.0), (true, 1280.0)]) {
    final suffix = '${dark ? 'dark' : 'light'}-${width.toInt()}';
    testWidgets('collection sorting stays available without visible books '
        '($suffix)', (tester) async {
      apply(tester, dark, width);
      await tester.runAsync(() async {
        await shelf.createCollection('Empty collection');
        await shelf.createCollection(
          'EPUB collection',
          files: await files(['Middlemarch']),
        );
        await core.LibrarySettingsStore(data.store)
            .saveView(core.LibraryView.collections);
      });
      final bridge = ApplicationBridge(data);
      final grid = find.byType(LibraryCollectionsGrid);
      final populated = find.text('EPUB collection');
      bool gridReady() =>
          grid.evaluate().isNotEmpty &&
          !tester.widget<LibraryCollectionsGrid>(grid).model.busy &&
          populated.evaluate().isNotEmpty;
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: gridReady,
      );

      await tap(tester, find.text('Empty collection'));
      final empty = find.text('No books yet');
      await until(tester, () => empty.evaluate().isNotEmpty);
      await captureHarnessArtifact(tester, 'collection-sort-empty-$suffix');
      expect(find.text('Recent').hitTestable(), findsOneWidget);
      await tap(tester, find.text('Recent'));
      await until(
        tester,
        () =>
            empty.evaluate().isNotEmpty &&
            !tester
                .widget<LibraryCollection>(find.byType(LibraryCollection))
                .model
                .busy &&
            find.byTooltip('Oldest first').evaluate().isNotEmpty,
      );

      await tap(tester, find.byKey(const ValueKey('library-collections-back')));
      await until(tester, gridReady);
      await tap(tester, populated);
      final pdf = find.descendant(
        of: find.byType(LibraryFilterRow),
        matching: find.text('PDF'),
      );
      await until(
        tester,
        () => find.text('Middlemarch').hitTestable().evaluate().isNotEmpty,
      );
      await tap(tester, pdf);
      final noMatches = find.text('No matching books');
      await until(tester, () => noMatches.evaluate().isNotEmpty);
      await captureHarnessArtifact(
        tester,
        'collection-sort-no-matches-$suffix',
      );
      expect(find.byTooltip('Z to A').hitTestable(), findsOneWidget);
      await tap(tester, find.byTooltip('Z to A'));
      final collections = (await tester.runAsync(
        () => shelf.collections(sourceLocations: []),
      ))!;
      expect(
        {
          for (final collection in collections)
            collection.name: collection.sort,
        },
        const {
          'Empty collection': core.CollectionSort(
            core.LibrarySort.recent,
            descending: true,
          ),
          'EPUB collection': core.CollectionSort(
            core.LibrarySort.title,
            descending: true,
          ),
        },
      );
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });

    testWidgets('with no collections, New collection names the first '
        '($suffix)', (tester) async {
      apply(tester, dark, width);
      await tester.runAsync(
        () =>
            core.LibrarySettingsStore(data.store)
                .saveView(core.LibraryView.collections),
      );
      final bridge = ApplicationBridge(data);
      final create = find.byKey(const ValueKey('library-collections-new'));
      // The saved view is the one the Library opens on.
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => create.evaluate().isNotEmpty,
      );
      expect(find.text('No collections yet'), findsOneWidget);
      await captureHarnessArtifact(tester, 'collections-none-$suffix');
      await tap(tester, create);
      expect(find.text('New collection'), findsWidgets);
      await type(tester, const ValueKey('collection-name'), '  To read  ');
      await captureHarnessArtifact(tester, 'collections-new-$suffix');
      await tap(tester, find.byKey(const ValueKey('collection-name-save')));
      LibraryModel grid() => tester
          .widget<LibraryCollectionsGrid>(find.byType(LibraryCollectionsGrid))
          .model;
      await until(
        tester,
        () =>
            !grid().busy &&
            grid().collections?.map((c) => c.name).join() == 'To read',
      );
      // Its empty page offers no import: it is not an empty library.
      await tap(tester, find.text('To read'));
      await until(
        tester,
        () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            !tester
                .widget<LibraryCollection>(find.byType(LibraryCollection))
                .model
                .busy,
      );
      expect(find.text('No books yet'), findsOneWidget);
      expect(find.text('Add your first books'), findsNothing);
      // With no books to choose, it offers no Select.
      expect(
        find.byKey(const ValueKey('library-collection-select')),
        findsNothing,
      );
      await captureHarnessArtifact(tester, 'collections-empty-page-$suffix');
      // Back returns to the grid.
      await tap(tester, find.byKey(const ValueKey('library-collections-back')));
      await until(
        tester,
        () => find.byType(LibraryCollectionsGrid).evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      await close(tester, bridge);
    });
  }

  testWidgets('a warning about the books keeps New collection', (tester) async {
    HarnessView(size: const Size(1280, 900)).apply(tester);
    var created = 0;
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: LibraryCollectionsGrid(
            model: const LibraryModel(
              loaded: true,
              view: FlutterLibraryView.collections,
              collections: [],
              sourceWarning: 'Drive could not be read.',
            ),
            open: (_) {},
            create: () => created++,
            loadCover: (_) => false,
            retry: () {},
          ),
        ),
      ),
    );
    await pumpHarnessFrames(tester, frames: 4);
    expect(find.text('Drive could not be read.'), findsOneWidget);
    await captureHarnessArtifact(tester, 'collections-none-warning-light-1280');
    expect(find.text('No collections yet'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('library-collections-new')));
    expect(created, 1);
  });

  testWidgets('a selection whose shelf shows no books keeps its head, so it '
      'can be cancelled', (tester) async {
    HarnessView(size: const Size(390, 844)).apply(tester);
    final sent = <Object>[];
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: LibraryCollection(
            model: const LibraryModel(
              loaded: true,
              view: FlutterLibraryView.collections,
              activeCollection: core.CollectionSummary(
                'collection:a',
                'Holiday reading',
                2,
                [],
              ),
              editions: [],
              query: 'zzz',
              selection: {},
            ),
            select: sent.add,
            openBook: (_) {},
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
    await pumpHarnessFrames(tester, frames: 4);
    expect(find.text('No matching books'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('library-select-cancel')));
    expect(sent.single, isA<LibrarySelectionCancelled>());
  });
}
