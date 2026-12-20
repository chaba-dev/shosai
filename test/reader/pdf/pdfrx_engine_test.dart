import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/reader/pdf/column_strip.dart';
import 'package:shosai_flutter/reader/pdf/columns.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';
import 'package:shosai_flutter/reader/pdf/page_geometry.dart';
import 'package:shosai_flutter/reader/pdf/pdfrx_engine.dart';

import '../../support/reference_documents.dart';
import '../../support/protected_pdf.dart';

const _fixture = 'fixtures/sample.pdf';

/// A one-page PDF with optional text content, written to a temporary file.
Future<String> _pdfWith(String catalogExtra, {String? content}) async {
  final resources = content == null
      ? ''
      : '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R $catalogExtra >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] $resources >>',
    if (content != null) ...[
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
      '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    ],
  ];
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (var index = 0; index < objects.length; index += 1) {
    offsets.add(pdf.length);
    pdf.write('${index + 1} 0 obj\n${objects[index]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  final directory = await Directory.systemTemp.createTemp('shosai-pdf-');
  addTearDown(() => directory.delete(recursive: true));
  final file = File('${directory.path}/direction.pdf');
  await file.writeAsString(pdf.toString());
  return file.path;
}

void main() {
  final engine = PdfrxPdfEngine();

  test(
    'an annotated PDF copy reopens and leaves the source untouched',
    () async {
      final directory = await Directory.systemTemp.createTemp('annotated-pdf-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File(await _pdfWith(''));
      final before = await file.readAsBytes();
      final stage = '${directory.path}/copy.pdf';
      final skipped = await writeAnnotatedPdf(
        source: file.path,
        stage: stage,
        highlights: [
          FlutterAnnotation(
            id: 'highlight',
            unit: BigInt.zero,
            resolution: FlutterAnnotationResolution.exact,
            color: FlutterHighlightColor.green,
            rectangles: const [
              FlutterSelectionRect(left: 21, top: 34, right: 73, bottom: 46),
            ],
          ),
        ],
        notes: [
          FlutterNote(
            id: 'note',
            kind: FlutterNoteKind.page,
            unit: BigInt.zero,
            resolution: FlutterAnnotationResolution.exact,
            body: '頁のメモ',
            modifiedAt: '2026-12-20T00:00:00Z',
          ),
        ],
      );
      expect(skipped, 0);
      expect(await file.readAsBytes(), before);
      final bytes = String.fromCharCodes(await File(stage).readAsBytes());
      expect(bytes, contains('/Subtype/Highlight'));
      expect(bytes, contains('/Subtype/Text'));
      expect(
        bytes,
        contains(RegExp(r'/QuadPoints\[\s*21 166 73 166 21 154 73 154\s*\]')),
      );
      expect(
        bytes,
        contains(
          String.fromCharCodes([
            0xfe,
            0xff,
            0x98,
            1,
            0x30,
            0x6e,
            0x30,
            0xe1,
            0x30,
            0xe2,
          ]),
        ),
      );
      final reopened = await engine.open(stage);
      try {
        expect(reopened.pageCount, 1);
      } finally {
        await reopened.dispose();
      }
    },
  );

  test(
    'PDF export highlights diagonal text without filling the whole run box',
    () async {
      const label = 'DIAGONAL LETTERS';
      final source = await _pdfWith(
        '',
        content: 'BT /F1 18 Tf .707 .707 -.707 .707 25 30 Tm ($label) Tj ET',
      );
      final stage = '${File(source).parent.path}/annotated.pdf';
      final original = await engine.open(source);
      addTearDown(original.dispose);
      expect(await original.pageText(0), label);
      await writeAnnotatedPdf(
        source: source,
        stage: stage,
        highlights: [
          FlutterAnnotation(
            id: 'diagonal',
            unit: BigInt.zero,
            resolution: FlutterAnnotationResolution.exact,
            color: FlutterHighlightColor.green,
            textRange: FlutterAnnotationTextRange(
              start: BigInt.zero,
              end: BigInt.from(label.length),
            ),
          ),
        ],
        notes: const [],
      );
      final exported = await engine.open(stage);
      addTearDown(exported.dispose);
      final before = await original.render(0, 1);
      final after = await exported.render(0, 1);
      expect(after.pixels, isNot(before.pixels));
      // Well inside the run's enclosing square and far from every character.
      final offText = (96 * after.width + 44) * 4;
      expect(after.pixels.sublist(offText, offText + 4), [255, 255, 255, 255]);
    },
  );

  test('PDF passwords are verified before saving and follow bytes across engine restarts', () async {
    final directory = await Directory.systemTemp.createTemp(
      'shosai-protected-pdf-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = await protectedPdf(directory);
    final vault = TestPasswordStore();
    final locked = PdfrxPdfEngine(passwords: vault);
    await expectLater(
      locked.open(file.path),
      throwsA(isA<PdfEnginePasswordException>()),
    );
    await expectLater(
      locked.rememberPassword(file.path, 'incorrect-fixture-password'),
      throwsA(isA<PdfEnginePasswordException>()),
    );
    expect(vault.values, isEmpty);
    await locked.rememberPassword(file.path, 'fixture-password');
    final renamed = await file.copy('${directory.path}/renamed.pdf');
    final reopened = await PdfrxPdfEngine(passwords: vault).open(renamed.path);
    try {
      expect(reopened.isEncrypted, isTrue);
      expect(reopened.pageCount, 1);
      expect((await reopened.info()).title, 'Unlocked fixture title');
      expect(await reopened.pageText(0), contains('Synthetic PDF fixture'));
      final raster = await reopened.render(0, 1);
      expect((raster.width, raster.height), (240, 180));
    } finally {
      await reopened.dispose();
    }
    // Same path/format/password, different encrypted bytes: no credential reuse.
    final other = await protectedPdf(directory, name: 'different-copy');
    await expectLater(
      locked.open(other.path),
      throwsA(isA<PdfEnginePasswordException>()),
    );
  });

  test(
    'permission-only encryption opens without a vault or password',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'shosai-permissions-pdf-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = await protectedPdf(directory, password: '');
      final vault = TestPasswordStore()..unavailable = true;
      final document = await PdfrxPdfEngine(passwords: vault).open(file.path);
      try {
        expect(document.isEncrypted, isTrue);
        expect(document.allowsCopying, isFalse);
        expect(await document.pageText(0), contains('Synthetic PDF fixture'));
        expect(vault.values, isEmpty);
      } finally {
        await document.dispose();
      }
    },
  );

  test('a verified password is not retained when cancellation or secure saving fails', () async {
    final directory = await Directory.systemTemp.createTemp(
      'shosai-vault-pdf-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = await protectedPdf(directory);
    final vault = TestPasswordStore();
    final engine = PdfrxPdfEngine(passwords: vault);
    var checks = 0;
    await expectLater(
      engine.rememberPassword(
        file.path,
        'fixture-password',
        checkCancelled: () {
          if (++checks == 2) {
            throw const FormatException('Cancelled test operation');
          }
        },
      ),
      throwsFormatException,
    );
    expect(vault.values, isEmpty);
    vault.unavailable = true;
    await expectLater(
      engine.rememberPassword(file.path, 'fixture-password'),
      throwsA(isA<PdfPasswordStorageException>()),
    );
    expect(vault.values, isEmpty);
  });

  test('crop admission includes outward rounding at area and edge limits', () {
    final exactArea = pdfBitmapSizeFor(const PdfPageSize(5000, 8000), 1);
    expect(exactArea.width * exactArea.height, 40000000);
    expect(
      () => pdfBitmapSizeFor(
        const PdfPageSize(6000, 9000),
        1,
        clip: const PdfRect(.2, .2, 5000.2, 8000.2),
      ),
      throwsA(isA<PdfEngineLimitException>()),
      reason: 'Outward rounding requires 5001 × 8001, not 5000 × 8000',
    );
    final exactEdge = pdfBitmapSizeFor(
      const PdfPageSize(20000, 3),
      1,
      clip: const PdfRect(0, 0, 16384, 1),
    );
    expect([exactEdge.width, exactEdge.height], [16384, 1]);
    expect(
      () => pdfBitmapSizeFor(
        const PdfPageSize(20000, 3),
        1,
        clip: const PdfRect(.2, .2, 16384.2, 1.2),
      ),
      throwsA(isA<PdfEngineLimitException>()),
      reason: 'The virtual page is legal, but the crop rounds to 16385 wide',
    );
  });

  test('clipped renders match full-page pixels at fitted density', () async {
    final document = await engine.open('fixtures/pdf-columns/thrift.pdf');
    addTearDown(document.dispose);
    const scale = 2.0;
    final full = await document.render(0, scale);
    final crop = await document.render(
      0,
      scale,
      clip: const PdfRect(53.8, 130.2, 293.3, 350.7),
    );
    final source = crop.source!;
    expect(crop.width, 480);
    expect(crop.height, 442);
    expect(source.left, 53.5);
    expect(source.top, 130);
    final x = (source.left * scale).round();
    final y = (source.top * scale).round();
    for (var row = 0; row < crop.height; row++) {
      expect(
        crop.pixels.sublist(row * crop.width * 4, (row + 1) * crop.width * 4),
        full.pixels.sublist(
          ((y + row) * full.width + x) * 4,
          ((y + row) * full.width + x + crop.width) * 4,
        ),
      );
    }
    // A tiny high-density crop must not allocate an inadmissible full bitmap.
    final detail = await document.render(
      0,
      30,
      clip: const PdfRect(54, 130, 64, 140),
    );
    expect([detail.width, detail.height], [300, 300]);
    // Noninteger virtual-page sizing must agree with the actual engine crop.
    final rounded = await document.render(
      0,
      2.013,
      clip: const PdfRect(53.8, 130.2, 293.3, 350.7),
    );
    expect([rounded.width, rounded.height], [483, 445]);
  });

  test(
    'column regions retain vector ink and own overlaid image labels',
    () async {
      final document = await engine.open(
        'fixtures/pdf-columns/content-preservation.pdf',
      );
      addTearDown(document.dispose);
      for (var p = 0; p < 4; p++) {
        final geometry = await document.pageGeometry(p);
        final result = analyzePdfColumns([geometry]).single;
        final raster = await document.render(p, 1);
        var missing = 0;
        var duplicated = 0;
        var painted = 0;
        for (var y = 0; y < raster.height; y++) {
          for (var x = 0; x < raster.width; x++) {
            final offset = (y * raster.width + x) * 4;
            if (raster.pixels[offset] >= 245 &&
                raster.pixels[offset + 1] >= 245 &&
                raster.pixels[offset + 2] >= 245) {
              continue;
            }
            painted++;
            final crops = result.regions.where((r) {
              final b = r.bounds;
              return x + .5 >= b.left &&
                  x + .5 < b.right &&
                  y + .5 >= b.top &&
                  y + .5 < b.bottom;
            }).length;
            if (crops == 0) missing++;
            if (crops > 1) duplicated++;
          }
        }
        expect(
          painted,
          greaterThan(16000),
          reason: 'real painted figure, page $p',
        );
        expect(
          missing,
          0,
          reason: 'every painted pixel survives region crops, page $p',
        );
        expect(
          duplicated,
          0,
          reason: 'no figure/label ink appears twice, page $p',
        );
        expect(result.columnCount, 2);
        expect(
          result.regions.where((r) => r.kind == PdfRegionKind.figure),
          hasLength(1),
          reason: 'vector/shading figures keep neighboring text columns',
        );
        if (p == 2) {
          final figure = result.regions.singleWhere(
            (r) => r.kind == PdfRegionKind.figure,
          );
          expect(figure.lines.single.text, 'Overlaid label');
          expect(
            result.regions.expand((r) => r.lines),
            hasLength(geometry.lines.length),
          );
          expect(result.regions.map((r) => r.kind), [
            PdfRegionKind.column,
            PdfRegionKind.figure,
            PdfRegionKind.column,
            PdfRegionKind.column,
          ]);
        }
      }
    },
  );

  test(
    'Thrift Letter title band, measured columns and stable text offsets',
    () async {
      final document = await engine.open('fixtures/pdf-columns/thrift.pdf');
      addTearDown(document.dispose);
      final geometry = await document.pageGeometry(0);
      expect([geometry.width, geometry.height], [612, 792]);
      final result = analyzePdfColumns([geometry]).single;
      expect(result.columnCount, 2);
      final title = result.regions.first;
      expect(title.kind, PdfRegionKind.band);
      // Tight painted bounds follow RFD's y24..104 title, with raster padding.
      expect(title.bounds.top, closeTo(24, 4));
      expect(title.bounds.bottom, closeTo(106, 1));
      final columns = result.regions
          .where((r) => r.kind == PdfRegionKind.column)
          .toList();
      expect(columns.first.bounds.left, closeTo(51, .1));
      expect(columns.first.bounds.right, closeTo(296, .5));
      expect(columns.last.bounds.left, closeTo(314, .1));
      expect(columns.last.bounds.right, closeTo(559, .5));
      expect(
        result.regions.where((r) => r.kind == PdfRegionKind.figure),
        hasLength(geometry.images.length),
      );
      final text = (await document.pageText(0)).runes.toList();
      for (final line in geometry.lines) {
        expect(
          line.text,
          String.fromCharCodes(text.sublist(line.start, line.end)),
        );
      }
      expect(
        result.regions.expand((r) => r.lines).toSet(),
        geometry.lines.toSet(),
      );
    },
  );

  test(
    'every Thrift page splits; physical rows expose real safe cuts',
    () async {
      final document = await engine.open('fixtures/pdf-columns/thrift.pdf');
      addTearDown(document.dispose);
      final pages = [
        for (var p = 0; p < document.pageCount; p++)
          await document.pageGeometry(p),
      ];
      final results = analyzePdfColumns(pages);
      expect(results.map((p) => p.columnCount), List.filled(8, 2));
      final bodyWidth = typicalPdfColumnWidth(
        analyzePdfColumns(pages.take(3).toList()),
      )!;
      // Justified body ink is about 239pt; each side keeps a 3pt raster guard.
      expect(bodyWidth, closeTo(239 + 2 * 3, 1));
      final metadata = {
        for (var p = 0; p < pages.length; p++)
          p: PdfStripPage(pages[p], results[p]),
      };
      // Page 7's overflowing code used to shrink only its right column.
      final bodyPieces = [
        for (var r = 0; r < results[6].regions.length; r++)
          if (results[6].regions[r].kind == PdfRegionKind.column)
            layoutPdfColumnScreen(
              pages: metadata,
              pageCount: pages.length,
              start: PdfStripPosition(6, region: r),
              width: 412,
              height: 775,
              columnWidth: bodyWidth,
            ).pieces.first,
      ];
      expect(bodyPieces, hasLength(2));
      expect(bodyPieces.first.scale, 412 / bodyWidth);
      expect(bodyPieces.last.scale, bodyPieces.first.scale);
      expect(bodyPieces.last.width, greaterThan(412));
      expect(bodyPieces.last.left, 0);
      // The device-reported p7 line must belong to an actual region, not just
      // survive in page geometry while its trailing ink is lost in the strip.
      final reported = pages[6].lines.singleWhere(
        (line) => line.text.contains('libevent and the TFramed'),
      );
      expect(reported.text, contains('TFramedTransport'));
      final owners = results[6].regions.where(
        (region) => region.lines.contains(reported),
      );
      expect(owners, hasLength(1));
      expect(owners.single.bounds.contains(reported.bounds), isTrue);
      final region = results[6].regions.indexOf(owners.single);
      final screen = layoutPdfColumnScreen(
        pages: metadata,
        pageCount: pages.length,
        start: PdfStripPosition(6, region: region, y: reported.bounds.top),
        width: 412,
        height: 775,
        columnWidth: bodyWidth,
      );
      final piece = screen.pieces.first;
      expect(piece.source.contains(reported.bounds), isTrue);
      expect(piece.scale, bodyPieces.first.scale);
      expect(
        piece.fromPage(reported.bounds.right, reported.bounds.bottom).x,
        lessThanOrEqualTo(screen.width),
        reason: 'the complete reported line must fit inside the raster',
      );
      // Former loose-box chains on exactly the device-reported pages/blocks.
      for (final (p, top, bottom, count) in [
        (0, 339, 378, 4),
        (3, 403, 450, 5),
        (2, 549, 578, 3),
      ]) {
        final rows =
            pages[p].lines
                .where(
                  (l) =>
                      l.bounds.left < 60 &&
                      l.bounds.top >= top &&
                      l.bounds.top < bottom,
                )
                .toList()
              ..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
        expect(rows, hasLength(count), reason: 'Thrift page ${p + 1}');
        for (var n = 1; n < rows.length; n++) {
          expect(
            rows[n].bounds.top - rows[n - 1].bounds.bottom,
            greaterThan(1),
          );
        }
        final text = (await document.pageText(p)).runes.toList();
        for (final row in rows) {
          expect(
            row.text,
            String.fromCharCodes(text.sublist(row.start, row.end)),
          );
        }
      }
    },
  );

  for (final (page, title) in [
    (1, '2.2 Structs'),
    (1, '2.4 Exceptions'),
    (3, '5. Versioning'),
    (3, '5.2 Isset'),
    (5, '7.2 Generated Structs'),
    (6, '7.6 Thread, Runnable, and shared ptr'),
  ]) {
    test('Thrift page ${page + 1}: $title keeps its following text', () async {
      final document = await engine.open('fixtures/pdf-columns/thrift.pdf');
      addTearDown(document.dispose);
      final geometry = await document.pageGeometry(page);
      final columns = analyzePdfColumns([geometry]).single;
      final heading = geometry.lines.singleWhere((line) => line.text == title);
      final region = columns.regions.indexWhere(
        (region) => region.lines.contains(heading),
      );
      final rows = columns.regions[region].lines.toList()
        ..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
      final index = rows.indexOf(heading);
      final body = rows[index + 1];
      final secondBody = rows[index + 2];
      final prior = rows[index - 1];
      final startY = rows[index - 3].bounds.top - 1;
      final pages = {0: PdfStripPage(geometry, columns)};
      // Cut both after the heading and after its first body row: carrying the
      // latter alone used to expose the heading without checking it again.
      for (final cut in [
        (heading.bounds.bottom + body.bounds.top) / 2,
        (body.bounds.bottom + secondBody.bounds.top) / 2,
      ]) {
        final first = layoutPdfColumnScreen(
          pages: pages,
          pageCount: 1,
          start: PdfStripPosition(0, region: region, y: startY),
          width: columns.regions[region].bounds.width,
          height: cut - startY,
        );
        expect(first.pieces, isNotEmpty);
        expect(
          first.pieces.single.source.contains(heading.bounds),
          isFalse,
          reason: 'Neither cut may strand $title (cut=$cut)',
        );
        expect(first.pieces.single.source.contains(prior.bounds), isTrue);
        final next = layoutPdfColumnScreen(
          pages: pages,
          pageCount: 1,
          start: first.next,
          width: columns.regions[region].bounds.width,
          height: 300,
        );
        expect(next.pieces.first.source.contains(heading.bounds), isTrue);
        expect(next.pieces.first.source.contains(body.bounds), isTrue);
        expect(next.pieces.first.source.contains(secondBody.bounds), isTrue);
        expect(next.pieces.first.source.top, first.pieces.single.source.bottom);
      }
      for (final target in [body, secondBody]) {
        final restored = layoutPdfColumnScreen(
          pages: pages,
          pageCount: 1,
          start: PdfStripPosition(0, region: region, y: target.bounds.top),
          width: columns.regions[region].bounds.width,
          height: 300,
          locate: true,
        );
        final crop = restored.pieces.first.source;
        expect(crop.contains(heading.bounds), isTrue);
        expect(crop.contains(target.bounds), isTrue);
        expect(
          crop.top,
          inInclusiveRange(prior.bounds.bottom, heading.bounds.top),
        );
        final reopened = layoutPdfColumnScreen(
          pages: pages,
          pageCount: 1,
          start: restored.start,
          width: columns.regions[region].bounds.width,
          height: 300,
          locate: true,
        );
        expect(reopened.pieces.first.source.top, crop.top);
      }
    });
  }

  test('Isset restore shares a heading-safe row boundary', () async {
    final document = await engine.open('fixtures/pdf-columns/thrift.pdf');
    addTearDown(document.dispose);
    final geometry = await document.pageGeometry(3);
    final columns = analyzePdfColumns([geometry]).single;
    final heading = geometry.lines.singleWhere(
      (line) => line.text == '5.2 Isset',
    );
    final region = columns.regions.indexWhere((r) => r.lines.contains(heading));
    final rows = columns.regions[region].lines.toList()
      ..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
    final index = rows.indexOf(heading);
    final body = rows[index + 1];
    // The old body-row guard stranded the heading. Both adjacent screens
    // must now agree on an earlier break, without losing or repeating a row.
    expect(heading.bounds.bottom, lessThan(348.636));
    expect(body.bounds.top, closeTo(351.636, .001));
    const place = PdfStripPosition(3, region: 1, y: 348.636);
    expect(region, place.region);
    for (final width in [358.0, 398.0, 408.0]) {
      final pages = {3: PdfStripPage(geometry, columns)};
      final restored = layoutPdfColumnScreen(
        pages: pages,
        pageCount: 4,
        start: place,
        width: width,
        height: 775,
        locate: true,
      );
      expect(restored.pieces.first.source.contains(heading.bounds), isTrue);
      expect(restored.pieces.first.source.contains(body.bounds), isTrue);
      final prior = layoutPdfColumnScreen(
        pages: pages,
        pageCount: 4,
        start: PdfStripPosition(
          3,
          region: region,
          y: rows[index - 3].bounds.top - 1,
        ),
        width: width,
        height: 775,
        stop: restored.start,
      );
      final reopened = layoutPdfColumnScreen(
        pages: pages,
        pageCount: 4,
        start: restored.start,
        width: width,
        height: 775,
        locate: true,
      );
      expect(prior.next, same(restored.start));
      expect(prior.pieces.last.source.bottom, restored.pieces.first.source.top);
      expect(reopened.start.y, restored.start.y);
      expect(
        reopened.pieces.first.source.top,
        restored.pieces.first.source.top,
      );
      for (final row in rows.where(
        (r) =>
            r.bounds.top >= prior.pieces.first.source.top &&
            r.bounds.bottom <= restored.pieces.last.source.bottom,
      )) {
        expect(
          [
            ...prior.pieces,
            ...restored.pieces,
          ].where((p) => p.source.contains(row.bounds)),
          hasLength(1),
          reason: 'width=$width: ${row.text} must have exactly one owner',
        );
      }
    }
    for (final height in [27.0, 37.0]) {
      final short = layoutPdfColumnScreen(
        pages: {3: PdfStripPage(geometry, columns)},
        pageCount: 4,
        start: place,
        width: columns.regions[region].bounds.width,
        columnWidth: columns.regions[region].bounds.width,
        height: height,
        locate: true,
      );
      expect(short.pieces.first.source.contains(body.bounds), isTrue);
      expect(short.pieces.first.source.contains(heading.bounds), height == 37);
    }
  });

  test('licensed ACM two-column and arXiv single-column corpus', () async {
    for (final (file, expected) in [
      ('acm-chi.pdf', 2),
      ('arxiv-first-five.pdf', 0),
    ]) {
      final document = await engine.open('fixtures/pdf-columns/$file');
      try {
        final pages = <PdfPageGeometry>[
          for (var p = 0; p < 5; p++) await document.pageGeometry(p),
        ];
        final results = analyzePdfColumns(pages);
        for (final result in results.take(3)) {
          // The arXiv blank verso and vertical identifier must not make columns.
          expect(result.columnCount, expected, reason: file);
        }
        if (expected == 2) {
          expect(results.first.regions.first.kind, PdfRegionKind.band);
          expect(
            results[2].regions
                .expand((r) => r.lines)
                .any((l) => l.text.startsWith('Exploring the Experiences')),
            isFalse,
            reason: 'recurring running head, not body text',
          );
        }
      } finally {
        await document.dispose();
      }
    }
  });

  test('image-only scan falls back to the complete page', () async {
    final document = await engine.open('fixtures/pdf-columns/scanned.pdf');
    addTearDown(document.dispose);
    final geometry = await document.pageGeometry(0);
    expect(geometry.lines, isEmpty);
    expect(geometry.images, hasLength(1));
    final result = analyzePdfColumns([geometry]).single;
    expect(result.columnCount, 0);
    expect(result.regions.single.kind, PdfRegionKind.page);
    expect(result.regions.single.bounds.width, 612);
    expect(result.regions.single.bounds.height, 792);
  });

  test('nested image bounds match rotated, cropped rendered pixels', () async {
    final document = await engine.open(
      'fixtures/pdf-columns/transformed-images.pdf',
    );
    addTearDown(document.dispose);
    final expected = [
      [100.0, 491.0, 120.0, 551.0],
      [201.0, 100.0, 261.0, 120.0],
      [472.0, 201.0, 492.0, 261.0],
      [491.0, 472.0, 551.0, 492.0],
    ];
    for (var p = 0; p < 4; p++) {
      final geometry = await document.pageGeometry(p);
      final rect = geometry.images.single;
      expect([rect.left, rect.top, rect.right, rect.bottom], expected[p]);
      expect(geometry.lines.single.text, 'Geometry control');
      final rendered = await document.render(p, 1);
      final x = ((rect.left + rect.right) / 2).floor();
      final y = ((rect.top + rect.bottom) / 2).floor();
      expect(
        rendered.pixels[(y * rendered.width + x) * 4],
        0,
        reason: 'the predicted image rectangle must contain the black image',
      );
    }
  });

  for (final fixture in [
    (
      rotation: 0,
      cropped: false,
      rect: [72.0, 570.0, 310.0, 596.0],
      target: (x: 72.0, y: 102.0),
    ),
    (
      rotation: 90,
      cropped: false,
      rect: [570.0, 302.0, 596.0, 540.0],
      target: (x: 690.0, y: 72.0),
    ),
    (
      rotation: 180,
      cropped: false,
      rect: [302.0, 196.0, 540.0, 222.0],
      target: (x: 540.0, y: 690.0),
    ),
    (
      rotation: 270,
      cropped: false,
      rect: [196.0, 72.0, 222.0, 310.0],
      target: (x: 102.0, y: 540.0),
    ),
    (
      rotation: 90,
      cropped: true,
      rect: [540.0, 290.0, 566.0, 528.0],
      target: (x: 660.0, y: 52.0),
    ),
  ]) {
    test('links match painted geometry at ${fixture.rotation} degrees, '
        'crop=${fixture.cropped}', () async {
      final directory = await Directory.systemTemp.createTemp('reference-pdf-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/references.pdf');
      await file.writeAsBytes(
        referencePdf(rotation: fixture.rotation, cropped: fixture.cropped),
      );
      final document = await engine.open(file.path);
      addTearDown(document.dispose);
      final links = await document.links(0);
      expect(links, hasLength(4));
      expect(links.map((link) => link.page), everyElement(1));
      final rect = links.first.rects.single;
      expect([rect.left, rect.bottom, rect.right, rect.top], fixture.rect);
      expect(links.first.destination, fixture.target);
      expect(links[1].destination, isNotNull, reason: 'named GoTo destination');
      expect(links[3].destination, isNotNull, reason: 'FitH destination');
      if (fixture.rotation == 0) {
        expect(links[1].destination, (x: 72.0, y: 628.0));
        expect(links[3].destination, (x: 0.0, y: 412.0));
      }
    });
  }

  test('opens the fixture and reports its pages', () async {
    final document = await engine.open(_fixture);
    addTearDown(document.dispose);
    expect(document.pageCount, greaterThan(0));
    expect(document.isEncrypted, isFalse);
    expect(document.allowsCopying, isTrue);
    final size = document.pageSize(0);
    expect(size.width, greaterThan(0));
    expect(size.height, greaterThan(0));
  });

  test('renders a page as RGBA at ceil(points × scale)', () async {
    final document = await engine.open(_fixture);
    addTearDown(document.dispose);
    final size = document.pageSize(0);
    final rendered = await document.render(0, 1.5);
    expect(rendered.width, (size.width * 1.5).ceil());
    expect(rendered.height, (size.height * 1.5).ceil());
    expect(rendered.pixels.length, rendered.width * rendered.height * 4);
    // A white page background is opaque white in RGBA.
    expect(rendered.pixels[3], 255);
    expect(rendered.pixels.sublist(0, 3), [255, 255, 255]);
  });

  test(
    'builds a selection surface whose text has one scalar per character',
    () async {
      final document = await engine.open(_fixture);
      addTearDown(document.dispose);
      final surface = await document.selectionSurface(0, 1);
      final bitmap = document.bitmapSize(0, 1);
      expect(surface.width, bitmap.width.toDouble());
      expect(surface.height, bitmap.height.toDouble());
      expect(surface.text, isNotEmpty);
      expect(surface.endpoints, isNotEmpty);
      expect(surface.visualLines, isNotEmpty);
      expect(surface.graphemeBoundaries.first, 0);
      expect(surface.graphemeBoundaries.last, surface.text.runes.length);
      for (final endpoint in surface.endpoints) {
        expect(endpoint.rect.left, lessThan(endpoint.rect.right));
        expect(endpoint.rect.top, lessThan(endpoint.rect.bottom));
        expect(endpoint.rect.right, lessThanOrEqualTo(surface.width));
        expect(endpoint.rect.bottom, lessThanOrEqualTo(surface.height));
      }
      final text = await document.pageText(0);
      expect(text, surface.text);
      stdout.writeln('TEXT: ${text.substring(0, text.length.clamp(0, 120))}');
    },
  );

  test('search finds a word from the page text case-insensitively', () async {
    final document = await engine.open(_fixture);
    addTearDown(document.dispose);
    final text = await document.pageText(0);
    final word = RegExp(r'[A-Za-z]{4,}').firstMatch(text)!.group(0)!;
    final matches = await document.search(word.toUpperCase());
    expect(matches, isNotEmpty);
    expect(matches.first.unit, BigInt.zero);
    expect(matches.first.length, BigInt.from(word.length));
    final scalars = text.runes.toList();
    final found = String.fromCharCodes(
      scalars.sublist(
        matches.first.offset.toInt(),
        matches.first.offset.toInt() + matches.first.length.toInt(),
      ),
    );
    expect(found.toLowerCase(), word.toLowerCase());
  });

  test('outline and links load without error', () async {
    final document = await engine.open(_fixture);
    addTearDown(document.dispose);
    final outline = await document.outline();
    final links = await document.links(0);
    stdout.writeln('OUTLINE: ${outline.length} LINKS: ${links.length}');
  });

  test('reads the viewer preferences\' direction', () async {
    final rightToLeft = await engine.open(
      await _pdfWith('/ViewerPreferences << /Direction /R2L >>'),
    );
    addTearDown(rightToLeft.dispose);
    expect(rightToLeft.rightToLeft, isTrue);

    final leftToRight = await engine.open(
      await _pdfWith('/ViewerPreferences << /Direction /L2R >>'),
    );
    addTearDown(leftToRight.dispose);
    expect(leftToRight.rightToLeft, isFalse);

    final undeclared = await engine.open(_fixture);
    addTearDown(undeclared.dispose);
    expect(undeclared.rightToLeft, isFalse);
  });

  test('a missing file fails to open with a clear error', () async {
    await expectLater(
      engine.open('../does-not-exist.pdf'),
      throwsA(isA<PdfEngineException>()),
    );
  });
}
