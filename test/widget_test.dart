import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_flutter/main.dart';
import 'package:shosai_epub/shosai_epub.dart' show EpubBook;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/theme_tokens.dart';
import 'package:shosai_flutter/reader/controller.dart'
    show ReaderTypographyChanged;

import 'support/bridge_pdf_engine.dart';
import 'support/bridge_records.dart';
import 'support/production_shell_harness.dart'
    show dismissReaderZonesHint, revealReaderChrome;

final _documentHandle = FlutterDocumentHandle(
  registry: BigInt.one,
  id: BigInt.one,
);
final _bufferHandle = FlutterBufferHandle(registry: BigInt.one, id: BigInt.one);

void main() {
  testWidgets('application does not publish a desktop window title', (
    tester,
  ) async {
    final bridge = _FakeBridge();
    await tester.pumpWidget(ShosaiApp(bridge: bridge));
    await tester.pump();

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.title, isEmpty);
    expect(app.onGenerateTitle, isNull);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('process restoration reopens the persisted document locator', (
    tester,
  ) async {
    final bridges = <_FakeBridge>[];
    FlutterBridge bridgeFactory() {
      final bridge = _FakeBridge();
      bridges.add(bridge);
      return bridge;
    }

    await tester.pumpWidget(
      MaterialApp(
        restorationScopeId: 'test',
        home: ReaderScreen(debugPathEntry: true, bridgeFactory: bridgeFactory),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pump();
    expect(bridges, hasLength(1));
    expect(bridges.single.openRequests, hasLength(1));

    await tester.restartAndRestore();
    await tester.pump();

    expect(bridges, hasLength(2));
    expect(bridges.last.openRequests, hasLength(1));
    expect(bridges.last.openRequests.single.pathKey, '/tmp/book.epub');
    expect(
      tester.widget<ShadInput>(find.byType(ShadInput)).controller!.text,
      '/tmp/book.epub',
    );

    await tester.pumpWidget(const SizedBox());
    for (final bridge in bridges) {
      bridge.openCompleter.completeError(
        const FlutterBridgeError(
          kind: FlutterBridgeErrorKind.cancelled,
          message: 'cancelled',
        ),
      );
    }
    await Future.wait(bridges.map((bridge) => bridge.disposed.future));
  });

  testWidgets('welcome panel describes the path entry', (tester) async {
    await tester.pumpWidget(
      const ShosaiShell(home: Scaffold(body: WelcomePanel())),
    );

    expect(find.textContaining('local document path'), findsOneWidget);
  });

  test('page colors retain strong content contrast in dark mode', () {
    final colors = pageColors('dark');
    expect(
      ThemeData.estimateBrightnessForColor(colors.background),
      isNot(ThemeData.estimateBrightnessForColor(colors.foreground)),
    );
  });

  test('desktop platforms use explicit selection announcements', () {
    expect(usesExplicitSelectionAnnouncements(TargetPlatform.linux), isTrue);
    expect(usesExplicitSelectionAnnouncements(TargetPlatform.macOS), isTrue);
    expect(usesExplicitSelectionAnnouncements(TargetPlatform.windows), isTrue);
    expect(usesExplicitSelectionAnnouncements(TargetPlatform.android), isFalse);
    expect(usesExplicitSelectionAnnouncements(TargetPlatform.iOS), isFalse);
  });

  test('page image source uses non-unit raster pixel dimensions', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    final image = await picture.toImage(4, 2);
    try {
      expect(pageImageSource(image), const Rect.fromLTWH(0, 0, 4, 2));
    } finally {
      image.dispose();
      picture.dispose();
    }
  });

  test(
    'geometry-only PDF annotations paint their persisted rectangles',
    () async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final annotation = FlutterAnnotation(
        id: 'geometry',
        unit: BigInt.zero,
        resolution: FlutterAnnotationResolution.exact,
        rectangles: const [
          FlutterSelectionRect(left: 10, top: 10, right: 20, bottom: 20),
        ],
        color: FlutterHighlightColor.yellow,
      );
      PagePainter(
        image: null,
        surface: FlutterSelectionSurface(
          width: 100,
          height: 100,
          text: '',
          copyEligible: false,
          endpoints: const [],
          graphemeBoundaries: Uint32List(0),
          wordBoundaries: Uint32List(0),
          visualLines: const [],
        ),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        format: FlutterBookFormat.pdf,
        anchor: null,
        focus: null,
        savedSelections: const [],
        annotations: [
          annotation,
          FlutterAnnotation(
            id: 'other-page',
            unit: BigInt.one,
            resolution: FlutterAnnotationResolution.exact,
            rectangles: const [
              FlutterSelectionRect(left: 30, top: 30, right: 40, bottom: 40),
            ],
            color: FlutterHighlightColor.yellow,
          ),
        ],
      ).paint(canvas, const Size(100, 100));
      final image = await recorder.endRecording().toImage(100, 100);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final offset = (15 * 100 + 15) * 4;
      expect(bytes, isNotNull);
      final pixels = bytes!;
      expect([
        for (var channel = 0; channel < 3; channel += 1)
          pixels.getUint8(offset + channel),
      ], isNot(everyElement(255)));
      final otherPageOffset = (35 * 100 + 35) * 4;
      expect([
        for (var channel = 0; channel < 3; channel += 1)
          pixels.getUint8(otherPageOffset + channel),
      ], everyElement(255));
      image.dispose();
    },
  );

  test('temporary selection has a non-color outline', () async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    PagePainter(
      image: null,
      surface: FlutterSelectionSurface(
        width: 40,
        height: 40,
        text: 'x',
        copyEligible: true,
        endpoints: [
          FlutterSelectionEndpoint(
            offset: BigInt.zero,
            rangeStart: BigInt.zero,
            rangeEnd: BigInt.one,
            rect: const FlutterSelectionRect(
              left: 10,
              top: 10,
              right: 30,
              bottom: 30,
            ),
          ),
        ],
        graphemeBoundaries: Uint32List.fromList([0, 1]),
        wordBoundaries: Uint32List.fromList([0, 1]),
        visualLines: const [],
      ),
      backgroundColor: Colors.white,
      foregroundColor: Colors.black,
      format: FlutterBookFormat.pdf,
      anchor: 0,
      focus: 1,
      savedSelections: const [],
      annotations: const [],
    ).paint(canvas, const Size(40, 40));
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(40, 40);
      try {
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        expect(bytes, isNotNull);
        List<int> pixel(int x, int y) => [
          for (var channel = 0; channel < 3; channel += 1)
            bytes!.getUint8((y * 40 + x) * 4 + channel),
        ];
        expect(pixel(10, 20), isNot(pixel(20, 20)));
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  });

  test('reader model recursively freezes collection inputs and copies', () {
    final endpoints = <FlutterSelectionEndpoint>[
      FlutterSelectionEndpoint(
        offset: BigInt.zero,
        rangeStart: BigInt.zero,
        rangeEnd: BigInt.one,
        rect: const FlutterSelectionRect(left: 0, top: 0, right: 1, bottom: 1),
      ),
    ];
    final rectangles = <FlutterSelectionRect>[
      const FlutterSelectionRect(left: 0, top: 0, right: 1, bottom: 1),
    ];
    final annotations = <FlutterAnnotation>[
      FlutterAnnotation(
        id: 'one',
        unit: BigInt.zero,
        resolution: FlutterAnnotationResolution.exact,
        rectangles: rectangles,
        color: FlutterHighlightColor.yellow,
      ),
    ];
    final selections = <ReaderSelection>[const ReaderSelection(0, 1)];
    final operations = <String>{'write'};
    final carets = <FlutterSelectionCaret>[
      FlutterSelectionCaret(
        offset: BigInt.zero,
        x: 0,
        alongLine: 0,
        vertical: false,
        top: 0,
        bottom: 1,
      ),
    ];
    final lines = <FlutterSelectionVisualLine>[
      FlutterSelectionVisualLine(carets: carets),
    ];
    final model = ReaderModel(
      selectionSurface: FlutterSelectionSurface(
        width: 1,
        height: 1,
        text: 'a',
        copyEligible: true,
        endpoints: endpoints,
        graphemeBoundaries: Uint32List.fromList([0, 1]),
        wordBoundaries: Uint32List.fromList([0, 1]),
        visualLines: lines,
      ),
      annotations: annotations,
      savedSelections: selections,
      annotationOperations: operations,
    );
    endpoints.clear();
    carets.clear();
    lines.clear();
    rectangles.clear();
    annotations.clear();
    selections.clear();
    operations.clear();

    expect(model.selectionSurface!.endpoints, hasLength(1));
    expect(model.annotations, hasLength(1));
    expect(model.annotations.single.rectangles, hasLength(1));
    expect(model.savedSelections, hasLength(1));
    expect(model.annotationOperations, {'write'});
    expect(
      () => model.selectionSurface!.endpoints.clear(),
      throwsUnsupportedError,
    );
    expect(
      () => model.selectionSurface!.graphemeBoundaries[0] = 1,
      throwsUnsupportedError,
    );
    expect(
      () => model.selectionSurface!.wordBoundaries[0] = 1,
      throwsUnsupportedError,
    );
    expect(model.selectionSurface!.visualLines.single.carets, hasLength(1));
    expect(
      () => model.selectionSurface!.visualLines.clear(),
      throwsUnsupportedError,
    );
    expect(
      () => model.selectionSurface!.visualLines.single.carets.clear(),
      throwsUnsupportedError,
    );
    expect(() => model.annotations.clear(), throwsUnsupportedError);
    expect(
      () => model.annotations.single.rectangles!.clear(),
      throwsUnsupportedError,
    );
    expect(() => model.savedSelections.clear(), throwsUnsupportedError);
    expect(() => model.annotationOperations.clear(), throwsUnsupportedError);
    final copy = model.copyWith();
    expect(copy.selectionSurface, same(model.selectionSurface));
    expect(copy.annotations.single, same(model.annotations.single));
    expect(
      () => copy.selectionSurface!.endpoints.clear(),
      throwsUnsupportedError,
    );
    expect(() => copy.annotations.clear(), throwsUnsupportedError);
  });

  test(
    'selection announcements follow distinct controller state changes',
    () async {
      final bridge = _ControlledBridge();
      final announcements = <String>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        selectionAnnouncer: (description) async =>
            announcements.add(description),
      );
      await _openControlled(controller, bridge, '/tmp/book.epub');
      expect(announcements, isEmpty);

      controller.dispatch(
        const ReaderSelectionKeyboardExtended(
          ReaderSelectionMovement.nextGrapheme,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(announcements, ['Selected text: e']);

      controller.dispatch(const ReaderSelectionActionsRequested());
      await Future<void>.delayed(Duration.zero);
      expect(announcements, ['Selected text: e']);

      bridge.failCancellationCreation = true;
      controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
      await Future<void>.delayed(Duration.zero);
      expect(announcements, ['Selected text: e', 'No text selected']);
      expect(controller.model.document, isNull);
      expect(
        controller.model.error,
        'The operation is no longer available. Reopen the book and try again.',
      );
      controller.dispatch(const ReaderSelectionCancelled());
      await Future<void>.delayed(Duration.zero);
      expect(announcements, ['Selected text: e', 'No text selected']);

      controller.dispose();
      controller.dispatch(
        const ReaderSelectionKeyboardExtended(
          ReaderSelectionMovement.nextGrapheme,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(announcements, ['Selected text: e', 'No text selected']);
      await bridge.disposed.future;
    },
  );
  testWidgets('disposal waits for an in-flight open to release its handles', (
    tester,
  ) async {
    final bridge = _FakeBridge();
    await tester.pumpWidget(
      MaterialApp(home: ReaderScreen(debugPathEntry: true, bridge: bridge)),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pump();

    await tester.pumpWidget(const SizedBox());
    bridge.openCompleter.complete(
      FlutterDocumentSummary(
        handle: _documentHandle,
        format: FlutterBookFormat.pdf,
        logicalUnitCount: BigInt.one,
      ),
    );
    await bridge.disposed.future;

    expect(tester.takeException(), isNull);
    expect(bridge.releasedDocuments, [_documentHandle]);
    expect(bridge.disposeCount, 1);
    expect(bridge.events, ['cancel', 'document', 'cancellation', 'dispose']);
  });

  testWidgets('disposal prevents stale render decoding and orders cleanup', (
    tester,
  ) async {
    final bridge = _FakeBridge(pixels: Uint8List.fromList([255, 64, 0, 128]))
      ..completeOpen(FlutterBookFormat.pdf);
    var decodeCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) {
            decodeCalls += 1;
            return _testImage();
          },
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.pdf');
    await tester.tap(find.text('Open document'));
    await tester.pump();
    await bridge.renderStarted.future;

    await tester.pumpWidget(const SizedBox());
    bridge.renderCompleter.complete(
      FlutterRenderedBuffer(
        handle: _bufferHandle,
        width: 1,
        height: 1,
        byteLen: BigInt.from(4),
      ),
    );
    await bridge.disposed.future;

    expect(tester.takeException(), isNull);
    expect(decodeCalls, 0);
    expect(bridge.releasedDocuments, [_documentHandle]);
    expect(bridge.releasedCancellations, [BigInt.two, BigInt.one]);
    expect(bridge.disposeCount, 1);
    expect(bridge.events, [
      'cancellation', // Notes read completed while the first render waited.
      'cancel',
      'buffer',
      'cancellation',
      'document',
      'dispose',
    ]);
  });

  testWidgets('disposal waits for cleanup after an in-flight error', (
    tester,
  ) async {
    final bridge = _FakeBridge();
    await tester.pumpWidget(
      MaterialApp(home: ReaderScreen(debugPathEntry: true, bridge: bridge)),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.pdf');
    await tester.tap(find.text('Open document'));
    await tester.pump();

    await tester.pumpWidget(const SizedBox());
    bridge.openCompleter.completeError(
      const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.cancelled,
        message: 'cancelled',
      ),
    );
    await bridge.disposed.future;

    expect(tester.takeException(), isNull);
    expect(bridge.releasedCancellations, [BigInt.one]);
    expect(bridge.disposeCount, 1);
    expect(bridge.events, ['cancel', 'cancellation', 'dispose']);
  });

  testWidgets('disposal does not start PDF decoding after render completes', (
    tester,
  ) async {
    final bridge = _FakeBridge()..completeOpen(FlutterBookFormat.pdf);
    var decodeCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) {
            decodeCalls += 1;
            return _testImage();
          },
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.pdf');
    await tester.tap(find.text('Open document'));
    await tester.pump();
    await bridge.renderStarted.future;

    await tester.pumpWidget(const SizedBox());
    bridge.renderCompleter.complete(
      FlutterRenderedBuffer(
        handle: _bufferHandle,
        width: 1,
        height: 1,
        byteLen: BigInt.from(4),
      ),
    );
    await bridge.disposed.future;

    expect(tester.takeException(), isNull);
    expect(decodeCalls, 0);
    expect(bridge.releasedBuffers, [_bufferHandle]);
    expect(bridge.releasedDocuments, [_documentHandle]);
    expect(bridge.releasedCancellations, [BigInt.two, BigInt.one]);
    expect(bridge.disposeCount, 1);
    expect(bridge.events, [
      'cancellation', // Notes read completed while the first render waited.
      'cancel',
      'buffer',
      'cancellation',
      'document',
      'dispose',
    ]);
  });

  for (final disposedDuringDecode in [false, true]) {
    for (final decodeFails in [false, true]) {
      // The PDF engine owns the rendered pixels: the bridge buffer behind the
      // fake engine is copied and released before the decoder runs, and the
      // decode outcome cannot change that ownership.
      test(
        'PDF render pixels are engine-owned through ${disposedDuringDecode ? 'disposed ' : ''}${decodeFails ? 'failed' : 'successful'} decoding',
        () async {
          final bridge = _FakeBridge()..completeOpen(FlutterBookFormat.pdf);
          final decoded = Completer<ui.Image>();
          final decodeStarted = Completer<void>();
          final controller = ReaderController(
            bridge: bridge,
            decoder: (pixels, {required width, required height}) {
              decodeStarted.complete();
              return decoded.future;
            },
          );
          controller.dispatch(const ReaderOpenRequested('/tmp/book.pdf'));
          await bridge.renderStarted.future;
          bridge.renderCompleter.complete(
            FlutterRenderedBuffer(
              handle: _bufferHandle,
              width: 1,
              height: 1,
              byteLen: BigInt.from(4),
            ),
          );
          await decodeStarted.future;
          expect(bridge.releasedBuffers, [_bufferHandle]);
          if (disposedDuringDecode) {
            controller.dispose();
            expect(bridge.disposeCount, 0);
          }

          if (decodeFails) {
            decoded.completeError(StateError('decode failed'));
          } else {
            decoded.complete(await _testImage());
          }
          await bridge.operationFinished.future;
          if (disposedDuringDecode) {
            await bridge.disposed.future;
          } else {
            controller.dispose();
            await bridge.disposed.future;
          }

          expect(bridge.releasedBuffers, [_bufferHandle]);
          expect(
            bridge.events.where((event) => event == 'buffer'),
            hasLength(1),
          );
          expect(
            bridge.events.indexOf('buffer'),
            lessThan(bridge.events.indexOf('cancellation')),
          );
        },
      );
    }
  }

  test('dispatch owns reader model transitions and async completion', () async {
    final bridge = _FakeBridge();
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
    );
    final initial = controller.model;
    final transitions = <ReaderModel>[];
    controller.addListener(() => transitions.add(controller.model));

    controller.dispatch(const ReaderOpenRequested('  /tmp/book.epub  '));

    expect(controller.model, isNot(same(initial)));
    expect(controller.model.busy, isTrue);
    expect(controller.model.generation, 1);
    expect(controller.model.document, isNull);
    expect(bridge.openRequests.single.pathKey, '/tmp/book.epub');

    controller.dispatch(const ReaderOpenRequested('/tmp/ignored.epub'));
    expect(bridge.openRequests, hasLength(1));

    bridge.completeOpen(FlutterBookFormat.pdf);
    await bridge.completeRender();
    await bridge.operationFinished.future;

    expect(controller.model.busy, isFalse);
    expect(controller.model.document?.handle, _documentHandle);
    expect(controller.model.error, isNull);
    expect(transitions, hasLength(6));
    expect(transitions[0].busy, isTrue);
    expect(transitions[1].document?.handle, _documentHandle);
    expect(transitions[2].selectionSurface?.text, 'Selectable fixture text');
    // The page paints before its highlights load (RFD 16).
    expect(transitions[3].pageImage, isNotNull);
    expect(transitions[3].annotationsReady, isFalse);
    expect(transitions[4].annotationsReady, isTrue);
    expect(transitions[5].busy, isFalse);

    controller.dispose();
    await bridge.disposed.future;
    expect(bridge.events, ['buffer', 'cancellation', 'document', 'dispose']);
  });

  test('throwing listeners cannot interrupt effect ownership', () async {
    final bridge = _FakeBridge();
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
    );
    final reported = <Object>[];
    final previousErrorHandler = FlutterError.onError;
    FlutterError.onError = (details) => reported.add(details.exception);
    controller.addListener(() => throw StateError('listener failed'));

    try {
      controller.dispatch(const ReaderOpenRequested('/tmp/book.epub'));
      bridge.completeOpen(FlutterBookFormat.pdf);
      await bridge.completeRender();
      await bridge.operationFinished.future;
      await Future<void>.delayed(Duration.zero);

      expect(controller.model.busy, isFalse);
      expect(controller.model.document?.handle, _documentHandle);
      // The six open transitions, then the Contents entries the open loads.
      expect(
        reported.map((error) => error.toString()),
        List.filled(7, 'AppDiagnostic.readerListenerFailed'),
      );

      controller.dispose();
      await bridge.disposed.future;
      expect(bridge.releasedDocuments, [_documentHandle]);
      expect(bridge.releasedCancellations, [BigInt.one]);
      expect(bridge.disposeCount, 1);
    } finally {
      FlutterError.onError = previousErrorHandler;
    }
  });

  test('throwing error reporters cannot interrupt effect ownership', () async {
    final bridge = _FakeBridge();
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
    );
    final reported = <Object>[];
    final previousErrorHandler = FlutterError.onError;

    await runZonedGuarded(() async {
      FlutterError.onError = (details) => throw details.exception;
      controller.addListener(() => throw StateError('listener failed'));
      controller.dispatch(const ReaderOpenRequested('/tmp/book.epub'));
      bridge.completeOpen(FlutterBookFormat.pdf);
      await bridge.completeRender();
      await bridge.operationFinished.future;
      controller.dispose();
      await bridge.disposed.future;
      await Future<void>.delayed(Duration.zero);
    }, (error, stackTrace) => reported.add(error));
    FlutterError.onError = previousErrorHandler;

    expect(reported, hasLength(6));
    expect(bridge.releasedDocuments, [_documentHandle]);
    expect(bridge.releasedCancellations, [BigInt.one]);
    expect(bridge.disposeCount, 1);
  });

  test('cancellation allocation failure clears prior ownership', () async {
    final bridge = _FakeBridge();
    final image = await _testImage();
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) async => image,
    );
    controller.dispatch(const ReaderOpenRequested('/tmp/first.pdf'));
    bridge.completeOpen(FlutterBookFormat.pdf);
    await bridge.renderStarted.future;
    bridge.renderCompleter.complete(
      FlutterRenderedBuffer(
        handle: _bufferHandle,
        width: 1,
        height: 1,
        byteLen: BigInt.from(4),
      ),
    );
    await bridge.operationFinished.future;
    expect(controller.model.pageImage, same(image));

    bridge.failCancellationCreation = true;
    expect(
      () => controller.dispatch(const ReaderOpenRequested('/tmp/second.pdf')),
      returnsNormally,
    );

    expect(controller.model.document, isNull);
    expect(controller.model.pageImage, isNull);
    // Structured failures show translated recovery text, not engine diagnostics.
    expect(
      controller.model.error,
      'The operation is no longer available. Reopen the book and try again.',
    );
    expect(controller.model.openPath, '/tmp/second.pdf');
    expect(image.debugDisposed, isTrue);
    expect(bridge.releasedDocuments, [_documentHandle]);

    bridge.failCancellationCreation = false;
    controller.dispatch(const ReaderSuspended());
    controller.dispatch(const ReaderMemoryPressureReceived());
    controller.dispatch(const ReaderResumed());
    await _waitUntil(() => bridge.openRequests.length == 2);
    expect(bridge.openRequests.last.pathKey, controller.model.openPath);

    controller.dispose();
    await bridge.disposed.future;
    expect(bridge.releasedDocuments, [_documentHandle, _documentHandle]);
    expect(bridge.disposeCount, 1);
  });

  group('current operation failures release owned resources', () {
    test('open failure publishes an error', () async {
      final bridge = _FakeBridge();
      final controller = _epubController(bridge);
      controller.dispatch(const ReaderOpenRequested('/tmp/book.epub'));
      bridge.openCompleter.completeError(StateError('open failed'));

      await _expectFailedOperation(
        controller,
        bridge,
        'The operation could not be completed.',
      );
      expect(bridge.releasedDocuments, isEmpty);
      expect(bridge.releasedBuffers, isEmpty);
    });

    for (final unavailable in [
      (
        FlutterBridgeErrorKind.notFound,
        'The file could not be found. Check its location and try again.',
      ),
      (
        FlutterBridgeErrorKind.inaccessible,
        'The file could not be accessed. Check its permissions and connection, then try again.',
      ),
    ]) {
      test('${unavailable.$1} locator failure remains actionable', () async {
        final bridge = _FakeBridge();
        final controller = _epubController(bridge);
        controller.dispatch(const ReaderOpenRequested('/tmp/book.epub'));
        bridge.openCompleter.completeError(
          FlutterBridgeError(kind: unavailable.$1, message: unavailable.$2),
        );

        await _expectFailedOperation(controller, bridge, unavailable.$2);
        expect(bridge.releasedDocuments, isEmpty);
        expect(bridge.releasedBuffers, isEmpty);
      });
    }

    test('render failure releases the document', () async {
      final bridge = _FakeBridge()..completeOpen(FlutterBookFormat.pdf);
      final controller = _epubController(bridge);
      controller.dispatch(const ReaderOpenRequested('/tmp/book.pdf'));
      await bridge.renderStarted.future;
      bridge.renderCompleter.completeError(StateError('render failed'));

      await _expectFailedOperation(
        controller,
        bridge,
        'The operation could not be completed.',
      );
      expect(bridge.releasedDocuments, [_documentHandle]);
      expect(bridge.releasedBuffers, isEmpty);
    });

    test('buffer transfer failure still releases the buffer', () async {
      final bridge = _FakeBridge()
        ..completeOpen(FlutterBookFormat.pdf)
        ..failBufferTransfer = true;
      final controller = _epubController(bridge);
      controller.dispatch(const ReaderOpenRequested('/tmp/book.pdf'));
      await bridge.renderStarted.future;
      bridge.renderCompleter.complete(
        FlutterRenderedBuffer(
          handle: _bufferHandle,
          width: 1,
          height: 1,
          byteLen: BigInt.from(4),
        ),
      );

      await _expectFailedOperation(
        controller,
        bridge,
        'The operation could not be completed.',
      );
      expect(bridge.releasedDocuments, [_documentHandle]);
      expect(bridge.releasedBuffers, [_bufferHandle]);
    });

    test('decode failure releases the document', () async {
      final bridge = _FakeBridge()..completeOpen(FlutterBookFormat.pdf);
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) {
          throw StateError('decode failed');
        },
      );
      controller.dispatch(const ReaderOpenRequested('/tmp/book.pdf'));
      await bridge.renderStarted.future;
      bridge.renderCompleter.complete(
        FlutterRenderedBuffer(
          handle: _bufferHandle,
          width: 1,
          height: 1,
          byteLen: BigInt.from(4),
        ),
      );

      await _expectFailedOperation(
        controller,
        bridge,
        'The operation could not be completed.',
      );
      expect(bridge.releasedDocuments, [_documentHandle]);
      expect(bridge.releasedBuffers, [_bufferHandle]);
    });
  });

  test(
    'successful replacement and failure retry share one controller',
    () async {
      final firstDocument = FlutterDocumentHandle(
        registry: BigInt.one,
        id: BigInt.one,
      );
      final secondDocument = FlutterDocumentHandle(
        registry: BigInt.one,
        id: BigInt.from(2),
      );
      final finalDocument = FlutterDocumentHandle(
        registry: BigInt.one,
        id: BigInt.from(3),
      );
      final bridge = _SequentialBridge(
        Queue<Object>.of([
          FlutterDocumentSummary(
            handle: firstDocument,
            format: FlutterBookFormat.pdf,
            logicalUnitCount: BigInt.one,
          ),
          FlutterDocumentSummary(
            handle: secondDocument,
            format: FlutterBookFormat.pdf,
            logicalUnitCount: BigInt.one,
          ),
          'replacement failed',
          FlutterDocumentSummary(
            handle: finalDocument,
            format: FlutterBookFormat.pdf,
            logicalUnitCount: BigInt.one,
          ),
        ]),
      );
      final images = <ui.Image>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) async {
          final image = await _testImage();
          images.add(image);
          return image;
        },
      );

      controller.dispatch(const ReaderOpenRequested('/tmp/first.pdf'));
      await bridge.waitForFinishedOperations(1);
      expect(controller.model.document?.handle, firstDocument);
      expect(controller.model.pageImage, same(images.single));

      controller.dispatch(const ReaderOpenRequested('/tmp/second.epub'));
      await bridge.waitForFinishedOperations(2);
      expect(controller.model.document?.handle, secondDocument);
      expect(controller.model.error, isNull);
      expect(images.first.debugDisposed, isTrue);
      expect(bridge.releasedDocuments, [firstDocument]);

      controller.dispatch(const ReaderOpenRequested('/tmp/failure.epub'));
      await bridge.waitForFinishedOperations(3);
      expect(controller.model.document, isNull);
      expect(controller.model.error, 'The operation could not be completed.');
      expect(bridge.releasedDocuments, [firstDocument, secondDocument]);

      controller.dispatch(const ReaderOpenRequested('/tmp/retry.epub'));
      await bridge.waitForFinishedOperations(4);
      expect(controller.model.document?.handle, finalDocument);
      expect(controller.model.error, isNull);
      expect(controller.model.generation, 4);
      expect(bridge.releasedCancellations, [
        BigInt.one,
        BigInt.from(2),
        BigInt.from(3),
        BigInt.from(4),
      ]);
      expect(bridge.releasedBuffers, hasLength(3));

      controller.dispose();
      expect(bridge.releasedDocuments, [
        firstDocument,
        secondDocument,
        finalDocument,
      ]);
      expect(bridge.disposeCount, 1);
    },
  );

  testWidgets('a rebuilt screen uses its replacement decoder', (tester) async {
    final bridge = _FakeBridge();
    final image = await _testImage();
    var firstDecoderCalls = 0;
    var secondDecoderCalls = 0;
    Future<ui.Image> firstDecoder(
      Uint8List pixels, {
      required int width,
      required int height,
    }) async {
      firstDecoderCalls += 1;
      return image;
    }

    Future<ui.Image> secondDecoder(
      Uint8List pixels, {
      required int width,
      required int height,
    }) async {
      secondDecoderCalls += 1;
      return image;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: firstDecoder,
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.pdf');
    await tester.tap(find.text('Open document'));
    await tester.pump();
    bridge.completeOpen(FlutterBookFormat.pdf);
    await bridge.renderStarted.future;
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: secondDecoder,
        ),
      ),
    );
    bridge.renderCompleter.complete(
      FlutterRenderedBuffer(
        handle: _bufferHandle,
        width: 1,
        height: 1,
        byteLen: BigInt.from(4),
      ),
    );
    await bridge.operationFinished.future;

    expect(firstDecoderCalls, 0);
    expect(secondDecoderCalls, 1);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
    expect(image.debugDisposed, isTrue);
  });

  test(
    'selection follows the shared interaction phases without bridge calls',
    () async {
      final bridge = _FakeBridge();
      final controller = _epubController(bridge);
      controller.dispatch(const ReaderOpenRequested('/tmp/book.epub'));
      bridge.completeOpen(FlutterBookFormat.pdf);
      await bridge.completeRender();
      await bridge.operationFinished.future;

      controller.dispatch(const ReaderSelectionStarted(12));
      expect(controller.model.selectionPhase, ReaderSelectionPhase.selecting);
      controller.dispatch(const ReaderSelectionExtended(4));
      controller.dispatch(const ReaderSelectionEnded());
      expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
      expect(controller.model.anchor, 12);
      expect(controller.model.focus, 4);

      controller.dispatch(const ReaderSelectionCommitted());
      expect(controller.model.selectionPhase, ReaderSelectionPhase.committing);
      await Future<void>.delayed(Duration.zero);
      expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
      expect(controller.model.savedSelections.single.start, 4);
      expect(controller.model.savedSelections.single.end, 12);
      expect(bridge.openRequests, hasLength(1));

      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('pointer cancellation only clears its owning interaction', () async {
    final bridge = _ControlledBridge();
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderSelectionPointerStarted(7, 1));
    controller.dispatch(const ReaderSelectionPointerMoved(7, 8));
    controller.dispatch(const ReaderSelectionPointerStarted(9, 4));
    controller.dispatch(const ReaderSelectionPointerPressedOutside(9));
    controller.dispatch(const ReaderSelectionPointerCancelled(9));
    expect(controller.model.selectionPhase, ReaderSelectionPhase.selecting);
    expect(controller.model.selectionPointer, 7);
    expect(controller.model.anchor, 1);
    expect(controller.model.focus, 8);

    controller.dispatch(const ReaderSelectionPointerCancelled(7));
    expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
    expect(controller.model.anchor, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('an empty pointer click retains a keyboard selection caret', () async {
    final bridge = _ControlledBridge();
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderSelectionPointerStarted(7, 3));
    controller.dispatch(const ReaderSelectionPointerEnded(7));
    expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 3);
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(
        ReaderSelectionMovement.nextGrapheme,
      ),
    );
    expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 4);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('keyboard selection crosses a collapsed retained anchor', () async {
    final bridge = _ControlledBridge();
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    controller.dispatch(const ReaderSelectionStarted(3));
    controller.dispatch(const ReaderSelectionExtended(4));
    controller.dispatch(const ReaderSelectionEnded());

    controller.dispatch(
      const ReaderSelectionKeyboardExtended(
        ReaderSelectionMovement.previousGrapheme,
      ),
    );
    expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 3);
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(
        ReaderSelectionMovement.previousGrapheme,
      ),
    );
    expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 2);

    controller.dispatch(const ReaderSelectionCommitted());
    await Future<void>.delayed(Duration.zero);
    expect(bridge.createdRanges.single, (BigInt.from(2), BigInt.from(3)));
    controller.dispose();
    await bridge.disposed.future;
  });

  test('line edge movements use Home and End semantics', () async {
    final bridge = _ControlledBridge();
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderSelectionStarted(3));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(ReaderSelectionMovement.lineStart),
    );
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 1);

    controller.dispatch(const ReaderSelectionStarted(3));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(ReaderSelectionMovement.lineEnd),
    );
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 4);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('horizontal keyboard movement follows visual bidi carets', () async {
    final bridge = _ControlledBridge(
      selectionVisualLines: [
        FlutterSelectionVisualLine(
          carets: [
            for (final (offset, x) in [(3, 10.0), (2, 20.0), (1, 30.0)])
              FlutterSelectionCaret(
                offset: BigInt.from(offset),
                x: x,
                alongLine: x,
                vertical: false,
                top: 10,
                bottom: 30,
              ),
          ],
        ),
        FlutterSelectionVisualLine(
          carets: [
            for (final (offset, x) in [
              (0, 0.0),
              (1, 10.0),
              (3, 20.0),
              (2, 30.0),
              (3, 40.0),
              (4, 50.0),
            ])
              FlutterSelectionCaret(
                offset: BigInt.from(offset),
                x: x,
                alongLine: x,
                vertical: false,
                top: 50,
                bottom: 70,
              ),
          ],
        ),
      ],
    );
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    controller.dispatch(
      const ReaderSelectionPointerStarted(7, 2, x: 20, y: 20),
    );
    controller.dispatch(const ReaderSelectionPointerEnded(7));
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(
        ReaderSelectionMovement.visualRight,
      ),
    );
    expect(controller.model.anchor, 2);
    expect(controller.model.focus, 1);

    controller.dispatch(const ReaderSelectionStarted(2));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(ReaderSelectionMovement.visualLeft),
    );
    expect(controller.model.anchor, 2);
    expect(controller.model.focus, 3);

    controller.dispatch(const ReaderSelectionCancelled());
    controller.dispatch(
      const ReaderSelectionPointerStarted(8, 3, x: 20, y: 60),
    );
    controller.dispatch(const ReaderSelectionPointerEnded(8));
    for (var index = 0; index < 3; index += 1) {
      controller.dispatch(
        const ReaderSelectionKeyboardExtended(
          ReaderSelectionMovement.visualRight,
        ),
      );
    }
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 4);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('horizontal keyboard movement crosses retained visual lines', () async {
    final bridge = _ControlledBridge();
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    controller.dispatch(
      const ReaderSelectionPointerStarted(7, 3, x: 40, y: 20),
    );
    controller.dispatch(const ReaderSelectionPointerEnded(7));
    for (var index = 0; index < 3; index += 1) {
      controller.dispatch(
        const ReaderSelectionKeyboardExtended(
          ReaderSelectionMovement.visualRight,
        ),
      );
    }
    expect(controller.model.anchor, 3);
    expect(controller.model.focus, 5);

    controller.dispatch(const ReaderSelectionCancelled());
    controller.dispatch(
      const ReaderSelectionPointerStarted(8, 5, x: 30, y: 70),
    );
    controller.dispatch(const ReaderSelectionPointerEnded(8));
    for (var index = 0; index < 3; index += 1) {
      controller.dispatch(
        const ReaderSelectionKeyboardExtended(
          ReaderSelectionMovement.visualLeft,
        ),
      );
    }
    expect(controller.model.anchor, 5);
    expect(controller.model.focus, 3);

    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'line movement preserves along-line affinity between vertical lines',
    () async {
      FlutterSelectionCaret caret(int offset, double x, double alongLine) =>
          FlutterSelectionCaret(
            offset: BigInt.from(offset),
            x: x,
            alongLine: alongLine,
            vertical: true,
            top: 0,
            bottom: 100,
          );
      final bridge = _ControlledBridge(
        selectionVisualLines: [
          FlutterSelectionVisualLine(
            carets: [
              caret(1, 10, 10),
              caret(2, 10, 50),
              caret(2, 10, 70),
              caret(3, 10, 90),
            ],
          ),
          FlutterSelectionVisualLine(
            carets: [caret(4, 40, 5), caret(5, 40, 52), caret(8, 40, 95)],
          ),
        ],
      );
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/book.epub');
      controller.dispatch(const ReaderSelectionStarted(2));
      controller.dispatch(const ReaderSelectionEnded());
      controller.dispatch(
        const ReaderSelectionKeyboardExtended(ReaderSelectionMovement.nextLine),
      );

      expect(controller.model.anchor, 2);
      expect(controller.model.focus, 5);

      controller.dispatch(const ReaderSelectionCancelled());
      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionEnded());
      for (var step = 0; step < 3; step += 1) {
        controller.dispatch(
          const ReaderSelectionKeyboardExtended(
            ReaderSelectionMovement.visualRight,
          ),
        );
      }
      expect(controller.model.focus, 3);

      controller.dispatch(const ReaderSelectionCancelled());
      controller.dispatch(
        const ReaderSelectionPointerStarted(1, 2, x: 10, y: 69),
      );
      controller.dispatch(const ReaderSelectionPointerEnded(1));
      controller.dispatch(
        const ReaderSelectionKeyboardExtended(
          ReaderSelectionMovement.visualRight,
        ),
      );
      expect(controller.model.focus, 3);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('keyboard movement safely skips non-navigable metadata lines', () async {
    FlutterSelectionVisualLine line(int offset, double top) =>
        FlutterSelectionVisualLine(
          carets: [
            FlutterSelectionCaret(
              offset: BigInt.from(offset),
              x: 10,
              alongLine: 10,
              vertical: false,
              top: top,
              bottom: top + 10,
            ),
          ],
        );
    final bridge = _ControlledBridge(
      selectionVisualLines: [
        const FlutterSelectionVisualLine(carets: []),
        line(1, 10),
        const FlutterSelectionVisualLine(carets: []),
        line(4, 40),
        const FlutterSelectionVisualLine(carets: []),
      ],
    );
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(
      const ReaderSelectionKeyboardExtended(
        ReaderSelectionMovement.visualRight,
      ),
    );
    expect(controller.model.anchor, 1);
    expect(controller.model.focus, 4);
    controller.dispatch(const ReaderSelectionCancelled());
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(ReaderSelectionMovement.visualLeft),
    );
    expect(controller.model.anchor, 4);
    expect(controller.model.focus, 1);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('saved highlight navigation restores reader keyboard focus', () async {
    final bridge = _ControlledBridge(initialAnnotations: [_annotation('one')]);
    final focusTargets = <ReaderFocusTarget>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      focusAdapter: focusTargets.add,
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderAnnotationNavigated('one'));
    expect(focusTargets.last, ReaderFocusTarget.surface);
    expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
    controller.dispatch(
      const ReaderSelectionKeyboardExtended(
        ReaderSelectionMovement.nextGrapheme,
      ),
    );
    expect(
      controller.model.anchor,
      _annotation('one').textRange!.start.toInt(),
    );
    expect(
      controller.model.focus,
      _annotation('one').textRange!.end.toInt() + 1,
    );

    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'changed document annotations require explicit association and reload',
    () async {
      final source = _associationSource();
      final recovered = _resolutionAnnotations().first;
      final bridge = _ControlledBridge(
        associationSources: [source],
        associatedAnnotations: [recovered],
        immediateLists: true,
      );
      List<FlutterAnnotationAssociationSource>? offered;
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        annotationAssociationPicker: (page) async {
          offered = page.sources;
          return AnnotationAssociationSelected(page.sources.single);
        },
      );

      await _openControlled(controller, bridge, '/tmp/changed.epub');
      expect(controller.model.annotations, isEmpty);

      controller.dispatch(const ReaderAnnotationAssociationRequested());
      await bridge.waitForOp(2);

      expect(() => offered!.clear(), throwsUnsupportedError);
      expect(bridge.associatedSourceIds, ['source-version']);
      expect(controller.model.annotations.single.id, recovered.id);
      expect(
        controller.model.annotations.single.resolution,
        FlutterAnnotationResolution.recovered,
      );
      expect(controller.model.annotationsReady, isTrue);
      expect(controller.model.annotationOperations, isEmpty);

      controller.dispatch(ReaderAnnotationDeleted(recovered.id));
      await _waitUntil(() => controller.model.annotationOperations.isEmpty);
      expect(bridge.deleteCalls, 1);
      expect(controller.model.annotations, isEmpty);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('accepted association blocks a second native open', () async {
    final source = _associationSource();
    final association = Completer<FlutterAnnotationAssociationOutcome>();
    final olderBridge = _ControlledBridge(
      bookId: 7,
      associationSources: [source],
      immediateLists: true,
    )..associationCompleters.add(association);
    final older = ReaderController(
      bridge: olderBridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      annotationAssociationPicker: (page) async =>
          AnnotationAssociationSelected(page.sources.single),
    );
    await _openControlled(older, olderBridge, '/books/book.epub');
    older.dispatch(const ReaderAnnotationAssociationRequested());
    await _waitUntil(() => olderBridge.associationCalls == 1);
    older.dispose();

    final newerBridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final newer = _epubController(newerBridge);
    newer.dispatch(const ReaderOpenRequested('/books/book.epub', bookId: 7));
    await Future<void>.delayed(Duration.zero);
    expect(newerBridge.openCalls, 0);

    association.complete(FlutterAnnotationAssociationOutcome.associated);
    await newerBridge.waitForOp(1);
    expect(newerBridge.openCalls, 1);

    newer.dispose();
    await Future.wait([
      olderBridge.disposed.future,
      newerBridge.disposed.future,
    ]);
  });

  test('cancelled document association does not infer identity', () async {
    final bridge = _ControlledBridge(
      associationSources: [_associationSource()],
      immediateLists: true,
    );
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      annotationAssociationPicker: (_) async =>
          const AnnotationAssociationCancelled(),
    );
    await _openControlled(controller, bridge, '/tmp/changed.epub');

    controller.dispatch(const ReaderAnnotationAssociationRequested());
    await bridge.waitForOp(2);

    expect(bridge.associationCalls, 0);
    expect(controller.model.annotations, isEmpty);
    expect(controller.model.annotationError, isNull);
    expect(controller.model.annotationOperations, isEmpty);
    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'document association conflict is surfaced without publishing',
    () async {
      final bridge = _ControlledBridge(
        associationSources: [_associationSource()],
        immediateLists: true,
        associationFailure: StateError('version belongs to another document'),
      );
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        annotationAssociationPicker: (page) async =>
            AnnotationAssociationSelected(page.sources.single),
      );
      await _openControlled(controller, bridge, '/tmp/changed.epub');

      controller.dispatch(const ReaderAnnotationAssociationRequested());
      await bridge.waitForOp(2);

      expect(controller.model.annotations, isEmpty);
      expect(
        controller.model.annotationError,
        'The operation could not be completed.',
      );
      expect(controller.model.annotationOperations, isEmpty);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('saved association survives a failed reload and can retry', () async {
    final recovered = _resolutionAnnotations().first;
    final bridge = _ControlledBridge(
      associationSources: [_associationSource()],
      associatedAnnotations: [recovered],
      immediateLists: true,
    );
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      annotationAssociationPicker: (page) async =>
          AnnotationAssociationSelected(page.sources.single),
    );
    await _openControlled(controller, bridge, '/tmp/changed.epub');
    bridge.listFailure = true;

    controller.dispatch(const ReaderAnnotationAssociationRequested());
    await bridge.waitForOp(2);

    expect(bridge.associatedSourceIds, ['source-version']);
    expect(controller.model.annotations, isEmpty);
    expect(controller.model.annotationsReady, isFalse);
    expect(
      controller.model.annotationError,
      contains('Association saved, but highlights could not be loaded'),
    );

    bridge.listFailure = false;
    controller.dispatch(const ReaderAnnotationReloadRequested());
    await bridge.waitForOp(3);

    expect(controller.model.annotations.single.id, recovered.id);
    expect(controller.model.annotationsReady, isTrue);
    expect(controller.model.annotationError, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('a failed highlight reload reports the bridge message and kind', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    // The reload intent is only accepted while highlights are not ready, so the
    // initial load is failed first: that is also the state in which the reader
    // offers its retry action.
    bridge.listFailure = true;
    await _openControlled(controller, bridge, '/tmp/book.epub');
    expect(controller.model.annotationsReady, isFalse);
    expect(controller.model.annotationError, isNotNull);
    bridge.listFailure = false;

    final reload = Completer<List<FlutterAnnotation>>();
    bridge.listCompleters.add(reload);
    controller.dispatch(const ReaderAnnotationReloadRequested());
    await _waitUntil(() => bridge.listCalls == 2);
    reload.completeError(
      const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.notFound,
        message: 'highlights are gone',
      ),
    );
    await bridge.waitForOp(2);

    // Show translated guidance for the structured error, not raw diagnostics.
    expect(
      controller.model.annotationError,
      'The file could not be found. Check its location and try again.',
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  test('association and reload intents are rejected while opening', () async {
    final bridge = _ControlledBridge(
      associationSources: [_associationSource()],
      immediateLists: true,
    );
    final selection = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(selection);
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      annotationAssociationPicker: (page) async =>
          AnnotationAssociationSelected(page.sources.single),
    );

    controller.dispatch(const ReaderOpenRequested('/tmp/changed.epub'));
    await _waitUntil(() => bridge.selectionCalls == 1);
    expect(controller.model.busy, isTrue);

    controller.dispatch(const ReaderAnnotationReloadRequested());
    controller.dispatch(const ReaderAnnotationAssociationRequested());
    await Future<void>.delayed(Duration.zero);

    expect(bridge.createdCancellations, hasLength(1));
    expect(bridge.associationListCalls, 0);
    expect(bridge.associationCalls, 0);

    selection.complete(_surface(BigInt.from(70), raster: true));
    await bridge.waitForOp(1);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('suspend cancels an association choice before it can mutate', () async {
    final bridge = _ControlledBridge(
      associationSources: [_associationSource()],
      immediateLists: true,
    );
    final choice = Completer<AnnotationAssociationChoice>();
    var pickerStarted = false;
    var pickerCancelled = false;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      annotationAssociationPicker: (page) {
        pickerStarted = true;
        return choice.future;
      },
      annotationAssociationPickerCanceller: () {
        pickerCancelled = true;
      },
    );
    await _openControlled(controller, bridge, '/tmp/changed.epub');
    controller.dispatch(const ReaderAnnotationAssociationRequested());
    await _waitUntil(() => pickerStarted);

    controller.dispatch(const ReaderSuspended());
    expect(pickerCancelled, isTrue);
    choice.complete(AnnotationAssociationSelected(_associationSource()));
    await bridge.waitForOp(2);

    expect(bridge.associationCalls, 0);
    expect(controller.model.annotations, isEmpty);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('association sources remain reachable across bounded pages', () async {
    final sources = List.generate(33, (index) => _associationSource('$index'));
    final bridge = _ControlledBridge(
      associationSources: sources,
      associatedAnnotations: [_resolutionAnnotations().first],
      immediateLists: true,
    );
    var pageCount = 0;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      annotationAssociationPicker: (page) async {
        pageCount += 1;
        switch (pageCount) {
          case 1:
            expect(page.sources, hasLength(32));
            expect(page.canGoBack, isFalse);
            expect(page.canGoForward, isTrue);
            return const AnnotationAssociationNextPage();
          case 2:
            expect(page.sources.single.versionId, 'source-version-32');
            expect(page.canGoBack, isTrue);
            expect(page.canGoForward, isFalse);
            return const AnnotationAssociationPreviousPage();
          case 3:
            expect(page.sources, hasLength(32));
            expect(page.canGoBack, isFalse);
            return const AnnotationAssociationNextPage();
          default:
            return AnnotationAssociationSelected(page.sources.single);
        }
      },
    );
    await _openControlled(controller, bridge, '/tmp/changed.epub');

    controller.dispatch(const ReaderAnnotationAssociationRequested());
    await bridge.waitForOp(2);

    expect(pageCount, 4);
    expect(bridge.associationListCalls, 4);
    expect(bridge.associatedSourceIds, ['source-version-32']);
    controller.dispose();
    await bridge.disposed.future;
  });

  testWidgets('association dialog requires a source and explains recovery', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    addTearDown(tester.view.reset);
    final bridge = _ControlledBridge(
      associationSources: [_associationSource()],
      associatedAnnotations: [_resolutionAnnotations().first],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/changed.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();

    await _openNotesPanel(tester);
    await tester.tap(
      find.byTooltip('Associate highlights from an earlier version…'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Associate highlights?'), findsOneWidget);
    expect(
      find.textContaining('notes and highlights will be shared'),
      findsOneWidget,
    );
    expect(find.textContaining('ambiguous or unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final associate = tester.widget<ShadButton>(
      find.widgetWithText(ShadButton, 'Associate'),
    );
    expect(associate.onPressed, isNull);

    await tester.ensureVisible(find.text('/tmp/original.epub'));
    await tester.tap(find.text('/tmp/original.epub'));
    await tester.pump();
    await tester.tap(find.widgetWithText(ShadButton, 'Associate'));
    await tester.pumpAndSettle();

    expect(bridge.associatedSourceIds, ['source-version']);
    expect(find.textContaining('recovered'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('Japanese reader localizes an asynchronous open failure', (
    tester,
  ) async {
    final bridge = _ControlledBridge(immediateLists: true)
      ..openFailure = const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.notFound,
        message: 'English engine diagnostic /private/book.pdf',
      );
    await tester.pumpWidget(
      ShosaiShell(
        locale: const Locale('ja'),
        home: ReaderScreen(
          initialPath: '/tmp/missing.pdf',
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ファイルが見つかりません。保存場所を確認して、もう一度お試しください。'), findsOneWidget);
    expect(find.textContaining('English engine diagnostic'), findsNothing);
    expect(find.text('再試行'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets(
    'Japanese reader localizes highlight association and selection semantics',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      final bridge = _ControlledBridge(
        associationSources: [_associationSource()],
        associatedAnnotations: [_resolutionAnnotations().first],
        immediateLists: true,
      );
      await tester.pumpWidget(
        ShosaiShell(
          locale: const Locale('ja'),
          home: ReaderScreen(
            initialPath: '/tmp/changed.epub',
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('reader-selection-status')))
            .label,
        '文章は選択されていません',
      );
      await _openNotesPanel(tester);
      await tester.tap(find.byTooltip('旧版のハイライトを引き継ぐ…'));
      await tester.pumpAndSettle();
      expect(find.text('ハイライトを引き継ぎますか？'), findsOneWidget);
      expect(find.textContaining('旧版のメモとハイライト'), findsOneWidget);
      expect(find.textContaining('保存済みハイライト'), findsOneWidget);
      expect(
        tester
            .widget<ShadButton>(find.widgetWithText(ShadButton, '引き継ぐ'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('/tmp/original.epub'));
      await tester.pump();
      await tester.tap(find.widgetWithText(ShadButton, '引き継ぐ'));
      await tester.pumpAndSettle();
      expect(bridge.associatedSourceIds, ['source-version']);
      expect(find.textContaining('復元'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
      semantics.dispose();
    },
  );

  for (final size in const [Size(390, 844), Size(600, 800), Size(1280, 800)]) {
    testWidgets('association dialog lays out its actions and sources at '
        '${size.width.toInt()} wide', (tester) async {
      // A phone is below Shad's small breakpoint, where the dialog stacks
      // full-width actions; a forced row gave them an unbounded width. The
      // sources stay inside the dialog, which is at most 512 px wide.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final bridge = _ControlledBridge(
        associationSources: [_associationSource()],
        associatedAnnotations: [_resolutionAnnotations().first],
        immediateLists: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/changed.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      await _openNotesPanel(tester);
      await tester.tap(
        find.byTooltip('Associate highlights from an earlier version…'),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final dialog = tester.getRect(find.byType(ShadDialog));
      final associate = tester.getRect(
        find.widgetWithText(ShadButton, 'Associate'),
      );
      expect(associate.left, greaterThanOrEqualTo(dialog.left));
      expect(associate.right, lessThanOrEqualTo(dialog.right));
      final source = tester.getRect(
        find.byType(ShadRadio<FlutterAnnotationAssociationSource>),
      );
      expect(source.right, lessThanOrEqualTo(dialog.right - 24));
      await tester.tap(find.text('/tmp/original.epub'));
      await tester.pump();
      await tester.tap(find.widgetWithText(ShadButton, 'Associate'));
      await tester.pumpAndSettle();
      expect(bridge.associatedSourceIds, ['source-version']);
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    });
  }

  testWidgets('association pagination fits a compact short viewport', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 390);
    addTearDown(tester.view.reset);
    final bridge = _ControlledBridge(
      associationSources: List.generate(
        65,
        (index) => _associationSource('$index'),
      ),
      associatedAnnotations: [_resolutionAnnotations().first],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/changed.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    // The Notes sheet scrolls on a viewport this short with a scaled
    // interface, so the recovery action is reachable by scrolling within it
    // rather than clipped.
    await _openNotesPanel(tester);
    await tester.ensureVisible(
      find.byTooltip('Associate highlights from an earlier version…'),
    );
    await tester.tap(
      find.byTooltip('Associate highlights from an earlier version…'),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Next'));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    expect(find.text('Previous'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
    await tester.ensureVisible(find.text('Next'));
    final source = find
        .byType(ShadRadio<FlutterAnnotationAssociationSource>)
        .last;
    await tester.ensureVisible(source);
    await tester.drag(
      find.descendant(
        of: find.byType(ShadDialog),
        matching: find.byType(SingleChildScrollView),
      ),
      const Offset(0, -100),
    );
    await tester.pumpAndSettle();
    await tester.tap(source);
    await tester.pump();
    expect(
      tester
          .widget<ShadButton>(find.widgetWithText(ShadButton, 'Associate'))
          .onPressed,
      isNotNull,
    );
    await tester.ensureVisible(find.text('Associate'));
    await tester.tap(find.text('Associate'));
    await tester.pumpAndSettle();

    expect(bridge.associatedSourceIds, ['source-version-63']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  test('saved highlight navigation cancels an outgoing create', () async {
    final bridge = _ControlledBridge(initialAnnotations: [_annotation('one')]);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    bridge.createCompleter = Completer<FlutterAnnotation>();
    controller.dispatch(const ReaderSelectionStarted(4));
    controller.dispatch(const ReaderSelectionExtended(8));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(const ReaderSelectionCommitted());
    final cancellation = bridge.createdCancellations.last;

    controller.dispatch(const ReaderAnnotationNavigated('one'));
    expect(bridge.cancelled, contains(cancellation));
    expect(controller.model.anchor, 1);
    expect(controller.model.focus, 3);
    bridge.createCompleter!.completeError(StateError('cancelled'));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(controller.model.annotationError, isNull);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('an old create cannot clear a newer selection', () async {
    final bridge = _ControlledBridge();
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.epub');
    bridge.createCompleter = Completer<FlutterAnnotation>();
    controller.dispatch(const ReaderSelectionStarted(1));
    controller.dispatch(const ReaderSelectionExtended(3));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(const ReaderSelectionCommitted());
    controller.dispatch(const ReaderSelectionStarted(7));
    controller.dispatch(const ReaderSelectionExtended(9));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(const ReaderSelectionCommitted());
    expect(bridge.createCalls, 1, reason: 'a busy save must be rejected');
    bridge.createCompleter!.complete(_annotation('old-create'));
    await Future<void>.delayed(Duration.zero);

    expect(controller.model.annotations.single.id, 'old-create');
    expect(controller.model.annotationOperations, isEmpty);
    expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
    expect(controller.model.anchor, 7);
    expect(controller.model.focus, 9);
    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'a cancelled old create failure is not attributed to a newer selection',
    () async {
      final bridge = _ControlledBridge();
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      bridge.createCompleter = Completer<FlutterAnnotation>();
      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionExtended(3));
      controller.dispatch(const ReaderSelectionEnded());
      controller.dispatch(const ReaderSelectionCommitted());
      controller.dispatch(const ReaderSelectionStarted(7));
      controller.dispatch(const ReaderSelectionExtended(9));
      controller.dispatch(const ReaderSelectionEnded());
      bridge.createCompleter!.completeError(StateError('old create failed'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
      expect(controller.model.anchor, 7);
      expect(controller.model.focus, 9);
      expect(controller.model.selectionError, isNull);
      expect(controller.model.annotationError, isNull);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('a PDF zoom during a highlight delete cannot bring it back', () async {
    final bridge = _ControlledBridge(
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.pdf');
    expect(controller.model.annotations.single.id, 'one');

    bridge.deleteCompleter = Completer<bool>();
    controller.dispatch(const ReaderAnnotationDeleted('one'));
    final held = Completer<List<FlutterAnnotation>>();
    bridge.listCompleters.add(held);
    final listsBefore = bridge.listCalls;
    controller.dispatch(const ReaderTypographyChanged(zoom: 2));
    await Future<void>.delayed(Duration.zero);
    // The view reports a new box while the zoom waits: the zoom lands at the
    // latest layout, not the one it was asked at.
    final shown = controller.model.layout;
    controller.dispatch(
      ReaderLayoutChanged(
        ReaderLayout(
          scale: 2,
          width: 990,
          fontSize: shown.fontSize,
          lineSpacing: shown.lineSpacing,
          spread: true,
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    // A list asked for now is the store's view before the delete lands.
    final listedBeforeDelete = bridge.listCalls > listsBefore;

    bridge.deleteCompleter!.complete(true);
    await _waitUntil(() => controller.model.annotationOperations.isEmpty);
    await _waitUntil(() => bridge.listCalls > listsBefore);
    held.complete(listedBeforeDelete ? [_annotation('one')] : const []);
    await _waitUntil(
      () =>
          controller.model.layout.scale == 2 && !controller.model.relayoutBusy,
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      listedBeforeDelete,
      isFalse,
      reason: 'the zoom waits for the delete',
    );
    expect(controller.model.annotations, isEmpty);
    expect(controller.model.layout.width, 990);
    expect(controller.model.layout.spread, isTrue);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('a PDF paints its first page before its highlights load', () async {
    // RFD 16 keeps annotation loading off the open's critical path.
    final highlights = Completer<List<FlutterAnnotation>>();
    final bridge = _ControlledBridge(initialListCompleter: highlights);
    final controller = _epubController(bridge);
    controller.dispatch(const ReaderOpenRequested('/tmp/a.pdf'));
    await _waitUntil(() => bridge.listCalls == 1);

    expect(controller.model.pageImage, isNotNull);
    expect(controller.model.selectionSurface, isNotNull);
    expect(controller.model.contentState, ReaderContentState.ready);
    expect(controller.model.annotationsReady, isFalse);
    expect(controller.model.savedSelections, isEmpty);
    final page = controller.model.pageImage;

    highlights.complete([_annotation('saved')]);
    await bridge.waitForOp(1);
    expect(controller.model.annotationsReady, isTrue);
    expect(controller.model.annotations.single.id, 'saved');
    expect(
      controller.model.savedSelections.map((saved) => (saved.start, saved.end)),
      [(1, 3)],
    );
    expect(controller.model.pageImage, same(page));
    controller.dispose();
    await bridge.disposed.future;
  });

  for (final createFails in [false, true]) {
    test(
      'initial annotation load cannot be overtaken by a ${createFails ? 'failed' : 'successful'} save',
      () async {
        final initialList = Completer<List<FlutterAnnotation>>();
        final bridge = _ControlledBridge(initialListCompleter: initialList);
        final controller = _epubController(bridge);
        controller.dispatch(const ReaderOpenRequested('/tmp/a.epub'));
        while (bridge.selectionCalls == 0 || bridge.listCalls == 0) {
          await Future<void>.delayed(Duration.zero);
        }

        controller.dispatch(const ReaderSelectionStarted(4));
        controller.dispatch(const ReaderSelectionExtended(8));
        controller.dispatch(const ReaderSelectionEnded());
        controller.dispatch(const ReaderSelectionCommitted());
        expect(bridge.createCalls, 0);
        expect(controller.model.annotationsReady, isFalse);

        initialList.complete([_annotation('existing')]);
        await bridge.waitForOp(1);
        expect(controller.model.annotationsReady, isTrue);
        bridge.createCompleter = Completer<FlutterAnnotation>();
        controller.dispatch(const ReaderSelectionCommitted());
        expect(bridge.createCalls, 1);
        if (createFails) {
          bridge.createCompleter!.completeError(StateError('create failed'));
        } else {
          bridge.createCompleter!.complete(_annotation('created'));
        }
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(
          controller.model.annotations.map((item) => item.id),
          createFails
              ? orderedEquals(['existing'])
              : orderedEquals(['existing', 'created']),
        );
        expect(
          controller.model.selectionPhase,
          createFails
              ? ReaderSelectionPhase.selected
              : ReaderSelectionPhase.idle,
        );
        controller.dispose();
        await bridge.disposed.future;
      },
    );
  }

  test('reopen waits for an accepted annotation mutation', () async {
    final bridge = _ControlledBridge(
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.epub');
    final generation = controller.model.generation;
    bridge.updateCompleter = Completer<bool>();
    controller.dispatch(
      const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
    );
    controller.dispatch(const ReaderOpenRequested('/tmp/a.epub'));
    expect(controller.model.generation, generation);
    expect(bridge.openCalls, 1);

    bridge.updateCompleter!.complete(true);
    while (controller.model.annotationOperations.isNotEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    controller.dispatch(const ReaderOpenRequested('/tmp/a.epub'));
    await bridge.waitForOp(2);

    expect(bridge.openCalls, 2);
    expect(controller.model.generation, generation + 1);
    expect(
      controller.model.annotations.single.color,
      FlutterHighlightColor.green,
    );
    expect(
      controller.model.savedSelections.single.color,
      FlutterHighlightColor.green,
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  for (final format in [FlutterBookFormat.pdf]) {
    test(
      '$format relayout preserves resolved highlights and layout inputs',
      () async {
        final bridge = _ControlledBridge(
          format: format,
          initialAnnotations: _resolutionAnnotations(),
          immediateLists: true,
        );
        final controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        );
        await _openControlled(controller, bridge, '/tmp/book');
        const layout = ReaderLayout(scale: 2, width: 320, fontSize: 24);

        controller.dispatch(const ReaderLayoutChanged(layout));
        await bridge.waitForOp(2);

        expect(controller.model.layout, layout);
        expect(controller.model.relayoutBusy, isFalse);
        expect(
          controller.model.annotations.map((item) => item.resolution),
          orderedEquals([
            FlutterAnnotationResolution.recovered,
            FlutterAnnotationResolution.ambiguous,
            FlutterAnnotationResolution.orphaned,
          ]),
        );
        expect(controller.model.savedSelections, hasLength(1));
        // A PDF surface is laid out by the engine from its scale alone.
        expect(bridge.selectionLayouts, [
          const ReaderLayout(),
          const ReaderLayout(scale: 2),
        ]);
        // The raster is fitted to the box instead (fit page, with no height
        // reported yet, fits the width): the 612 pt fixture page at the
        // default width, then at the new one.
        expect(bridge.renderScales, [
          closeTo(680 / 612, .01),
          closeTo(320 / 612, .01),
        ]);
        controller.dispatch(const ReaderSelectionStarted(1));
        controller.dispatch(const ReaderSelectionExtended(3));
        controller.dispatch(const ReaderSelectionEnded());
        controller.dispatch(const ReaderSelectionCommitted());
        await bridge.waitForOp(3);
        expect(bridge.createdScales.single, 2);

        controller.dispose();
        await bridge.disposed.future;
      },
    );
  }

  test('stale PDF render is released without transfer or decode', () async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    var decodeCalls = 0;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) {
        decodeCalls += 1;
        return _testImage();
      },
    );
    await _openControlled(controller, bridge, '/tmp/book.pdf');
    final staleRender = Completer<FlutterRenderedBuffer>();
    bridge.renderCompleters.add(staleRender);
    const first = ReaderLayout(scale: 2, width: 300, fontSize: 20);
    const second = ReaderLayout(scale: 3, width: 400, fontSize: 22);

    controller.dispatch(const ReaderLayoutChanged(first));
    await _waitUntil(() => bridge.renderCalls == 2);
    controller.dispatch(const ReaderLayoutChanged(second));
    await bridge.waitForOp(2);
    final staleBuffer = _buffer(BigInt.from(20));
    staleRender.complete(staleBuffer);
    await bridge.waitForOp(3);

    expect(decodeCalls, 2, reason: 'only open and current relayout decode');
    // The engine copies and releases its buffer before the reader can tell
    // the render is stale; the stale pixels are then dropped undecoded.
    expect(
      bridge.releasedBuffers.where((item) => item == staleBuffer.handle),
      hasLength(1),
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  test('stale decoded image and annotation list never publish', () async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    final staleDecode = Completer<ui.Image>();
    var decodeCalls = 0;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) {
        decodeCalls += 1;
        return decodeCalls == 2 ? staleDecode.future : _testImage();
      },
    );
    await _openControlled(controller, bridge, '/tmp/book.pdf');
    const first = ReaderLayout(scale: 2, width: 300, fontSize: 20);
    const second = ReaderLayout(scale: 3, width: 400, fontSize: 22);
    controller.dispatch(const ReaderLayoutChanged(first));
    await _waitUntil(() => decodeCalls == 2);
    controller.dispatch(const ReaderLayoutChanged(second));
    await bridge.waitForOp(2);
    final staleImage = await _testImage();
    staleDecode.complete(staleImage);
    await bridge.waitForOp(3);
    expect(staleImage.debugDisposed, isTrue);
    expect(controller.model.layout, second);

    final staleList = Completer<List<FlutterAnnotation>>();
    bridge.listCompleters.add(staleList);
    const third = ReaderLayout(scale: 4, width: 500, fontSize: 24);
    const fourth = ReaderLayout(scale: 5, width: 600, fontSize: 26);
    controller.dispatch(const ReaderLayoutChanged(third));
    await _waitUntil(() => bridge.listCalls == 3);
    controller.dispatch(const ReaderLayoutChanged(fourth));
    await bridge.waitForOp(4);
    staleList.complete([_annotation('stale')]);
    await bridge.waitForOp(5);
    expect(controller.model.layout, fourth);
    expect(controller.model.annotations, isEmpty);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('failed relayout is not automatically retried', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    final failure = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(failure);
    const layout = ReaderLayout(scale: 2, width: 300, fontSize: 20);
    controller.dispatch(const ReaderLayoutChanged(layout));
    failure.completeError(StateError('persistent failure'));
    await bridge.waitForOp(2);

    controller.dispatch(const ReaderLayoutChanged(layout));
    await Future<void>.delayed(Duration.zero);
    expect(bridge.selectionCalls, 2);
    expect(controller.model.relayoutBusy, isFalse);
    // The rendered page stays up, so a PDF page whose text layout failed
    // reports a selection failure, recorded once and not retried.
    expect(
      controller.model.selectionError,
      'The operation could not be completed.',
    );
    expect(controller.model.relayoutError, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('failed relayout allocation remains the next open layout', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    const desired = ReaderLayout(scale: 2, width: 300, fontSize: 20);
    bridge.failCancellationCreation = true;
    controller.dispatch(const ReaderLayoutChanged(desired));
    expect(controller.model.relayoutError, isNotNull);

    bridge.failCancellationCreation = false;
    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
    await bridge.waitForOp(2);

    expect(bridge.selectionLayouts.last.scale, desired.scale);
    // The layout failure belonged to the replaced document: the release path
    // clears it, so the new document cannot inherit a stale "Layout failed"
    // alert (a successful open whose requested layout already matches the
    // committed one never runs a relayout that would clear it later).
    expect(controller.model.relayoutError, isNull);
    expect(controller.model.document, isNotNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'layout changes during open are applied by a follow-up effect',
    () async {
      final bridge = _ControlledBridge(immediateLists: true);
      final controller = _epubController(bridge);
      const layout = ReaderLayout(scale: 2, width: 300, fontSize: 20);
      controller.dispatch(const ReaderOpenRequested('/tmp/book.epub'));
      controller.dispatch(const ReaderLayoutChanged(layout));
      await bridge.waitForOp(2);

      expect(bridge.selectionLayouts.map((layout) => layout.scale), [
        1,
        layout.scale,
      ]);
      expect(controller.model.layout, layout);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('failed superseding allocation leaves active relayout valid', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    final activeSelection = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(activeSelection);
    const active = ReaderLayout(scale: 2, width: 300, fontSize: 20);
    const rejected = ReaderLayout(scale: 3, width: 400, fontSize: 22);
    controller.dispatch(const ReaderLayoutChanged(active));
    await _waitUntil(() => bridge.selectionCalls == 2);
    final activeCancellation = bridge.createdCancellations.last;
    bridge.failCancellationCreation = true;
    controller.dispatch(const ReaderLayoutChanged(rejected));

    expect(controller.model.relayoutBusy, isTrue);
    expect(bridge.cancelled, isNot(contains(activeCancellation)));
    activeSelection.complete(_surface(BigInt.from(20), raster: true));
    await bridge.waitForOp(2);
    expect(controller.model.layout, active);
    expect(controller.model.relayoutBusy, isFalse);
    bridge.failCancellationCreation = false;
    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
    await bridge.waitForOp(3);
    expect(bridge.selectionLayouts.last.scale, rejected.scale);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('successful relayout restores annotation readiness', () async {
    final bridge = _ControlledBridge(immediateLists: true)..listFailure = true;
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    expect(controller.model.annotationsReady, isFalse);
    bridge.listFailure = false;
    controller.dispatch(
      const ReaderLayoutChanged(
        ReaderLayout(scale: 2, width: 300, fontSize: 20),
      ),
    );
    await bridge.waitForOp(2);
    expect(controller.model.annotationsReady, isTrue);
    expect(controller.model.annotationError, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('viewport reports during open preserve restored zoom', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      immediateLists: true,
      initialReadingState: FlutterReadingState(unit: BigInt.zero, zoom: 2.5),
    );
    final controller = _epubController(bridge);
    controller.dispatch(const ReaderOpenRequested('/books/a.epub', bookId: 7));
    controller.dispatch(
      const ReaderLayoutChanged(
        ReaderLayout(scale: 1, width: 320, fontSize: 24),
      ),
    );
    await bridge.waitForOp(2);

    expect(
      controller.model.layout,
      const ReaderLayout(scale: 2.5, width: 320, fontSize: 24),
    );
    expect(bridge.selectionLayouts.map((layout) => layout.scale), [2.5, 2.5]);
    controller.dispatch(
      const ReaderViewportChanged(
        ReaderLayout(scale: 1, width: 400, fontSize: 26),
      ),
    );
    await bridge.waitForOp(3);
    expect(
      controller.model.layout,
      const ReaderLayout(scale: 2.5, width: 400, fontSize: 26),
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  testWidgets('automatic PDF open uses configured zoom without saved state', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/book.pdf',
          initialSettings: const FlutterReaderSettings(
            continuous: false,
            theme: 'light',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 2.75,
          ),
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(bridge.renderScales.first, 2.75);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('PDF fit modes and reader modes select distinct presentations', (
    tester,
  ) async {
    Future<void> verify({
      required double zoom,
      required bool continuous,
      required String fitKey,
      required String modeKey,
    }) async {
      final bridge = _ControlledBridge(
        format: FlutterBookFormat.pdf,
        immediateLists: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            initialPath: '/books/book.pdf',
            initialSettings: FlutterReaderSettings(
              continuous: continuous,
              theme: 'light',
              epubFontSize: 18,
              epubLineSpacing: 1.5,
              pdfZoom: zoom,
            ),
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey(fitKey)), findsOneWidget);
      expect(find.byKey(ValueKey(modeKey)), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    }

    await verify(
      zoom: 0,
      continuous: false,
      fitKey: 'reader-fit-contain',
      modeKey: 'reader-paginated-presentation',
    );
    await verify(
      zoom: -1,
      continuous: false,
      fitKey: 'reader-fit-fitWidth',
      modeKey: 'reader-paginated-presentation',
    );
    await verify(
      zoom: 0,
      continuous: true,
      fitKey: 'reader-fit-contain',
      modeKey: 'reader-continuous-presentation',
    );
  });

  testWidgets('the relayout progress row keeps its place above the page box', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/book.pdf',
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final entry = find
        .ancestor(of: find.byType(ShadInput), matching: find.byType(Column))
        .first;
    final idle = tester.getSize(entry).height;

    // A larger window renders the fitted page again; the progress bar shows
    // while it renders without taking room from the box it is fitted to.
    final held = Completer<FlutterRenderedBuffer>();
    bridge.renderCompleters.add(held);
    final renders = bridge.renderCalls;
    tester.view.physicalSize = const Size(900, 720);
    for (var frame = 0; frame < 10; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(bridge.renderCalls, greaterThan(renders));
    expect(find.byType(ShadProgress), findsOneWidget);
    expect(tester.getSize(entry).height, idle);

    held.complete(_buffer(BigInt.from(40)));
    await tester.pumpAndSettle();
    expect(find.byType(ShadProgress), findsNothing);
    expect(tester.getSize(entry).height, idle);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('continuous fit-width and manual PDF content remain reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> verify({
      required double zoom,
      required bool continuous,
    }) async {
      final bridge = _ControlledBridge(
        format: FlutterBookFormat.pdf,
        immediateLists: true,
      );
      FlutterSelectionSurface largeSurface(int id) => FlutterSelectionSurface(
        width: 800,
        height: 1200,
        text: 'large page',
        copyEligible: true,
        endpoints: const [],
        graphemeBoundaries: Uint32List.fromList([0, 10]),
        wordBoundaries: Uint32List.fromList([0, 10]),
        visualLines: const [],
      );
      // The reader relayouts when the document loads (the edge columns of the
      // restored composition appear), so every request gets a large surface.
      bridge.selectionCompleters
        ..add(Completer<FlutterSelectionSurface>()..complete(largeSurface(30)))
        ..add(Completer<FlutterSelectionSurface>()..complete(largeSurface(31)))
        ..add(Completer<FlutterSelectionSurface>()..complete(largeSurface(32)))
        ..add(Completer<FlutterSelectionSurface>()..complete(largeSurface(33)));
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            initialPath: '/books/book.pdf',
            initialSettings: FlutterReaderSettings(
              continuous: continuous,
              theme: 'light',
              epubFontSize: 18,
              epubLineSpacing: 1.5,
              pdfZoom: zoom,
            ),
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final presentation = find.byKey(
        ValueKey(
          continuous
              ? 'reader-continuous-presentation'
              : 'reader-paginated-presentation',
        ),
      );
      final scrollables = find.descendant(
        of: presentation,
        matching: find.byType(Scrollable),
      );
      final directions = tester
          .widgetList<Scrollable>(scrollables)
          .map((widget) => widget.axisDirection)
          .toSet();
      expect(directions, contains(AxisDirection.down));
      if (zoom > 0) expect(directions, contains(AxisDirection.right));
      for (final element in scrollables.evaluate()) {
        final state = tester.state<ScrollableState>(
          find.byWidget(element.widget),
        );
        expect(
          state.position.maxScrollExtent,
          greaterThan(0),
          reason: 'zoom=$zoom direction=${state.axisDirection}',
        );
      }

      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    }

    await verify(zoom: -1, continuous: true);
    await verify(zoom: 2, continuous: false);
  });

  testWidgets(
    'fit-width PDF maps pointer input on a scrolled asymmetric page',
    (tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final bridge = _ControlledBridge(
        format: FlutterBookFormat.pdf,
        logicalUnitCount: 2,
        immediateLists: true,
      );
      FlutterSelectionSurface asymmetricSurface(int id) =>
          FlutterSelectionSurface(
            width: 200,
            height: 600,
            text: 'lower-page text',
            copyEligible: true,
            endpoints: [
              FlutterSelectionEndpoint(
                offset: BigInt.one,
                rangeStart: BigInt.one,
                rangeEnd: BigInt.from(2),
                rect: const FlutterSelectionRect(
                  left: 20,
                  top: 500,
                  right: 40,
                  bottom: 520,
                ),
              ),
              FlutterSelectionEndpoint(
                offset: BigInt.from(2),
                rangeStart: BigInt.from(2),
                rangeEnd: BigInt.from(3),
                rect: const FlutterSelectionRect(
                  left: 70,
                  top: 540,
                  right: 90,
                  bottom: 560,
                ),
              ),
            ],
            graphemeBoundaries: Uint32List.fromList([0, 1, 2, 3]),
            wordBoundaries: Uint32List.fromList([0, 3]),
            visualLines: const [],
          );
      bridge.selectionCompleters
        ..add(
          Completer<FlutterSelectionSurface>()..complete(asymmetricSurface(40)),
        )
        ..add(
          Completer<FlutterSelectionSurface>()..complete(asymmetricSurface(41)),
        )
        ..add(
          Completer<FlutterSelectionSurface>()..complete(asymmetricSurface(42)),
        )
        ..add(
          Completer<FlutterSelectionSurface>()..complete(asymmetricSurface(43)),
        );
      Future<void> disposeReader() async {
        if (bridge.disposed.isCompleted) return;
        await tester.pumpWidget(const SizedBox());
        await bridge.disposed.future;
      }

      addTearDown(disposeReader);
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            initialPath: '/books/book.pdf',
            initialSettings: const FlutterReaderSettings(
              continuous: false,
              theme: 'light',
              epubFontSize: 18,
              epubLineSpacing: 1.5,
              pdfZoom: -1,
            ),
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await dismissReaderZonesHint(tester);

      final pagePaint = find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is PagePainter,
      );
      expect(find.text('Search this document'), findsNothing);
      final contentSize = tester.getSize(
        find.byKey(const ValueKey('reader-content-semantics')),
      );
      expect(contentSize.width, greaterThan(0));
      expect(contentSize.height, greaterThan(0));
      expect(tester.getSize(pagePaint).height, greaterThan(900));
      final verticalScroll = find.descendant(
        of: find.byKey(const ValueKey('reader-paginated-presentation')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      expect(verticalScroll, findsOneWidget);
      final position = tester.state<ScrollableState>(verticalScroll).position;
      await tester.flingFrom(
        const Offset(200, 250),
        const Offset(0, -200),
        1000,
      );
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(find.byKey(const ValueKey('selection-actions')), findsNothing);
      position.jumpTo(position.maxScrollExtent - 12);
      await tester.pump();

      final pageTopLeft = tester.getTopLeft(pagePaint);
      final pageSize = tester.getSize(pagePaint);
      final endpointCenter =
          pageTopLeft +
          Offset(pageSize.width * 30 / 200, pageSize.height * 510 / 600);
      final dragTarget =
          pageTopLeft +
          Offset(pageSize.width * 80 / 200, pageSize.height * 550 / 600);
      final viewport = tester.getRect(
        find.byKey(const ValueKey('reader-content-semantics')),
      );
      expect(viewport.contains(endpointCenter), isTrue);
      expect(viewport.contains(dragTarget), isTrue);
      final gesture = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await gesture.down(endpointCenter);
      await gesture.moveTo(dragTarget);
      await gesture.up();
      await tester.pump();
      final actions = find.byKey(const ValueKey('selection-actions'));
      expect(actions, findsOneWidget);
      expect(viewport.contains(tester.getRect(actions).topLeft), isTrue);
      expect(viewport.contains(tester.getRect(actions).bottomRight), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(actions, findsNothing);

      bridge.selectionCompleters.add(
        Completer<FlutterSelectionSurface>()..complete(asymmetricSurface(42)),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      final nextVerticalScroll = find.descendant(
        of: find.byKey(const ValueKey('reader-paginated-presentation')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      expect(
        tester.state<ScrollableState>(nextVerticalScroll).position.pixels,
        0,
      );

      await disposeReader();
    },
  );

  testWidgets('reader applies the persisted dark theme', (tester) async {
    final bridge = _ControlledBridge(immediateLists: true);
    bridge.selectionCompleters.add(
      Completer<FlutterSelectionSurface>()..complete(
        FlutterSelectionSurface(
          width: 352,
          height: 1200,
          text: 'dark chapter',
          copyEligible: true,
          endpoints: const [],
          graphemeBoundaries: Uint32List.fromList([0, 12]),
          wordBoundaries: Uint32List.fromList([0, 12]),
          visualLines: const [],
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          fontFamily: 'Inter',
          fontFamilyFallback: const ['Noto Sans JP'],
        ),
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/book.epub',
          initialSettings: const FlutterReaderSettings(
            continuous: false,
            theme: 'dark',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 0,
          ),
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scaffoldContext = tester.element(find.byType(Scaffold));
    final theme = Theme.of(scaffoldContext);
    // Night uses dark reader chrome as well as dark document paper, even
    // when the embedding application supplies a light theme.
    expect(theme.brightness, Brightness.dark);
    expect(theme.textTheme.bodyMedium?.fontFamily, 'Inter');
    expect(
      theme.textTheme.bodyMedium?.fontFamilyFallback,
      contains('Noto Sans JP'),
    );
    expect(theme.textTheme.bodyMedium?.color, ShosaiTokens.appDarkForeground);
    expect(theme.scaffoldBackgroundColor, ShosaiTokens.appDarkBackground);
    final documentPainter =
        tester
                .widget<CustomPaint>(
                  find.byWidgetPredicate(
                    (widget) =>
                        widget is CustomPaint && widget.painter is PagePainter,
                  ),
                )
                .painter
            as PagePainter;
    expect(documentPainter.backgroundColor, ShosaiTokens.readerDarkBackground);
    expect(documentPainter.foregroundColor, ShosaiTokens.readerDarkText);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('dark reader keeps the no-document body legible', (tester) async {
    final bridge = _ControlledBridge(immediateLists: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialSettings: const FlutterReaderSettings(
            continuous: false,
            theme: 'dark',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 0,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // With no book the welcome body still follows Night's dark stage and
    // uses its muted light ink, not the light application's muted dark ink.
    final welcome = tester.widget<Text>(
      find.textContaining('local document path'),
    );
    expect(welcome.style?.color, ShosaiTokens.colorDarkInkMuted);
    final scaffoldContext = tester.element(find.byType(Scaffold));
    expect(Theme.of(scaffoldContext).brightness, Brightness.dark);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('automatic PDF open renders the fitted page at the device '
      'pixel ratio', (tester) async {
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/book.pdf',
          initialSettings: const FlutterReaderSettings(
            continuous: false,
            theme: 'light',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 0,
          ),
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The page is fitted to the document box and rendered at three device
    // pixels per logical pixel, so it is sharp at the size it is shown.
    final box = tester.getSize(_documentArea);
    final fit = math.min(box.width / 612, box.height / 792);
    expect(bridge.renderScales.last, closeTo(fit * 3, .011));
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  group('PDF spreads', () {
    Future<void> drain() async {
      for (var turn = 0; turn < 30; turn += 1) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<ReaderController> openSpread(_ControlledBridge bridge) async {
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        baseScale: 1,
      );
      controller.dispatch(
        const ReaderViewportChanged(
          ReaderLayout(width: 1000, spread: true),
          height: 600,
          devicePixelRatio: 1,
        ),
      );
      controller.dispatch(
        ReaderOpenRequested('/tmp/book.pdf', bookId: bridge.bookId),
      );
      await bridge.waitForOp(1);
      await drain();
      return controller;
    }

    test('a spread whose text cannot be read still shows and counts both '
        'pages', () async {
      final bridge = _ControlledBridge(
        logicalUnitCount: 4,
        immediateLists: true,
        selectionFailure: true,
      );
      final controller = await openSpread(bridge);
      // The cover is shown alone; pages 2 and 3 make the first spread.
      controller.dispatch(const ReaderUnitRequested(1));
      await drain();
      expect(controller.model.selectionError, isNotNull);
      expect(bridge.renderUnits, containsAll([1, 2]));
      expect(controller.model.pdfSpread?.facingUnit, 2);
      expect(controller.model.progress.lastOrdinal, 3);

      controller.dispatch(const ReaderUnitRequested(3));
      await drain();
      expect(controller.model.unit, 3);
      expect(controller.model.progress.percentage, 100);
      controller.dispose();
      await bridge.disposed.future;
    });

    // With no text, a spread has no offsets to tell its pages apart: a place
    // in the first page's text must not read as a place on the second.
    for (final failing in ['opening', 'a relayout']) {
      test('a place on a spread\'s first page stays there when its text '
          'cannot be read on $failing', () async {
        final bridge = _ControlledBridge(
          bookId: 7,
          logicalUnitCount: 4,
          immediateLists: true,
          selectionFailure: failing == 'opening',
          initialReadingState: FlutterReadingState(
            unit: BigInt.one,
            offset: BigInt.from(10),
            zoom: 1,
          ),
        );
        final controller = await openSpread(bridge);
        expect(controller.model.pdfSpread?.facingUnit, 2);
        bridge.selectionFailure = true;
        controller.dispatch(
          const ReaderViewportChanged(
            ReaderLayout(width: 1100, spread: true),
            height: 600,
            devicePixelRatio: 1,
          ),
        );
        await drain();
        expect(controller.model.selectionError, isNotNull);
        expect(controller.model.pdfSpread?.textShift, 0);
        expect(controller.model.readingLocation.unit, 1);
        expect(bridge.savedReadingStates.last.unit.toInt(), 1);
        controller.dispose();
        await bridge.disposed.future;
      });
    }

    test('a fitted render retry on a spread\'s second page finishes while '
        'its box moves', () async {
      final bridge = _ControlledBridge(
        logicalUnitCount: 4,
        immediateLists: true,
      );
      final controller = await openSpread(bridge);
      controller.dispatch(const ReaderUnitRequested(2));
      await drain();
      expect(controller.model.unit, 1);
      expect(controller.model.readingLocation.unit, 2);
      void report(double height) => controller.dispatch(
        ReaderViewportChanged(
          const ReaderLayout(width: 2000, spread: true),
          height: height,
          devicePixelRatio: 1,
        ),
      );

      // Two 612 × 792 pt pages 2000 px wide are fitted to the box height.
      report(400);
      await drain();
      bridge.renderFailure = true;
      report(700);
      await drain();
      expect(controller.model.relayoutError, isNotNull);
      bridge.renderFailure = false;
      final held = Completer<FlutterRenderedBuffer>();
      bridge.renderCompleters.add(held);
      final failed = bridge.renderScales.length;
      report(630);
      await drain();
      expect(bridge.renderScales.length, greaterThan(failed));
      final retried = bridge.renderScales.length;
      // A box 4 px shorter while the retry renders waits for it.
      report(626);
      await drain();
      expect(bridge.renderScales, hasLength(retried));
      expect(controller.model.relayoutError, isNotNull);
      held.complete(_buffer(BigInt.from(40)));
      await drain();
      expect(controller.model.readingLocation.unit, 2);
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a book opened at a match on a spread\'s second page selects it '
        'there', () async {
      final bridge = _ControlledBridge(
        logicalUnitCount: 4,
        immediateLists: true,
      );
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        baseScale: 1,
      );
      controller.dispatch(
        const ReaderViewportChanged(
          ReaderLayout(width: 1000, spread: true),
          height: 600,
          devicePixelRatio: 1,
        ),
      );
      controller.dispatch(
        const ReaderOpenRequested(
          '/tmp/book.pdf',
          place: ReaderPlace(2, offset: 2, length: 3),
        ),
      );
      await bridge.waitForOp(1);
      await drain();
      final model = controller.model;
      expect(model.unit, 1, reason: 'the spread of pages 2 and 3');
      expect(model.readingLocation.unit, 2);
      expect(model.selectionPhase, ReaderSelectionPhase.selected);
      final shift = model.pdfSpread!.textShift;
      expect((model.anchor, model.focus), (2 + shift, 5 + shift));
      controller.dispose();
      await bridge.disposed.future;
    });

    test('the last spread of an odd-page PDF is saved as finished', () async {
      final bridge = _ControlledBridge(
        bookId: 7,
        logicalUnitCount: 5,
        immediateLists: true,
      );
      final controller = await openSpread(bridge);
      controller.dispatch(const ReaderUnitRequested(3));
      await drain();
      expect(controller.model.progress.percentage, 100);
      final saved = bridge.savedReadingStates.last;
      expect(saved.unit.toInt(), 3);
      expect(saved.lastUnit?.toInt(), 4);
      controller.dispose();
      await bridge.disposed.future;
    });

    test(
      'a recovered selection surface marks the requested facing page',
      () async {
        final bridge = _ControlledBridge(
          logicalUnitCount: 4,
          immediateLists: true,
        );
        final controller = _epubController(bridge, renderPdfAhead: false);
        void report(double height) => controller.dispatch(
          ReaderViewportChanged(
            const ReaderLayout(width: 5000, spread: true),
            height: height,
            devicePixelRatio: 1,
          ),
        );
        report(396);
        await _openControlled(controller, bridge, '/tmp/book.pdf');
        await drain();
        final held = Completer<FlutterRenderedBuffer>();
        bridge.renderCompleters.add(held);
        controller.dispatch(const ReaderUnitRequested(2, offset: 2, length: 3));
        await drain();
        report(594);
        bridge.selectionFailure = true;
        held.complete(_buffer(BigInt.from(60)));
        await drain();
        expect(controller.model.selectionSurface, isNull);

        bridge.selectionFailure = false;
        report(792);
        await drain();
        final model = controller.model;
        expect(model.readingLocation.unit, 2);
        expect(model.pdfSpread!.unitOf(model.anchor!, model.unit), 2);
        // The first page contains the fixture's 24 Unicode scalars.
        expect((model.anchor, model.focus), (26, 29));
        controller.dispose();
        await bridge.disposed.future;
      },
    );
  });

  group('fitted PDF rasters', () {
    // The fixture page is 612 × 792 pt. A box 5000 px wide is limited by its
    // height, so the fitted scale is the height over 792 at the pixel ratio.
    const width = 5000.0;

    Future<void> drain() async {
      for (var turn = 0; turn < 30; turn += 1) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<(ReaderController, _ControlledBridge)> open({
      List<FlutterAnnotation> annotations = const [],
    }) async {
      final bridge = _ControlledBridge(
        initialAnnotations: annotations,
        immediateLists: true,
      );
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        baseScale: 1,
      );
      await _openControlled(controller, bridge, '/tmp/book.pdf');
      controller.dispatch(
        const ReaderViewportChanged(
          ReaderLayout(width: width),
          height: 396,
          devicePixelRatio: 1,
        ),
      );
      await drain();
      expect(bridge.renderScales.last, closeTo(.5, 1e-9));
      return (controller, bridge);
    }

    void report(
      ReaderController controller,
      double height, {
      double devicePixelRatio = 1,
    }) => controller.dispatch(
      ReaderViewportChanged(
        const ReaderLayout(width: width),
        height: height,
        devicePixelRatio: devicePixelRatio,
      ),
    );

    test('a search match a book opens at stays marked through its fitted '
        'render', () async {
      final bridge = _ControlledBridge(immediateLists: true);
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        baseScale: 1,
      );
      void report(double height) => controller.dispatch(
        ReaderViewportChanged(
          const ReaderLayout(width: width),
          height: height,
          devicePixelRatio: 1,
        ),
      );
      report(396);
      final held = Completer<FlutterRenderedBuffer>();
      bridge.renderCompleters.add(held);
      controller.dispatch(
        const ReaderOpenRequested(
          '/tmp/book.pdf',
          place: ReaderPlace(0, offset: 2, length: 3),
        ),
      );
      while (bridge.renderScales.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      // The box grows while the page renders: once it is in, the page
      // renders again to fit.
      report(594);
      held.complete(_buffer(BigInt.from(40)));
      await drain();
      await drain();
      expect(bridge.renderScales, hasLength(2));
      expect(bridge.renderScales.last, closeTo(.75, 1e-9));
      expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
      expect((controller.model.anchor, controller.model.focus), (2, 5));
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a new pixel ratio renders the page again at it', () async {
      final (controller, bridge) = await open();
      report(controller, 396, devicePixelRatio: 2);
      await drain();
      expect(bridge.renderScales.last, closeTo(1, 1e-9));
      expect(controller.model.layout.scale, 1, reason: 'the zoom is kept');
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a failed render does not count as the displayed raster', () async {
      final (controller, bridge) = await open();
      bridge.renderFailure = true;
      report(controller, 792);
      await drain();
      expect(bridge.renderScales.last, closeTo(1, 1e-9));
      bridge.renderFailure = false;
      final renders = bridge.renderScales.length;
      // 0.75 needs a new raster over the displayed 0.5 one; measured against
      // the failed 1.0 it would look sharp enough.
      report(controller, 594);
      await drain();
      expect(bridge.renderScales, hasLength(renders + 1));
      expect(bridge.renderScales.last, closeTo(.75, 1e-9));
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a failed fitted render is not retried for every few pixels its '
        'alert and progress bar move the box', () async {
      final (controller, bridge) = await open();
      bridge.renderFailure = true;
      report(controller, 792);
      await drain();
      expect(controller.model.relayoutError, isNotNull);
      // The alert row takes a tenth of the box: one retry at the new size.
      final failed = bridge.renderScales.length;
      report(controller, 712.8);
      await drain();
      expect(bridge.renderScales, hasLength(failed + 1));
      expect(bridge.renderScales.last, closeTo(.9, 1e-9));
      // The relayout progress bar comes and goes by 4 px; the alert stays.
      for (final height in [708.8, 712.8, 708.8, 712.8]) {
        report(controller, height);
        await drain();
      }
      expect(bridge.renderScales, hasLength(failed + 1));
      expect(controller.model.relayoutError, isNotNull);

      // A real resize asks again, and a render that succeeds clears it.
      bridge.renderFailure = false;
      report(controller, 1584);
      await drain();
      expect(bridge.renderScales.last, closeTo(2, 1e-9));
      expect(controller.model.relayoutError, isNull);
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a retry keeps its alert while the box moves under it, at a place '
        'in the page', () async {
      final (controller, bridge) = await open();
      controller.dispatch(const ReaderBookmarkNavigated(0, offset: 5));
      await drain();
      expect(controller.model.readingOffset, 5);
      bridge.renderFailure = true;
      report(controller, 792);
      await drain();
      expect(controller.model.relayoutError, isNotNull);

      // The alert row takes a tenth of the box: one retry at the new size,
      // held in flight while the progress bar takes 4 px more.
      bridge.renderFailure = false;
      final held = Completer<FlutterRenderedBuffer>();
      bridge.renderCompleters.add(held);
      final failed = bridge.renderScales.length;
      report(controller, 712.8);
      await drain();
      expect(bridge.renderScales, hasLength(failed + 1));
      report(controller, 708.8);
      await drain();
      expect(bridge.renderScales, hasLength(failed + 1));
      expect(controller.model.relayoutError, isNotNull);

      held.completeError(StateError('render failed'));
      await drain();
      for (final height in [712.8, 708.8, 712.8]) {
        report(controller, height);
        await drain();
      }
      expect(bridge.renderScales, hasLength(failed + 1));
      expect(controller.model.relayoutError, isNotNull);
      expect(controller.model.readingOffset, 5);
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a resize waits for a highlight write, then renders the latest '
        'box', () async {
      final (controller, bridge) = await open(
        annotations: _resolutionAnnotations(),
      );
      final annotation = controller.model.annotations.first;
      controller.dispatch(
        ReaderAnnotationUpdated(
          annotation.id,
          FlutterHighlightColor.green,
          annotation.body,
        ),
      );
      await drain();
      expect(controller.model.annotationOperations, isNotEmpty);
      final renders = bridge.renderScales.length;
      report(controller, 792);
      await drain();
      report(controller, 990);
      await drain();
      expect(bridge.renderScales, hasLength(renders));
      bridge.updateCompleter!.complete(true);
      await drain();
      expect(bridge.renderScales, hasLength(renders + 1));
      expect(bridge.renderScales.last, closeTo(990 / 792, 1e-9));
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a resize during a render is replayed when it finishes', () async {
      final (controller, bridge) = await open();
      final held = Completer<FlutterRenderedBuffer>();
      bridge.renderCompleters.add(held);
      report(controller, 792);
      await drain();
      expect(bridge.renderScales.last, closeTo(1, 1e-9));
      report(controller, 1584);
      await drain();
      held.complete(
        FlutterRenderedBuffer(
          handle: FlutterBufferHandle(
            registry: BigInt.one,
            id: BigInt.from(99),
          ),
          width: 1,
          height: 1,
          byteLen: BigInt.from(4),
        ),
      );
      await drain();
      expect(bridge.renderScales.last, closeTo(2, 1e-9));
      controller.dispose();
      await bridge.disposed.future;
    });

    test(
      'viewport animation keeps a page jump and fits its final box',
      () async {
        final bridge = _ControlledBridge(
          logicalUnitCount: 3,
          immediateLists: true,
        );
        final announced = <String>[];
        final controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
          renderPdfAhead: false,
          selectionAnnouncer: (text) async => announced.add(text),
        );
        report(controller, 396);
        await _openControlled(controller, bridge, '/tmp/book.pdf');
        await drain();
        final held = Completer<FlutterRenderedBuffer>();
        bridge.renderCompleters.add(held);
        final renders = bridge.renderScales.length;
        controller.dispatch(const ReaderUnitRequested(2, offset: 2, length: 3));
        await drain();
        expect(bridge.renderScales.last, closeTo(.5, 1e-9));

        // Dismissing the keyboard reports several heights while the same
        // target is decoding. A display change also updates its pixel ratio.
        for (final height in [420.0, 450.0, 500.0, 550.0, 594.0]) {
          report(controller, height, devicePixelRatio: 2);
          await drain();
        }
        expect(controller.model.unit, 0, reason: 'the jump is still decoding');
        expect(bridge.renderScales, hasLength(renders + 1));
        held.complete(_buffer(BigInt.from(99)));
        await drain();

        expect(controller.model.unit, 2);
        expect(controller.model.readingOffset, 2);
        expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
        expect((controller.model.anchor, controller.model.focus), (2, 5));
        expect(announced, ['Selected text: lec']);
        expect(controller.model.relayoutBusy, isFalse);
        expect(controller.model.relayoutError, isNull);
        // Keep the completed navigation, then sharpen it once at the latest
        // height and pixel ratio, rather than decoding every intermediate box.
        expect(bridge.renderScales, hasLength(renders + 2));
        expect(bridge.renderScales.last, closeTo(1.5, 1e-9));
        expect(bridge.renderUnits.skip(renders), [2, 2]);
        controller.dispose();
        await bridge.disposed.future;
      },
    );

    test('a refit cannot hide a failed page jump', () async {
      final bridge = _ControlledBridge(
        logicalUnitCount: 3,
        immediateLists: true,
      );
      final controller = _epubController(bridge, renderPdfAhead: false);
      report(controller, 396);
      await _openControlled(controller, bridge, '/tmp/book.pdf');
      await drain();
      final held = Completer<FlutterRenderedBuffer>();
      final refit = Completer<FlutterRenderedBuffer>();
      bridge.renderCompleters.addAll([held, refit]);
      controller.dispatch(const ReaderUnitRequested(2, offset: 2, length: 3));
      await drain();
      report(controller, 594, devicePixelRatio: 2);
      held.completeError(
        const FlutterBridgeError(
          kind: FlutterBridgeErrorKind.malformed,
          message: 'target page',
        ),
      );
      await drain();
      final navigationError = controller.model.relayoutError;
      expect(navigationError, contains('Try another copy of the file'));
      refit.completeError(
        const FlutterBridgeError(
          kind: FlutterBridgeErrorKind.limitExceeded,
          message: 'old page',
        ),
      );
      await drain();

      expect(controller.model.unit, 0);
      expect(controller.model.relayoutBusy, isFalse);
      expect(controller.model.relayoutError, navigationError);
      // Another passive fit still concerns the old page, not the failed jump.
      report(controller, 792, devicePixelRatio: 2);
      await drain();
      expect(controller.model.unit, 0);
      expect(controller.model.relayoutError, navigationError);

      // An explicit retry replaces the failure and can reach the target.
      controller.dispatch(const ReaderUnitRequested(2, offset: 2, length: 3));
      await drain();
      expect(controller.model.unit, 2);
      expect(controller.model.relayoutError, isNull);
      expect((controller.model.anchor, controller.model.focus), (2, 5));
      controller.dispose();
      await bridge.disposed.future;
    });

    test('a small fitted scale is not rounded away', () async {
      final (controller, bridge) = await open();
      // 11.6 / 792 is 0.0146…: rounded to hundredths it would be 0.01, a
      // raster a third smaller than its box.
      report(controller, 11.6);
      await drain();
      expect(bridge.renderScales.last, closeTo(11.6 / 792, 1e-9));
      controller.dispose();
      await bridge.disposed.future;
    });
  });

  test('viewport changes preserve an in-flight navigation target', () async {
    final bridge = _ControlledBridge(logicalUnitCount: 3, immediateLists: true);
    // Each engine call is scripted in order, so nothing renders ahead.
    final controller = _epubController(bridge, renderPdfAhead: false);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    final stale = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(stale);

    controller.dispatch(const ReaderUnitRequested(1, offset: 17, length: 3));
    await _waitUntil(() => bridge.selectionCalls == 2);
    controller.dispatch(
      const ReaderViewportChanged(
        ReaderLayout(scale: 1, width: 400, fontSize: 22),
      ),
    );
    await bridge.waitForOp(2);

    expect(bridge.selectionUnits, [0, 1, 1]);
    expect(controller.model.unit, 1);
    expect(controller.model.readingOffset, 17);
    expect(controller.model.anchor, 17);
    expect(controller.model.focus, 20);
    stale.complete(_surface(BigInt.from(30), raster: true));
    await Future<void>.delayed(Duration.zero);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('note completion during relayout reports a retryable error', () async {
    final bridge = _ControlledBridge(
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    final editor = Completer<String?>();
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      noteEditor: (_) => editor.future,
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');
    controller.dispatch(const ReaderAnnotationNoteRequested('one'));
    final pendingLayout = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(pendingLayout);
    controller.dispatch(
      const ReaderLayoutChanged(
        ReaderLayout(scale: 2, width: 300, fontSize: 20),
      ),
    );
    await _waitUntil(() => controller.model.relayoutBusy);
    editor.complete('unsaved note');
    await Future<void>.delayed(Duration.zero);

    expect(controller.model.annotationError, contains('Try again'));
    expect(bridge.updateCalls, 0);
    pendingLayout.complete(_surface(BigInt.from(20), raster: true));
    await bridge.waitForOp(2);
    expect(controller.model.annotationError, contains('Try again'));
    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'selection notes cannot be started or silently lost during relayout',
    () async {
      final bridge = _ControlledBridge(immediateLists: true);
      final editors = <Completer<String?>>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        noteEditor: (_) {
          final editor = Completer<String?>();
          editors.add(editor);
          return editor.future;
        },
      );
      await _openControlled(controller, bridge, '/tmp/book.epub');
      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionExtended(3));
      controller.dispatch(const ReaderSelectionEnded());
      controller.dispatch(const ReaderSelectionNoteRequested());
      expect(editors, hasLength(1));

      final pendingLayout = Completer<FlutterSelectionSurface>();
      bridge.selectionCompleters.add(pendingLayout);
      controller.dispatch(
        const ReaderLayoutChanged(
          ReaderLayout(scale: 2, width: 300, fontSize: 20),
        ),
      );
      await _waitUntil(() => controller.model.relayoutBusy);
      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionNoteRequested());
      expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
      expect(editors, hasLength(1));

      editors.single.complete('preserve this draft');
      await Future<void>.delayed(Duration.zero);
      expect(controller.model.selectionActionError, contains('not saved'));
      expect(bridge.createCalls, 0);
      pendingLayout.complete(_surface(BigInt.from(20), raster: true));
      await bridge.waitForOp(2);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('relayout publishes image surface and annotations atomically', () async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    final oldImage = await _testImage();
    final newImage = await _testImage();
    var decodeCalls = 0;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) async {
        decodeCalls += 1;
        return decodeCalls == 1 ? oldImage : newImage;
      },
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');
    final oldSurface = controller.model.selectionSurface!;
    final selection = Completer<FlutterSelectionSurface>();
    final annotations = Completer<List<FlutterAnnotation>>();
    bridge.selectionCompleters.add(selection);
    bridge.listCompleters.add(annotations);
    final observed = <ReaderModel>[];
    controller.addListener(() => observed.add(controller.model));

    controller.dispatch(
      const ReaderLayoutChanged(
        ReaderLayout(scale: 2, width: 300, fontSize: 20),
      ),
    );
    selection.complete(
      _surface(BigInt.from(20), raster: true, text: 'new surface'),
    );
    await _waitUntil(() => bridge.listCalls == 2);
    expect(controller.model.pageImage, same(oldImage));
    expect(controller.model.selectionSurface, same(oldSurface));
    expect(controller.model.annotations, isEmpty);
    expect(oldImage.debugDisposed, isFalse);

    annotations.complete([_annotation('new')]);
    await bridge.waitForOp(2);
    expect(controller.model.pageImage, same(newImage));
    expect(controller.model.selectionSurface!.text, 'new surface');
    expect(controller.model.annotations.single.id, 'new');
    expect(oldImage.debugDisposed, isTrue);
    expect(
      observed.where(
        (model) =>
            identical(model.pageImage, newImage) ||
            model.selectionSurface?.text == 'new surface' ||
            model.annotations.isNotEmpty,
      ),
      everyElement(
        predicate<ReaderModel>(
          (model) =>
              identical(model.pageImage, newImage) &&
              model.selectionSurface?.text == 'new surface' &&
              model.annotations.single.id == 'new',
        ),
      ),
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  test('opening allocation failure clears an active relayout state', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    final pendingLayout = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(pendingLayout);
    controller.dispatch(
      const ReaderLayoutChanged(
        ReaderLayout(scale: 2, width: 300, fontSize: 20),
      ),
    );
    await _waitUntil(() => controller.model.relayoutBusy);
    bridge.failCancellationCreation = true;
    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));

    expect(controller.model.relayoutBusy, isFalse);
    expect(controller.model.document, isNull);
    expect(
      controller.model.error,
      'The operation is no longer available. Reopen the book and try again.',
    );
    pendingLayout.complete(_surface(BigInt.from(20), raster: true));
    await bridge.waitForOp(2);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('replacement open keeps the latest pending layout', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    final pendingLayout = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(pendingLayout);
    const desired = ReaderLayout(scale: 2, width: 300, fontSize: 20);
    controller.dispatch(const ReaderLayoutChanged(desired));
    await _waitUntil(() => controller.model.relayoutBusy);

    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
    await _waitUntil(() => bridge.selectionCalls == 3);

    expect(controller.model.layout, desired);
    expect(bridge.selectionLayouts.last.scale, desired.scale);
    pendingLayout.complete(_surface(BigInt.from(20), raster: true));
    await bridge.waitForOp(3);
    controller.dispose();
    await bridge.disposed.future;
  });
  test(
    'closing rejects update and delete intents while effects drain',
    () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
      );
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      bridge.updateCompleter = Completer<bool>();
      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
      );
      expect(bridge.updateCalls, 1);
      controller.dispose();
      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.blue, null),
      );
      controller.dispatch(const ReaderAnnotationDeleted('one'));
      expect(bridge.updateCalls, 1);
      expect(bridge.deleteCalls, 0);
      bridge.updateCompleter!.complete(false);
      await bridge.disposed.future;
    },
  );

  test('closing alone rejects annotation writes while open drains', () async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      initialAnnotations: [_annotation('one')],
    );
    final controller = _epubController(bridge);
    // The open reports its highlights last: the reader closes the moment
    // they are ready, while the open still owns the bridge.
    var closedWhileOpening = false;
    controller.addListener(() {
      final model = controller.model;
      if (closedWhileOpening || !model.annotationsReady) return;
      closedWhileOpening = true;
      expect(model.busy, isTrue);
      expect(model.annotationOperations, isEmpty);
      controller.dispose();
      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
      );
      controller.dispatch(const ReaderAnnotationDeleted('one'));
    });
    controller.dispatch(const ReaderOpenRequested('/tmp/a.pdf'));
    await bridge.disposed.future;
    expect(closedWhileOpening, isTrue);
    expect(bridge.updateCalls, 0);
    expect(bridge.deleteCalls, 0);
  });

  for (final operation in ['update', 'delete']) {
    test('rejected save does not invalidate an accepted $operation', () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      );
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      if (operation == 'update') {
        bridge.updateCompleter = Completer<bool>();
        controller.dispatch(
          const ReaderAnnotationUpdated(
            'one',
            FlutterHighlightColor.green,
            null,
          ),
        );
      } else {
        bridge.deleteCompleter = Completer<bool>();
        controller.dispatch(const ReaderAnnotationDeleted('one'));
      }
      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionExtended(3));
      controller.dispatch(const ReaderSelectionEnded());
      controller.dispatch(const ReaderSelectionCommitted());
      expect(bridge.createCalls, 0);

      if (operation == 'update') {
        bridge.updateCompleter!.complete(true);
      } else {
        bridge.deleteCompleter!.complete(true);
      }
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.model.annotationOperations, isEmpty);
      expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
      if (operation == 'update') {
        expect(
          controller.model.annotations.single.color,
          FlutterHighlightColor.green,
        );
      } else {
        expect(controller.model.annotations, isEmpty);
      }
      controller.dispose();
      await bridge.disposed.future;
    });
  }

  for (final body in <String?>[null, 'edited note']) {
    test(
      'annotation ${body == null ? 'recolor' : 'note'} handles cancellation allocation failure',
      () async {
        final bridge = _ControlledBridge(
          initialAnnotations: [_annotation('one')],
          immediateLists: true,
        );
        final controller = _epubController(bridge);
        await _openControlled(controller, bridge, '/tmp/a.epub');
        bridge.failCancellationCreation = true;

        controller.dispatch(
          ReaderAnnotationUpdated('one', FlutterHighlightColor.green, body),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          controller.model.annotationError,
          'The operation is no longer available. Reopen the book and try again.',
        );
        expect(controller.model.annotationOperations, isEmpty);
        expect(bridge.updateCalls, 0);

        bridge.failCancellationCreation = false;
        bridge.updateCompleter = null;
        controller.dispatch(
          ReaderAnnotationUpdated('one', FlutterHighlightColor.blue, body),
        );
        while (controller.model.annotationOperations.isNotEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(controller.model.annotationError, isNull);
        expect(bridge.updateCalls, 1);

        controller.dispose();
        await bridge.disposed.future;
      },
    );
  }

  test(
    'note sessions reject stale results and merge the current color',
    () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      )..updateCompleter = null;
      final editors = <Completer<String?>>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        noteEditor: (_) {
          final editor = Completer<String?>();
          editors.add(editor);
          return editor.future;
        },
      );
      await _openControlled(controller, bridge, '/tmp/a.epub');

      controller.dispatch(const ReaderAnnotationNoteRequested('one'));
      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.model.annotations.single.color,
        FlutterHighlightColor.green,
      );
      editors.single.complete('current note');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.model.annotations.single.color,
        FlutterHighlightColor.green,
      );
      expect(controller.model.annotations.single.body, 'current note');

      controller.dispatch(const ReaderAnnotationNoteRequested('one'));
      controller.dispatch(const ReaderAnnotationNoteRequested('one'));
      expect(editors, hasLength(2));
      editors[1].complete('new note');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.model.annotations.single.body, 'new note');

      final updatesBeforeReplacement = bridge.updateCalls;
      controller.dispatch(const ReaderAnnotationNoteRequested('one'));
      await _openControlled(controller, bridge, '/tmp/b.epub');
      editors[2].complete('old document note');
      await Future<void>.delayed(Duration.zero);
      expect(bridge.updateCalls, updatesBeforeReplacement);

      controller.dispatch(const ReaderAnnotationNoteRequested('one'));
      controller.dispatch(const ReaderAnnotationDeleted('one'));
      await Future<void>.delayed(Duration.zero);
      editors[3].complete('after delete');
      await Future<void>.delayed(Duration.zero);
      expect(controller.model.annotations, isEmpty);

      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('memory pressure releases and reopens the active reader', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.epub');
    final firstDocument = controller.model.document!.handle;

    controller.dispatch(const ReaderMemoryPressureReceived());
    await bridge.waitForOp(2);

    expect(bridge.openCalls, 2);
    expect(bridge.releasedDocuments, [firstDocument]);
    expect(controller.model.document, isNotNull);
    expect(controller.model.contentState, ReaderContentState.ready);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('recovery reopen does not inherit a layout failure', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.epub');
    bridge.failCancellationCreation = true;
    controller.dispatch(
      const ReaderLayoutChanged(
        ReaderLayout(scale: 2, width: 300, fontSize: 20),
      ),
    );
    expect(controller.model.relayoutError, isNotNull);
    bridge.failCancellationCreation = false;

    controller.dispatch(const ReaderMemoryPressureReceived());
    await bridge.waitForOp(2);

    expect(controller.model.document, isNotNull);
    expect(controller.model.relayoutError, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'resume waits for suspended relayout cleanup before reopening',
    () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      )..updateCompleter = null;
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      final firstDocument = controller.model.document!.handle;
      final staleSelection = Completer<FlutterSelectionSurface>();
      bridge.selectionCompleters.add(staleSelection);

      controller.dispatch(
        const ReaderLayoutChanged(
          ReaderLayout(scale: 2, width: 300, fontSize: 20),
        ),
      );
      await _waitUntil(() => bridge.selectionCalls == 2);
      final relayoutCancellation = bridge.createdCancellations.last;
      controller.dispatch(const ReaderSuspended());
      controller.dispatch(const ReaderResumed());
      controller.dispatch(const ReaderOpenRequested('/tmp/b.epub'));
      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
      );

      expect(bridge.cancelled, contains(relayoutCancellation));
      expect(bridge.releasedDocuments, isEmpty);
      expect(bridge.openCalls, 1);
      expect(bridge.updateCalls, 0);

      staleSelection.complete(_surface(BigInt.from(20), raster: true));
      await bridge.waitForOp(3);

      expect(bridge.releasedDocuments, [firstDocument]);
      expect(bridge.openCalls, 2);
      expect(bridge.openRequests.last.pathKey, '/tmp/b.epub');
      expect(controller.model.document, isNotNull);
      expect(controller.model.contentState, ReaderContentState.ready);

      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('suspended layout changes apply to the recovered reader', () async {
    final bridge = _ControlledBridge(immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.epub');
    const resumedLayout = ReaderLayout(scale: 2, width: 320, fontSize: 24);

    controller.dispatch(const ReaderSuspended());
    controller.dispatch(const ReaderLayoutChanged(resumedLayout));
    controller.dispatch(const ReaderResumed());
    await bridge.waitForOp(2);

    expect(bridge.selectionLayouts.last.scale, resumedLayout.scale);
    expect(controller.model.layout, resumedLayout);

    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'suspension cancels a note editor and reports the unsaved draft',
    () async {
      final bridge = _ControlledBridge(immediateLists: true);
      final editor = Completer<String?>();
      var editorCalls = 0;
      var cancellations = 0;
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        noteEditor: (_) {
          editorCalls += 1;
          return editor.future;
        },
        noteEditorCanceller: () {
          cancellations += 1;
          editor.complete(null);
        },
      );
      await _openControlled(controller, bridge, '/tmp/a.epub');

      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionExtended(3));
      controller.dispatch(const ReaderSelectionEnded());
      controller.dispatch(const ReaderSelectionNoteRequested());
      controller.dispatch(const ReaderSelectionNoteRequested());
      expect(editorCalls, 1);
      controller.dispatch(const ReaderSuspended());
      expect(cancellations, 1);
      final recoverySurface = Completer<FlutterSelectionSurface>();
      bridge.selectionCompleters.add(recoverySurface);
      controller.dispatch(const ReaderResumed());
      await _waitUntil(() => bridge.selectionCalls == 2);
      controller.dispatch(
        const ReaderLayoutChanged(
          ReaderLayout(scale: 2, width: 320, fontSize: 24),
        ),
      );
      recoverySurface.complete(_surface(BigInt.from(20), raster: true));
      await bridge.waitForOp(3);

      expect(
        controller.model.selectionActionError,
        'The note was not saved because the app was suspended. Try again.',
      );
      expect(bridge.createCalls, 0);

      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'rejected replacement does not change the restorable open path',
    () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      );
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');

      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
      );
      controller.dispatch(const ReaderOpenRequested('/tmp/b.epub'));

      expect(controller.model.openPath, '/tmp/a.epub');
      expect(bridge.openCalls, 1);

      bridge.updateCompleter!.complete(true);
      await _waitUntil(() => controller.model.annotationOperations.isEmpty);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'accepted replacement clears the previous restorable book identity',
    () async {
      final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
      final controller = _epubController(bridge);
      controller.dispatch(
        const ReaderOpenRequested('/books/a.epub', bookId: 7),
      );
      await bridge.waitForOp(1);
      expect(controller.model.openBookId, 7);

      bridge.openFailure = StateError('replacement failed');
      controller.dispatch(const ReaderOpenRequested('/tmp/b.epub'));
      expect(controller.model.openPath, '/tmp/b.epub');
      expect(controller.model.openBookId, isNull);
      await bridge.waitForOp(2);
      expect(controller.model.error, 'The operation could not be completed.');
      expect(controller.model.openBookId, isNull);

      controller.dispose();
      await bridge.disposed.future;
    },
  );

  for (final createSucceeds in [false, true]) {
    test(
      'recovery reports an interrupted note create when it ${createSucceeds ? 'succeeds' : 'fails'}',
      () async {
        final bridge = _ControlledBridge(immediateLists: true);
        final pendingCreate = Completer<FlutterAnnotation>();
        bridge.createCompleter = pendingCreate;
        final controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
          noteEditor: (_) async => 'draft',
        );
        await _openControlled(controller, bridge, '/tmp/a.epub');
        controller.dispatch(const ReaderSelectionStarted(1));
        controller.dispatch(const ReaderSelectionExtended(3));
        controller.dispatch(const ReaderSelectionEnded());
        controller.dispatch(const ReaderSelectionNoteRequested());
        await _waitUntil(() => bridge.createCalls == 1);
        await Future<void>.delayed(Duration.zero);

        controller.dispatch(const ReaderSuspended());
        controller.dispatch(const ReaderResumed());
        if (createSucceeds) {
          pendingCreate.complete(
            FlutterAnnotation(
              id: 'accepted-note',
              unit: BigInt.zero,
              resolution: FlutterAnnotationResolution.exact,
              textRange: FlutterAnnotationTextRange(
                start: BigInt.one,
                end: BigInt.from(3),
              ),
              color: FlutterHighlightColor.yellow,
              body: 'draft',
            ),
          );
        } else {
          pendingCreate.completeError(
            const FlutterBridgeError(
              kind: FlutterBridgeErrorKind.cancelled,
              message: 'operation was cancelled',
            ),
          );
        }
        await bridge.waitForOp(3);

        if (createSucceeds) {
          expect(controller.model.selectionActionError, isNull);
          expect(
            controller.model.annotations.map((item) => item.id),
            contains('accepted-note'),
          );
        } else {
          expect(
            controller.model.selectionActionError,
            'The note was not saved because the app was suspended. Try again.',
          );
          expect(controller.model.annotations, isEmpty);
        }

        controller.dispose();
        await bridge.disposed.future;
      },
    );
  }

  for (final updateOutcome in ['throws', 'rejected', 'accepted']) {
    test(
      'recovery handles interrupted note update outcome: $updateOutcome',
      () async {
        final bridge = _ControlledBridge(
          initialAnnotations: [_annotation('one')],
          immediateLists: true,
        );
        final controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
          noteEditor: (_) async => 'updated draft',
        );
        await _openControlled(controller, bridge, '/tmp/a.epub');
        controller.dispatch(const ReaderAnnotationNoteRequested('one'));
        await _waitUntil(() => bridge.updateCalls == 1);
        await Future<void>.delayed(Duration.zero);

        controller.dispatch(const ReaderSuspended());
        controller.dispatch(const ReaderResumed());
        switch (updateOutcome) {
          case 'accepted':
            bridge.updateCompleter!.complete(true);
          case 'rejected':
            bridge.updateCompleter!.complete(false);
          case 'throws':
            bridge.updateCompleter!.completeError(
              const FlutterBridgeError(
                kind: FlutterBridgeErrorKind.cancelled,
                message: 'operation was cancelled',
              ),
            );
        }
        await bridge.waitForOp(3);

        if (updateOutcome == 'accepted') {
          expect(controller.model.annotationError, isNull);
          expect(controller.model.annotations.single.body, 'updated draft');
        } else {
          expect(
            controller.model.annotationError,
            'The note was not saved because the app was suspended. Try again.',
          );
          expect(controller.model.annotations.single.body, isNull);
        }

        controller.dispose();
        await bridge.disposed.future;
      },
    );
  }

  for (final unavailable in [
    (FlutterBridgeErrorKind.notFound, 'document was not found'),
    (FlutterBridgeErrorKind.inaccessible, 'document is inaccessible'),
  ]) {
    test('${unavailable.$1} retries after background memory pressure', () async {
      final error = FlutterBridgeError(
        kind: unavailable.$1,
        message: unavailable.$2,
      );
      final bridge = _SequentialBridge(Queue<Object>.of([error, error]));
      final controller = _epubController(bridge);
      controller.dispatch(const ReaderOpenRequested('/tmp/missing.epub'));
      await bridge.waitForFinishedOperations(1);
      final described = unavailable.$1 == FlutterBridgeErrorKind.notFound
          ? 'The file could not be found. Check its location and try again.'
          : 'The file could not be accessed. Check its permissions and connection, then try again.';
      expect(controller.model.error, described);

      controller.dispatch(const ReaderSuspended());
      controller.dispatch(const ReaderMemoryPressureReceived());
      expect(controller.model.error, described);
      controller.dispatch(const ReaderResumed());
      await bridge.waitForFinishedOperations(2);

      expect(controller.model.error, described);
      expect(bridge.openResults, isEmpty);
      controller.dispose();
      expect(bridge.disposeCount, 1);
    });
  }

  testWidgets('reader maps platform lifecycle events to recovery messages', (
    tester,
  ) async {
    final bridge = _FakeBridge();
    await tester.pumpWidget(
      MaterialApp(home: ReaderScreen(debugPathEntry: true, bridge: bridge)),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pump();
    expect(bridge.openRequests, hasLength(1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(bridge.events, contains('cancel'));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(bridge.openRequests, hasLength(1));

    await tester.pumpWidget(const SizedBox());
    bridge.openCompleter.completeError(
      const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.cancelled,
        message: 'cancelled',
      ),
    );
    await bridge.disposed.future;
  });

  test(
    'disposal cancels and releases an in-flight annotation create',
    () async {
      final bridge = _ControlledBridge();
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      bridge.createCompleter = Completer<FlutterAnnotation>();
      controller.dispatch(const ReaderSelectionStarted(1));
      controller.dispatch(const ReaderSelectionExtended(3));
      controller.dispatch(const ReaderSelectionEnded());
      controller.dispatch(const ReaderSelectionCommitted());
      final createCancellation = bridge.createdCancellations.last;

      controller.dispose();
      expect(bridge.cancelled, contains(createCancellation));
      expect(bridge.disposeCount, 0);
      bridge.createCompleter!.completeError(StateError('cancelled'));
      await bridge.disposed.future;
      expect(bridge.releasedCancellations, contains(createCancellation));
      expect(bridge.events.last, 'dispose');
    },
  );

  test('cancelling a selection cancels its in-flight create quietly', () async {
    final bridge = _ControlledBridge(bookId: 7);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/a.epub');
    bridge.createCompleter = Completer<FlutterAnnotation>();
    controller.dispatch(const ReaderSelectionStarted(1));
    controller.dispatch(const ReaderSelectionExtended(3));
    controller.dispatch(const ReaderSelectionEnded());
    controller.dispatch(const ReaderSelectionCommitted());
    final cancellation = bridge.createdCancellations.last;

    controller.dispatch(const ReaderSelectionCancelled());
    expect(bridge.cancelled, contains(cancellation));
    expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
    bridge.createCompleter!.completeError(StateError('cancelled'));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(controller.model.selectionActionError, isNull);
    expect(controller.model.annotationError, isNull);
    expect(controller.model.persistenceError, isNull);
    expect(bridge.releasedCancellations, contains(cancellation));
    await ReaderController.drainBookWrites(7);

    controller.dispose();
    await bridge.disposed.future;
  });

  test('selection action retries clear and supersede earlier errors', () async {
    final bridge = _ControlledBridge();
    final copies = <Completer<void>>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      selectionCopier: (_) {
        final copy = Completer<void>();
        copies.add(copy);
        return copy.future;
      },
    );
    await _openControlled(controller, bridge, '/tmp/a.epub');
    controller.dispatch(const ReaderSelectionStarted(1));
    controller.dispatch(const ReaderSelectionExtended(3));
    controller.dispatch(const ReaderSelectionEnded());

    controller.dispatch(const ReaderSelectionCopyRequested());
    copies.single.completeError(StateError('clipboard denied'));
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.model.selectionActionError,
      'The operation could not be completed.',
    );

    controller.dispatch(const ReaderSelectionCopyRequested());
    expect(controller.model.selectionActionError, isNull);
    controller.dispatch(const ReaderSelectionCopyRequested());
    copies[2].complete();
    copies[1].completeError(StateError('stale failure'));
    await Future<void>.delayed(Duration.zero);
    expect(controller.model.selectionActionError, isNull);

    controller.dispose();
    await bridge.disposed.future;
  });

  for (final createFails in [false, true]) {
    test(
      'a stale Copy failure cannot replace a ${createFails ? 'failed' : 'successful'} save result',
      () async {
        final bridge = _ControlledBridge();
        final copy = Completer<void>();
        final controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
          selectionCopier: (_) => copy.future,
        );
        await _openControlled(controller, bridge, '/tmp/a.epub');
        controller.dispatch(const ReaderSelectionStarted(1));
        controller.dispatch(const ReaderSelectionExtended(3));
        controller.dispatch(const ReaderSelectionEnded());
        controller.dispatch(const ReaderSelectionCopyRequested());
        bridge.createCompleter = Completer<FlutterAnnotation>();
        controller.dispatch(const ReaderSelectionCommitted());
        if (createFails) {
          bridge.createCompleter!.completeError(StateError('save failed'));
        } else {
          bridge.createCompleter!.complete(_annotation('created'));
        }
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        copy.completeError(StateError('stale clipboard failure'));
        await Future<void>.delayed(Duration.zero);

        if (createFails) {
          expect(
            controller.model.selectionActionError,
            'The operation could not be completed.',
          );
        } else {
          expect(controller.model.selectionPhase, ReaderSelectionPhase.idle);
          expect(controller.model.selectionActionError, isNull);
        }
        controller.dispose();
        await bridge.disposed.future;
      },
    );
  }

  for (final operation in ['update', 'delete']) {
    test('$operation retry clears its earlier annotation error', () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      );
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      if (operation == 'update') {
        bridge.updateCompleter = Completer<bool>();
        controller.dispatch(
          const ReaderAnnotationUpdated(
            'one',
            FlutterHighlightColor.green,
            null,
          ),
        );
        bridge.updateCompleter!.completeError(StateError('update failed'));
      } else {
        bridge.deleteCompleter = Completer<bool>();
        controller.dispatch(const ReaderAnnotationDeleted('one'));
        bridge.deleteCompleter!.completeError(StateError('delete failed'));
      }
      while (controller.model.annotationOperations.isNotEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        controller.model.annotationError,
        'The operation could not be completed.',
      );

      if (operation == 'update') {
        bridge.updateCompleter = null;
        controller.dispatch(
          const ReaderAnnotationUpdated(
            'one',
            FlutterHighlightColor.blue,
            null,
          ),
        );
      } else {
        bridge.deleteCompleter = null;
        controller.dispatch(const ReaderAnnotationDeleted('one'));
      }
      expect(controller.model.annotationError, isNull);
      while (controller.model.annotationOperations.isNotEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(controller.model.annotationError, isNull);

      controller.dispose();
      await bridge.disposed.future;
    });
  }

  test(
    'a successful highlight mutation retains an earlier write failure',
    () async {
      final bridge = _ControlledBridge(
        bookId: 7,
        initialAnnotations: [_annotation('one'), _annotation('two')],
        immediateLists: true,
      );
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/a.epub');
      bridge.updateCompleter = Completer<bool>();
      controller.dispatch(
        const ReaderAnnotationUpdated('one', FlutterHighlightColor.green, null),
      );
      bridge.updateCompleter!.completeError(StateError('first update failed'));
      await _waitUntil(() => controller.model.annotationOperations.isEmpty);

      bridge.updateCompleter = null;
      controller.dispatch(
        const ReaderAnnotationUpdated('two', FlutterHighlightColor.blue, null),
      );
      await _waitUntil(() => controller.model.annotationOperations.isEmpty);

      await expectLater(
        ReaderController.drainBookWrites(7),
        throwsA(
          isA<ReaderPersistenceException>().having(
            (error) => error.message,
            'message',
            'Highlight changes were not saved: The operation could not be completed.',
          ),
        ),
      );
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'acknowledged note survives a failed refresh and later recolor',
    () async {
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      )..updateCompleter = null;
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/book.epub');
      bridge.listFailure = true;

      controller.dispatch(
        const ReaderAnnotationUpdated(
          'one',
          FlutterHighlightColor.yellow,
          'saved note',
        ),
      );
      await _waitUntil(() => controller.model.annotationOperations.isEmpty);
      expect(controller.model.annotations.single.body, 'saved note');

      controller.dispatch(
        ReaderAnnotationUpdated(
          'one',
          FlutterHighlightColor.green,
          controller.model.annotations.single.body,
        ),
      );
      await _waitUntil(() => controller.model.annotationOperations.isEmpty);
      expect(bridge.storedAnnotations.single.body, 'saved note');
      expect(
        bridge.storedAnnotations.single.color,
        FlutterHighlightColor.green,
      );
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  testWidgets('annotation controls prevent overlapping writes', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/a.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    bridge.updateCompleter = Completer<bool>();
    await _openNotesPanel(tester);
    await _chooseHighlightAction(tester, 'Change color');
    await tester.pump();
    expect(_highlightActionsEnabled(tester), isFalse);
    expect(bridge.updateCalls, 1);
    bridge.updateCompleter!.complete(false);
    await tester.pumpAndSettle();

    final pendingLayout = Completer<FlutterSelectionSurface>();
    bridge.selectionCompleters.add(pendingLayout);
    tester.view.devicePixelRatio = tester.view.devicePixelRatio == 2 ? 3 : 2;
    await tester.pump();
    await tester.pump();
    expect(_highlightActionsEnabled(tester), isFalse);
    pendingLayout.complete(_surface(BigInt.from(20), raster: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('returning to the displayed layout cancels pending relayout', (
    tester,
  ) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(immediateLists: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/a.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    final displayedScale = tester.view.devicePixelRatio;
    // Every relayout the transition starts stays in flight: the test is about
    // what returning to the displayed layout does to pending work, and a
    // relayout that happened to complete first would leave nothing to cancel.
    bridge.holdSelectionSurfaces = true;
    final createdBefore = bridge.createdCancellations.length;

    tester.view.devicePixelRatio = displayedScale == 2 ? 3 : 2;
    await tester.pump();
    await tester.pump();
    expect(find.byType(ShadProgress), findsOneWidget);
    expect(bridge.heldSelectionSurfaces, isNotEmpty);
    final created = bridge.createdCancellations.sublist(createdBefore);
    expect(created, isNotEmpty);

    tester.view.devicePixelRatio = displayedScale;
    await tester.pump();
    await tester.pump();
    // Returning to the displayed layout cancels every relayout it superseded,
    // and none of them installs. The shared EPUB source load owns its own
    // cancellation, so its tokens are not relayout tokens and are not expected
    // to be cancelled here.
    final relayoutTokens = created
        .where((id) => !bridge.epubSourceCancellations.contains(id))
        .toList();
    expect(relayoutTokens, isNotEmpty);
    expect(bridge.cancelled, containsAll(relayoutTokens));
    expect(find.byType(ShadProgress), findsNothing);

    for (final held in bridge.heldSelectionSurfaces) {
      held.complete(_surface(BigInt.from(30), raster: true));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('viewport changes wait for an annotation write then relayout', (
    tester,
  ) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/a.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    final selectionCalls = bridge.selectionCalls;
    bridge.updateCompleter = Completer<bool>();
    await _openNotesPanel(tester);
    await _chooseHighlightAction(tester, 'Change color');
    await tester.pump();

    final originalScale = tester.view.devicePixelRatio;
    final desiredScale = originalScale == 2 ? 3.0 : 2.0;
    tester.view.devicePixelRatio = desiredScale;
    await tester.pump();
    await tester.pump();
    expect(bridge.selectionCalls, selectionCalls);

    bridge.updateCompleter!.complete(true);
    await tester.pumpAndSettle();
    expect(bridge.selectionCalls, selectionCalls + 1);
    expect(bridge.selectionLayouts.last.scale, originalScale);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets(
    'returning to the displayed viewport during an annotation write skips relayout',
    (tester) async {
      addTearDown(tester.view.resetDevicePixelRatio);
      final bridge = _ControlledBridge(
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/a.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      final displayedScale = tester.view.devicePixelRatio;
      final selectionCalls = bridge.selectionCalls;
      bridge.updateCompleter = Completer<bool>();
      await _openNotesPanel(tester);
      await _chooseHighlightAction(tester, 'Change color');
      await tester.pump();

      tester.view.devicePixelRatio = displayedScale == 2 ? 3 : 2;
      await tester.pump();
      await tester.pump();
      tester.view.devicePixelRatio = displayedScale;
      await tester.pump();
      await tester.pump();
      bridge.updateCompleter!.complete(true);
      await tester.pumpAndSettle();

      expect(bridge.selectionCalls, selectionCalls);
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    },
  );

  for (final failure in ['selection', 'annotations']) {
    testWidgets('PDF $failure failure keeps the decoded page visible', (
      tester,
    ) async {
      final bridge = _ControlledBridge(
        format: FlutterBookFormat.pdf,
        selectionFailure: failure == 'selection',
        listFailure: failure == 'annotations',
      );
      final image = await _testImage();
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) async => image,
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/a.pdf');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      await dismissReaderZonesHint(tester);
      if (failure == 'selection') {
        final paint = tester.widget<CustomPaint>(
          find.byWidgetPredicate(
            (widget) => widget is CustomPaint && widget.painter is PagePainter,
          ),
        );
        expect((paint.painter! as PagePainter).image, same(image));
      } else {
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('Selectable text')),
          findsOneWidget,
        );
      }
      expect(
        find.textContaining(
          failure == 'selection'
              ? 'Selection unavailable:'
              : 'Highlights unavailable:',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    });
  }

  testWidgets('note dialog dismisses through its exit transition safely', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      bookId: 7,
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/a.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await _openNotesPanel(tester);
    await tester.tap(find.byKey(const ValueKey('reader-notes-add-page')));
    await tester.pumpAndSettle();
    expect(find.byType(ShadDialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.byType(ShadDialog), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('selectable PDF preserves full-color page pixels', (
    tester,
  ) async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    final page = await _colorTestImage();
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) async => page,
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/color.pdf');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();

    final painter =
        tester
                .widget<CustomPaint>(
                  find.byWidgetPredicate(
                    (widget) =>
                        widget is CustomPaint && widget.painter is PagePainter,
                  ),
                )
                .painter!
            as PagePainter;
    expect(painter.image, same(page));
    expect(painter.format, FlutterBookFormat.pdf);
    expect(painter.paintContent, isFalse);

    await tester.pumpWidget(const SizedBox());
    expect(bridge.disposeCount, 1);
  });

  testWidgets(
    'viewport DPI font and theme changes preserve surfaced anchor states',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bridge = _ControlledBridge(
        initialAnnotations: _resolutionAnnotations(),
        immediateLists: true,
      );
      Widget app({
        Brightness brightness = Brightness.light,
        double textScale = 1.5,
      }) => MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: ReaderScreen(
          debugPathEntry: true,
          key: const ValueKey('reader'),
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      );

      await tester.pumpWidget(app());
      await tester.pump();
      await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      // Page furniture stays inside the stage at every interface scale. The
      // book is laid out at the display scale it was opened with.
      expect(bridge.selectionLayouts.last.scale, 2);
      _expectViewportInsideStage(tester);
      await _openNotesPanel(tester);
      expect(find.text('page 1 — recovered'), findsOneWidget);
      // Address the Notes panel's own scrollable: the reader chrome adds
      // scroll regions of its own (the bounded header and the dev-only entry).
      final notesScroll = find.descendant(
        of: find.byKey(const ValueKey('reader-notes-scroll')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('page 1 — ambiguous'),
        300,
        scrollable: notesScroll,
      );
      expect(find.text('page 1 — ambiguous'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('page 1 — unavailable'),
        300,
        scrollable: notesScroll,
      );
      expect(find.text('page 1 — unavailable'), findsOneWidget);

      tester.view.physicalSize = const Size(1400, 1000);
      await tester.pumpAndSettle();
      expect(bridge.selectionLayouts.last.scale, 2);
      _expectViewportInsideStage(tester);

      final callsBeforeTheme = bridge.selectionCalls;
      await tester.pumpWidget(app(brightness: Brightness.dark));
      await tester.pumpAndSettle();
      expect(bridge.selectionCalls, callsBeforeTheme);
      expect(find.text('page 1 — unavailable'), findsOneWidget);

      await tester.pumpWidget(app(brightness: Brightness.dark, textScale: 2));
      await tester.pumpAndSettle();
      // Interface text scaling does not scale the book layout.
      expect(bridge.selectionLayouts.last.scale, 2);
      _expectViewportInsideStage(tester);

      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(2100, 1500);
      await tester.pumpAndSettle();
      // A device pixel ratio change is not an interface text-scale change: the
      // scale of an already-open document stays the one it was opened with.
      expect(bridge.selectionLayouts.last.scale, 2);
      _expectViewportInsideStage(tester);
      expect(find.text('page 1 — unavailable'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    },
  );

  testWidgets('reader composition adapts across rotation and device classes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(immediateLists: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();

    // The book viewport stays inside the stage through rotation and device
    // class changes; on a phone the stage is the whole window.
    for (final size in const [
      Size(390, 844),
      Size(844, 390),
      Size(800, 1100),
      Size(1180, 800),
      Size(1440, 900),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      _expectViewportInsideStage(tester, reason: 'reader viewport at $size');
      if (size.width < 600) {
        expect(
          tester.getSize(find.byKey(const ValueKey('reader-stage'))).width,
          size.width,
        );
      }
    }
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('safe insets constrain the reported reader viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(immediateLists: true);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(padding: const EdgeInsets.only(left: 20, right: 30)),
          child: child!,
        ),
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();

    // Phone pages fill the safe width without page-turn chevron columns.
    final document = tester.getRect(_documentArea);
    expect(document.left, 20);
    expect(document.right, 360);
    expect(document.width, 340);
    expect(find.byKey(const ValueKey('reader-edge-previous')), findsNothing);
    expect(find.byKey(const ValueKey('reader-edge-next')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('path editing survives responsive breakpoint transitions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge();
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.tap(find.byType(ShadInput));
    await tester.pump();
    tester.testTextInput.enterText('/tmp/part');
    await tester.pump();
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(editable.widget.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(editable.widget.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.widget<ShadInput>(find.byType(ShadInput)).controller!.selection,
      const TextSelection.collapsed(offset: 9),
    );

    tester.view.physicalSize = const Size(1180, 800);
    await tester.pumpAndSettle();
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(editable.widget.focusNode.hasFocus, isTrue);
    tester.testTextInput.enterText('/tmp/part-two');
    await tester.pump();
    expect(
      tester.widget<ShadInput>(find.byType(ShadInput)).controller!.text,
      '/tmp/part-two',
    );

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('open button focus survives responsive breakpoint transitions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge();
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final openFocus = tester
        .widget<ShadButton>(find.widgetWithText(ShadButton, 'Open document'))
        .focusNode!;
    expect(FocusManager.instance.primaryFocus, same(openFocus));

    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(openFocus));

    tester.view.physicalSize = const Size(1180, 800);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(openFocus));

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(bridge.openCalls, 1);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('highlight scroll position survives responsive breakpoints', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(
      initialAnnotations: List.generate(
        24,
        (index) => _annotation('$index', unit: index),
      ),
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await _openNotesPanel(tester);
    // The Notes panel's own scrollable: the reader chrome has scroll regions
    // of its own.
    final notes = find.descendant(
      of: find.byKey(const ValueKey('reader-notes-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.drag(notes, const Offset(0, -300));
    await tester.pumpAndSettle();
    final listBefore = tester.state<ScrollableState>(notes);
    expect(listBefore.position.pixels, greaterThan(0));

    // From the tablet's floating panel to the desktop's docked one: the panel
    // keeps its scrollable, so the offset survives the move.
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpAndSettle();
    final listAfter = tester.state<ScrollableState>(notes);
    expect(listAfter, same(listBefore));
    expect(listAfter.position.pixels, greaterThan(0));

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('highlight focus survives responsive breakpoint transitions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await _openNotesPanel(tester);
    final highlight = _highlightCards();
    // The button's own focus, not the panel's, which holds it.
    bool onHighlight(FocusNode? focus) =>
        focus != null &&
        tester.getRect(highlight).inflate(1).contains(focus.rect.topLeft) &&
        tester.getRect(highlight).inflate(1).contains(focus.rect.bottomRight);
    for (var tabs = 0; tabs < 20; tabs += 1) {
      if (onHighlight(FocusManager.instance.primaryFocus)) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    final focusBefore = FocusManager.instance.primaryFocus!;
    expect(onHighlight(focusBefore), isTrue);
    // From the tablet's floating panel to the desktop's docked one.
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focusBefore));

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-actions')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('reader exposes text, selection, and visible keyboard focus', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final announcementLog = <Map<dynamic, dynamic>>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(
      SystemChannels.accessibility,
      (message) async {
        announcementLog.add(message as Map<dynamic, dynamic>);
      },
    );
    try {
      final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      await dismissReaderZonesHint(tester);

      final contentFinder = find.byKey(
        const ValueKey('reader-content-semantics'),
      );
      var content = tester.getSemantics(contentFinder);
      var data = content.getSemanticsData();
      expect(data.label, 'Document text: Selectable fixture text');
      expect(data.flagsCollection.isLiveRegion, isFalse);
      final statusFinder = find.byKey(
        const ValueKey('reader-selection-status'),
      );
      final statusNode = tester.getSemantics(statusFinder);
      var status = statusNode.getSemanticsData();
      expect(status.label, 'No text selected');
      expect(status.flagsCollection.isLiveRegion, isTrue);
      Rect globalRect(SemanticsNode node) {
        var transform = node.transform ?? Matrix4.identity();
        for (var parent = node.parent; parent != null; parent = parent.parent) {
          if (parent.transform != null) {
            transform = parent.transform!.multiplied(transform);
          }
        }
        return MatrixUtils.transformRect(transform, node.rect);
      }

      expect(
        globalRect(content).overlaps(globalRect(statusNode)),
        isFalse,
        reason: '${globalRect(content)} overlaps ${globalRect(statusNode)}',
      );
      BoxDecoration focusDecoration() =>
          tester
                  .widget<DecoratedBox>(
                    find.byKey(const ValueKey('reader-focus-indicator')),
                  )
                  .decoration
              as BoxDecoration;
      for (
        var tabs = 0;
        tabs < 15 && focusDecoration().border == null;
        tabs += 1
      ) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      content = tester.getSemantics(contentFinder);
      data = content.getSemanticsData();
      expect(data.hasAction(ui.SemanticsAction.focus), isTrue);
      final focusedNodes = <SemanticsNode>[];
      void collectFocused(SemanticsNode node) {
        if (node.getSemanticsData().flagsCollection.isFocused ==
            ui.Tristate.isTrue) {
          focusedNodes.add(node);
        }
        node.visitChildren((child) {
          collectFocused(child);
          return true;
        });
      }

      collectFocused(
        tester.getSemantics(
          find.byKey(const ValueKey('reader-document-semantics')),
        ),
      );
      expect(focusedNodes, [same(content)]);
      final focusBorder = focusDecoration().border! as Border;
      expect(
        focusBorder.top.color,
        Theme.of(tester.element(contentFinder)).colorScheme.primary,
      );
      expect(focusBorder.top.width, 2);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      status = tester.getSemantics(statusFinder).getSemanticsData();
      expect(status.label, 'Selected text: e');
      expect(status.flagsCollection.isLiveRegion, isTrue);
      expect(announcementLog.where((event) => event['type'] == 'announce'), [
        {
          'type': 'announce',
          'data': {
            'viewId': tester.view.viewId,
            'message': 'Selected text: e',
            'textDirection': TextDirection.ltr.index,
          },
        },
      ]);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(tester.getSemantics(statusFinder), same(statusNode));
      status = statusNode.getSemanticsData();
      expect(status.label, 'No text selected');
      expect(status.flagsCollection.isLiveRegion, isTrue);
      expect(
        (announcementLog.last['data'] as Map<dynamic, dynamic>)['message'],
        'No text selected',
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tester.getSemantics(statusFinder), same(statusNode));
      status = statusNode.getSemanticsData();
      expect(status.label, 'No text selected');
      expect(status.flagsCollection.isLiveRegion, isTrue);

      await tester.tap(find.byType(ShadInput));
      await tester.pump();
      expect(focusDecoration().border, isNull);

      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    } finally {
      tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<dynamic>(
            SystemChannels.accessibility,
            null,
          );
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    }
  });

  testWidgets('screen reader can select document text through semantics', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    final surface = Completer<FlutterSelectionSurface>()
      ..complete(_surface(BigInt.from(90), raster: true, text: 'A😀B'));
    bridge.selectionCompleters.add(surface);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      await dismissReaderZonesHint(tester);

      final content = tester.getSemantics(
        find.byKey(const ValueKey('reader-content-semantics')),
      );
      final data = content.getSemanticsData();
      expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      expect(data.hint, 'Selects this text and shows selection actions.');

      content.owner!.performAction(content.id, ui.SemanticsAction.tap);
      await tester.pump();

      expect(find.byKey(const ValueKey('selection-actions')), findsOneWidget);
      // Focus lands on the capsule's first control, the yellow swatch.
      expect(
        tester
            .widget<InkWell>(
              find.descendant(
                of: find.byKey(const ValueKey('selection-swatch-yellow')),
                matching: find.byType(InkWell),
              ),
            )
            .focusNode!
            .hasFocus,
        isTrue,
      );
      final painter =
          tester
                  .widget<CustomPaint>(
                    find.byWidgetPredicate(
                      (widget) =>
                          widget is CustomPaint &&
                          widget.painter is PagePainter,
                    ),
                  )
                  .painter!
              as PagePainter;
      expect(painter.anchor, 0);
      expect(painter.focus, 3);
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('reader-selection-status')))
            .getSemanticsData()
            .label,
        'Selected text: A😀B',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    }
  });

  testWidgets('empty document text has no screen-reader selection action', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    final surface = Completer<FlutterSelectionSurface>()
      ..complete(_surface(BigInt.from(91), raster: true, text: ''));
    bridge.selectionCompleters.add(surface);
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/empty.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();
      await dismissReaderZonesHint(tester);

      final data = tester
          .getSemantics(find.byKey(const ValueKey('reader-content-semantics')))
          .getSemanticsData();
      expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
      expect(data.hint, isEmpty);
      expect(find.byKey(const ValueKey('selection-actions')), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
      semantics.dispose();
    }
  });

  testWidgets('screen-reader selection is unavailable during relayout', (
    tester,
  ) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    final pending = Completer<FlutterSelectionSurface>();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      );
      await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
      await tester.tap(find.text('Open document'));
      await tester.pumpAndSettle();

      SemanticsData contentData() => tester
          .getSemantics(find.byKey(const ValueKey('reader-content-semantics')))
          .getSemanticsData();

      expect(contentData().hasAction(ui.SemanticsAction.tap), isTrue);
      bridge.selectionCompleters.add(pending);
      tester.view.devicePixelRatio = tester.view.devicePixelRatio == 2 ? 3 : 2;
      await tester.pump();
      await tester.pump();

      expect(contentData().hasAction(ui.SemanticsAction.tap), isFalse);
      expect(contentData().hint, isEmpty);

      pending.complete(_surface(BigInt.from(92), raster: true));
      await tester.pumpAndSettle();
      expect(contentData().hasAction(ui.SemanticsAction.tap), isTrue);
      expect(
        contentData().hint,
        'Selects this text and shows selection actions.',
      );
    } finally {
      if (!pending.isCompleted) {
        pending.complete(_surface(BigInt.from(92), raster: true));
      }
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
      semantics.dispose();
    }
  });

  test(
    'cancelled screen-reader focus cannot steal a later selection',
    () async {
      final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
      final scheduled = <VoidCallback>[];
      final focusTargets = <ReaderFocusTarget>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        focusAdapter: focusTargets.add,
        frameScheduler: scheduled.add,
      );
      await _openControlled(controller, bridge, '/tmp/book.epub');

      controller.dispatch(const ReaderSelectionAllRequested());
      expect(scheduled, hasLength(1));
      final staleFocus = scheduled.single;
      controller.dispatch(const ReaderSelectionCancelled());
      controller.dispatch(const ReaderSelectionAllRequested());
      expect(scheduled, hasLength(2));

      staleFocus();
      expect(focusTargets, [ReaderFocusTarget.surface]);
      scheduled.last();

      expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
      expect(focusTargets, [
        ReaderFocusTarget.surface,
        ReaderFocusTarget.actions,
      ]);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('replaced screen-reader focus cannot steal a later selection', () async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    final scheduled = <VoidCallback>[];
    final focusTargets = <ReaderFocusTarget>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      focusAdapter: focusTargets.add,
      frameScheduler: scheduled.add,
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderSelectionAllRequested());
    expect(scheduled, hasLength(1));
    final staleFocus = scheduled.single;
    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
    await bridge.waitForOp(2);
    controller.dispatch(const ReaderSelectionAllRequested());
    expect(scheduled, hasLength(2));

    staleFocus();
    expect(focusTargets, isNot(contains(ReaderFocusTarget.actions)));
    scheduled.last();
    expect(
      focusTargets.where((target) => target == ReaderFocusTarget.actions),
      hasLength(1),
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  testWidgets(
    'queued relayout hides screen-reader selection during annotation writes',
    (tester) async {
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();
      final update = Completer<bool>();
      final bridge = _ControlledBridge(
        format: FlutterBookFormat.pdf,
        initialAnnotations: [_annotation('one')],
        immediateLists: true,
      )..updateCompleter = update;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              debugPathEntry: true,
              bridge: bridge,
              decoder: (pixels, {required width, required height}) =>
                  _testImage(),
            ),
          ),
        );
        await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
        await tester.tap(find.text('Open document'));
        await tester.pumpAndSettle();
        await _openNotesPanel(tester);
        await _chooseHighlightAction(tester, 'Change color');
        await tester.pump();

        tester.view.devicePixelRatio = tester.view.devicePixelRatio == 2
            ? 3
            : 2;
        await tester.pump();
        await tester.pump();

        final data = tester
            .getSemantics(
              find.byKey(const ValueKey('reader-content-semantics')),
            )
            .getSemanticsData();
        expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
        expect(data.hint, isEmpty);
      } finally {
        if (!update.isCompleted) update.complete(true);
        await tester.pumpWidget(const SizedBox());
        await bridge.disposed.future;
        semantics.dispose();
      }
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform exposes and routes all semantic selection controls',
      (tester) async {
        MethodCall? clipboardCall;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') clipboardCall = call;
            return null;
          },
        );
        final semantics = tester.ensureSemantics();
        final bridge = _ControlledBridge(
          format: FlutterBookFormat.pdf,
          immediateLists: true,
        );
        final surface = Completer<FlutterSelectionSurface>()
          ..complete(
            _surface(
              BigInt.from(platform.index + 100),
              raster: true,
              text: 'Selectable fixture text',
            ),
          );
        bridge.selectionCompleters.add(surface);
        debugDefaultTargetPlatformOverride = platform;
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: ReaderScreen(
                debugPathEntry: true,
                bridge: bridge,
                decoder: (pixels, {required width, required height}) =>
                    _testImage(),
              ),
            ),
          );
          await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
          await tester.tap(find.text('Open document'));
          await tester.pumpAndSettle();
          await dismissReaderZonesHint(tester);

          SemanticsNode selectAll() {
            final content = tester.getSemantics(
              find.byKey(const ValueKey('reader-content-semantics')),
            );
            content.owner!.performAction(content.id, ui.SemanticsAction.tap);
            return content;
          }

          selectAll();
          await tester.pump();
          for (final (key, label) in const [
            ('selection-copy', 'Copy'),
            ('selection-swatch-yellow', 'Yellow highlight'),
            ('selection-swatch-green', 'Green highlight'),
            ('selection-swatch-blue', 'Blue highlight'),
            ('selection-swatch-pink', 'Pink highlight'),
            ('selection-swatch-purple', 'Purple highlight'),
            ('selection-note', 'Note'),
            ('selection-search', 'Search'),
          ]) {
            final node = tester.getSemantics(find.byKey(ValueKey(key)));
            expect(node.getSemanticsData().label, label);
            expect(
              node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
              isTrue,
            );
          }

          final copy = tester.getSemantics(
            find.byKey(const ValueKey('selection-copy')),
          );
          copy.owner!.performAction(copy.id, ui.SemanticsAction.tap);
          await tester.pump();
          expect(clipboardCall?.arguments, {'text': 'Selectable fixture text'});

          final addNote = tester.getSemantics(
            find.byKey(const ValueKey('selection-note')),
          );
          addNote.owner!.performAction(addNote.id, ui.SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(find.byType(ShadDialog), findsOneWidget);
          Navigator.of(tester.element(find.byType(ShadDialog))).pop();
          await tester.pumpAndSettle();

          final yellow = tester.getSemantics(
            find.byKey(const ValueKey('selection-swatch-yellow')),
          );
          yellow.owner!.performAction(yellow.id, ui.SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(bridge.createCalls, 1);

          // There is no Cancel button: the capsule's dismiss action (the
          // screen reader's escape gesture) clears the selection.
          selectAll();
          await tester.pump();
          final capsule = tester.getSemantics(
            find.byKey(const ValueKey('selection-actions')),
          );
          expect(
            capsule.getSemanticsData().hasAction(ui.SemanticsAction.dismiss),
            isTrue,
          );
          capsule.owner!.performAction(capsule.id, ui.SemanticsAction.dismiss);
          await tester.pump();
          expect(find.byKey(const ValueKey('selection-actions')), findsNothing);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await bridge.disposed.future;
          debugDefaultTargetPlatformOverride = null;
          semantics.dispose();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        }
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform retains cleared selection status during replacement',
      (tester) async {
        final semantics = tester.ensureSemantics();
        debugDefaultTargetPlatformOverride = platform;
        try {
          final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
          await tester.pumpWidget(
            MaterialApp(
              home: ReaderScreen(
                debugPathEntry: true,
                bridge: bridge,
                decoder: (pixels, {required width, required height}) =>
                    _testImage(),
              ),
            ),
          );
          await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
          await tester.tap(find.text('Open document'));
          await tester.pumpAndSettle();
          await dismissReaderZonesHint(tester);
          final statusFinder = find.byKey(
            const ValueKey('reader-selection-status'),
          );
          final statusNode = tester.getSemantics(statusFinder);

          await tester.tap(
            find.byKey(const ValueKey('reader-selection-surface')),
          );
          // Allow the double-tap recognizer's minimum inter-tap timer to end,
          // but not its 300 ms single-tap delay: keyboard focus is immediate.
          await tester.pump(const Duration(milliseconds: 50));
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(statusNode.getSemanticsData().label, 'Selected text: e');

          final editable = tester.state<EditableTextState>(
            find.byType(EditableText),
          );
          for (
            var tabs = 0;
            tabs < 12 && !editable.widget.focusNode.hasFocus;
            tabs += 1
          ) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await tester.pump();
          }
          expect(editable.widget.focusNode.hasFocus, isTrue);
          tester.testTextInput.enterText('/tmp/replacement.epub');
          bridge.failCancellationCreation = true;
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pump();

          expect(tester.getSemantics(statusFinder), same(statusNode));
          expect(statusNode.getSemanticsData().label, 'No text selected');
          expect(
            statusNode.getSemanticsData().flagsCollection.isLiveRegion,
            isTrue,
          );
          expect(
            find.text(
              'The operation is no longer available. Reopen the book and try again.',
            ),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox());
          await bridge.disposed.future;
        } finally {
          debugDefaultTargetPlatformOverride = null;
          semantics.dispose();
        }
      },
    );
  }

  for (final format in [FlutterBookFormat.pdf]) {
    for (final device in [
      ui.PointerDeviceKind.mouse,
      ui.PointerDeviceKind.touch,
    ]) {
      testWidgets(
        '$format rendered surface accepts $device selection endpoints',
        (tester) async {
          final bridge = _ControlledBridge(format: format);
          await tester.pumpWidget(
            MaterialApp(
              home: ReaderScreen(
                debugPathEntry: true,
                bridge: bridge,
                decoder: (pixels, {required width, required height}) =>
                    _testImage(),
              ),
            ),
          );
          await tester.enterText(find.byType(ShadInput), '/tmp/book');
          await tester.tap(find.text('Open document'));
          await tester.pumpAndSettle();
          await dismissReaderZonesHint(tester);

          final surface = find.byKey(
            const ValueKey('reader-selection-surface'),
          );
          final rect = tester.getRect(surface);
          final side = rect.shortestSide;
          final surfaceTopLeft = rect.center - Offset(side / 2, side / 2);
          final beforeSelectionCalls = bridge.selectionCalls;
          final beforeRenderCalls = bridge.renderCalls;
          PagePainter painter() =>
              tester
                      .widget<CustomPaint>(
                        find.byWidgetPredicate(
                          (widget) =>
                              widget is CustomPaint &&
                              widget.painter is PagePainter,
                        ),
                      )
                      .painter!
                  as PagePainter;
          expect(painter().anchor, isNull);
          expect(painter().savedSelections, isEmpty);
          final gesture = await tester.createGesture(kind: device);
          await gesture.down(surfaceTopLeft + Offset(side * .2, side * .2));
          await tester.pump(
            device == ui.PointerDeviceKind.touch
                ? const Duration(milliseconds: 600)
                : Duration.zero,
          );
          expect(painter().anchor, 1, reason: 'press must retain the anchor');
          expect(painter().focus, 1);
          await gesture.moveBy(Offset(side * .5, side * .5));
          await gesture.up();
          await tester.pump();

          for (final key in const [
            'selection-swatch-yellow',
            'selection-swatch-green',
            'selection-swatch-blue',
            'selection-swatch-pink',
            'selection-swatch-purple',
            'selection-note',
            'selection-copy',
            'selection-search',
          ]) {
            expect(find.byKey(ValueKey(key)), findsOneWidget);
          }
          expect(bridge.selectionCalls, beforeSelectionCalls);
          expect(bridge.renderCalls, beforeRenderCalls);
          expect(bridge.createCalls, 0);
          expect(painter().anchor, 1);
          expect(painter().focus, 8);

          await tester.tap(
            find.byKey(const ValueKey('selection-swatch-yellow')),
          );
          await tester.pumpAndSettle();
          expect(bridge.createCalls, 1);
          expect(bridge.createdRanges.single, (BigInt.one, BigInt.from(8)));
          await _openNotesPanel(tester);
          expect(_highlightCards(), findsOneWidget);
          expect(painter().savedSelections.single.start, 1);
          expect(painter().savedSelections.single.end, 8);

          await tester.enterText(find.byType(ShadInput), '/tmp/book');
          await tester.tap(find.text('Open document'));
          await tester.pumpAndSettle();
          await _openNotesPanel(tester);
          expect(_highlightCards(), findsOneWidget);
          expect(painter().savedSelections.single.start, 1);
          expect(painter().savedSelections.single.end, 8);

          await tester.pumpWidget(const SizedBox());
          await bridge.disposed.future;
        },
      );
    }
  }

  testWidgets('selection actions fit a compact viewport at large text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final bounds = tester.getRect(surface);
    final side = bounds.shortestSide;
    final contentTopLeft = bounds.center - Offset(side / 2, side / 2);
    final gesture = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.down(contentTopLeft + Offset(side * .2, side * .2));
    await gesture.moveTo(contentTopLeft + Offset(side * .7, side * .7));
    await gesture.up();
    await tester.pump();

    final actions = tester.getRect(
      find.byKey(const ValueKey('selection-actions')),
    );
    expect(actions.left, greaterThanOrEqualTo(0));
    expect(actions.top, greaterThanOrEqualTo(0));
    expect(actions.right, lessThanOrEqualTo(400));
    expect(actions.bottom, lessThanOrEqualTo(300));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('keyboard extends, opens, cancels, and commits selection', (
    tester,
  ) async {
    MethodCall? clipboardCall;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCall = call;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    await tester.tap(find.byKey(const ValueKey('reader-selection-surface')));
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-swatch-yellow')), findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );
    // The keyboard lands on the capsule's first control, the yellow swatch;
    // Tab walks the other swatches and Note to Copy.
    expect(
      tester
          .widget<InkWell>(
            find.descendant(
              of: find.byKey(const ValueKey('selection-swatch-yellow')),
              matching: find.byType(InkWell),
            ),
          )
          .focusNode!
          .hasFocus,
      isTrue,
    );
    for (var step = 0; step < 6; step += 1) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    }
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(clipboardCall?.method, 'Clipboard.setData');
    expect(clipboardCall?.arguments, {'text': 'e'});

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-swatch-yellow')), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(bridge.createdRanges.single, (BigInt.one, BigInt.from(4)));

    await tester.tap(find.byKey(const ValueKey('reader-selection-surface')));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(bridge.createdRanges.last, (BigInt.one, BigInt.from(5)));

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('keyboard actions focus Cancel when other actions are disabled', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      copyEligible: false,
      listFailure: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.pdf');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final bounds = tester.getRect(surface);
    final side = bounds.shortestSide;
    final topLeft = bounds.center - Offset(side / 2, side / 2);
    final gesture = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.down(topLeft + Offset(side * .2, side * .2));
    await gesture.moveBy(Offset(side * .5, side * .5));
    await gesture.up();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    // Neither Copy nor the colours work here, so the keyboard lands on the
    // capsule itself, where Esc still dismisses it.
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'selection actions');
    InkWell inkOf(String key) => tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(InkWell),
      ),
    );
    expect(inkOf('selection-copy').onTap, isNull);
    expect(inkOf('selection-swatch-yellow').onTap, isNull);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('a second touch inside cannot steal the owning drag', (
    tester,
  ) async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final bounds = tester.getRect(surface);
    final side = bounds.shortestSide;
    final topLeft = bounds.center - Offset(side / 2, side / 2);
    final owner = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await owner.down(topLeft + Offset(side * .2, side * .2));
    await tester.pump(const Duration(milliseconds: 600));
    final second = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await second.down(topLeft + Offset(side * .3, side * .3));
    await owner.moveBy(Offset(side * .5, side * .5));
    await tester.pump();

    final painter =
        tester
                .widget<CustomPaint>(
                  find.byWidgetPredicate(
                    (widget) =>
                        widget is CustomPaint && widget.painter is PagePainter,
                  ),
                )
                .painter!
            as PagePainter;
    expect(painter.anchor, 1);
    expect(painter.focus, 8);
    await second.up();
    await owner.up();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('touch cancellation releases selection pointer ownership', (
    tester,
  ) async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book.epub');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final bounds = tester.getRect(surface);
    final side = bounds.shortestSide;
    final topLeft = bounds.center - Offset(side / 2, side / 2);
    final cancelled = await tester.createGesture(
      kind: ui.PointerDeviceKind.touch,
    );
    await cancelled.down(topLeft + Offset(side * .2, side * .2));
    await tester.pump(const Duration(milliseconds: 600));
    await cancelled.moveBy(Offset(side * .5, side * .5));
    await cancelled.cancel();
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-actions')), findsNothing);

    final replacement = await tester.createGesture(
      kind: ui.PointerDeviceKind.touch,
    );
    await replacement.down(topLeft + Offset(side * .2, side * .2));
    await tester.pump(const Duration(milliseconds: 600));
    await replacement.moveBy(Offset(side * .5, side * .5));
    await replacement.up();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('selection-swatch-yellow')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('a book opened under a focused ancestor takes the keyboard, '
      'and the arrow keys and Space turn its pages', (tester) async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      logicalUnitCount: 3,
      immediateLists: true,
    );
    // The shell focuses a key-catching ancestor before the reader's document
    // exists, which the surface's own autofocus cannot take over.
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          autofocus: true,
          child: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            initialPath: '/tmp/book.pdf',
            // Page-key ordinals below exercise single pages, not spreads.
            initialSettings: const FlutterReaderSettings(
              continuous: false,
              theme: 'light',
              epubFontSize: 18,
              epubLineSpacing: 1.5,
              pdfZoom: 0,
              twoPages: false,
            ),
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    expect(find.text('33% · page 1 of 3'), findsOneWidget);

    Future<void> press(LogicalKeyboardKey key, String status) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(find.text(status), findsOneWidget, reason: '$key');
    }

    await press(LogicalKeyboardKey.arrowRight, '67% · page 2 of 3');
    await press(LogicalKeyboardKey.space, '100% · page 3 of 3');
    await press(LogicalKeyboardKey.arrowLeft, '67% · page 2 of 3');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(LogicalKeyboardKey.space, '33% · page 1 of 3');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await press(LogicalKeyboardKey.pageDown, '67% · page 2 of 3');

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('page replacement invalidates a pending touch selection', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      logicalUnitCount: 2,
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/tmp/book.epub',
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final bounds = tester.getRect(surface);
    final side = bounds.shortestSide;
    final topLeft = bounds.center - Offset(side / 2, side / 2);
    final held = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await held.down(topLeft + Offset(side * .2, side * .2));

    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    await tester.pump();
    // The location indicator is the status line (RD-05).
    expect(find.text('100% · page 2 of 2'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await held.moveTo(topLeft + Offset(side * .7, side * .7));
    await held.up();
    await tester.pump();

    expect(find.byKey(const ValueKey('selection-actions')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('losing pointer capture cancels a temporary selection', (
    tester,
  ) async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);

    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final rect = tester.getRect(surface);
    final side = rect.shortestSide;
    final topLeft = rect.center - Offset(side / 2, side / 2);
    final gesture = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.down(topLeft + Offset(side * .2, side * .2));
    await gesture.moveBy(Offset(side * .5, side * .5));
    await tester.pump();
    expect(
      (tester
                  .widget<CustomPaint>(
                    find.byWidgetPredicate(
                      (widget) =>
                          widget is CustomPaint &&
                          widget.painter is PagePainter,
                    ),
                  )
                  .painter
              as PagePainter)
          .focus,
      8,
      reason: 'the test must establish a non-empty drag before cancellation',
    );
    await gesture.cancel();
    await tester.pump();

    final painter =
        tester
                .widget<CustomPaint>(
                  find.byWidgetPredicate(
                    (widget) =>
                        widget is CustomPaint && widget.painter is PagePainter,
                  ),
                )
                .painter!
            as PagePainter;
    expect(painter.anchor, isNull);
    expect(find.byKey(const ValueKey('selection-swatch-yellow')), findsNothing);
    expect(bridge.createCalls, 0);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('selection note action saves the entered note', (tester) async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final rect = tester.getRect(surface);
    final side = rect.shortestSide;
    final topLeft = rect.center - Offset(side / 2, side / 2);
    final gesture = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.down(topLeft + Offset(side * .2, side * .2));
    await gesture.moveBy(Offset(side * .5, side * .5));
    await gesture.up();
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('selection-note')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(ShadInput).last, 'Remember this');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(bridge.storedAnnotations.single.body, 'Remember this');
    expect(bridge.storedAnnotations.single.color, FlutterHighlightColor.yellow);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('failed recovery displays an interrupted note save', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      immediateLists: true,
    );
    final pendingCreate = Completer<FlutterAnnotation>();
    bridge.createCompleter = pendingCreate;
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final rect = tester.getRect(
      find.byKey(const ValueKey('reader-selection-surface')),
    );
    final side = rect.shortestSide;
    final topLeft = rect.center - Offset(side / 2, side / 2);
    final gesture = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.down(topLeft + Offset(side * .2, side * .2));
    await gesture.moveBy(Offset(side * .5, side * .5));
    await gesture.up();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('selection-note')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(ShadInput).last, 'Remember this');
    await tester.tap(find.text('Save'));
    await _waitUntil(() => bridge.createCalls == 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    bridge.openFailure = StateError('book moved');
    pendingCreate.completeError(
      const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.cancelled,
        message: 'operation was cancelled',
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'The operation could not be completed.\n'
        'The note was not saved because the app was suspended. Try again.',
      ),
      findsOneWidget,
    );

    bridge.openFailure = null;
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    expect(bridge.openCalls, 3);
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('relayout preserves an interrupted annotation note warning', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await _openNotesPanel(tester);
    await _chooseHighlightAction(tester, 'Add note');
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('reader-note-edit-field')),
      'Updated note',
    );
    await tester.tap(find.byKey(const ValueKey('reader-note-edit-save')));
    await _waitUntil(() => bridge.updateCalls == 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final recoveryList = Completer<List<FlutterAnnotation>>();
    bridge.listCompleters.add(recoveryList);
    bridge.updateCompleter!.complete(false);
    await tester.pump();
    await tester.pump();
    expect(bridge.listCalls, 2);
    tester.view.physicalSize = const Size(900, 560);
    await tester.pump();
    recoveryList.completeError(StateError('annotation list failed'));
    await tester.pumpAndSettle();

    expect(bridge.listCalls, 3);
    await _openNotesPanel(tester);
    expect(_highlightCards(), findsOneWidget);
    expect(find.textContaining('annotation list failed'), findsNothing);
    expect(
      find.text(
        'The note was not saved because the app was suspended. Try again.',
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('suspension dismisses a note draft with actionable feedback', (
    tester,
  ) async {
    final bridge = _ControlledBridge(format: FlutterBookFormat.pdf);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final surface = find.byKey(const ValueKey('reader-selection-surface'));
    final rect = tester.getRect(surface);
    final side = rect.shortestSide;
    final topLeft = rect.center - Offset(side / 2, side / 2);
    final gesture = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await gesture.down(topLeft + Offset(side * .2, side * .2));
    await gesture.moveBy(Offset(side * .5, side * .5));
    await gesture.up();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('selection-note')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(ShadInput).last, 'Unsaved draft');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(bridge.releasedDocuments, hasLength(1));
    expect(bridge.createCalls, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsNothing);
    expect(
      find.text(
        'Selection action failed: The note was not saved because the app was suspended. Try again.',
      ),
      findsOneWidget,
    );
    expect(bridge.createCalls, 0);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  testWidgets('disposing an open note dialog remains teardown safe', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      bookId: 7,
      initialAnnotations: [_annotation('one')],
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.enterText(find.byType(ShadInput), '/tmp/book');
    await tester.tap(find.text('Open document'));
    await tester.pumpAndSettle();
    await _openNotesPanel(tester);
    await tester.tap(find.byKey(const ValueKey('reader-notes-add-page')));
    await tester.pumpAndSettle();
    expect(find.byType(ShadDialog), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await bridge.disposed.future;
    expect(tester.takeException(), isNull);
  });

  test(
    'failed unit navigation keeps committed content and permits retry',
    () async {
      final bridge = _ControlledBridge(
        logicalUnitCount: 2,
        immediateLists: true,
      );
      // Each engine call is scripted in order, so nothing renders ahead.
      final controller = _epubController(bridge, renderPdfAhead: false);
      await _openControlled(controller, bridge, '/tmp/book.epub');
      final failed = Completer<FlutterRenderedBuffer>();
      bridge.renderCompleters.add(failed);

      controller.dispatch(const ReaderUnitRequested(1));
      failed.completeError(StateError('page two failed'));
      await bridge.waitForOp(2);

      expect(controller.model.unit, 0);
      expect(
        controller.model.selectionSurface?.text,
        'Selectable fixture text',
      );
      controller.dispatch(const ReaderUnitRequested(1));
      await bridge.waitForOp(3);
      expect(controller.model.unit, 1);
      expect(bridge.renderUnits, [0, 1, 1]);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'search and bookmark completions cannot strand each other busy',
    () async {
      final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/book.epub');
      final search = Completer<List<FlutterSearchMatch>>();
      final toggle = Completer<FlutterBookmark?>();
      final listed = Completer<List<FlutterBookmark>>();
      bridge.searchCompleters.add(search);
      bridge.bookmarkToggleCompleters.add(toggle);
      bridge.bookmarkListCompleters.add(listed);

      controller.dispatch(const ReaderBookmarkToggled());
      final bookmarkCancellation = bridge.createdCancellations.last;
      controller.dispatch(const ReaderSearchRequested('needle'));
      expect(
        bridge.cancelled,
        isNot(contains(bookmarkCancellation)),
        reason: 'search replacement must not cancel bookmark reloads',
      );
      search.complete(const []);
      toggle.complete(null);
      listed.complete(const []);
      await _waitUntil(
        () => !controller.model.searchBusy && !controller.model.bookmarkBusy,
      );

      expect(controller.model.searchBusy, isFalse);
      expect(controller.model.bookmarkBusy, isFalse);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  testWidgets('bookmark save failure stays visible when the panel closes', (
    tester,
  ) async {
    // The tools *surface* is retired (contract §7.2 item 1) but the live
    // bookmark controls are retained inside the more panel, so the failure is
    // driven through rendered controls and asserted on the rendered live
    // region — including after the panel that hosted the control is closed.
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final toggle = Completer<FlutterBookmark?>();
    bridge.bookmarkToggleCompleters.add(toggle);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/book.epub',
          initialBookId: 7,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    await revealReaderChrome(tester);

    await tester.tap(find.byKey(const ValueKey('reader-header-bookmark')));
    await tester.pump();
    toggle.completeError(StateError('bookmark commit failed'));
    await tester.pumpAndSettle();

    final error = find.textContaining('Bookmark changes were not saved');
    expect(error, findsOneWidget);
    expect(
      tester
          .getSemantics(error)
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );

    await tester.pumpWidget(const SizedBox());
    await expectLater(
      ReaderController.drainBookWrites(7),
      throwsA(isA<ReaderPersistenceException>()),
    );
    await bridge.disposed.future;
  });

  test('document replacement cannot overtake a bookmark mutation', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/first.epub');
    final toggle = Completer<FlutterBookmark?>();
    bridge.bookmarkToggleCompleters.add(toggle);
    var attemptedReplacement = false;
    controller.addListener(() {
      if (controller.model.bookmarkBusy && !attemptedReplacement) {
        attemptedReplacement = true;
        controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
      }
    });

    controller.dispatch(const ReaderBookmarkToggled());
    await _waitUntil(() => controller.model.bookmarkBusy);

    expect(attemptedReplacement, isTrue);
    expect(bridge.openCalls, 1);
    expect(controller.model.openPath, '/tmp/first.epub');
    expect(
      controller.model.toolError,
      'Bookmark changes are still saving. Try opening again shortly.',
    );
    toggle.complete(null);
    await _waitUntil(() => !controller.model.bookmarkBusy);

    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
    await bridge.waitForOp(2);
    expect(bridge.openCalls, 2);
    expect(controller.model.openPath, '/tmp/replacement.epub');
    controller.dispose();
    await bridge.disposed.future;
  });

  test('an earlier bookmark completion cannot clear a newer fence', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/first.epub');
    final firstToggle = Completer<FlutterBookmark?>();
    final firstList = Completer<List<FlutterBookmark>>();
    final secondToggle = Completer<FlutterBookmark?>();
    bridge.bookmarkToggleCompleters
      ..add(firstToggle)
      ..add(secondToggle);
    bridge.bookmarkListCompleters.add(firstList);
    var startedSecond = false;
    controller.addListener(() {
      if (!controller.model.bookmarkBusy && !startedSecond) {
        startedSecond = true;
        controller.dispatch(const ReaderBookmarkToggled());
      }
    });

    controller.dispatch(const ReaderBookmarkToggled());
    firstToggle.complete(null);
    firstList.complete(const []);
    await _waitUntil(() => bridge.toggledBookmarkOffsets.length == 2);
    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));

    expect(bridge.openCalls, 1);
    expect(controller.model.openPath, '/tmp/first.epub');
    secondToggle.complete(null);
    await _waitUntil(() => !controller.model.bookmarkBusy);
    controller.dispose();
    await bridge.disposed.future;
  });

  test(
    'bookmark toggles use the durable reading offset, not selection',
    () async {
      final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/tmp/book.epub');
      controller.dispatch(const ReaderSelectionStarted(5));

      controller.dispatch(const ReaderBookmarkToggled());
      await _waitUntil(() => !controller.model.bookmarkBusy);

      expect(controller.model.anchor, 5);
      expect(bridge.toggledBookmarkOffsets, [null]);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('same-unit chapter bookmark clears a prior reading offset', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');
    controller.dispatch(const ReaderBookmarkNavigated(0, offset: 5));
    await bridge.waitForOp(2);
    expect(controller.model.readingOffset, 5);

    controller.dispatch(const ReaderBookmarkNavigated(0));
    await bridge.waitForOp(3);

    expect(controller.model.readingOffset, isNull);
    expect(bridge.selectionUnits, [0, 0, 0]);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('page notes and book notes are written, edited and deleted', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final edits = Queue<String?>.from(['first note', 'about the book']);
    final kinds = <FlutterNoteKind>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      placeNoteEditor: (kind) async {
        kinds.add(kind);
        return edits.removeFirst();
      },
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderPageNoteRequested());
    await _waitUntil(() => controller.model.notes.length == 1);
    final page = controller.model.notes.single;
    expect(page.kind, FlutterNoteKind.page);
    expect(page.unit, BigInt.zero);
    expect(page.body, 'first note');

    controller.dispatch(const ReaderBookNoteRequested());
    await _waitUntil(() => controller.model.notes.length == 2);
    expect(controller.model.notes.last.kind, FlutterNoteKind.book);
    expect(controller.model.notes.last.unit, isNull);

    // An edit in place is saved trimmed; an empty one is not saved.
    controller.dispatch(ReaderNoteSaved(page.id, '  edited note '));
    await _waitUntil(() => controller.model.notes.first.body == 'edited note');
    controller.dispatch(ReaderNoteSaved(page.id, '  '));
    expect(controller.model.notesBusy, isFalse);
    expect(kinds, [FlutterNoteKind.page, FlutterNoteKind.book]);

    controller.dispatch(ReaderNoteDeleted(page.id));
    await _waitUntil(() => controller.model.notes.length == 1);
    expect(bridge.deleteCalls, 1);
    expect(controller.model.notesBusy, isFalse);
    expect(controller.model.toolError, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('a dismissed or empty note editor writes nothing', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final edits = Queue<String?>.from([null, '   ']);
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      placeNoteEditor: (_) async => edits.removeFirst(),
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderPageNoteRequested());
    await _waitUntil(() => !controller.model.notesBusy);
    controller.dispatch(const ReaderBookNoteRequested());
    await _waitUntil(() => !controller.model.notesBusy);

    expect(edits, isEmpty);
    expect(bridge.placeNotes, isEmpty);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('toggling a bookmarked place deletes its bookmark', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    bridge.bookmarkListCompleters.add(
      Completer<List<FlutterBookmark>>()..complete([_bookmark(11)]),
    );
    final controller = _epubController(bridge);
    controller.dispatch(const ReaderOpenRequested('/tmp/book.epub', bookId: 7));
    await bridge.waitForOp(1);
    await _waitUntil(() => controller.model.bookmarks.isNotEmpty);
    bridge.bookmarkListCompleters.add(
      Completer<List<FlutterBookmark>>()..complete(const []),
    );

    controller.dispatch(const ReaderBookmarkToggled());
    await _waitUntil(() => !controller.model.bookmarkBusy);

    expect(bridge.deletedBookmarkIds, [11]);
    expect(bridge.toggledBookmarkOffsets, isEmpty);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('a stale note dialog cannot write to a replacement document', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final editor = Completer<String?>();
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      noteEditor: (_) => editor.future,
    );
    await _openControlled(controller, bridge, '/tmp/one.epub');
    controller.dispatch(const ReaderPageNoteRequested());
    controller.dispatch(const ReaderOpenRequested('/tmp/two.epub', bookId: 7));
    editor.complete('must not leak');
    await bridge.waitForOp(2);
    await Future<void>.delayed(Duration.zero);

    expect(bridge.placeNotes, isEmpty);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('suspending cancels a note draft without a write', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final editor = Completer<String?>();
    var cancellations = 0;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      placeNoteEditor: (_) => editor.future,
      noteEditorCanceller: () => cancellations += 1,
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderPageNoteRequested());
    expect(controller.model.modalEffect, ReaderModalEffect.placeNote);
    controller.dispatch(const ReaderSuspended());
    editor.complete('must not save');
    await Future<void>.delayed(Duration.zero);

    expect(cancellations, 1);
    expect(bridge.placeNotes, isEmpty);
    expect(controller.model.toolError, contains('note was not saved'));
    controller.dispose();
    await bridge.disposed.future;
  });

  test('dispose drains an in-flight note write', () async {
    final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
    final gate = Completer<void>();
    bridge.noteWriteGate = gate;
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      placeNoteEditor: (_) async => 'note',
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderBookNoteRequested());
    await _waitUntil(() => bridge.noteWrites == 1);
    controller.dispose();
    expect(bridge.isDisposed, isFalse);

    gate.complete();
    await bridge.disposed.future;
    expect(bridge.placeNotes.single.body, 'note');
  });

  test(
    'tool completion resumes recovery with stable library identity',
    () async {
      final bridge = _ControlledBridge(bookId: 7, immediateLists: true);
      final controller = _epubController(bridge);
      controller.dispatch(
        const ReaderOpenRequested('/books/a.epub', bookId: 7),
      );
      await bridge.waitForOp(1);
      final search = Completer<List<FlutterSearchMatch>>();
      bridge.searchCompleters.add(search);

      controller.dispatch(const ReaderSearchRequested('needle'));
      controller.dispatch(const ReaderSuspended());
      controller.dispatch(const ReaderResumed());
      search.complete(const []);
      await _waitUntil(() => bridge.openedLibraryBookIds.length == 2);
      await bridge.waitForOp(3);

      expect(bridge.openedLibraryBookIds, [7, 7]);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('reading-state writes remain ordered across rapid navigation', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      logicalUnitCount: 3,
      immediateLists: true,
    );
    final firstSave = Completer<void>();
    bridge.readingStateCompleters.add(firstSave);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderUnitRequested(1, offset: 11));
    await bridge.waitForOp(2);
    await _waitUntil(() => bridge.savedReadingStates.length == 1);
    controller.dispatch(const ReaderUnitRequested(2, offset: 22));
    await bridge.waitForOp(3);
    expect(bridge.savedReadingStates.map((state) => state.unit.toInt()), [1]);

    firstSave.complete();
    await _waitUntil(() => bridge.savedReadingStates.length == 2);
    expect(
      bridge.savedReadingStates.map(
        (state) => (state.unit.toInt(), state.offset?.toInt()),
      ),
      [(1, 11), (2, 22)],
    );
    controller.dispose();
    await bridge.disposed.future;
  });

  test('newer reading-state success clears an obsolete save failure', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      logicalUnitCount: 3,
      immediateLists: true,
    );
    final firstSave = Completer<void>();
    bridge.readingStateCompleters.add(firstSave);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderUnitRequested(1, offset: 11));
    await bridge.waitForOp(2);
    await _waitUntil(() => bridge.savedReadingStates.length == 1);
    controller.dispatch(const ReaderUnitRequested(2, offset: 22));
    await bridge.waitForOp(3);

    firstSave.completeError(StateError('old save failed'));
    await controller.drainReadingStateWrites(7);

    expect(bridge.savedReadingStates.map((state) => state.unit.toInt()), [
      1,
      2,
    ]);
    expect(controller.model.toolError, isNull);
    expect(controller.model.persistenceError, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('reading-state recovery preserves a bookmark write failure', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      logicalUnitCount: 3,
      immediateLists: true,
    );
    final firstSave = Completer<void>();
    final bookmark = Completer<FlutterBookmark?>();
    bridge.readingStateCompleters.add(firstSave);
    bridge.bookmarkToggleCompleters.add(bookmark);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderUnitRequested(1));
    await _waitUntil(() => bridge.savedReadingStates.length == 1);
    firstSave.completeError(StateError('position failed'));
    await _waitUntil(
      () =>
          controller.model.persistenceError?.startsWith(
            'Reading position was not saved:',
          ) ??
          false,
    );
    controller.dispatch(const ReaderBookmarkToggled());
    bookmark.completeError(StateError('bookmark failed'));
    await _waitUntil(() => !controller.model.bookmarkBusy);

    controller.dispatch(const ReaderUnitRequested(2));
    await _waitUntil(() => bridge.savedReadingStates.length == 2);
    await expectLater(
      ReaderController.drainBookWrites(7),
      throwsA(
        isA<ReaderPersistenceException>().having(
          (error) => error.message,
          'message',
          'Bookmark changes were not saved: The operation could not be completed.',
        ),
      ),
    );
    expect(
      controller.model.persistenceError,
      'Bookmark changes were not saved: The operation could not be completed.',
    );

    controller.dispose();
    await bridge.disposed.future;
  });

  test('reading-state failure and recovery preserve an older bookmark failure', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      logicalUnitCount: 3,
      immediateLists: true,
    );
    final bookmark = Completer<FlutterBookmark?>();
    final failedSave = Completer<void>();
    bridge.bookmarkToggleCompleters.add(bookmark);
    bridge.readingStateCompleters.add(failedSave);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderBookmarkToggled());
    bookmark.completeError(StateError('bookmark failed'));
    await _waitUntil(() => !controller.model.bookmarkBusy);
    expect(
      controller.model.persistenceError,
      'Bookmark changes were not saved: The operation could not be completed.',
    );

    controller.dispatch(const ReaderUnitRequested(1));
    await _waitUntil(() => bridge.savedReadingStates.length == 1);
    failedSave.completeError(StateError('position failed'));
    await _waitUntil(
      () =>
          controller.model.toolError?.startsWith(
            'Reading position was not saved:',
          ) ??
          false,
    );
    controller.dispatch(const ReaderUnitRequested(2));
    await _waitUntil(() => bridge.savedReadingStates.length == 2);
    await expectLater(
      ReaderController.drainBookWrites(7),
      throwsA(
        isA<ReaderPersistenceException>().having(
          (error) => error.message,
          'message',
          'Bookmark changes were not saved: The operation could not be completed.',
        ),
      ),
    );
    expect(
      controller.model.persistenceError,
      'Bookmark changes were not saved: The operation could not be completed.',
    );

    controller.dispose();
    await bridge.disposed.future;
  });

  test('reading-state save failure is exposed outside tool chrome', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      logicalUnitCount: 2,
      immediateLists: true,
    );
    final save = Completer<void>();
    bridge.readingStateCompleters.add(save);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/tmp/book.epub');

    controller.dispatch(const ReaderUnitRequested(1));
    await bridge.waitForOp(2);
    await _waitUntil(() => bridge.savedReadingStates.isNotEmpty);
    save.completeError(StateError('commit failed'));
    await expectLater(
      controller.drainReadingStateWrites(7),
      throwsA(
        isA<ReaderPersistenceException>().having(
          (error) => error.message,
          'message',
          'Reading position was not saved: The operation could not be completed.',
        ),
      ),
    );

    expect(
      controller.model.persistenceError,
      'Reading position was not saved: The operation could not be completed.',
    );
    expect(controller.model.openPanel, isNull);
    controller.dispose();
    await bridge.disposed.future;
  });

  testWidgets('three PDF page turns away from a jump close Back', (
    tester,
  ) async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      bookId: 7,
      logicalUnitCount: 8,
      immediateLists: true,
    );
    final requests = ReaderPlaceRequests();
    Future<void> disposeReader() async {
      if (bridge.disposed.isCompleted) return;
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    }

    addTearDown(disposeReader);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          bridge: bridge,
          initialPath: '/books/book.pdf',
          initialBookId: 7,
          placeRequests: requests,
          // Keep the single-page destinations independent of stage width.
          initialSettings: const FlutterReaderSettings(
            continuous: false,
            theme: 'light',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 0,
            twoPages: false,
          ),
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    final back = find.byKey(const ValueKey('reader-back-pill'));

    requests.go(const ReaderPlace(5));
    await tester.pumpAndSettle();
    expect(find.text('Back to page 1'), findsOneWidget);
    for (var turn = 0; turn < 3; turn += 1) {
      expect(back, findsOneWidget, reason: 'after $turn turns');
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
    }
    expect(back, findsNothing);

    // A jump from where the last one left starts the three turns over.
    requests.go(const ReaderPlace(0));
    await tester.pumpAndSettle();
    expect(find.text('Back to page 3'), findsOneWidget);
    for (var turn = 0; turn < 2; turn += 1) {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
    }
    requests.go(const ReaderPlace(5));
    await tester.pumpAndSettle();
    for (var turn = 0; turn < 3; turn += 1) {
      expect(back, findsOneWidget, reason: 'after $turn turns');
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
    }
    expect(back, findsNothing);

    await disposeReader();
  });

  testWidgets('persistence errors fit a compact reader at large text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      bookId: 7,
      logicalUnitCount: 2,
      immediateLists: true,
      saveReadingStateFailure: StateError('commit failed'),
    );
    Future<void> disposeReader() async {
      if (bridge.disposed.isCompleted) return;
      await tester.pumpWidget(const SizedBox());
      await bridge.disposed.future;
    }

    addTearDown(disposeReader);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: MaterialApp(
          home: ReaderScreen(
            debugPathEntry: true,
            bridge: bridge,
            initialPath: '/books/book.epub',
            initialBookId: 7,
            decoder: (pixels, {required width, required height}) =>
                _testImage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    await _waitUntil(() => bridge.savedReadingStates.isNotEmpty);
    await tester.pumpAndSettle();

    final persistenceError = find.textContaining(
      'Reading position was not saved',
    );
    expect(persistenceError, findsOneWidget);
    // The recorded failure is a live region, not only visible text.
    expect(
      tester
          .getSemantics(persistenceError)
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    final readerRect = tester.getRect(find.byType(ReaderScreen));
    final errorRect = tester.getRect(
      find.textContaining('Reading position was not saved'),
    );
    final errorViewportRect = tester.getRect(
      find.ancestor(
        of: find.textContaining('Reading position was not saved'),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(readerRect.contains(errorViewportRect.topLeft), isTrue);
    expect(
      errorViewportRect.right <= readerRect.right &&
          errorViewportRect.bottom <= readerRect.bottom,
      isTrue,
    );
    expect(errorViewportRect.height, greaterThan(0));
    expect(errorViewportRect.contains(errorRect.topLeft), isTrue);
    final contentSize = tester.getSize(
      find.byKey(const ValueKey('reader-content-semantics')),
    );
    expect(contentSize.width, greaterThan(0));
    expect(contentSize.height, greaterThan(0));
    await expectLater(
      ReaderController.drainBookWrites(7),
      throwsA(isA<ReaderPersistenceException>()),
    );
    await disposeReader();
  });

  testWidgets('reader panels remain bounded above a compact keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    addTearDown(tester.view.reset);
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      bookId: 7,
      immediateLists: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/book.epub',
          initialBookId: 7,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    await revealReaderChrome(tester);
    // The page field lives in the Contents sheet and must stay inside the
    // usable viewport above the keyboard (640 logical height minus the 280
    // inset), not merely inside the window.
    await tester.tap(find.byKey(const ValueKey('reader-header-contents')));
    await tester.pump();

    expect(tester.takeException(), isNull);
    const usableHeight = 640 - 280;
    final readerRect = tester.getRect(find.byType(ReaderScreen));
    final toolsRect = tester.getRect(
      find.byKey(const ValueKey('reader-page-input')),
    );
    final panelRect = tester.getRect(
      find.byKey(const ValueKey('reader-panel-contents')),
    );
    final contentRect = tester.getRect(
      find.byKey(const ValueKey('reader-content-semantics')),
    );
    expect(toolsRect.height, greaterThan(0));
    expect(panelRect.height, greaterThan(0));
    expect(contentRect.height, greaterThan(0));
    expect(readerRect.contains(toolsRect.topLeft), isTrue);
    expect(toolsRect.bottom <= usableHeight, isTrue);
    expect(panelRect.bottom <= usableHeight, isTrue);
    expect(contentRect.bottom <= usableHeight, isTrue);

    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });

  test(
    'failed reading-state restoration does not save fallback progress',
    () async {
      final bridge = _ControlledBridge(
        bookId: 7,
        logicalUnitCount: 2,
        immediateLists: true,
        loadReadingStateFailure: StateError('temporary read failure'),
      );
      // Each engine call is scripted in order, so nothing renders ahead.
      final controller = _epubController(bridge, renderPdfAhead: false);
      controller.dispatch(
        const ReaderOpenRequested('/tmp/book.epub', bookId: 7),
      );
      await bridge.waitForOp(1);

      bridge.renderFailure = true;
      controller.dispatch(const ReaderUnitRequested(1));
      await bridge.waitForOp(2);
      bridge.renderFailure = false;
      controller.dispatch(
        const ReaderViewportChanged(ReaderLayout(width: 520)),
      );
      await bridge.waitForOp(3);

      expect(controller.model.toolError, isNull);
      expect(
        controller.model.persistenceError,
        contains('could not be restored'),
      );
      expect(controller.model.openPanel, isNull);
      expect(bridge.savedReadingStates, isEmpty);

      controller.dispatch(const ReaderUnitRequested(1));
      await bridge.waitForOp(4);
      await _waitUntil(() => bridge.savedReadingStates.isNotEmpty);
      expect(bridge.savedReadingStates.single.unit, BigInt.one);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'queued saves retain progress metadata after document replacement',
    () async {
      final bridge = _ControlledBridge(
        bookId: 7,
        logicalUnitCount: 3,
        immediateLists: true,
      );
      final firstSave = Completer<void>();
      bridge.readingStateCompleters.add(firstSave);
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/books/book.epub');
      controller.dispatch(const ReaderUnitRequested(1));
      await bridge.waitForOp(2);
      await _waitUntil(() => bridge.savedReadingStates.length == 1);
      controller.dispatch(const ReaderUnitRequested(2));
      await bridge.waitForOp(3);

      bridge.logicalUnitCount = 9;
      controller.dispatch(const ReaderOpenRequested('/books/replacement.epub'));
      await bridge.waitForOp(4);
      firstSave.complete();
      await _waitUntil(() => bridge.savedReadingStates.length == 2);

      expect(bridge.savedReadingStateUnitCounts, [
        BigInt.from(3),
        BigInt.from(3),
      ]);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'blocked reading-state writes coalesce to the latest position',
    () async {
      final bridge = _ControlledBridge(
        bookId: 7,
        logicalUnitCount: 20,
        immediateLists: true,
      );
      final firstSave = Completer<void>();
      bridge.readingStateCompleters.add(firstSave);
      final controller = _epubController(bridge);
      await _openControlled(controller, bridge, '/books/book.epub');

      for (var unit = 1; unit <= 10; unit += 1) {
        controller.dispatch(ReaderUnitRequested(unit));
        await bridge.waitForOp(unit + 1);
      }
      expect(bridge.savedReadingStates.map((state) => state.unit.toInt()), [1]);

      firstSave.complete();
      await controller.drainReadingStateWrites(7);
      expect(bridge.savedReadingStates.map((state) => state.unit.toInt()), [
        1,
        10,
      ]);
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test(
    'book queue orders saves and restoration across bridge instances',
    () async {
      final olderBridge = _ControlledBridge(
        bookId: 7,
        logicalUnitCount: 3,
        immediateLists: true,
      );
      final newerBridge = _ControlledBridge(
        bookId: 7,
        logicalUnitCount: 3,
        immediateLists: true,
      );
      final oldSave = Completer<void>();
      olderBridge.readingStateCompleters.add(oldSave);
      final older = _epubController(olderBridge);
      older.dispatch(const ReaderOpenRequested('/books/book.epub', bookId: 7));
      await olderBridge.waitForOp(1);
      older.dispatch(const ReaderUnitRequested(1, offset: 11));
      await olderBridge.waitForOp(2);
      await _waitUntil(() => olderBridge.savedReadingStates.length == 1);

      final newer = _epubController(newerBridge);
      newer.dispatch(const ReaderOpenRequested('/books/book.epub', bookId: 7));
      await Future<void>.delayed(Duration.zero);
      expect(newerBridge.loadReadingStateCalls, 0);

      oldSave.complete();
      await newerBridge.waitForOp(1);
      expect(newerBridge.loadReadingStateCalls, 1);
      newer.dispatch(const ReaderUnitRequested(2, offset: 22));
      await newerBridge.waitForOp(2);
      await newer.drainReadingStateWrites(7);
      expect(
        [
          ...olderBridge.savedReadingStates,
          ...newerBridge.savedReadingStates,
        ].map((state) => (state.unit.toInt(), state.offset?.toInt())),
        [(1, 11), (2, 22)],
      );

      newer.dispose();
      older.dispose();
      await Future.wait([
        newerBridge.disposed.future,
        olderBridge.disposed.future,
      ]);
    },
  );

  test(
    'book drain blocks reopen until an accepted bookmark commit finishes',
    () async {
      final olderBridge = _ControlledBridge(bookId: 7, immediateLists: true);
      final commit = Completer<FlutterBookmark?>();
      olderBridge.bookmarkToggleCompleters.add(commit);
      final older = _epubController(olderBridge);
      older.dispatch(const ReaderOpenRequested('/books/book.epub', bookId: 7));
      await olderBridge.waitForOp(1);
      older.dispatch(const ReaderBookmarkToggled());
      await _waitUntil(() => olderBridge.toggledBookmarkOffsets.isNotEmpty);
      older.dispose();

      final newerBridge = _ControlledBridge(bookId: 7, immediateLists: true);
      final newer = _epubController(newerBridge);
      newer.dispatch(const ReaderOpenRequested('/books/book.epub', bookId: 7));
      await Future<void>.delayed(Duration.zero);
      expect(newerBridge.loadReadingStateCalls, 0);

      commit.complete(_bookmark(11));
      await newerBridge.waitForOp(1);
      expect(newerBridge.loadReadingStateCalls, 1);

      newer.dispose();
      await Future.wait([
        olderBridge.disposed.future,
        newerBridge.disposed.future,
      ]);
    },
  );

  test('book drain reports an accepted save failure after disposal', () async {
    final bridge = _ControlledBridge(
      bookId: 7,
      logicalUnitCount: 2,
      immediateLists: true,
    );
    final commit = Completer<void>();
    bridge.readingStateCompleters.add(commit);
    final controller = _epubController(bridge);
    await _openControlled(controller, bridge, '/books/book.epub');
    controller.dispatch(const ReaderUnitRequested(1));
    await _waitUntil(() => bridge.savedReadingStates.isNotEmpty);

    controller.dispose();
    final drain = ReaderController.drainBookWrites(7);
    commit.completeError(StateError('late commit failed'));

    await expectLater(
      drain,
      throwsA(
        isA<ReaderPersistenceException>().having(
          (error) => error.message,
          'message',
          'Reading position was not saved: The operation could not be completed.',
        ),
      ),
    );
    await bridge.disposed.future;
  });

  test(
    'annotation navigation loads its unit before revealing its range',
    () async {
      final bridge = _ControlledBridge(
        logicalUnitCount: 2,
        initialAnnotations: [_annotation('later', unit: 1)],
        immediateLists: true,
      );
      final focusTargets = <ReaderFocusTarget>[];
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) => _testImage(),
        focusAdapter: focusTargets.add,
      );
      await _openControlled(controller, bridge, '/tmp/book.epub');

      controller.dispatch(const ReaderAnnotationNavigated('later'));
      await bridge.waitForOp(2);

      expect(controller.model.unit, 1);
      expect(controller.model.anchor, 1);
      expect(controller.model.focus, 3);
      expect(controller.model.selectionPhase, ReaderSelectionPhase.selected);
      expect(controller.model.selectedText, 'el');
      expect(controller.model.selectionDescription, contains('Selected text'));
      expect(focusTargets, contains(ReaderFocusTarget.surface));
      controller.dispose();
      await bridge.disposed.future;
    },
  );

  test('replaced cross-unit navigation cannot steal reader focus', () async {
    final bridge = _ControlledBridge(
      logicalUnitCount: 2,
      initialAnnotations: [_annotation('later', unit: 1)],
      immediateLists: true,
    );
    final scheduled = <VoidCallback>[];
    final focusTargets = <ReaderFocusTarget>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      focusAdapter: focusTargets.add,
      frameScheduler: scheduled.add,
    );
    await _openControlled(controller, bridge, '/tmp/book.epub');
    controller.dispatch(const ReaderAnnotationNavigated('later'));
    await bridge.waitForOp(2);
    expect(scheduled, hasLength(1));
    controller.dispatch(const ReaderSelectionActionsRequested());
    scheduled.single();
    expect(focusTargets, [ReaderFocusTarget.actions]);
    focusTargets.clear();

    controller.dispatch(const ReaderOpenRequested('/tmp/replacement.epub'));
    await bridge.waitForOp(3);
    scheduled.single();

    expect(focusTargets, isEmpty);
    controller.dispose();
    await bridge.disposed.future;
  });

  test('PDF navigation publishes render when optional tools fail', () async {
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      logicalUnitCount: 2,
      selectionFailure: true,
      listFailure: true,
      immediateLists: true,
    );
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) => _testImage(),
      // Each engine call is scripted in order, so nothing renders ahead.
      renderPdfAhead: false,
    );
    await _openControlled(controller, bridge, '/tmp/book.pdf');

    controller.dispatch(const ReaderUnitRequested(1));
    await bridge.waitForOp(2);

    expect(controller.model.unit, 1);
    expect(controller.model.pageImage, isNotNull);
    expect(
      controller.model.selectionError,
      'The operation could not be completed.',
    );
    expect(
      controller.model.annotationError,
      'The operation could not be completed.',
    );
    expect(bridge.renderUnits, [0, 1]);
    controller.dispose();
    await bridge.disposed.future;
  });
  testWidgets('rejected Open reveals the pending bookmark write', (
    tester,
  ) async {
    // Driven through rendered controls: the retained bookmark toggle lives in
    // the more panel (contract §7.2 item 1 retires the tools surface) and the
    // dev-only path entry requests the replacement open. The rejected open must
    // be visible, not silent.
    final bridge = _ControlledBridge(
      format: FlutterBookFormat.pdf,
      bookId: 7,
      immediateLists: true,
    );
    final toggle = Completer<FlutterBookmark?>();
    bridge.bookmarkToggleCompleters.add(toggle);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          debugPathEntry: true,
          bridge: bridge,
          initialPath: '/books/first.epub',
          initialBookId: 7,
          decoder: (pixels, {required width, required height}) => _testImage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await dismissReaderZonesHint(tester);
    await revealReaderChrome(tester);

    await tester.tap(find.byKey(const ValueKey('reader-header-bookmark')));
    await tester.pump();

    await tester.enterText(
      find.bySemanticsLabel('Document path'),
      '/books/replacement.epub',
    );
    await tester.tap(find.text('Open document'));
    await tester.pump();

    // The rejection is rendered persistently while the pending write is open.
    const rejection =
        'Bookmark changes are still saving. Try opening again shortly.';
    expect(find.text(rejection), findsOneWidget);
    expect(
      tester
          .getSemantics(find.text(rejection))
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );

    toggle.complete(null);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await bridge.disposed.future;
  });
}

FlutterAnnotation _annotation(String id, {int unit = 0}) => FlutterAnnotation(
  id: id,
  unit: BigInt.from(unit),
  resolution: FlutterAnnotationResolution.exact,
  textRange: FlutterAnnotationTextRange(start: BigInt.one, end: BigInt.from(3)),
  color: FlutterHighlightColor.yellow,
);

FlutterBookmark _bookmark(int id) => FlutterBookmark(
  id: id,
  bookId: 7,
  unit: BigInt.zero,
  color: 'yellow',
  createdAt: '2026-09-11T00:00:00Z',
);

FlutterAnnotationAssociationSource _associationSource([String suffix = '']) =>
    FlutterAnnotationAssociationSource(
      versionId: 'source-version${suffix.isEmpty ? '' : '-$suffix'}',
      format: FlutterBookFormat.pdf,
      localPath: '/tmp/original.epub',
      fingerprintAlgorithm: 'blake3',
      fingerprintVersion: 1,
      fingerprint: Uint8List.fromList([1, 2, 3, 4]),
      liveAnnotations: BigInt.one,
    );

FlutterRenderedBuffer _buffer(BigInt id) => FlutterRenderedBuffer(
  handle: FlutterBufferHandle(registry: BigInt.one, id: id),
  width: 1,
  height: 1,
  byteLen: BigInt.from(4),
);

FlutterSelectionSurface _surface(
  BigInt id, {
  required bool raster,
  String text = 'x',
}) => FlutterSelectionSurface(
  width: 1,
  height: 1,
  text: text,
  copyEligible: true,
  endpoints: const [],
  graphemeBoundaries: Uint32List.fromList(
    List.generate(text.runes.length + 1, (index) => index),
  ),
  wordBoundaries: Uint32List.fromList(
    text.isEmpty ? [0] : [0, text.runes.length],
  ),
  visualLines: const [],
);

/// Expects the usable document box to remain inside the reading stage.
void _expectViewportInsideStage(WidgetTester tester, {String? reason}) {
  final document = tester.getRect(_documentArea);
  final stage = tester.getRect(find.byKey(const ValueKey('reader-stage')));
  expect(document.width, greaterThan(0), reason: reason);
  expect(document.height, greaterThan(0), reason: reason);
  expect(document.left, greaterThanOrEqualTo(stage.left), reason: reason);
  expect(document.top, greaterThanOrEqualTo(stage.top), reason: reason);
  expect(document.right, lessThanOrEqualTo(stage.right), reason: reason);
  expect(document.bottom, lessThanOrEqualTo(stage.bottom), reason: reason);
}

/// Opens the reader's Notes panel, where the highlights and their recovery
/// actions are listed, unless it is already open.
Future<void> _openNotesPanel(WidgetTester tester) async {
  if (find.byKey(const ValueKey('reader-panel-notes')).evaluate().isNotEmpty) {
    return;
  }
  await dismissReaderZonesHint(tester);
  await revealReaderChrome(tester);
  await tester.tap(find.byKey(const ValueKey('reader-header-notes')));
  await tester.pumpAndSettle();
}

/// Chooses [action] from a highlight card's menu in the Notes panel.
Future<void> _chooseHighlightAction(
  WidgetTester tester,
  String action, {
  String id = 'one',
}) async {
  await tester.tap(find.byKey(ValueKey('reader-annotation-$id-actions')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(action).last);
}

/// Whether a highlight card's actions can be chosen.
bool _highlightActionsEnabled(WidgetTester tester, {String id = 'one'}) =>
    tester
        .widget<ShadButton>(
          find.descendant(
            of: find.byKey(ValueKey('reader-annotation-$id-actions')),
            matching: find.byType(ShadButton),
          ),
        )
        .onPressed !=
    null;

/// The Notes panel's highlight cards, by the control that opens each.
Finder _highlightCards() => find.byWidgetPredicate(
  (widget) => switch (widget.key) {
    ValueKey<String>(:final value) =>
      value.startsWith('reader-annotation-') && value.endsWith('-open'),
    _ => false,
  },
);

Future<void> _waitUntil(bool Function() condition) async {
  while (!condition()) {
    await Future<void>.delayed(Duration.zero);
  }
}

List<FlutterAnnotation> _resolutionAnnotations() => [
  FlutterAnnotation(
    id: 'recovered',
    unit: BigInt.zero,
    resolution: FlutterAnnotationResolution.recovered,
    textRange: FlutterAnnotationTextRange(
      start: BigInt.one,
      end: BigInt.from(3),
    ),
    color: FlutterHighlightColor.yellow,
  ),
  FlutterAnnotation(
    id: 'ambiguous',
    unit: BigInt.zero,
    resolution: FlutterAnnotationResolution.ambiguous,
    color: FlutterHighlightColor.green,
  ),
  FlutterAnnotation(
    id: 'orphaned',
    unit: BigInt.zero,
    resolution: FlutterAnnotationResolution.orphaned,
    color: FlutterHighlightColor.blue,
  ),
];

Future<void> _openControlled(
  ReaderController controller,
  _ControlledBridge bridge,
  String path,
) async {
  final target = bridge.finishedOperations + 1;
  controller.dispatch(ReaderOpenRequested(path));
  await bridge.waitForOp(target);
}

final class _ControlledBridge
    with BridgePdfEngine, BridgeRecords
    implements FlutterBridge {
  _ControlledBridge({
    this.format = FlutterBookFormat.pdf,
    this.logicalUnitCount = 1,
    this.bookId,
    List<FlutterAnnotation> initialAnnotations = const [],
    List<FlutterAnnotationAssociationSource> associationSources = const [],
    List<FlutterAnnotation> associatedAnnotations = const [],
    this.associationFailure,
    this.selectionFailure = false,
    this.listFailure = false,
    this.immediateLists = false,
    this.initialListCompleter,
    this.selectionVisualLines,
    this.copyEligible = true,
    this.initialReadingState,
    this.loadReadingStateFailure,
    this.saveReadingStateFailure,
  }) : initialAnnotations = List.of(initialAnnotations),
       storedAnnotations = List.of(initialAnnotations),
       associationSources = List.of(associationSources),
       associatedAnnotations = List.of(associatedAnnotations);

  FlutterBookFormat format;
  int logicalUnitCount;
  final int? bookId;

  @override
  int get pdfEnginePageCount => logicalUnitCount;
  final List<FlutterAnnotation> initialAnnotations;
  final List<FlutterAnnotation> storedAnnotations;
  final List<FlutterAnnotationAssociationSource> associationSources;
  final List<FlutterAnnotation> associatedAnnotations;
  final Object? associationFailure;
  bool selectionFailure;
  var renderFailure = false;
  bool listFailure;
  final bool immediateLists;
  final Completer<List<FlutterAnnotation>>? initialListCompleter;
  final List<FlutterSelectionVisualLine>? selectionVisualLines;
  final bool copyEligible;
  final FlutterReadingState? initialReadingState;
  final Object? loadReadingStateFailure;
  final Object? saveReadingStateFailure;
  final disposed = Completer<void>();
  final createdCancellations = <BigInt>[];
  final releasedCancellations = <BigInt>[];
  final cancelled = <BigInt>[];
  final selectionCompleters = Queue<Completer<FlutterSelectionSurface>>();
  final renderCompleters = Queue<Completer<FlutterRenderedBuffer>>();
  final listCompleters = Queue<Completer<List<FlutterAnnotation>>>();
  final takenBuffers = <FlutterBufferHandle>[];
  final releasedBuffers = <FlutterBufferHandle>[];
  final releasedDocuments = <FlutterDocumentHandle>[];
  final events = <String>[];
  Completer<bool>? updateCompleter = Completer<bool>();
  Completer<bool>? deleteCompleter;
  Completer<FlutterAnnotation>? createCompleter;
  Completer<List<FlutterAnnotation>>? pendingList;
  var listCalled = Completer<void>();
  var listCalls = 0;
  var openCalls = 0;
  var updateCalls = 0;
  var createCalls = 0;
  var deleteCalls = 0;
  var associationListCalls = 0;
  var associationCalls = 0;
  var selectionCalls = 0;
  var renderCalls = 0;
  var loadReadingStateCalls = 0;
  var finishedOperations = 0;
  var disposeCount = 0;
  var failCancellationCreation = false;
  Object? openFailure;
  var _nextId = BigInt.one;
  final _listedDocuments = <BigInt>{};
  final createdRanges = <(BigInt, BigInt)>[];
  final createdScales = <double>[];
  final selectionLayouts = <ReaderLayout>[];

  /// Holds every selection-surface call open until the test completes it.
  bool holdSelectionSurfaces = false;
  final heldSelectionSurfaces = <Completer<FlutterSelectionSurface>>[];

  final renderScales = <double>[];
  final selectionUnits = <int>[];
  final renderUnits = <int>[];
  final listScales = <double>[];
  final openRequests = <FlutterOpenRequest>[];
  final openedLibraryBookIds = <int>[];
  final savedReadingStates = <FlutterReadingState>[];
  final savedReadingStateUnitCounts = <BigInt>[];
  final toggledBookmarkOffsets = <BigInt?>[];
  final deletedBookmarkIds = <int>[];
  final searchCompleters = Queue<Completer<List<FlutterSearchMatch>>>();
  final associationCompleters =
      Queue<Completer<FlutterAnnotationAssociationOutcome>>();
  final bookmarkListCompleters = Queue<Completer<List<FlutterBookmark>>>();
  final bookmarkToggleCompleters = Queue<Completer<FlutterBookmark?>>();
  final readingStateCompleters = Queue<Completer<void>>();
  final associatedSourceIds = <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  Future<void> waitForOp(int count) async {
    while (finishedOperations < count) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(Duration.zero);
  }

  void _alive() {
    if (isDisposed) throw StateError('bridge used after disposal');
  }

  @override
  bool get isDisposed => disposeCount != 0;

  /// Cancellation ids the EPUB source read was asked to use.
  ///
  /// The shared source load owns its own token, so a relayout superseding
  /// another does not cancel it; tests exclude these from the relayout tokens
  /// they expect to be cancelled.
  final List<BigInt> epubSourceCancellations = <BigInt>[];

  @override
  Future<EpubBook> epubBook({
    required FlutterDocumentHandle document,
    required BigInt cancellationId,
  }) async {
    _alive();
    epubSourceCancellations.add(cancellationId);
    throw const FlutterBridgeError(
      kind: FlutterBridgeErrorKind.limitExceeded,
      message: 'the controlled bridge serves no EPUB archive',
    );
  }

  @override
  BigInt createCancellation() {
    _alive();
    if (failCancellationCreation) {
      throw const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.invalidRequest,
        message: 'too many cancellation tokens',
      );
    }
    final id = _nextId;
    _nextId += BigInt.one;
    createdCancellations.add(id);
    return id;
  }

  @override
  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  }) async {
    openCalls += 1;
    openRequests.add(request);
    if (openFailure case final failure?) throw failure;
    return FlutterDocumentSummary(
      handle: FlutterDocumentHandle(registry: BigInt.one, id: cancellationId),
      bookId: bookId,
      format: format,
      logicalUnitCount: BigInt.from(logicalUnitCount),
    );
  }

  @override
  Future<FlutterDocumentSummary> openLibraryBook({
    required int bookId,
    required BigInt cancellationId,
  }) async {
    openCalls += 1;
    openedLibraryBookIds.add(bookId);
    if (openFailure case final failure?) throw failure;
    return FlutterDocumentSummary(
      handle: FlutterDocumentHandle(registry: BigInt.one, id: cancellationId),
      bookId: bookId,
      format: format,
      logicalUnitCount: BigInt.from(logicalUnitCount),
    );
  }

  @override
  Future<FlutterReadingState?> loadReadingState({
    required int bookId,
    required BigInt cancellationId,
  }) async {
    loadReadingStateCalls += 1;
    if (loadReadingStateFailure case final failure?) throw failure;
    return initialReadingState;
  }

  @override
  Future<List<FlutterBookmark>> listBookmarks({
    required int bookId,
    required BigInt cancellationId,
  }) async {
    if (bookmarkListCompleters.isNotEmpty) {
      return bookmarkListCompleters.removeFirst().future;
    }
    return const [];
  }

  @override
  Future<List<FlutterSearchMatch>> searchDocument({
    required FlutterDocumentHandle document,
    required String query,
    required BigInt cancellationId,
  }) async {
    if (searchCompleters.isNotEmpty) {
      return searchCompleters.removeFirst().future;
    }
    return const [];
  }

  @override
  Future<FlutterBookmark?> toggleBookmark({
    required int bookId,
    required BigInt unit,
    BigInt? offset,
    String? title,
  }) async {
    toggledBookmarkOffsets.add(offset);
    if (bookmarkToggleCompleters.isNotEmpty) {
      return bookmarkToggleCompleters.removeFirst().future;
    }
    return null;
  }

  @override
  Future<void> deleteBookmark({required int id}) async {
    deletedBookmarkIds.add(id);
  }

  @override
  Future<void> saveReadingState({
    required int bookId,
    required FlutterReadingState value,
    required BigInt unitCount,
  }) async {
    savedReadingStates.add(value);
    savedReadingStateUnitCounts.add(unitCount);
    if (readingStateCompleters.isNotEmpty) {
      await readingStateCompleters.removeFirst().future;
    }
    if (saveReadingStateFailure case final error?) throw error;
  }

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
    selectionCalls += 1;
    selectionUnits.add(unit.toInt());
    selectionLayouts.add(
      ReaderLayout(
        scale: scale,
        width: width,
        fontSize: fontSize,
        lineSpacing: lineSpacing,
      ),
    );
    if (selectionFailure) throw StateError('selection failed');
    if (holdSelectionSurfaces) {
      // Hold every layout in flight, so a test can observe what a transition
      // does to the relayouts the reader has already started.
      final held = Completer<FlutterSelectionSurface>();
      heldSelectionSurfaces.add(held);
      return held.future;
    }
    if (selectionCompleters.isNotEmpty) {
      return selectionCompleters.removeFirst().future;
    }
    return FlutterSelectionSurface(
      width: 100,
      height: 100,
      text: 'Selectable fixture text',
      copyEligible: copyEligible,
      endpoints: [
        FlutterSelectionEndpoint(
          offset: BigInt.one,
          rangeStart: BigInt.one,
          rangeEnd: BigInt.from(2),
          rect: const FlutterSelectionRect(
            left: 10,
            top: 10,
            right: 30,
            bottom: 30,
          ),
        ),
        FlutterSelectionEndpoint(
          offset: BigInt.from(8),
          rangeStart: BigInt.from(8),
          rangeEnd: BigInt.from(9),
          rect: const FlutterSelectionRect(
            left: 60,
            top: 60,
            right: 80,
            bottom: 80,
          ),
        ),
      ],
      graphemeBoundaries: Uint32List.fromList([1, 2, 3, 4, 5, 8]),
      wordBoundaries: Uint32List.fromList([1, 4, 8]),
      visualLines:
          selectionVisualLines ??
          [
            FlutterSelectionVisualLine(
              carets: [
                FlutterSelectionCaret(
                  offset: BigInt.one,
                  x: 20,
                  alongLine: 20,
                  vertical: false,
                  top: 10,
                  bottom: 30,
                ),
                FlutterSelectionCaret(
                  offset: BigInt.from(2),
                  x: 30,
                  alongLine: 30,
                  vertical: false,
                  top: 10,
                  bottom: 30,
                ),
                FlutterSelectionCaret(
                  offset: BigInt.from(3),
                  x: 40,
                  alongLine: 40,
                  vertical: false,
                  top: 10,
                  bottom: 30,
                ),
                FlutterSelectionCaret(
                  offset: BigInt.from(4),
                  x: 50,
                  alongLine: 50,
                  vertical: false,
                  top: 10,
                  bottom: 30,
                ),
              ],
            ),
            FlutterSelectionVisualLine(
              carets: [
                FlutterSelectionCaret(
                  offset: BigInt.from(4),
                  x: 20,
                  alongLine: 20,
                  vertical: false,
                  top: 60,
                  bottom: 80,
                ),
                FlutterSelectionCaret(
                  offset: BigInt.from(5),
                  x: 30,
                  alongLine: 30,
                  vertical: false,
                  top: 60,
                  bottom: 80,
                ),
                FlutterSelectionCaret(
                  offset: BigInt.from(8),
                  x: 70,
                  alongLine: 70,
                  vertical: false,
                  top: 60,
                  bottom: 80,
                ),
              ],
            ),
          ],
    );
  }

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  }) {
    listCalls += 1;
    listScales.add(scale);
    if (listFailure) return Future.error(StateError('annotation list failed'));
    if (listCompleters.isNotEmpty) {
      return listCompleters.removeFirst().future;
    }
    if (immediateLists) return Future.value(List.of(storedAnnotations));
    if (_listedDocuments.add(document.id)) {
      if (initialListCompleter case final completer?) {
        return completer.future;
      }
      return Future.value(List.of(storedAnnotations));
    }
    pendingList = Completer<List<FlutterAnnotation>>();
    if (!listCalled.isCompleted) listCalled.complete();
    return pendingList!.future;
  }

  @override
  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentHandle target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  }) async {
    associationListCalls += 1;
    final start = int.tryParse(cursor ?? '') ?? 0;
    final end = (start + limit.toInt()).clamp(0, associationSources.length);
    return FlutterAnnotationAssociationSourcePage(
      sources: associationSources.sublist(start, end),
      nextCursor: end < associationSources.length ? '$end' : null,
      previousCursor: start > limit.toInt() ? '${start - limit.toInt()}' : null,
    );
  }

  @override
  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentHandle target,
    required BigInt cancellationId,
  }) async {
    associationCalls += 1;
    if (associationFailure case final failure?) throw failure;
    if (associationCompleters.isNotEmpty) {
      return associationCompleters.removeFirst().future;
    }
    associatedSourceIds.add(sourceVersionId);
    storedAnnotations
      ..clear()
      ..addAll(associatedAnnotations);
    return FlutterAnnotationAssociationOutcome.associated;
  }

  @override
  Future<FlutterAnnotation> createAnnotation({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required BigInt start,
    required BigInt end,
    required double displayScale,
    required FlutterHighlightColor color,
    String? body,
    required BigInt cancellationId,
  }) async {
    createCalls += 1;
    createdRanges.add((start, end));
    createdScales.add(displayScale);
    final created =
        await (createCompleter?.future ??
            Future.value(
              FlutterAnnotation(
                id: 'created-$createCalls',
                unit: unit,
                resolution: FlutterAnnotationResolution.exact,
                textRange: FlutterAnnotationTextRange(start: start, end: end),
                color: color,
                body: body,
              ),
            ));
    storedAnnotations.removeWhere((item) => item.id == created.id);
    storedAnnotations.add(created);
    return created;
  }

  @override
  Future<bool> updateAnnotation({
    required FlutterDocumentHandle document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  }) async {
    updateCalls += 1;
    final changed = await (updateCompleter?.future ?? Future.value(true));
    if (changed) {
      final index = storedAnnotations.indexWhere((item) => item.id == id);
      if (index >= 0) {
        final current = storedAnnotations[index];
        storedAnnotations[index] = FlutterAnnotation(
          id: current.id,
          unit: current.unit,
          resolution: current.resolution,
          textRange: current.textRange,
          quote: current.quote,
          rectangles: current.rectangles,
          color: color,
          body: body,
        );
      }
    }
    return changed;
  }

  @override
  Future<bool> deleteAnnotation({
    required FlutterDocumentHandle document,
    required String id,
  }) async {
    deleteCalls += 1;
    final changed = await (deleteCompleter?.future ?? Future.value(true));
    if (changed) {
      storedAnnotations.removeWhere((item) => item.id == id);
      placeNotes.removeWhere((item) => item.id == id);
    }
    return changed;
  }

  @override
  Future<FlutterRenderedBuffer> renderPage({
    required FlutterDocumentHandle document,
    required BigInt page,
    required double scale,
    required BigInt cancellationId,
  }) async {
    renderCalls += 1;
    renderUnits.add(page.toInt());
    renderScales.add(scale);
    if (renderFailure) throw StateError('render failed');
    if (renderCompleters.isNotEmpty) {
      return renderCompleters.removeFirst().future;
    }
    return FlutterRenderedBuffer(
      handle: FlutterBufferHandle(registry: BigInt.one, id: cancellationId),
      width: 1,
      height: 1,
      byteLen: BigInt.from(4),
    );
  }

  @override
  Uint8List takeBuffer({required FlutterBufferHandle handle}) {
    takenBuffers.add(handle);
    return Uint8List.fromList([255, 255, 255, 255]);
  }

  @override
  bool releaseBuffer({required FlutterBufferHandle handle}) {
    releasedBuffers.add(handle);
    return true;
  }

  @override
  bool releaseDocument({required FlutterDocumentHandle handle}) {
    releasedDocuments.add(handle);
    return true;
  }

  @override
  bool releaseCancellation({required BigInt id}) {
    _alive();
    releasedCancellations.add(id);
    finishedOperations += 1;
    events.add('release $id');
    return true;
  }

  @override
  bool cancel({required BigInt id}) {
    _alive();
    cancelled.add(id);
    events.add('cancel $id');
    return true;
  }

  @override
  void dispose() {
    disposeCount += 1;
    events.add('dispose');
    disposed.complete();
  }
}

class _FakeBridge with BridgePdfEngine, BridgeRecords implements FlutterBridge {
  _FakeBridge({Uint8List? pixels})
    : pixels = pixels ?? Uint8List.fromList(List.filled(8, 255));

  final openCompleter = Completer<FlutterDocumentSummary>();
  final renderCompleter = Completer<FlutterRenderedBuffer>();
  final renderStarted = Completer<void>();
  final operationFinished = Completer<void>();
  final disposed = Completer<void>();
  final Uint8List pixels;
  final openRequests = <FlutterOpenRequest>[];
  final releasedDocuments = <FlutterDocumentHandle>[];
  final releasedBuffers = <FlutterBufferHandle>[];
  final releasedCancellations = <BigInt>[];
  final events = <String>[];
  var disposeCount = 0;
  var failCancellationCreation = false;
  var failBufferTransfer = false;
  var listCalls = 0;
  var renderCalls = 0;
  var updateCalls = 0;
  var deleteCalls = 0;
  var _nextCancellation = BigInt.one;
  final selectionLayouts = <ReaderLayout>[];
  Completer<FlutterSelectionSurface>? selectionCompleter;
  FlutterBookFormat? completedFormat;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void completeOpen(FlutterBookFormat format) {
    completedFormat = format;
    openCompleter.complete(
      FlutterDocumentSummary(
        handle: _documentHandle,
        format: format,
        logicalUnitCount: BigInt.one,
      ),
    );
  }

  /// Answer the page render once the reader has asked for it.
  Future<void> completeRender() async {
    await renderStarted.future;
    renderCompleter.complete(
      FlutterRenderedBuffer(
        handle: _bufferHandle,
        width: 1,
        height: 1,
        byteLen: BigInt.from(4),
      ),
    );
  }

  void _ensureAlive() {
    if (isDisposed) throw StateError('bridge used after disposal');
  }

  @override
  bool get isDisposed => disposeCount != 0;

  @override
  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentHandle target,
    required BigInt cancellationId,
  }) async => FlutterAnnotationAssociationOutcome.associated;

  @override
  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentHandle target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  }) async => const FlutterAnnotationAssociationSourcePage(sources: []);

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  }) async {
    listCalls += 1;
    return const [];
  }

  @override
  Future<FlutterAnnotation> createAnnotation({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required BigInt start,
    required BigInt end,
    required double displayScale,
    required FlutterHighlightColor color,
    String? body,
    required BigInt cancellationId,
  }) async => FlutterAnnotation(
    id: 'annotation',
    unit: unit,
    resolution: FlutterAnnotationResolution.exact,
    textRange: FlutterAnnotationTextRange(start: start, end: end),
    color: color,
    body: body,
  );
  @override
  Future<bool> updateAnnotation({
    required FlutterDocumentHandle document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  }) async {
    updateCalls += 1;
    return true;
  }

  @override
  Future<bool> deleteAnnotation({
    required FlutterDocumentHandle document,
    required String id,
  }) async {
    deleteCalls += 1;
    return true;
  }

  @override
  void dispose() {
    disposeCount += 1;
    events.add('dispose');
    disposed.complete();
  }

  @override
  bool cancel({required BigInt id}) {
    _ensureAlive();
    events.add('cancel');
    return true;
  }

  @override
  BigInt createCancellation() {
    _ensureAlive();
    if (failCancellationCreation) {
      throw const FlutterBridgeError(
        kind: FlutterBridgeErrorKind.invalidRequest,
        message: 'too many cancellation tokens',
      );
    }
    final id = _nextCancellation;
    _nextCancellation += BigInt.one;
    return id;
  }

  @override
  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  }) {
    _ensureAlive();
    openRequests.add(request);
    return openCompleter.future;
  }

  @override
  bool releaseBuffer({required FlutterBufferHandle handle}) {
    _ensureAlive();
    releasedBuffers.add(handle);
    events.add('buffer');
    return true;
  }

  @override
  bool releaseCancellation({required BigInt id}) {
    _ensureAlive();
    releasedCancellations.add(id);
    events.add('cancellation');
    if (!operationFinished.isCompleted) operationFinished.complete();
    return true;
  }

  @override
  bool releaseDocument({required FlutterDocumentHandle handle}) {
    _ensureAlive();
    releasedDocuments.add(handle);
    events.add('document');
    return true;
  }

  @override
  Future<FlutterRenderedBuffer> renderPage({
    required FlutterDocumentHandle document,
    required BigInt page,
    required double scale,
    required BigInt cancellationId,
  }) {
    _ensureAlive();
    renderCalls += 1;
    renderStarted.complete();
    return renderCompleter.future;
  }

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
    selectionLayouts.add(
      ReaderLayout(
        scale: scale,
        width: width,
        fontSize: fontSize,
        lineSpacing: lineSpacing,
      ),
    );
    if (selectionCompleter case final pending?) return pending.future;
    return FlutterSelectionSurface(
      width: 100,
      height: 100,
      text: 'Selectable fixture text',
      copyEligible: true,
      endpoints: [],
      graphemeBoundaries: Uint32List(0),
      wordBoundaries: Uint32List(0),
      visualLines: const [],
    );
  }

  @override
  Uint8List takeBuffer({required FlutterBufferHandle handle}) {
    _ensureAlive();
    if (failBufferTransfer) throw StateError('transfer failed');
    return Uint8List.fromList(pixels);
  }
}

final class _SequentialBridge
    with BridgePdfEngine, BridgeRecords
    implements FlutterBridge {
  _SequentialBridge(this.openResults);

  final Queue<Object> openResults;
  final releasedDocuments = <FlutterDocumentHandle>[];
  final releasedBuffers = <FlutterBufferHandle>[];
  final releasedCancellations = <BigInt>[];
  var _nextCancellation = BigInt.one;
  var _nextBuffer = BigInt.one;
  var disposeCount = 0;
  FlutterBookFormat? currentFormat;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  Future<void> waitForFinishedOperations(int count) async {
    while (releasedCancellations.length < count) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(Duration.zero);
  }

  void _ensureAlive() {
    if (isDisposed) throw StateError('bridge used after disposal');
  }

  @override
  bool get isDisposed => disposeCount != 0;

  @override
  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentHandle target,
    required BigInt cancellationId,
  }) async => FlutterAnnotationAssociationOutcome.associated;

  @override
  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentHandle target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  }) async => const FlutterAnnotationAssociationSourcePage(sources: []);

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  }) async => const [];
  @override
  Future<FlutterAnnotation> createAnnotation({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required BigInt start,
    required BigInt end,
    required double displayScale,
    required FlutterHighlightColor color,
    String? body,
    required BigInt cancellationId,
  }) async => FlutterAnnotation(
    id: 'annotation',
    unit: unit,
    resolution: FlutterAnnotationResolution.exact,
    textRange: FlutterAnnotationTextRange(start: start, end: end),
    color: color,
    body: body,
  );
  @override
  Future<bool> updateAnnotation({
    required FlutterDocumentHandle document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  }) async => true;
  @override
  Future<bool> deleteAnnotation({
    required FlutterDocumentHandle document,
    required String id,
  }) async => true;

  @override
  void dispose() => disposeCount += 1;

  @override
  bool cancel({required BigInt id}) {
    _ensureAlive();
    return true;
  }

  @override
  BigInt createCancellation() {
    _ensureAlive();
    final id = _nextCancellation;
    _nextCancellation += BigInt.one;
    return id;
  }

  @override
  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  }) async {
    _ensureAlive();
    final result = openResults.removeFirst();
    if (result case FlutterDocumentSummary summary) {
      currentFormat = summary.format;
      return summary;
    }
    throw result;
  }

  @override
  bool releaseBuffer({required FlutterBufferHandle handle}) {
    _ensureAlive();
    releasedBuffers.add(handle);
    return true;
  }

  @override
  bool releaseCancellation({required BigInt id}) {
    _ensureAlive();
    releasedCancellations.add(id);
    return true;
  }

  @override
  bool releaseDocument({required FlutterDocumentHandle handle}) {
    _ensureAlive();
    releasedDocuments.add(handle);
    return true;
  }

  @override
  Future<FlutterRenderedBuffer> renderPage({
    required FlutterDocumentHandle document,
    required BigInt page,
    required double scale,
    required BigInt cancellationId,
  }) async {
    _ensureAlive();
    final id = _nextBuffer;
    _nextBuffer += BigInt.one;
    return FlutterRenderedBuffer(
      handle: FlutterBufferHandle(registry: BigInt.one, id: id),
      width: 1,
      height: 1,
      byteLen: BigInt.from(4),
    );
  }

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
    return FlutterSelectionSurface(
      width: 100,
      height: 100,
      text: 'Selectable fixture text',
      copyEligible: true,
      endpoints: [],
      graphemeBoundaries: Uint32List(0),
      wordBoundaries: Uint32List(0),
      visualLines: const [],
    );
  }

  @override
  Uint8List takeBuffer({required FlutterBufferHandle handle}) {
    _ensureAlive();
    return Uint8List.fromList([255, 255, 255, 255]);
  }
}

/// The document box between the reader's edge columns.
final _documentArea = find.byKey(const ValueKey('reader-document-semantics'));

ReaderController _epubController(
  FlutterBridge bridge, {
  bool renderPdfAhead = true,
}) {
  return ReaderController(
    bridge: bridge,
    decoder: (pixels, {required width, required height}) => _testImage(),
    renderPdfAhead: renderPdfAhead,
  );
}

Future<void> _expectFailedOperation(
  ReaderController controller,
  _FakeBridge bridge,
  String message,
) async {
  await bridge.operationFinished.future;
  await Future<void>.delayed(Duration.zero);
  expect(controller.model.busy, isFalse);
  expect(controller.model.document, isNull);
  expect(controller.model.pageImage, isNull);
  expect(controller.model.error, contains(message));
  controller.dispose();
  await bridge.disposed.future;
  expect(bridge.disposeCount, 1);
}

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

Future<ui.Image> _colorTestImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 1, 1),
    ui.Paint()..color = const ui.Color(0xffff0000),
  );
  canvas.drawRect(
    const ui.Rect.fromLTWH(1, 0, 1, 1),
    ui.Paint()..color = const ui.Color(0xff0000ff),
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(2, 1);
  } finally {
    picture.dispose();
  }
}
