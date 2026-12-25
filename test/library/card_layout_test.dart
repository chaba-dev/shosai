import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/shell/view.dart';
import 'package:shosai_flutter/theme_tokens.dart';

import '../support/production_shell_harness.dart';

/// Package 3B: the cover-first card and the responsive grid (LB-11 … LB-15).
///
/// The expectations are transcribed from the pinned Iced reference
/// (`render_book_card`, `widgets::book_button`, `Grid::fluid` at
/// `1e54270a6bb2`) and from the frozen tokens, not read back from the widget, so
/// a wrong mapping cannot agree with itself. Behavior and geometry are checked
/// here; the package's rendered states are captured and inspected in
/// `test/visual/library_cards_test.dart`.

/// The card's own title line, not the generated cover's copy of it.
Finder cardTitle(String title) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == title &&
      element.findAncestorWidgetOfExactType<LibraryBookCard>() != null &&
      element.findAncestorWidgetOfExactType<ShellGeneratedCover>() == null,
  description: 'the card title "$title"',
);

/// The card for [title].
Finder cardFor(String title) =>
    find.ancestor(of: cardTitle(title), matching: find.byType(LibraryBookCard));

/// The grid card's cover box for [title].
///
/// The continue-reading section paints the same book's cover in its own 72x100
/// box, so a bare [LibraryBookCover] finder would measure that one instead.
Finder cardCover(String title) => find.descendant(
  of: cardFor(title),
  matching: find.byType(LibraryBookCover),
);

/// The grid card's action trigger for [title].
Finder cardTrigger(String title) => find.descendant(
  of: cardFor(title),
  matching: find.byTooltip('Book actions'),
);

/// The card trigger's painted scrim: the descendant decoration that paints the
/// refinement's ink. Measuring this widget (rather than inflating the glyph by
/// the padding tokens) is what makes the geometry assertion independent of the
/// implementation's own arithmetic.
///
/// The predicate takes the *translucent* decoration, so the open menu's opaque
/// surface — which is also a descendant of the anchor — is not mistaken for the
/// trigger's own paint.
Finder triggerScrim(Finder trigger) => find.descendant(
  of: trigger,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is DecoratedBox &&
        widget.decoration is BoxDecoration &&
        ((widget.decoration as BoxDecoration).color?.a ?? 0) > 0 &&
        ((widget.decoration as BoxDecoration).color?.a ?? 1) < 1,
  ),
);

/// The box the quiet trigger paints, measured from the scrim widget itself.
Rect triggerSurface(WidgetTester tester, Finder trigger) =>
    tester.getRect(triggerScrim(trigger));

/// The color the refinement's scrim paints over [background].
Color triggerScrimOver(Color background, {required bool active}) =>
    Color.alphaBlend(
      ShosaiTokens.appShadowBase.withValues(
        alpha: active
            ? ShosaiTokens.layoutLibraryCardTriggerScrimActiveAlpha
            : ShosaiTokens.layoutLibraryCardTriggerScrimAlpha,
      ),
      background,
    );

/// The painted color at [point] in the captured frame.
Future<Color> paintedColorAt(WidgetTester tester, Offset point) async {
  final rgba = await captureHarnessRgba(tester);
  final width = tester.view.physicalSize.width ~/ tester.view.devicePixelRatio;
  final x = (point.dx * tester.view.devicePixelRatio).round();
  final y = (point.dy * tester.view.devicePixelRatio).round();
  final offset = (y * width + x) * 4;
  return Color.fromARGB(
    rgba[offset + 3],
    rgba[offset],
    rgba[offset + 1],
    rgba[offset + 2],
  );
}

/// Asserts [actual] is [expected] within one 8-bit step per channel, so the
/// rasterizer's rounding does not make a painted expectation brittle.
void expectPaintedColor(Color actual, Color expected, {String? reason}) {
  final got = actual.toARGB32();
  final want = expected.toARGB32();
  for (final shift in <int>[24, 16, 8, 0]) {
    expect(
      ((got >> shift) & 0xff) - ((want >> shift) & 0xff),
      inInclusiveRange(-1, 1),
      reason:
          '${reason ?? 'painted colour'} (channel ${shift ~/ 8}): '
          '$actual vs $expected',
    );
  }
}

/// The ring the card's trigger paints while focused, or null when it paints
/// none. The decorator keeps its outward-border painter mounted while
/// unfocused and gives it a zero-width border, so only a visible ring counts.
ShadOutwardBorderPainter? triggerFocusRing(
  WidgetTester tester,
  Finder trigger,
) {
  final paints = find.descendant(
    of: trigger,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.foregroundPainter is ShadOutwardBorderPainter,
    ),
  );
  if (paints.evaluate().isEmpty) return null;
  final painter =
      tester.widget<CustomPaint>(paints.first).foregroundPainter
          as ShadOutwardBorderPainter;
  final side = painter.border.top;
  return side.width > 0 && side.color.a > 0 ? painter : null;
}

/// A harness bridge that records what the card asked of it.
class _RecordingBridge extends HarnessBridge {
  _RecordingBridge({super.books, super.covers, this.hasMore = false});

  final List<int> coverRequests = <int>[];
  final List<int> removedBookIds = <int>[];
  int libraryPageCalls = 0;

  /// Whether the first page reports another page, so the collection asks for
  /// the next page; the appended page is the last one.
  final bool hasMore;

  @override
  Future<Uint8List?> libraryCover({
    required int bookId,
    required BigInt cancellationId,
  }) {
    coverRequests.add(bookId);
    return super.libraryCover(bookId: bookId, cancellationId: cancellationId);
  }

  @override
  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({required int bookId}) {
    removedBookIds.add(bookId);
    return super.removeLibraryBook(bookId: bookId);
  }

  @override
  Future<FlutterLibraryPage> libraryPage({
    String? query,
    FlutterBookFormat? format,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) async {
    libraryPageCalls += 1;
    final page = await super.libraryPage(
      query: query,
      format: format,
      sort: sort,
      limit: limit,
      offset: offset,
      cancellationId: cancellationId,
    );
    return FlutterLibraryPage(
      books: page.books,
      hasMore: offset == 0 && hasMore,
    );
  }
}

/// A recording bridge whose removal stays in flight until the test releases it.
class _HeldRemovalBridge extends _RecordingBridge {
  _HeldRemovalBridge({super.books, super.covers});

  final Completer<FlutterLibraryRemoveOutcome> removal =
      Completer<FlutterLibraryRemoveOutcome>();

