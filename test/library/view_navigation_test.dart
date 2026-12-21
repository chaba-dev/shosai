import 'dart:async';
import 'dart:ui' as ui;
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_flutter/app_theme.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/shell/view.dart';
import 'package:shosai_flutter/theme_tokens.dart';

import '../support/production_shell_harness.dart';
import '../support/bridge_pdf_engine.dart';
import '../support/bridge_records.dart';

/// Package 3A: the library's navigation composition (LB-03 … LB-10).
///
/// Every case renders the production shell with the deterministic harness
/// bridge, so the assertions are about the composition the application builds
/// rather than a lookalike wrapper. Behavior (activation, focus, selected
/// state) and geometry are checked here; the package's rendered states are
/// captured and inspected in `test/visual/library_navigation_test.dart`.

/// The desktop import path has no adapter above the native picker, so the
/// file-selector channel is the platform boundary these tests stub.
const _pickerChannel = MethodChannel('plugins.flutter.io/file_selector');

/// Records native picker requests and answers them with [paths].
class _PickerStub {
  _PickerStub(WidgetTester tester, this.paths) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _pickerChannel,
      (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'openFile' => paths,
          _ => null,
        };
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _pickerChannel,
        null,
      ),
    );
  }

  final List<String> paths;
  final List<String> calls = [];
}

