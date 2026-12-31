import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/shell/view.dart';

import '../support/production_shell_harness.dart';

final _book = FlutterLibraryBook(
  bookId: 7,
  title: 'A Book',
  author: 'Ada',
  format: FlutterBookFormat.pdf,
  pathKey: '/books/a.pdf',
  managed: false,
  progress: 0.42,
  dateAdded: '2026-09-10',
);

/// The collection inside the production composition, so the card's catalog
/// lookups resolve exactly as they do in the application.
Widget _app(Widget child, {Locale? locale}) => productionShell(
  home: Scaffold(body: child),
  locale: locale,
);

LibraryCollection _collection(
  LibraryModel model, {
  ValueChanged<FlutterLibraryBook>? openBook,
  ValueChanged<FlutterLibraryBook>? removeBook,
  VoidCallback? loadMore,
  VoidCallback? retryPaging,
  VoidCallback? retry,
  VoidCallback? addFirstBooks,
  VoidCallback? cancelImport,
}) => LibraryCollection(
  model: model,
  openBook: openBook ?? (_) {},
  openNotes: () {},
  removeBook: removeBook ?? (_) {},
  loadMore: loadMore ?? () {},
  retryPaging: retryPaging ?? () {},
  loadCover: (_) => false,
  retry: retry ?? () {},
  addFirstBooks: addFirstBooks ?? () {},
  cancelImport: cancelImport ?? () {},
);

