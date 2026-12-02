import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_flutter/main.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/reader/controller.dart'
    show
        PageDecoder,
        ReaderDisplayChange,
        ReaderDisplaySink,
        ReaderDocumentPickerAdapter,
        ReaderNoteDeleted,
        ReaderNoteEditStarted,
        ReaderPickedDocument;
import 'package:shosai_flutter/reader/epub/content.dart' show ReaderEpubPage;
import 'package:shosai_flutter/reader/epub/pages.dart' show TextPageSlice;
import 'package:shosai_flutter/reader/view.dart'
    show PagePainter, ReaderEpubPageContentPainter, SurfaceTransform;
import 'package:shosai_flutter/theme_tokens.dart';

import '../support/bridge_pdf_engine.dart';
import '../support/production_shell_harness.dart';

/// Package 4B reader chrome: header, tab strip, progress/status, edge
/// navigation and the panel host (rows RD-01…RD-06, RD-13, RD-14, RD-16, RD-17).
///
/// Interaction contracts are driven through the rendered surface; the tab list
/// and progress ordinals are fixture-injected presentation data because the
/// bridge has no session, tab or pagination API (contract §2.2). Real tab
/// lifecycle is 5F and real page ranges are 5G.
/// Annotation updates wait for [gate].
class _GatedUpdateBridge extends _ChromeBridge {
  _GatedUpdateBridge(this.gate) : super(books: harnessLibraryBooks());

  final Future<void> gate;
  final List<String> updatedIds = [];

  @override
  Future<bool> updateAnnotation({
    required FlutterDocumentHandle document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  }) async {
    updatedIds.add(id);
    await gate;
    return true;
  }
}

class _ChromeBridge extends HarnessBridge {
  _ChromeBridge({
    super.books,
    super.unitCount,
    this.title,
    this.failOpen = false,
    this.hangOpen = false,
    this.rightToLeft = false,
  });

  final String? title;
  final bool failOpen;
  final bool hangOpen;
  bool rightToLeft;

  @override
  bool get pdfEngineRightToLeft => rightToLeft;

  @override
  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  }) async {
    if (hangOpen) return Completer<FlutterDocumentSummary>().future;
    if (failOpen) {
      throw const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.notFound,
        message: 'Failed to open EPUB: the file could not be found.',
      );
    }
    final summary = await super.openDocument(
      request: request,
      cancellationId: cancellationId,
    );
    final override = title;
    return override == null
        ? summary
        : FlutterDocumentSummary(
            handle: summary.handle,
            bookId: summary.bookId,
            format: summary.format,
            title: override,
            logicalUnitCount: summary.logicalUnitCount,
          );
  }

  /// Annotations the strip renders (fixture-backed; annotation persistence is
  /// live in production).
  List<FlutterAnnotation> annotations = const [];

  /// Search completions the test controls, so cancellation can be driven with a
  /// real in-flight search.
  final List<Completer<List<FlutterSearchMatch>>> searchCompletions = [];

  /// When set, that page's renders fail with a bridge error, so a layout
  /// failure can be driven through the rendered chrome.
  int? failRenderPage;

  /// Saved places the contents panel renders (fixture-backed; persistence is
  /// live in production).
  List<FlutterBookmark> bookmarks = const [];

  bool failSelection = false;

  @override
  Future<FlutterSelectionSurface> selectionSurface({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required double scale,
    required double width,
    required double fontSize,
    required double lineSpacing,
    required BigInt cancellationId,
  }) {
    if (failSelection) throw StateError('selection endpoint limit exceeded');
    return super.selectionSurface(
      document: document,
      unit: unit,
      scale: scale,
      width: width,
      fontSize: fontSize,
      lineSpacing: lineSpacing,
      cancellationId: cancellationId,
    );
  }

  @override
  Future<List<FlutterBookmark>> listBookmarks({
    required int bookId,
    required BigInt cancellationId,
  }) async => bookmarks;

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  }) async => annotationListCompleters.isNotEmpty
      ? annotationListCompleters.removeAt(0).future
      : annotations;

  @override
  Future<List<FlutterSearchMatch>> searchDocument({
    required FlutterDocumentHandle document,
    required String query,
    required BigInt cancellationId,
  }) {
    final completer = Completer<List<FlutterSearchMatch>>();
    searchCompletions.add(completer);
    return completer.future;
  }

  @override
  Future<FlutterRenderedBuffer> renderPage({
    required FlutterDocumentHandle document,
    required BigInt page,
    required double scale,
    required BigInt cancellationId,
  }) {
    if (page.toInt() == failRenderPage) {
      throw const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.invalidRequest,
        message: 'page render rejected',
      );
    }
    return super.renderPage(
      document: document,
      page: page,
      scale: scale,
      cancellationId: cancellationId,
    );
  }
}

/// A PDF whose page bitmap is drawn at the requested scale, as the Dart
/// engine's is, so a zoom changes the painted page's size.
class _ScalingPdfBridge extends _ChromeBridge {
  /// While set, a page layout waits for it; an error fails the layout.
  Completer<void>? gate;

  @override
  Future<FlutterSelectionSurface> selectionSurface({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required double scale,
    required double width,
    required double fontSize,
    required double lineSpacing,
    required BigInt cancellationId,
  }) async {
    if (gate case final gate?) await gate.future;
    final surface = await super.selectionSurface(
      document: document,
      unit: unit,
      scale: scale,
      width: width,
      fontSize: fontSize,
      lineSpacing: lineSpacing,
      cancellationId: cancellationId,
    );
    return FlutterSelectionSurface(
      width: surface.width * scale,
      height: surface.height * scale,
      text: surface.text,
      copyEligible: surface.copyEligible,
      endpoints: surface.endpoints,
      graphemeBoundaries: surface.graphemeBoundaries,
      wordBoundaries: surface.wordBoundaries,
      visualLines: surface.visualLines,
    );
  }
}

/// A right-to-left PDF whose pages tell each other apart: page unit `n` is
/// [_sidedWidth] wide, its raster's red channel is `n`, and its surface has
/// one endpoint 10 pixels from its left edge.
class _SidedPdfBridge extends _ChromeBridge {
  _SidedPdfBridge() : super(rightToLeft: true);

  final Map<BigInt, Uint8List> _rasters = {};
  BigInt _nextRaster = BigInt.from(1000);

  @override
  Future<FlutterRenderedBuffer> renderPage({
    required FlutterDocumentHandle document,
    required BigInt page,
    required double scale,
    required BigInt cancellationId,
  }) async {
    final width = _sidedWidth(page.toInt());
    final pixels = Uint8List(width * pageHeight * 4);
    for (var index = 0; index < pixels.length; index += 4) {
      pixels[index] = page.toInt();
      pixels[index + 3] = 0xff;
    }
    final handle = FlutterBufferHandle(registry: BigInt.one, id: _nextRaster);
    _nextRaster += BigInt.one;
    _rasters[handle.id] = pixels;
    return FlutterRenderedBuffer(
      handle: handle,
      width: width,
      height: pageHeight,
      byteLen: BigInt.from(pixels.length),
    );
  }

  @override
  Uint8List takeBuffer({required FlutterBufferHandle handle}) =>
      _rasters[handle.id] ?? super.takeBuffer(handle: handle);

  @override
  bool releaseBuffer({required FlutterBufferHandle handle}) =>
      _rasters.remove(handle.id) != null || super.releaseBuffer(handle: handle);

  @override
  Future<FlutterSelectionSurface> selectionSurface({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required double scale,
    required double width,
    required double fontSize,
    required double lineSpacing,
    required BigInt cancellationId,
  }) async => FlutterSelectionSurface(
    width: _sidedWidth(unit.toInt()).toDouble(),
    height: pageHeight.toDouble(),
    text: 'p',
    copyEligible: false,
    endpoints: [
      FlutterSelectionEndpoint(
        offset: BigInt.zero,
        rangeStart: BigInt.zero,
        rangeEnd: BigInt.one,
        rect: const FlutterSelectionRect(
          left: 10,
          top: 10,
          right: 20,
          bottom: 30,
        ),
      ),
    ],
    graphemeBoundaries: Uint32List.fromList([0, 1]),
    wordBoundaries: Uint32List.fromList([0, 1]),
    visualLines: const [],
  );
}

/// The width of page [unit] of a [_SidedPdfBridge]: page 2 (unit 1) is wider
/// than page 3 (unit 2), so a spread's halves differ.
int _sidedWidth(int unit) => unit == 2 ? 200 : 300;

/// An area highlight on [unit] at 10–30 × 10–30 of its page.
FlutterAnnotation _areaHighlight(int unit, FlutterHighlightColor color) =>
    FlutterAnnotation(
      id: 'area-$unit',
      unit: BigInt.from(unit),
      resolution: FlutterAnnotationResolution.exact,
      rectangles: const [
        FlutterSelectionRect(left: 10, top: 10, right: 30, bottom: 30),
      ],
      color: color,
    );

/// The reader's painter of the open page or spread.
PagePainter _pagePainter(WidgetTester tester) => tester
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((paint) => paint.painter)
    .whereType<PagePainter>()
    .single;

/// The color at each of [points] once [painter] paints [size].
Future<List<ui.Color>> _paintedColors(
  WidgetTester tester,
  PagePainter painter,
  Size size,
  List<Offset> points,
) async {
  final colors = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    painter.paint(ui.Canvas(recorder), size);
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.width.ceil(), size.height.ceil());
    try {
      final bytes = (await image.toByteData())!;
      ui.Color at(Offset point) {
        final index = (point.dy.toInt() * image.width + point.dx.toInt()) * 4;
        return ui.Color.fromARGB(
          bytes.getUint8(index + 3),
          bytes.getUint8(index),
          bytes.getUint8(index + 1),
          bytes.getUint8(index + 2),
        );
      }

      return [for (final point in points) at(point)];
    } finally {
      image.dispose();
      picture.dispose();
    }
  });
  return colors!;
}

const _epub = FlutterReaderSettings(
  continuous: false,
  theme: 'light',
  epubFontSize: 18,
  epubLineSpacing: 1.6,
  pdfZoom: 0,
  zonesHintDismissed: true,
);

const _continuous = FlutterReaderSettings(
  continuous: true,
  theme: 'light',
  epubFontSize: 18,
  epubLineSpacing: 1.6,
  pdfZoom: 0,
  zonesHintDismissed: true,
);

int _readerKeyCounter = 0;

Widget _reader({
  required HarnessBridge bridge,
  Locale? locale,
  String? initialPath = '/books/slow-rivers.epub',
  int? initialBookId,
  FlutterReaderSettings? settings = _epub,
  ReaderProgressSource? progressSource,
  ReaderDisplaySink? onDisplayChanged,
  PageDecoder? decoder,
  ReaderDocumentPickerAdapter? documentPicker,
  bool debugPathEntry = false,
}) => productionShell(
  locale: locale,
  home: ReaderScreen(
    key: ValueKey('reader-${_readerKeyCounter++}'),
    bridge: bridge,
    decoder:
        decoder ?? (pixels, {required width, required height}) => _testImage(),
    documentPicker: documentPicker,
    initialPath: initialPath,
    initialBookId: initialBookId,
    // These chrome fixtures exercise page fit; automatic phone detection is
    // covered against real documents by the Columns integration test.
    initialSettings: settings?.copyWith(
      zonesHintDismissed: true,
      pdfFit:
          settings.pdfFit ??
          (settings.pdfZoom == 0 ? FlutterPdfFit.fitPage : null),
    ),
    progressSource: progressSource,
    onDisplayChanged: onDisplayChanged,
    debugPathEntry: debugPathEntry,
  ),
);