/// A library bridge whose loads and imports can be held open, so a test can
/// observe the header while an operation is genuinely in flight.
class _ControlledBridge
    with BridgePdfEngine, BridgeRecords
    implements FlutterBridge {
  _ControlledBridge({List<FlutterLibraryBook>? books})
    : books = books ?? harnessLibraryBooks();

  final List<FlutterLibraryBook> books;
  Completer<FlutterLibraryPage>? pageCompleter;
  Completer<FlutterImportReport>? importCompleter;
  final List<BigInt> cancelled = [];
  final List<BigInt> importCancellations = [];
  int pageCalls = 0;
  int importCalls = 0;
  bool _disposed = false;
  BigInt _next = BigInt.one;

  @override
  bool get isDisposed => _disposed;

  @override
  void dispose() => _disposed = true;

  @override
  BigInt createCancellation() {
    final value = _next;
    _next += BigInt.one;
    return value;
  }

  @override
  bool cancel({required BigInt id}) {
    cancelled.add(id);
    return true;
  }

  @override
  bool releaseCancellation({required BigInt id}) => true;

  @override
  Future<FlutterLibraryPage> libraryPage({
    String? query,
    FlutterBookFormat? format,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) async {
    pageCalls += 1;
    final pending = pageCompleter;
    if (pending != null) return pending.future;
    return FlutterLibraryPage(books: books, hasMore: false);
  }

  @override
  Future<Uint8List?> libraryCover({
    required int bookId,
    required BigInt cancellationId,
  }) async => null;

  @override
  Future<FlutterReaderSettings> loadReaderSettings({
    required BigInt cancellationId,
  }) async => const FlutterReaderSettings(
    continuous: false,
    theme: 'light',
    epubFontSize: 18,
    epubLineSpacing: 1.6,
    pdfZoom: 0,
  );

  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) async {
    importCalls += 1;
    importCancellations.add(cancellationId);
    final pending = importCompleter;
    if (pending != null) return pending.future;
    return FlutterImportReport(
      imported: BigInt.zero,
      failed: BigInt.zero,
      cancelled: false,
      items: const [],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _waitUntil(bool Function() predicate) async {
  while (!predicate()) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUpAll(loadHarnessFonts);

  for (final locale in [const Locale('en'), const Locale('ja')]) {
    testWidgets(
      'discovery shows source and count without a false percentage (${locale.languageCode})',
      (tester) async {
        const HarnessView(size: Size(390, 844), textScale: 2).apply(tester);
        var cancelled = 0;
        Future<void> render(LibraryModel model) => tester.pumpWidget(
          productionShell(
            locale: locale,
            home: Scaffold(
              body: SingleChildScrollView(
                child: LibraryHeader(
                  compact: true,
                  model: model,
                  canCancelOperation: model.discoveryProgress != null,
                  onQueryChanged: (_) {},
                  onImportRequested: () {},
                  onImportCancelled: () {},
                  onOperationCancelled: () => cancelled++,
                ),
              ),
            ),
          ),
        );
        const model = LibraryModel(
          loading: true,
          discoveryProgress: LibraryDiscoveryProgress(
            source: 'Dropbox acceptance fixtures',
            sourceIndex: 2,
            sourceCount: 3,
            booksFound: 17,
          ),
        );
        await render(model);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.textContaining('Dropbox acceptance fixtures'),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            locale.languageCode == 'en'
                ? 'Source 2 of 3 · 17 books found'
                : '接続先 2/3 · 17冊を検出',
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          isNull,
        );
        final cancel = find.widgetWithText(
          ShadButton,
          locale.languageCode == 'en' ? 'Cancel' : 'キャンセル',
        );
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        expect(cancelled, 1);
        expect(tester.takeException(), isNull);
        await render(model.copyWith(loading: false, discoveryProgress: null));
        expect(
          find.textContaining('Dropbox acceptance fixtures'),
          findsNothing,
        );
        expect(cancel, findsNothing);
      },
    );
  }

  /// Renders the library and returns the bridge behind it.
  Future<HarnessBridge> pumpLibrary(
    WidgetTester tester,
    Size size, {
    double textScale = 1,
    List<FlutterLibraryBook>? books,
    Locale? locale,
    FlutterReaderSettings settings = const FlutterReaderSettings(
      continuous: false,
      theme: 'light',
      epubFontSize: 18,
      epubLineSpacing: 1.6,
      pdfZoom: 0,
    ),
  }) async {
    final bridge = HarnessBridge(
      books: books ?? harnessLibraryBooks(),
      covers: harnessCovers(),
      settings: settings,
    );
    final view = HarnessView(size: size, textScale: textScale);
    view.apply(tester);
    await renderHarnessState(
      tester,
      productionShell(
        locale: locale,
        home: ProductShell(
          bridgeFactory: () => bridge,
          readerBuilder: (_, _, _, _, _, _, _, _, _, _) => const SizedBox(),
        ),
      ),
      ready: () => harnessImagesReady(tester),
    );
    return bridge;
  }

  /// Renders the library over a bridge whose operations can be held open.
  Future<_ControlledBridge> pumpControlledLibrary(
    WidgetTester tester,
    Size size, {
    double textScale = 1,
    _ControlledBridge? bridge,
    bool settle = true,
    Locale? locale,
  }) async {
    final effective = bridge ?? _ControlledBridge();
    final view = HarnessView(size: size, textScale: textScale);
    view.apply(tester);
    await tester.pumpWidget(
      productionShell(
        locale: locale,
        home: ProductShell(
          bridgeFactory: () => effective,
          readerBuilder: (_, _, _, _, _, _, _, _, _, _) => const SizedBox(),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // The held operation keeps the activity bar animating, so settling is
      // not available; pump enough frames for the first layout instead.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
    return effective;
  }

  /// The library chrome above the collection: the header and the filter row.
  final navigationChrome = find.byWidgetPredicate(
    (widget) => widget is LibraryHeader || widget is LibraryFilterRow,
  );

  /// [label] inside the library header (the shell's places repeat some of its
  /// words).
  Finder headerText(String label) => find.descendant(
    of: find.byType(LibraryHeader),
    matching: find.text(label),
  );

  /// The chrome control labelled [label].
  ///
  /// Scoped to the chrome above the collection: a card is a button too, and its
  /// format label carries the same text as a filter entry.
  Finder navigationEntry(String label) => label == 'Settings' || label == '設定'
      ? find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is ShellSidebar || widget is ShellBottomNav,
          ),
          matching: find.text(label),
        )
      : find.descendant(
          of: navigationChrome,
          matching: find.widgetWithText(ShadButton, label),
        );

  /// The label paragraph inside the chrome control labelled [label].
  Finder navigationLabel(String label) =>
      find.descendant(of: navigationChrome, matching: find.text(label));

  ShadButton navigationButton(WidgetTester tester, String label) =>
      tester.widget<ShadButton>(navigationEntry(label));

  /// The phone header's icon action labelled [label]: "+" Add books, or its
  /// Cancel while an import runs.
  Finder headerAction(String label) => find.descendant(
    of: find.byType(LibraryHeader),
    matching: find.descendant(
      of: find.byTooltip(label),
      matching: find.byType(ShadIconButton),
    ),
  );

  ShadIconButton headerButton(WidgetTester tester, String label) =>
      tester.widget<ShadIconButton>(headerAction(label));

  /// The format entries in the order the reference lists them.
  const formatLabels = ['EPUB', 'PDF', 'CBZ', 'CBR'];

  /// The selected entry paints the accent-soft surface and the on-accent-soft
  /// text.
  void expectSelected(WidgetTester tester, String label) {
    final button = navigationButton(tester, label);
    expect(button.backgroundColor, ShosaiTokens.appAccentSoft);
    expect(button.foregroundColor, ShosaiTokens.colorLightOnAccentSoft);
  }

  void expectUnselected(WidgetTester tester, String label) {
    final button = navigationButton(tester, label);
    expect(button.backgroundColor, isNull);
    expect(button.foregroundColor, ShosaiTokens.appText);
  }

  /// True when [label]'s entry is the focused element.
  bool isFocused(WidgetTester tester, String label) =>
      tester
          .getSemantics(navigationLabel(label))
          .getSemanticsData()
          .flagsCollection
          .isFocused ==
      ui.Tristate.isTrue;

  /// Tabs forward until [label]'s entry owns focus.
  Future<void> tabTo(WidgetTester tester, String label) async {
    for (var step = 0; step < 60; step += 1) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      if (isFocused(tester, label)) return;
    }
    fail('focus never reached $label');
  }

  /// The focus ring a focused entry paints, or null when it paints none.
  ///
  /// The decorator keeps its outward-border painter mounted while unfocused and
  /// gives it a zero-width border, so the ring is only reported when it has a
  /// visible width and colour.
  ShadOutwardBorderPainter? focusRing(WidgetTester tester, String label) {
    final paints = find.descendant(
      of: navigationEntry(label),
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

  /// The painted color at [point] in the captured frame.
  ///
  /// The point is inside the entry's surface and clear of its label, which the
  /// navigation entry lays out at its leading edge.
  Future<Color> paintedColorAt(WidgetTester tester, Offset point) async {
    final rgba = await captureHarnessRgba(tester);
    final width =
        tester.view.physicalSize.width ~/ tester.view.devicePixelRatio;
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

  /// Hovers [finder] with a real mouse pointer and returns the painted color
  /// inside its surface, clear of the label.
  Future<Color> hoverPaintedSurface(WidgetTester tester, Finder finder) async {
    final rect = tester.getRect(finder);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: rect.center);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(rect.center);
    await tester.pump();
    return paintedColorAt(tester, Offset(rect.right - 6, rect.center.dy));
  }

  group('wide layout', () {
    testWidgets(
      'reader rail Settings waits for the reader and retains its book',
      (tester) async {
        final bridge = await pumpLibrary(tester, const Size(1280, 800));
        await tester.tap(find.byType(LibraryBookCard).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(ShellRail), findsOneWidget);
        await tester.tap(find.byTooltip('Settings'));
        for (
          var frame = 0;
          frame < 10 && find.text('Page theme').evaluate().isEmpty;
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('Page theme'), findsOneWidget);
        await tester.pumpAndSettle();
        expect(find.byType(ShellRail), findsNothing);
        await tester.tap(find.text('Library'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ShellSidebar),
            matching: find.text(bridge.books.first.title),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('the sidebar owns Settings and the row contains only filters', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(1280, 800));

      expect(find.byType(ShellSidebar), findsOneWidget);
      expect(find.byType(LibraryFilterRow), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);

      for (final label in ['All', ...formatLabels]) {
        expect(
          navigationEntry(label),
          findsOneWidget,
          reason: '$label is reachable from the filter row',
        );
      }
      expect(navigationEntry('Settings'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(LibraryFilterRow),
          matching: find.text('Settings'),
        ),
        findsNothing,
      );
      final header = tester.getRect(find.byType(LibraryHeader));
      final row = tester.getRect(find.byType(LibraryFilterRow));
      expect(row.top, greaterThanOrEqualTo(header.bottom));
      expect(
        row.left,
        tester.getRect(find.byType(ShellSidebar)).right,
        reason: 'the row starts where the sidebar ends',
      );
    });

    testWidgets('the stacked tablet header keeps the shelf margin', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(900, 700));

      // The capped search ends where the shelf does, under the title.
      final header = tester.getRect(find.byType(LibraryHeader));
      final search = tester.getRect(find.byType(ShadInput));
      expect(
        search.top,
        greaterThan(tester.getRect(headerText('Library')).bottom),
      );
      expect(search.right, closeTo(header.right - 32, 1));
      expect(tester.getRect(headerText('Library')).left, header.left + 32);
    });

    testWidgets('the wide header carries the title and search only', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(1280, 800));

      // The library is a screen of its own, titled in `ed-display`.
      final title = tester.renderObject<RenderParagraph>(headerText('Library'));
      expect(title.text.style?.fontSize, 40);
      expect(title.text.style?.fontFamily, shellEditorialFontFamily);
      expect(find.text('Your private reading room'), findsNothing);

      final search = tester.getRect(find.byType(ShadInput));
      expect(
        search.width,
        lessThanOrEqualTo(ShosaiTokens.layoutLibraryHeaderSearchMaxWidth),
        reason: 'the search stays capped at 380 px',
      );
      final header = tester.getRect(find.byType(LibraryHeader));
      expect(search.left, greaterThan(header.left + 100));
      // The title, the formats and the search keep the shelf's 48 px margin,
      // so the page reads as one column.
      expect(search.right, closeTo(header.right - 48, 1));
      expect(tester.getRect(headerText('Library')).left, header.left + 48);
      expect(
        tester
            .getRect(
              find.descendant(
                of: find.byType(LibraryFilterRow),
                matching: find.byType(Wrap),
              ),
            )
            .left,
        header.left + 48,
      );

      // Add books lives in the sidebar beside a shelf, and the library rescans
      // on its own, so the header repeats neither (2026-11-03).
      expect(
        find.descendant(
          of: find.byType(LibraryHeader),
          matching: find.text('Add books'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(ShellSidebar),
          matching: find.text('Add books'),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Refresh library'), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
    });

    testWidgets('the phone header is one row with filter and add icons', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(390, 844));

      final header = tester.getRect(find.byType(LibraryHeader));
      final title = tester.getRect(headerText('Library'));
      final filter = tester.getRect(find.byTooltip('Search title or author'));
      final add = tester.getRect(find.byTooltip('Add books'));
      expect(find.byType(ShadInput), findsNothing);
      for (final control in [filter, add]) {
        expect(control.center.dy, closeTo(title.center.dy, 6));
        expect(
          control.height,
          greaterThanOrEqualTo(ShosaiTokens.sizeTouchTarget),
        );
      }
      expect(add.left, greaterThan(filter.right - 1));
      expect(add.right, lessThanOrEqualTo(header.right));
      expect(header.height, lessThan(80), reason: 'one row, not four');

      // The filter icon turns the row into the filter field, and Cancel
      // clears the filter and brings the title back.
      await tester.tap(find.byTooltip('Search title or author'));
      await tester.pumpAndSettle();
      expect(find.byType(ShadInput), findsOneWidget);
      expect(headerText('Library'), findsNothing);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
        reason: 'the field opens ready to type',
      );
      await tester.enterText(find.byType(ShadInput), 'Book');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(
        find.descendant(
          of: find.byType(LibraryHeader),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ShadInput), findsNothing);
      expect(headerText('Library'), findsOneWidget);
    });

    testWidgets('the header action never overlaps the collection', (
      tester,
    ) async {
      // The 2B deferred defect: at 900x700 with 200% Japanese text the
      // floating add-books button covered the bottom-right card metadata.
      await pumpLibrary(tester, const Size(900, 700), textScale: 2);

      final header = tester.getRect(find.byType(LibraryHeader));
      final grid = tester.getRect(find.byType(LibraryCollection));
      expect(
        header.bottom,
        lessThanOrEqualTo(grid.top),
        reason: 'the header action cannot cover the collection',
      );
      expect(find.byType(FloatingActionButton), findsNothing);
    });
  });

  group('compact layout', () {
    testWidgets('the filter row carries formats and the bottom bar Settings', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(390, 780));

      expect(find.byType(LibraryFilterRow), findsOneWidget);
      expect(
        tester.getSize(navigationEntry('All')).height,
        greaterThanOrEqualTo(ShosaiTokens.sizeTouchTarget),
        reason: 'a phone entry is a touch target',
      );
      expect(find.byType(ShellSidebar), findsNothing);
      expect(find.byType(ShellBottomNav), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);

      for (final label in ['All', ...formatLabels]) {
        expect(
          navigationEntry(label),
          findsOneWidget,
          reason: '$label is directly accessible in the filter row',
        );
      }
      expect(navigationEntry('Settings'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(LibraryFilterRow),
          matching: find.text('Settings'),
        ),
        findsNothing,
      );
      // The collection's section title carries the same copy as the wide
      // sidebar entry, so the compact assertion is scoped to the chrome.
      expect(navigationEntry('All books'), findsNothing);
    });

    testWidgets('at large text the row stays on one line and scrolls to its '
        'last entry (RFD 29)', (tester) async {
      await pumpLibrary(tester, const Size(390, 844), textScale: 2);

      final all = tester.getRect(navigationEntry('All'));
      final last = tester.getRect(navigationEntry('CBR'));
      expect(last.center.dy, all.center.dy, reason: 'one line, not two');

      expect(
        last.right,
        greaterThan(390),
        reason: 'the last format starts past the screen edge',
      );
      await tester.drag(
        find.byKey(const ValueKey('library-filter-row')),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();
      final scrolled = tester.getRect(navigationEntry('CBR'));
      expect(scrolled.right, lessThanOrEqualTo(390 - 28));
      await tester.tap(navigationEntry('CBR'));
      await tester.pumpAndSettle();
      expectSelected(tester, 'CBR');
    });

    testWidgets('every entry activates without a drawer', (tester) async {
      final bridge = await pumpLibrary(tester, const Size(390, 780));

      await tester.tap(navigationEntry('Settings'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Page theme'), findsOneWidget);
      await tester.tap(find.text('Library'));
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(navigationEntry('PDF'));
      await tester.pumpAndSettle();
      expectSelected(tester, 'PDF');
      expect(
        find.text('Mixed Script Atlas: 東京・Wien・São Paulo'),
        findsOneWidget,
        reason: 'the PDF filter selects the PDF books',
      );
      expect(bridge.removeCalls, 0);
    });
  });

  group('breakpoint', () {
    for (final (width, layout) in const [
      (599.0, ShellLayout.phone),
      (600.0, ShellLayout.tablet),
      (1199.0, ShellLayout.tablet),
      (1200.0, ShellLayout.desktop),
    ]) {
      testWidgets('width $width lays the shell out for a $layout', (
        tester,
      ) async {
        await pumpLibrary(tester, Size(width, 700));

        final phone = layout == ShellLayout.phone;
        expect(
          find.byType(ShellBottomNav),
          phone ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(ShellSidebar),
          phone ? findsNothing : findsOneWidget,
        );
        if (!phone) {
          expect(
            tester.getSize(find.byType(ShellSidebar)).width,
            layout.sidebarWidth,
          );
        }
        expect(navigationEntry('All'), findsOneWidget);
        expect(navigationEntry('Settings'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('query persistence', () {
    testWidgets('crossing the breakpoint keeps the search and its filter', (
      tester,
    ) async {
      // The header's breakpoint is measured on the content beside the
      // 220 px tablet sidebar: 980 px leaves exactly 760.
      final bridge = await pumpLibrary(tester, const Size(980, 700));

      // The book the query excludes is established as present first, so its
      // absence after the query is filtering rather than a lazy grid that has
      // not built it.
      expect(find.text('海辺の図書館 — 失われた書架をめぐる長い旅路'), findsOneWidget);
      await tester.enterText(find.byType(ShadInput), 'Quiet');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('The Quiet Cartographer'), findsOneWidget);
      expect(find.text('海辺の図書館 — 失われた書架をめぐる長い旅路'), findsNothing);
      expect(bridge, isNotNull);

      // The layout switch recreates the input; the query it filters by has to
      // survive with it, or the field would look empty over a filtered list.
      tester.view.physicalSize = const Size(979, 700);
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'Quiet',
        reason: 'the recreated field shows the query it filters by',
      );
      expect(find.text('The Quiet Cartographer'), findsOneWidget);
      expect(find.text('海辺の図書館 — 失われた書架をめぐる長い旅路'), findsNothing);

      tester.view.physicalSize = const Size(980, 700);
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'Quiet',
      );
      expect(find.text('The Quiet Cartographer'), findsOneWidget);
      expect(find.text('海辺の図書館 — 失われた書架をめぐる長い旅路'), findsNothing);
    });
  });

  group('search width', () {
    for (final width in const [600.0, 759.0, 1280.0]) {
      testWidgets('the search stays capped at 380 px at $width', (
        tester,
      ) async {
        await pumpLibrary(tester, Size(width, 700));

        final search = tester.getSize(find.byType(ShadInput));
        expect(
          search.width,
          lessThanOrEqualTo(ShosaiTokens.layoutLibraryHeaderSearchMaxWidth),
          reason: 'the search is capped at the reference maximum',
        );
      });
    }
  });

  group('dark palette', () {
    testWidgets('the header and sidebar keep the mapped dark surfaces', (
      tester,
    ) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await pumpLibrary(tester, const Size(1280, 800));

      final dark = shosaiShadTheme(Brightness.dark);
      final scheme = dark.colorScheme;
      expect(
        ShadTheme.of(tester.element(find.byType(LibraryHeader))).brightness,
        Brightness.dark,
      );
      final headerRect = tester.getRect(find.byType(LibraryHeader));
      final headerSurface = await paintedColorAt(
        tester,
        Offset(headerRect.right - 8, headerRect.top + 8),
      );
      expect(
        headerSurface.toARGB32(),
        scheme.card.toARGB32(),
        reason: 'the header paints the mapped dark surface, not the light one',
      );
      final selected = navigationButton(tester, 'All');
      expect(selected.backgroundColor, scheme.selection);
      expect(selected.foregroundColor, scheme.accentForeground);
      expect(
        navigationButton(tester, 'EPUB').foregroundColor,
        scheme.foreground,
      );
      expect(selected.foregroundColor, isNot(selected.backgroundColor));
    });
  });

  group('primary action interaction', () {
    testWidgets('the light theme paints the reference hovered fill', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(390, 844));

      final hovered = await hoverPaintedSurface(
        tester,
        headerAction('Add books'),
      );
      expect(
        hovered.toARGB32(),
        ShosaiTokens.appAccentHovered.toARGB32(),
        reason: 'the light theme uses the pinned hovered fill',
      );
    });

    testWidgets('the dark theme keeps a legible hovered primary action', (
      tester,
    ) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await pumpLibrary(tester, const Size(390, 844));

      final hovered = await hoverPaintedSurface(
        tester,
        headerAction('Add books'),
      );
      expect(
        hovered.toARGB32(),
        isNot(ShosaiTokens.appAccentHovered.toARGB32()),
        reason:
            'the light hovered fill cannot carry the dark theme\'s dark '
            'primary label',
      );
      expect(
        hovered.toARGB32(),
        ShosaiTokens.appDarkPrimaryHovered.toARGB32(),
        reason: 'the dark theme uses the design system accent-hover',
      );
      expect(
        hovered.computeLuminance(),
        greaterThan(0.5),
        reason: 'the hovered dark action stays a light surface',
      );
    });

    testWidgets('the dark cancel action keeps a legible hovered surface', (
      tester,
    ) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final picker = _PickerStub(tester, const ['/books/new.epub']);
      final bridge = _ControlledBridge();
      bridge.importCompleter = Completer<FlutterImportReport>();
      await pumpControlledLibrary(tester, const Size(390, 844), bridge: bridge);

      await tester.tap(headerAction('Add books'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Choose files'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Import'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(picker.calls, ['openFile']);
      expect(headerAction('Cancel'), findsOneWidget);

      final hovered = await hoverPaintedSurface(tester, headerAction('Cancel'));
      expect(hovered.computeLuminance(), greaterThan(0.5));

      bridge.importCompleter!.complete(
        FlutterImportReport(
          imported: BigInt.zero,
          failed: BigInt.zero,
          cancelled: true,
          items: const [],
        ),
      );
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  group('selected state', () {
    testWidgets('exactly one filter is selected and it is visually distinct', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(1280, 800));

      expectSelected(tester, 'All');
      for (final label in formatLabels) {
        expectUnselected(tester, label);
      }

      final selectedSurface = await paintedColorAt(
        tester,
        tester.getRect(navigationEntry('All')).centerRight - const Offset(6, 0),
      );
      final unselectedSurface = await paintedColorAt(
        tester,
        tester.getRect(navigationEntry('EPUB')).centerRight -
            const Offset(6, 0),
      );
      expect(
        selectedSurface.toARGB32(),
        ShosaiTokens.appAccentSoft.toARGB32(),
        reason: 'the selected entry paints the accent-soft surface',
      );
      expect(
        unselectedSurface.toARGB32(),
        ShosaiTokens.appBackground.toARGB32(),
        reason: 'an unselected entry keeps the library ground',
      );
    });

    testWidgets('selecting another format moves the selection exclusively', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(1280, 800));

      await tester.tap(navigationEntry('PDF'));
      await tester.pumpAndSettle();

      expectSelected(tester, 'PDF');
      expectUnselected(tester, 'All');
      expectUnselected(tester, 'EPUB');
      expect(
        find.text(
          'Donaudampfschifffahrtsgesellschaftskapitaenskajuettenfenster',
        ),
        findsOneWidget,
        reason: 'the PDF filter selects the PDF book',
      );
    });
  });

  group('keyboard', () {
    testWidgets('entries are reachable in order and activate with Enter', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(1280, 800));

      // The entries are reached in the reference's order. The shell's sidebar
      // and the header come first in the traversal, so the order is asserted
      // over the sequence the traversal produces rather than over consecutive
      // Tabs.
      final order = ['All', ...formatLabels];
      final reached = <String>[];
      for (
        var step = 0;
        step < 40 && reached.length < order.length;
        step += 1
      ) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        for (final label in order) {
          if (!reached.contains(label) && isFocused(tester, label)) {
            reached.add(label);
            final ring = focusRing(tester, label);
            expect(
              ring,
              isNotNull,
              reason: '$label paints the shared focus ring while focused',
            );
            expect(ring!.border.top.color, ShosaiTokens.appAccent);
          }
        }
      }
      expect(
        reached,
        order,
        reason: 'every entry is reachable, in the reference order',
      );

      await tabTo(tester, 'PDF');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expectSelected(tester, 'PDF');
    });

    testWidgets('entries activate with Space', (tester) async {
      await pumpLibrary(tester, const Size(390, 780));

      await tabTo(tester, 'EPUB');
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();

      expectSelected(tester, 'EPUB');
    });

    testWidgets('focus leaves no ring on an entry it moved away from', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(1280, 800));

      await tabTo(tester, 'EPUB');
      expect(focusRing(tester, 'EPUB'), isNotNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(isFocused(tester, 'PDF'), isTrue);
      expect(
        focusRing(tester, 'EPUB'),
        isNull,
        reason: 'the entry that lost focus paints no ring',
      );
      expect(focusRing(tester, 'PDF'), isNotNull);
    });
  });

  group('large text', () {
    testWidgets('compact 200% text keeps every label inside its button', (
      tester,
    ) async {
      await pumpLibrary(tester, const Size(390, 780), textScale: 2);

      for (final label in ['All', ...formatLabels]) {
        final entry = navigationEntry(label);
        expect(entry, findsOneWidget);
        final button = tester.widget<ShadButton>(entry);
        expect(button.enabled, isTrue, reason: '$label stays enabled');
        expect(button.onPressed, isNotNull, reason: '$label stays activatable');

        final text = tester.renderObject<RenderParagraph>(
          navigationLabel(label),
        );
        expect(
          text.size.height,
          greaterThanOrEqualTo(text.textSize.height),
          reason: '$label keeps its line box inside the button',
        );
        expect(
          text.didExceedMaxLines,
          isFalse,
          reason:
              '$label is short enough to be fully visible at 200% text; an '
              'ellipsized label would mean the row hid part of it',
        );
        // The label's line box is exactly its line height, so a glyph may
        // paint into the button's padding; what must not happen is the button
        // cutting the label, which the detectors report and this containment
        // check pins.
        final ink = await tester.runAsync(() => measureHarnessInk(text));
        expect(ink, isNotNull);
        expect(ink!.unmeasured, isFalse);
        final visible = ink.visible;
        expect(visible, isNotNull);
        final origin = tester.getTopLeft(navigationLabel(label));
        final buttonRect = tester.getRect(entry);
        expect(
          buttonRect.contains(origin + visible!.center),
          isTrue,
          reason: '$label paints inside its button',
        );
        expect(
          buttonRect.contains(origin + visible.bottomLeft) &&
              buttonRect.contains(origin + visible.topRight),
          isTrue,
          reason: '$label is not cut by the button',
        );
      }

      // Settings stays reachable in the bottom navigation at large text,
      // independently of the format row's layout.
      final settings = tester.getRect(navigationEntry('Settings'));
      expect(
        tester.getRect(find.byType(ShellBottomNav)).contains(settings.center),
        isTrue,
      );

      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);

      await tester.tap(navigationEntry('Settings'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Page theme'), findsOneWidget);
    });

    testWidgets('a Japanese label keeps its ink inside the button', (
      tester,
    ) async {
      // A component-level check that stays useful now that the interface is
      // localized: a Japanese label arriving from the catalogs must keep its
      // ink inside the button at 200% text.
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 184,
                  child: LibraryNavigationButton(
                    label: '設定と書棚',
                    selected: true,
                    onPressed: () {},
                    fillWidth: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final text = tester.renderObject<RenderParagraph>(find.text('設定と書棚'));
      expect(
        shosaiInterfaceFontForText('設定と書棚'),
        shosaiJapaneseInterfaceFontFamily,
        reason: 'the label selects the bundled face that covers it',
      );
      expect(text.text.style?.fontFamily, shosaiJapaneseInterfaceFontFamily);
      expect(
        text.size.height,
        greaterThanOrEqualTo(text.textSize.height),
        reason: 'the label keeps its whole line box',
      );
      final ink = await tester.runAsync(() => measureHarnessInk(text));
      expect(ink, isNotNull);
      expect(ink!.unmeasured, isFalse);
      expect(
        classifyInkOverhang(
          visibleInk: ink.visible,
          bodyInk: ink.body,
          region: Offset.zero & text.size,
        ),
        isNot(InkOverhangKind.material),
        reason:
            'no glyph body may leave the label box: a fallback run positioned '
            'against the primary font metrics cuts the glyphs',
      );
      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);
    });
  });

  group('operation cancellation', () {
    testWidgets('the header cancels an import that is in flight', (
      tester,
    ) async {
      final picker = _PickerStub(tester, const ['/books/new.epub']);
      final bridge = _ControlledBridge();
      bridge.importCompleter = Completer<FlutterImportReport>();
      await pumpControlledLibrary(tester, const Size(390, 844), bridge: bridge);

      await tester.tap(headerAction('Add books'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Choose files'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Import'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The import is in flight with no dialog covering the header, and the
      // add-books action is the cancel action for it.
      expect(picker.calls, ['openFile']);
      expect(bridge.importCalls, 1);
      expect(headerAction('Cancel'), findsOneWidget);
      expect(headerAction('Add books'), findsNothing);
      expect(
        find.byTooltip('Cancel operation'),
        findsNothing,
        reason: 'the import owns the header cancel action',
      );

      await tester.tap(headerAction('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        bridge.cancelled,
        contains(bridge.importCancellations.single),
        reason: 'the header action cancels the import cancellation token',
      );

      bridge.importCompleter!.complete(
        FlutterImportReport(
          imported: BigInt.zero,
          failed: BigInt.zero,
          cancelled: true,
          items: const [],
        ),
      );
      await tester.pumpAndSettle();
      expect(headerAction('Add books'), findsOneWidget);
      expect(headerAction('Cancel'), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a Japanese interface labels the import cancel action', (
      tester,
    ) async {
      final picker = _PickerStub(tester, const ['/books/new.epub']);
      final bridge = _ControlledBridge();
      bridge.importCompleter = Completer<FlutterImportReport>();
      await pumpControlledLibrary(
        tester,
        const Size(390, 844),
        bridge: bridge,
        locale: const Locale('ja'),
      );

      await tester.tap(headerAction('本を追加'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('ファイルを選択'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('追加'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The import owns the header action, and that action carries the
      // catalog's Japanese label rather than the English one.
      expect(picker.calls, ['openFile']);
      expect(headerAction('キャンセル'), findsOneWidget);
      expect(headerAction('Cancel'), findsNothing);
      expect(headerAction('本を追加'), findsNothing);

      await tester.tap(headerAction('キャンセル'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        bridge.cancelled,
        contains(bridge.importCancellations.single),
        reason: 'the Japanese action cancels the import token',
      );

      bridge.importCompleter!.complete(
        FlutterImportReport(
          imported: BigInt.zero,
          failed: BigInt.zero,
          cancelled: true,
          items: const [],
        ),
      );
      await tester.pumpAndSettle();
      expect(headerAction('本を追加'), findsOneWidget);
      expect(headerAction('キャンセル'), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a wide load cancel sits before the search', (tester) async {
      final bridge = _ControlledBridge();
      bridge.pageCompleter = Completer<FlutterLibraryPage>();
      await pumpControlledLibrary(
        tester,
        const Size(1280, 800),
        bridge: bridge,
        settle: false,
      );

      // The search keeps the shelf's trailing edge during the operation.
      final header = tester.getRect(find.byType(LibraryHeader));
      final search = tester.getRect(find.byType(ShadInput));
      final cancel = tester.getRect(find.byTooltip('Cancel operation'));
      expect(search.right, closeTo(header.right - 48, 1));
      expect(cancel.right, lessThanOrEqualTo(search.left));

      bridge.pageCompleter!.complete(
        FlutterLibraryPage(books: bridge.books, hasMore: false),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('a load keeps its own cancel action', (tester) async {
      final bridge = _ControlledBridge();
      bridge.pageCompleter = Completer<FlutterLibraryPage>();
      await pumpControlledLibrary(
        tester,
        const Size(390, 844),
        bridge: bridge,
        settle: false,
      );

      // The initial load is in flight: the add-books action is disabled and
      // the retained cancel action is present.
      expect(find.byTooltip('Cancel operation'), findsOneWidget);
      expect(headerButton(tester, 'Add books').enabled, isFalse);
      expect(headerButton(tester, 'Add books').onPressed, isNull);
      await tester.tap(headerAction('Add books'));
      await tester.pump();
      expect(
        bridge.importCalls,
        0,
        reason: 'a disabled add-books action starts no import',
      );

      await tester.tap(find.byTooltip('Cancel operation'));
      await tester.pump();
      expect(bridge.cancelled, isNotEmpty);

      bridge.pageCompleter!.complete(
        FlutterLibraryPage(books: bridge.books, hasMore: false),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel operation'), findsNothing);
      expect(headerButton(tester, 'Add books').enabled, isTrue);
      expect(headerButton(tester, 'Add books').onPressed, isNotNull);
    });
  });

  group('import state', () {
    test('the flag follows the import effect and survives a load', () async {
      final bridge = _ControlledBridge();
      bridge.importCompleter = Completer<FlutterImportReport>();
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => true,
        pickImport: () async => const LibraryImportSelection(
          paths: ['/books/new.epub'],
          managed: true,
        ),
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      final notifications = <({bool busy, bool importing})>[];
      controller.addListener(
        () => notifications.add((
          busy: controller.model.busy,
          importing: controller.model.importing,
        )),
      );

      controller.dispatch(const LibraryStarted());
      await _waitUntil(() => controller.model.loaded);
      notifications.clear();

      controller.dispatch(const LibraryImportRequested());
      await _waitUntil(() => bridge.importCalls == 1);

      // The notification that starts the import already carries the flag, so a
      // listener never observes a busy import that is not the import state.
      expect(notifications.first, (busy: true, importing: true));
      expect(controller.model.importing, isTrue);

      // A load that starts while the import is in flight leaves it alone.
      controller.dispatch(const LibraryQueryChanged('quiet'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await _waitUntil(() => bridge.pageCalls >= 2);
      expect(controller.model.importing, isTrue);

      // Terminal completion clears it and the library is idle again.
      bridge.importCompleter!.complete(
        FlutterImportReport(
          imported: BigInt.zero,
          failed: BigInt.zero,
          cancelled: false,
          items: const [],
        ),
      );
      await _waitUntil(() => !controller.model.importing);
      expect(controller.model.busy, isFalse);

      controller.dispose();
      await _waitUntil(() => bridge.isDisposed);
    });
  });

  group('short windows', () {
    testWidgets('a short window keeps Settings reachable', (tester) async {
      await pumpLibrary(tester, const Size(900, 400), textScale: 2);

      expect(navigationEntry('Settings'), findsOneWidget);
      final defects = await findRenderDefects(tester);
      expectOnlyKnownDefects(defects, const <KnownRenderDefect>[]);

      await tester.tap(navigationEntry('Settings'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Page theme'), findsOneWidget);
    });
  });

  group('interface localization', () {
    for (final initial in [null, FlutterPdfFit.columns]) {
      testWidgets(
        'Japanese Settings PDF fit replaces $initial with an explicit choice',
        (tester) async {
          final bridge = await pumpLibrary(
            tester,
            const Size(1280, 1000),
            locale: const Locale('ja'),
            settings: harnessReaderSettings.copyWith(pdfFit: initial),
          );
          await tester.tap(navigationEntry('設定'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('settings-index-pdfComics')),
          );
          await tester.pumpAndSettle();
          expect(find.text('PDF のズーム'), findsOneWidget);
          final select = find.byWidgetPredicate(
            (widget) => widget is ShadSelect,
          );
          await tester.ensureVisible(select);
          expect(
            find.descendant(
              of: select,
              matching: find.text(initial == null ? '自動' : '段組み'),
            ),
            findsOneWidget,
          );
          await captureHarnessArtifact(
            tester,
            'fit-settings-${initial?.name ?? 'automatic'}',
          );
          await tester.tap(select);
          await tester.pumpAndSettle();
          await tester.tap(find.text('ページに合わせる').last);
          await tester.pumpAndSettle();
          expect(bridge.savedSettings?.pdfFit, FlutterPdfFit.fitPage);
          await captureHarnessArtifact(tester, 'fit-settings-page');

          await tester.tap(select);
          await tester.pumpAndSettle();
          await tester.tap(find.text('幅に合わせる').last);
          await tester.pumpAndSettle();
          expect(bridge.savedSettings?.pdfFit, FlutterPdfFit.fitWidth);
          await captureHarnessArtifact(tester, 'fit-settings-width');

          await tester.tap(select);
          await tester.pumpAndSettle();
          await tester.tap(find.text('100%').last);
          await tester.pumpAndSettle();
          expect(bridge.savedSettings?.pdfFit, isNull);
          expect(bridge.savedSettings?.pdfZoom, 1);
          await captureHarnessArtifact(tester, 'fit-settings-manual');

          await tester.tap(select);
          await tester.pumpAndSettle();
          await tester.tap(find.text('自動').last);
          await tester.pumpAndSettle();
          expect(bridge.savedSettings?.pdfFit, isNull);
          expect(bridge.savedSettings?.pdfZoom, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }

    for (final (locale, settings, paper, sepia, night) in const [
      ('en', 'Settings', 'Paper', 'Sepia', 'Night'),
      ('ja', '設定', '紙', 'セピア', '夜'),
    ]) {
      testWidgets(
        'Settings uses reader theme names and saves choices ($locale)',
        (tester) async {
          final bridge = await pumpLibrary(
            tester,
            const Size(1280, 800),
            locale: Locale(locale),
          );
          await tester.tap(navigationEntry(settings));
          await tester.pumpAndSettle();
          expect(find.text(paper), findsOneWidget);
          expect(find.text('Light'), findsNothing);
          expect(find.text('Dark'), findsNothing);
          for (final value in ['sepia', 'dark', 'light']) {
            await tester.tap(find.byKey(ValueKey('settings-theme-$value')));
            await tester.pumpAndSettle();
            expect(bridge.savedSettings?.theme, value);
          }
          expect(find.text(sepia), findsOneWidget);
          expect(find.text(night), findsOneWidget);
          if (locale == 'ja') {
            expect(find.text('連続スクロール'), findsOneWidget);
            expect(
              find.text('横書きの本とPDFの段組みをスクロールします。縦書きの本はページ単位で表示します。'),
              findsOneWidget,
            );
            expect(find.text('文字サイズ'), findsOneWidget);
            expect(find.text('行間'), findsOneWidget);
          }
          await captureHarnessArtifact(tester, 'localized-settings-$locale');
          await tester.tap(
            find.byKey(const ValueKey('settings-index-pdfComics')),
          );
          await tester.pumpAndSettle();
          if (locale == 'ja') {
            expect(find.text('PDF のズーム'), findsOneWidget);
            expect(find.text('自動'), findsOneWidget);
          }
        },
      );
    }

    testWidgets('Settings saves each reading default it shows', (tester) async {
      final bridge = await pumpLibrary(
        tester,
        const Size(1280, 1000),
        settings: harnessReaderSettings,
      );
      await tester.tap(navigationEntry('Settings'));
      await tester.pumpAndSettle();
      // 18 pt is 100 %; a step is a tenth of it, as in Aa.
      expect(find.text('100%'), findsOneWidget);
      await tester.tap(find.text('Slide'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.pageTurn, FlutterPageTurn.slide);
      await tester.tap(find.text('Flip'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.pageTurn, FlutterPageTurn.flip);
      await tester.tap(find.byKey(const ValueKey('settings-font-increase')));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.epubFontSize, 19.8);
      expect(find.text('110%'), findsOneWidget);
      // 1.5 sits between Aa's steps: it moves to the next step up, 1.6.
      await tester.tap(
        find.byKey(const ValueKey('settings-line-spacing-increase')),
      );
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.epubLineSpacing, 1.6);
      await tester.tap(find.text('One'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.twoPages, isFalse);
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.progress, FlutterReaderProgress.off);
      await tester.tap(find.text('None'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.pageTurn, FlutterPageTurn.none);
      await tester.tap(find.text('Continuous reading'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.continuous, isTrue);

      await tester.tap(find.byKey(const ValueKey('settings-index-pdfComics')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Right to left'));
      await tester.pumpAndSettle();
      expect(bridge.savedSettings?.comicsRightToLeft, isTrue);
      expect(
        bridge.savedSettings?.epubFontSize,
        19.8,
        reason: 'one change keeps the others',
      );
      expect(tester.takeException(), isNull);
    });

    for (final (layout, size) in const [
      ('phone', Size(390, 844)),
      ('tablet', Size(834, 1112)),
      ('desktop', Size(1280, 900)),
    ]) {
      testWidgets(
        'Settings on a $layout is one page${layout == 'desktop' ? ' with an index' : ''}',
        (tester) async {
          await pumpLibrary(tester, size);
          await tester.tap(navigationEntry('Settings'));
          await tester.pumpAndSettle();
          final index = find.byKey(const ValueKey('settings-index-pdfComics'));
          // Every section is on the page, one after the other.
          expect(find.text('Page theme'), findsOneWidget);
          if (layout == 'desktop') {
            expect(index, findsOneWidget);
            await tester.tap(index);
            await tester.pumpAndSettle();
            expect(find.text('Comics read'), findsOneWidget);
            expect(tester.getSemantics(index), isSemantics(isSelected: true));
          } else {
            expect(index, findsNothing);
            await tester.scrollUntilVisible(
              find.text('Comics read'),
              200,
              scrollable: find
                  .descendant(
                    of: find.byKey(const ValueKey('settings-page')),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            expect(find.text('Comics read'), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('the Settings index follows the latest choice', (tester) async {
      await pumpLibrary(tester, const Size(1280, 600));
      await tester.tap(navigationEntry('Settings'));
      await tester.pumpAndSettle();
      Finder entry(String name) => find.byKey(ValueKey('settings-index-$name'));
      // A second choice made mid-scroll stays marked through its own scroll.
      await tester.tap(entry('pdfComics'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(entry('content'));
      for (var ms = 0; ms < 300; ms += 30) {
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          tester.getSemantics(entry('content')),
          isSemantics(isSelected: true),
        );
      }
      await tester.pumpAndSettle();
      final scroll = find
          .descendant(
            of: find.byKey(const ValueKey('settings-page')),
            matching: find.byType(Scrollable),
          )
          .first;

      // The reader's wheel interrupts a jump: the mark follows the page.
      tester.state<ScrollableState>(scroll).position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tap(entry('content'));
      await tester.pump(const Duration(milliseconds: 16));
      final wheel = TestPointer(9, PointerDeviceKind.mouse);
      final page = tester.getTopLeft(
        find.byKey(const ValueKey('settings-page')),
      );
      await tester.sendEventToBinding(
        wheel.hover(page + const Offset(40, 300)),
      );
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 20)));
      await tester.pumpAndSettle();
      final resting = tester.state<ScrollableState>(scroll).position;
      expect(resting.pixels, lessThan(resting.maxScrollExtent - 1));
      expect(
        tester.getSemantics(entry('content')),
        isNot(isSemantics(isSelected: true)),
      );

      // Reduced motion jumps at once.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.tap(entry('reading'));
      await tester.pump();
      final jumped = tester.state<ScrollableState>(scroll).position.pixels;
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(scroll).position.pixels, jumped);

      // A taller window moves headings without a scroll; the mark follows.
      await tester.tap(entry('content'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1280, 2400);
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1280, 600);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    for (final (layout, size) in const [
      ('desktop', Size(1280, 900)),
      ('phone', Size(390, 844)),
    ]) {
      testWidgets('Show 18+ free books asks first on a $layout', (
        tester,
      ) async {
        final bridge = await pumpLibrary(tester, size);
        await tester.tap(navigationEntry('Settings'));
        await tester.pumpAndSettle();
        if (layout == 'phone') {
          await tester.scrollUntilVisible(
            find.text('Hide 18+ books in my library'),
            200,
          );
        } else {
          await tester.tap(
            find.byKey(const ValueKey('settings-index-content')),
          );
          await tester.pumpAndSettle();
        }
        await captureHarnessArtifact(tester, 'adult-settings-$layout');
        await tester.tap(find.text('Show 18+ free books'));
        await tester.pumpAndSettle();
        expect(find.text('Are you 18 or older?'), findsOneWidget);
        await captureHarnessArtifact(tester, 'adult-confirm-$layout');
        await tester.tap(find.text('I’m 18 or older'));
        await tester.pumpAndSettle();
        expect(bridge.savedSettings?.showAdultBooks, isTrue);
        await captureHarnessArtifact(tester, 'adult-settings-on-$layout');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
      'Japanese managed-copy confirmation names the book and cancellation is neutral',
      (tester) async {
        final bridge = await pumpLibrary(
          tester,
          const Size(1280, 800),
          locale: const Locale('ja'),
        );
        await tester.tap(find.byTooltip('本の操作').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('コピーも削除'));
        // Removal stays busy until the confirmation resolves.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('アプリ内のコピーも削除しますか？'), findsOneWidget);
        expect(
          find.text('「The Quiet Cartographer」をライブラリから削除し、アプリ内に保存したファイルも削除します。'),
          findsOneWidget,
        );
        expect(find.text('本とコピーを削除'), findsOneWidget);
        await captureHarnessArtifact(tester, 'localized-removal-ja');
        await tester.tap(find.text('キャンセル'));
        await tester.pumpAndSettle();
        expect(bridge.removeCalls, 0);
        expect(find.text('アプリ内のコピーも削除しますか？'), findsNothing);
      },
    );

    testWidgets(
      'a Japanese interface translates the navigation, its semantics and its tooltips',
      (tester) async {
        await pumpLibrary(
          tester,
          const Size(1280, 800),
          locale: const Locale('ja'),
        );

        // Header, filters, actions and the search placeholder come from the
        // generated catalogs.
        expect(headerText('ライブラリ'), findsOneWidget);
        expect(find.text('タイトル・著者を検索...'), findsOneWidget);
        expect(navigationEntry('すべて'), findsOneWidget);
        expect(navigationEntry('設定'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ShellSidebar),
            matching: find.text('本を追加'),
          ),
          findsOneWidget,
        );
        // Format entries stay Latin in both locales, as in the reference.
        for (final label in const ['EPUB', 'PDF']) {
          expect(navigationEntry(label), findsOneWidget);
        }
        // The English chrome is gone rather than merely accompanied.
        for (final label in const [
          'Library',
          'Your private reading room',
          'All books',
          'Settings',
          'Add books',
        ]) {
          expect(
            find.text(label),
            findsNothing,
            reason: '$label is not shown in a Japanese interface',
          );
        }
        // Controls announce themselves in the selected language.
        expect(
          find.descendant(
            of: find.byType(ShellSidebar),
            matching: find.bySemanticsLabel('本を追加'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: navigationChrome,
            matching: find.bySemanticsLabel('すべて'),
          ),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('設定'), findsOneWidget);
      },
    );

    testWidgets('a Japanese interface translates the load cancel action', (
      tester,
    ) async {
      final bridge = _ControlledBridge();
      bridge.pageCompleter = Completer<FlutterLibraryPage>();
      await pumpControlledLibrary(
        tester,
        const Size(1280, 800),
        bridge: bridge,
        settle: false,
        locale: const Locale('ja'),
      );

      expect(find.byTooltip('操作をキャンセル'), findsOneWidget);
      expect(find.byTooltip('Cancel operation'), findsNothing);

      bridge.pageCompleter!.complete(
        FlutterLibraryPage(books: bridge.books, hasMore: false),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('操作をキャンセル'), findsNothing);
    });

    testWidgets('an unsupported system locale falls back to English', (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = const [Locale('fr')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);

      await pumpLibrary(tester, const Size(1280, 800));

      expect(headerText('Library'), findsOneWidget);
      expect(navigationEntry('Settings'), findsOneWidget);
      expect(find.text('ライブラリ'), findsNothing);
    });

    testWidgets('a supported system locale is used when none is injected', (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = const [Locale('ja')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);

      await pumpLibrary(tester, const Size(1280, 800));

      expect(headerText('ライブラリ'), findsOneWidget);
      expect(navigationEntry('設定'), findsOneWidget);
    });

    testWidgets('switching the interface language keeps the library state', (
      tester,
    ) async {
      // The query and the selected format live in the controller, so a language
      // change must not reset either of them.
      final locale = ValueNotifier<Locale?>(const Locale('en'));
      addTearDown(locale.dispose);
      final bridge = HarnessBridge(
        books: harnessLibraryBooks(),
        covers: harnessCovers(),
      );
      const view = HarnessView(size: Size(1280, 800));
      view.apply(tester);
      await renderHarnessState(
        tester,
        ValueListenableBuilder<Locale?>(
          valueListenable: locale,
          builder: (context, value, _) => productionShell(
            locale: value,
            home: ProductShell(
              bridgeFactory: () => bridge,
              readerBuilder: (_, _, _, _, _, _, _, _, _, _) => const SizedBox(),
            ),
          ),
        ),
        ready: () => harnessImagesReady(tester),
      );

      await tester.enterText(find.byType(ShadInput), 'Donaudampf');
      await tester.pumpAndSettle();
      await tester.tap(navigationEntry('PDF'));
      await tester.pumpAndSettle();
      expect(headerText('Library'), findsOneWidget);
      expect(
        find.text(
          'Donaudampfschifffahrtsgesellschaftskapitaenskajuettenfenster',
        ),
        findsOneWidget,
      );
      expect(
        find.text('A Book With No Cover At All'),
        findsNothing,
        reason: 'the query excludes the second PDF',
      );
      expect(find.text('The Quiet Cartographer'), findsNothing);

      locale.value = const Locale('ja');
      await tester.pumpAndSettle();

      // The interface changed, and the query and the filter survived it.
      expect(headerText('ライブラリ'), findsOneWidget);
      expect(find.text('Library'), findsNothing);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'Donaudampf',
        reason: 'the search field still carries the query',
      );
      expect(
        find.text(
          'Donaudampfschifffahrtsgesellschaftskapitaenskajuettenfenster',
        ),
        findsOneWidget,
        reason: 'the query still filters after the language change',
      );
      expect(
        find.text('A Book With No Cover At All'),
        findsNothing,
        reason: 'the query still excludes the second PDF after the change',
      );
      expect(
        find.text('The Quiet Cartographer'),
        findsNothing,
        reason: 'the PDF filter still applies after the language change',
      );
      expect(
        tester.widget<ShadButton>(navigationEntry('PDF')).backgroundColor,
        ShosaiTokens.appAccentSoft,
        reason: 'the selected format survives the language change',
      );
      expect(
        tester.widget<ShadButton>(navigationEntry('すべて')).backgroundColor,
        isNull,
        reason: 'the selection stays exclusive after the change',
      );
    });
  });
}
