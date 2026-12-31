import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction, Tristate, instantiateImageCodec;

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show MatrixUtils, RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart'
    show GenreAliasTable, LibraryGenreIndex;
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/src/catalog/catalog_database.dart'
    show importCatalog;
import 'package:sqlite3/sqlite3.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/catalog.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/shell/catalog_artwork.dart';
import 'package:shosai_flutter/shell/view.dart';
import 'package:shosai_flutter/theme_tokens.dart';

import '../support/catalog_fixture.dart';
import '../support/production_shell_harness.dart';

void main() {
  setUpAll(loadHarnessFonts);
  late Directory root;
  late CatalogClient catalog;
  setUp(() {
    root = Directory.systemTemp.createTempSync('shosai-browse-');
    catalog = createCatalogFixture(root);
  });
  tearDown(() async {
    await catalog.close();
    root.deleteSync(recursive: true);
  });

  Future<void> until(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 80 && !ready(); i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump();
    expect(ready(), isTrue, reason: 'catalog state did not settle');
    expect(tester.takeException(), isNull);
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (Platform.environment.containsKey(harnessArtifactDirVariable)) {
      writeHarnessArtifact(
        name,
        await captureHarnessPng(tester, pixelRatio: 2),
      );
    }
    expectOnlyKnownDefects(await findRenderDefects(tester), const []);
    expect(tester.takeException(), isNull);
  }

  testWidgets('every registered category artwork is bundled and decodable', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provenance = jsonDecode(
        await rootBundle.loadString('assets/catalog/categories/sources.json'),
      ) as Map<String, dynamic>;
      final categories = provenance['categories'] as List<dynamic>;
      expect(catalogCategoryArtwork, {
        for (final dynamic row in categories)
          row['id'] as String: 'assets/catalog/categories/${row['image']}',
      });
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      expect(
        manifest.listAssets().where(
          (path) =>
              path.startsWith('assets/catalog/categories/') &&
              path.endsWith('.png'),
        ),
        unorderedEquals(
          categories.map(
            (dynamic row) => 'assets/catalog/categories/${row['image']}',
          ),
        ),
      );
      for (final dynamic row in categories) {
        final data = await rootBundle.load(
          'assets/catalog/categories/${row['image']}',
        );
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        expect(sha256.convert(bytes).toString(), row['sha256']);
        final codec = await instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        expect(frame.image.width, greaterThan(1));
        expect(frame.image.height, greaterThan(1));
        frame.image.dispose();
        codec.dispose();
      }
    });
  });

  testWidgets('an Aozora cover takes its ground from the primary title', (
    tester,
  ) async {
    // The ground the converted book's own cover and the added book use: the
    // first line of the title picks one of the five grounds. Other sources'
    // covers keep the whole title as their seed. Here the two seeds differ.
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellBrowsePage(
            layout: ShellLayout.phone,
            model: BrowseModel(
              criteria: (
                query: 'Seed',
                filter: BrowseFilter.freeBooks,
                category: null,
                language: null,
                source: null,
                author: null,
                genres: [],
              ),
              books: [
                (
                  id: 'aozora:1',
                  title: '門\n副題',
                  authors: const ['著者', '訳'],
                  sources: const ['青空文庫'],
                  coverUrl: null,
                ),
                (
                  id: 'gutenberg:1',
                  title: 'Title\nSubtitle',
                  authors: const ['Author'],
                  sources: const ['Project Gutenberg'],
                  coverUrl: null,
                ),
              ],
            ),
            local: const ShellSearchModel(),
            dispatch: (_) {},
            onChosen: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Color? ground(String title) => tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byWidgetPredicate(
              (w) => w is ShellGeneratedCover && w.title == title,
            ),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((box) => (box.decoration as BoxDecoration).color)
        .nonNulls
        .first;
    // 門 hashes to the third ground and Title\nSubtitle to the first.
    expect(ground('門'), ShosaiTokens.colorLightVermilion);
    // The vertical cover drops the subtitle, as the converted book does,
    // and sets both credited authors.
    expect(
      find.descendant(
        of: find.byType(ShellGeneratedCover),
        matching: find.text('訳'),
      ),
      findsOneWidget,
    );
    expect(find.text('副'), findsNothing);
    expect(ground('Title\nSubtitle'), ShosaiTokens.colorBrandNavy);
  });

  testWidgets('book covers use the primary, then mirror, then text fallback', (
    tester,
  ) async {
    final primaryPng = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABQAAAAeAQMAAAAW3KwoAAAAA1BMVEVNXob/23WGAAAADElEQVQI12NgGBgAAAB4AAHa7aJXAAAAAElFTkSuQmCC',
    );
    final mirrorPng = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAoAAAAPAQMAAADnMcxNAAAAA1BMVEVFfWV2YuCdAAAADElEQVQI12NgIAEAAAAtAAEU9N/ZAAAAAElFTkSuQmCC',
    );
    var primaryStatus = 200;
    var mirrorStatus = 200;
    var mirrorFinished = false;
    var id = 1342;
    var requested = Completer<void>();
    var respond = Completer<void>()..complete();
    final server = (await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (!requested.isCompleted) requested.complete();
        await respond.future;
        final path = request.uri.path;
        final primary =
            path == '/www.gutenberg.org/cache/epub/$id/pg$id.cover.medium.jpg';
        final mirror =
            path ==
            '/gutenberg.pglaf.org/cache/epub/$id/pg$id.cover.medium.jpg';
        request.response.statusCode =
            !(request.headers.value('User-Agent')?.contains(catalogUserAgent) ??
                false)
            ? 403
            : primary
            ? primaryStatus
            : mirror
            ? mirrorStatus
            : 404;
        if (request.response.statusCode == 200) {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(primary ? primaryPng : mirrorPng);
        }
        await request.response.close();
        if (mirror) mirrorFinished = true;
      });
      return server;
    }))!;
    final client = _CoverHttpClient(server.port);
    debugNetworkImageHttpClientProvider = () => client;
    try {
      for (final scenario in [
        (primary: 200, mirror: 200, width: 20, pending: true),
        (primary: 503, mirror: 200, width: 10, pending: false),
        (primary: 503, mirror: 503, width: null, pending: false),
      ]) {
        primaryStatus = scenario.primary;
        mirrorStatus = scenario.mirror;
        mirrorFinished = false;
        requested = Completer<void>();
        if (scenario.pending) respond = Completer<void>();
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ShellBrowsePage(
                layout: ShellLayout.phone,
                model: BrowseModel(
                  criteria: (
                    query: 'Cover probe',
                    filter: BrowseFilter.freeBooks,
                    category: null,
                    language: null,
                    source: null,
                    author: null,
                    genres: [],
                  ),
                  books: [
                    (
                      id: 'gutenberg:$id',
                      title: 'Cover probe',
                      authors: const ['Author'],
                      sources: const ['Project Gutenberg'],
                      coverUrl:
                          'https://www.gutenberg.org/cache/epub/$id/pg$id.cover.medium.jpg',
                    ),
                  ],
                ),
                local: const ShellSearchModel(),
                dispatch: (_) {},
                onChosen: (_) {},
              ),
            ),
          ),
        );
        if (scenario.pending) {
          // Before the first byte arrives, the typographic cover stands in
          // rather than an empty image.
          await until(tester, () => requested.isCompleted);
          expect(find.byType(ShellGeneratedCover), findsOneWidget);
          respond.complete();
        }
        if (scenario.width case final width?) {
          await until(
            tester,
            () => tester
                .widgetList<RawImage>(find.byType(RawImage))
                .any((image) => image.image?.width == width),
          );
          expect(find.byType(ShellGeneratedCover), findsNothing);
        } else {
          await until(tester, () => mirrorFinished);
          expect(find.byType(ShellGeneratedCover), findsOneWidget);
          expect(
            tester
                .widgetList<RawImage>(find.byType(RawImage))
                .where((image) => image.image != null),
            isEmpty,
          );
        }
        await tester.pumpWidget(const SizedBox());
        id++;
      }
    } finally {
      debugNetworkImageHttpClientProvider = null;
      client.close(force: true);
      await tester.runAsync(() => server.close(force: true));
    }
  });

  testWidgets(
    'featured artwork keeps catalog identity and full accessible names',
    (tester) async {
      const HarnessView(size: Size(360, 932)).apply(tester);
      final semantics = tester.ensureSemantics();
      BrowseMessage? intent;
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: ShellBrowsePage(
              layout: ShellLayout.phone,
              model: const BrowseModel(
                categories: [
                  (id: 'other', label: 'Another category', books: 9),
                  (
                    id: 'gutenberg:Crime, Thrillers and Mystery',
                    label: 'Crime, Thrillers and Mystery',
                    books: 23,
                  ),
                ],
              ),
              local: const ShellSearchModel(),
              dispatch: (message) => intent = message,
              onChosen: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsLabel('Crime, Thrillers and Mystery, 23 books'),
        findsOneWidget,
      );
      expect(find.text('Classics of\nLiterature'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Crime &\nMystery')).dx,
        lessThan(tester.getTopLeft(find.text('Another category')).dx),
      );
      await tester.tap(find.text('Crime &\nMystery'));
      expect(
        (intent as BrowseChanged).criteria.category,
        'gutenberg:Crime, Thrillers and Mystery',
      );
      semantics.dispose();
    },
  );

  testWidgets('category cards stay equal-sized and remain actionable', (
    tester,
  ) async {
    const label = 'Research Methods/Statistics/Information Sys';
    final semantics = tester.ensureSemantics();
    for (final width in [360.0, 1280.0]) {
      for (final scale in [.85, 1.0, 2.0]) {
        HarnessView(size: Size(width, 900), textScale: scale).apply(tester);
        BrowseMessage? intent;
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ShellBrowsePage(
                layout: ShellLayout.forWidth(width),
                model: const BrowseModel(
                  categories: [
                    (id: 'research', label: label, books: 1),
                    (id: 'gutenberg:Poetry', label: 'Poetry', books: 1234),
                    (id: 'science', label: 'Science fiction', books: 19),
                    (id: 'history', label: 'History', books: 8),
                    (
                      id: 'gutenberg:Science-Fiction & Fantasy',
                      label: 'Science-Fiction & Fantasy',
                      books: 2419,
                    ),
                  ],
                ),
                local: const ShellSearchModel(),
                dispatch: (message) => intent = message,
                onChosen: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNothing);
        final first = tester.getRect(
          find.byKey(
            const ValueKey(
              'catalog-category-gutenberg:Science-Fiction & Fantasy',
            ),
          ),
        );
        final second = tester.getRect(
          find.byKey(const ValueKey('catalog-category-gutenberg:Poetry')),
        );
        for (final id in [
          'research',
          'science',
          'history',
          'gutenberg:Science-Fiction & Fantasy',
        ]) {
          final size = tester.getSize(
            find.byKey(ValueKey('catalog-category-$id')),
          );
          expect(size.width, closeTo(first.width, .001));
          expect(size.height, closeTo(first.height, .001));
        }
        expect(first.height, greaterThanOrEqualTo(width == 360 ? 112 : 128));
        if (scale <= 1 || width == 1280) {
          expect(first.top, second.top);
          expect(first.right, lessThan(second.left));
        } else {
          expect(first.left, second.left);
          expect(first.bottom, lessThan(second.top));
        }
        expect(find.bySemanticsLabel('$label, 1 book'), findsOneWidget);
        expect(find.text('1,234 books'), findsOneWidget);
        await tester.ensureVisible(find.text(label));
        await capture(tester, 'catalog-long-category-$width-$scale');
        await tester.tap(find.text(label));
        expect((intent as BrowseChanged).criteria.category, 'research');
      }
    }
    semantics.dispose();
  });

  testWidgets('a colliding category name never borrows bundled artwork', (
    tester,
  ) async {
    const HarnessView(size: Size(360, 740)).apply(tester);
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellBrowsePage(
            layout: ShellLayout.phone,
            model: const BrowseModel(
              categories: [
                (
                  id: 'gutenberg:Science Fiction & Fantasy',
                  label: 'New category',
                  books: 1,
                ),
              ],
            ),
            local: const ShellSearchModel(),
            dispatch: (_) {},
            onChosen: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(
      const ValueKey('catalog-category-gutenberg:Science Fiction & Fantasy'),
    );
    expect(card, findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.byType(Image)),
      findsNothing,
    );
    await capture(tester, 'catalog-unregistered-collision');
  });

  test('adult free books show only while Settings allows them', () async {
    final db = sqlite3.open('${root.path}/catalog.sqlite3');
    db.execute('''INSERT INTO genres VALUES
        ('adult', 'audience', 'Adult', '成人向け', 50);
      INSERT INTO book_genres VALUES ('1', 'adult', 0)''');
    db.close();
    final controller = BrowseController(
      bridge: CatalogHarnessBridge(catalog),
      openLink: (_) async {},
    );
    addTearDown(controller.dispose);
    Future<List<String>> shown() async {
      for (var i = 0; i < 100 && controller.model.busy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return [for (final book in controller.model.books) book.id];
    }

    controller.dispatch(
      const BrowseChanged((
        query: '吾輩',
        filter: BrowseFilter.freeBooks,
        category: null,
        language: null,
        source: null,
        author: null,
        genres: ['adult'],
      )),
    );
    expect(await shown(), isEmpty);
    controller.dispatch(const BrowseAdultChanged(true));
    expect(await shown(), ['1']);
    // Hiding them again drops Adult from the chosen filters.
    controller.dispatch(const BrowseAdultChanged(false));
    expect(await shown(), isEmpty);
    expect(controller.model.criteria.genres, isEmpty);
  });

  test('hiding adult books refreshes only what the open book shows', () async {
    final db = sqlite3.open('${root.path}/catalog.sqlite3');
    db.execute('''INSERT INTO genres VALUES
        ('adult', 'audience', 'Adult', '成人向け', 50);
      INSERT INTO book_genres VALUES ('2', 'adult', 0)''');
    db.close();
    final bridge = _HeldOptionsBridge(catalog);
    final controller = BrowseController(bridge: bridge, openLink: (_) async {});
    addTearDown(controller.dispose);
    Future<void> until(bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ready(), isTrue);
    }

    List<String> more() => [
      for (final book in controller.model.details!.moreByAuthor) book.id,
    ];
    controller.dispatch(const BrowseAdultChanged(true));
    controller.dispatch(const BrowseBookRequested('0'));
    await until(() => controller.model.details != null);
    expect(more(), contains('2'));
    controller.dispatch(const BrowseEditionSelected(1));
    // A save-options read is still out when the setting changes.
    final options = bridge.held = Completer<void>();
    controller.dispatch(const BrowseSaveOptionsRequested());
    await Future<void>.delayed(Duration.zero);

    controller.dispatch(const BrowseAdultChanged(false));
    // The old adult recommendations go before the new ones are read.
    expect(controller.model.details!.moreByAuthor, isEmpty);
    await until(() => controller.model.details!.moreByAuthor.isNotEmpty);
    expect(more(), isNot(contains('2')));
    expect(controller.model.details!.book.id, '0');
    expect(controller.model.edition, 1);
    options.complete();
    await until(() => !controller.model.optionsBusy);
    expect(controller.model.saveOptions, isNotNull);
  });

  test(
    'early submissions merge persisted history and serialize saves',
    () async {
      final bridge = _DelayedHistoryBridge(catalog)
        ..recentSearches = ['Earlier', 'Oldest'];
      final controller = BrowseController(
        bridge: bridge,
        openLink: (_) async {},
      );
      controller.dispatch(const BrowseOpened());
      void submit(String query) {
        controller.dispatch(
          BrowseChanged((
            query: query,
            filter: BrowseFilter.all,
            category: null,
            language: null,
            source: null,
            author: null,
            genres: [],
          )),
        );
        controller.dispatch(const BrowseSearchSubmitted());
      }

      submit('New');
      await Future<void>.delayed(Duration.zero);
      expect(bridge.recentSearches, ['Earlier', 'Oldest']);
      bridge.initialRead.complete(['Earlier', 'Oldest']);
      await bridge.writeStarted.future;
      expect(controller.model.recentSearches, ['New', 'Earlier', 'Oldest']);
      submit('Newest');
      await Future<void>.delayed(Duration.zero);
      // The second save must not overtake the held first save.
      expect(bridge.recentSearches, ['Earlier', 'Oldest']);
      bridge.firstWrite.complete();
      await Future<void>.delayed(Duration.zero);
      expect(bridge.recentSearches, ['Newest', 'New', 'Earlier', 'Oldest']);
      final restarted = BrowseController(
        bridge: bridge,
        openLink: (_) async {},
      );
      restarted.dispatch(const BrowseOpened());
      await Future<void>.delayed(Duration.zero);
      expect(restarted.model.recentSearches, [
        'Newest',
        'New',
        'Earlier',
        'Oldest',
      ]);
      controller.dispose();
      restarted.dispose();
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'committed recent searches replay, deduplicate and survive a controller restart (dark: $dark)',
      (tester) async {
        const HarnessView(size: Size(430, 932)).apply(tester);
        tester.platformDispatcher.platformBrightnessTestValue = dark
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final bridge = CatalogHarnessBridge(catalog);
        var controller = BrowseController(
          bridge: bridge,
          openLink: (_) async {},
        );
        Future<void> mount() async {
          await tester.pumpWidget(
            productionShell(
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: controller,
                  builder: (_, _) => ShellBrowsePage(
                    layout: ShellLayout.phone,
                    model: controller.model,
                    local: controller.local.model,
                    dispatch: controller.dispatch,
                    onChosen: (_) {},
                  ),
                ),
              ),
            ),
          );
          controller.dispatch(const BrowseOpened());
          await until(
            tester,
            () => !controller.model.busy && !controller.model.refreshing,
          );
        }

        await mount();
        expect(find.text('Recent searches'), findsNothing);
        expect(controller.model.categoryBooks['fiction']!.map((b) => b.id), [
          '0',
          '1',
        ]);
        final input = find.descendant(
          of: find.byKey(const ValueKey('browse-search-field')),
          matching: find.byType(EditableText),
        );
        await tester.enterText(input, 'Pride');
        await until(tester, () => !controller.model.busy);
        // Search's scope is a filter now: no chip row until one applies.
        expect(find.byType(ChoiceChip), findsNothing);
        expect(
          find.byKey(const ValueKey('browse-applied-filters')),
          findsNothing,
        );
        expect(
          controller.model.recentSearches,
          isEmpty,
          reason: 'Typing alone must not save unfinished queries',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(bridge.recentSearches, ['Pride']);
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        controller = BrowseController(bridge: bridge, openLink: (_) async {});
        addTearDown(controller.dispose);
        await mount();
        expect(find.text('Recent searches'), findsOneWidget);
        await capture(tester, 'catalog-phone-${dark ? 'dark-' : ''}recents');
        await tester.tap(find.widgetWithText(ActionChip, 'Pride'));
        await until(tester, () => !controller.model.busy);
        expect(controller.model.criteria.query, 'Pride');
        expect(controller.model.books.single.title, 'Pride and Prejudice');
        await tester.tap(find.text('Pride and Prejudice').first);
        await until(tester, () => controller.model.details != null);
        expect(controller.model.recentSearches, ['Pride']);
        expect(bridge.recentSearches, ['Pride']);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final (dark, layout, width, scale) in [
    for (final dark in [false, true]) ...[
      (dark, ShellLayout.phone, 390.0, 1.0),
      (dark, ShellLayout.tablet, 800.0, 1.0),
      (dark, ShellLayout.desktop, 1280.0, 1.0),
      (dark, ShellLayout.desktop, 1280.0, 2.0),
    ],
  ]) {
    testWidgets(
      'Add stays in details; only Read opens an identical existing book (dark: $dark, layout: $layout, scale: $scale)',
      (tester) async {
        HarnessView(size: Size(width, 900), textScale: scale).apply(tester);
        final name =
            '${layout.name}-${dark ? 'dark' : 'light'}${scale == 1 ? '' : '-large'}';
        tester.platformDispatcher.platformBrightnessTestValue = dark
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final bridge = _AcquiringBridge(catalog);
        FlutterLibraryBook? opened;
        var changes = 0;
        final controller = BrowseController(
          bridge: bridge,
          openLink: (_) async {},
          openBook: (book) => opened = book,
          libraryChanged: () => changes++,
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: controller,
                builder: (_, _) => ShellBrowsePage(
                  layout: layout,
                  model: controller.model,
                  local: controller.local.model,
                  dispatch: controller.dispatch,
                  onChosen: (_) {},
                ),
              ),
            ),
          ),
        );
        controller.dispatch(const BrowseBookRequested('0'));
        await until(
          tester,
          () =>
              controller.model.details != null &&
              controller.model.saveOptions != null,
        );
        final cover = find.byType(ShellGeneratedCover).first;
        final picker = find.byKey(const ValueKey('catalog-edition-picker'));
        void expectCoverWidth(String label) {
          if (layout == ShellLayout.phone) return;
          final button = tester.getRect(find.widgetWithText(ShadButton, label));
          final coverRect = tester.getRect(cover);
          expect(button.left, closeTo(coverRect.left, 0.1));
          expect(button.width, closeTo(coverRect.width, 0.1));
        }

        final saveTo = tester.getRect(find.text('Save to'));
        if (layout == ShellLayout.phone) {
          expect(saveTo.top, greaterThan(tester.getRect(picker).bottom));
        } else {
          expect(saveTo.top, greaterThan(tester.getRect(cover).bottom));
          expect(saveTo.left, closeTo(tester.getRect(cover).left, 0.1));
          expect(
            tester.getRect(find.text('View at source')).left,
            greaterThan(tester.getRect(cover).right),
          );
        }
        await tester.ensureVisible(find.text('Add to library'));
        await tester.pumpAndSettle();
        expectCoverWidth('Add to library');
        await capture(tester, 'catalog-acquire-$name-ready');
        await tester.tap(find.text('Add to library'));
        await until(tester, () => controller.model.acquisition.busy);
        await tester.ensureVisible(picker);
        await tester.pumpAndSettle();
        expect(tester.getSemantics(picker).flagsCollection.isButton, true);
        expect(
          tester.getSemantics(picker).flagsCollection.isEnabled,
          Tristate.isFalse,
        );
        await tester.tap(picker);
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenuItem<int>), findsNothing);
        expect(controller.model.edition, 0);
        await capture(tester, 'catalog-acquire-$name-edition-disabled');
        await tester.ensureVisible(find.text('Cancel'));
        await tester.pump();
        expectCoverWidth('Cancel');
        await capture(tester, 'catalog-acquire-$name-progress');
        expect(opened, isNull);
        // Cancellation after publication must still report the committed book,
        // rather than pretend that a committed save was undone.
        await tester.tap(find.text('Cancel'));
        await tester.pump();
        expect(controller.model.acquisition.cancelling, true);
        bridge.pending.complete((
          book: harnessLibraryBooks().first,
          existing: true,
        ));
        await until(tester, () => controller.model.acquisition.result != null);
        expect(find.text('Already in your library'), findsOneWidget);
        expect(opened, isNull);
        expect(changes, 1);
        await tester.ensureVisible(find.text('Read'));
        await tester.pumpAndSettle();
        expectCoverWidth('Read');
        await capture(tester, 'catalog-acquire-$name-existing');
        await tester.tap(find.text('Read'));
        await tester.pump();
        expect(opened?.bookId, harnessLibraryBooks().first.bookId);
        controller.dispatch(const BrowseEditionSelected(1));
        bridge.pending = Completer<CatalogAddedBook>();
        await tester.pump();
        await tester.ensureVisible(find.text('Add to library'));
        await tester.tap(find.text('Add to library'));
        await tester.pump();
        bridge.pending.completeError(
          const FlutterBridgeError(
            kind: FlutterBridgeErrorKind.invalidRequest,
            message: 'Book downloads require HTTPS.',
          ),
        );
        await until(tester, () => controller.model.acquisition.failed);
        expect(controller.model.acquisition.locationChanged, false);
        await tester.ensureVisible(find.text('Add to library'));
        await tester.pumpAndSettle();
        expectCoverWidth('Add to library');
        await capture(tester, 'catalog-acquire-$name-failed');
        // An old completion cannot replace the new book's acquisition state.
        bridge.pending = Completer<CatalogAddedBook>();
        controller.dispatch(const BrowseAddRequested());
        expect(controller.model.acquisition.busy, true);
        controller.dispatch(const BrowseBookRequested('1'));
        bridge.pending.complete((
          book: harnessLibraryBooks().first,
          existing: false,
        ));
        await until(
          tester,
          () => controller.model.details?.book.id == '1' && changes == 2,
        );
        expect(controller.model.acquisition.result, isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final dark in [false, true]) {
    for (final (width, scale) in [(600.0, 1.0), (800.0, 2.0), (1280.0, 1.0)]) {
      testWidgets(
        'source actions reflow within the frame (dark: $dark, width: $width, scale: $scale)',
        (tester) async {
          HarnessView(size: Size(width, 1000), textScale: scale).apply(tester);
          tester.platformDispatcher.platformBrightnessTestValue = dark
              ? Brightness.dark
              : Brightness.light;
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final details = await tester.runAsync(() => catalog.book('0'));
          final messages = <BrowseMessage>[];
          final layout = ShellLayout.forWidth(width);
          await tester.pumpWidget(
            productionShell(
              home: Scaffold(
                body: ShellFrame(
                  layout: layout,
                  model: const ShellModel(place: ShellPlace.search),
                  covers: const {},
                  actions: ShellActions(
                    selectPlace: (_) {},
                    openBook: (_) {},
                    closeBook: (_) {},
                    addBooks: null,
                    loadCover: (_) => false,
                  ),
                  child: ShellBrowsePage(
                    layout: layout,
                    model: BrowseModel(details: details),
                    local: const ShellSearchModel(),
                    dispatch: messages.add,
                    onChosen: (_) {},
                  ),
                ),
              ),
            ),
          );
          final picker = find.byKey(const ValueKey('catalog-edition-picker'));
          final page = tester.getRect(find.byType(ShellBrowsePage));
          final pickerBounds = tester.getRect(picker);
          expect(pickerBounds.right, closeTo(page.right - 32, 0.1));
          if (width == 600) {
            expect(pickerBounds.width, closeTo(page.width - 64, 0.1));
          }
          if (width == 1280) {
            final source = tester.getRect(
              find.widgetWithText(ShadButton, 'View at source'),
            );
            final support = tester.getRect(
              find.widgetWithText(ShadButton, 'Support Project Gutenberg'),
            );
            expect(support.top, closeTo(source.top, 0.1));
            expect(support.left, greaterThan(source.right));
          }
          for (final (name, label, url) in [
            ('source', 'View at source', details!.editions.first.sourceUrl),
            (
              'support',
              'Support Project Gutenberg',
              details.editions.first.supportUrl,
            ),
          ]) {
            final button = find.widgetWithText(ShadButton, label);
            await tester.ensureVisible(button);
            await tester.pumpAndSettle();
            await capture(
              tester,
              'catalog-framed-${width.toInt()}-${dark ? 'dark' : 'light'}-$name',
            );
            final bounds = tester.getRect(button);
            expect(bounds.height, greaterThanOrEqualTo(44));
            expect(bounds.right, lessThanOrEqualTo(width));
            await tester.tap(button);
            expect((messages.last as BrowseLinkRequested).url, url);
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('the release credit names its recorded source, not the edition', (
    tester,
  ) async {
    const HarnessView(size: Size(1280, 900)).apply(tester);
    final d = (await tester.runAsync(() => catalog.book('0')))!;
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellBrowsePage(
            layout: ShellLayout.desktop,
            model: BrowseModel(
              details: (
                book: d.book,
                editions: d.editions,
                subjects: d.subjects,
                authors: d.authors,
                summary: d.summary,
                readingEase: d.readingEase,
                description: null,
                wordCount: null,
                released: '2014-05-25',
                releasedBy: 'Standard Ebooks',
                series: const [],
                genres: const [],
                moreByAuthor: const [],
              ),
            ),
            local: const ShellSearchModel(),
            dispatch: (_) {},
            onChosen: (_) {},
          ),
        ),
      ),
    );
    // The selected edition is Project Gutenberg's.
    expect(d.editions.first.sourceName, 'Project Gutenberg');
    expect(find.text('May 25, 2014 by Standard Ebooks'), findsOneWidget);
    expect(find.textContaining('by Project Gutenberg'), findsNothing);
  });

  testWidgets(
    'phones show five subjects and a chip for the rest',
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.macOS,
    }),
    (tester) async {
      final d = (await tester.runAsync(() => catalog.book('0')))!;
      final messages = <BrowseMessage>[];
      // Eight headings, one a Standard Ebooks duplicate of a Gutenberg one,
      // make seven tags.
      const subjects = [
        'Courtship -- Fiction',
        'Courtship--Fiction',
        'Domestic fiction',
        'England -- Fiction',
        'Love stories',
        'Sisters -- Fiction',
        'Social classes -- Fiction',
        'Young women -- Fiction',
      ];
      Future<void> show(
        ShellLayout layout,
        Size size, {
        bool expanded = false,
      }) {
        HarnessView(size: size).apply(tester);
        return tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ShellBrowsePage(
                layout: layout,
                model: BrowseModel(
                  details: (
                    book: d.book,
                    editions: d.editions,
                    subjects: subjects,
                    authors: d.authors,
                    summary: d.summary,
                    readingEase: d.readingEase,
                    description: null,
                    wordCount: null,
                    released: null,
                    releasedBy: null,
                    series: const [],
                    genres: const [],
                    moreByAuthor: const [],
                  ),
                  subjectsExpanded: expanded,
                ),
                local: const ShellSearchModel(),
                dispatch: messages.add,
                onChosen: (_) {},
              ),
            ),
          ),
        );
      }

      await show(ShellLayout.phone, const Size(430, 932));
      for (final tag in [
        'Courtship',
        'Domestic fiction',
        'England',
        'Love stories',
        'Sisters',
      ]) {
        expect(find.text(tag), findsOneWidget);
      }
      expect(find.text('Social classes'), findsNothing);
      expect(find.text('Courtship--Fiction'), findsNothing);
      final more = find.widgetWithText(ActionChip, '+2 more');
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      expect(tester.getSize(more).height, greaterThanOrEqualTo(44));
      await tester.tap(more);
      expect(messages.whereType<BrowseSubjectsExpanded>(), hasLength(1));

      await show(ShellLayout.phone, const Size(430, 932), expanded: true);
      expect(find.text('Young women'), findsOneWidget);
      expect(find.text('+2 more'), findsNothing);

      // Wider layouts show every tag without the chip.
      await show(ShellLayout.desktop, const Size(1280, 900));
      expect(find.text('Young women'), findsOneWidget);
      expect(find.text('+2 more'), findsNothing);
    },
  );

  testWidgets('several authors keep the book facts on their own line', (
    tester,
  ) async {
    const HarnessView(size: Size(430, 932)).apply(tester);
    final d = (await tester.runAsync(() => catalog.book('0')))!;
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellBrowsePage(
            layout: ShellLayout.phone,
            model: BrowseModel(
              details: (
                book: d.book,
                editions: d.editions,
                subjects: const [],
                authors: [
                  d.authors.single,
                  (
                    id: 'chapman',
                    name: 'R. W. Chapman',
                    birthYear: 1881,
                    deathYear: 1960,
                    books: 1,
                  ),
                ],
                summary: null,
                readingEase: d.readingEase,
                description: null,
                wordCount: null,
                released: null,
                releasedBy: null,
                series: const [],
                genres: const [],
                moreByAuthor: const [],
              ),
            ),
            local: const ShellSearchModel(),
            dispatch: (_) {},
            onChosen: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('1881–1960'), findsOneWidget);
    final facts = find.text('English · Reading ease 69');
    expect(facts, findsOneWidget);
    // Below every author line, not sharing a row with the last one.
    expect(
      tester.getTopLeft(facts).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('1881–1960')).dy),
    );
  });

  testWidgets('authorless books keep their facts; links are labelled links', (
    tester,
  ) async {
    const HarnessView(size: Size(1280, 900), textScale: 2).apply(tester);
    final semantics = tester.ensureSemantics();
    final d = (await tester.runAsync(() => catalog.book('0')))!;
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ShellLink(label: 'Li', onPressed: () {}),
              Expanded(
                child: ShellBrowsePage(
                  layout: ShellLayout.desktop,
                  model: BrowseModel(
                    details: (
                      book: d.book,
                      editions: d.editions,
                      subjects: d.subjects,
                      authors: const [],
                      summary: d.summary,
                      readingEase: d.readingEase,
                      // Blank values the schema's trim admits show nothing.
                      description: ' \n\n\t',
                      wordCount: null,
                      released: null,
                      releasedBy: null,
                      series: const [(name: '\t\n', position: 3)],
                      genres: const [],
                      moreByAuthor: const [],
                    ),
                  ),
                  local: const ShellSearchModel(),
                  dispatch: (_) {},
                  onChosen: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('English · Reading ease 69'), findsOneWidget);
    expect(find.text('About this book'), findsNothing);
    final short = tester.getRect(find.byType(ShellLink).first);
    expect(short.width, greaterThanOrEqualTo(44));
    expect(short.height, greaterThanOrEqualTo(44));
    final link = tester.getSemantics(find.byType(ShellLink).first);
    expect(link.label, 'Li');
    expect(link.flagsCollection.isLink, isTrue);
    expect(link.flagsCollection.isButton, isFalse);
    expect(link.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(link.flagsCollection.isFocused, Tristate.isFalse);
    // The link node follows keyboard focus onto and away from the link.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      tester
          .getSemantics(find.byType(ShellLink).first)
          .flagsCollection
          .isFocused,
      Tristate.isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      tester
          .getSemantics(find.byType(ShellLink).first)
          .flagsCollection
          .isFocused,
      Tristate.isFalse,
    );
    expect(link.getSemanticsData().hasAction(SemanticsAction.focus), isTrue);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an edition names its catalog when the source has another name', (
    tester,
  ) async {
    const HarnessView(size: Size(1280, 900)).apply(tester);
    final details = (await tester.runAsync(() => catalog.book('0')))!;
    final e = details.editions.first;
    // As a catalog the reader adds may carry another source's books.
    final course = (
      catalogId: 'course',
      catalogName: 'Course Library',
      sourceId: e.sourceId,
      editionId: e.editionId,
      sourceName: e.sourceName,
      sourceWebsite: e.sourceWebsite,
      catalogCredit: e.catalogCredit,
      supportUrl: e.supportUrl,
      variant: e.variant,
      language: e.language,
      sourceUrl: e.sourceUrl,
      rights: e.rights,
      acquisitionUrl: e.acquisitionUrl,
      format: e.format,
      sizeBytes: e.sizeBytes,
      coverUrl: e.coverUrl,
      rules: e.rules,
    );
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellBrowsePage(
            layout: ShellLayout.desktop,
            model: BrowseModel(
              details: (
                book: details.book,
                editions: [course, ...details.editions.skip(1)],
                subjects: details.subjects,
                authors: details.authors,
                summary: details.summary,
                readingEase: details.readingEase,
                description: details.description,
                wordCount: details.wordCount,
                released: details.released,
                releasedBy: details.releasedBy,
                series: details.series,
                genres: details.genres,
                moreByAuthor: details.moreByAuthor,
              ),
            ),
            local: const ShellSearchModel(),
            dispatch: (_) {},
            onChosen: (_) {},
          ),
        ),
      ),
    );
    expect(
      find.text('Course Library · Project Gutenberg · With images'),
      findsOneWidget,
    );
    // The source keeps its credit and its support link.
    expect(find.text('Support Project Gutenberg'), findsOneWidget);
    await capture(tester, 'catalog-edition-other-catalog');
    await tester.tap(find.byKey(const ValueKey('catalog-edition-picker')));
    await tester.pumpAndSettle();
    await capture(tester, 'catalog-edition-other-catalog-menu');
    expect(
      find.widgetWithText(
        PopupMenuItem<int>,
        'Project Gutenberg · Without images',
      ),
      findsOneWidget,
    );
  });

  testWidgets('sources without a donation URL have no support action', (
    tester,
  ) async {
    const HarnessView(size: Size(1280, 900)).apply(tester);
    final noDonations = createCatalogFixture(
      Directory('${root.path}/no-donations'),
      supportUrl: null,
    );
    addTearDown(noDonations.close);
    final details = await tester.runAsync(() => noDonations.book('0'));
    final messages = <BrowseMessage>[];
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellBrowsePage(
            layout: ShellLayout.desktop,
            model: BrowseModel(details: details),
            local: const ShellSearchModel(),
            dispatch: messages.add,
            onChosen: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Support Project Gutenberg'), findsNothing);
    expect(find.text('Support this source'), findsNothing);
    await tester.tap(find.text('View at source'));
    expect(
      (messages.single as BrowseLinkRequested).url,
      details!.editions.first.sourceUrl,
    );
    await capture(tester, 'catalog-source-no-donations');
    await tester.pumpWidget(const SizedBox());
  });

  for (final dark in [false, true]) {
    testWidgets(
      'catalog failures are announced in danger, not neutral statuses (dark: $dark)',
      (tester) async {
        const HarnessView(size: Size(800, 900)).apply(tester);
        tester.platformDispatcher.platformBrightnessTestValue = dark
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final semantics = tester.ensureSemantics();
        final details = await tester.runAsync(() => catalog.book('0'));
        final options = await CatalogHarnessBridge(catalog)
            .catalogSaveOptions();
        final book = BrowseModel(details: details, saveOptions: options);
        for (final (name, model, message, error) in [
          (
            'catalog',
            const BrowseModel(failed: true),
            'The catalog could not be read. Leave Search and try again.',
            true,
          ),
          (
            'details',
            const BrowseModel(detailFailed: true),
            'The catalog could not be read. Leave Search and try again.',
            true,
          ),
          (
            'link',
            book.copyWith(linkFailed: true),
            'The source could not be opened. Try again.',
            true,
          ),
          (
            'locations',
            book.copyWith(saveOptions: () => null),
            'Save locations could not be loaded.',
            true,
          ),
          (
            'changed',
            book.copyWith(
              acquisition: const BrowseAcquisition(
                failed: true,
                locationChanged: true,
              ),
            ),
            'The save location changed. Choose a save location again before adding.',
            true,
          ),
          (
            'add',
            book.copyWith(acquisition: const BrowseAcquisition(failed: true)),
            'The book could not be added. Check your connection and save location, then try again.',
            true,
          ),
          (
            'cancelled',
            book.copyWith(
              acquisition: const BrowseAcquisition(cancelled: true),
            ),
            'Download cancelled.',
            false,
          ),
          (
            'loading',
            book.copyWith(saveOptions: () => null, optionsBusy: true),
            'Loading save locations…',
            false,
          ),
          (
            'progress',
            book.copyWith(
              acquisition: const BrowseAcquisition(
                busy: true,
                received: 4096,
                total: 8192,
              ),
            ),
            'Downloading and adding…',
            false,
          ),
        ]) {
          await tester.pumpWidget(
            productionShell(
              home: Scaffold(
                body: ShellBrowsePage(
                  layout: ShellLayout.tablet,
                  model: model,
                  local: const ShellSearchModel(),
                  dispatch: (_) {},
                  onChosen: (_) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final text = find.text(message);
          expect(text, findsOneWidget, reason: name);
          await tester.ensureVisible(text);
          await tester.pumpAndSettle();
          final danger = ShadTheme.of(tester.element(text))
              .colorScheme
              .destructive;
          final style = DefaultTextStyle.of(tester.element(text)).style
              .merge(tester.widget<Text>(text).style);
          expect(style.color, error ? danger : isNot(danger), reason: name);
          if (error) {
            expect(
              tester.getSemantics(text).flagsCollection.isLiveRegion,
              isTrue,
              reason: name,
            );
          }
          await capture(
            tester,
            'catalog-error-${dark ? 'dark' : 'light'}-$name',
          );
          await tester.pumpWidget(const SizedBox());
        }
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'a changed destination reloads its label and requires a fresh choice before retry',
    (tester) async {
      const HarnessView(size: Size(1440, 900)).apply(tester);
      final semantics = tester.ensureSemantics();
      final addButtonSemantics = find.ancestor(
        of: find.text('Add to library'),
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.button == true,
        ),
      );
      final bridge = _AcquiringBridge(catalog)
        ..options = (
          locations: [
            (
              id: 'drive',
              label: 'Google Drive · Original',
              generation: 1,
              directory: 'original',
            ),
          ],
          selected: 'drive',
        );
      final controller = BrowseController(
        bridge: bridge,
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ShellBrowsePage(
                layout: ShellLayout.desktop,
                model: controller.model,
                local: controller.local.model,
                dispatch: controller.dispatch,
                onChosen: (_) {},
              ),
            ),
          ),
        ),
      );
      controller.dispatch(const BrowseBookRequested('0'));
      await until(
        tester,
        () =>
            controller.model.details != null &&
            controller.model.saveOptions != null,
      );
      await tester.ensureVisible(find.text('Add to library'));
      await tester.tap(find.text('Add to library'));
      bridge.options = (
        locations: [
          (
            id: 'drive',
            label: 'Google Drive · Changed',
            generation: 1,
            directory: 'changed',
          ),
        ],
        selected: 'drive',
      );
      bridge.pending.completeError(const CatalogDestinationChanged());
      await until(
        tester,
        () =>
            controller.model.acquisition.locationChanged &&
            controller.model.saveOptions?.locations.single.directory ==
                'changed',
      );
      expect(find.text('Google Drive · Original'), findsNothing);
      expect(find.text('Google Drive · Changed'), findsOneWidget);
      expect(
        find.text(
          'The save location changed. Choose a save location again before adding.',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Add to library'));
      await tester.tapAt(tester.getCenter(find.text('Add to library')));
      await tester.pump();
      expect(controller.model.acquisition.busy, false);
      expect(
        tester.getSemantics(addButtonSemantics).flagsCollection.isEnabled,
        Tristate.isFalse,
      );
      await capture(tester, 'catalog-review-location-changed');
      // Choosing another edition must not bypass the destination confirmation.
      // Centred, clear of the page's top edge, as a reader would tap it.
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey('catalog-edition-picker'))),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('catalog-edition-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          PopupMenuItem<int>,
          'Project Gutenberg · Without images',
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.model.acquisition.locationChanged, true);
      bridge.selectionFailure = StateError('preference write failed');
      await Scrollable.ensureVisible(
        tester.element(find.text('Google Drive · Changed')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google Drive · Changed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private library on this device').last);
      await tester.pumpAndSettle();
      await until(
        tester,
        () =>
            !controller.model.locationBusy &&
            controller.model.acquisition.failed,
      );
      bridge.pending = Completer<CatalogAddedBook>();
      await tester.ensureVisible(find.text('Add to library'));
      await tester.tapAt(tester.getCenter(find.text('Add to library')));
      await tester.pump();
      expect(controller.model.acquisition.locationChanged, true);
      expect(controller.model.acquisition.busy, false);
      expect(
        tester.getSemantics(addButtonSemantics).flagsCollection.isEnabled,
        Tristate.isFalse,
      );
      bridge.selectionFailure = null;
      await Scrollable.ensureVisible(
        tester.element(find.text('Google Drive · Changed')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google Drive · Changed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google Drive · Changed').last);
      await tester.pumpAndSettle();
      await until(
        tester,
        () =>
            !controller.model.acquisition.locationChanged &&
            !controller.model.locationBusy,
      );
      await tester.ensureVisible(find.text('Add to library'));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(addButtonSemantics).flagsCollection.isEnabled,
        Tristate.isTrue,
      );
      bridge.pending = Completer<CatalogAddedBook>();
      await tester.tap(find.text('Add to library'));
      await tester.pump();
      expect(controller.model.acquisition.busy, true);
      bridge.pending.complete((
        book: harnessLibraryBooks().first,
        existing: false,
      ));
      await until(tester, () => controller.model.acquisition.result != null);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    },
  );

  testWidgets(
    'Add refreshes personal matches; first Read works during shelf refresh and rail Search stays in the reader',
    (tester) async {
      const HarnessView(size: Size(1440, 900)).apply(tester);
      final bridge = _AcquiringBridge(catalog);
      await tester.pumpWidget(
        productionShell(
          home: ProductShell(
            bridgeFactory: () => bridge,
            readerBuilder: (_, book, _, _, _, _, _, _, _, _) =>
                Scaffold(body: Center(child: Text('Reading ${book.title}'))),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find
            .descendant(
              of: find.byType(ShellSidebar),
              matching: find.text('Search'),
            )
            .last,
      );
      await until(
        tester,
        () => find
            .byKey(const ValueKey('browse-search-field'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.enterText(
        find.byKey(const ValueKey('browse-search-field')),
        'Pride',
      );
      ShellBrowsePage page() => tester.widget(find.byType(ShellBrowsePage));
      await until(
        tester,
        () =>
            !page().model.busy &&
            !page().model.refreshing &&
            !page().local.busy &&
            page().model.books.length == 1,
      );
      expect(page().local.books, isEmpty);
      await tester.tap(find.text('Pride and Prejudice').first);
      await until(tester, () => page().model.saveOptions != null);
      await tester.ensureVisible(find.text('Add to library'));
      await tester.tap(find.text('Add to library'));
      const added = FlutterLibraryBook(
        bookId: 999,
        title: 'Pride and Prejudice',
        format: FlutterBookFormat.epub,
        pathKey: '/test/added.epub',
        managed: true,
        progress: 0,
        dateAdded: '2026-11-20',
      );
      bridge.books.add(added);
      bridge.shelfRefresh = Completer<void>();
      addTearDown(() {
        if (!bridge.shelfRefresh!.isCompleted) bridge.shelfRefresh!.complete();
      });
      bridge.pending.complete((book: added, existing: false));
      await until(
        tester,
        () => find.text('Read').evaluate().isNotEmpty && !page().local.busy,
      );
      expect(page().local.books.map((b) => b.bookId), [999]);
      expect(find.text('Reading Pride and Prejudice'), findsNothing);
      await tester.ensureVisible(find.text('Read'));
      await tester.pumpAndSettle();
      await capture(tester, 'catalog-review-added');
      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();
      expect(find.text('Reading Pride and Prejudice'), findsOneWidget);
      // The background shelf request is still held: no second Read tap needed.
      expect(bridge.shelfRefresh!.isCompleted, false);
      await tester.tap(find.byTooltip('Search').first);
      await tester.pumpAndSettle();
      expect(find.byType(ShellSearchPalette), findsOneWidget);
      expect(find.text('Reading Pride and Prejudice'), findsOneWidget);
      expect(find.byType(ShellBrowsePage), findsNothing);
      await capture(tester, 'catalog-review-reader-search');
      bridge.shelfRefresh!.complete();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('desktop shelf cards keep a title\'s volume line', (
    tester,
  ) async {
    const HarnessView(size: Size(1280, 900)).apply(tester);
    final controller = BrowseController(
      bridge: CatalogHarnessBridge(catalog),
      openLink: (_) async {},
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (_, _) => ShellBrowsePage(
              layout: ShellLayout.desktop,
              model: controller.model,
              local: controller.local.model,
              dispatch: controller.dispatch,
              onChosen: (_) {},
            ),
          ),
        ),
      ),
    );
    controller.dispatch(const BrowseOpened());
    final c = controller.model.criteria;
    controller.dispatch(
      BrowseChanged((
        query: 'tales',
        filter: c.filter,
        category: null,
        language: null,
        source: null,
        author: null,
        genres: [],
      )),
    );
    await until(
      tester,
      () =>
          controller.model.books.length == 1 &&
          !controller.model.busy &&
          !controller.model.refreshing,
    );
    // A two-line title and its volume line all show on the cover shelf.
    // The generated cover repeats the title; the caption is the 14 px one.
    final title = find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          widget.data == 'A study of stories and tales\nVolume 2' &&
          widget.style?.fontSize == 14,
    );
    expect(title, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(title);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(paragraph.size.height, greaterThan(2 * 19));

    // A title too long for three lines keeps its volume on the last line.
    controller.dispatch(
      BrowseChanged((
        query: 'navigations',
        filter: c.filter,
        category: null,
        language: null,
        source: null,
        author: null,
        genres: [],
      )),
    );
    await until(
      tester,
      () =>
          controller.model.books.length == 1 &&
          controller.model.books.single.id == '3' &&
          !controller.model.busy,
    );
    Finder caption(String text) => find.byWidgetPredicate(
      (widget) =>
          widget is Text && widget.data == text && widget.style?.fontSize == 14,
    );
    expect(caption('Volume 3'), findsOneWidget);
    expect(
      tester
          .renderObject<RenderParagraph>(caption('Volume 3'))
          .didExceedMaxLines,
      isFalse,
    );
    expect(
      caption(
        'The principal navigations, voyages, traffiques and discoveries '
        'of the English nation',
      ),
      findsOneWidget,
    );
    // Assistive technology hears the whole title once, not its two parts.
    expect(
      find.bySemanticsLabel(
        RegExp(r'^The principal navigations.*English nation — Volume 3\n'),
      ),
      findsOneWidget,
    );

    // Smaller text shrinks the shelf with its captions and nothing overflows.
    tester.platformDispatcher.textScaleFactorTestValue = 0.9;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(caption('Volume 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('larger screens switch free books between grid and list, '
      'and remember the choice', (tester) async {
    final bridge = CatalogHarnessBridge(catalog);
    Future<BrowseController> open(Size size) async {
      HarnessView(size: size).apply(tester);
      final controller = BrowseController(
        bridge: bridge,
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      final layout = ShellLayout.forWidth(size.width);
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ShellBrowsePage(
                layout: layout,
                model: controller.model,
                local: controller.local.model,
                dispatch: controller.dispatch,
                onChosen: (_) {},
              ),
            ),
          ),
        ),
      );
      controller.dispatch(const BrowseOpened());
      final c = controller.model.criteria;
      controller.dispatch(
        BrowseChanged((
          query: 'study',
          filter: c.filter,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      await until(
        tester,
        () =>
            controller.model.books.length > 3 &&
            !controller.model.busy &&
            !controller.model.refreshing,
      );
      return controller;
    }

    final rows = find.descendant(
      of: find.byType(ShellBrowsePage),
      matching: find.byType(ListTile),
    );
    final shelf = find.byWidgetPredicate(
      (widget) =>
          widget is ListView && widget.scrollDirection == Axis.horizontal,
    );
    var controller = await open(const Size(1280, 900));
    expect(shelf, findsOneWidget);
    expect(rows, findsNothing);
    // Icons alone; the nouns are their tooltips and accessible names.
    expect(find.text('List'), findsNothing);
    expect(find.byIcon(LucideIcons.layoutList), findsOneWidget);
    expect(find.bySemanticsLabel('List'), findsOneWidget);
    await tester.tap(find.byTooltip('List'));
    await tester.pump();
    expect(controller.model.layout, BrowseLayout.list);
    expect(shelf, findsNothing);
    expect(rows, findsWidgets);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(bridge.layout, 'list');

    // A later visit starts from the saved choice.
    await tester.pumpWidget(const SizedBox());
    controller = await open(const Size(1280, 900));
    expect(controller.model.layout, BrowseLayout.list);
    expect(shelf, findsNothing);
    expect(rows, findsWidgets);

    // Phones always use rows and offer no choice.
    await tester.pumpWidget(const SizedBox());
    bridge.layout = 'grid';
    await open(const Size(430, 932));
    expect(find.byTooltip('Grid'), findsNothing);
    expect(shelf, findsNothing);
    expect(rows, findsWidgets);

    // Choosing the grid on screen while a saved list loads keeps the grid.
    await tester.pumpWidget(const SizedBox());
    final slow = _DelayedLayoutBridge(catalog);
    final early = BrowseController(bridge: slow, openLink: (_) async {});
    addTearDown(early.dispose);
    early.dispatch(const BrowseOpened());
    early.dispatch(const BrowseLayoutChanged(BrowseLayout.grid));
    slow.loading.complete();
    await until(
      tester,
      () => slow.answered && !early.model.busy && !early.model.refreshing,
    );
    expect(early.model.layout, BrowseLayout.grid);
    expect(slow.layout, 'grid');
  });

  testWidgets(
    'Search navigation queries the local catalog and selects edition rights',
    (tester) async {
      const HarnessView(size: Size(1280, 900)).apply(tester);
      await tester.pumpWidget(
        productionShell(
          home: ProductShell(
            bridgeFactory: () => CatalogHarnessBridge(catalog),
            readerBuilder: (_, book, _, _, _, _, _, _, _, _) =>
                Text('Reading ${book.title}'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find
            .descendant(
              of: find.byType(ShellSidebar),
              matching: find.text('Search'),
            )
            .last,
      );
      await until(
        tester,
        () =>
            find.byType(ShellBrowsePage).evaluate().isNotEmpty &&
            !tester
                .widget<ShellBrowsePage>(find.byType(ShellBrowsePage))
                .model
                .busy &&
            !tester
                .widget<ShellBrowsePage>(find.byType(ShellBrowsePage))
                .model
                .refreshing,
      );
      expect(find.text('Browse free books'), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText('Pride');
      await until(
        tester,
        () =>
            tester
                .widget<ShellBrowsePage>(find.byType(ShellBrowsePage))
                .model
                .books
                .length ==
            1,
      );
      final page = tester.widget<ShellBrowsePage>(find.byType(ShellBrowsePage));
      expect(page.model.books.single.id, '0');
      expect(page.model.offline, isTrue);
      expect(find.text('Pride and Prejudice'), findsWidgets);
      await capture(tester, 'catalog-desktop-results');
      await tester.tap(find.text('Pride and Prejudice').first);
      await until(tester, () => find.text('Edition').evaluate().isNotEmpty);
      expect(
        find.text('Public domain in the USA. Check the law where you live.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('catalog-edition-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          PopupMenuItem<int>,
          'Project Gutenberg · Without images',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Alternate edition rights — check the source.'),
        findsOneWidget,
      );
      expect(
        find.text('Public domain in the USA. Check the law where you live.'),
        findsNothing,
      );
      await capture(tester, 'catalog-desktop-details');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Edition'), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.tap(find.text('Pride and Prejudice').first);
      await until(tester, () => find.text('Edition').evaluate().isNotEmpty);
      await tester.tap(find.text('Back to Search'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ShellBrowsePage>(find.byType(ShellBrowsePage))
            .model
            .criteria
            .query,
        'Pride',
      );
      expect(find.text('Pride and Prejudice'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'paging, authors, filters and superseded selections remain local',
    (tester) async {
      final links = <Uri>[];
      final controller = BrowseController(
        bridge: CatalogHarnessBridge(catalog),
        openLink: (uri) async => links.add(uri),
      );
      addTearDown(controller.dispose);
      controller.dispatch(const BrowseOpened());
      await until(
        tester,
        () => !controller.model.busy && !controller.model.refreshing,
      );
      expect(controller.model.books, hasLength(30));
      expect(controller.model.more, isTrue);
      controller.dispatch(const BrowseMoreRequested());
      await until(tester, () => !controller.model.busy);
      expect(controller.model.books, hasLength(37));
      expect(controller.model.books.map((b) => b.id).toSet(), hasLength(37));
      expect(controller.model.more, isFalse);
      controller.dispatch(
        const BrowseChanged((
          query: 'Austen',
          filter: BrowseFilter.authors,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      await until(tester, () => !controller.model.busy);
      expect(controller.model.authors.single.books, 36);
      final austen = controller.model.authors.single;
      controller.dispatch(
        BrowseChanged((
          query: '',
          filter: BrowseFilter.freeBooks,
          category: 'fiction',
          language: 'ja',
          source: 'gutenberg',
          author: austen,
          genres: [],
        )),
      );
      await until(tester, () => !controller.model.busy);
      expect(
        controller.model.books,
        isEmpty,
        reason: 'Japanese book belongs to a different author',
      );
      controller.dispatch(
        const BrowseChanged((
          query: 'Pride',
          filter: BrowseFilter.freeBooks,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      controller.dispatch(
        const BrowseChanged((
          query: '猫',
          filter: BrowseFilter.freeBooks,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      await until(tester, () => !controller.model.busy);
      expect(controller.model.books.single.id, '1');
      controller.dispatch(const BrowseBookRequested('0'));
      controller.dispatch(const BrowseBackRequested());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();
      expect(controller.model.details, isNull);
      expect(controller.model.detailFailed, isFalse);
      controller.dispatch(const BrowseLinkRequested('file:///not-a-source'));
      controller.dispatch(
        const BrowseLinkRequested('https://www.gutenberg.org/ebooks/1342'),
      );
      await tester.pump();
      expect(links.map((u) => u.scheme), ['https']);
    },
  );

  testWidgets('personal title matches page without losing earlier results', (
    tester,
  ) async {
    final controller = BrowseController(
      bridge: CatalogHarnessBridge(
        catalog,
        books: [
          for (var i = 0; i < 37; i++)
            FlutterLibraryBook(
              bookId: i,
              title: 'Personal story $i',
              format: FlutterBookFormat.epub,
              pathKey: '/books/$i.epub',
              managed: true,
              progress: 0,
              dateAdded: '2026-11-21',
            ),
        ],
      ),
      openLink: (_) async {},
    );
    addTearDown(controller.dispose);
    controller.dispatch(
      const BrowseChanged((
        query: 'Personal',
        filter: BrowseFilter.yourBooks,
        category: null,
        language: null,
        source: null,
        author: null,
        genres: [],
      )),
    );
    await until(tester, () => !controller.local.model.busy);
    expect(controller.local.model.books, hasLength(30));
    expect(controller.local.model.titlesMore, isTrue);
    controller.dispatch(const BrowseLocalMoreRequested());
    await until(tester, () => !controller.local.model.busy);
    expect(controller.local.model.books.map((b) => b.bookId).toList(), [
      for (var i = 0; i < 37; i++) i,
    ]);
    expect(controller.local.model.titlesMore, isFalse);
  });

  for (final corrupt in [false, true]) {
    testWidgets(
      'catalog ${corrupt ? 'read failure' : 'first use'} stays usable',
      (tester) async {
        const HarnessView(size: Size(430, 932)).apply(tester);
        final database = File('${root.path}/catalog.sqlite3');
        if (corrupt) {
          database.writeAsBytesSync([0]);
        } else {
          database.deleteSync();
        }
        final controller = BrowseController(
          bridge: CatalogHarnessBridge(catalog),
          openLink: (_) async {},
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: controller,
                builder: (_, _) => ShellBrowsePage(
                  layout: ShellLayout.phone,
                  model: controller.model,
                  local: controller.local.model,
                  dispatch: controller.dispatch,
                  onChosen: (_) {},
                ),
              ),
            ),
          ),
        );
        controller.dispatch(const BrowseOpened());
        await tester.pump();
        await capture(tester, 'catalog-phone-updating');
        await until(
          tester,
          () => !controller.model.busy && !controller.model.refreshing,
        );
        expect(controller.model.failed, corrupt);
        expect(
          find.text(
            corrupt
                ? 'The catalog could not be read. Leave Search and try again.'
                : 'Connect to the internet to get the free-book catalog on this device.',
          ),
          findsOneWidget,
        );
        await capture(
          tester,
          'catalog-phone-${corrupt ? 'read-failure' : 'first-use'}',
        );
        await tester.enterText(
          find.byKey(const ValueKey('browse-search-field')),
          'Quiet',
        );
        await until(tester, () => !controller.local.model.busy);
        expect(find.text('The Quiet Cartographer'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  for (final size in [const Size(1280, 900), const Size(360, 740)]) {
    testWidgets('edition picker dismisses before acting behind it at $size', (
      tester,
    ) async {
      HarnessView(size: size).apply(tester);
      final semantics = tester.ensureSemantics();
      final controller = BrowseController(
        bridge: CatalogHarnessBridge(catalog),
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      var additions = 0;
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ShellFrame(
                layout: ShellLayout.forWidth(size.width),
                model: const ShellModel(place: ShellPlace.search),
                covers: const {},
                actions: ShellActions(
                  selectPlace: (_) {},
                  openBook: (_) {},
                  closeBook: (_) {},
                  addBooks: null,
                  loadCover: (_) => false,
                ),
                child: ShellBrowsePage(
                  layout: ShellLayout.forWidth(size.width),
                  model: controller.model,
                  local: controller.local.model,
                  dispatch: (message) {
                    if (message is BrowseAddRequested) additions++;
                    controller.dispatch(message);
                  },
                  onChosen: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      controller.dispatch(const BrowseBookRequested('0'));
      // Save options can arrive before the details that render the controls.
      await until(
        tester,
        () =>
            controller.model.details != null &&
            controller.model.saveOptions != null,
      );
      final picker = find.byKey(const ValueKey('catalog-edition-picker'));
      await tester.ensureVisible(find.text('Add to library'));
      // The author shelf below lets Add scroll to the top; bring the picker
      // back so the menu opens over Add.
      await tester.ensureVisible(picker);
      await tester.pumpAndSettle();
      await tester.tap(picker);
      await tester.pumpAndSettle();
      final option = find.widgetWithText(
        PopupMenuItem<int>,
        'Project Gutenberg · Without images',
      );
      expect(option, findsOneWidget);
      expect(find.semantics.byLabel('Add to library'), findsNothing);
      expect(find.semantics.byLabel('Library'), findsNothing);
      expect(
        tester.semantics
            .simulatedAccessibilityTraversal()
            .where(
              (node) => node.getSemanticsData().hasAction(SemanticsAction.tap),
            )
            .map((node) => node.label),
        unorderedEquals([
          'Project Gutenberg · With images\nEPUB · en · 0.1 MB',
          'Project Gutenberg · Without images\nEPUB · en',
          'Dismiss menu',
        ]),
      );
      // Tap the lower edge of Add, outside the popup even when it overlaps
      // the top of the button. Dismissing must not start acquisition.
      final add = tester.getRect(
        find
            .ancestor(
              of: find.text('Add to library'),
              matching: find.byType(ShadButton),
            )
            .first,
      );
      final outside = Offset(add.center.dx, add.bottom - 1);
      final menu = tester.getRect(
        find
            .ancestor(of: option, matching: find.byType(SingleChildScrollView))
            .first,
      );
      expect(menu.contains(outside), false);
      await tester.tapAt(outside);
      await tester.pumpAndSettle();
      expect(option, findsNothing);
      expect(additions, 0);
      expect(controller.model.edition, 0);
      expect(controller.model.details, isNotNull);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(option, findsNothing);
      expect(controller.model.details, isNotNull);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      final alternate = find.semantics.byLabel(RegExp('Without images'));
      tester.semantics.tap(alternate);
      await tester.pumpAndSettle();
      expect(option, findsNothing);
      expect(controller.model.edition, 1);
      expect(additions, 0);
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        contains(isSemantics(label: 'Add to library')),
      );
      expect(find.semantics.byLabel('Library'), findsOne);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      tester.semantics.performAction(
        find.semantics.byLabel('Dismiss menu'),
        SemanticsAction.dismiss,
      );
      await tester.pumpAndSettle();
      expect(option, findsNothing);
      expect(controller.model.edition, 1);
      expect(controller.model.details, isNotNull);
      tester.semantics.tap(find.semantics.byLabel('Add to library'));
      await tester.pumpAndSettle();
      expect(additions, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(controller.model.details, isNull);
      semantics.dispose();
    });
  }

  for (final count in [1, 24]) {
    testWidgets(
      'edition dropdown supports $count choices without expanding details',
      (tester) async {
        HarnessView(
          size: count == 24 ? const Size(360, 740) : const Size(390, 844),
          textScale: count == 24 ? 2 : 1,
        ).apply(tester);
        final variants = createCatalogFixture(
          Directory('${root.path}/variants'),
          editionCount: count,
        );
        final controller = BrowseController(
          bridge: CatalogHarnessBridge(variants),
          openLink: (_) async {},
        );
        addTearDown(() async {
          controller.dispose();
          await variants.close();
        });
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: controller,
                builder: (_, _) => ShellBrowsePage(
                  layout: ShellLayout.phone,
                  model: controller.model,
                  local: controller.local.model,
                  dispatch: controller.dispatch,
                  onChosen: (_) {},
                ),
              ),
            ),
          ),
        );
        controller.dispatch(const BrowseBookRequested('0'));
        await until(tester, () => controller.model.details != null);
        final picker = find.byKey(const ValueKey('catalog-edition-picker'));
        await tester.ensureVisible(picker);
        await tester.pumpAndSettle();
        final lastLabel = count == 1
            ? 'Project Gutenberg · With images'
            : 'Project Gutenberg · Additional variant $count';
        if (count > 1) expect(find.text(lastLabel), findsNothing);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text(lastLabel).last,
          250,
          scrollable: find
              .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable),
              )
              .last,
        );
        await tester.pumpAndSettle();
        await capture(tester, 'catalog-phone-$count-edition-menu');
        await tester.tap(find.widgetWithText(PopupMenuItem<int>, lastLabel));
        await tester.pumpAndSettle();
        expect(controller.model.edition, count - 1);
        expect(find.text(lastLabel), findsOneWidget);
        expect(
          find.text(
            count == 1
                ? 'Public domain in the USA. Check the law where you live.'
                : 'Alternate edition rights — check the source.',
          ),
          findsOneWidget,
        );
        if (count == 24) {
          await tester.tap(picker);
          await tester.pumpAndSettle();
          final selected = find.widgetWithText(PopupMenuItem<int>, lastLabel);
          final selectedRect = tester.getRect(selected);
          final menuRect = tester.getRect(
            find
                .ancestor(
                  of: selected,
                  matching: find.byType(SingleChildScrollView),
                )
                .first,
          );
          expect(selectedRect.top, greaterThanOrEqualTo(menuRect.top));
          expect(selectedRect.bottom, lessThanOrEqualTo(menuRect.bottom));
          expect(selected.hitTestable(), findsOneWidget);
          await capture(tester, 'catalog-phone-24-reopened-edition-menu');
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(controller.model.edition, 22);
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'a retired genre leaves the open book alone; free-book filters drop authors',
    (tester) async {
      final controller = BrowseController(
        bridge: CatalogHarnessBridge(catalog),
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      controller.dispatch(const BrowseOpened());
      await until(
        tester,
        () => !controller.model.busy && !controller.model.refreshing,
      );
      // With the panel open, its counts follow the pruned search.
      controller.dispatch(const BrowseFiltersOpened());
      // A genre a catalog update retired, still chosen when a book opens.
      controller.dispatch(
        const BrowseChanged((
          query: '',
          filter: BrowseFilter.all,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: ['romance', 'retired'],
        )),
      );
      controller.dispatch(const BrowseBookRequested('0'));
      await until(
        tester,
        () =>
            !controller.model.busy &&
            !controller.model.detailBusy &&
            controller.model.criteria.genres.length == 1,
      );
      expect(controller.model.criteria.genres, ['romance']);
      expect(controller.model.details?.book.id, '0');
      await until(tester, () => !controller.model.facetsBusy);
      expect(controller.model.facets.books, 1);
      expect([
        for (final value in controller.model.facets.values) value.id,
      ], contains('romance'));
      controller.dispatch(const BrowseFiltersClosed());

      // Jane Austen wrote no Japanese book here, so a Japanese-only search
      // for her suggests no author.
      controller.dispatch(const BrowseBackRequested());
      controller.dispatch(
        const BrowseChanged((
          query: 'Austen',
          filter: BrowseFilter.all,
          category: null,
          language: 'ja',
          source: null,
          author: null,
          genres: [],
        )),
      );
      await until(tester, () => !controller.model.busy);
      expect(controller.model.books, isEmpty);
      expect(controller.model.authors, isEmpty);
    },
  );

  testWidgets('genre counts combine All and separate personal/free scopes', (
    tester,
  ) async {
    final bridge =
        CatalogHarnessBridge(
            catalog,
            books: harnessLibraryBooks().take(2).toList(),
          )
          ..genreIndex = LibraryGenreIndex(
            taxonomy: GenreAliasTable.parse(
              File('assets/genres/aliases.json').readAsStringSync(),
              File('assets/genres/taxonomy.json').readAsStringSync(),
            ).taxonomy.where((v) => v.id != 'human_drama').toList(),
            books: const {
              1: ['romance', 'novel'],
              2: ['romance', 'mystery', 'comic'],
            },
          );
    final controller = BrowseController(bridge: bridge, openLink: (_) async {});
    addTearDown(controller.dispose);
    controller.dispatch(const BrowseOpened());
    await until(
      tester,
      () => !controller.model.busy && !controller.model.refreshing,
    );
    controller.dispatch(const BrowseFiltersOpened());
    await until(tester, () => !controller.model.facetsBusy);
    expect(controller.model.facets.books, 39); // 37 catalog + 2 personal
    for (final (scope, count) in [
      (BrowseFilter.all, 3),
      (BrowseFilter.yourBooks, 2),
      (BrowseFilter.freeBooks, 1),
    ]) {
      for (final genres in [
        ['romance'],
        ['romance', 'mystery'], // Not in the installed catalog.
        ['romance', 'human_drama'], // Not in the personal taxonomy.
      ]) {
        controller.dispatch(
          BrowseChanged((
            query: '',
            filter: scope,
            category: null,
            language: null,
            source: null,
            author: null,
            genres: genres,
          )),
        );
        await until(
          tester,
          () =>
              !controller.model.busy &&
              !controller.model.facetsBusy &&
              !controller.local.model.busy,
        );
        expect(controller.model.facets.books, count);
        expect(
          controller.model.facets.values
              .singleWhere((v) => v.id == 'romance')
              .books,
          count,
        );
        expect(
          controller.local.model.books.length,
          scope == BrowseFilter.freeBooks ? 0 : 2,
        );
        expect(
          controller.model.books.length,
          scope == BrowseFilter.yourBooks ? 0 : 1,
        );
      }
    }
    controller.dispatch(
      const BrowseChanged((
        query: '夏目',
        filter: BrowseFilter.all,
        category: null,
        language: null,
        source: null,
        author: null,
        genres: ['romance'],
      )),
    );
    await until(tester, () => !controller.model.busy);
    expect(controller.model.books, isEmpty);
    expect(controller.model.authors, isEmpty);
  });

  testWidgets('unavailable personal counts preserve catalog genre choices', (
    tester,
  ) async {
    HarnessView(size: const Size(430, 932)).apply(tester);
    final bridge = CatalogHarnessBridge(catalog)
      ..genreFacetFailure = const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.limitExceeded,
        message: 'Too many notes to count.',
      );
    final controller = BrowseController(bridge: bridge, openLink: (_) async {});
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (_, _) => ShellBrowsePage(
              layout: ShellLayout.phone,
              model: controller.model,
              local: controller.local.model,
              dispatch: controller.dispatch,
              onChosen: (_) {},
            ),
          ),
        ),
      ),
    );
    controller.dispatch(
      const BrowseChanged((
        query: '',
        filter: BrowseFilter.all,
        category: null,
        language: null,
        source: null,
        author: null,
        genres: ['romance'],
      )),
    );
    await until(tester, () => !controller.model.busy);
    controller.dispatch(const BrowseFiltersOpened());
    await until(tester, () => !controller.model.facetsBusy);
    await tester.pumpAndSettle();
    expect(controller.model.facetsKnown, isFalse);
    expect(controller.model.facets.books, 1);
    final romance = find.byKey(const ValueKey('browse-filter-romance'));
    expect(romance, findsOneWidget);
    expect(
      find.descendant(of: romance, matching: find.text('1')),
      findsNothing,
    );
    expect(find.widgetWithText(ShadButton, 'Show results'), findsOneWidget);
    await capture(tester, 'personal-genres-phone-counts-unavailable');
  });

  for (final (name, size, locale) in [
    ('desktop', const Size(1280, 900), const Locale('en')),
    ('phone', const Size(430, 932), const Locale('en')),
    ('phone-ja', const Size(430, 932), const Locale('ja')),
  ]) {
    testWidgets('$name personal genres work before a catalog is installed', (
      tester,
    ) async {
      HarnessView(size: size).apply(tester);
      final ja = locale.languageCode == 'ja';
      final taxonomy = GenreAliasTable.parse(
        File('assets/genres/aliases.json').readAsStringSync(),
        File('assets/genres/taxonomy.json').readAsStringSync(),
      ).taxonomy;
      final bridge =
          HarnessBridge(
              books: [
                for (var i = 1; i <= 4; i++)
                  FlutterLibraryBook(
                    bookId: i,
                    title: 'Local fixture $i',
                    format: FlutterBookFormat.epub,
                    pathKey: '/fixtures/$i.epub',
                    managed: false,
                    progress: 0,
                    dateAdded: '2026-12-03',
                  ),
              ],
            )
            ..genreIndex = LibraryGenreIndex(
              taxonomy: taxonomy,
              books: const {
                1: ['romance', 'shonen', 'comic'],
                2: ['mystery', 'seinen', 'comic'],
                3: ['romance', 'adult', 'novel'],
                4: [],
              },
            );
      final controller = BrowseController(
        bridge: bridge,
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      final layout = ShellLayout.forWidth(size.width);
      await tester.pumpWidget(
        productionShell(
          locale: locale,
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ShellBrowsePage(
                layout: layout,
                model: controller.model,
                local: controller.local.model,
                dispatch: controller.dispatch,
                onChosen: (_) {},
              ),
            ),
          ),
        ),
      );
      controller.dispatch(const BrowseOpened());
      await until(tester, () => !controller.model.busy);
      controller.dispatch(const BrowseFiltersOpened());
      await until(tester, () => !controller.model.facetsBusy);
      expect(controller.model.facets.books, 4);
      expect(
        {for (final v in controller.model.facets.values) v.id: v.books},
        {
          'romance': 2,
          'mystery': 1,
          'shonen': 1,
          'seinen': 1,
          'adult': 1,
          'comic': 2,
          'novel': 1,
        },
      );
      // English does not suppress manga audiences. The 18+ library value
      // stays available with Show 18+ free books off.
      expect(
        find.byKey(const ValueKey('browse-filter-shonen')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('browse-filter-adult')), findsOneWidget);
      expect(find.widgetWithText(FilterChip, '18+'), findsOneWidget);
      if (layout == ShellLayout.phone) {
        expect(
          find.widgetWithText(ShadButton, ja ? '結果を表示' : 'Show results'),
          findsOneWidget,
        );
      }
      await tester.pumpAndSettle();
      await capture(tester, 'personal-genres-$name-default');
      Future<void> choose(String id) async {
        final chip = find.byKey(ValueKey('browse-filter-$id'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await until(
          tester,
          () => !controller.model.facetsBusy && !controller.local.model.busy,
        );
      }

      await choose('romance');
      expect(controller.local.model.books.map((book) => book.bookId), [1, 3]);
      // Changing Show to Your books retains the shared genre selection.
      final scope = find.widgetWithText(ChoiceChip, ja ? '自分の本' : 'Your books');
      await tester.ensureVisible(scope);
      await tester.tap(scope);
      await until(
        tester,
        () => !controller.model.facetsBusy && !controller.local.model.busy,
      );
      expect(controller.model.criteria.genres, ['romance']);
      expect(controller.model.criteria.filter, BrowseFilter.yourBooks);
      await choose('mystery');
      expect(controller.local.model.books.map((book) => book.bookId), [
        1,
        2,
        3,
      ]);
      await choose('comic');
      expect(controller.local.model.books.map((book) => book.bookId), [1, 2]);
      expect(controller.model.facets.books, 2);
      await tester.pumpAndSettle();
      await capture(tester, 'personal-genres-$name-filtered');
      if (layout == ShellLayout.phone) {
        expect(find.text(ja ? '2件を表示' : 'Show 2 results'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('browse-filter-show')));
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      }
      await until(tester, () => !controller.model.filtersOpen);
      expect(find.text('Local fixture 1'), findsOneWidget);
      expect(find.text('Local fixture 2'), findsOneWidget);
      expect(find.text('Local fixture 3'), findsNothing);
      final applied = find.byKey(const ValueKey('browse-applied-filters'));
      expect(applied, findsOneWidget);
      await capture(tester, 'personal-genres-$name-applied');
      final clear = find.descendant(
        of: applied,
        matching: find.text(ja ? 'すべて解除' : 'Clear all'),
      );
      await tester.ensureVisible(clear);
      await tester.tap(clear);
      await until(
        tester,
        () => !controller.local.model.busy && !controller.model.busy,
      );
      expect(controller.model.criteria.genres, isEmpty);
      expect(applied, findsNothing);
      // Obsolete personal audience options disappear synchronously, before
      // the free-book count completes (Show 18+ free books is still off).
      controller.dispatch(const BrowseFiltersOpened());
      controller.dispatch(
        const BrowseChanged((
          query: '',
          filter: BrowseFilter.yourBooks,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      await until(tester, () => !controller.model.facetsBusy);
      expect(find.byKey(const ValueKey('browse-filter-adult')), findsOneWidget);
      controller.dispatch(
        const BrowseChanged((
          query: '',
          filter: BrowseFilter.freeBooks,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      expect(controller.model.facets.values, isEmpty);
      await tester.pump();
      expect(find.byKey(const ValueKey('browse-filter-adult')), findsNothing);
    });
  }

  for (final (name, size, locale) in [
    ('desktop', const Size(1280, 900), const Locale('en')),
    ('phone', const Size(430, 932), const Locale('en')),
    ('phone-ja', const Size(430, 932), const Locale('ja')),
  ]) {
    testWidgets('$name genre filters narrow free books and chips remove them', (
      tester,
    ) async {
      HarnessView(size: size).apply(tester);
      final ja = locale.languageCode == 'ja';
      final controller = BrowseController(
        bridge: CatalogHarnessBridge(catalog),
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      final layout = ShellLayout.forWidth(size.width);
      await tester.pumpWidget(
        productionShell(
          locale: locale,
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ShellBrowsePage(
                layout: layout,
                model: controller.model,
                local: controller.local.model,
                dispatch: controller.dispatch,
                onChosen: (_) {},
              ),
            ),
          ),
        ),
      );
      controller.dispatch(const BrowseOpened());
      await until(
        tester,
        () => !controller.model.busy && !controller.model.refreshing,
      );
      // The button is one labelled control that opens the panel for
      // assistive technology too.
      final semantics = tester.ensureSemantics();
      final button = find.byKey(const ValueKey('browse-filter-button'));
      final node = tester.getSemantics(button);
      expect(node.label, ja ? '絞り込み' : 'Filters');
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      tester.semantics.tap(find.semantics.byLabel(ja ? '絞り込み' : 'Filters'));
      await until(
        tester,
        () =>
            controller.model.filtersOpen &&
            !controller.model.facetsBusy &&
            controller.model.facets.values.isNotEmpty,
      );
      await tester.pump();
      final panel = find.byKey(
        ValueKey(
          layout == ShellLayout.phone
              ? 'browse-filter-sheet'
              : 'browse-filter-panel',
        ),
      );
      expect(panel, findsOneWidget);
      if (layout == ShellLayout.phone) {
        // The sheet is modal: the search field behind it is hidden from
        // assistive technology until it closes.
        expect(
          find.semantics.byLabel(
            ja ? 'あなたの本、メモ、無料の本を検索' : 'Search your books, notes and free books',
          ),
          findsNothing,
        );
      }
      // Only values with books are listed: the fixture's taxonomy has four,
      // and only Pride and Prejudice carries them.
      expect(
        [
          for (final chip in tester.widgetList<FilterChip>(
            find.descendant(of: panel, matching: find.byType(FilterChip)),
          ))
            '${chip.key}',
        ],
        [
          "[<'browse-filter-literary'>]",
          "[<'browse-filter-human_drama'>]",
          "[<'browse-filter-romance'>]",
          "[<'browse-filter-novel'>]",
        ],
      );
      await tester.tap(find.byKey(const ValueKey('browse-filter-romance')));
      await until(
        tester,
        () => !controller.model.busy && controller.model.books.length == 1,
      );
      expect(controller.model.criteria.genres, ['romance']);
      expect(controller.model.books.single.title, 'Pride and Prejudice');
      await capture(tester, 'catalog-filters-$name-panel');
      if (layout == ShellLayout.phone) {
        expect(find.text(ja ? '1件を表示' : 'Show 1 result'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('browse-filter-show')));
        await until(tester, () => !controller.model.filtersOpen);
        await tester.pump();
        expect(panel, findsNothing);
      } else {
        // Desktop applies at once and keeps the results beside the panel.
        expect(
          tester.getRect(panel).left,
          greaterThan(
            tester.getRect(find.text('Pride and Prejudice').first).right,
          ),
        );
        // Escape closes it and returns focus to the button.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await until(tester, () => !controller.model.filtersOpen);
        await tester.pump();
        expect(panel, findsNothing);
        expect(
          tester.getSemantics(button).flagsCollection.isFocused,
          Tristate.isTrue,
        );
      }
      semantics.dispose();
      final applied = find.byKey(const ValueKey('browse-applied-filters'));
      expect(
        find.descendant(
          of: applied,
          matching: find.text(ja ? '恋愛' : 'Romance'),
        ),
        findsOneWidget,
      );
      await capture(tester, 'catalog-filters-$name-applied');
      await tester.tap(
        find.descendant(of: applied, matching: find.byIcon(LucideIcons.x)),
      );
      await until(
        tester,
        () => !controller.model.busy && controller.model.books.length > 1,
      );
      expect(controller.model.criteria.genres, isEmpty);
      expect(applied, findsNothing);

      // Native accessibility bounds must match the painted targets, including
      // links beside each other and links wrapped onto a second line.
      controller.dispatch(const BrowseFiltersClosed());
      final linkSemantics = tester.ensureSemantics();
      for (final id in ['romance', 'literary', 'human_drama']) {
        controller.dispatch(const BrowseBookRequested('0'));
        await until(tester, () => controller.model.details != null);
        final link = find.byKey(ValueKey('catalog-genre-$id'));
        await tester.ensureVisible(link);
        await tester.pumpAndSettle();
        final linkNode = tester.getSemantics(link);
        expect(linkNode.flagsCollection.isLink, isTrue);
        expect(
          linkNode.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        var accessibleBounds = linkNode.rect;
        for (var node = linkNode; ;) {
          if (node.transform case final transform?) {
            accessibleBounds = MatrixUtils.transformRect(
              transform,
              accessibleBounds,
            );
          }
          if (node.parent case final parent?) {
            node = parent;
          } else {
            break;
          }
        }
        expect(accessibleBounds, tester.getRect(link));
        await tester.tapAt(accessibleBounds.center);
        await until(
          tester,
          () => controller.model.details == null && !controller.model.busy,
        );
        expect(controller.model.criteria.genres, [id]);
        expect(controller.model.criteria.filter, BrowseFilter.all);
        expect(controller.model.books.single.id, '0');
      }
      linkSemantics.dispose();
    });
  }

  for (final (name, size, dark, scale, locale) in [
    ('desktop', const Size(1280, 900), false, 1.0, const Locale('en')),
    ('desktop-dark', const Size(1280, 900), true, 1.0, const Locale('en')),
    ('desktop-large', const Size(1280, 900), false, 2.0, const Locale('en')),
    ('tablet', const Size(834, 1112), false, 1.0, const Locale('en')),
    ('tablet-wide', const Size(1180, 834), false, 1.0, const Locale('en')),
    ('phone', const Size(430, 932), false, 1.0, const Locale('en')),
    ('phone-dark', const Size(430, 932), true, 1.0, const Locale('en')),
    ('phone-ja-large', const Size(430, 932), false, 2.0, const Locale('ja')),
  ]) {
    testWidgets('$name browse and detail render with real catalog data', (
      tester,
    ) async {
      HarnessView(size: size, textScale: scale).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final controller = BrowseController(
        bridge: CatalogHarnessBridge(catalog),
        openLink: (_) async {},
      );
      addTearDown(controller.dispose);
      final layout = ShellLayout.forWidth(size.width);
      await tester.pumpWidget(
        productionShell(
          locale: locale,
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ShellFrame(
                layout: layout,
                model: const ShellModel(place: ShellPlace.search),
                covers: const {},
                actions: ShellActions(
                  selectPlace: (_) {},
                  openBook: (_) {},
                  closeBook: (_) {},
                  addBooks: null,
                  loadCover: (_) => false,
                ),
                child: ShellBrowsePage(
                  layout: layout,
                  model: controller.model,
                  local: controller.local.model,
                  dispatch: controller.dispatch,
                  onChosen: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      controller.dispatch(const BrowseOpened());
      await until(
        tester,
        () => !controller.model.busy && !controller.model.refreshing,
      );
      await capture(tester, 'catalog-$name-browse');
      controller.dispatch(
        const BrowseChanged((
          query: 'Pride',
          filter: BrowseFilter.freeBooks,
          category: null,
          language: null,
          source: null,
          author: null,
          genres: [],
        )),
      );
      await until(tester, () => !controller.model.busy);
      await capture(tester, 'catalog-$name-results');
      await tester.tap(find.text('Pride and Prejudice').first);
      await until(tester, () => controller.model.details != null);
      await capture(tester, 'catalog-$name-book');
      // The primary genre joins the source eyebrow.
      expect(
        find.text(
          locale.languageCode == 'ja'
              ? 'Project Gutenberg · 恋愛'
              : 'PROJECT GUTENBERG · ROMANCE',
        ),
        findsOneWidget,
      );
      // Three England headings, one in Standard Ebooks' unspaced form,
      // collapse to one tag; the full heading is kept for screen readers.
      expect(find.text('England'), findsOneWidget);
      expect(find.text('England -- Fiction'), findsNothing);
      expect(find.text('England--Fiction'), findsNothing);
      // A date's own hyphen stays with the name: one Wimsey tag, not two.
      expect(
        find.text('Wimsey, Peter, Lord (Fictitious character), 1890-'),
        findsOneWidget,
      );
      expect(
        find.text('Wimsey, Peter, Lord (Fictitious character), 1890'),
        findsNothing,
      );
      expect(find.text('Love stories'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'England -- Fiction',
        ),
        findsOneWidget,
      );
      expect(find.text('Project Gutenberg · Without images'), findsNothing);
      final about = find.text(
        locale.languageCode == 'ja' ? 'この本について' : 'About this book',
      );
      await tester.ensureVisible(about);
      await tester.pumpAndSettle();
      await capture(tester, 'catalog-$name-about');
      expect(
        find.textContaining('Its wit has kept it in print'),
        findsOneWidget,
      );
      // The primary genre leads the Genre row.
      // Each genre is a Link to its filter.
      expect(
        [
          for (final link in tester.widgetList<ShellLink>(
            find.byWidgetPredicate(
              (w) =>
                  w is ShellLink && '${w.key}'.startsWith("[<'catalog-genre-"),
            ),
          ))
            link.label,
        ],
        locale.languageCode == 'ja'
            ? ['恋愛', '純文学', 'ヒューマンドラマ']
            : ['Romance', 'Literary fiction', 'Human drama'],
      );
      if (locale.languageCode == 'ja') {
        expect(find.text('長編小説'), findsOneWidget);
        // A catalog position is a Book position, named as in the library,
        // with a word joiner so the number never wraps from its counter.
        expect(find.text('Austen novels 2\u2060冊目'), findsOneWidget);
      }
      if (locale.languageCode == 'en') {
        for (final text in [
          'Novel',
          'Austen novels, book 2',
          '121,533 words',
          'January 1, 2022 by Project Gutenberg',
        ]) {
          expect(find.text(text), findsOneWidget);
        }
      }
      final picker = find.byKey(const ValueKey('catalog-edition-picker'));
      await tester.ensureVisible(picker);
      await tester.pumpAndSettle();
      if (name == 'desktop') {
        for (var i = 0; i < 30; i++) {
          if (tester.getSemantics(picker).flagsCollection.isFocused ==
              Tristate.isTrue) {
            break;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }
        expect(
          tester.getSemantics(picker).flagsCollection.isFocused,
          Tristate.isTrue,
        );
        await capture(tester, 'catalog-$name-edition-focus');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(picker);
      }
      await tester.pumpAndSettle();
      await capture(tester, 'catalog-$name-edition-menu');
      if (name.startsWith('desktop')) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await capture(tester, 'catalog-$name-edition-option-focus');
        await tester.sendKeyEvent(
          name == 'desktop'
              ? LogicalKeyboardKey.space
              : LogicalKeyboardKey.enter,
        );
      } else {
        await tester.tap(
          find.widgetWithText(
            PopupMenuItem<int>,
            'Project Gutenberg · Without images',
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(controller.model.edition, 1);
      await capture(tester, 'catalog-$name-edition');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  // Opt-in specimens of a real book. Set SHOSAI_REAL_CATALOG to a catalog
  // export built from Gutenberg's downloaded feed with
  // packages/shosai_core/tool/{import_gutenberg,export_catalog_json}.dart.
  // Covers are fetched live, so nothing from the source is checked in.
  final realCatalog = Platform.environment['SHOSAI_REAL_CATALOG'];
  for (final (name, size, dark) in [
    ('desktop', const Size(1280, 900), false),
    ('desktop-dark', const Size(1280, 900), true),
    ('phone', const Size(430, 932), false),
  ]) {
    testWidgets(
      '$name real book page',
      timeout: const Timeout(Duration(minutes: 5)),
      skip: realCatalog == null,
      (tester) async {
        HarnessView(size: size).apply(tester);
        tester.platformDispatcher.platformBrightnessTestValue = dark
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final stage = Directory('${root.path}/real/snapshot')
          ..createSync(recursive: true);
        // Canonical paths, so a trailing slash or symlink in the variable
        // does not shift the relative names.
        final source = Directory(realCatalog!).resolveSymbolicLinksSync();
        for (final file in Directory(source).listSync(recursive: true)) {
          if (file is! File) continue;
          final relative = file.resolveSymbolicLinksSync().substring(
            source.length + 1,
          );
          final target = File('${stage.path}/$relative')
            ..parent.createSync(recursive: true);
          file.copySync(target.path);
        }
        importCatalog(
          stage.path,
          File('${stage.path}/manifest.json').readAsStringSync(),
          Uri.parse('http://127.0.0.1:1/'),
        );
        File('${stage.path}/catalog.sqlite3')
            .copySync('${root.path}/real/catalog.sqlite3');
        final real = CatalogClient(
          '${root.path}/real',
          userAgent: catalogUserAgent,
          snapshot: Uri.parse('http://127.0.0.1:1/'),
        );
        addTearDown(real.close);
        // Relays cover requests to the live sources, keeping their status so
        // the page's own mirror and generated-cover fallbacks run.
        final upstream = _RealCoverHttp().createHttpClient(null);
        final server = (await tester.runAsync(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) async {
            final [host, ...path] = request.uri.pathSegments;
            try {
              final reply =
                  await (await upstream.getUrl(Uri.https(host, path.join('/')))
                        ..headers.set('User-Agent', catalogUserAgent))
                      .close();
              request.response.statusCode = reply.statusCode;
              await request.response.addStream(reply);
            } on Exception {
              request.response.statusCode = 502;
            }
            await request.response.close();
          });
          return server;
        }))!;
        final client = _CoverHttpClient(server.port);
        final previousProvider = debugNetworkImageHttpClientProvider;
        debugNetworkImageHttpClientProvider = () => client;
        try {
          final controller = BrowseController(
            bridge: CatalogHarnessBridge(real),
            openLink: (_) async {},
          );
          addTearDown(controller.dispose);
          final layout = ShellLayout.forWidth(size.width);
          await tester.pumpWidget(
            productionShell(
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: controller,
                  builder: (_, _) => ShellFrame(
                    layout: layout,
                    model: const ShellModel(place: ShellPlace.search),
                    covers: const {},
                    actions: ShellActions(
                      selectPlace: (_) {},
                      openBook: (_) {},
                      closeBook: (_) {},
                      addBooks: null,
                      loadCover: (_) => false,
                    ),
                    child: ShellBrowsePage(
                      layout: layout,
                      model: controller.model,
                      local: controller.local.model,
                      dispatch: controller.dispatch,
                      onChosen: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          );
          controller.dispatch(const BrowseOpened());
          controller.dispatch(
            BrowseBookRequested(
              Platform.environment['SHOSAI_REAL_CATALOG_BOOK'] ??
                  'gutenberg:1342',
            ),
          );
          await until(
            tester,
            () =>
                controller.model.details != null &&
                controller.model.saveOptions != null,
          );
          // Covers arrive over the live network; allow them about 15 s.
          for (var i = 0; i < 100; i++) {
            await tester.pump(const Duration(milliseconds: 50));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
          }
          await capture(tester, 'catalog-real-$name-book');
          await tester.ensureVisible(find.text('View at source'));
          await tester.pumpAndSettle();
          await capture(tester, 'catalog-real-$name-book-source');
          await tester.pumpWidget(const SizedBox());
        } finally {
          debugNetworkImageHttpClientProvider = previousProvider;
          client.close(force: true);
          upstream.close(force: true);
          await tester.runAsync(() => server.close(force: true));
        }
      },
    );
  }
}

/// Holds each save-options read while [held] is set.
class _HeldOptionsBridge extends CatalogHarnessBridge {
  _HeldOptionsBridge(super.catalog);
  Completer<void>? held;
  @override
  Future<CatalogSaveOptions> catalogSaveOptions() async {
    await held?.future;
    return super.catalogSaveOptions();
  }
}

class _DelayedHistoryBridge extends CatalogHarnessBridge {
  _DelayedHistoryBridge(super.catalog);
  final initialRead = Completer<List<String>>();
  final firstWrite = Completer<void>();
  final writeStarted = Completer<void>();
  bool _read = false;
  @override
  Future<List<String>> recentCatalogSearches() {
    if (_read) return super.recentCatalogSearches();
    _read = true;
    return initialRead.future;
  }

  @override
  Future<void> saveRecentCatalogSearches(List<String> queries) async {
    if (!writeStarted.isCompleted) {
      writeStarted.complete();
      await firstWrite.future;
    }
    await super.saveRecentCatalogSearches(queries);
  }
}

class _DelayedLayoutBridge extends CatalogHarnessBridge {
  _DelayedLayoutBridge(super.catalog);
  final loading = Completer<void>();
  bool answered = false;
  // The list saved before this visit, whatever the visit writes meanwhile.
  @override
  Future<String?> catalogLayout() async {
    await loading.future;
    answered = true;
    return 'list';
  }
}

class _AcquiringBridge extends CatalogHarnessBridge {
  _AcquiringBridge(super.catalog) : super(books: [...harnessLibraryBooks()]);
  Completer<CatalogAddedBook> pending = Completer<CatalogAddedBook>();
  Completer<void>? shelfRefresh;
  CatalogSaveOptions? options;
  Object? selectionFailure;

  @override
  Future<void> selectCatalogSaveLocation(String? id) async {
    if (selectionFailure case final failure?) throw failure;
  }

  @override
  Future<CatalogSaveOptions> catalogSaveOptions() async =>
      options ?? await super.catalogSaveOptions();

  @override
  Future<FlutterLibraryPage> libraryPage({
    String? query,
    FlutterBookFormat? format,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) async {
    if ((query ?? '').isEmpty) await shelfRefresh?.future;
    return super.libraryPage(
      query: query,
      format: format,
      sort: sort,
      limit: limit,
      offset: offset,
      cancellationId: cancellationId,
    );
  }

  @override
  Future<CatalogAddedBook> addCatalogBook({
    required String bookId,
    required String catalogId,
    required String editionId,
    required String? locationId,
    required ({int generation, String? directory})? destination,
    required BigInt cancellationId,
    void Function(int, int?)? progress,
  }) {
    progress?.call(4096, 8192);
    return pending.future;
  }
}

class _RealCoverHttp extends HttpOverrides {}

class _CoverHttpClient implements HttpClient {
  _CoverHttpClient(this.port);
  final int port;
  final HttpClient client = _RealCoverHttp().createHttpClient(null)
    ..autoUncompress = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) => client.getUrl(
    Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: port,
      path: '/${url.host}${url.path}',
    ),
  );

  @override
  void close({bool force = false}) => client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
