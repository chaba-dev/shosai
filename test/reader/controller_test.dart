import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/core/user_data_save.dart';
import 'package:shosai_flutter/notices/notice.dart';
import 'package:shosai_flutter/reader/cbz/engine.dart';
import 'package:shosai_flutter/reader/controller.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';
import 'package:shosai_flutter/reader/pdf/pdfrx_engine.dart';

import '../support/bridge_pdf_engine.dart';
import '../support/bridge_records.dart';
import '../support/production_shell_harness.dart';
import '../support/reference_documents.dart';

class _ReferenceBridge extends HarnessBridge {
  _ReferenceBridge() : super(pageWidth: 612, pageHeight: 792);

  Completer<List<PdfPageLink>>? pending;

  @override
  Future<List<PdfPageLink>> pdfEngineLinks(int page) async {
    final gate = pending;
    pending = null;
    return gate == null ? _links : gate.future;
  }

  static const _links = [
    PdfPageLink(rects: [PdfLinkRect(80, 500, 200, 650)], page: 1),
  ];
}

class _PaperFitBridge extends HarnessBridge {
  final positions = <int, FlutterReadingState>{};

  @override
  Future<FlutterReadingState?> loadReadingState({
    required int bookId,
    required BigInt cancellationId,
  }) async => positions[bookId];

  @override
  Future<void> saveReadingState({
    required int bookId,
    required FlutterReadingState value,
    required BigInt unitCount,
  }) async => positions[bookId] = value;
}

class _PdfExportBridge extends HarnessBridge {
  final source = FlutterAnnotationAssociationSource(
    versionId: 'earlier',
    format: FlutterBookFormat.pdf,
    localPath: '/earlier.pdf',
    fingerprintAlgorithm: 'fixture',
    fingerprintVersion: 1,
    fingerprint: Uint8List(0),
    liveAnnotations: BigInt.one,
  );

  @override
  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentHandle target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  }) async => FlutterAnnotationAssociationSourcePage(sources: [source]);

  @override
  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentHandle target,
    required BigInt cancellationId,
  }) async {
    placeNotes.add(
      const FlutterNote(
        id: 'associated',
        kind: FlutterNoteKind.book,
        resolution: FlutterAnnotationResolution.exact,
        body: 'Associated note',
        modifiedAt: '2026-01-01T00:00:00Z',
      ),
    );
    return FlutterAnnotationAssociationOutcome.associated;
  }

  FlutterDocumentSummary _withContent(FlutterDocumentSummary opened) =>
      FlutterDocumentSummary(
        handle: opened.handle,
        format: opened.format,
        logicalUnitCount: opened.logicalUnitCount,
        bookId: opened.bookId,
        contentPath: 'fixtures/sample.pdf',
      );

  @override
  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  }) async => _withContent(
    await super.openDocument(request: request, cancellationId: cancellationId),
  );

  @override
  Future<FlutterDocumentSummary> openLibraryBook({
    required int bookId,
    required BigInt cancellationId,
  }) async => _withContent(
    await super.openLibraryBook(bookId: bookId, cancellationId: cancellationId),
  );

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  }) async => [
    FlutterAnnotation(
      id: 'area',
      unit: BigInt.zero,
      resolution: FlutterAnnotationResolution.exact,
      color: FlutterHighlightColor.yellow,
      rectangles: [
        FlutterSelectionRect(
          left: 100 * scale,
          top: 80 * scale,
          right: 140 * scale,
          bottom: 100 * scale,
        ),
      ],
    ),
  ];

  static Future<ui.Image> decode(
    Uint8List pixels, {
    required int width,
    required int height,
  }) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    final image = await picture.toImage(1, 1);
    picture.dispose();
    return image;
  }
}

class _ReaderBridge
    with BridgePdfEngine, BridgeRecords
    implements FlutterBridge {
  var disposeCount = 0;

  @override
  bool get isDisposed => disposeCount != 0;

  @override
  void dispose() => disposeCount += 1;

  @override
  BigInt createCancellation() => BigInt.one;

  @override
  bool cancel({required BigInt id}) => true;

  @override
  bool releaseCancellation({required BigInt id}) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ui.Image> _unusedDecoder(
  Uint8List pixels, {
  required int width,
  required int height,
}) => throw UnimplementedError();

Future<ui.Image> _decodeRgba(
  Uint8List pixels, {
  required int width,
  required int height,
}) {
  final result = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    result.complete,
  );
  return result.future;
}

ReaderController _controller({FlutterBridge? bridge}) => ReaderController(
  bridge: bridge ?? _ReaderBridge(),
  decoder: _unusedDecoder,
);

class _ComicBridge extends _PaperFitBridge {
  _ComicBridge(String path, [this.format = FlutterBookFormat.cbz])
    : _path = path,
      super();

  final String _path;
  final FlutterBookFormat format;

  @override
  List<FlutterLibraryBook> get books => [
    FlutterLibraryBook(
      bookId: 7001,
      title: 'Sample Manga',
      format: format,
      pathKey: _path,
      managed: false,
      progress: 0,
      dateAdded: '2026-11-28T00:00:00Z',
    ),
  ];

  @override
  int get unitCount => 10;
}

/// Minimal stored RAR4, with valid archive and file checksums. Damage belongs
/// to the image payload, not the container, just as in the ZIP test archive.
Uint8List _storedRar(Map<String, List<int>> files) {
  final result = BytesBuilder()..add([0x52, 0x61, 0x72, 0x21, 0x1a, 7, 0]);
  List<int> le(int value, int count) =>
      List.generate(count, (i) => (value >> (i * 8)) & 255);
  void header(int type, int flags, List<int> body) {
    final bytes = [type, ...le(flags, 2), ...le(body.length + 7, 2), ...body];
    result.add([...le(getCrc32(bytes), 2), ...bytes]);
  }

  header(0x73, 0, List.filled(6, 0));
  for (final entry in files.entries) {
    final name = entry.key.codeUnits;
    final data = entry.value;
    header(0x74, 0x8000, [
      ...le(data.length, 4),
      ...le(data.length, 4),
      3,
      ...le(getCrc32(data), 4),
      ...le(0, 4),
      20,
      0x30,
      ...le(name.length, 2),
      ...le(0x20, 4),
      ...name,
    ]);
    result.add(data);
  }
  header(0x7b, 0, []);
  return result.takeBytes();
}