/// Pumps until the fixture document is loaded (not necessarily painted).
Future<void> _open(WidgetTester tester, Widget widget) async {
  await tester.pumpWidget(widget);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 32));
  await tester.pump(const Duration(milliseconds: 32));
  await revealReaderChrome(tester);
}

/// The document box between the reader's edge columns.
final _documentArea = find.byKey(const ValueKey('reader-document-semantics'));

/// Pumps until the Dart EPUB page is painted, and returns it.
Future<ReaderEpubPage> _paintedEpubPage(WidgetTester tester) async {
  for (var round = 0; round < 16; round += 1) {
    for (final paint in tester.widgetList<CustomPaint>(
      find.byType(CustomPaint),
    )) {
      if (paint.painter case final ReaderEpubPageContentPainter painter) {
        return painter.page;
      }
    }
    await tester.pump(const Duration(milliseconds: 32));
  }
  fail('no EPUB page was painted');
}

void _setView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Whether the control at [key] (or a node inside it) exposes a semantic tap
/// action, i.e. whether a screen reader can activate it.
///
/// A plain Shad button splits its semantics across an outer `isButton` node and
/// an inner focusable node that carries the label and the tap action, so the
/// whole subtree is inspected rather than only the node the key resolves to.
bool _hasTapAction(WidgetTester tester, String key) {
  final node = tester.getSemantics(find.byKey(ValueKey(key)));
  var found = node.getSemanticsData().hasAction(SemanticsAction.tap);
  bool visit(SemanticsNode child) {
    if (child.getSemanticsData().hasAction(SemanticsAction.tap)) found = true;
    child.visitChildren(visit);
    return true;
  }

  node.visitChildren(visit);
  return found;
}

/// The semantics the chrome declares for the control at [key].
Semantics _controlSemantics(WidgetTester tester, String key) =>
    tester.widget<Semantics>(find.byKey(ValueKey(key)));

Future<ui.Image> _testImage() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(1, 1);
  } finally {
    picture.dispose();
  }
}

/// The toolbar actions on desktop and tablet.
///
/// Bookmark is left out: it also needs a library book (see the saved-place
/// tests).
const _headerActions = [
  'reader-header-contents',
  'reader-header-search',
  'reader-header-typography',
  'reader-header-notes',
];

ShadButton _button(WidgetTester tester, String key) =>
    tester.widget<ShadButton>(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(ShadButton),
      ),
    );

