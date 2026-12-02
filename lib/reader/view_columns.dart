part of 'view.dart';

/// Original page pixels on paper, with navigation furniture outside the crop.
class _ReaderColumns extends StatefulWidget {
  const _ReaderColumns({
    required this.model,
    required this.dispatch,
    required this.contentKey,
  });
  final ReaderModel model;
  final void Function(ReaderMessage) dispatch;
  final Key contentKey;

  @override
  State<_ReaderColumns> createState() => _ReaderColumnsState();
}

class _ReaderColumnsState extends State<_ReaderColumns> {
  Offset _pan = Offset.zero;

  @override
  void initState() {
    super.initState();
    _pan = Offset(0, widget.model.pdfColumns?.viewportTop ?? 0);
  }

  @override
  void didUpdateWidget(_ReaderColumns oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model.pdfColumns != widget.model.pdfColumns) {
      _pan = Offset(0, widget.model.pdfColumns?.viewportTop ?? 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final screen = model.pdfColumns;
    final image = model.pageImage;
    final colors = pageColors(model.typography.theme);
    if (screen == null || image == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final l10n = AppLocalizations.of(context);
    final viewportHeight = screen.viewportHeight ?? screen.height;
    final visiblePages = screen.continuous
        ? <int>{
            for (final piece in screen.pieces)
              if (piece.top + piece.height > _pan.dy &&
                  piece.top < _pan.dy + viewportHeight)
                piece.page,
            for (final separator in screen.separators)
              if (separator.page != null &&
                  separator.top >= _pan.dy &&
                  separator.top + 28 <= _pan.dy + viewportHeight)
                separator.page!,
          }
        : screen.pieces.map((p) => p.page).toSet();
    final first = visiblePages.reduce(math.min) + 1;
    final last = visiblePages.reduce(math.max) + 1;
    final total = model.document!.logicalUnitCount.toInt();
    final label = first == last
        ? l10n.readerQuietPageOf(first, total)
        : l10n.readerQuietPagesOf(first, last, total);
    final filter = _pageColorFilter(
      model.typography.format,
      colors.background,
      colors.foreground,
    );
    final raster = RawImage(
      key: const ValueKey('reader-columns-raster'),
      image: image,
      width: screen.width,
      height: screen.height,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.high,
    );
    final detail = screen.strip != null;
    return ColoredBox(
      color: _rasterSheetColor(model.typography.theme, model.typography.format),
      child: Column(
        children: [
          Container(
            color: colors.background,
            height: detail ? pdfStripDetailHeaderHeight : pdfStripHeaderHeight,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (model.typography.progress != FlutterReaderProgress.off)
                  Row(
                    key: const ValueKey('reader-columns-folio'),
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (model.typography.progress ==
                          FlutterReaderProgress.page) ...[
                        CustomPaint(
                          key: const ValueKey('reader-columns-outline'),
                          size: const Size(12, 15),
                          painter: _ColumnsOutlinePainter(
                            screen,
                            colors.foreground,
                            _pan,
                            model.layout.width - 2 * pdfStripSideInset,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      _ReaderFolio(
                        model: model,
                        ordinal: first,
                        lastOrdinal: last,
                      ),
                    ],
                  ),
                if (detail)
                  Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox.square(
                      dimension: pdfStripDetailHeaderHeight,
                      child: _ReaderEdgeButton(
                        semanticsKey: const ValueKey(
                          'reader-columns-detail-close',
                        ),
                        icon: LucideIcons.x,
                        semanticsLabel: l10n.readerReferenceClose,
                        color: colors.foreground,
                        onPressed: model.relayoutBusy
                            ? null
                            : () => widget.dispatch(
                                ReaderColumnsDetailRequested(
                                  screen,
                                  screen.pieces.single,
                                  1,
                                ),
                              ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: pdfStripSideInset,
              ),
              child: ClipRect(
                child: CustomPaint(
                  foregroundPainter: _ColumnsOverflowPainter(
                    screen,
                    _pan,
                    _rasterSheetColor(
                      model.typography.theme,
                      model.typography.format,
                    ),
                  ),
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      final metrics = notification.metrics;
                      final pan = metrics.axis == Axis.horizontal
                          ? Offset(metrics.pixels, _pan.dy)
                          : Offset(_pan.dx, metrics.pixels);
                      if (pan != _pan) setState(() => _pan = pan);
                      return false;
                    },
                    child: _ReaderPageGestures(
                      // Each new screen starts at its fitted band/column edge,
                      // not at a horizontal pan inherited from the last column.
                      key: screen.continuous
                          ? ValueKey('columns-continuous-${model.generation}')
                          : ValueKey(screen),
                      model: model,
                      dispatch: widget.dispatch,
                      fittedZoom: null,
                      columnsScreen: screen,
                      builder: (horizontal, vertical) => SingleChildScrollView(
                        controller: horizontal,
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: screen.width,
                          child: SingleChildScrollView(
                            controller: vertical,
                            child: SizedBox(
                              height: screen.height,
                              child: Semantics(
                                label: label,
                                image: true,
                                child: Stack(
                                  children: [
                                    Positioned.fill(
                                      child: filter == null
                                          ? raster
                                          : ColorFiltered(
                                              colorFilter: filter,
                                              child: raster,
                                            ),
                                    ),
                                    for (final separator in screen.separators)
                                      Positioned(
                                        top: separator.top,
                                        left: 0,
                                        right: 0,
                                        height: separator.page == null
                                            ? 16
                                            : 28,
                                        child: separator.page == null
                                            ? Center(
                                                child: SizedBox(
                                                  width: 32,
                                                  child: Divider(
                                                    height: 1,
                                                    color: colors.foreground
                                                        .withValues(alpha: .25),
                                                  ),
                                                ),
                                              )
                                            : ColoredBox(
                                                color: colors.foreground
                                                    .withValues(alpha: .04),
                                                child: Center(
                                                  child: Text(
                                                    l10n.readerPageNumber(
                                                      separator.page! + 1,
                                                    ),
                                                    style: _readerFolioStyle(
                                                      model,
                                                      color: colors.foreground
                                                          .withValues(
                                                            alpha: .6,
                                                          ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                      ),
                                    Positioned.fill(
                                      child: _SelectableSurface(
                                        key: widget.contentKey,
                                        surface: model.selectionSurface!,
                                        image: null,
                                        epubPage: null,
                                        model: model,
                                        fit: BoxFit.fill,
                                        dispatch: widget.dispatch,
                                        paintContent: false,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ColumnsOverflowPainter extends CustomPainter {
  const _ColumnsOverflowPainter(this.screen, this.pan, this.paper);

  final PdfStripScreen screen;
  final Offset pan;
  final Color paper;

  @override
  void paint(Canvas canvas, Size size) {
    final fadeWidth = math.min(16.0, size.width / 2);
    for (final piece in screen.pieces) {
      final top = math.max(0.0, piece.top - pan.dy);
      final bottom = math.min(size.height, piece.top + piece.height - pan.dy);
      if (bottom <= top ||
          piece.left + piece.width <= pan.dx ||
          piece.left >= pan.dx + size.width) {
        continue;
      }
      for (final leading in [true, false]) {
        final remaining = leading
            ? pan.dx - piece.left
            : piece.left + piece.width - pan.dx - size.width;
        if (remaining <= .01) continue;
        final rect = Rect.fromLTWH(
          leading ? 0 : size.width - fadeWidth,
          top,
          fadeWidth,
          bottom - top,
        );
        // Paint only the piece with hidden content, above the themed raster
        // and selection. Neither the raster nor its hit geometry is changed.
        final edge = paper.withValues(
          alpha: .65 * (remaining / fadeWidth).clamp(0, 1),
        );
        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              colors: [paper.withValues(alpha: 0), edge],
              begin: leading ? Alignment.centerRight : Alignment.centerLeft,
              end: leading ? Alignment.centerLeft : Alignment.centerRight,
            ).createShader(rect),
        );
      }
    }
  }

  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_ColumnsOverflowPainter oldDelegate) =>
      screen != oldDelegate.screen ||
      pan != oldDelegate.pan ||
      paper != oldDelegate.paper;
}

class _ColumnsOutlinePainter extends CustomPainter {
  const _ColumnsOutlinePainter(
    this.screen,
    this.ink,
    this.pan,
    this.viewportWidth,
  );
  final PdfStripScreen screen;
  final Color ink;
  final Offset pan;
  final double viewportWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final page = Rect.fromLTWH(.5, .5, size.width - 1, size.height - 1);
    canvas.drawRect(
      page,
      Paint()
        ..color = ink.withValues(alpha: .4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.save();
    canvas.clipRect(page);
    final visiblePage = screen.continuous
        ? screen.visiblePage(pan.dy, screen.viewportHeight!)
        : screen.topPage;
    final pageSize =
        screen.pageSizes[visiblePage] ??
        (width: screen.pageWidth, height: screen.pageHeight);
    for (final piece in screen.pieces.where((p) => p.page == visiblePage)) {
      final strip = screen.strip ?? screen;
      final visible =
          Rect.fromLTWH(
            piece.left,
            piece.top,
            piece.width,
            piece.height,
          ).intersect(
            pan & Size(viewportWidth, strip.viewportHeight ?? strip.height),
          );
      if (visible.isEmpty) continue;
      final first = piece.toPage(visible.left, visible.top);
      final last = piece.toPage(visible.right, visible.bottom);
      canvas.drawRect(
        Rect.fromLTRB(
          page.left + first.x / pageSize.width * page.width,
          page.top + first.y / pageSize.height * page.height,
          page.left + last.x / pageSize.width * page.width,
          page.top + last.y / pageSize.height * page.height,
        ),
        Paint()..color = ink.withValues(alpha: .45),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ColumnsOutlinePainter oldDelegate) =>
      screen != oldDelegate.screen ||
      ink != oldDelegate.ink ||
      pan != oldDelegate.pan ||
      viewportWidth != oldDelegate.viewportWidth;
}