String _damagedComic(
  Directory directory,
  FlutterBookFormat format,
  int damaged, {
  bool oversized = false,
}) {
  final source = ZipDecoder().decodeBytes(
    File('fixtures/cbz/sample-manga.cbz').readAsBytesSync(),
  );
  final image = source.findFile('page2.png')!.content;
  // Keep the header intact so the regular failure is in the image codec.
  final truncated = Uint8List.fromList(image.sublist(0, 33));
  if (oversized) {
    // At zoom 1 the engine's rounded bitmap would exceed its pixel budget.
    ByteData.sublistView(truncated)
      ..setUint32(16, 6000)
      ..setUint32(20, 8000);
  }
  final files = <String, List<int>>{
    for (var page = 0; page < 5; page++)
      '${page + 1}.png': page == damaged ? truncated : image,
  };
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  final path = '${directory.path}/damaged.${format.name}';
  File(path).writeAsBytesSync(
    format == FlutterBookFormat.cbz
        ? ZipEncoder().encode(archive)
        : _storedRar(files),
  );
  return path;
}

Uint8List _tallComicPage({required bool damaged}) {
  // A 2500 × 15900, 1-bit black PNG: the source is below 40 MP, but pairing
  // it with a 300 × 450 page puts the composed raster over the limit.
  final header = ByteData(13)
    ..setUint32(0, 2500)
    ..setUint32(4, 15900)
    ..setUint8(8, 1);
  final png = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final payload = [...type.codeUnits, ...data];
    png
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(payload)
      ..add(
        (ByteData(4)..setUint32(0, getCrc32(payload))).buffer.asUint8List(),
      );
  }

  chunk('IHDR', header.buffer.asUint8List());
  if (!damaged) {
    chunk('IDAT', zlib.encode(Uint8List(314 * 15900)));
    chunk('IEND', []);
  }
  return png.takeBytes();
}

