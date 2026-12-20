part of 'pdfrx_engine.dart';

/// Writes native annotations to a private staging file, using a separate
/// PDFium document so neither the source bytes nor the active reader change.
/// [geometryScale] is the scale of any geometry-only [highlights]. The result counts unplaced
/// records, which cannot be represented as page annotations.
Future<int> writeAnnotatedPdf({
  required String source,
  required String stage,
  required List<FlutterAnnotation> highlights,
  required List<FlutterNote> notes,
  double geometryScale = 1,
}) async {
  await PdfrxPdfEngine.ensureInitialized();
  return pdfrx.PdfrxEntryFunctions.instance.compute(_writeAnnotatedPdf, (
    source: source,
    stage: stage,
    highlights: highlights,
    notes: notes,
    geometryScale: geometryScale,
  ));
}

bool _placed(FlutterAnnotationResolution resolution) =>
    resolution == FlutterAnnotationResolution.exact ||
    resolution == FlutterAnnotationResolution.recovered;

int _writeAnnotatedPdf(
  ({
    String source,
    String stage,
    List<FlutterAnnotation> highlights,
    List<FlutterNote> notes,
    double geometryScale,
  })
  request,
) => using((arena) {
  final pdf = _pdfium;
  final input = File(request.source);
  final output = File(request.stage);
  if (output.existsSync() &&
      FileSystemEntity.identicalSync(input.path, output.path)) {
    throw const PdfEngineException('Export cannot replace its input');
  }
  if (input.lengthSync() > pdfMaxInputBytes) {
    throw const PdfEngineLimitException('PDF exceeds the input limit');
  }
  final document = pdf.FPDF_LoadDocument(
    input.path.toNativeUtf8(allocator: arena).cast(),
    nullptr,
  );
  if (document == nullptr) {
    throw const PdfEngineException('Cannot open PDF for export');
  }
  try {
    if (pdf.FPDF_GetSecurityHandlerRevision(document) != -1 ||
        pdf.FPDF_GetSignatureCount(document) != 0) {
      throw const PdfEngineException('Protected PDFs cannot be exported');
    }
    final byPage =
        <
          int,
          List<
            ({
              FlutterAnnotation? highlight,
              ({int start, int end})? range,
              FlutterNote? note,
            })
          >
        >{};
    var skipped = 0;
    for (final highlight in request.highlights) {
      if (!_placed(highlight.resolution)) {
        skipped++;
        continue;
      }
      if (highlight.fragments.isNotEmpty) {
        for (final fragment in highlight.fragments) {
          (byPage[fragment.unit] ??= []).add((
            highlight: highlight,
            range: (start: fragment.start, end: fragment.end),
            note: null,
          ));
        }
      } else {
        final range = highlight.textRange;
        (byPage[highlight.unit.toInt()] ??= []).add((
          highlight: highlight,
          range: range == null
              ? null
              : (start: range.start.toInt(), end: range.end.toInt()),
          note: null,
        ));
      }
    }
    for (final note in request.notes) {
      if (!_placed(note.resolution) ||
          (note.kind == FlutterNoteKind.page && note.unit == null)) {
        skipped++;
        continue;
      }
      (byPage[note.unit?.toInt() ?? 0] ??= []).add((
        highlight: null,
        range: null,
        note: note,
      ));
    }
    var written = 0;
    for (final MapEntry(key: index, value: items) in byPage.entries) {
      final page = pdf.FPDF_LoadPage(document, index);
      if (page == nullptr) {
        throw const PdfEngineException('Cannot open an annotated page');
      }
      final text = items.any((item) => item.range != null)
          ? pdf.FPDFText_LoadPage(page)
          : nullptr;
      try {
        var noteIndex = 0;
        for (final item in items) {
          using((arena) {
            final rects = <PdfPageBounds>[];
            final range = item.range;
            final highlight = item.highlight;
            final note = item.note;
            if (range != null && text != nullptr) {
              rects.addAll(
                _exportTextBounds(text, range.start, range.end, arena),
              );
            } else if (highlight != null) {
              final toPage = _exportPageTransform(page, arena);
              final scale = request.geometryScale;
              for (final rect
                  in highlight.rectangles ?? const <FlutterSelectionRect>[]) {
                rects.add(
                  toPage(
                    rect.left / scale,
                    rect.top / scale,
                    rect.right / scale,
                    rect.bottom / scale,
                  ),
                );
              }
            } else if (note != null) {
              final toPage = _exportPageTransform(page, arena);
              final width = pdf.FPDF_GetPageWidthF(page);
              final height = pdf.FPDF_GetPageHeightF(page);
              final size = math.min(18.0, math.min(width, height) / 3);
              final left = math.max(0.0, width - size * (2 + noteIndex));
              rects.add(toPage(left, size, left + size, size * 2));
              noteIndex++;
            }
            rects.removeWhere(
              (r) =>
                  !r.left.isFinite ||
                  !r.right.isFinite ||
                  !r.top.isFinite ||
                  !r.bottom.isFinite ||
                  r.left >= r.right ||
                  r.bottom >= r.top,
            );
            if (rects.isEmpty) {
              // A resolved record without usable geometry cannot be placed.
              throw const PdfEngineException(
                'An annotation has no usable PDF bounds',
              );
            }
            _writeAnnotation(page, rects, highlight, note, arena);
            written++;
          });
        }
      } finally {
        if (text != nullptr) pdf.FPDFText_ClosePage(text);
        pdf.FPDF_ClosePage(page);
      }
    }
    if (written == 0) {
      throw const PdfEngineException('No placeable annotations');
    }
    _saveAnnotatedPdf(document, output, arena);
    return skipped;
  } finally {
    pdf.FPDF_CloseDocument(document);
  }
});