  @override
  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({required int bookId}) {
    removedBookIds.add(bookId);
    return removal.future;
  }
}

/// Scrolls the collection until its first card is built: on a phone at 200%
/// text the header, the filter row and the bottom bar leave the grid below the
/// fold.
Future<void> revealFirstCard(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.byWidgetPredicate(
      (widget) => widget is LibraryBookCard && widget.book.bookId == 1,
    ),
    120,
    scrollable: find
        .descendant(
          of: find.byType(LibraryCollection),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

Future<HarnessBridge> pumpLibrary(
  WidgetTester tester, {
  Size size = const Size(1280, 800),
  double textScale = 1,
  Locale? locale,
  List<FlutterLibraryBook>? books,
  Map<int, Uint8List>? covers,
  HarnessBridge? bridge,
  void Function(FlutterLibraryBook book)? onOpen,
  bool Function()? ready,
}) async {
  final effective =
      bridge ??
      _RecordingBridge(
        books: books ?? harnessLibraryBooks(),
        covers: covers ?? harnessCovers(),
      );
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await renderHarnessState(
    tester,
    productionShell(
      locale: locale,
      home: ProductShell(
        bridgeFactory: () => effective,
        readerBuilder: (_, book, _, _, _, _, _, _, _, _) {
          onOpen?.call(book);
          return const SizedBox();
        },
      ),
    ),
    ready: ready ?? () => harnessImagesReady(tester),
  );
  return effective;
}

void main() {
  setUpAll(loadHarnessFonts);

  group('shelf sizing', () {
    test('the shelf fits columns of at least 118 px', () {
      // `repeat(auto-fill, minmax(118px, 1fr))` at a 28 px gap on a desktop
      // and 22 px on a tablet; a phone's shelf is always three across.
      expect(libraryGridColumns(1104), 7, reason: '1440 desktop: seven');
      expect(
        libraryGridColumns(896, layout: ShellLayout.tablet),
        6,
        reason: '1180 tablet: six',
      );
      expect(libraryGridColumns(944), 6, reason: '1280 desktop: six');
      expect(libraryGridColumns(264), 2);
      expect(libraryGridColumns(263), 1);
      expect(libraryGridColumns(0), 1, reason: 'never zero columns');
      expect(libraryGridColumns(-1), 1);
      expect(libraryGridColumns(200, layout: ShellLayout.phone), 3);
    });

    testWidgets('the rendered shelf divides the width equally', (tester) async {
      await pumpLibrary(tester);
      // 1280 - 240 sidebar - 96 margins leaves 944 px: six columns of 134 px
      // at a 28 px gap.
      final wide = tester.getRect(find.byType(LibraryBookCard).first);
      expect(wide.width, closeTo(134, 0.6));
      expect(
        tester.getRect(find.byType(LibraryBookCard).at(1)).left - wide.left,
        closeTo(wide.width + 28, 0.6),
        reason: 'cards are one column plus the 28 px gap apart',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpLibrary(tester, size: const Size(900, 700));
      // 900 - 220 - 64 leaves 616 px: four columns of 137.5 px.
      expect(
        tester.getRect(find.byType(LibraryBookCard).first).width,
        closeTo(137.5, 0.6),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpLibrary(tester, size: const Size(390, 844));
      // 390 - 32 leaves 358 px: three columns of 110 px at a 14 px gap.
      expect(
        tester.getRect(find.byType(LibraryBookCard).first).width,
        closeTo(110, 0.6),
      );
    });
  });

  group('card sizing', () {
    LibraryShelf shelfOf(WidgetTester tester) => tester
        .widget<LibraryBookCard>(find.byType(LibraryBookCard).first)
        .shelf;

    testWidgets('the tile is the 2:3 cover and the text it paints', (
      tester,
    ) async {
      await pumpLibrary(tester);
      final context = tester.element(find.byType(LibraryBookCard).first);
      final shelf = shelfOf(tester);
      final extent = libraryCardTileExtent(context, shelf);
      expect(
        tester.getRect(find.byType(LibraryBookCard).first).height,
        extent,
        reason: 'the painted card is exactly one tile',
      );
      expect(
        tester.getSize(cardCover('The Quiet Cartographer')),
        Size(shelf.columnWidth, shelf.columnWidth * 3 / 2),
        reason: 'LB-12: the cover fills the column at 2:3',
      );
      expect(
        extent - shelf.columnWidth * 3 / 2,
        lessThan(90),
        reason: 'below the cover: two title lines, the meta line and the bar',
      );
    });

    testWidgets('a scaled card grows its text, not its cover', (tester) async {
      await pumpLibrary(tester, size: const Size(390, 844), textScale: 2);
      await revealFirstCard(tester);
      final card = tester.getRect(find.byType(LibraryBookCard).first);
      final shelf = shelfOf(tester);
      final extent = libraryCardTileExtent(
        tester.element(find.byType(LibraryBookCard).first),
        shelf,
      );
      expect(card.height, extent);
      expect(
        card.height - shelf.columnWidth * 3 / 2,
        greaterThan(120),
        reason: 'the scaled text block needs the room',
      );
      expect(
        tester.getSize(cardCover('The Quiet Cartographer')).height,
        closeTo(shelf.columnWidth * 3 / 2, 0.01),
        reason: 'the cover keeps its 2:3 box at 200% text',
      );
    });

    testWidgets('the cover sits above the title, meta line and bar', (
      tester,
    ) async {
      await pumpLibrary(tester);
      final card = tester.getRect(find.byType(LibraryBookCard).first);
      final cover = tester.getRect(cardCover('The Quiet Cartographer'));
      final title = tester.getRect(cardTitle('The Quiet Cartographer'));
      final status = tester.getRect(find.text('42%'));
      final progress = tester.getRect(
        find.descendant(
          of: find.byType(LibraryBookCard).first,
          matching: find.byType(ShellProgressBar),
        ),
      );
      expect(cover.top, card.top);
      expect(cover.width, closeTo(card.width, 0.6));
      expect(title.top, greaterThan(cover.bottom));
      expect(status.top, greaterThan(title.top));
      expect(progress.top, greaterThanOrEqualTo(status.bottom));
      expect(progress.bottom, lessThanOrEqualTo(card.bottom));
      expect(progress.height, 3, reason: 'the shelf progress bar is 3 px');
    });

    testWidgets('the type sizes carry the card hierarchy', (tester) async {
      await pumpLibrary(tester);
      for (final (text, size) in <(String, double)>[
        ('The Quiet Cartographer', 14),
        ('42%', 12),
        ('EPUB', 10),
      ]) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(LibraryBookCard).first,
            matching: text == 'The Quiet Cartographer'
                ? cardTitle(text)
                : find.text(text),
          ),
        );
        expect(paragraph.text.style?.fontSize, size, reason: text);
      }
    });
  });

  group('reading status', () {
    testWidgets('zero progress reads as not started, above it as a percent', (
      tester,
    ) async {
      await pumpLibrary(
        tester,
        books: const [
          FlutterLibraryBook(
            bookId: 1,
            title: 'Started',
            author: 'A',
            format: FlutterBookFormat.epub,
            pathKey: '/books/a.epub',
            managed: true,
            progress: 0.42,
            dateAdded: '2026-09-10',
          ),
          FlutterLibraryBook(
            bookId: 2,
            title: 'Untouched',
            author: 'B',
            format: FlutterBookFormat.pdf,
            pathKey: '/books/b.pdf',
            managed: true,
            progress: 0,
            dateAdded: '2026-09-10',
          ),
        ],
      );
      expect(find.text('42%'), findsOneWidget);
      expect(find.text('Not started'), findsOneWidget);
    });

    testWidgets('an unavailable book is not tagged Open', (tester) async {
      // A book whose folder is gone can still have a reader tab from before;
      // its card says Unavailable, and an Open tag beside it would promise a
      // read that cannot happen.
      final shelf = LibraryShelf.of(ShellLayout.desktop, 1280, openTag: true);
      for (final unavailable in [false, true]) {
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: Builder(
                  builder: (context) => SizedBox(
                    width: shelf.columnWidth,
                    height: libraryCardTileExtent(context, shelf),
                    child: LibraryBookCard(
                      book: FlutterLibraryBook(
                        bookId: 1,
                        title: 'Walden',
                        format: FlutterBookFormat.epub,
                        pathKey: '/books/a.epub',
                        managed: false,
                        progress: 0.42,
                        dateAdded: '2026-09-10',
                        unavailable: unavailable,
                      ),
                      cover: null,
                      demandRevision: 0,
                      shelf: shelf,
                      open: true,
                      removing: false,
                      loadCover: (_) => false,
                      openBook: (_) {},
                      removeBook: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Open'),
          unavailable ? findsNothing : findsOneWidget,
          reason: 'unavailable: $unavailable',
        );
        expect(
          find.text('Unavailable'),
          unavailable ? findsOneWidget : findsNothing,
          reason: 'unavailable: $unavailable',
        );
      }
    });

    testWidgets('the Open tag and the status stay whole on a phone column', (
      tester,
    ) async {
      // A phone column is 110 px wide: `EPUB  Not started  Open` does not fit
      // on one line, and the tag must not cut the status or be cut itself.
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      Future<void> pumpCard(Locale locale, double progress, bool open) async {
        final shelf = LibraryShelf.of(ShellLayout.phone, 358, openTag: true);
        await tester.pumpWidget(
          productionShell(
            locale: locale,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: Builder(
                  builder: (context) => SizedBox(
                    width: shelf.columnWidth,
                    height: libraryCardTileExtent(context, shelf),
                    child: LibraryBookCard(
                      book: FlutterLibraryBook(
                        bookId: 1,
                        title: 'Walden',
                        author: 'A',
                        format: FlutterBookFormat.epub,
                        pathKey: '/books/a.epub',
                        managed: true,
                        progress: progress,
                        dateAdded: '2026-09-10',
                      ),
                      cover: null,
                      demandRevision: 0,
                      shelf: shelf,
                      open: open,
                      removing: false,
                      loadCover: (_) => false,
                      openBook: (_) {},
                      removeBook: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      bool cut(Finder text) =>
          tester.renderObject<RenderParagraph>(text).didExceedMaxLines;

      for (final (locale, tag, textScale) in const [
        (Locale('en'), 'Open', 1.0),
        (Locale('en'), 'Open', 2.0),
        (Locale('ja'), '開いた本', 1.0),
        (Locale('ja'), '開いた本', 2.0),
      ]) {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        final l10n = await AppLocalizations.delegate.load(locale);
        for (final progress in const [0.0, 0.42, 1.0]) {
          final reason = '${locale.languageCode} ${textScale}x at $progress';
          final status = find.text(shellReadingStatus(l10n, progress));
          await pumpCard(locale, progress, false);
          final closedCut = cut(status);

          await pumpCard(locale, progress, true);
          expect(cut(status), closedCut, reason: '$reason: status');
          final tagText = find.text(tag);
          expect(tagText, findsOneWidget, reason: reason);
          if (locale.languageCode == 'ja') {
            expect(find.text('読書中'), findsNothing, reason: reason);
          }
          expect(cut(tagText), isFalse, reason: '$reason: tag');
          final paragraph = tester.renderObject<RenderParagraph>(tagText);
          expect(
            paragraph.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(paragraph.size.width + 0.01),
            reason: '$reason: the unwrapped tag must not clip any glyphs',
          );
          final card = tester.getRect(find.byType(LibraryBookCard));
          final tagRect = tester.getRect(tagText);
          expect(
            card.contains(tagRect.topLeft) &&
                tagRect.right <= card.right + 0.01 &&
                tagRect.bottom <= card.bottom + 0.01,
            isTrue,
            reason: '$reason: tag inside the card',
          );
          expect(tester.takeException(), isNull, reason: reason);
        }
      }
    });

    testWidgets('the Japanese catalog supplies the status text', (
      tester,
    ) async {
      await pumpLibrary(
        tester,
        locale: const Locale('ja'),
        books: const [
          FlutterLibraryBook(
            bookId: 2,
            title: '短い',
            author: '芥川龍之介',
            format: FlutterBookFormat.epub,
            pathKey: '/books/b.epub',
            managed: true,
            progress: 0,
            dateAdded: '2026-09-10',
          ),
        ],
      );
      expect(find.text('未読'), findsOneWidget);
      expect(find.text('Not started'), findsNothing);
      expect(find.byTooltip('本の操作'), findsOneWidget);
      expect(find.byTooltip('Book actions'), findsNothing);
    });

    testWidgets('a finished book reads as finished without a bar', (
      tester,
    ) async {
      await pumpLibrary(
        tester,
        books: const [
          FlutterLibraryBook(
            bookId: 3,
            title: 'Read Work',
            format: FlutterBookFormat.pdf,
            pathKey: '/books/c.pdf',
            managed: false,
            progress: 1,
            dateAdded: '2026-09-10',
          ),
        ],
      );
      expect(find.text('Finished'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(LibraryBookCard),
          matching: find.byType(ShellProgressBar),
        ),
        findsNothing,
      );
    });

    testWidgets('a card names its author to assistive technology', (
      tester,
    ) async {
      // The card prints no author row; on a generated cover the author is
      // decoration, so the card's semantics must carry it.
      final handle = tester.ensureSemantics();
      await pumpLibrary(
        tester,
        books: const [
          FlutterLibraryBook(
            bookId: 5,
            title: 'Walden',
            author: 'Henry David Thoreau',
            format: FlutterBookFormat.epub,
            pathKey: '/books/walden.epub',
            managed: true,
            progress: 0,
            dateAdded: '2026-09-10',
          ),
        ],
      );
      final card = find.byType(LibraryBookCard);
      expect(
        find.descendant(
          of: card,
          matching: find.bySemanticsLabel(
            RegExp('Walden, by Henry David Thoreau'),
          ),
        ),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('only a book read to the end is finished', (tester) async {
      // Status and bar follow the progress itself; the shown percentage is
      // the only rounded value.
      const cases = <(double, String, bool)>[
        (0, 'Not started', false),
        (.001, '1%', true),
        (.994, '99%', true),
        (.995, '99%', true),
        (.999, '99%', true),
        (1, 'Finished', false),
      ];
      for (final (progress, status, bar) in cases) {
        // A fresh library per case: the shell keeps its first bridge.
        await tester.pumpWidget(const SizedBox());
        await pumpLibrary(
          tester,
          books: [
            FlutterLibraryBook(
              bookId: 4,
              title: 'Walden',
              format: FlutterBookFormat.epub,
              pathKey: '/books/walden.epub',
              managed: true,
              progress: progress,
              dateAdded: '2026-09-10',
            ),
          ],
        );
        final card = find.byType(LibraryBookCard);
        expect(
          find.descendant(of: card, matching: find.text(status)),
          findsOneWidget,
          reason: 'status at $progress',
        );
        expect(
          find.descendant(of: card, matching: find.byType(ShellProgressBar)),
          bar ? findsOneWidget : findsNothing,
          reason: 'bar at $progress',
        );
      }
    });
  });

  group('covers', () {
    testWidgets('a generated cover sets a Latin author in ui-label', (
      tester,
    ) async {
      // `ui-label` is 11/14 capitals at 600 tracked by 0.08em; a Japanese
      // author takes `ui-caption`, 12/16 at 400, untracked.
      for (final (author, shown, size, height, weight, tracking) in const [
        ('Ada Lovelace', 'ADA LOVELACE', 11.0, 14.0, FontWeight.w600, .88),
        ('夏目漱石', '夏目漱石', 12.0, 16.0, FontWeight.w400, null),
      ]) {
        await tester.pumpWidget(
          productionShell(
            home: Center(
              child: SizedBox(
                width: 168,
                height: 252,
                child: ShellGeneratedCover(
                  title: 'Notes',
                  author: author,
                  type: ShellCoverType.hero,
                ),
              ),
            ),
          ),
        );
        final text = tester.widget<Text>(find.text(shown));
        expect(text.style?.fontSize, size, reason: author);
        expect(
          text.style!.fontSize! * text.style!.height!,
          closeTo(height, 1e-9),
          reason: author,
        );
        expect(text.style?.fontWeight, weight, reason: author);
        expect(text.style?.letterSpacing, tracking, reason: author);
      }
    });

    for (final size in [const Size(1280, 800), const Size(390, 844)]) {
      testWidgets('a missing cover clears its action at ${size.width}px', (
        tester,
      ) async {
        // Longer than the reference's twenty-character cut, so restoring that
        // truncation (finding F8) fails this test.
        const title = 'A Book With No Cover At All';
        await pumpLibrary(
          tester,
          size: size,
          books: const [
            FlutterLibraryBook(
              bookId: 5,
              title: title,
              author: 'Anonymous',
              format: FlutterBookFormat.pdf,
              pathKey: '/books/e.pdf',
              managed: true,
              progress: 0,
              dateAdded: '2026-09-10',
            ),
          ],
          covers: const {},
          ready: () => find.byType(LibraryBookCard).evaluate().isNotEmpty,
        );
        final cover = tester.getRect(find.byType(LibraryBookCover));
        expect(cover.height, closeTo(cover.width * 3 / 2, 0.01));
        expect(find.byType(Image), findsNothing);
        // The typographic cover carries the whole title, not a prefix of it.
        final placeholder = find.descendant(
          of: find.byType(LibraryBookCover),
          matching: find.text(title),
        );
        expect(placeholder, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(placeholder);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(paragraph.text.toPlainText(), title);
        expect(cover.contains(tester.getRect(placeholder).topLeft), isTrue);
        expect(
          tester.getRect(placeholder).top,
          greaterThanOrEqualTo(tester.getRect(cardTrigger(title)).bottom),
          reason: 'Generated title stays below the cover action target',
        );
      });
    }

    for (final size in [const Size(1280, 800), const Size(390, 844)]) {
      testWidgets(
        'a vertical Japanese cover clears its action at ${size.width}px',
        (tester) async {
          // A two-line title reads as one column, its break a space.
          const title = '長い題名の\r\n二行目';
          await pumpLibrary(
            tester,
            size: size,
            books: const [
              FlutterLibraryBook(
                bookId: 5,
                title: title,
                author: '著者',
                format: FlutterBookFormat.epub,
                pathKey: '/books/e.epub',
                managed: true,
                progress: 0,
                dateAdded: '2026-09-10',
              ),
            ],
            covers: const {},
            ready: () => find.byType(LibraryBookCard).evaluate().isNotEmpty,
          );
          Finder glyph(String character) => find.descendant(
            of: find.byType(LibraryBookCover),
            matching: find.text(character),
          );
          final first = tester.getRect(glyph('長'));
          expect(
            first.top,
            greaterThanOrEqualTo(tester.getRect(cardTrigger(title)).bottom),
            reason: 'Vertical title stays below the cover action target',
          );
          expect(glyph('\u3000'), findsOneWidget);
          expect(glyph('\r\n'), findsNothing);
          expect(
            tester.getRect(glyph('目')).bottom,
            lessThan(tester.getRect(find.byType(LibraryBookCover)).bottom),
          );
        },
      );
    }

    testWidgets('a cover paints with the reference semantics label', (
      tester,
    ) async {
      await pumpLibrary(tester, covers: {1: harnessCovers()[1]!});
      expect(
        find.descendant(
          of: find.byType(LibraryBookCard),
          matching: find.byType(Image),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: cardFor('The Quiet Cartographer'),
          matching: find.bySemanticsLabel('Cover of The Quiet Cartographer'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('covers load lazily and stay bounded', (tester) async {
      final books = List.generate(
        120,
        (index) => FlutterLibraryBook(
          bookId: index + 1,
          title: 'Book ${index + 1}',
          author: 'Author',
          format: FlutterBookFormat.epub,
          pathKey: '/books/$index.epub',
          managed: true,
          progress: 0.1,
          dateAdded: '2026-09-10',
        ),
      );
      final bridge = await pumpLibrary(
        tester,
        size: const Size(700, 500),
        books: books,
        covers: {
          for (var index = 1; index <= 120; index += 1)
            index: deterministicPng(width: 24, height: 32, seed: index),
        },
      ) as _RecordingBridge;
      // Only the visible cards asked for a cover; the grid did not build the
      // 120-book list.
      expect(bridge.coverRequests, isNotEmpty);
      expect(
        bridge.coverRequests.length,
        lessThan(60),
        reason: 'the grid did not build, and did not request, 120 covers',
      );
      expect(bridge.coverRequests, contains(1));
      expect(bridge.coverRequests, isNot(contains(120)));
    });
  });

  group('long metadata', () {
    testWidgets('a long Japanese title fills its two lines, then ellipsizes', (
      tester,
    ) async {
      await pumpLibrary(tester, size: const Size(390, 844));
      final title = cardTitle('海辺の図書館 — 失われた書架をめぐる長い旅路');
      final paragraph = tester.renderObject<RenderParagraph>(title);
      // Two whole lines in a phone's narrow column, never a line cut
      // mid-glyph (finding F8). The last line keeps the face's own descent, a
      // pixel or two below its 17 px line.
      expect(paragraph.size.height, inInclusiveRange(2 * 17, 2 * 17 + 2));
      final card = tester.getRect(cardFor('海辺の図書館 — 失われた書架をめぐる長い旅路'));
      final rect = tester.getRect(title);
      expect(card.contains(rect.topLeft), isTrue);
      expect(rect.bottom, lessThanOrEqualTo(card.bottom));
      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);
    });

    testWidgets('an unbreakable token truncates instead of overflowing', (
      tester,
    ) async {
      await pumpLibrary(tester);
      final paragraph = tester.renderObject<RenderParagraph>(
        cardTitle(
          'Donaudampfschifffahrtsgesellschaftskapitaenskajuettenfenster',
        ),
      );
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(
        tester
            .getRect(
              cardFor(
                'Donaudampfschifffahrtsgesellschaftskapitaenskajuettenfenster',
              ),
            )
            .width,
        closeTo(134, 0.6),
        reason: 'the long token does not widen the card',
      );
    });

    testWidgets('200% text keeps the status readable in a narrow column', (
      tester,
    ) async {
      await pumpLibrary(
        tester,
        size: const Size(390, 844),
        textScale: 2,
        books: const [
          FlutterLibraryBook(
            bookId: 2,
            title: '海辺の図書館 — 失われた書架をめぐる長い旅路',
            author: '紫式部',
            format: FlutterBookFormat.epub,
            pathKey: '/books/umibe.epub',
            managed: true,
            progress: 0.07,
            dateAdded: '2026-09-11',
          ),
          FlutterLibraryBook(
            bookId: 5,
            title: 'Untouched',
            author: 'Anonymous',
            format: FlutterBookFormat.pdf,
            pathKey: '/books/no-cover.pdf',
            managed: true,
            progress: 0,
            dateAdded: '2026-09-14',
          ),
        ],
      );
      // The longest status labels stay fully painted: the row wraps into runs
      // rather than ellipsizing the reading status.
      for (final status in ['7%', 'Not started']) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(status),
        );
        expect(paragraph.didExceedMaxLines, isFalse, reason: status);
        final card = tester.getRect(
          find.ancestor(
            of: find.text(status),
            matching: find.byType(LibraryBookCard),
          ),
        );
        expect(
          card.contains(tester.getRect(find.text(status)).topLeft),
          isTrue,
        );
      }
      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);
    });

    testWidgets('a scaled pending card keeps its chip inside the tile', (
      tester,
    ) async {
      final bridge = _HeldRemovalBridge(
        books: harnessLibraryBooks(),
        covers: harnessCovers(),
      );
      await pumpLibrary(
        tester,
        size: const Size(390, 844),
        textScale: 2,
        bridge: bridge,
      );
      await revealFirstCard(tester);

      // Book 1 is managed, so the removal goes through the confirmation the
      // application renders; the confirmation is what starts the pending state.
      // The continue section can push the first row below a compact fold, so
      // the card is scrolled into view before its trigger is used.
      await tester.ensureVisible(cardTrigger('The Quiet Cartographer'));
      await tester.pumpAndSettle();
      await tester.tap(cardTrigger('The Quiet Cartographer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove and delete copy'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Remove and delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      const title = 'The Quiet Cartographer';
      final card = tester.getRect(cardFor(title));
      final chip = tester.getRect(find.text('Removing…'));
      final progress = tester.getRect(
        find.descendant(
          of: cardFor(title),
          matching: find.byType(ShellProgressBar),
        ),
      );
      // The chip is a decorated run of its own at this scale, so the tile's
      // reservation has to include its padding and border.
      expect(card.contains(chip.topLeft), isTrue);
      expect(card.contains(chip.bottomRight), isTrue);
      expect(progress.bottom, lessThanOrEqualTo(card.bottom));
      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);

      bridge.removal.complete(
        const FlutterLibraryRemoveOutcome(
          removed: true,
          managedFileDeletionPending: false,
        ),
      );
      await tester.pumpAndSettle();
    });
  });

  group('actions', () {
    testWidgets(
      'located books offer the matching offline action without opening or removing',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final kept in [false, true]) {
          for (final locale in [const Locale('en'), const Locale('ja')]) {
            final book = FlutterLibraryBook(
              bookId: 7,
              title: 'Walden',
              format: FlutterBookFormat.epub,
              pathKey: '/staged/walden.epub',
              managed: false,
              progress: 0,
              dateAdded: '2026-10-25',
              located: true,
              keptOnDevice: kept,
            );
            final chosen = <FlutterLibraryBook>[];
            final shelf = LibraryShelf.of(ShellLayout.phone, 358);
            await tester.pumpWidget(
              productionShell(
                locale: locale,
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: Builder(
                      builder: (context) => SizedBox(
                        width: shelf.columnWidth,
                        height: libraryCardTileExtent(context, shelf),
                        child: LibraryBookCard(
                          book: book,
                          cover: null,
                          demandRevision: 0,
                          shelf: shelf,
                          removing: false,
                          loadCover: (_) => false,
                          openBook: (_) =>
                              fail('offline action opened the book'),
                          removeBook: (_) =>
                              fail('offline action removed the book'),
                          keepBook: chosen.add,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final l10n = AppLocalizations.of(
              tester.element(find.byType(LibraryBookCard)),
            );
            await tester.tap(find.byTooltip(l10n.cardActionsTooltip));
            await tester.pumpAndSettle();
            final action = find.text(
              kept ? l10n.cardStopKeeping : l10n.cardKeepOnDevice,
            );
            expect(action, findsOneWidget);
            expect(
              tester.renderObject<RenderParagraph>(action).didExceedMaxLines,
              isFalse,
            );
            await tester.tap(action);
            await tester.pumpAndSettle();
            expect(chosen, [book]);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          }
        }
      },
    );

    testWidgets('a card opens by activation and by keyboard', (tester) async {
      final opened = <FlutterLibraryBook>[];
      await pumpLibrary(tester, onOpen: opened.add);
      await tester.tap(find.byType(LibraryBookCard).first);
      await tester.pumpAndSettle();
      expect(opened.map((book) => book.bookId), [1]);

      // The card is a real button: Enter activates it too.
      await tester.pumpWidget(const SizedBox.shrink());
      opened.clear();
      await pumpLibrary(tester, onOpen: opened.add);
      final title = cardTitle('The Quiet Cartographer');
      for (var step = 0; step < 20; step += 1) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (tester
                .getSemantics(title)
                .getSemanticsData()
                .flagsCollection
                .isFocused ==
            ui.Tristate.isTrue) {
          break;
        }
      }
      expect(
        tester.getSemantics(title).getSemanticsData().flagsCollection.isFocused,
        ui.Tristate.isTrue,
        reason: 'the card takes keyboard focus',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.map((book) => book.bookId), [1]);
    });

    testWidgets('the overflow action removes the book it belongs to', (
      tester,
    ) async {
      final bridge = await pumpLibrary(tester) as _RecordingBridge;
      await tester.tap(find.byTooltip('Book actions').at(2));
      await tester.pumpAndSettle();
      // Book 3 is unmanaged, so the reference's remove action applies directly.
      expect(find.text('Remove from library'), findsOneWidget);
      await tester.tap(find.text('Remove from library'));
      await tester.pumpAndSettle();
      expect(bridge.removedBookIds, [3]);
    });

    testWidgets('a managed book offers the delete-copy action', (tester) async {
      await pumpLibrary(tester);
      await tester.tap(find.byTooltip('Book actions').first);
      await tester.pumpAndSettle();
      expect(find.text('Remove and delete copy'), findsOneWidget);
      expect(find.text('Remove from library'), findsNothing);
    });

    testWidgets('the menu action stays readable at 200% text', (tester) async {
      await pumpLibrary(
        tester,
        size: const Size(390, 844),
        textScale: 2,
        locale: const Locale('ja'),
      );
      await revealFirstCard(tester);
      await tester.tap(find.byTooltip('本の操作').first);
      await tester.pumpAndSettle();

      final action = find.text('コピーも削除');
      expect(action, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(action);
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason: 'a scaled action label is not cut',
      );
      final button = tester.getRect(
        find.ancestor(of: action, matching: find.byType(ShadButton)),
      );
      final label = tester.getRect(action);
      expect(button.contains(label.topLeft), isTrue);
      expect(button.contains(label.bottomRight), isTrue);
      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);
    });

    testWidgets('a declined confirmation leaves no pending card', (
      tester,
    ) async {
      final bridge = await pumpLibrary(tester) as _RecordingBridge;
      await tester.tap(find.byTooltip('Book actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove and delete copy'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Removing…'), findsNothing);
      expect(bridge.removedBookIds, isEmpty);
      expect(
        tester
            .widget<ShadButton>(
              find.ancestor(
                of: cardTitle('The Quiet Cartographer'),
                matching: find.byType(ShadButton),
              ),
            )
            .enabled,
        isTrue,
        reason: 'the card stays openable after a declined removal',
      );
    });

    testWidgets('a removal in flight shows its pending state', (tester) async {
      final bridge = _HeldRemovalBridge(
        books: harnessLibraryBooks(),
        covers: harnessCovers(),
      );
      await pumpLibrary(tester, bridge: bridge);

      await tester.tap(find.byTooltip('Book actions').at(2));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from library'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // The reference's pending state: the status chip, no action, no opening.
      expect(find.text('Removing…'), findsOneWidget);
      expect(find.byTooltip('Book actions'), findsNWidgets(5));
      final card = tester.widget<LibraryBookCard>(
        cardFor('Donaudampfschifffahrtsgesellschaftskapitaenskajuettenfenster'),
      );
      expect(card.removing, isTrue);
      final button = tester.widget<ShadButton>(
        find.descendant(
          of: find.byType(LibraryBookCard).at(2),
          matching: find.byType(ShadButton),
        ),
      );
      expect(button.enabled, isFalse, reason: 'a pending card cannot open');

      bridge.removal.complete(
        const FlutterLibraryRemoveOutcome(
          removed: true,
          managedFileDeletionPending: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Removing…'), findsNothing);
    });

    testWidgets('reaching the end of the collection asks for the next page', (
      tester,
    ) async {
      // The owner review (2026-09-25) replaced the ordinary control with
      // automatic paging, so a page taller than the viewport is what proves the
      // trigger: nothing is requested until the scroll reaches the end.
      final many = List.generate(
        60,
        (index) => FlutterLibraryBook(
          bookId: index + 1,
          title: 'Book ${index + 1}',
          author: 'Ada Lovelace',
          format: FlutterBookFormat.pdf,
          pathKey: '/books/${index + 1}.pdf',
          managed: false,
          progress: 0.42,
          dateAdded: '2026-09-10',
        ),
      );
      final bridge = await pumpLibrary(
        tester,
        bridge: _RecordingBridge(
          books: many,
          covers: harnessCovers(count: many.length),
          hasMore: true,
        ),
      ) as _RecordingBridge;
      expect(bridge.libraryPageCalls, 1);
      expect(find.text('Load more books'), findsNothing);

      final scrollable = find.descendant(
        of: find.byType(LibraryCollection),
        matching: find.byType(Scrollable),
      );
      await tester.drag(scrollable, const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(bridge.libraryPageCalls, 2);
    });
  });

  group('the quiet card trigger', () {
    // The owner asked for a subtler trigger than the pinned reference's opaque
    // `SURFACE` square with its `BORDER` (2026-09-25). The painted box stays the
    // reference's — a 13 px glyph in its [5, 8] padding at `radiusSmall` — at
    // the retained cover-corner placement (the reference insets its own box
    // 8 px), inside the unchanged icon-button target, filled with a translucent
    // ink scrim instead of the reference's surface.

    testWidgets('the paint is the reference box inside the unchanged target', (
      tester,
    ) async {
      await pumpLibrary(tester);
      final trigger = find.byTooltip('Book actions').first;
      final target = tester.getRect(trigger);
      expect(
        target.size,
        const Size(40, 40),
        reason: 'the shared icon-button target is unchanged',
      );

      final surface = triggerSurface(tester, trigger);
      expect(
        triggerScrim(trigger),
        findsOneWidget,
        reason: 'exactly one painted scrim in the trigger',
      );
      expect(
        surface.size,
        const Size(29, 23),
        reason: "the reference's 13 px glyph in its [5, 8] padding",
      );
      expect(
        target.contains(surface.topLeft) &&
            target.contains(surface.bottomRight - const Offset(0.1, 0.1)),
        isTrue,
        reason: 'the paint sits inside the target, not the other way round',
      );

      // The paint sits at the target's top-right, and the target is where 3B
      // places the control: flush with the cover's top-right corner. The
      // reference insets its own box 8 px inside that corner; the owner asked
      // for weight, not placement, so this refinement keeps the retained
      // position and pins it here rather than moving the control.
      final cover = tester.getRect(cardCover('The Quiet Cartographer'));
      expect(
        (surface.topRight - target.topRight).distance,
        lessThan(0.6),
        reason: 'the paint is the target\'s top-right corner',
      );
      expect(
        (target.topRight - cover.topRight).distance,
        lessThan(0.6),
        reason: 'the retained 3B placement, flush with the cover corner',
      );

      final glyph = find.descendant(of: trigger, matching: find.byType(Icon));
      expect(tester.getSize(glyph.first), const Size(13, 13));
      expect(
        tester.widget<Icon>(glyph.first).color,
        ShosaiTokens.appTextOnAccent,
        reason: 'the light glyph the refinement paints on the scrim',
      );
    });

    testWidgets('no opaque surface covers the cover behind the trigger', (
      tester,
    ) async {
      // Book 5 has no cover, so what the trigger paints over is the generated
      // cover's ground and the composite can be checked exactly.
      await pumpLibrary(
        tester,
        books: harnessLibraryBooks(),
        covers: harnessCovers(count: 4),
      );
      final trigger = cardTrigger('A Book With No Cover At All');
      final target = tester.getRect(trigger);
      final surface = triggerSurface(tester, trigger);
      final cover = tester.getRect(cardCover('A Book With No Cover At All'));
      // The generated cover just left of the target, above its title: the
      // surface the trigger covers. Sampled beside the trigger because the
      // cover's sheen shades it from spine to fore-edge.
      final background = await paintedColorAt(
        tester,
        Offset(target.left - 3, surface.center.dy),
      );
      expect(
        cover.contains(Offset(target.left - 3, surface.center.dy)),
        isTrue,
      );
      expectPaintedColor(
        await paintedColorAt(tester, target.topLeft + const Offset(3, 6)),
        background,
        reason:
            "the reference's opaque SURFACE fill is gone: the cover paints "
            'through the target around the scrim',
      );
      expectPaintedColor(
        await paintedColorAt(tester, surface.centerLeft + const Offset(3, 0)),
        triggerScrimOver(background, active: false),
        reason: 'the resting scrim',
      );
      // The scrim's own left edge, sampled just outside it: the paint does not
      // extend past the measured box.
      expectPaintedColor(
        await paintedColorAt(
          tester,
          Offset(surface.left - 3, surface.center.dy),
        ),
        background,
        reason: 'the scrim does not bleed outside its box',
      );
    });

    testWidgets('hover and the open menu deepen the scrim, not the paint box', (
      tester,
    ) async {
      await pumpLibrary(
        tester,
        books: harnessLibraryBooks(),
        covers: harnessCovers(count: 4),
      );
      final trigger = cardTrigger('A Book With No Cover At All');
      final target = tester.getRect(trigger);
      final surface = triggerSurface(tester, trigger);
      final background = await paintedColorAt(
        tester,
        Offset(target.left - 3, surface.center.dy),
      );
      final scrim = surface.centerLeft + const Offset(3, 0);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: target.center);
      addTearDown(gesture.removePointer);
      await tester.pump();
      await gesture.moveTo(target.center);
      await tester.pump();
      expectPaintedColor(
        await paintedColorAt(tester, scrim),
        triggerScrimOver(background, active: true),
        reason: 'hover deepens the scrim',
      );
      expectPaintedColor(
        await paintedColorAt(tester, target.topLeft + const Offset(3, 6)),
        background,
        reason: 'hover does not grow the paint into the rest of the target',
      );
      expect(
        triggerSurface(tester, trigger).size,
        const Size(29, 23),
        reason: 'hover does not grow the measured paint box',
      );
      await gesture.moveTo(const Offset(4, 4));
      await tester.pump();
      expectPaintedColor(
        await paintedColorAt(tester, scrim),
        triggerScrimOver(background, active: false),
        reason: 'the resting scrim returns',
      );

      // The open menu keeps the trigger marked, with no hover in play: the tap
      // is a touch pointer and the mouse is parked in the corner.
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(find.text('Remove and delete copy'), findsOneWidget);
      expectPaintedColor(
        await paintedColorAt(tester, scrim),
        triggerScrimOver(background, active: true),
        reason: 'the open menu keeps the trigger marked',
      );
      expect(
        triggerSurface(tester, trigger).size,
        const Size(29, 23),
        reason: 'the open menu does not grow the measured paint box',
      );

      // Dismissing the menu returns the trigger to its resting weight.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Remove and delete copy'), findsNothing);
      expectPaintedColor(
        await paintedColorAt(tester, scrim),
        triggerScrimOver(background, active: false),
        reason: 'the resting scrim returns after the menu closes',
      );
    });

    testWidgets('the target takes a tap outside the painted box', (
      tester,
    ) async {
      final opened = <FlutterLibraryBook>[];
      await pumpLibrary(tester, onOpen: opened.add);
      final trigger = find.byTooltip('Book actions').at(2);
      final target = tester.getRect(trigger);
      await tester.tapAt(target.topLeft + const Offset(3, 3));
      await tester.pumpAndSettle();
      expect(
        find.text('Remove from library'),
        findsOneWidget,
        reason: 'the hit target, not the paint, owns the pointer',
      );
      expect(
        opened,
        isEmpty,
        reason: 'the tap went to the action, not to the card behind it',
      );
    });

    testWidgets('the trigger stays keyboard reachable with the shared ring', (
      tester,
    ) async {
      await pumpLibrary(tester);
      final trigger = find.byTooltip('Book actions').first;
      for (var step = 0; step < 40; step += 1) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (triggerFocusRing(tester, trigger) != null) break;
      }
      expect(
        triggerFocusRing(tester, trigger),
        isNotNull,
        reason: 'the trigger takes keyboard focus and paints the shared ring',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.text('Remove and delete copy'),
        findsOneWidget,
        reason: 'Enter opens the menu from the keyboard',
      );
      // Escape closes it and Space opens it again, still from the keyboard.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Remove and delete copy'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(
        find.text('Remove and delete copy'),
        findsOneWidget,
        reason: 'Space opens the menu from the keyboard',
      );
    });
  });

  group('list layout', () {
    for (final (name, size) in const [
      ('desktop', Size(1280, 800)),
      ('tablet', Size(1024, 768)),
      ('phone', Size(390, 844)),
    ]) {
      testWidgets('the $name library switches to rows and saves the choice', (
        tester,
      ) async {
        FlutterLibraryBook? opened;
        final bridge = await pumpLibrary(
          tester,
          size: size,
          onOpen: (book) => opened = book,
        );
        expect(find.byType(LibraryBookCard), findsWidgets);
        if (name == 'phone') {
          // Under the heading, the sort starts the line and the layout
          // control ends it.
          final heading = tester.getRect(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byType(LibraryCollection),
                    matching: find.text('All books'),
                  ),
                  matching: find.byType(Row),
                )
                .first,
          );
          final sort = tester.getRect(
            find.byType(ShellSegmentedControl<FlutterLibrarySort>),
          );
          final layout = tester.getRect(
            find.byType(ShellSegmentedControl<FlutterLibraryLayout>),
          );
          expect(sort.top, greaterThan(heading.bottom));
          expect(sort.left, heading.left);
          expect(layout.right, heading.right);
          expect(layout.center.dy, sort.center.dy);
        }
        await tester.tap(find.byTooltip('List'));
        await tester.pumpAndSettle();
        expect(find.byType(LibraryBookCard), findsNothing);
        expect(bridge.savedSettings?.libraryLayout, FlutterLibraryLayout.list);
        // The desktop list labels its columns; tablet and phone rows stack.
        expect(
          find.text('LAST READ'),
          name == 'desktop' ? findsOneWidget : findsNothing,
        );
        if (Platform.environment.containsKey(harnessArtifactDirVariable)) {
          await captureHarnessArtifact(tester, 'library-list-$name');
        }
        expect(tester.takeException(), isNull);

        // A row opens its book.
        final book = harnessLibraryBooks().last;
        final row = find.text(book.title).last;
        await tester.scrollUntilVisible(
          row,
          120,
          scrollable: find
              .descendant(
                of: find.byType(LibraryCollection),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(opened?.bookId, book.bookId);
      });
    }

    testWidgets('a wide row fits a scaled status and names its dates', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final books = [
        for (final book in harnessLibraryBooks())
          book.bookId == 1
              ? FlutterLibraryBook(
                  bookId: book.bookId,
                  title: book.title,
                  author: book.author,
                  format: book.format,
                  pathKey: book.pathKey,
                  managed: book.managed,
                  progress: .6,
                  dateAdded: book.dateAdded,
                  lastRead: book.lastRead,
                  unavailable: true,
                )
              : book,
      ];
      HarnessBridge bridge() => HarnessBridge(
        books: books,
        covers: harnessCovers(),
        settings: const FlutterReaderSettings(
          continuous: false,
          theme: 'light',
          epubFontSize: 18,
          epubLineSpacing: 1.6,
          pdfZoom: 0,
          libraryLayout: FlutterLibraryLayout.list,
        ),
      );
      // An unavailable book under way: its status takes the Progress cell
      // above the bar instead of overflowing it.
      await pumpLibrary(
        tester,
        size: const Size(1280, 800),
        textScale: 2,
        locale: const Locale('ja'),
        bridge: bridge(),
      );
      expect(find.text('最後に読んだ日'), findsOneWidget);
      // Japanese column labels are `ui-caption`, untracked, whatever the
      // ambient tracking.
      final label = tester.renderObject<RenderParagraph>(find.text('最後に読んだ日'));
      expect(label.text.style?.fontSize, 12);
      expect(label.text.style?.letterSpacing, 0);
      expect(tester.takeException(), isNull);

      // The column labels are not announced, so each date names its column,
      // and a missing date's dash is silent.
      await pumpLibrary(tester, bridge: bridge());
      // A row merges its texts into one label, a line each.
      Finder line(String pattern) =>
          find.bySemanticsLabel(RegExp('(^|\n)$pattern(\$|\n)'));
      expect(line('Last read Sep 19(, 2026)?'), findsOneWidget);
      expect(line('Added Sep 10(, 2026)?'), findsOneWidget);
      expect(line('—'), findsNothing);
      expect(find.text('—'), findsWidgets);
      semantics.dispose();
    });

    testWidgets('scaled phone controls keep their gap or wrap', (tester) async {
      // At 200% the sort's labels take their inherited tracking: measured
      // without it, the controls shared a 422 px line with a 4 px gap.
      for (final width in [380.0, 400.0, 422.0, 440.0]) {
        await pumpLibrary(tester, size: Size(width, 844), textScale: 2);
        final sort = tester.getRect(
          find.byType(ShellSegmentedControl<FlutterLibrarySort>),
        );
        final layout = tester.getRect(
          find.byType(ShellSegmentedControl<FlutterLibraryLayout>),
        );
        if (layout.center.dy == sort.center.dy) {
          expect(
            layout.left - sort.right,
            greaterThanOrEqualTo(8),
            reason: '$width',
          );
        } else {
          expect(layout.top, greaterThan(sort.bottom), reason: '$width');
        }
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('a saved list layout opens as rows', (tester) async {
      await pumpLibrary(
        tester,
        bridge: HarnessBridge(
          books: harnessLibraryBooks(),
          covers: harnessCovers(),
          settings: const FlutterReaderSettings(
            continuous: false,
            theme: 'light',
            epubFontSize: 18,
            epubLineSpacing: 1.6,
            pdfZoom: 0,
            libraryLayout: FlutterLibraryLayout.list,
          ),
        ),
      );
      expect(find.byType(LibraryBookCard), findsNothing);
      expect(find.text('LAST READ'), findsOneWidget);
    });
  });

  group('accessibility', () {
    testWidgets('the card is a button with the cover as its image', (
      tester,
    ) async {
      await pumpLibrary(tester);
      // The card is one button: its own title is inside the button's semantics
      // node, so the card is announced as a control rather than as loose text.
      // The card's button node is an ancestor of its title node.
      var isButton = false;
      SemanticsNode? node = tester.getSemantics(
        cardTitle('The Quiet Cartographer'),
      );
      while (node != null) {
        if (node.getSemanticsData().flagsCollection.isButton) {
          isButton = true;
          break;
        }
        node = node.parent;
      }
      expect(
        isButton,
        isTrue,
        reason: 'the title is inside the card button, not beside it',
      );
      expect(
        find.descendant(
          of: cardFor('The Quiet Cartographer'),
          matching: find.bySemanticsLabel('Cover of The Quiet Cartographer'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('no render defects at the reference configurations', (
      tester,
    ) async {
      for (final (size, textScale, locale) in <(Size, double, Locale)>[
        (const Size(1280, 800), 1, Locale('en')),
        (const Size(1280, 800), 1, Locale('ja')),
        (const Size(390, 844), 2, Locale('ja')),
        (const Size(390, 844), 2, Locale('en')),
        (const Size(900, 700), 2, Locale('ja')),
      ]) {
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpLibrary(
          tester,
          size: size,
          textScale: textScale,
          locale: locale,
        );
        final defects = await findRenderDefects(tester);
        expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);
        expect(
          tester.takeException(),
          isNull,
          reason: '$size at ${textScale}x ${locale.languageCode}',
        );
      }
    });
  });
}