void main() {
  setUpAll(loadHarnessFonts);

  testWidgets('edition covers follow source updates and page membership', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    LibrarySourceFile source(String connection, String title) =>
        LibrarySourceFile(
          connection,
          connection,
          const core.LocationEntry(
            key: 'same-key',
            name: 'original.cbz',
            isDirectory: false,
          ),
          preview: core.SourcePreview(title: title),
        );
    core.BookEdition edition(LibrarySourceFile source) =>
        core.BookEdition('same-edition', [
          core.EditionFile(
            key: source.locationId,
            title: 'Shelf title',
            author: null,
            format: core.BookFormat.cbz,
            name: source.entry.name,
            source: source.source,
            size: null,
            hasCover: false,
            publication: const core.PublicationMetadata(),
            locator: source.locator,
          ),
        ]);
    for (final layout in FlutterLibraryLayout.values) {
      final alpha = source('a', 'Alpha');
      final beta = source('b', 'Beta');
      var model = LibraryModel(
        sourceFiles: [alpha, beta],
        editions: [edition(alpha)],
        loaded: true,
        layout: layout,
      );
      Future<void> show(String? title) async {
        await tester.pumpWidget(_app(_collection(model)));
        await tester.pumpAndSettle();
        expect(
          tester
              .widgetList<ShellGeneratedCover>(find.byType(ShellGeneratedCover))
              .map((cover) => cover.title),
          title == null ? isEmpty : [title],
        );
      }

      await show('Alpha');
      model = model.copyWith(sourceFiles: [source('a', 'Updated alpha'), beta]);
      await show('Updated alpha');
      model = model.copyWith(editions: [edition(beta)]);
      await show('Beta');
      model = model.copyWith(sourceFiles: [alpha]);
      await show(null);
    }
  });

  testWidgets('an opened edition\'s generated cover sets every credit', (
    tester,
  ) async {
    // The library keeps one author per book; the cover file's own
    // publication facts carry both credits, as a converted Aozora book's
    // cover does.
    const book = FlutterLibraryBook(
      bookId: 9,
      title: '題名',
      author: '原作者',
      format: FlutterBookFormat.epub,
      pathKey: '/books/n.epub',
      managed: true,
      progress: 0,
      dateAdded: '2026-09-10',
    );
    final edition = core.BookEdition('edition-9', [
      core.EditionFile(
        key: 'hash:n',
        title: '題名',
        author: '原作者',
        format: core.BookFormat.epub,
        name: 'n.epub',
        source: 'library',
        size: 1,
        hasCover: false,
        publication: const core.PublicationMetadata(
          contributors: ['原作者', '訳者'],
        ),
        book: core.Book(
          id: 9,
          title: '題名',
          author: '原作者',
          format: core.BookFormat.epub,
          path: '/books/n.epub',
          storageKind: core.StorageKind.managed,
          originalPath: '/books/n.epub',
          contentHash: 'n',
          fileSize: 1,
          hasCover: false,
          progress: 0,
          dateAdded: '2026-09-10',
          lastRead: null,
        ),
      ),
    ]);
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(books: const [book], editions: [edition], loaded: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cover = find.byType(ShellGeneratedCover);
    expect(
      find.descendant(of: cover, matching: find.text('訳')),
      findsOneWidget,
    );

    // The same file previewed in a connected library and not yet opened.
    final source = LibrarySourceFile(
      'archive',
      'Reading archive',
      const core.LocationEntry(key: 'n', name: 'n.epub', isDirectory: false),
      preview: const core.SourcePreview(title: '題名', author: '原作者'),
    );
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(
            sourceFiles: [source],
            editions: [
              core.BookEdition('edition-n', [
                core.EditionFile(
                  key: source.locationId,
                  title: '題名',
                  author: '原作者',
                  format: core.BookFormat.epub,
                  name: 'n.epub',
                  source: source.source,
                  size: null,
                  hasCover: false,
                  publication: const core.PublicationMetadata(
                    contributors: ['原作者', '訳者'],
                  ),
                  locator: source.locator,
                ),
              ]),
            ],
            loaded: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: cover, matching: find.text('訳')),
      findsOneWidget,
    );
  });

  testWidgets(
    'source warnings keep Retry reachable with healthy or empty results',
    (tester) async {
      const warning =
          'Could not refresh Reading archive. Check Settings, then retry.';
      var retries = 0;
      for (final books in [
        <FlutterLibraryBook>[_book],
        <FlutterLibraryBook>[],
      ]) {
        await tester.pumpWidget(
          _app(
            _collection(
              LibraryModel(books: books, loaded: true, sourceWarning: warning),
              retry: () => retries++,
            ),
          ),
        );
        expect(find.text(warning), findsOneWidget);
        await tester.tap(find.text('Retry'));
        await tester.pump();
      }
      expect(retries, 2);
    },
  );

  testWidgets('source recovery keeps paging and collection retries separate', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const warning = 'Reconnect Dropbox to check for new books.';
    for (final failure in ['none', 'paging', 'first page', 'mutation']) {
      final paging = failure == 'paging';
      final reconnect = failure == 'none' || paging;
      var collectionRecoveries = 0;
      var pagingRetries = 0;
      await tester.pumpWidget(
        _app(
          _collection(
            LibraryModel(
              books: [_book],
              loaded: true,
              sourceWarning: warning,
              sourcesRequireReconnect: true,
              loadError: paging || failure == 'first page'
                  ? 'Library query failed'
                  : null,
              error: failure == 'mutation' ? 'Import failed' : null,
              pagingFailed: paging,
            ),
            retry: () => collectionRecoveries++,
            retryPaging: () => pagingRetries++,
          ),
        ),
      );
      expect(
        find.text('Connections'),
        reconnect ? findsOneWidget : findsNothing,
        reason: failure,
      );
      expect(find.text(warning), reconnect ? findsOneWidget : findsNothing);
      await tester.tap(find.text(reconnect ? 'Connections' : 'Retry'));
      expect(collectionRecoveries, 1);
      expect(pagingRetries, 0);
      if (paging) {
        expect(find.text('Library query failed'), findsOneWidget);
        await captureHarnessArtifact(
          tester,
          'restore-reconnect-paging-failure',
        );
        await tester.tap(find.text('Retry'));
        expect(pagingRetries, 1);
        expect(collectionRecoveries, 1);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('shows the reference skeleton grid while page one loads', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _collection(
          const LibraryModel(loading: true, busy: true, loaded: true),
        ),
      ),
    );

    // The skeleton is the reference's grid of placeholder cards under the
    // section title, not a spinner: an empty library shows its eight
    // placeholders.
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('All books'), findsOneWidget);
    expect(find.byType(LibraryBookCard), findsNothing);
    expect(find.byType(LibrarySkeletonCard), findsNWidgets(8));
  });

  testWidgets('explains an empty library with its add-first-books action', (
    tester,
  ) async {
    var added = 0;
    await tester.pumpWidget(
      _app(
        _collection(
          const LibraryModel(loaded: true),
          addFirstBooks: () => added += 1,
        ),
      ),
    );

    expect(find.text('A quiet place for every book'), findsOneWidget);
    expect(
      find.text('No books in library. Import files to get started.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Add your first books'));
    expect(added, 1);
  });

  testWidgets('an empty library loading its import offers cancel', (
    tester,
  ) async {
    var cancelled = 0;
    await tester.pumpWidget(
      _app(
        _collection(
          const LibraryModel(loaded: true, importing: true, busy: true),
          cancelImport: () => cancelled += 1,
        ),
      ),
    );

    expect(find.text('Add your first books'), findsNothing);
    await tester.tap(find.text('Cancel'));
    expect(cancelled, 1);
  });

  testWidgets('distinguishes the no-matches composition from the empty one', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_collection(const LibraryModel(query: 'missing', loaded: true))),
    );

    expect(find.text('No matching books'), findsOneWidget);
    expect(find.text('No books match your search or filter.'), findsOneWidget);
    // The no-matches composition has no action.
    expect(find.text('Add your first books'), findsNothing);

    await tester.pumpWidget(
      _app(
        _collection(
          const LibraryModel(
            query: 'missing',
            format: FlutterBookFormat.pdf,
            loaded: true,
          ),
        ),
      ),
    );
    expect(find.text('No matching books'), findsOneWidget);
  });

  testWidgets('a failure replaces the empty body and keeps recovery', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      _app(
        _collection(
          const LibraryModel(loadError: 'Library query failed', loaded: true),
          retry: () => retries += 1,
        ),
      ),
    );

    expect(find.text('A quiet place for every book'), findsOneWidget);
    expect(find.text('Library query failed'), findsOneWidget);
    // Adding books would misstate a library that failed to load; the failure's
    // own recovery action is the path instead.
    expect(find.text('Add your first books'), findsNothing);
  });

  testWidgets('a failure above loaded books is the collection alert', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(
            books: [_book],
            loaded: true,
            loadError: 'Library query failed',
          ),
          retry: () => retries += 1,
        ),
      ),
    );

    expect(find.text('Library query failed'), findsOneWidget);
    expect(find.byType(LibraryBookCard), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
  });

  testWidgets('renders book metadata and opens the selected book', (
    tester,
  ) async {
    FlutterLibraryBook? opened;
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(books: [_book], loaded: true),
          openBook: (book) => opened = book,
        ),
      ),
    );

    // The card's own title line; the missing cover's generated cover carries
    // a second copy of the title and the author in capitals.
    expect(
      find.byElementPredicate(
        (element) =>
            element.widget is Text &&
            (element.widget as Text).data == 'A Book' &&
            element.findAncestorWidgetOfExactType<ShellGeneratedCover>() ==
                null,
      ),
      findsOneWidget,
    );
    expect(find.text('ADA'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);

    await tester.tap(find.byType(LibraryBookCard));
    expect(opened?.bookId, 7);
  });

  testWidgets('a short page asks for the next page without a scroll', (
    tester,
  ) async {
    var loadMoreCalls = 0;
    var model = LibraryModel(books: [_book], loaded: true, hasMore: true);
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => _collection(
            model,
            loadMore: () {
              loadMoreCalls += 1;
              // The controller owns the transition; here it is simulated so the
              // widget is rebuilt with the page in flight, exactly as it is in
              // the application.
              setState(
                () => model = model.copyWith(loading: true, loadingMore: true),
              );
            },
          ),
        ),
      ),
    );

    // The owner asked for automatic paging (2026-09-25): a page shorter than
    // the viewport has no end to scroll to, so the collection asks for the next
    // page itself instead of waiting for an impossible scroll.
    expect(loadMoreCalls, 1);
    await tester.pump();
    expect(find.text('Load more books'), findsNothing);
    expect(find.text('Loading more…'), findsOneWidget);
  });

  testWidgets('a mutation error does not stop the paging trigger', (
    tester,
  ) async {
    var loadMoreCalls = 0;
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(
            books: [_book],
            loaded: true,
            hasMore: true,
            // A partial import's banner: a different failure surface, so the
            // collection can still ask for its next page.
            error: 'Some files were not imported.',
          ),
          loadMore: () => loadMoreCalls += 1,
        ),
      ),
    );

    expect(find.text('Some files were not imported.'), findsOneWidget);
    expect(loadMoreCalls, 1);
  });

  testWidgets('the pending page is the reference loading line', (tester) async {
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(
            books: [_book],
            loaded: true,
            loading: true,
            loadingMore: true,
            hasMore: true,
          ),
        ),
      ),
    );

    // The reference's paging row names the pending page instead of a control.
    expect(find.text('Loading more…'), findsOneWidget);
    expect(find.text('Load more books'), findsNothing);
    expect(find.byType(LibrarySkeletonCard), findsNothing);
  });

  testWidgets('book actions menu removes the book', (tester) async {
    FlutterLibraryBook? removed;
    await tester.pumpWidget(
      _app(
        _collection(
          LibraryModel(books: [_book], loaded: true),
          removeBook: (book) => removed = book,
        ),
      ),
    );

    await tester.tap(find.byTooltip('Book actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from library'));
    await tester.pump();

    expect(removed?.bookId, 7);
  });

  testWidgets('banner announces a message and runs its action', (tester) async {
    var actions = 0;
    await tester.pumpWidget(
      _app(
        LibraryBanner(
          message: 'Temporary import data could not be removed yet.',
          actionLabel: 'Retry cleanup',
          onAction: () => actions += 1,
        ),
      ),
    );

    expect(
      find.text('Temporary import data could not be removed yet.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry cleanup'));
    expect(actions, 1);
  });

  testWidgets('destructive banner renders its action', (tester) async {
    await tester.pumpWidget(
      _app(
        LibraryBanner(
          message: 'The library could not be loaded.',
          actionLabel: 'Retry',
          destructive: true,
          onAction: () {},
        ),
      ),
    );

    expect(find.text('Retry'), findsOneWidget);
  });

  for (final (dark, width) in [(true, 390.0), (false, 1280.0)]) {
    testWidgets('a series card whose files differ names each position as an '
        'alternative (dark=$dark)', (tester) async {
      HarnessView(size: Size(width, 1800)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      LibrarySourceFile source(String id, String title) => LibrarySourceFile(
        'archive',
        'Reading archive',
        core.LocationEntry(key: id, name: '$id.cbz', isDirectory: false),
        preview: core.SourcePreview(title: title),
      );
      final sources = [
        for (final (id, title) in [
          ('pair', 'Moon pair'),
          ('five', 'Moon five'),
          ('chapters', 'Moon chapters'),
          ('annual', 'Moon annual'),
          ('mixed', 'Moon mixed'),
          ('units', 'Moon units'),
        ])
          source(id, title),
      ];
      core.BookEdition edition(LibrarySourceFile source) =>
          core.BookEdition(source.entry.key, [
            core.EditionFile(
              key: source.entry.key,
              title: source.preview!.title!,
              author: 'Ada Lee',
              format: core.BookFormat.cbz,
              name: source.entry.name,
              source: source.source,
              size: null,
              hasCover: false,
              publication: const core.PublicationMetadata(),
              locator: source.locator,
            ),
          ]);
      // One card per kind of position: a conflict in each unit, a single
      // value, and one EPUB position that contains a comma.
      final model = LibraryModel(
        loaded: true,
        activeSeries: const core.SeriesSummary('moon', 'Moon', 6, 6, 0),
        sourceFiles: sources,
        editions: [for (final file in sources) edition(file)],
        chapterPositions: const {
          'pair': ['3', '4'],
          'five': ['5'],
          'chapters': ['5', '6', '7'],
          'annual': ['Annual, Part II'],
          'mixed': ['3', '21'],
          'units': ['2', '2'],
        },
        chapterUnits: const {
          'pair': core.SeriesUnit.volume,
          'five': core.SeriesUnit.volume,
          'chapters': core.SeriesUnit.chapter,
          'annual': core.SeriesUnit.book,
          'mixed': core.SeriesUnit.other,
          'units': core.SeriesUnit.other,
        },
        chapterAlternatives: const {
          'units': [
            (unit: core.SeriesUnit.book, value: '2'),
            (unit: core.SeriesUnit.chapter, value: '2'),
          ],
        },
      );
      final suffix = dark ? 'dark-${width.toInt()}' : 'light-${width.toInt()}';
      await tester.pumpWidget(_app(_collection(model)));
      await tester.pumpAndSettle();
      await captureHarnessArtifact(
        tester,
        'series-position-alternatives-$suffix',
      );
      for (final label in [
        'Volume 3 or 4 · Moon pair',
        'Volume 5 · Moon five',
        'Chapter 5, 6 or 7 · Moon chapters',
        'Book Annual, Part II · Moon annual',
        '3 or 21 · Moon mixed',
        'Book 2 or Chapter 2 · Moon units',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(tester.takeException(), isNull);

      // Japanese follows Edit series: the alternatives inside one unit label.
      await tester.pumpWidget(
        _app(_collection(model), locale: const Locale('ja')),
      );
      await tester.pumpAndSettle();
      await captureHarnessArtifact(
        tester,
        'series-position-alternatives-ja-$suffix',
      );
      for (final label in [
        '第3または4巻 · Moon pair',
        '第5巻 · Moon five',
        '第5, 6または7話 · Moon chapters',
        'Annual, Part II冊目 · Moon annual',
        '3または21 · Moon mixed',
        '2冊目または第2話 · Moon units',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a manga book outside its series page names its unit', (
    tester,
  ) async {
    HarnessView(size: const Size(1280, 900)).apply(tester);
    core.BookEdition edition(String key, String title) => core.BookEdition(
      key,
      [
        core.EditionFile(
          key: key,
          title: title,
          author: 'Ada Lee',
          format: core.BookFormat.cbz,
          name: '$key.cbz',
          source: 'archive',
          size: null,
          hasCover: false,
          publication: const core.PublicationMetadata(),
          locator: LibrarySourceFile(
            'archive',
            'Reading archive',
            core.LocationEntry(key: key, name: '$key.cbz', isDirectory: false),
          ).locator,
        ),
      ],
    );
    const moon = core.SeriesSummary('moon', 'Moon', 2, 2, 0);
    const field = core.SeriesSummary('field', 'Field', 2, 2, 0);
    // In All books, a volume, a chapter and a Book position of a manga series
    // are labelled by unit, and a book of any other series keeps Book.
    final model = LibraryModel(
      loaded: true,
      editions: [
        edition('three', 'Moon three'),
        edition('twenty-one', 'Moon twenty-one'),
        edition('novel', 'Moon novel'),
        edition('second', 'Field second'),
      ],
      seriesLines: const {
        'three': core.SeriesLine(
          moon,
          position: '3',
          unit: core.SeriesUnit.volume,
        ),
        'twenty-one': core.SeriesLine(
          moon,
          position: '21',
          unit: core.SeriesUnit.chapter,
        ),
        'novel': core.SeriesLine(
          moon,
          position: '2',
          unit: core.SeriesUnit.book,
        ),
        'second': core.SeriesLine(field, position: '2'),
      },
    );
    for (final (locale, labels) in [
      (
        const Locale('en'),
        [
          'Moon · Volume\u00a03',
          'Moon · Chapter\u00a021',
          'Moon · Book\u00a02',
          'Field · Book\u00a02',
        ],
      ),
      (const Locale('ja'), ['Moon・第3巻', 'Moon・第21話', 'Moon・2冊目', 'Field・2冊目']),
    ]) {
      await tester.pumpWidget(_app(_collection(model), locale: locale));
      await tester.pumpAndSettle();
      await captureHarnessArtifact(
        tester,
        'series-line-units-${locale.languageCode}',
      );
      for (final label in labels) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(tester.takeException(), isNull);
    }
  });
}