Iterable<PdfPageBounds> _exportTextBounds(
  pdfium_bindings.FPDF_TEXTPAGE text,
  int start,
  int end,
  Arena arena,
) sync* {
  final pdf = _pdfium;
  if (start < 0 || end <= start || end > pdf.FPDFText_CountChars(text)) return;
  // PDFium merges adjoining glyphs into one axis-aligned rectangle. On a
  // diagonal label that is a large square, not the band of selected text.
  var oblique = false;
  for (var i = start; i < end; i++) {
    final angle = pdf.FPDFText_GetCharAngle(text, i);
    if (angle >= 0 && math.sin(2 * angle).abs() > .02) {
      oblique = true;
      break;
    }
  }
  final p = arena<Double>(4);
  if (oblique) {
    for (var i = start; i < end; i++) {
      if (pdf.FPDFText_GetCharBox(text, i, p, p + 1, p + 2, p + 3) != 0) {
        yield PdfPageBounds(p[0], p[2], p[1], p[3]);
      }
    }
  } else {
    final count = pdf.FPDFText_CountRects(text, start, end - start);
    for (var i = 0; i < count; i++) {
      if (pdf.FPDFText_GetRect(text, i, p, p + 1, p + 2, p + 3) != 0) {
        yield PdfPageBounds(p[0], p[3], p[2], p[1]);
      }
    }
  }
}

/// Maps top-left rendered page points (including crop and rotation) back to
/// native PDF user space. The transform is affine; no rounding of rectangles.
PdfPageBounds Function(double, double, double, double) _exportPageTransform(
  pdfium_bindings.FPDF_PAGE page,
  Arena arena,
) {
  final x = arena<Double>();
  final y = arena<Double>();
  (double, double) point(int dx, int dy) {
    if (_pdfium.FPDF_DeviceToPage(page, 0, 0, 1, 1, 0, dx, dy, x, y) == 0) {
      throw const PdfEngineException('Cannot map PDF page coordinates');
    }
    return (x.value, y.value);
  }

  final (ox, oy) = point(0, 0);
  final (xx, xy) = point(1, 0);
  final (yx, yy) = point(0, 1);
  final width = _pdfium.FPDF_GetPageWidthF(page);
  final height = _pdfium.FPDF_GetPageHeightF(page);
  (double, double) map(double x, double y) => (
    ox + (xx - ox) * x / width + (yx - ox) * y / height,
    oy + (xy - oy) * x / width + (yy - oy) * y / height,
  );
  return (left, top, right, bottom) {
    final (ax, ay) = map(left, top);
    final (bx, by) = map(right, bottom);
    return PdfPageBounds(
      math.min(ax, bx),
      math.min(ay, by),
      math.max(ax, bx),
      math.max(ay, by),
    );
  };
}