void main() {
  setUpAll(loadHarnessFonts);

  testWidgets('the reader clears a book’s New mark once its first page '
      'shows, opened from the library or by path, and not when it fails to '
      'open', (tester) async {
    final directory = Directory.systemTemp.createTempSync('reader-opened-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final broken = File('${directory.path}/broken.cbz')
      ..writeAsBytesSync([1, 2, 3, 4]);
    Future<ui.Image> failing(
      Uint8List pixels, {
      required int width,
      required int height,
    }) => Future.error(StateError('decode failed'));
    for (final (path, decoder, opens) in [
      (broken.path, _decodeRgba, false),
      // The file opens, but its first page fails to show.
      ('fixtures/cbz/sample-manga.cbz', failing, false),
      ('fixtures/cbz/sample-manga.cbz', _decodeRgba, true),
      // Opened by path, as the file picker does.
      ('fixtures/cbz/sample-manga.cbz', _decodeRgba, null),
    ]) {
      final bridge = _ComicBridge(path);
      final controller = ReaderController(
        bridge: bridge,
        renderPdfAhead: false,
        decoder: decoder,
      );
      addTearDown(() => tester.runAsync(() async => controller.dispose()));
      await tester.runAsync(() async {
        controller.dispatch(
          const ReaderViewportChanged(
            ReaderLayout(width: 600),
            height: 800,
            devicePixelRatio: 1,
          ),
        );
        controller.dispatch(
          ReaderOpenRequested(path, bookId: opens == null ? null : 7001),
        );
        for (
          var i = 0;
          i < 500 &&
              (controller.model.busy ||
                  controller.model.relayoutBusy ||
                  controller.model.contentState == ReaderContentState.loading);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      expect(
        controller.model.contentState == ReaderContentState.ready,
        opens ?? true,
      );
      expect(
        (bridge.records as BridgeForwardingRecords).markedOpened,
        hasLength(opens ?? true ? 1 : 0),
      );
    }
  });

  testWidgets('PDF export retains its source only until staging finishes', (
    tester,
  ) async {
    final notices = <NoticeRequest>[];
    final pickers = <Completer<PdfAnnotationExportOutcome>>[];
    final writers = <Future<void> Function(String)>[];
    final stillCurrent = <bool Function()>[];
    final directory = Directory.systemTemp.createTempSync('pdf-export-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final target = '${directory.path}/stage.pdf';
    final controller = ReaderController(
      bridge: _PdfExportBridge(),
      decoder: _PdfExportBridge.decode,
      noticeReporter: notices.add,
      pdfAnnotationSavePicker: (write, current) {
        writers.add(write);
        stillCurrent.add(current);
        final picker = Completer<PdfAnnotationExportOutcome>();
        pickers.add(picker);
        return picker.future;
      },
    );
    addTearDown(controller.dispose);
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (!controller.model.busy && controller.model.annotationsReady) break;
      }
      expect(
        controller.model.annotationsReady,
        isTrue,
        reason: controller.model.error,
      );
    }

    controller.dispatch(const ReaderOpenRequested('/first.pdf'));
    await settle();
    controller.dispatch(const ReaderPdfAnnotationExportRequested());
    expect(pickers, hasLength(1));
    controller.dispatch(const ReaderSuspended());
    expect(controller.model.document, isNotNull);
    controller.dispatch(const ReaderResumed());
    await tester.runAsync(() => writers.first(target));
    await settle();
    expect(File(target).existsSync(), isTrue);
    expect(stillCurrent.first(), isTrue);
    pickers.first.completeError(const FileSystemException('write error'));
    await tester.pump();
    expect(notices.single.kind, NoticeKind.failure);

    controller.dispatch(const ReaderPdfAnnotationExportRequested());
    expect(pickers, hasLength(2));
    controller.dispatch(const ReaderOpenRequested('/second.pdf'));
    await settle();
    expect(stillCurrent.last(), isFalse);
    pickers.last.complete(PdfAnnotationExportOutcome.saved);
    await tester.pump();
    expect(notices, hasLength(1));
  });

  testWidgets(
    'shared PDF waits for notes and keeps Columns marks in page points',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('pdf-export-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final target = File('${directory.path}/stage.pdf');
      final bridge = _PdfExportBridge();
      bridge.placeNotes.add(
        FlutterNote(
          id: 'fixture-note',
          kind: FlutterNoteKind.page,
          unit: BigInt.zero,
          resolution: FlutterAnnotationResolution.exact,
          body: 'Complete note list',
          modifiedAt: '2026-01-01T00:00:00Z',
        ),
      );
      Future<void> Function(String)? stage;
      final finished = Completer<PdfAnnotationExportOutcome>();
      final notices = <NoticeRequest>[];
      final controller = ReaderController(
        bridge: bridge,
        pdfEngine: PdfrxPdfEngine(),
        decoder: _PdfExportBridge.decode,
        renderPdfAhead: false,
        noticeReporter: notices.add,
        annotationAssociationPicker: (page) async =>
            AnnotationAssociationSelected(page.sources.single),
        pdfAnnotationSavePicker: (write, _) {
          stage = write;
          return finished.future;
        },
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() async {
        Future<void> waitFor(bool Function() ready) async {
          for (var i = 0; i < 200 && !ready(); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(
            ready(),
            isTrue,
            reason:
                'busy=${controller.model.busy} '
                'annotations=${controller.model.annotationsReady} '
                'error=${controller.model.error ?? controller.model.relayoutError}',
          );
        }

        final failedLoad = Completer<void>();
        bridge.noteListGates.add(failedLoad);
        controller.dispatch(
          const ReaderViewportChanged(
            ReaderLayout(width: 480),
            height: 640,
            devicePixelRatio: 1,
          ),
        );
        controller.dispatch(
          const ReaderOpenRequested('/fixture.pdf', bookId: 1),
        );
        await waitFor(() => bridge.noteListGates.isEmpty);
        failedLoad.completeError(const FileSystemException('Note read failed'));
        await waitFor(
          () =>
              controller.model.annotationsReady &&
              !controller.model.busy &&
              !controller.model.notesBusy,
        );
        controller.dispatch(const ReaderPdfAnnotationExportRequested());
        expect(stage, isNull);
        controller.dispatch(const ReaderNotesReloadRequested());
        await waitFor(() => controller.model.notes.length == 1);

        controller.dispatch(const ReaderTypographyChanged(zoom: 2));
        await waitFor(
          () =>
              controller.model.layout.scale == 2 &&
              !controller.model.relayoutBusy,
        );
        controller.dispatch(
          const ReaderTypographyChanged(rasterFit: ReaderRasterFit.columns),
        );
        await waitFor(
          () =>
              controller.model.pdfColumns != null &&
              !controller.model.relayoutBusy,
        );
        expect(controller.model.layout.scale, 2);
        final refreshedNotes = Completer<void>();
        bridge.noteListGates.add(refreshedNotes);
        controller.dispatch(const ReaderAnnotationAssociationRequested());
        await waitFor(() => controller.model.annotationOperations.isEmpty);
        controller.dispatch(const ReaderPdfAnnotationExportRequested());
        expect(stage, isNull);
        refreshedNotes.complete();
        await waitFor(() => controller.model.notes.length == 2);
        controller.dispatch(const ReaderPdfAnnotationExportRequested());
        expect(stage, isNotNull);
        await stage!(target.path);
        final pdf = String.fromCharCodes(target.readAsBytesSync());
        expect(pdf, contains('/Subtype/Text'));
        expect(pdf, contains('Complete note list'));
        expect(pdf, contains('Associated note'));
        expect(
          pdf,
          contains(
            RegExp(r'/QuadPoints\[\s*100 712 140 712 100 692 140 692\s*\]'),
          ),
        );
      });
      final noticesBeforeShare = notices.length;
      finished.complete(PdfAnnotationExportOutcome.shareOpened);
      await tester.pump();
      expect(controller.model.exportState, isNot(ReaderExportState.busy));
      expect(notices, hasLength(noticesBeforeShare));
    },
  );

  for (final damaged in [false, true]) {
    for (final (manual, reopen) in [
      (false, false),
      (false, true),
      (true, false),
    ]) {
      testWidgets('${manual ? 'Manual zoom' : 'Fit Width'} admits a '
          '${damaged ? 'damaged' : 'healthy'} tall '
          'comic spread on ${manual
              ? 'turn and reopen after panning'
              : reopen
              ? 'reopen'
              : 'turn'}', (tester) async {
        final directory = Directory.systemTemp.createTempSync('tall-spread-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final path = '${directory.path}/tall.cbz';
        final normal = ZipDecoder()
            .decodeBytes(
              File('fixtures/cbz/sample-manga.cbz').readAsBytesSync(),
            )
            .findFile('page2.png')!
            .content;
        final archive = Archive()
          ..addFile(ArchiveFile('1.png', normal.length, normal))
          ..addFile(
            ArchiveFile.bytes('2.png', _tallComicPage(damaged: damaged)),
          )
          ..addFile(ArchiveFile('3.png', normal.length, normal));
        File(path).writeAsBytesSync(ZipEncoder().encode(archive));
        final bridge = _ComicBridge(path)
          ..positions[7001] = FlutterReadingState(
            unit: BigInt.from(reopen ? 2 : 0),
            zoom: 1,
            twoPages: true,
            rightToLeft: false,
            pdfFit: FlutterPdfFit.fitWidth,
          );
        final controller = ReaderController(
          bridge: bridge,
          renderPdfAhead: manual && !reopen,
          decoder: _decodeRgba,
        );
        addTearDown(() => tester.runAsync(() async => controller.dispose()));

        await tester.runAsync(() async {
          Future<void> ready() async {
            for (var i = 0; i < 500; i++) {
              if (!controller.model.busy && !controller.model.relayoutBusy) {
                return;
              }
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            fail('Reader did not settle');
          }

          controller.dispatch(
            const ReaderViewportChanged(
              ReaderLayout(width: 1400, spread: true),
              height: 750,
              devicePixelRatio: 2,
            ),
          );
          controller.dispatch(ReaderOpenRequested(path, bookId: 7001));
          await ready();
          if (!reopen) {
            expect(controller.model.error, isNull);
            expect(controller.model.unit, 0);
            if (manual) {
              controller.dispatch(
                const ReaderTypographyChanged(
                  rasterFit: ReaderRasterFit.manual,
                  zoom: 1.25,
                ),
              );
              await ready();
            }
            controller.dispatch(const ReaderPageStepRequested(1));
            await ready();
          }
          Future<void> expectSpread() async {
            expect(controller.model.error, isNull);
            expect(controller.model.relayoutError, isNull);
            expect(controller.model.unit, 1);
            expect(controller.model.pdfSpread?.facingUnit, 2);
            expect(
              controller.model.typography.rasterFit,
              manual ? ReaderRasterFit.manual : ReaderRasterFit.fitWidth,
            );
            if (manual) {
              expect(controller.model.layout.scale, 1.25);
              expect(controller.model.typography.rasterZoom, 1.25);
            }
            final image = controller.model.pageImage!;
            expect(image.width * image.height, lessThanOrEqualTo(40000000));
            expect(image.width, inInclusiveRange(2600, 2799));
            final pixels = (await image.toByteData())!;
            final first = (10 * image.width + 10) * 4;
            final partner = (10 * image.width + image.width - 10) * 4;
            expect(pixels.getUint32(first), damaged ? 0xfdfaf3ff : 0x000000ff);
            expect(pixels.getUint32(partner), 0xf2b14cff);
          }

          await expectSpread();
          if (manual) {
            final model = controller.model;
            controller.dispatch(
              ReaderPdfViewportChanged(
                model.generation,
                model.locationRequestRevision,
                123,
              ),
            );
            expect(bridge.positions[7001]?.pdfY, 123);
            expect(bridge.positions[7001]?.manualZoom, isTrue);
            controller.dispatch(ReaderOpenRequested(path, bookId: 7001));
            await ready();
            expect(controller.model.generation, model.generation + 1);
            expect(controller.model.pdfY, 123);
            await expectSpread();
          }
        });
      });
    }
  }

  for (final manual in [false, true]) {
    testWidgets(
      '${manual ? 'Manual zoom' : 'Fit Width'} admits a tall spread rendered by PDFium',
      (tester) async {
        final directory = Directory.systemTemp.createTempSync(
          'tall-pdf-spread-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final file = File('${directory.path}/tall.pdf')
          ..writeAsBytesSync(columnsAfterFrontMatterPdf(tallFigure: true));
        final zoom = manual ? 4.0 : 2.7;
        final bridge = _ComicBridge(file.path, FlutterBookFormat.pdf)
          ..positions[7001] = FlutterReadingState(
            unit: BigInt.from(3),
            zoom: zoom,
            pdfFit: manual ? null : FlutterPdfFit.fitWidth,
          );
        final controller = ReaderController(
          bridge: bridge,
          pdfEngine: PdfrxPdfEngine(),
          renderPdfAhead: false,
          decoder: _decodeRgba,
        );
        addTearDown(() => tester.runAsync(() async => controller.dispose()));

        await tester.runAsync(() async {
          controller.dispatch(
            const ReaderViewportChanged(
              ReaderLayout(width: 1100, spread: true),
              height: 750,
              devicePixelRatio: 3,
            ),
          );
          controller.dispatch(ReaderOpenRequested(file.path, bookId: 7001));
          if (manual) {
            controller.dispatch(
              const ReaderTypographyChanged(
                rasterFit: ReaderRasterFit.manual,
                zoom: 4,
              ),
            );
          }
          for (var i = 0; i < 500 && controller.model.busy; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(controller.model.busy, isFalse);
          expect(controller.model.error, isNull);
          expect(controller.model.unit, 3);
          expect(controller.model.pdfSpread?.facingUnit, 4);
          expect(
            controller.model.typography.rasterFit,
            manual ? ReaderRasterFit.manual : ReaderRasterFit.fitWidth,
          );
          expect(controller.model.layout.scale, zoom);
          if (manual) {
            expect(controller.model.selectionError, isNull);
            final surface = controller.model.selectionSurface!;
            expect(surface.width, 4896);
            expect(surface.height, 20000);
            expect(surface.text, contains('Body row 00'));
            expect(surface.endpoints, isNotEmpty);
          }
          final image = controller.model.pageImage!;
          expect(image.width * image.height, lessThanOrEqualTo(40000000));
          expect(image.width, inInclusiveRange(3000, 3299));
        });
      },
    );
  }

  for (final format in [FlutterBookFormat.cbz, FlutterBookFormat.cbr]) {
    for (final rtl in [false, true]) {
      for (final damaged in [1, 2]) {
        testWidgets('${format.name} spread keeps its healthy page '
            '(rtl=$rtl, damaged=$damaged)', (tester) async {
          final directory = await tester.runAsync(
            () => Directory.systemTemp.createTemp('comic-spread-'),
          );
          addTearDown(() => directory!.deleteSync(recursive: true));
          final path = _damagedComic(directory!, format, damaged);
          await tester.runAsync(() async {
            final document = await CbzPageDocument.open(path);
            try {
              expect(document.pageCount, 5);
              await expectLater(
                document.render(damaged, 1),
                throwsA(isA<PdfEngineException>()),
              );
              expect((await document.render(3 - damaged, 1)).width, 300);
            } finally {
              await document.dispose();
            }
          });
          final controller = ReaderController(
            bridge: _ComicBridge(path, format),
            renderPdfAhead: false,
            decoder: _decodeRgba,
          );
          addTearDown(() => tester.runAsync(() async => controller.dispose()));
          Future<void> ready() async {
            for (var i = 0; i < 200; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 10)),
              );
              await tester.pump();
              if (!controller.model.busy &&
                  !controller.model.relayoutBusy &&
                  controller.model.pageImage != null) {
                return;
              }
            }
            fail('Comic did not become ready: ${controller.model.error}');
          }

          controller.dispatch(
            const ReaderViewportChanged(
              ReaderLayout(width: 600, spread: true),
              height: 450,
              devicePixelRatio: 1,
            ),
          );
          controller.dispatch(ReaderOpenRequested(path, bookId: 7001));
          await ready();
          controller.dispatch(
            ReaderTypographyChanged(twoPages: true, rightToLeft: rtl),
          );
          await ready();
          controller.dispatch(const ReaderUnitRequested(1));
          await ready();
          expect(controller.model.unit, 1);
          expect(controller.model.relayoutError, isNull);
          expect(controller.model.pdfSpread?.facingUnit, 2);
          final image = controller.model.pageImage!;
          expect(image.width, 600);
          final pixels = await tester.runAsync(() => image.toByteData());
          final healthyLeft = (damaged == 2) != rtl;
          final x = healthyLeft ? 10 : 310;
          expect(
            pixels!.buffer.asUint8List().sublist(
              (10 * 600 + x) * 4,
              (10 * 600 + x) * 4 + 4,
            ),
            [0xf2, 0xb1, 0x4c, 255],
          );
          // A blank slot would preserve the partner but hide the damage.
          final rgba = pixels.buffer.asUint8List();
          final failedLeft = healthyLeft ? 300 : 0;
          final corner = (10 * image.width + failedLeft + 10) * 4;
          expect(rgba.sublist(corner, corner + 4), [
            253,
            250,
            243,
            255,
          ], reason: 'The failed slot is opaque paper, not a copied partner');
          var ink = 0;
          for (var y = 0; y < image.height; y++) {
            for (var x = failedLeft; x < failedLeft + 300; x++) {
              final offset = (y * image.width + x) * 4;
              if (rgba[offset] < 100 && rgba[offset + 3] == 255) ink++;
            }
          }
          expect(ink, greaterThan(100), reason: 'The failed page has a marker');
          if (Platform.environment.containsKey(harnessArtifactDirVariable)) {
            final png = await tester.runAsync(
              () => image.toByteData(format: ui.ImageByteFormat.png),
            );
            writeHarnessArtifact(
              'damaged-spread-${format.name}-${rtl ? 'rtl' : 'ltr'}-$damaged',
              png!.buffer.asUint8List(),
            );
          }
          // The following spread remains reachable after the damaged one.
          controller.dispatch(const ReaderUnitRequested(3));
          await ready();
          expect(controller.model.unit, 3);
          expect(controller.model.relayoutError, isNull);
        });
      }

      for (final (mode, damaged, oversized) in [
        ('single', 0, false),
        ('single', 2, false),
        ('spread', 0, false),
        ('scroll', 0, false),
        ('scroll', 2, false),
        if (format == FlutterBookFormat.cbz && !rtl) ('scroll', 0, true),
      ]) {
        testWidgets('${format.name} $mode isolates page ${damaged + 1} '
            '(rtl=$rtl${oversized ? ', oversized' : ''})', (tester) async {
          final directory = Directory.systemTemp.createTempSync('comic-slot-');
          addTearDown(() => directory.deleteSync(recursive: true));
          final path = _damagedComic(
            directory,
            format,
            damaged,
            oversized: oversized,
          );
          final bridge = _ComicBridge(path, format)
            ..positions[7001] = FlutterReadingState(
              unit: BigInt.zero,
              zoom: 1,
              rightToLeft: rtl,
              twoPages: mode == 'spread',
              continuous: mode == 'scroll',
            );
          final controller = ReaderController(
            bridge: bridge,
            renderPdfAhead: false,
            decoder: _decodeRgba,
          );
          addTearDown(() => tester.runAsync(() async => controller.dispose()));

          Future<void> ready(int unit) async {
            for (var i = 0; i < 200; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 10)),
              );
              await tester.pump();
              final model = controller.model;
              if (!model.busy && !model.relayoutBusy) break;
            }
            final model = controller.model;
            expect(model.error, isNull);
            expect(model.relayoutError, isNull);
            expect(model.document?.format, format);
            expect(model.unit, unit);
            expect(model.rightToLeft, rtl);
            expect(model.pageImage, isNotNull);
            expect(model.pdfColumns?.continuous ?? false, mode == 'scroll');
          }

          controller.dispatch(
            ReaderViewportChanged(
              ReaderLayout(width: 360, spread: mode == 'spread'),
              height: 480,
              devicePixelRatio: 1,
            ),
          );
          controller.dispatch(ReaderOpenRequested(path, bookId: 7001));
          await ready(0);
          if (damaged != 0) {
            controller.dispatch(const ReaderUnitRequested(1));
            await ready(1);
            controller.dispatch(
              mode == 'scroll'
                  ? const ReaderUnitRequested(2)
                  : const ReaderPageStepRequested(1),
            );
            await ready(2);
          }
          final image = controller.model.pageImage!;
          final screen = controller.model.pdfColumns;
          final piece = screen?.pieces.firstWhere((p) => p.page == damaged);
          expect(controller.model.pdfSpread, isNull);
          final bytes = (await tester.runAsync(() => image.toByteData()))!
              .buffer
              .asUint8List();
          final left = piece?.left.ceil() ?? 0;
          final top = piece?.top.ceil() ?? 0;
          final right = piece == null
              ? image.width
              : (piece.left + piece.width).floor();
          final bottom = piece == null
              ? image.height
              : (piece.top + piece.height).floor();
          final corner = ((top + 2) * image.width + left + 2) * 4;
          expect(bytes.sublist(corner, corner + 4), [253, 250, 243, 255]);
          var ink = 0;
          for (var y = top; y < bottom; y++) {
            for (var x = left; x < right; x++) {
              final offset = (y * image.width + x) * 4;
              if (bytes[offset] < 100 && bytes[offset + 3] == 255) ink++;
            }
          }
          expect(ink, greaterThan(100), reason: 'The failed page has a marker');
          if (Platform.environment.containsKey(harnessArtifactDirVariable)) {
            final png = await tester.runAsync(
              () => image.toByteData(format: ui.ImageByteFormat.png),
            );
            writeHarnessArtifact(
              'damaged-$mode-${format.name}-${rtl ? 'rtl' : 'ltr'}-$damaged'
              '${oversized ? '-oversized' : ''}',
              png!.buffer.asUint8List(),
            );
          }
          final next = damaged + 1;
          controller.dispatch(
            mode == 'scroll'
                ? ReaderUnitRequested(next)
                : const ReaderPageStepRequested(1),
          );
          await ready(next);
          final nextScreen = controller.model.pdfColumns;
          if (nextScreen != null) {
            expect(
              nextScreen.pieces.any((p) => p.page == damaged),
              isTrue,
              reason: 'The healthy destination still shares the strip window',
            );
          }
          final nextImage = controller.model.pageImage!;
          final nextPiece = nextScreen?.pieces.firstWhere(
            (p) => p.page == next,
          );
          final x = (nextPiece?.left.ceil() ?? 0) + 10;
          final y = (nextPiece?.top.ceil() ?? 0) + 10;
          final nextBytes = (await tester.runAsync(
            () => nextImage.toByteData(),
          ))!.buffer.asUint8List();
          final offset = (y * nextImage.width + x) * 4;
          expect(nextBytes.sublist(offset, offset + 4), [
            0xf2,
            0xb1,
            0x4c,
            255,
          ]);
        });
      }
    }
  }

  testWidgets('Scroll navigation supersedes a failed paged jump', (
    tester,
  ) async {
    final path = '${Directory.current.path}/fixtures/cbz/sample-manga.cbz';
    var failNext = false;
    final controller = ReaderController(
      bridge: _ComicBridge(path),
      renderPdfAhead: false,
      decoder: (pixels, {required width, required height}) async {
        if (failNext) {
          failNext = false;
          throw const FlutterBridgeError(
            kind: FlutterBridgeErrorKind.malformed,
            message: 'target page',
          );
        }
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder);
        final picture = recorder.endRecording();
        final image = await picture.toImage(1, 1);
        picture.dispose();
        return image;
      },
    );
    addTearDown(() => tester.runAsync(() async => controller.dispose()));
    Future<void> ready() async {
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (!controller.model.busy &&
            !controller.model.relayoutBusy &&
            controller.model.pageImage != null) {
          return;
        }
      }
      fail('The comic did not become ready: ${controller.model.error}');
    }

    controller.dispatch(
      const ReaderViewportChanged(
        ReaderLayout(width: 360),
        height: 480,
        devicePixelRatio: 1,
      ),
    );
    controller.dispatch(ReaderOpenRequested(path, bookId: 7001));
    await ready();
    failNext = true;
    controller.dispatch(const ReaderUnitRequested(2));
    await ready();
    expect(controller.model.unit, 0);
    expect(controller.model.relayoutError, isNotNull);

    controller.dispatch(const ReaderTypographyChanged(continuous: true));
    await ready();
    expect(controller.model.pdfColumns, isNotNull);
    controller.dispatch(const ReaderUnitRequested(2));
    await ready();
    expect(controller.model.unit, 2);
    expect(controller.model.relayoutError, isNull);

    controller.dispatch(const ReaderTypographyChanged(continuous: false));
    await ready();
    expect(controller.model.unit, 2);
    expect(controller.model.relayoutError, isNull);
  });

  for (final format in [FlutterBookFormat.cbz, FlutterBookFormat.cbr]) {
    testWidgets(
      'a ${format.name} comic opens in its manga direction and keeps a chosen direction',
      (tester) async {
        final manga =
            '${Directory.current.path}/fixtures/${format == FlutterBookFormat.cbr ? 'cbr/sample-rar5.cbr' : 'cbz/sample-manga.cbz'}';
        final bridge = _ComicBridge(manga, format);
        final controller = ReaderController(
          bridge: bridge,
          decoder: (pixels, {required width, required height}) async {
            final recorder = ui.PictureRecorder();
            ui.Canvas(recorder);
            final picture = recorder.endRecording();
            final image = await picture.toImage(1, 1);
            picture.dispose();
            return image;
          },
        );
        addTearDown(() => tester.runAsync(() async => controller.dispose()));
        Future<void> ready() async {
          for (var i = 0; i < 200; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
            if (!controller.model.busy &&
                !controller.model.relayoutBusy &&
                controller.model.pageImage != null) {
              return;
            }
          }
          fail('The comic did not become ready: ${controller.model.error}');
        }

        controller.dispatch(ReaderOpenRequested(manga, bookId: 7001));
        await ready();
        expect(controller.model.document?.format, format);
        expect(controller.model.rightToLeft, isTrue);
        expect(controller.model.typography.searchable, isFalse);

        controller.dispatch(const ReaderTypographyChanged(rightToLeft: false));
        await ready();
        expect(controller.model.rightToLeft, isFalse);
        await tester.runAsync(() => ReaderController.drainBookWrites(7001));
        expect(bridge.positions[7001]?.rightToLeft, isFalse);
        // A later page turn still saves the comic's choice.
        controller.dispatch(const ReaderUnitRequested(2));
        await ready();
        await tester.runAsync(() => ReaderController.drainBookWrites(7001));
        expect(bridge.positions[7001]?.unit, BigInt.two);
        expect(bridge.positions[7001]?.rightToLeft, isFalse);

        // Reopened, it reads in the saved direction, not the manga mark's.
        controller.dispatch(ReaderOpenRequested(manga, bookId: 7001));
        await ready();
        expect(controller.model.rightToLeft, isFalse);

        // A choice saves the whole position, not only the page.
        controller.dispatch(
          ReaderPdfViewportChanged(
            controller.model.generation,
            controller.model.locationRequestRevision,
            40,
          ),
        );
        controller.dispatch(const ReaderTypographyChanged(twoPages: true));
        await tester.pump();
        await tester.runAsync(() => ReaderController.drainBookWrites(7001));
        expect(bridge.positions[7001]?.twoPages, isTrue);
        expect(bridge.positions[7001]?.pdfY, 40);

        // A double tap does not switch a paged comic into PDF Columns.
        controller.dispatch(const ReaderPdfDoubleTapped(20, 20));
        await ready();
        await tester.runAsync(() => ReaderController.drainBookWrites(7001));
        expect(controller.model.typography.continuous, isFalse);
        expect(
          controller.model.typography.rasterFit,
          isNot(ReaderRasterFit.columns),
        );
        expect(bridge.positions[7001]?.pdfFit, isNot(FlutterPdfFit.columns));

        // Without its own choice, the comic scrolls with Settings, in the
        // strip that Scroll mode reads.
        controller.dispatch(
          const ReaderTypographyChanged(continuous: true, fromSettings: true),
        );
        await tester.pump();
        expect(controller.model.typography.continuous, isTrue);
        expect(controller.model.typography.rasterFit, ReaderRasterFit.columns);
      },
    );
  }

  testWidgets(
    'reusing a reader restores each paper fit without changing the default',
    (tester) async {
      final bridge = _PaperFitBridge();
      final changes = <ReaderDisplayChange>[];
      final controller = ReaderController(
        bridge: bridge,
        initialTypography: const ReaderTypographyPresentation(
          format: FlutterBookFormat.pdf,
          continuous: false,
          theme: 'light',
          epubFontSize: 18,
          epubLineSpacing: 1.5,
          rasterFit: ReaderRasterFit.fitWidth,
          rasterZoom: 1,
        ),
        displaySink: changes.add,
        decoder: (pixels, {required width, required height}) async {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder);
          final picture = recorder.endRecording();
          final image = await picture.toImage(1, 1);
          picture.dispose();
          return image;
        },
      );
      addTearDown(controller.dispose);
      Future<void> ready() async {
        for (var i = 0; i < 100; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          if (!controller.model.busy &&
              !controller.model.relayoutBusy &&
              controller.model.pageImage != null) {
            return;
          }
        }
        fail('PDF did not become ready: ${controller.model.error}');
      }

      controller.dispatch(
        const ReaderOpenRequested('/first.pdf', bookId: 9001),
      );
      await ready();
      expect(controller.model.typography.rasterFit, ReaderRasterFit.fitWidth);
      controller.dispatch(
        const ReaderTypographyChanged(rasterFit: ReaderRasterFit.fitPage),
      );
      await ready();
      await ReaderController.drainBookWrites(9001);
      expect(bridge.positions[9001]?.pdfFit, FlutterPdfFit.fitPage);
      expect(changes, isEmpty);
      controller.dispatch(
        const ReaderOpenRequested('/second.pdf', bookId: 9002),
      );
      await ready();
      expect(controller.model.typography.rasterFit, ReaderRasterFit.fitWidth);
      await ReaderController.drainBookWrites(9002);
      expect(bridge.positions[9002]?.pdfFit, isNull);
      controller.dispatch(
        const ReaderOpenRequested('/first.pdf', bookId: 9001),
      );
      await ready();
      expect(controller.model.typography.rasterFit, ReaderRasterFit.fitPage);
      controller.dispose();
      await tester.pumpAndSettle();
    },
  );

  for (final action in [
    'keep',
    'show',
    'replace',
    'suspend',
    'leave',
    'dispose',
  ]) {
    testWidgets(
      'system bars restoration respects $action after keyboard close',
      (tester) async {
        final calls = <bool>[];
        final controller = ReaderController(
          bridge: HarnessBridge(),
          systemBars: calls.add,
          decoder: (pixels, {required width, required height}) async {
            final recorder = ui.PictureRecorder();
            ui.Canvas(recorder);
            final picture = recorder.endRecording();
            final image = await picture.toImage(1, 1);
            picture.dispose();
            return image;
          },
        );
        addTearDown(controller.dispose);
        controller.dispatch(const ReaderOpenRequested('/books/quiet.pdf'));
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          if (controller.model.pageImage != null && !controller.model.busy) {
            break;
          }
        }
        expect(controller.model.chromeShown, isFalse);
        controller.dispatch(const ReaderSystemBarsRestoreRequested());
        await tester.pump(const Duration(milliseconds: 1000));
        switch (action) {
          case 'show':
            controller.dispatch(const ReaderPageTapped(.5, touch: true));
          case 'replace':
            controller.dispatch(const ReaderOpenRequested('/books/other.pdf'));
          case 'suspend':
            controller.dispatch(const ReaderSuspended());
          case 'leave':
            controller.dispatch(const ReaderRouteLeft());
          case 'dispose':
            controller.dispose();
        }
        final beforeRetry = calls.length;
        await tester.pump(const Duration(milliseconds: 100));
        if (action == 'keep' || action == 'show') {
          expect(calls.length, beforeRetry + 1);
          expect(calls.last, action == 'show');
        } else {
          // Replacement may publish its own visibility transitions, but may not
          // receive the old document's delayed restoration.
          await tester.pumpAndSettle();
          final afterReplacement = calls.length;
          await tester.pump(const Duration(seconds: 2));
          expect(calls.length, afterReplacement);
          if (action == 'replace') {
            // Only initial quiet, replacement loading, replacement quiet.
            // A stale retry at 1100 ms would add a fourth call, even if it
            // happened before the post-replacement baseline above.
            expect(controller.model.busy, isFalse);
            expect(calls, [false, true, false]);
          } else {
            expect(calls.length, beforeRetry);
          }
          if (action == 'leave') {
            expect(calls.last, isTrue);
            controller.dispatch(const ReaderResumed());
            controller.dispatch(const ReaderPageTapped(.5, touch: true));
            controller.dispatch(const ReaderSystemBarsRestoreRequested());
            await tester.pump(const Duration(seconds: 2));
            controller.dispose();
            expect(
              calls.length,
              beforeRetry,
              reason: 'a departed reader no longer owns the window',
            );
          }
        }
        controller.dispose();
      },
    );
  }

  for (final action in [
    'keep',
    'dismiss',
    'navigate',
    'contents',
    'suspend',
    'replace',
  ]) {
    testWidgets('a delayed PDF preview respects $action', (tester) async {
      final bridge = _ReferenceBridge();
      final controller = ReaderController(
        bridge: bridge,
        decoder: (pixels, {required width, required height}) async {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder);
          final picture = recorder.endRecording();
          final image = await picture.toImage(1, 1);
          picture.dispose();
          return image;
        },
      );
      addTearDown(controller.dispose);
      controller.dispatch(const ReaderOpenRequested('/books/references.pdf'));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (controller.model.pageImage != null && !controller.model.busy) break;
      }
      expect(controller.model.pageImage, isNotNull);
      final gate = Completer<List<PdfPageLink>>();
      bridge.pending = gate;
      controller.dispatch(const ReaderPdfLinkTapped(100, 200));
      switch (action) {
        case 'dismiss':
          controller.dispatch(const ReaderReferenceDismissed());
        case 'navigate':
          controller.dispatch(const ReaderUnitRequested(2));
        case 'contents':
          controller.dispatch(const ReaderLocationNavigated(2));
        case 'suspend':
          controller.dispatch(const ReaderSuspended());
        case 'replace':
          controller.dispatch(const ReaderOpenRequested('/books/new.pdf'));
      }
      gate.complete(_ReferenceBridge._links);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      if (action == 'keep') {
        expect(controller.model.referencePeek?.unit, 1);
        expect(controller.model.unit, 0);
      } else {
        expect(controller.model.referencePeek, isNull);
      }
      if (action == 'contents') {
        expect(controller.model.unit, 2);
        expect(controller.model.returnPoints.single.unit, 0);
      } else {
        expect(controller.model.returnPoints, isEmpty);
      }
      expect(controller.model.error, isNull);
      controller.dispose();
      await tester.pump();
      expect(bridge.isDisposed, isTrue);
    });
  }

  for (final action in ['keep', 'cancel', 'replace', 'suspend', 'dispose']) {
    testWidgets('a speculative PDF raster respects $action while decoding', (
      tester,
    ) async {
      final bridge = HarnessBridge(unitCount: 3);
      final gate = Completer<ui.Image>();
      var decodes = 0;
      var decoding = false;
      ui.Image image() {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder);
        final picture = recorder.endRecording();
        final result = picture.toImageSync(1, 1);
        picture.dispose();
        return result;
      }

      final controller = ReaderController(
        bridge: bridge,
        // The page opened decodes at once; the next page, rendered ahead of
        // a turn, waits for the gate.
        decoder: (pixels, {required width, required height}) async {
          if (decodes++ == 1) {
            decoding = true;
            return gate.future;
          }
          return image();
        },
      );
      addTearDown(controller.dispose);
      controller.dispatch(const ReaderOpenRequested('/books/curl.pdf'));
      for (var i = 0; i < 30 && !decoding; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(controller.model.pageImage, isNotNull);
      expect(decoding, isTrue);
      final saves = bridge.savedReadingStates.length;
      controller.dispatch(const ReaderTurnPreviewRequested(1));
      await tester.pump();
      switch (action) {
        case 'cancel':
          controller.dispatch(const ReaderTurnPreviewRequested(0));
        case 'replace':
          controller.dispatch(const ReaderOpenRequested('/books/new.pdf'));
        case 'suspend':
          controller.dispatch(const ReaderSuspended());
        case 'dispose':
          controller.dispose();
      }
      final leaf = image();
      gate.complete(leaf);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(controller.model.unit, 0);
      expect(bridge.savedReadingStates.length, saves);
      if (action == 'keep') {
        // The preview is its own handle on the leaf a turn would adopt.
        final preview = controller.model.turnPreview?.image;
        expect(preview?.isCloneOf(leaf), isTrue);
        controller.dispatch(const ReaderTurnPreviewRequested(0));
        await tester.pump();
        expect(preview?.debugDisposed, isTrue);
      } else {
        expect(controller.model.turnPreview, isNull);
      }
      controller.dispose();
      await tester.pump();
      expect(leaf.debugDisposed, isTrue);
      expect(bridge.isDisposed, isTrue);
    });
  }

  testWidgets('a PDF turn adopts the page rendered ahead of it', (
    tester,
  ) async {
    final bridge = HarnessBridge(unitCount: 3);
    final decoded = <ui.Image>[];
    final controller = ReaderController(
      bridge: bridge,
      decoder: (pixels, {required width, required height}) async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder);
        final picture = recorder.endRecording();
        final image = picture.toImageSync(1, 1);
        picture.dispose();
        decoded.add(image);
        return image;
      },
    );
    addTearDown(controller.dispose);
    controller.dispatch(const ReaderOpenRequested('/books/curl.pdf'));
    for (var i = 0; i < 30 && decoded.length < 2; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    // The page opened, then the one after it; the first page has none before.
    expect(decoded, hasLength(2));
    final ahead = decoded[1];

    controller.dispatch(const ReaderUnitRequested(1, turn: true));
    // The turn lands without rendering the page again.
    for (var i = 0; i < 5 && controller.model.unit != 1; i++) {
      await tester.pump();
    }
    expect(controller.model.unit, 1);
    expect(controller.model.pageImage, same(ahead));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    // Then both of its neighbours are rendered ahead.
    expect(decoded, hasLength(4));

    final behind = decoded[3];

    // Turning back adopts the page behind it the same way, and the page after
    // it, no longer next to the one shown, is let go.
    controller.dispatch(const ReaderUnitRequested(0, turn: true));
    for (var i = 0; i < 5 && controller.model.unit != 0; i++) {
      await tester.pump();
    }
    expect(controller.model.pageImage, same(behind));
    expect(decoded[2].debugDisposed, isTrue);
    controller.dispose();
    await tester.pump();
    expect(decoded.every((image) => image.debugDisposed), isTrue);
  });

  test('panels are mutually exclusive and search is independent', () {
    final controller = _controller();
    addTearDown(controller.dispose);

    expect(controller.model.openPanel, isNull);
    expect(controller.model.searchOpen, isFalse);
    controller.dispatch(const ReaderPanelToggled(ReaderPanel.contents));
    expect(controller.model.openPanel, ReaderPanel.contents);
    controller.dispatch(const ReaderPanelToggled(ReaderPanel.typography));
    expect(controller.model.openPanel, ReaderPanel.typography);
    controller.dispatch(const ReaderPanelToggled(ReaderPanel.notes));
    expect(controller.model.openPanel, ReaderPanel.notes);
    controller.dispatch(const ReaderPanelToggled(ReaderPanel.notes));
    expect(controller.model.openPanel, isNull);

    controller.dispatch(const ReaderSearchToggled());
    expect(controller.model.searchOpen, isTrue);
    controller.dispatch(const ReaderPanelToggled(ReaderPanel.contents));
    expect(controller.model.searchOpen, isTrue);
    expect(controller.model.openPanel, ReaderPanel.contents);
    controller.dispatch(const ReaderSearchToggled());
    expect(controller.model.searchOpen, isFalse);
  });

  test('progress precedence is loading, none, then supplied data', () {
    final controller = _controller();
    addTearDown(controller.dispose);

    expect(controller.model.progress.kind, ReaderProgressKind.none);
    expect(controller.model.progress.hasDocument, isFalse);
  });

  test('notifies listeners exactly once per accepted transition', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications += 1);

    controller.dispatch(const ReaderPanelToggled(ReaderPanel.notes));

    expect(notifications, 1);
  });

  test('layout changes update the model when no document is open', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    const layout = ReaderLayout(
      scale: 2,
      width: 640,
      fontSize: 20,
      lineSpacing: 1.6,
    );

    controller.dispatch(const ReaderLayoutChanged(layout));

    expect(controller.model.layout, layout);
  });

  test('invalid layouts are ignored', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    final initial = controller.model.layout;

    controller.dispatch(
      const ReaderLayoutChanged(ReaderLayout(width: 0, fontSize: 0)),
    );

    expect(controller.model.layout, initial);
  });

  test('viewport observations update the reported layout', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    const observed = ReaderLayout(
      scale: 3,
      width: 800,
      fontSize: 22,
      lineSpacing: 2,
    );

    controller.dispatch(const ReaderViewportChanged(observed));

    expect(controller.model.layout, observed);
  });

  test('dispose clears listeners so later transitions are not observed', () {
    final controller = _controller();
    var notifications = 0;
    controller.addListener(() => notifications += 1);
    controller.dispose();

    controller.dispatch(const ReaderPanelToggled(ReaderPanel.notes));

    expect(notifications, 0);
  });
}