void main() {
  setUpAll(loadHarnessFonts);

  group('header', () {
    testWidgets('shows the live title on one ellipsized line and keeps it '
        'in semantics', (tester) async {
      _setView(tester, const Size(1280, 800));
      const long =
          'A Field Guide to the Slow Rivers of the Northern '
          'Hemisphere and Their Meanders';
      final bridge = _ChromeBridge(title: long);
      await _open(tester, _reader(bridge: bridge));

      final semantics = tester.widget<Semantics>(
        find.byKey(const ValueKey('reader-header-title')),
      );
      expect(semantics.properties.label, startsWith(long));
      Text title() => tester.widget<Text>(find.text(long));
      expect(title().maxLines, 1);
      expect(title().overflow, TextOverflow.ellipsis);

      // A phone keeps the same single line in the narrower toolbar.
      tester.view.physicalSize = const Size(390, 844);
      await tester.pump();
      await tester.pump();
      expect(title().maxLines, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'actions are disabled without a document and enabled with one',
      (tester) async {
        _setView(tester, const Size(1280, 800));
        final bridge = _ChromeBridge();
        await _open(tester, _reader(bridge: bridge, initialPath: null));

        for (final key in _headerActions) {
          expect(_button(tester, key).enabled, isFalse, reason: key);
        }
        await tester.tap(
          find.byKey(const ValueKey('reader-header-contents')),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('reader-panel-contents')),
          findsNothing,
        );

        await _open(tester, _reader(bridge: _ChromeBridge()));
        for (final key in _headerActions) {
          expect(_button(tester, key).enabled, isTrue, reason: key);
        }
      },
    );

    testWidgets('a comic has no search or notes controls', (tester) async {
      _setView(tester, const Size(1280, 800));
      final manga = '${Directory.current.path}/fixtures/cbz/sample-manga.cbz';
      final bridge = _ChromeBridge(
        unitCount: 10,
        books: [
          FlutterLibraryBook(
            bookId: 7001,
            title: 'Sample Manga',
            format: FlutterBookFormat.cbz,
            pathKey: manga,
            managed: false,
            progress: 0,
            dateAdded: '2026-11-28T00:00:00Z',
          ),
        ],
      );
      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: manga,
          initialBookId: 7001,
          settings: _epub.copyWith(theme: 'dark'),
        ),
      );
      // The archive opens on the real event loop.
      for (var round = 0; round < 200; round += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        if (_button(tester, 'reader-header-contents').enabled) break;
      }
      await revealReaderChrome(tester);

      expect(_button(tester, 'reader-header-contents').enabled, isTrue);
      expect(_button(tester, 'reader-header-typography').enabled, isTrue);
      expect(find.byKey(const ValueKey('reader-header-search')), findsNothing);
      expect(find.byKey(const ValueKey('reader-header-notes')), findsNothing);
      final page = find.byKey(const ValueKey('reader-page-paint'));
      final point =
          tester.getCenter(page) -
          tester.getTopLeft(find.byKey(harnessBoundaryKey));
      final pixels = await captureHarnessRgba(tester);
      final width = tester.getSize(find.byKey(harnessBoundaryKey)).width.ceil();
      final index = (point.dy.toInt() * width + point.dx.toInt()) * 4;
      expect(
        pixels.sublist(index, index + 4),
        [255, 255, 255, 255],
        reason: 'Night must not turn the comic fixture raster white to dark',
      );
    });

    testWidgets('a comic in Scroll mode scrolls down its pages on a phone', (
      tester,
    ) async {
      _setView(tester, const Size(390, 844));
      final comic = '${Directory.current.path}/fixtures/cbz/sample-comic.cbz';
      final bridge = _ChromeBridge(
        unitCount: 10,
        books: [
          FlutterLibraryBook(
            bookId: 7002,
            title: 'Sample Comic',
            format: FlutterBookFormat.cbz,
            pathKey: comic,
            managed: false,
            progress: 0,
            dateAdded: '2026-11-28T00:00:00Z',
          ),
        ],
      );
      Future<void> settle() async {
        for (var round = 0; round < 40; round += 1) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 32));
        }
      }

      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: comic,
          initialBookId: 7002,
          settings: _epub.copyWith(continuous: true),
        ),
      );
      for (var round = 0; round < 300; round += 1) {
        await settle();
        if (find.textContaining('of 10').evaluate().isNotEmpty) break;
      }
      const stage = Offset(195, 430);
      expect(find.textContaining('1 of 10'), findsWidgets);

      // Pages run down one strip: dragging up brings later pages in, and
      // dragging back returns to the first.
      for (var drag = 0; drag < 3; drag += 1) {
        await tester.dragFrom(stage, const Offset(0, -500));
        await settle();
      }
      expect(find.textContaining('1 of 10'), findsNothing);
      for (var drag = 0; drag < 6; drag += 1) {
        await tester.dragFrom(stage, const Offset(0, 500));
        await settle();
      }
      expect(find.textContaining('1 of 10'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a comic shows spreads on a phone turned sideways', (
      tester,
    ) async {
      // Narrower than spread-min-width, which still keeps PDFs to one page.
      _setView(tester, const Size(580, 320));
      final manga = '${Directory.current.path}/fixtures/cbz/sample-manga.cbz';
      final bridge = _ChromeBridge(
        unitCount: 10,
        books: [
          FlutterLibraryBook(
            bookId: 7001,
            title: 'Sample Manga',
            format: FlutterBookFormat.cbz,
            pathKey: manga,
            managed: false,
            progress: 0,
            dateAdded: '2026-11-28T00:00:00Z',
          ),
        ],
      );
      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: manga,
          initialBookId: 7001,
          settings: _epub.copyWith(twoPages: true),
        ),
      );
      for (var round = 0; round < 300; round += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        if (find.textContaining('of 10').evaluate().isNotEmpty) break;
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      for (var round = 0; round < 60; round += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 32));
      }
      expect(find.textContaining('2–3 of 10'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('back on a phone leaves the reader through the injected '
        'adapter', (tester) async {
      // Desktop and tablet leave through the shell's sidebar; the phone
      // toolbar has its own back control.
      _setView(tester, const Size(390, 844));
      final bridge = _ChromeBridge();
      await tester.pumpWidget(
        productionShell(
          home: _PushHost(
            reader: _ReaderHost(bridge: bridge),
            child: const Text('library-placeholder'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await revealReaderChrome(tester);
      expect(find.byKey(const ValueKey('reader-header-back')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reader-header-back')));
      await tester.pumpAndSettle();

      expect(find.text('library-placeholder'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-header-back')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });

    testWidgets('stays reachable and activated at 200% interface text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge, locale: const Locale('ja')));

      expect(find.byKey(const ValueKey('reader-header-back')), findsOneWidget);
      for (final key in [
        'reader-header-contents',
        'reader-header-typography',
        'reader-header-notes',
      ]) {
        expect(_button(tester, key).enabled, isTrue, reason: key);
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();
      expect(find.byKey(const ValueKey('reader-panel-notes')), findsOneWidget);
    });

    testWidgets('the retired path entry stays out of the reader composition', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge()));
      expect(find.text('Open document'), findsNothing);
      expect(find.byKey(const ValueKey('reader-header')), findsOneWidget);
    });
  });

  group('progress and status', () {
    testWidgets('shows the no-book wording without a document', (tester) async {
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge(), initialPath: null));
      expect(find.text('No book open'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-progress')), findsOneWidget);
    });

    testWidgets('shows the opening wording while an open is in flight', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge(hangOpen: true)));

      // The status surface stays mounted while the open is in flight: its
      // loading wording is the required live region (RD-05), separate from the
      // opening view's own label.
      final status = tester.getSemantics(
        find.byKey(const ValueKey('reader-progress')),
      );
      expect(status.label, contains('Opening document…'));
      expect(status.flagsCollection.isLiveRegion, isTrue);
      expect(find.byKey(const ValueKey('reader-opening')), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('renders single, range and chapter wording from fixture data', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge(),
          progressSource: (_) => const ReaderProgressPresentation(
            kind: ReaderProgressKind.single,
            hasDocument: true,
            firstOrdinal: 4,
            percentage: 42,
          ),
        ),
      );
      expect(find.text('42% · page 4'), findsOneWidget);

      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge(),
          progressSource: (_) => const ReaderProgressPresentation(
            kind: ReaderProgressKind.range,
            hasDocument: true,
            firstOrdinal: 4,
            lastOrdinal: 5,
            percentage: 42,
          ),
        ),
      );
      expect(find.text('42% · pages 4–5'), findsOneWidget);

      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge(),
          progressSource: (_) => const ReaderProgressPresentation(
            kind: ReaderProgressKind.single,
            hasDocument: true,
            displayUnit: ReaderDisplayUnit.chapter,
            firstOrdinal: 3,
            percentage: 33,
          ),
        ),
      );
      expect(find.text('33% · chapter 3 of 3'), findsOneWidget);
    });

    testWidgets('the bar is hidden without a document but the text is not', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge(), initialPath: null));
      expect(find.byKey(const ValueKey('reader-progress')), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-progress-track')), findsNothing);
      expect(find.text('No book open'), findsOneWidget);
    });

    testWidgets('empty documents report zero percent', (tester) async {
      _setView(tester, const Size(1280, 800));
      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge(),
          progressSource: (_) => const ReaderProgressPresentation(
            kind: ReaderProgressKind.single,
            hasDocument: true,
            firstOrdinal: 1,
            percentage: 0,
          ),
        ),
      );
      expect(find.text('0% · page 1'), findsOneWidget);
    });

    testWidgets('the default source names a layout page and book progress', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge()));
      expect(find.text('1% · page 1'), findsOneWidget);
    });
  });

  group('edge navigation', () {
    for (final fitWidth in [false, true]) {
      for (final cancel in [false, true]) {
        testWidgets(
          'PDF asymmetric pinch beats scrolling (fitWidth: $fitWidth, cancel: $cancel)',
          (tester) async {
            _setView(tester, const Size(390, 500));
            await _open(
              tester,
              _reader(
                bridge: _ChromeBridge(),
                initialPath: '/books/atlas.pdf',
                settings: _epub.copyWith(pdfZoom: fitWidth ? -1 : 1),
              ),
            );
            final center = tester.getCenter(
              find.byKey(const ValueKey('reader-selection-surface')),
            );
            final axis = fitWidth ? const Offset(0, 1) : const Offset(1, 0);
            final stationary = await tester.startGesture(
              center - axis * 50,
              pointer: 1,
            );
            final moving = await tester.startGesture(
              center + axis * 50,
              pointer: 2,
            );
            // Cross child drag slop before scale slop, then continue the pinch.
            await moving.moveBy(axis * 20);
            await tester.pump(const Duration(milliseconds: 20));
            await moving.moveBy(axis * 80);
            await tester.pump();
            if (cancel) {
              await moving.cancel();
            } else {
              await moving.up();
            }
            await stationary.up();
            await tester.pumpAndSettle();
            expect(find.text('33%\npage 1 of 3'), findsOneWidget);
            await tester.tap(
              find.byKey(const ValueKey('reader-header-typography')),
            );
            await tester.pumpAndSettle();
            if (cancel) {
              expect(
                find.byKey(
                  ValueKey(
                    fitWidth ? 'reader-fit-fitWidth' : 'reader-fit-none',
                  ),
                ),
                findsOneWidget,
              );
              if (!fitWidth) expect(find.text('100%'), findsOneWidget);
            } else {
              // Full-bleed 390px viewport / 420px source, pinched by 2×.
              expect(find.text(fitWidth ? '186%' : '200%'), findsOneWidget);
            }
          },
        );
      }
    }

    for (final fitWidth in [false, true]) {
      testWidgets(
        'a pinch keeps the page point under the fingers after release '
        '(fitWidth: $fitWidth)',
        (tester) async {
          _setView(tester, const Size(390, 800));
          final bridge = _ScalingPdfBridge();
          await _open(
            tester,
            _reader(
              bridge: bridge,
              initialPath: '/books/atlas.pdf',
              settings: _epub.copyWith(pdfZoom: fitWidth ? -1 : 0),
            ),
          );
          final surface = find.byKey(
            const ValueKey('reader-selection-surface'),
          );
          final view = tester.getRect(
            find.byKey(const ValueKey('reader-paginated-presentation')),
          );
          // The page as painted, in global coordinates.
          Rect page() {
            final box = tester.getRect(surface);
            final painter = _pagePainter(tester);
            return SurfaceTransform.create(
              painter.fit,
              Size(painter.surface.width, painter.surface.height),
              box.size,
            ).destination.shift(box.topLeft);
          }

          Offset fraction(Rect rect, Offset point) => Offset(
            (point.dx - rect.left) / rect.width,
            (point.dy - rect.top) / rect.height,
          );
          void anchored(Offset before, Offset focal, String when) {
            final now = fraction(page(), focal);
            expect(now.dx, closeTo(before.dx, .01), reason: when);
            expect(now.dy, closeTo(before.dy, .01), reason: when);
          }

          // Off centre, so a zoom about the view's centre or its top moves it.
          final focal = tester.getCenter(surface) + const Offset(70, 140);
          final fitted = page();
          final before = fraction(fitted, focal);
          final left = await tester.startGesture(
            focal - const Offset(40, 0),
            pointer: 1,
          );
          final right = await tester.startGesture(
            focal + const Offset(40, 0),
            pointer: 2,
          );
          for (var i = 1; i <= 4; i++) {
            await left.moveTo(focal - Offset(40 + i * 10, 0));
            await right.moveTo(focal + Offset(40 + i * 10, 0));
            await tester.pump(const Duration(milliseconds: 20));
          }
          anchored(before, focal, 'preview');
          final preview = page();
          expect(preview.width, closeTo(fitted.width * 2, 1));

          // The zoomed page is held back: the preview stays, at its size and
          // place, over the page laid out at its old fit.
          bridge.gate = Completer<void>();
          await left.up();
          await right.up();
          for (var frame = 0; frame < 4; frame++) {
            await tester.pump(const Duration(milliseconds: 20));
            expect(page().width, closeTo(preview.width, 1));
            anchored(before, focal, 'held frame $frame');
          }
          // A tap during the hold leaves it alone.
          await tester.tapAt(focal + const Offset(-60, -60));
          await tester.pump(const Duration(milliseconds: 20));
          expect(page().width, closeTo(preview.width, 1));
          anchored(before, focal, 'held after a tap');

          // The first frame of the zoomed page is already in place, and the
          // page covers the whole view: nothing blank shows on its way in.
          bridge.gate!.complete();
          bridge.gate = null;
          for (var frame = 0; frame < 6; frame++) {
            await tester.pump();
            if (_pagePainter(tester).fit == BoxFit.none) break;
          }
          expect(_pagePainter(tester).fit, BoxFit.none);
          expect(page().width, closeTo(preview.width, 1));
          anchored(before, focal, 'first zoomed frame');
          // The outer scroll viewport stays put: the page moves inside its
          // clip, which is never shifted off the view.
          final rect = tester.getRect(
            find
                .descendant(
                  of: find.byKey(
                    const ValueKey('reader-paginated-presentation'),
                  ),
                  matching: find.ancestor(
                    of: surface,
                    matching: find.byType(Scrollable),
                  ),
                )
                .first,
          );
          expect(rect.left, closeTo(view.left, 1));
          expect(rect.top, closeTo(view.top, 1));
          expect(rect.right, closeTo(view.right, 1));
          expect(rect.bottom, closeTo(view.bottom, 1));
          expect(page().contains(view.topLeft), isTrue);
          expect(
            page().contains(view.bottomRight - const Offset(1, 1)),
            isTrue,
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('reader-fit-none')), findsOneWidget);
          expect(page().width, closeTo(preview.width, 1));
          anchored(before, focal, 'settled');
        },
      );
    }

    testWidgets('a pinch whose zoomed page fails to render lets go and can '
        'be asked again', (tester) async {
      _setView(tester, const Size(390, 800));
      final bridge = _ScalingPdfBridge();
      await _open(
        tester,
        _reader(bridge: bridge, initialPath: '/books/atlas.pdf'),
      );
      final surface = find.byKey(const ValueKey('reader-selection-surface'));
      Future<void> pinch() async {
        final center = tester.getCenter(surface);
        final left = await tester.startGesture(
          center - const Offset(40, 0),
          pointer: 1,
        );
        final right = await tester.startGesture(
          center + const Offset(40, 0),
          pointer: 2,
        );
        for (var i = 1; i <= 4; i++) {
          await left.moveTo(center - Offset(40 + i * 10, 0));
          await right.moveTo(center + Offset(40 + i * 10, 0));
          await tester.pump(const Duration(milliseconds: 20));
        }
        await left.up();
        await right.up();
      }

      final fitted = tester.getRect(surface);
      final fit = _pagePainter(tester).fit;
      bridge.gate = Completer<void>();
      await pinch();
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.getRect(surface).width, greaterThan(fitted.width * 1.5));
      // The page's render, not its text, fails.
      bridge.failRenderPage = 0;
      bridge.gate!.complete();
      bridge.gate = null;
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader-relayout-error')),
        findsOneWidget,
      );
      // The page shown keeps its fit and size, without the preview.
      expect(_pagePainter(tester).fit, fit);
      expect(tester.getRect(surface).width, closeTo(fitted.width, 1));

      // The same pinch from the page as shown asks for the zoom that failed,
      // which is laid out again: twice the fitted page.
      bridge.failRenderPage = null;
      await pinch();
      await tester.pumpAndSettle();
      expect(_pagePainter(tester).fit, BoxFit.none);
      expect(_pagePainter(tester).surface.width, closeTo(fitted.width * 2, 1));
    });

    testWidgets(
      'Night PDF pinch zooms, pans, and double tap restores fit without losing its palette',
      (tester) async {
        _setView(tester, const Size(390, 800));
        await _open(
          tester,
          _reader(
            bridge: _ChromeBridge(),
            initialPath: '/books/atlas.pdf',
            settings: _epub.copyWith(theme: 'dark'),
          ),
        );
        final surface = find.byKey(const ValueKey('reader-selection-surface'));
        final center = tester.getCenter(surface);
        final left = await tester.startGesture(
          center - const Offset(50, 0),
          pointer: 1,
        );
        final right = await tester.startGesture(
          center + const Offset(50, 0),
          pointer: 2,
        );
        for (var i = 1; i <= 5; i++) {
          await left.moveTo(center - Offset(50 + i * 10, 0));
          await right.moveTo(center + Offset(50 + i * 10, 0));
          await tester.pump(const Duration(milliseconds: 20));
        }
        await left.up();
        await tester.pump();
        await right.up();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reader-fit-none')), findsOneWidget);
        expect(find.text('33%\npage 1 of 3'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reader-header-typography')),
        );
        await tester.pumpAndSettle();
        // Touch pages have no chevron columns, so the fit uses the full width.
        expect(find.text('186%'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reader-header-typography')),
        );
        await tester.pumpAndSettle();
        await tester.drag(surface, const Offset(-100, 0));
        await tester.pumpAndSettle();
        final horizontal = find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        );
        final scroll = tester.state<ScrollableState>(
          find
              .descendant(of: horizontal, matching: find.byType(Scrollable))
              .first,
        );
        expect(scroll.position.pixels, greaterThan(0));
        expect(find.text('33%\npage 1 of 3'), findsOneWidget);
        await tester.tap(surface);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(surface);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-fit-contain')),
          findsOneWidget,
        );
        expect(
          _pagePainter(tester).backgroundColor,
          ShosaiTokens.readerDarkBackground,
        );
        expect(
          _pagePainter(tester).foregroundColor,
          ShosaiTokens.readerDarkText,
        );
        expect(
          ShadTheme.of(tester.element(surface)).brightness,
          Brightness.dark,
        );
      },
    );

    testWidgets('a PDF page shows before its highlights load', (tester) async {
      // RFD 16: the open does not wait for the store to resolve highlights.
      _setView(tester, const Size(390, 800));
      final bridge = _ChromeBridge();
      final highlights = Completer<List<FlutterAnnotation>>();
      bridge.annotationListCompleters.add(highlights);
      await _open(
        tester,
        _reader(bridge: bridge, initialPath: '/books/atlas.pdf'),
      );
      expect(bridge.annotationListCompleters, isEmpty);
      expect(find.byKey(const ValueKey('reader-opening')), findsNothing);
      expect(harnessReaderPageReady(tester), isTrue);
      expect(_pagePainter(tester).savedSelections, isEmpty);
      // The store holds the highlight, so a later relayout lists it too.
      bridge.annotations = [
        FlutterAnnotation(
          id: 'saved',
          unit: BigInt.zero,
          resolution: FlutterAnnotationResolution.exact,
          textRange: FlutterAnnotationTextRange(
            start: BigInt.one,
            end: BigInt.from(4),
          ),
          color: FlutterHighlightColor.green,
        ),
      ];
      highlights.complete(bridge.annotations);
      for (
        var frame = 0;
        frame < 20 && _pagePainter(tester).savedSelections.isEmpty;
        frame++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
      }
      expect(
        _pagePainter(
          tester,
        ).savedSelections.map((saved) => (saved.start, saved.end)),
        [(1, 4)],
      );
      await tester.pumpAndSettle();
    });

    for (final turn in FlutterPageTurn.values) {
      testWidgets('quick PDF turn-zone taps each turn a page (${turn.name})', (
        tester,
      ) async {
        _setView(tester, const Size(390, 800));
        await _open(
          tester,
          _reader(
            bridge: _ChromeBridge(),
            initialPath: '/books/atlas.pdf',
            settings: _epub.copyWith(pageTurn: turn),
          ),
        );
        String folio() => tester
            .widget<Text>(find.byKey(const ValueKey('reader-folio')))
            .data!;
        expect(folio(), 'page 1 of 3');
        final surface = tester.getRect(
          find.byKey(const ValueKey('reader-selection-surface')),
        );
        // Two taps on one spot, well inside the 300 ms double-tap timeout,
        // are two page turns at the edge, not a double-tap zoom.
        final edge = Offset(surface.right - 20, surface.center.dy);
        await tester.tapAt(edge);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(edge);
        for (var frame = 0; frame < 40 && folio() != 'page 3 of 3'; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(folio(), 'page 3 of 3');
        expect(
          find.byKey(const ValueKey('reader-fit-contain')),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
      });
    }

    testWidgets('a turn-zone tap between two middle taps is no double tap', (
      tester,
    ) async {
      _setView(tester, const Size(390, 800));
      await _open(
        tester,
        _reader(bridge: _ChromeBridge(), initialPath: '/books/atlas.pdf'),
      );
      await tester.pumpAndSettle();
      final area = tester.getRect(
        find.byKey(const ValueKey('reader-page-tap-area')),
      );
      final boundary = area.left + area.width * .25;
      // Middle, previous-page edge, middle: within double-tap time and
      // distance of each other, but no two middle taps in a row.
      for (final x in [boundary + 4, boundary - 4, boundary + 4]) {
        await tester.tapAt(Offset(x, area.center.dy));
        await tester.pump(const Duration(milliseconds: 70));
      }
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reader-fit-contain')), findsOneWidget);
    });

    for (final fromEdge in [true, false]) {
      testWidgets('a tap is routed by where it went down '
          '(${fromEdge ? 'edge to middle' : 'middle to edge'})', (
        tester,
      ) async {
        _setView(tester, const Size(390, 800));
        await _open(
          tester,
          _reader(bridge: _ChromeBridge(), initialPath: '/books/atlas.pdf'),
        );
        await tester.pumpAndSettle();
        String folio() => tester
            .widget<Text>(find.byKey(const ValueKey('reader-folio')))
            .data!;
        final area = tester.getRect(
          find.byKey(const ValueKey('reader-page-tap-area')),
        );
        final boundary = area.left + area.width * .75;
        // Within tap slop, across the next-page zone's edge.
        final edge = Offset(boundary + 1, area.center.dy);
        final middle = Offset(boundary - 1, area.center.dy);
        final gesture = await tester.startGesture(fromEdge ? edge : middle);
        await gesture.moveTo(fromEdge ? middle : edge);
        await gesture.up();
        for (var frame = 0; frame < 6; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        // A press that began at the edge turns at once; one that began in
        // the middle never turns, even after the double-tap timeout.
        expect(folio(), fromEdge ? 'page 2 of 3' : 'page 1 of 3');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(folio(), fromEdge ? 'page 2 of 3' : 'page 1 of 3');
      });
    }

    testWidgets('an EPUB tap is still routed by where it lifts', (
      tester,
    ) async {
      _setView(tester, const Size(390, 800));
      await _open(tester, _reader(bridge: _ChromeBridge()));
      await tester.pumpAndSettle();
      String folio() =>
          tester.widget<Text>(find.byKey(const ValueKey('reader-folio'))).data!;
      final before = folio();
      final area = tester.getRect(
        find.byKey(const ValueKey('reader-page-tap-area')),
      );
      final boundary = area.left + area.width * .75;
      // Down 1 px inside the middle, up 1 px inside the next-page zone.
      final gesture = await tester.startGesture(
        Offset(boundary - 1, area.center.dy),
      );
      await gesture.moveTo(Offset(boundary + 1, area.center.dy));
      await gesture.up();
      for (var frame = 0; frame < 20 && folio() == before; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(folio(), isNot(before));
      await tester.pumpAndSettle();
    });

    for (final rtl in [false, true]) {
      testWidgets('phone PDF swipes turn in book order (RTL: $rtl)', (
        tester,
      ) async {
        _setView(tester, const Size(390, 844));
        await _open(
          tester,
          _reader(
            bridge: _ChromeBridge(rightToLeft: rtl),
            initialPath: '/books/atlas.pdf',
          ),
        );
        final surface = find.byKey(const ValueKey('reader-selection-surface'));
        final forward = Offset(rtl ? 180 : -180, 0);
        for (final key in ['reader-edge-previous', 'reader-edge-next']) {
          expect(find.byKey(ValueKey(key)), findsNothing);
        }
        expect(find.text('33%\npage 1 of 3'), findsOneWidget);
        await tester.fling(surface, -forward, 1000);
        await tester.pumpAndSettle();
        expect(find.text('33%\npage 1 of 3'), findsOneWidget);
        await tester.fling(surface, forward, 1000);
        await tester.pumpAndSettle();
        expect(find.text('67%\npage 2 of 3'), findsOneWidget);
        await tester.fling(surface, -forward, 1000);
        await tester.pumpAndSettle();
        expect(find.text('33%\npage 1 of 3'), findsOneWidget);

        await tester.drag(surface, forward * .2);
        await tester.pumpAndSettle();
        expect(
          find.text('33%\npage 1 of 3'),
          findsOneWidget,
          reason: 'small movements must not accidentally turn pages',
        );
        final gesture = await tester.startGesture(tester.getCenter(surface));
        await gesture.moveBy(forward);
        await tester.pump();
        await gesture.cancel();
        await tester.pumpAndSettle();
        expect(find.text('33%\npage 1 of 3'), findsOneWidget);
      });
    }

    for (final (rtl, slide) in [
      (false, false),
      (true, false),
      (false, true),
      (true, true),
    ]) {
      for (final motion in ['on', 'off', 'disabled', 'reduced']) {
        testWidgets(
          'PDF page motion follows direction ($rtl, $slide, $motion)',
          (tester) async {
            _setView(tester, const Size(390, 844));
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                FakeAccessibilityFeatures(
                  disableAnimations: motion == 'disabled',
                  reduceMotion: motion == 'reduced',
                );
            addTearDown(
              tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
            );
            await _open(
              tester,
              _reader(
                bridge: _ChromeBridge(rightToLeft: rtl),
                initialPath: '/books/atlas.pdf',
                settings: _epub.copyWith(
                  pageTurn: motion == 'off'
                      ? FlutterPageTurn.none
                      : slide
                      ? FlutterPageTurn.slide
                      : FlutterPageTurn.flip,
                ),
              ),
            );
            await tester.pumpAndSettle();
            final surface = find.byKey(
              const ValueKey('reader-selection-surface'),
            );
            final resting = tester.getTopLeft(surface).dx;
            for (final forward in [true, false]) {
              final rect = tester.getRect(
                find.byKey(const ValueKey('reader-stage')),
              );
              final right = forward != rtl;
              await tester.tapAt(
                Offset(
                  rect.left + rect.width * (right ? .85 : .15),
                  rect.center.dy,
                ),
              );
              await tester.pump(const Duration(milliseconds: 350));
              final status = forward ? '67%\npage 2 of 3' : '33%\npage 1 of 3';
              for (
                var frame = 0;
                frame < 20 && find.text(status).evaluate().isEmpty;
                frame++
              ) {
                await tester.pump(const Duration(milliseconds: 10));
              }
              expect(find.text(status), findsOneWidget);
              final curl = find.byKey(
                ValueKey(slide ? 'reader-page-slide' : 'reader-page-curl'),
              );
              expect(tester.getTopLeft(surface).dx, resting);
              if (motion == 'on') {
                expect(curl, findsOneWidget);
                await tester.pump(const Duration(milliseconds: 100));
                expect(curl, findsOneWidget);
                if (forward) {
                  // iOS changes reduceMotion without setting disableAnimations.
                  tester.platformDispatcher.accessibilityFeaturesTestValue =
                      const FakeAccessibilityFeatures(reduceMotion: true);
                  await tester.pump();
                  expect(curl, findsNothing);
                  expect(tester.getTopLeft(surface).dx, closeTo(resting, .01));
                  tester.platformDispatcher.accessibilityFeaturesTestValue =
                      const FakeAccessibilityFeatures();
                  await tester.pump();
                }
              } else {
                expect(curl, findsNothing);
              }
              await tester.pumpAndSettle();
              expect(curl, findsNothing);
              expect(tester.getTopLeft(surface).dx, closeTo(resting, .01));
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets('PDF pages still animate when selection extraction fails', (
      tester,
    ) async {
      _setView(tester, const Size(390, 844));
      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge()..failSelection = true,
          initialPath: '/books/atlas.pdf',
          settings: _epub.copyWith(theme: 'dark'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader-selection-surface')),
        findsOneWidget,
      );
      // The raster retains its gesture frame for links even without text.
      final image = find.byKey(const ValueKey('reader-page-paint'));
      final resting = tester.getTopLeft(image).dx;
      final pixels = await captureHarnessRgba(tester);
      final point =
          tester.getCenter(image) -
          tester.getTopLeft(find.byKey(harnessBoundaryKey));
      final width = tester.getSize(find.byKey(harnessBoundaryKey)).width.ceil();
      final index = (point.dy.toInt() * width + point.dx.toInt()) * 4;
      expect(
        Color.fromARGB(
          pixels[index + 3],
          pixels[index],
          pixels[index + 1],
          pixels[index + 2],
        ),
        ShosaiTokens.readerDarkBackground,
        reason:
            'the white raster becomes Night paper even without selection geometry',
      );
      final stage = tester.getRect(find.byKey(const ValueKey('reader-stage')));
      await tester.tapAt(
        Offset(stage.left + stage.width * .85, stage.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 350));
      for (
        var frame = 0;
        frame < 20 && find.text('67%\npage 2 of 3').evaluate().isEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(find.text('67%\npage 2 of 3'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-page-curl')), findsOneWidget);
      expect(tester.getTopLeft(image).dx, resting);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reader-page-curl')), findsNothing);
      expect(tester.getTopLeft(image).dx, closeTo(resting, .01));
      expect(tester.takeException(), isNull);
    });

    for (final (name, size, path, slide) in [
      ('PDF on a phone', const Size(390, 844), '/books/atlas.pdf', false),
      ('PDF on a tablet', const Size(1024, 768), '/books/atlas.pdf', false),
      (
        'PDF on a tall tablet',
        const Size(900, 1200),
        '/books/atlas.pdf',
        false,
      ),
      (
        'EPUB spread on a tablet',
        const Size(1180, 820),
        '/books/slow-rivers.epub',
        false,
      ),
      // A slide moves the page sideways, so only the stage above and below
      // it stays uncovered while it is held.
      ('PDF on a phone', const Size(390, 844), '/books/atlas.pdf', true),
      ('PDF on a tablet', const Size(1024, 768), '/books/atlas.pdf', true),
      ('PDF on a tall tablet', const Size(900, 1200), '/books/atlas.pdf', true),
      (
        'EPUB spread on a tablet',
        const Size(1180, 820),
        '/books/slow-rivers.epub',
        true,
      ),
    ]) {
      final kind = slide ? 'slide' : 'curl';
      testWidgets('a held $kind keeps the stage around the page: $name', (
        tester,
      ) async {
        _setView(tester, size);
        await _open(
          tester,
          _reader(
            bridge: _ChromeBridge(),
            initialPath: path,
            // Night keeps the stage apart from the page's paper.
            settings: _epub.copyWith(
              theme: slide ? 'dark' : 'light',
              pageTurn: slide ? FlutterPageTurn.slide : FlutterPageTurn.flip,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final root = tester.getTopLeft(find.byKey(harnessBoundaryKey));
        final width = tester
            .getSize(find.byKey(harnessBoundaryKey))
            .width
            .ceil();
        final points = <Offset>[];
        final page = find.byKey(const ValueKey('reader-page'));
        if (page.evaluate().isNotEmpty) {
          // Just outside the paper's edges, where its shadow falls.
          final paper = tester.getRect(page);
          points.addAll([
            paper.bottomCenter + const Offset(0, 12),
            // The pixel beside the paper's left edge, in its edge line.
            if (!slide) paper.centerLeft - const Offset(.5, 0),
          ]);
        } else {
          // Around the fitted raster, on the stage beside the page.
          final paint = tester.getRect(
            find.byKey(const ValueKey('reader-page-paint')),
          );
          final image = _pagePainter(tester).image!;
          final fitted = Alignment.center.inscribe(
            applyBoxFit(
              BoxFit.contain,
              Size(image.width.toDouble(), image.height.toDouble()),
              paint.size,
            ).destination,
            paint,
          );
          if (fitted.top - paint.top >= 6) {
            points.add(fitted.topCenter - const Offset(0, 4));
          }
          if (slide) {
            // Below the page as well as above it, and the stage's far sides,
            // which a short slide does not reach.
            if (paint.bottom - fitted.bottom >= 6) {
              points.add(fitted.bottomCenter + const Offset(0, 4));
            }
            if (fitted.left - paint.left >= 130) {
              points.addAll([
                Offset(paint.left + 4, paint.center.dy),
                Offset(paint.right - 4, paint.center.dy),
              ]);
            }
          } else if (fitted.left - paint.left >= 6) {
            points.add(fitted.centerLeft - const Offset(4, 0));
          } else {
            // A page as wide as its box casts the soft corner of its shadow
            // past the box, where no snapshot reaches.
            points.add(Offset(paint.left - 8, fitted.bottom + 24));
          }
        }
        expect(points, isNotEmpty);
        Future<List<Color>> surround() async {
          final pixels = await captureHarnessRgba(tester);
          return points.map((point) {
            final at = point - root;
            final index = (at.dy.toInt() * width + at.dx.toInt()) * 4;
            return Color.fromARGB(
              pixels[index + 3],
              pixels[index],
              pixels[index + 1],
              pixels[index + 2],
            );
          }).toList();
        }

        final before = await surround();
        final stage = tester.getRect(
          find.byKey(const ValueKey('reader-stage')),
        );
        final gesture = await tester.startGesture(
          Offset(stage.left + stage.width * .8, stage.center.dy),
        );
        for (var step = 0; step < 6; step++) {
          await gesture.moveBy(const Offset(-20, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        // The neighbouring page decodes off the test clock.
        for (var frame = 0; frame < 10; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(find.byKey(ValueKey('reader-page-$kind')), findsOneWidget);
        expect(await surround(), before);
        await gesture.moveBy(const Offset(120, 0));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    for (final turn in [FlutterPageTurn.flip, FlutterPageTurn.slide]) {
      testWidgets('a quick second turn starts from the page just turned to '
          '(${turn.name})', (tester) async {
        _setView(tester, const Size(390, 844));
        await _open(
          tester,
          _reader(
            bridge: _ChromeBridge(unitCount: 5),
            settings: _epub.copyWith(pageTurn: turn),
          ),
        );
        await tester.pumpAndSettle();
        final key = ValueKey(
          turn == FlutterPageTurn.slide
              ? 'reader-page-slide'
              : 'reader-page-curl',
        );
        Future<dynamic> turning() async {
          final stage = tester.getRect(
            find.byKey(const ValueKey('reader-stage')),
          );
          await tester.tapAt(
            Offset(stage.left + stage.width * .85, stage.center.dy),
          );
          for (var frame = 0; frame < 30; frame++) {
            await tester.pump(const Duration(milliseconds: 4));
            final paint = find.byKey(key);
            if (paint.evaluate().isEmpty) continue;
            final dynamic painter = tester.widget<CustomPaint>(paint).painter;
            if (painter.incoming != null) return painter;
          }
          fail('the turn never showed its destination');
        }

        Future<ByteData?> bytes(ui.Image image) =>
            tester.runAsync<ByteData?>(() => image.toByteData());

        final first = await turning();
        final source = await bytes(first.outgoing as ui.Image);
        final destination = await bytes(first.incoming as ui.Image);
        expect(
          destination!.buffer.asUint8List(),
          isNot(source!.buffer.asUint8List()),
        );
        // Well inside the first turn's settling time.
        expect(first.progress as double, lessThan(1));
        final second = await turning();
        final from = await bytes(second.outgoing as ui.Image);
        expect(
          from!.buffer.asUint8List(),
          destination.buffer.asUint8List(),
          reason: 'the second turn must not replay the first turn\'s page',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(key), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('continuous presentation never turns PDF pages on swipe', (
      tester,
    ) async {
      _setView(tester, const Size(390, 844));
      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge(),
          initialPath: '/books/atlas.pdf',
          settings: _continuous,
        ),
      );
      await tester.drag(
        find.byKey(const ValueKey('reader-selection-surface')),
        const Offset(-180, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('33%\npage 1 of 3'), findsOneWidget);
    });

    testWidgets('enabled and disabled states dispatch unit navigation', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge));

      final previous = _button(tester, 'reader-edge-previous');
      final next = _button(tester, 'reader-edge-next');
      expect(previous.enabled, isFalse);
      expect(next.enabled, isTrue);
      expect(
        _controlSemantics(tester, 'reader-edge-next').properties.label,
        'Next page',
      );

      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(bridge.events, isNotEmpty);
      // The one-page first chapter is page 1, so the second starts at 2.
      expect(find.text('33% · page 2'), findsOneWidget);
      expect(_button(tester, 'reader-edge-previous').enabled, isTrue);
    });

    testWidgets('a PDF spread shows the cover alone, then turns both pages', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(
        tester,
        _reader(bridge: bridge, initialPath: '/books/atlas.pdf'),
      );
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('33% · page 1 of 3'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('100% · pages 2–3 of 3'), findsOneWidget);
      expect(_button(tester, 'reader-edge-next').enabled, isFalse);

      await revealReaderChrome(tester);
      await tester.tap(find.byKey(const ValueKey('reader-edge-previous')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('33% · page 1 of 3'), findsOneWidget);
    });

    testWidgets('a right-to-left PDF turns leftward, first page on the right', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _SidedPdfBridge();
      final rasters = <({Uint8List pixels, int width})>[];
      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: '/books/atlas.pdf',
          decoder: (pixels, {required width, required height}) {
            rasters.add((pixels: pixels, width: width));
            return _testImage();
          },
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        tester.getCenter(find.byKey(const ValueKey('reader-edge-next'))).dx,
        lessThan(
          tester
              .getCenter(find.byKey(const ValueKey('reader-edge-previous')))
              .dx,
        ),
        reason: 'the next page is behind the left margin',
      );

      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('100% · pages 2–3 of 3'), findsOneWidget);

      // Page 3 (unit 2, 200 wide) is drawn on the left and page 2 (unit 1,
      // 300 wide) on the right, in the raster and the selection surface alike.
      // The spread is rendered ahead of the turn, and the cover behind it
      // once the turn lands.
      final raster = rasters.singleWhere((raster) => raster.width == 500);
      int unitAt(int x) => raster.pixels[x * 4];
      expect([unitAt(5), unitAt(195), unitAt(205), unitAt(495)], [2, 2, 1, 1]);
      final painter = _pagePainter(tester);
      final surface = painter.surface;
      expect(surface.text, 'p\np', reason: 'page 2 still reads first');
      expect(
        [
          for (final endpoint in surface.endpoints)
            (endpoint.offset.toInt(), endpoint.rect.left),
        ],
        [(0, 210.0), (2, 10.0)],
      );
      expect(painter.spread!.facingUnit, 2);
    });

    testWidgets('a right-to-left spread paints each page\'s area highlights '
        'on that page', (tester) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _SidedPdfBridge()
        ..annotations = [
          _areaHighlight(1, FlutterHighlightColor.yellow),
          _areaHighlight(2, FlutterHighlightColor.blue),
        ];
      await _open(
        tester,
        _reader(bridge: bridge, initialPath: '/books/atlas.pdf'),
      );
      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('100% · pages 2–3 of 3'), findsOneWidget);

      final painter = _pagePainter(tester);
      expect(
        [for (final annotation in painter.annotations) annotation.unit.toInt()],
        unorderedEquals([1, 2]),
        reason: 'both pages\' highlights reach the painter',
      );
      final colors = await _paintedColors(
        tester,
        painter,
        const Size(500, 560),
        const [Offset(20, 20), Offset(220, 20), Offset(120, 20)],
      );
      // Page 3's blue highlight is on the left page and page 2's yellow one
      // on the right page; nothing is painted between them.
      expect(colors[0].b, greaterThan(colors[0].r));
      expect(colors[1].r, greaterThan(colors[1].b));
      expect(colors[2].a, 0);
    });

    testWidgets('a right-to-left PDF read a page at a time steps leftward', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      await _open(
        tester,
        _reader(
          bridge: _ChromeBridge(rightToLeft: true),
          initialPath: '/books/atlas.pdf',
          settings: _epub.copyWith(twoPages: false),
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      final track = find.byKey(const ValueKey('reader-progress-track'));
      Focus.of(tester.element(track)).requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('67% · page 2 of 3'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('33% · page 1 of 3'), findsOneWidget);
    });

    testWidgets('a PDF opened after a right-to-left one turns rightward', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge(rightToLeft: true);
      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: '/books/atlas.pdf',
          documentPicker: () async =>
              const ReaderPickedDocument('/books/replacement.pdf'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      double nextLeftOfPrevious() =>
          tester.getCenter(find.byKey(const ValueKey('reader-edge-next'))).dx -
          tester
              .getCenter(find.byKey(const ValueKey('reader-edge-previous')))
              .dx;
      expect(nextLeftOfPrevious(), lessThan(0));

      bridge.rightToLeft = false;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      for (var frame = 0; frame < 6; frame += 1) {
        await tester.pump(const Duration(milliseconds: 32));
      }
      expect(bridge.pdfEngineOpenedPaths.last, '/books/replacement.pdf');
      expect(nextLeftOfPrevious(), greaterThan(0));
    });

    for (final rightToLeft in [false, true]) {
      testWidgets('the progress track steps a PDF a spread at a time '
          '(${rightToLeft ? 'right to left' : 'left to right'})', (
        tester,
      ) async {
        _setView(tester, const Size(1280, 800));
        await _open(
          tester,
          _reader(
            bridge: _ChromeBridge(unitCount: 5, rightToLeft: rightToLeft),
            initialPath: '/books/atlas.pdf',
          ),
        );
        await tester.pump(const Duration(milliseconds: 32));
        final track = find.byKey(const ValueKey('reader-progress-track'));
        Focus.of(tester.element(track)).requestFocus();
        await tester.pump();
        // The arrow toward the next page: left in a right-to-left book.
        final forward = rightToLeft
            ? LogicalKeyboardKey.arrowLeft
            : LogicalKeyboardKey.arrowRight;
        final backward = rightToLeft
            ? LogicalKeyboardKey.arrowRight
            : LogicalKeyboardKey.arrowLeft;
        // The track's semantics: what it shows, and what a step forward and
        // back would show.
        SemanticsProperties semantics() => tester
            .widget<Semantics>(
              find
                  .ancestor(
                    of: track,
                    matching: find.byWidgetPredicate(
                      (widget) =>
                          widget is Semantics &&
                          widget.properties.value != null,
                    ),
                  )
                  .first,
            )
            .properties;
        Future<void> step(LogicalKeyboardKey key) async {
          // A step announces beforehand the place it then shows.
          final predicted = key == forward
              ? semantics().increasedValue
              : semantics().decreasedValue;
          final shown = semantics().value;
          await tester.sendKeyEvent(key);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 32));
          await tester.pump(const Duration(milliseconds: 32));
          expect(semantics().value, predicted ?? shown);
        }

        // The status line, and the quiet line under the spread with it.
        Finder place(String text) => find.descendant(
          of: find.byKey(const ValueKey('reader-status-line')),
          matching: find.textContaining(text),
        );
        String folio() => tester
            .widget<Text>(find.byKey(const ValueKey('reader-folio')))
            .data!;

        expect(place('page 1 of 5'), findsOneWidget);
        expect(folio(), 'page 1 of 5');
        // On the desktop stage too, the line sits under the page.
        expect(
          tester.getRect(find.byKey(const ValueKey('reader-folio'))).top,
          greaterThanOrEqualTo(
            tester
                .getRect(find.byKey(const ValueKey('reader-page-paint')))
                .bottom,
          ),
        );
        await step(forward);
        expect(folio(), 'pages 2–3 of 5');
        expect(place('pages 2–3 of 5'), findsOneWidget);
        await step(forward);
        expect(place('pages 4–5 of 5'), findsOneWidget);
        await step(forward);
        expect(place('pages 4–5 of 5'), findsOneWidget);
        await step(backward);
        expect(place('pages 2–3 of 5'), findsOneWidget);
        await step(backward);
        expect(place('page 1 of 5'), findsOneWidget);
      });
    }

    testWidgets('one page reads a PDF a page at a time', (tester) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      final saved = <bool?>[];
      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: '/books/atlas.pdf',
          onDisplayChanged: (change) => saved.add(change.twoPages),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('reader-header-typography')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('reader-typography-one-page')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('33% · page 1 of 3'), findsOneWidget);
      // The choice is handed to the shell to save, once.
      expect(saved, [false]);
      await tester.tap(
        find.byKey(const ValueKey('reader-typography-one-page')),
      );
      await tester.pump();
      expect(saved, [false]);
    });

    for (final opened in FlutterPageTurn.values) {
      testWidgets(
        'Page turn opens on ${opened.name} and changes without layout',
        (tester) async {
          _setView(tester, const Size(1280, 800));
          final bridge = _ChromeBridge();
          final saved = <ReaderDisplayChange>[];
          await _open(
            tester,
            _reader(
              bridge: bridge,
              initialPath: '/books/atlas.pdf',
              settings: _epub.copyWith(pageTurn: opened),
              onDisplayChanged: saved.add,
            ),
          );
          await tester.tap(
            find.byKey(const ValueKey('reader-header-typography')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Page turn'), findsOneWidget);
          expect(find.text('Page animations'), findsNothing);
          final layouts = bridge.selectionLayouts.length;
          final pages = bridge.pageCalls;
          Future<void> choose(FlutterPageTurn turn) async {
            await tester.tap(
              find.byKey(ValueKey('reader-page-turn-${turn.name}')),
            );
            await tester.pumpAndSettle();
          }

          // The choice the book opened with is already chosen: nothing to save.
          await choose(opened);
          expect(saved, isEmpty);
          for (final turn in FlutterPageTurn.values.where((t) => t != opened)) {
            await choose(turn);
            expect(saved.last, (
              theme: null,
              fontSize: null,
              lineSpacing: null,
              twoPages: null,
              pageTurn: turn,
              progress: null,
              zonesHintDismissed: null,
            ));
          }
          expect(saved, hasLength(2));
          expect(bridge.selectionLayouts, hasLength(layouts));
          expect(bridge.pageCalls, pages);
        },
      );
    }

    testWidgets('the theme, text size and line spacing are handed over', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      final saved = <ReaderDisplayChange>[];
      await _open(tester, _reader(bridge: bridge, onDisplayChanged: saved.add));
      await tester.tap(find.byKey(const ValueKey('reader-header-typography')));
      await tester.pump();
      await tester.tap(find.text('Sepia'));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('reader-typography-font-increase')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('reader-typography-line-spacing-increase')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      expect(saved, hasLength(3));
      expect(saved[0], (
        theme: 'sepia',
        fontSize: null,
        lineSpacing: null,
        twoPages: null,
        pageTurn: null,
        progress: null,
        zonesHintDismissed: null,
      ));
      expect(saved[1].fontSize, greaterThan(18));
      expect((saved[1].theme, saved[1].lineSpacing), (null, null));
      expect(saved[2].lineSpacing, greaterThan(1.6));
      expect((saved[2].theme, saved[2].fontSize), (null, null));

      // The theme already chosen is not handed over again.
      await tester.tap(find.text('Sepia'));
      await tester.pump();
      expect(saved, hasLength(3));
    });

    testWidgets('a saved one-page setting opens a PDF on one page', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(
        tester,
        _reader(
          bridge: bridge,
          initialPath: '/books/atlas.pdf',
          settings: _epub.copyWith(twoPages: false),
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('67% · page 2 of 3'), findsOneWidget);
    });

    testWidgets('a disabled edge dispatches nothing', (tester) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge));
      final before = bridge.events.length;
      await tester.tap(
        find.byKey(const ValueKey('reader-edge-previous')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(bridge.events.length, before);
      expect(find.text('1% · page 1'), findsOneWidget);
    });

    testWidgets('reserves its columns invisibly without a document', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge(), initialPath: null));
      // The controls are hidden but their columns keep the width the document
      // state uses, so the content area does not change width when a document
      // arrives (and the open is laid out for the width it keeps).
      final reservedWidth = tester
          .getSize(find.byKey(const ValueKey('reader-edge-previous')))
          .width;
      expect(
        tester
            .widget<Visibility>(
              find
                  .ancestor(
                    of: find.byKey(const ValueKey('reader-edge-previous')),
                    matching: find.byType(Visibility),
                  )
                  .first,
            )
            .visible,
        isFalse,
      );

      await _open(tester, _reader(bridge: _ChromeBridge()));
      expect(
        tester
            .getSize(find.byKey(const ValueKey('reader-edge-previous')))
            .width,
        reservedWidth,
      );
    });

    testWidgets('is hidden in continuous mode', (tester) async {
      _setView(tester, const Size(1280, 800));
      await _open(
        tester,
        _reader(bridge: _ChromeBridge(), settings: _continuous),
      );
      expect(find.byKey(const ValueKey('reader-edge-previous')), findsNothing);
      expect(find.byKey(const ValueKey('reader-edge-next')), findsNothing);
    });
  });

  group('panel host', () {
    testWidgets('panels are mutually exclusive and Escape closes with focus '
        'return', (tester) async {
      _setView(tester, const Size(1280, 800));
      await _open(tester, _reader(bridge: _ChromeBridge()));

      await tester.tap(find.byKey(const ValueKey('reader-header-contents')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('reader-panel-contents')),
        findsOneWidget,
      );
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'reader panel');

      await tester.tap(find.byKey(const ValueKey('reader-header-typography')));
      await tester.pump();
      expect(find.byKey(const ValueKey('reader-panel-contents')), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-panel-typography')),
        findsOneWidget,
      );

      // The controller defers the panel focus request to the frame the panel
      // is built in; give it that frame before sending the key.
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'reader panel');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('reader-panel-typography')),
        findsNothing,
      );
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'reader typography',
      );
    });

    testWidgets('a popover floats over the page and the docked notes panel '
        'narrows the stage', (tester) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge));
      final before = tester.getRect(_documentArea);
      final stage = tester.getSize(find.byKey(const ValueKey('reader-stage')));

      await tester.tap(find.byKey(const ValueKey('reader-header-contents')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        tester.getRect(_documentArea),
        before,
        reason: 'the Contents popover does not lay the book out again',
      );

      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        tester.getSize(find.byKey(const ValueKey('reader-stage'))).width,
        stage.width - ShosaiTokens.sizePanelWidth,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('reader-panel-notes'))).width,
        ShosaiTokens.sizePanelWidth,
      );
    });

    testWidgets('an open modal disables the chrome until it closes', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge(books: harnessLibraryBooks());
      await _open(tester, _reader(bridge: bridge, initialBookId: 1));
      expect(_button(tester, 'reader-header-typography').enabled, isTrue);

      // The page note action opens the controller-owned modal through
      // a rendered control (contract §3.1 `modalEffect`).
      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await tester.tap(find.byKey(const ValueKey('reader-notes-add-page')));
      await tester.pumpAndSettle();
      expect(find.byType(ShadDialog), findsOneWidget);
      expect(
        _button(tester, 'reader-header-typography').enabled,
        isFalse,
        reason: 'the header gates on the open modal',
      );
      expect(_button(tester, 'reader-header-contents').enabled, isFalse);

      await tester.tap(find.widgetWithText(ShadButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(ShadDialog), findsNothing);
      expect(
        _button(tester, 'reader-header-typography').enabled,
        isTrue,
        reason: 'the modal slot is cleared when the dialog closes',
      );
    });

    testWidgets('the docked notes panel keeps edge navigation beside it', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge));
      final edges = tester.getSize(
        find.byKey(const ValueKey('reader-edge-previous')),
      );
      expect(edges.width, greaterThan(0));

      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await tester.pump(const Duration(milliseconds: 32));

      // The stage keeps its page and both page-turn margins beside the panel.
      final panel = tester.getRect(
        find.byKey(const ValueKey('reader-panel-notes')),
      );
      expect(
        find.byKey(const ValueKey('reader-edge-previous')),
        findsOneWidget,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('reader-edge-next'))).right,
        lessThanOrEqualTo(panel.left),
      );
      expect(tester.getRect(_documentArea).right, lessThan(panel.left));
    });

    testWidgets('a long page note stays inside the notes panel', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge(books: harnessLibraryBooks())
        ..placeNotes.add(
          FlutterNote(
            id: 'note-1',
            kind: FlutterNoteKind.page,
            unit: BigInt.zero,
            resolution: FlutterAnnotationResolution.exact,
            body:
                'A deliberately long saved note that cannot fit the bounded '
                'panel row without ellipsizing, repeated for good measure',
            modifiedAt: '2026-09-20T00:00:00Z',
          ),
        );
      await _open(tester, _reader(bridge: bridge, initialBookId: 1));

      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      // No overflow: the note card keeps the note inside the panel (the note
      // paragraph ellipsizes).
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('A deliberately long saved note'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-place-note-note-1')),
        findsOneWidget,
      );
      final panel = tester.getRect(
        find.byKey(const ValueKey('reader-panel-notes')),
      );
      final row = tester.getRect(
        find.textContaining('A deliberately long saved note'),
      );
      expect(row.left, greaterThanOrEqualTo(panel.left - 0.5));
      expect(row.right, lessThanOrEqualTo(panel.right + 0.5));

      // The same holds at compact width and 200 % text.
      tester.view.physicalSize = const Size(390, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('A deliberately long saved note'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-place-note-note-1')),
        findsOneWidget,
      );
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    testWidgets('an orphaned page note does not open its old place', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge(books: harnessLibraryBooks());
      for (final (id, resolution) in [
        ('found', FlutterAnnotationResolution.recovered),
        ('lost', FlutterAnnotationResolution.orphaned),
      ]) {
        bridge.placeNotes.add(
          FlutterNote(
            id: id,
            kind: FlutterNoteKind.page,
            unit: BigInt.zero,
            resolution: resolution,
            body: id,
            modifiedAt: '2026-09-20T00:00:00Z',
          ),
        );
      }
      await _open(tester, _reader(bridge: bridge, initialBookId: 1));

      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      // The lost note's card opens its editor instead of its old place.
      await tester.tap(
        find.byKey(const ValueKey('reader-place-note-lost-open')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('reader-note-edit-field')),
        findsOneWidget,
      );
      expect(find.textContaining('Page note — '), findsNWidgets(2));
    });

    testWidgets('a resize keeps focus in the open panel', (tester) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge));
      await tester.tap(find.byKey(const ValueKey('reader-header-typography')));
      await tester.pump();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'reader panel');

      // A passive relayout invalidation must not steal focus from the panel.
      tester.view.physicalSize = const Size(1000, 800);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'reader panel');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('reader-panel-typography')),
        findsNothing,
      );
    });
  });

  group('semantics', () {
    testWidgets('named chrome controls keep a gated activation action', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge();
      await _open(tester, _reader(bridge: bridge));

      for (final key in const [..._headerActions, 'reader-edge-next']) {
        expect(
          _hasTapAction(tester, key),
          isTrue,
          reason: '$key must be activatable by a screen reader',
        );
      }

      // Activating the semantic action runs the control's intent.
      final notes = tester.getSemantics(
        find.byKey(const ValueKey('reader-header-notes')),
      );
      // The semantics owner that owns the rendered tree (`RenderView.owner`),
      // the same one the semantics finders use.
      tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
        notes.id,
        SemanticsAction.tap,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('reader-panel-notes')), findsOneWidget);

      // A rendered but disabled control has no activation action.
      expect(
        _hasTapAction(tester, 'reader-edge-previous'),
        isFalse,
        reason: 'the previous edge is disabled on the first unit',
      );

      // A disabled header action is not activatable either.
      await _open(tester, _reader(bridge: _ChromeBridge(hangOpen: true)));
      expect(
        _hasTapAction(tester, 'reader-header-contents'),
        isFalse,
        reason: 'a disabled header action must not be activatable',
      );
      semantics.dispose();
    });
  });

  group('annotation focus', () {
    testWidgets('activation leaves the surface shortcuts working', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      final bridge = _ChromeBridge()
        ..annotations = [
          FlutterAnnotation(
            id: 'one',
            unit: BigInt.zero,
            resolution: FlutterAnnotationResolution.exact,
            textRange: FlutterAnnotationTextRange(
              start: BigInt.one,
              end: BigInt.from(3),
            ),
            color: FlutterHighlightColor.yellow,
          ),
        ];
      await _open(tester, _reader(bridge: bridge));
      await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('reader-annotation-one-open')),
      );
      await tester.pump();
      // The controller explicitly returns focus to the surface after
      // navigation, so a surface-only shortcut reaches the selection.
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'reader surface');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const ValueKey('selection-actions')), findsNothing);
    });
  });

  group('layout failure chrome', () {
    testWidgets('a failed layout is reported as a layout failure', (
      tester,
    ) async {
      _setView(tester, const Size(1280, 800));
      // The next page fails while it is rendered ahead too, so the turn
      // renders it again itself.
      final bridge = _ChromeBridge()..failRenderPage = 1;
      await _open(
        tester,
        _reader(bridge: bridge, initialPath: '/books/atlas.pdf'),
      );

      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      bridge.failRenderPage = null;

      // The structured failure has localized guidance and is not labelled as a
      // selection problem.
      final error = find.byKey(const ValueKey('reader-relayout-error'));
      expect(error, findsOneWidget);
      expect(
        find.textContaining(
          'The operation is no longer available. Reopen the book and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Selection unavailable'), findsNothing);

      // The failure is transient: the committed content stays and a retry
      // clears it.
      await revealReaderChrome(tester);
      await tester.tap(find.byKey(const ValueKey('reader-edge-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(error, findsNothing);
    });
  });

  group('opening and failure chrome', () {
    testWidgets('an open failure shows a live-region alert with retry', (
      tester,
    ) async {
      _setView(tester, const Size(900, 700));
      final bridge = _ChromeBridge(failOpen: true);
      await _open(tester, _reader(bridge: bridge));

      expect(find.byKey(const ValueKey('reader-open-error')), findsOneWidget);
      expect(find.textContaining('could not be found'), findsOneWidget);
      expect(_button(tester, 'reader-open-error-retry').enabled, isTrue);
      await tester.tap(find.byKey(const ValueKey('reader-open-error-retry')));
      await tester.pump();
      expect(find.byKey(const ValueKey('reader-open-error')), findsOneWidget);
    });

    testWidgets('the open failure alert starts below the status bar', (
      tester,
    ) async {
      _setView(tester, const Size(400, 800));
      tester.view.padding = const FakeViewPadding(top: 48);
      final bridge = _ChromeBridge(failOpen: true);
      await _open(tester, _reader(bridge: bridge));

      final alert = find.byKey(const ValueKey('reader-open-error'));
      expect(tester.getTopLeft(alert).dy, 48);
      // The toolbar below it does not pad for the bar a second time.
      final header = find.byKey(const ValueKey('reader-header'));
      expect(tester.getTopLeft(header).dy, tester.getBottomLeft(alert).dy);
    });
  });

  testWidgets('T200 leaves the document font size unchanged', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final bridge = _ChromeBridge();
    await _open(
      tester,
      _reader(
        bridge: bridge,
        settings: const FlutterReaderSettings(
          continuous: false,
          theme: 'light',
          epubFontSize: 24,
          epubLineSpacing: 1.6,
          pdfZoom: 0,
        ),
      ),
    );
    // The interface scale must never scale the document font: the book text
    // is set at the reader preference (24), never the 200% value (48).
    final page = await _paintedEpubPage(tester);
    final blocks = [
      for (final slice in page.page.slices.whereType<TextPageSlice>())
        slice.block.text!,
    ];
    expect(blocks, isNotEmpty);
    final sizes = <double?>{};
    for (final block in blocks) {
      expect(block.painter.textScaler, TextScaler.noScaling);
      block.painter.text!.visitChildren((span) {
        if (span is TextSpan && span.text != null) {
          sizes.add(span.style?.fontSize);
        }
        return true;
      });
    }
    expect(sizes, {24});
  });

  testWidgets('a pending annotation write cannot strand a swipe curl', (
    tester,
  ) async {
    _setView(tester, const Size(1280, 800));
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final bridge = _GatedUpdateBridge(gate.future)
      ..annotations = [
        FlutterAnnotation(
          id: 'one',
          unit: BigInt.zero,
          resolution: FlutterAnnotationResolution.exact,
          color: FlutterHighlightColor.yellow,
        ),
      ];
    await _open(
      tester,
      _reader(
        bridge: bridge,
        initialPath: '/books/atlas.pdf',
        initialBookId: 3,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('reader-annotation-one-actions')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change color').last);
    await tester.pumpAndSettle();
    expect(bridge.updatedIds, ['one']);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    expect(bridge.savedReadingStates, isNotEmpty);
    final saves = bridge.savedReadingStates.length;
    await tester.fling(surface, const Offset(-200, 0), 1000);
    await tester.pumpAndSettle();
    expect(_pagePainter(tester).currentUnit, 0);
    expect(find.byKey(const ValueKey('reader-page-curl')), findsNothing);
    expect(bridge.savedReadingStates.length, saves);

    gate.complete();
    await tester.pumpAndSettle();
    await tester.fling(surface, const Offset(-200, 0), 1000);
    await tester.pumpAndSettle();
    expect(_pagePainter(tester).currentUnit, 1);
    expect(bridge.savedReadingStates.last.unit.toInt(), 1);
    expect(find.byKey(const ValueKey('reader-page-curl')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('a highlight save the reader turns down keeps the draft', () async {
    FlutterAnnotation highlight(String id) => FlutterAnnotation(
      id: id,
      unit: BigInt.zero,
      resolution: FlutterAnnotationResolution.exact,
      textRange: FlutterAnnotationTextRange(
        start: BigInt.one,
        end: BigInt.from(3),
      ),
      color: FlutterHighlightColor.yellow,
    );
    final gate = Completer<void>();
    final bridge = _GatedUpdateBridge(gate.future)
      ..annotations = [highlight('one'), highlight('two')];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required int width, required int height}) async =>
          _testImage(),
    );
    addTearDown(controller.dispose);
    controller.dispatch(const ReaderOpenRequested('/books/x.pdf', bookId: 3));
    await pumpEventQueue();
    controller.dispatch(
      const ReaderNoteEditStarted('reader-annotation-one', 'Draft'),
    );

    // Another highlight's write holds the reader; this save is turned down.
    controller.dispatch(
      const ReaderAnnotationUpdated('two', FlutterHighlightColor.green, null),
    );
    controller.dispatch(const ReaderAnnotationNoteSaved('one', 'Draft'));
    await pumpEventQueue();
    expect(bridge.updatedIds, ['two']);
    expect(controller.model.noteEdit?.text, 'Draft');

    gate.complete();
    await pumpEventQueue();
    controller.dispatch(const ReaderAnnotationNoteSaved('one', 'Draft'));
    await pumpEventQueue();
    expect(bridge.updatedIds, ['two', 'one']);
    expect(controller.model.noteEdit, isNull);
  });

  test('an in-place edit ends when its note is gone', () async {
    FlutterNote note(String id) => FlutterNote(
      id: id,
      kind: FlutterNoteKind.book,
      resolution: FlutterAnnotationResolution.exact,
      body: id,
      modifiedAt: '2026-09-20T00:00:00Z',
    );
    final bridge = _ChromeBridge(books: harnessLibraryBooks())
      ..placeNotes.addAll([note('a'), note('b'), note('c')]);
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required int width, required int height}) async =>
          _testImage(),
    );
    addTearDown(controller.dispose);
    controller.dispatch(const ReaderOpenRequested('/books/x.pdf', bookId: 3));
    await pumpEventQueue();
    controller.dispatch(
      const ReaderNoteEditStarted('reader-place-note-a', 'Draft'),
    );

    // Another note's delete leaves the edit alone.
    controller.dispatch(const ReaderNoteDeleted('b'));
    await pumpEventQueue();
    expect(controller.model.noteEdit?.text, 'Draft');

    // A listing without the note ends it.
    bridge.placeNotes.removeWhere((item) => item.id == 'a');
    controller.dispatch(const ReaderNoteDeleted('c'));
    await pumpEventQueue();
    expect(controller.model.notes.map((item) => item.id), isNot(contains('a')));
    expect(controller.model.noteEdit, isNull);
  });

  test('a stale editor completion cannot clear a newer editor slot', () async {
    final bridge = _ChromeBridge(books: harnessLibraryBooks())
      ..annotations = [
        FlutterAnnotation(
          id: 'one',
          unit: BigInt.zero,
          resolution: FlutterAnnotationResolution.exact,
          textRange: FlutterAnnotationTextRange(
            start: BigInt.one,
            end: BigInt.from(3),
          ),
          color: FlutterHighlightColor.yellow,
        ),
      ];
    final annotationEditors = <Completer<String?>>[];
    final placeEditors = <Completer<String?>>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required int width, required int height}) async =>
          _testImage(),
      noteEditor: (_) {
        final completer = Completer<String?>();
        annotationEditors.add(completer);
        return completer.future;
      },
      placeNoteEditor: (_) {
        final completer = Completer<String?>();
        placeEditors.add(completer);
        return completer.future;
      },
      noteEditorCanceller: () {},
    );
    addTearDown(controller.dispose);
    controller.dispatch(const ReaderOpenRequested('/books/x.pdf', bookId: 3));
    await pumpEventQueue();
    expect(controller.model.document, isNotNull);
    expect(controller.model.annotations, isNotEmpty);

    // Annotation editors count with `_noteRevision`: the first is revision 1
    // (completed), the second is revision 2 and stays pending.
    controller.dispatch(const ReaderAnnotationNoteRequested('one'));
    expect(annotationEditors, hasLength(1));
    annotationEditors.first.complete('first');
    await pumpEventQueue();
    controller.dispatch(const ReaderAnnotationNoteRequested('one'));
    expect(annotationEditors, hasLength(2));

    // Suspension clears the owner and advances both counters; the next page
    // note editor counts with `_notesRevision`, which can collide with the
    // pending annotation editor's revision (`_noteRevision`).
    controller.dispatch(const ReaderSuspended());
    await pumpEventQueue();
    expect(controller.model.modalEffect, isNull);
    controller.dispatch(const ReaderResumed());
    await pumpEventQueue();

    controller.dispatch(const ReaderPageNoteRequested());
    expect(placeEditors, hasLength(1));
    expect(controller.model.modalEffect, ReaderModalEffect.placeNote);

    // The stale annotation editor finishing must not clear the newer note
    // slot: ownership is the token, not the colliding revision.
    annotationEditors.last.complete('stale');
    await pumpEventQueue();
    expect(
      controller.model.modalEffect,
      ReaderModalEffect.placeNote,
      reason: 'the replacement dialog still owns the modal slot',
    );

    // The replacement is still owned: suspending cancels it and clears it.
    controller.dispatch(const ReaderSuspended());
    await pumpEventQueue();
    expect(controller.model.modalEffect, isNull);
    for (final pending in placeEditors.where((e) => !e.isCompleted)) {
      pending.complete(null);
    }
  });

  test(
    'the modal slot is published, cleared on cancel and stale-safe',
    () async {
      final bridge = _ChromeBridge(books: harnessLibraryBooks());
      final editors = <Completer<String?>>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required int width, required int height}) async =>
            _testImage(),
        placeNoteEditor: (_) {
          final completer = Completer<String?>();
          editors.add(completer);
          return completer.future;
        },
        noteEditorCanceller: () {},
      );
      addTearDown(controller.dispose);
      controller.dispatch(
        const ReaderOpenRequested('/books/x.epub', bookId: 1),
      );
      await pumpEventQueue();
      expect(controller.model.document, isNotNull);

      // Acquisition publishes the owned slot before the adapter starts.
      controller.dispatch(const ReaderPageNoteRequested());
      expect(editors, hasLength(1));
      expect(controller.model.modalEffect, ReaderModalEffect.placeNote);

      // A relayout while the dialog is open must not clear or replace it.
      controller.dispatch(
        const ReaderViewportChanged(
          ReaderLayout(scale: 1, width: 800, lineSpacing: 1.5),
        ),
      );
      expect(controller.model.modalEffect, ReaderModalEffect.placeNote);

      // Suspending cancels the dialog and clears the slot (owner-checked).
      controller.dispatch(const ReaderSuspended());
      await pumpEventQueue();
      expect(controller.model.modalEffect, isNull);

      // A stale completion cannot resurrect the slot.
      editors.single.complete('late note');
      await pumpEventQueue();
      expect(controller.model.modalEffect, isNull);
    },
  );

  test(
    'a throwing highlight transition still releases the EPUB load',
    () async {
      final bridge = _ChromeBridge();
      final highlights = Completer<List<FlutterAnnotation>>();
      bridge.annotationListCompleters.add(highlights);
      final errors = <Object>[];
      late ReaderController controller;
      await runZonedGuarded(() async {
        controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required int width, required int height}) async =>
              _testImage(),
          // Deriving the model the loaded list drives throws.
          progressSource: (model) => model.annotations.isNotEmpty
              ? throw StateError('progress failed')
              : const ReaderProgressPresentation(kind: ReaderProgressKind.none),
        );
        controller.dispatch(
          const ReaderOpenRequested('/books/slow-rivers.epub'),
        );
        await pumpEventQueue();
        controller.dispatch(
          const ReaderViewportChanged(
            ReaderLayout(scale: 1, width: 600, fontSize: 18),
            height: 800,
          ),
        );
        for (
          var i = 0;
          i < 200 && bridge.annotationListCompleters.isNotEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        expect(bridge.annotationListCompleters, isEmpty);
        highlights.complete([
          FlutterAnnotation(
            id: 'saved',
            unit: BigInt.zero,
            resolution: FlutterAnnotationResolution.exact,
            textRange: FlutterAnnotationTextRange(
              start: BigInt.one,
              end: BigInt.from(3),
            ),
            color: FlutterHighlightColor.green,
          ),
        ]);
        await pumpEventQueue();
      }, (error, _) => errors.add(error));

      expect(errors.whereType<StateError>(), isNotEmpty);
      controller.dispose();
      await pumpEventQueue();
      expect(bridge.isDisposed, isTrue, reason: 'the load released its token');
    },
  );

  test(
    'closing the search cancels an in-flight search and drops results',
    () async {
      final bridge = _ChromeBridge();
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required int width, required int height}) async =>
            _testImage(),
      );
      addTearDown(controller.dispose);
      controller.dispatch(const ReaderOpenRequested('/books/slow-rivers.epub'));
      await pumpEventQueue();
      expect(controller.model.document, isNotNull);

      controller.dispatch(const ReaderSearchToggled());
      expect(controller.model.searchOpen, isTrue);
      controller.dispatch(const ReaderSearchRequested('river'));
      expect(controller.model.searchBusy, isTrue);
      expect(bridge.searchCompletions, hasLength(1));

      // Closing the search cancels the query; the stale completion cannot
      // publish results afterwards.
      controller.dispatch(const ReaderSearchToggled());
      expect(controller.model.searchOpen, isFalse);
      expect(controller.model.searchBusy, isFalse);
      bridge.searchCompletions.single.complete([
        FlutterSearchMatch(
          unit: BigInt.zero,
          offset: BigInt.zero,
          length: BigInt.one,
          context: 'river',
        ),
      ]);
      await pumpEventQueue();
      expect(controller.model.searchResults, isEmpty);
    },
  );
}

/// Pushes [reader] onto the navigator so the reader can leave it.
class _PushHost extends StatefulWidget {
  const _PushHost({required this.child, required this.reader});

  final Widget child;
  final Widget reader;

  @override
  State<_PushHost> createState() => _PushHostState();
}

class _PushHostState extends State<_PushHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => widget.reader));
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A reader host that owns a bridge for the pushed-route test.
class _ReaderHost extends StatelessWidget {
  const _ReaderHost({required this.bridge});

  final HarnessBridge bridge;

  @override
  Widget build(BuildContext context) => ReaderScreen(
    bridge: bridge,
    initialPath: '/books/slow-rivers.epub',
    initialSettings: _epub,
  );
}