void _writeAnnotation(
  pdfium_bindings.FPDF_PAGE page,
  List<PdfPageBounds> rects,
  FlutterAnnotation? highlight,
  FlutterNote? note,
  Arena arena,
) {
  final pdf = _pdfium;
  final annotation = pdf.FPDFPage_CreateAnnot(
    page,
    highlight == null
        ? pdfium_bindings.FPDF_ANNOT_TEXT
        : pdfium_bindings.FPDF_ANNOT_HIGHLIGHT,
  );
  if (annotation == nullptr) {
    throw const PdfEngineException('Cannot create PDF annotation');
  }
  void require(bool success) {
    if (!success) throw const PdfEngineException('Cannot write PDF annotation');
  }

  try {
    final bounds = arena<pdfium_bindings.FS_RECTF>();
    bounds.ref
      ..left = rects.map((r) => r.left).reduce(math.min)
      ..top = rects.map((r) => r.top).reduce(math.max)
      ..right = rects.map((r) => r.right).reduce(math.max)
      ..bottom = rects.map((r) => r.bottom).reduce(math.min);
    require(pdf.FPDFAnnot_SetRect(annotation, bounds) != 0);
    require(
      pdf.FPDFAnnot_SetFlags(
            annotation,
            pdfium_bindings.FPDF_ANNOT_FLAG_PRINT,
          ) !=
          0,
    );
    if (highlight != null) {
      final (r, g, b) = switch (highlight.color) {
        FlutterHighlightColor.yellow => (255, 218, 69),
        FlutterHighlightColor.green => (104, 215, 123),
        FlutterHighlightColor.blue => (101, 186, 255),
        FlutterHighlightColor.pink => (255, 140, 185),
        FlutterHighlightColor.purple => (186, 152, 255),
      };
      require(
        pdf.FPDFAnnot_SetColor(
              annotation,
              pdfium_bindings.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
              r,
              g,
              b,
              128,
            ) !=
            0,
      );
      final quad = arena<pdfium_bindings.FS_QUADPOINTSF>();
      for (final rect in rects) {
        quad.ref
          ..x1 = rect.left
          ..y1 = rect.top
          ..x2 = rect.right
          ..y2 = rect.top
          ..x3 = rect.left
          ..y3 = rect.bottom
          ..x4 = rect.right
          ..y4 = rect.bottom;
        require(pdf.FPDFAnnot_AppendAttachmentPoints(annotation, quad) != 0);
      }
    }
    void put(String key, String value) => require(
      pdf.FPDFAnnot_SetStringValue(
            annotation,
            key.toNativeUtf8(allocator: arena).cast(),
            value.toNativeUtf16(allocator: arena).cast(),
          ) !=
          0,
    );
    put('T', 'Shōsai');
    if (note?.kind == FlutterNoteKind.book) put('Subj', 'Book note');
    final body = note?.body ?? highlight?.body;
    if (body != null) put('Contents', body);
  } finally {
    pdf.FPDFPage_CloseAnnot(annotation);
  }
}

void _saveAnnotatedPdf(
  pdfium_bindings.FPDF_DOCUMENT document,
  File file,
  Arena arena,
) {
  final output = file.openSync(mode: FileMode.write);
  try {
    Object? writeError;
    var written = 0;
    final callback =
        NativeCallable<
          Int Function(
            Pointer<pdfium_bindings.FPDF_FILEWRITE>,
            Pointer<Void>,
            UnsignedLong,
          )
        >.isolateLocal((
          Pointer<pdfium_bindings.FPDF_FILEWRITE> _,
          Pointer<Void> data,
          int size,
        ) {
          try {
            final bytes = Pointer<Uint8>.fromAddress(data.address)
                .asTypedList(size);
            output.writeFromSync(Uint8List.fromList(bytes));
            written += size;
            return size;
          } catch (error) {
            writeError = error;
            return 0;
          }
        }, exceptionalReturn: 0);
    try {
      final writer = arena<pdfium_bindings.FPDF_FILEWRITE>();
      writer.ref
        ..version = 1
        ..WriteBlock = callback.nativeFunction;
      final saved = _pdfium.FPDF_SaveAsCopy(
        document,
        writer,
        pdfium_bindings.FPDF_NO_INCREMENTAL,
      );
      if (writeError case final error?) throw error;
      if (saved == 0 || written == 0) {
        throw const PdfEngineException('Cannot save annotated PDF copy');
      }
    } finally {
      callback.close();
    }
  } finally {
    output.closeSync();
  }
}
