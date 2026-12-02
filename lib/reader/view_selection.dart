part of 'view.dart';

/// The selection capsule (`docs/design-system.md`, Highlight): an `inverse`
/// capsule with five colour swatches that save at once, a hairline, then
/// **Note** (saves yellow and opens the editor), **Copy** and **Search**.
///
/// Controls are `control-height` with a pointer and `touch-target` on tablet
/// and phone. The capsule keeps one row: when the labelled actions do not fit,
/// they become icons named and tooltipped with the same words, and only when
/// even that does not fit do they move to a second row under the swatches.
/// There is no Cancel: a press outside the selection or Esc dismisses it.
class _SelectionActions extends StatelessWidget {
  const _SelectionActions({
    required this.model,
    required this.dispatch,
    required this.focusNode,
  });

  final ReaderModel model;
  final void Function(ReaderMessage) dispatch;
  final FocusNode focusNode;

  static const _gap = ShosaiTokens.space1;
  static const _separatorWidth = 1.0 + ShosaiTokens.space1 * 2;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final touch = ShellLayout.forWidth(MediaQuery.sizeOf(context).width).touch;
    final copyEnabled = model.selectedText != null;
    final persistenceEnabled =
        !model.busy &&
        !model.relayoutBusy &&
        model.annotationsReady &&
        model.annotationOperations.isEmpty;
    final background = palette.dark
        ? ShosaiTokens.colorDarkInverse
        : ShosaiTokens.colorLightInverse;
    final foreground = palette.dark
        ? ShosaiTokens.colorDarkOnInverse
        : ShosaiTokens.colorLightOnInverse;
    final target = touch
        ? ShosaiTokens.sizeTouchTarget
        : ShosaiTokens.sizeControlHeight;
    final iconSize = touch ? 20.0 : 16.0;
    // Touch targets abut: the 44 px squares already space the discs and
    // icons, and the narrowest phones need every point for one row.
    final spacing = touch ? 0.0 : _gap;
    final labelStyle = shellInterfaceStyle(
      13,
      18,
      weight: FontWeight.w500,
    ).copyWith(color: foreground);

    // The keyboard lands on the first action that works: the first swatch,
    // else Copy, else the capsule itself so Esc still reaches the reader.
    final swatchFocus = persistenceEnabled;
    final copyFocus = !swatchFocus && copyEnabled;
    final capsuleFocus = !swatchFocus && !copyFocus;

    final actions = [
      (
        key: const ValueKey('selection-note'),
        icon: LucideIcons.messageSquareText,
        label: l10n.readerSelectionNote,
        onPressed: persistenceEnabled
            ? () => dispatch(const ReaderSelectionNoteRequested())
            : null,
        focus: false,
      ),
      (
        key: const ValueKey('selection-copy'),
        icon: LucideIcons.copy,
        label: l10n.readerCopy,
        onPressed: copyEnabled
            ? () => dispatch(const ReaderSelectionCopyRequested())
            : null,
        focus: copyFocus,
      ),
      (
        key: const ValueKey('selection-search'),
        icon: LucideIcons.search,
        label: l10n.readerSearchAction,
        onPressed: copyEnabled && model.typography.searchable
            ? () => dispatch(const ReaderSelectionSearchRequested())
            : null,
        focus: false,
      ),
    ];

    return Semantics(
      key: const ValueKey('selection-actions'),
      label: l10n.readerSelectionActions,
      container: true,
      explicitChildNodes: true,
      onDismiss: () => dispatch(const ReaderSelectionCancelled()),
      child: Focus(
        focusNode: capsuleFocus ? focusNode : null,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scaler = MediaQuery.textScalerOf(context);
            double labelled(String label) {
              final painter = TextPainter(
                text: TextSpan(
                  text: label,
                  style: shosaiInterfaceStyleForText(labelStyle, label),
                ),
                textDirection: Directionality.of(context),
                textScaler: scaler,
                maxLines: 1,
              )..layout();
              final width = painter.width;
              painter.dispose();
              return ShosaiTokens.space3 * 2 + iconSize + 6 + width;
            }

            const inset = _gap * 2;
            final available = constraints.maxWidth - inset;
            final swatches =
                FlutterHighlightColor.values.length * target +
                (FlutterHighlightColor.values.length - 1) * spacing;
            final labelledActions = [
              for (final action in actions) labelled(action.label),
            ];
            double row(List<double> widths) =>
                widths.fold(0.0, (sum, width) => sum + width) +
                (widths.length - 1) * spacing;
            final labelledRow = row(labelledActions);
            final iconRow = row([for (final _ in actions) target]);
            final separated = spacing + _separatorWidth + spacing;
            final oneRow = swatches + separated + labelledRow <= available;
            final iconsOneRow =
                !oneRow && swatches + separated + iconRow <= available;
            final wrapped = !oneRow && !iconsOneRow;
            final showLabels = oneRow || (wrapped && labelledRow <= available);

            Widget swatch(FlutterHighlightColor color) => _CapsuleSwatch(
              key: ValueKey('selection-swatch-${color.name}'),
              color: color,
              label: _colorName(l10n, color),
              target: target,
              ring: foreground,
              background: background,
              focusNode: swatchFocus && color == FlutterHighlightColor.yellow
                  ? focusNode
                  : null,
              onPressed: persistenceEnabled
                  ? () => dispatch(ReaderSelectionCommitted(color: color))
                  : null,
            );
            Widget action(
              ({
                ValueKey<String> key,
                IconData icon,
                String label,
                VoidCallback? onPressed,
                bool focus,
              })
              action,
            ) => _CapsuleAction(
              key: action.key,
              icon: action.icon,
              label: action.label,
              showLabel: showLabels,
              target: target,
              iconSize: iconSize,
              foreground: foreground,
              style: labelStyle,
              focusNode: action.focus ? focusNode : null,
              onPressed: action.onPressed,
            );

            final swatchRow = Row(
              mainAxisSize: MainAxisSize.min,
              spacing: spacing,
              children: [
                for (final color in FlutterHighlightColor.values) swatch(color),
              ],
            );
            final actionRow = Row(
              mainAxisSize: MainAxisSize.min,
              spacing: spacing,
              children: [for (final entry in actions) action(entry)],
            );
            final separator = Padding(
              padding: const EdgeInsets.symmetric(horizontal: _gap),
              child: Container(
                width: 1,
                height: 20,
                color: foreground.withValues(alpha: .28),
              ),
            );
            final content = wrapped
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: _gap,
                    children: [
                      FittedBox(fit: BoxFit.scaleDown, child: swatchRow),
                      FittedBox(fit: BoxFit.scaleDown, child: actionRow),
                    ],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: spacing,
                    children: [swatchRow, separator, actionRow],
                  );
            final radius = target / 2 + _gap;
            return DecoratedBox(
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(radius),
                boxShadow: palette.menu,
              ),
              child: Material(
                type: MaterialType.transparency,
                // A short window (a phone in landscape at large text) can
                // be lower than the wrapped capsule; it then scrolls.
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(_gap),
                  child: content,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A colour swatch in the selection capsule: a 24 px disc in its `swatch-*`
/// colour, ringed in `on-inverse`, centred in a [target]-sized button named
/// for its colour.
class _CapsuleSwatch extends StatelessWidget {
  const _CapsuleSwatch({
    super.key,
    required this.color,
    required this.label,
    required this.target,
    required this.ring,
    required this.background,
    required this.focusNode,
    required this.onPressed,
  });

  final FlutterHighlightColor color;
  final String label;
  final double target;
  final Color ring;
  final Color background;
  final FocusNode? focusNode;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final fill = switch (color) {
      FlutterHighlightColor.yellow => ShosaiTokens.colorSwatchYellow,
      FlutterHighlightColor.green => ShosaiTokens.colorSwatchGreen,
      FlutterHighlightColor.blue => ShosaiTokens.colorSwatchBlue,
      FlutterHighlightColor.pink => ShosaiTokens.colorSwatchPink,
      FlutterHighlightColor.purple => ShosaiTokens.colorSwatchPurple,
    };
    // The semantics node is outermost so the swatch's own key finds it.
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: InkWell(
          focusNode: focusNode,
          customBorder: const CircleBorder(),
          onTap: onPressed,
          hoverColor: ring.withValues(alpha: .14),
          focusColor: ring.withValues(alpha: .24),
          highlightColor: ring.withValues(alpha: .2),
          splashColor: ring.withValues(alpha: .2),
          child: SizedBox.square(
            dimension: target,
            child: Center(
              child: Opacity(
                opacity: onPressed == null ? .45 : 1,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: fill,
                    shape: BoxShape.circle,
                    border: Border.all(color: background, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: ring.withValues(alpha: .55),
                        spreadRadius: 1.5,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An action in the selection capsule: an icon and a label, or the icon alone
/// (named and tooltipped with the label) when the labels do not fit.
class _CapsuleAction extends StatelessWidget {
  const _CapsuleAction({
    super.key,
    required this.icon,
    required this.label,
    required this.showLabel,
    required this.target,
    required this.iconSize,
    required this.foreground,
    required this.style,
    required this.focusNode,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final bool showLabel;
  final double target;
  final double iconSize;
  final Color foreground;
  final TextStyle style;
  final FocusNode? focusNode;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final button = InkWell(
      focusNode: focusNode,
      customBorder: const StadiumBorder(),
      onTap: onPressed,
      hoverColor: foreground.withValues(alpha: .14),
      focusColor: foreground.withValues(alpha: .24),
      highlightColor: foreground.withValues(alpha: .2),
      splashColor: foreground.withValues(alpha: .2),
      child: Opacity(
        opacity: onPressed == null ? .45 : 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: target, minHeight: target),
          child: showLabel
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ShosaiTokens.space3,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Icon(icon, size: iconSize, color: foreground),
                      Text(
                        label,
                        maxLines: 1,
                        style: shosaiInterfaceStyleForText(style, label),
                      ),
                    ],
                  ),
                )
              : Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Icon(icon, size: iconSize, color: foreground),
                ),
        ),
      ),
    );
    // The semantics node is outermost so the action's own key finds it.
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: showLabel
          ? button
          : Tooltip(message: label, excludeFromSemantics: true, child: button),
    );
  }
}

Rect? _selectionRangeRect(FlutterSelectionSurface surface, ReaderModel model) {
  final first = model.anchor!;
  final second = model.focus!;
  final start = first < second ? first : second;
  final end = first < second ? second : first;
  Rect? selected;
  for (final endpoint in surface.endpoints) {
    final rangeStart = endpoint.rangeStart.toInt();
    final rangeEnd = endpoint.rangeEnd.toInt();
    final focusedOffset = second == end ? end - 1 : start;
    final include = model.keyboardActionInvocation
        ? rangeStart <= focusedOffset && focusedOffset < rangeEnd
        : rangeStart < end && start < rangeEnd;
    if (!include) {
      continue;
    }
    final rect = endpoint.rect;
    final area = Rect.fromLTRB(rect.left, rect.top, rect.right, rect.bottom);
    selected = selected?.expandToInclude(area) ?? area;
  }
  return selected;
}

/// Chrome is painted over the page, without changing its geometry. Selection
/// actions use its measured bounds rather than placing buttons underneath it.
class _ReaderChromeBounds extends InheritedNotifier<ValueNotifier<int>> {
  const _ReaderChromeBounds({
    required super.notifier,
    required this.header,
    required this.footer,
    required this.visible,
    required super.child,
  });

  final GlobalKey header;
  final GlobalKey footer;
  final bool visible;

  static _ReaderChromeBounds? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ReaderChromeBounds>();

  Rect availableRect(RenderBox overlay, Size size) {
    final viewport = Offset.zero & size;
    if (!visible) return viewport;
    Rect? bounds(GlobalKey key) {
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return null;
      return MatrixUtils.transformRect(
        box.getTransformTo(overlay),
        Offset.zero & box.size,
      );
    }

    final top = (bounds(header)?.bottom ?? 0).clamp(0.0, size.height);
    final bottom = (bounds(footer)?.top ?? size.height).clamp(top, size.height);
    return Rect.fromLTRB(0, top, size.width, bottom);
  }

  @override
  bool updateShouldNotify(_ReaderChromeBounds oldWidget) =>
      visible != oldWidget.visible || super.updateShouldNotify(oldWidget);
}

class _SelectionActionsLayout extends SingleChildLayoutDelegate {
  const _SelectionActionsLayout({
    required this.target,
    required this.bounds,
    this.handles = const [],
  });

  static const _gap = 8.0;
  final Rect target;
  final Rect bounds;

  /// The selection handles' touch targets, which the surface never covers.
  final List<Rect> handles;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.max(0, bounds.width - _gap * 2),
        maxHeight: math.max(0, bounds.height - _gap * 2),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final minLeft = bounds.left + _gap;
    final maxLeft = math.max(minLeft, bounds.right - childSize.width - _gap);
    final left = (target.center.dx - childSize.width / 2).clamp(
      minLeft,
      maxLeft,
    );
    final around = handles.fold(target, (rect, handle) {
      return rect.expandToInclude(handle);
    });
    final above = around.top - childSize.height - _gap;
    final below = around.bottom + _gap;
    final minTop = bounds.top + _gap;
    final maxTop = math.max(minTop, bounds.bottom - childSize.height - _gap);
    final top = (above >= minTop ? above : below).clamp(minTop, maxTop);
    final preferred = Offset(left, top);
    bool clear(Offset at) =>
        !handles.any((handle) => handle.overlaps(at & childSize));
    if (clear(preferred)) return preferred;
    // Clamped back over the page, the surface would cover a handle: take
    // the nearest place inside the bounds beside a handle or at an edge,
    // across or along the page.
    final lefts = [
      left,
      minLeft,
      maxLeft,
      for (final handle in handles) ...[
        handle.left - childSize.width - _gap,
        handle.right + _gap,
      ],
    ].map((value) => value.clamp(minLeft, maxLeft));
    final tops = [
      top,
      minTop,
      maxTop,
      for (final handle in handles) ...[
        handle.top - childSize.height - _gap,
        handle.bottom + _gap,
      ],
    ].map((value) => value.clamp(minTop, maxTop));
    final candidates =
        [
          for (final x in lefts)
            for (final y in tops)
              if (clear(Offset(x, y))) Offset(x, y),
        ]..sort(
          (a, b) =>
              (a - preferred).distance.compareTo((b - preferred).distance),
        );
    return candidates.isEmpty ? preferred : candidates.first;
  }

  @override
  bool shouldRelayout(_SelectionActionsLayout oldDelegate) =>
      target != oldDelegate.target ||
      bounds != oldDelegate.bounds ||
      !listEquals(handles, oldDelegate.handles);
}

class _ReachableSelectableSurface extends StatelessWidget {
  const _ReachableSelectableSurface({
    required this.contentKey,
    required this.onContentGeometryChanged,
    required this.presentationKey,
    required this.document,
    required this.surface,
    required this.image,
    required this.epubPage,
    required this.model,
    required this.dispatch,
  });

  /// The rendered content box, used to map the selected range into the
  /// overlay's coordinate space.
  final Key contentKey;

  /// Called after the content box's laid-out size changes, so the overlay can
  /// re-read the geometry it positions itself from.
  final VoidCallback onContentGeometryChanged;
  final Key presentationKey;
  final FlutterDocumentSummary document;
  final FlutterSelectionSurface surface;
  final ui.Image? image;

  /// The Dart-engine page window whose slices are painted, or null when the
  /// surface is the retained renderer's raster.
  final ReaderEpubPage? epubPage;
  final ReaderModel model;
  final void Function(ReaderMessage) dispatch;

  @override
  Widget build(BuildContext context) {
    final fit = _readerFit(model);
    return LayoutBuilder(
      builder: (context, constraints) {
        Widget gestures(
          Size contentSize,
          Widget Function(ScrollController, ScrollController) builder,
        ) => _ReaderPageGestures(
          model: model,
          dispatch: dispatch,
          pdfScrollScale: document.format.fixedPages && fit != BoxFit.contain
              ? model.layout.scale *
                    (fit == BoxFit.fitWidth
                        ? constraints.maxWidth / surface.width
                        : 1)
              : null,
          // The zoom of the page as shown: its installed layout's, which a
          // failed request does not replace.
          fittedZoom: document.format.fixedPages
              ? model.layout.scale *
                    SurfaceTransform.create(
                      fit,
                      Size(surface.width, surface.height),
                      constraints.biggest,
                    ).scaleX
              : null,
          viewport: constraints.biggest,
          contentSize: document.format.fixedPages ? contentSize : null,
          pageRect: document.format.fixedPages
              ? SurfaceTransform.create(
                  fit,
                  Size(surface.width, surface.height),
                  contentSize,
                ).destination
              : null,
          builder: builder,
        );
        Widget content(Size size) => KeyedSubtree(
          key: contentKey,
          child: SizedBox.fromSize(
            size: size,
            child: _ContentSizeProbe(
              // Inside the sized box, so the probe observes the content's own
              // tight, finite size rather than the scroll view's unbounded
              // constraints.
              onSizeChanged: onContentGeometryChanged,
              child: _SelectableSurface(
                key: ValueKey((
                  model.generation,
                  model.unit,
                  epubPage?.pageIndex,
                )),
                surface: surface,
                image: image,
                epubPage: epubPage,
                model: model,
                fit: fit,
                dispatch: dispatch,
              ),
            ),
          ),
        );
        final continuousPage = model.continuousPresentation ? epubPage : null;
        if (continuousPage != null) {
          // A continuous chapter is one page as tall as the chapter: the view
          // scrolls it, and starts at the location the page was requested for.
          return KeyedSubtree(
            key: presentationKey,
            child: _ContinuousEpubScroll(
              key: ValueKey(
                'reader-vertical-scroll-${model.generation}-${model.unit}',
              ),
              page: continuousPage,
              generation: model.generation,
              revealRevision: model.locationRequestRevision,
              dispatch: dispatch,
              child: content(
                Size(
                  constraints.maxWidth,
                  math.max(constraints.maxHeight, surface.height),
                ),
              ),
            ),
          );
        }
        if (document.format == FlutterBookFormat.epub ||
            fit == BoxFit.contain) {
          return KeyedSubtree(
            key: presentationKey,
            child: gestures(
              constraints.biggest,
              (_, _) => content(constraints.biggest),
            ),
          );
        }
        final natural = fit == BoxFit.fitWidth
            ? Size(
                constraints.maxWidth,
                constraints.maxWidth * surface.height / surface.width,
              )
            : Size(surface.width, surface.height);
        final reachable = Size(
          math.max(constraints.maxWidth, natural.width),
          math.max(constraints.maxHeight, natural.height),
        );
        return KeyedSubtree(
          key: presentationKey,
          child: gestures(reachable, (horizontal, vertical) {
            final scrolled = SingleChildScrollView(
              key: ValueKey(
                'reader-vertical-scroll-${model.generation}-${model.unit}',
              ),
              controller: vertical,
              child: content(reachable),
            );
            if (fit == BoxFit.fitWidth) return scrolled;
            return SingleChildScrollView(
              key: ValueKey(
                'reader-horizontal-scroll-${model.generation}-${model.unit}',
              ),
              controller: horizontal,
              scrollDirection: Axis.horizontal,
              child: scrolled,
            );
          }),
        );
      },
    );
  }
}

/// Touch page turns and PDF zoom share a recognizer, so a pinch cannot also
/// turn a page. The same recognizer pans enlarged PDFs, leaving scroll views
/// to handle wheel/trackpad input without competing for touch pinches.
class _ReaderPageGestures extends StatefulWidget {
  const _ReaderPageGestures({
    super.key,
    required this.model,
    required this.dispatch,
    required this.fittedZoom,
    required this.builder,
    this.columnsScreen,
    this.pdfScrollScale,
    this.viewport,
    this.contentSize,
    this.pageRect,
  });

  final ReaderModel model;
  final void Function(ReaderMessage) dispatch;
  final double? fittedZoom;

  /// The size of the view, of the scrolled content, and where the page is
  /// painted in that content.
  /// A pinch keeps the point of the page under the fingers in place.
  final Size? viewport;
  final Size? contentSize;
  final Rect? pageRect;
  final PdfStripScreen? columnsScreen;
  final double? pdfScrollScale;
  final Widget Function(ScrollController, ScrollController) builder;

  @override
  State<_ReaderPageGestures> createState() => _ReaderPageGesturesState();
}

class _ReaderPageGesturesState extends State<_ReaderPageGestures> {
  final _horizontal = _SettlingScrollController();
  final _vertical = _SettlingScrollController();
  final Map<int, Offset> _pointers = {};
  Offset _distance = Offset.zero;
  Offset _origin = Offset.zero;
  VelocityTracker? _velocity;
  (int, int, int?)? _startedPage;
  double _startZoom = 1;
  double _startSpan = 1;
  double _previewScale = 1;

  /// Where the second finger joined the pinch, which its preview scales
  /// about.
  Offset _focal = Offset.zero;

  /// A committed pinch, held with its preview until the page is laid out at
  /// the zoom it asked for: the page point under the fingers as a fraction of
  /// the page, the page it was on, that zoom, and the layout error showing
  /// when it was asked.
  ({
    Offset focal,
    Offset fraction,
    (int, int, int?) page,
    double zoom,
    String? error,
  })?
  _zoomAnchor;

  /// Whether this frame's layout placed a settled pinch, whose place is then
  /// saved rather than the saved place restored.
  bool _settled = false;
  PdfStripPiece? _columnsZoomPiece;
  bool get _canZoom => widget.fittedZoom != null || _columnsZoomPiece != null;
  bool _multiTouch = false;
  bool _cancelled = false;
  bool _revealing = false;
  bool _pannedColumns = false;

  @override
  void initState() {
    super.initState();
    _horizontal.addListener(_pdfScrolled);
    _vertical.addListener(_pdfScrolled);
    _revealPdfPlace();
  }

  void _pdfScrolled() {
    if (_revealing) return;
    final screen = widget.columnsScreen;
    if ((screen?.strip != null || screen?.continuous == true) &&
        _horizontal.hasClients &&
        _vertical.hasClients) {
      widget.dispatch(
        ReaderColumnsViewportChanged(
          screen!,
          Rect.fromLTWH(
            _horizontal.offset,
            _vertical.offset,
            _horizontal.position.viewportDimension,
            _vertical.position.viewportDimension,
          ),
        ),
      );
      return;
    }
    final scale = widget.pdfScrollScale;
    if (scale == null || !_vertical.hasClients) return;
    widget.dispatch(
      ReaderPdfViewportChanged(
        widget.model.generation,
        widget.model.locationRequestRevision,
        _vertical.offset / scale,
      ),
    );
  }

  void _revealPdfPlace() {
    final screen = widget.columnsScreen;
    final detail = screen?.strip != null;
    final continuous = screen?.continuous == true;
    if (!detail && !continuous && widget.pdfScrollScale == null ||
        widget.model.relayoutBusy) {
      return;
    }
    final generation = widget.model.generation;
    final revision = widget.model.locationRequestRevision;
    // Do not durably report origin or a half-restored two-axis viewport.
    _revealing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.model.generation != generation ||
          widget.model.locationRequestRevision != revision ||
          widget.model.relayoutBusy ||
          !_vertical.hasClients ||
          (detail || continuous
              ? !identical(screen, widget.columnsScreen) ||
                    !_horizontal.hasClients
              : widget.pdfScrollScale == null)) {
        // An aborted reveal must not keep suppressing scroll reports; the
        // next busy-to-idle transition re-attempts it through didUpdateWidget.
        _revealing = false;
        return;
      }
      if (continuous) {
        _vertical.jumpTo(
          screen!.viewportTop.clamp(0.0, _vertical.position.maxScrollExtent),
        );
      } else if (detail) {
        final piece = screen!.pieces.single;
        final point = piece.fromPage(widget.model.pdfX!, widget.model.pdfY!);
        _horizontal.jumpTo(
          (point.x - _horizontal.position.viewportDimension / 2).clamp(
            0.0,
            _horizontal.position.maxScrollExtent,
          ),
        );
        _vertical.jumpTo(
          point.y.clamp(0.0, _vertical.position.maxScrollExtent),
        );
      } else {
        _vertical.jumpTo(
          ((widget.model.pdfY ?? 0) * widget.pdfScrollScale!).clamp(
            0.0,
            _vertical.position.maxScrollExtent,
          ),
        );
      }
      _revealing = false;
      if (detail || continuous) _pdfScrolled();
    });
  }

  /// Hold a committed pinch's preview, anchored at the page point under the
  /// fingers, until the page is laid out at [zoom].
  void _holdZoom(double zoom) {
    final rect = widget.pageRect;
    if (rect == null || rect.isEmpty) {
      setState(() => _previewScale = 1);
      return;
    }
    final point = _focal + _scroll - rect.topLeft;
    _zoomAnchor = (
      focal: _focal,
      fraction: Offset(point.dx / rect.width, point.dy / rect.height),
      page: _page,
      zoom: zoom,
      error: widget.model.relayoutError,
    );
    // A zoom the reader declines never shows in the model it renders.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _zoomAnchor != null && _updateHold()) setState(() {});
    });
  }

  Offset get _scroll => Offset(
    _horizontal.hasClients ? _horizontal.offset : 0,
    _vertical.hasClients ? _vertical.offset : 0,
  );

  /// Settle a held pinch once its zoom is laid out, or drop its preview when
  /// the page, the request or the layout went another way. True when the
  /// hold ended.
  bool _updateHold() {
    final anchor = _zoomAnchor;
    if (anchor == null) return false;
    final model = widget.model;
    final asked =
        model.typography.rasterFit == ReaderRasterFit.manual &&
        model.typography.rasterZoom == anchor.zoom;
    final failed =
        !model.relayoutBusy &&
        model.relayoutError != null &&
        !identical(model.relayoutError, anchor.error);
    if (anchor.page != _page || !asked || failed) {
      _zoomAnchor = null;
      _previewScale = 1;
      return true;
    }
    final installed =
        !model.relayoutBusy &&
        model.installedRasterFit == ReaderRasterFit.manual &&
        model.layout.scale == anchor.zoom;
    if (!installed) return false;
    _zoomAnchor = null;
    _previewScale = 1;
    final rect = widget.pageRect;
    final content = widget.contentSize;
    final view = widget.viewport;
    if (rect == null || content == null || view == null) return true;
    final wanted =
        rect.topLeft +
        Offset(
          anchor.fraction.dx * rect.width,
          anchor.fraction.dy * rect.height,
        ) -
        anchor.focal;
    // Placed while the zoomed page is laid out, so its first frame paints
    // there; an axis the page does not overflow stays centred.
    _horizontal.settleAt = wanted.dx;
    _vertical.settleAt = wanted.dy;
    _settled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _horizontal.settleAt = null;
      _vertical.settleAt = null;
      _settled = false;
      if (mounted) _pdfScrolled();
    });
    return true;
  }

  @override
  void dispose() {
    _horizontal.dispose();
    _vertical.dispose();
    super.dispose();
  }

  (int, int, int?) get _page => (
    widget.model.generation,
    widget.model.unit,
    widget.model.epubPage?.pageIndex,
  );

  bool get _enabled =>
      !widget.model.busy &&
      !widget.model.relayoutBusy &&
      !widget.model.relayoutPending &&
      widget.model.annotationOperations.isEmpty &&
      widget.model.selectionPhase == ReaderSelectionPhase.idle;

  @override
  void didUpdateWidget(_ReaderPageGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateHold();
    // A held pinch keeps its preview where it is, and a settled one has
    // placed the zoomed page itself.
    if (_zoomAnchor == null &&
        !_settled &&
        (oldWidget.model.locationRequestRevision !=
                widget.model.locationRequestRevision ||
            oldWidget.pdfScrollScale != widget.pdfScrollScale ||
            oldWidget.columnsScreen != widget.columnsScreen ||
            oldWidget.model.relayoutBusy && !widget.model.relayoutBusy)) {
      _revealPdfPlace();
    }
    if (_startedPage != _page && _zoomAnchor == null) {
      _startedPage = null;
      _previewScale = 1;
    }
  }

  void _finish() {
    final started = _startedPage;
    _startedPage = null;
    final model = widget.model;
    final scale = _previewScale;
    final turn = _ReaderTurnScope.of(context);
    final commits =
        started == _page &&
        _enabled &&
        !_cancelled &&
        _multiTouch &&
        _canZoom &&
        (scale - 1).abs() >= .03;
    // A pinch held for its layout keeps its preview whatever later touches
    // do.
    if (_zoomAnchor == null && (!commits || widget.columnsScreen != null)) {
      setState(() => _previewScale = 1);
    }
    if (started != _page || !_enabled || _cancelled) {
      turn?.release(complete: false);
      return;
    }
    if (_multiTouch) {
      turn?.release(complete: false);
      if (commits) {
        final screen = widget.columnsScreen;
        if (screen != null) {
          widget.dispatch(
            ReaderColumnsDetailRequested(
              screen,
              _columnsZoomPiece!,
              _startZoom * scale,
            ),
          );
        } else {
          // One clamped zoom for the hold and the request, so they agree
          // exactly at the limits.
          final zoom = (_startZoom * scale).clamp(.25, 5.0);
          _holdZoom(zoom);
          widget.dispatch(ReaderTypographyChanged(zoom: zoom));
        }
      }
      return;
    }
    if (_pannedColumns ||
        (widget.columnsScreen?.detailZoom ?? 1) > 1 ||
        model.continuousPresentation ||
        _readerFit(model) != BoxFit.contain ||
        _distance.dx.abs() < 18 ||
        _distance.dx.abs() < _distance.dy.abs() * 1.5) {
      turn?.release(complete: false);
      return;
    }
    final delta = (_distance.dx < 0 ? 1 : -1) * (model.rightToLeft ? -1 : 1);
    final total = model.document?.logicalUnitCount.toInt() ?? 0;
    if (_canStepPage(model, delta, total)) {
      final velocity = _velocity?.getVelocity().pixelsPerSecond.dx ?? 0;
      if (turn != null && !model.columnsPresentation) {
        turn.release(
          complete:
              turn.pastMidpoint ||
              (velocity.abs() >= 600 && velocity * _distance.dx > 0),
        );
      } else {
        widget.dispatch(pageStepMessage(model, delta));
      }
    } else {
      turn?.release(complete: false);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      if (event.kind != ui.PointerDeviceKind.touch) return;
      if (_pointers.isEmpty) {
        _cancelled = false;
        _multiTouch = false;
        _pannedColumns = false;
        _distance = Offset.zero;
        _origin = event.position;
        _velocity = VelocityTracker.withKind(event.kind)
          ..addPosition(event.timeStamp, event.position);
      }
      _pointers[event.pointer] = event.localPosition;
      if (_pointers.length == 2) {
        _startSpan = (_pointers.values.first - _pointers.values.last).distance;
        if (_zoomAnchor == null) {
          _focal = (_pointers.values.first + _pointers.values.last) / 2;
        }
      }
      _multiTouch |= _pointers.length > 1;
    },
    onPointerMove: (event) {
      if (_pointers.containsKey(event.pointer)) {
        _pointers[event.pointer] = event.localPosition;
        if (!_multiTouch) {
          _distance = event.position - _origin;
          _velocity?.addPosition(event.timeStamp, event.position);
        }
      }
    },
    onPointerUp: (event) {
      if (_pointers.remove(event.pointer) != null && _pointers.isEmpty) {
        _velocity?.addPosition(event.timeStamp, event.position);
        _finish();
      }
    },
    onPointerCancel: (event) {
      _pointers.remove(event.pointer);
      _cancelled = true;
      _startedPage = null;
      _ReaderTurnScope.of(context)?.release(complete: false);
      if (_zoomAnchor == null) setState(() => _previewScale = 1);
    },
    child: _scaleGestures(context),
  );

  Widget _scaleGestures(BuildContext context) => GestureDetector(
    supportedDevices: const {ui.PointerDeviceKind.touch},
    excludeFromSemantics: true,
    behavior: HitTestBehavior.opaque,
    onScaleStart: (details) {
      if (_startedPage != null) return;
      final screen = widget.columnsScreen;
      _columnsZoomPiece = null;
      if (screen != null) {
        // In detail, even a short figure's surrounding paper belongs to that
        // figure: a pinch on the blank area must still return to the strip.
        if (screen.strip != null) _columnsZoomPiece = screen.pieces.single;
        final point =
            details.localFocalPoint +
            Offset(
              _horizontal.hasClients ? _horizontal.offset : 0,
              _vertical.hasClients ? _vertical.offset : 0,
            );
        for (final piece in screen.pieces) {
          if (piece.zoomable &&
              Rect.fromLTWH(
                piece.left,
                piece.top,
                piece.width,
                piece.height,
              ).contains(point)) {
            _columnsZoomPiece = piece;
            break;
          }
        }
      }
      _startZoom = screen?.detailZoom ?? widget.fittedZoom ?? 1;
      _startedPage = _enabled && !_cancelled && _zoomAnchor == null
          ? _page
          : null;
    },
    onScaleUpdate: (details) {
      _multiTouch |= details.pointerCount > 1;
      final turn = _ReaderTurnScope.of(context);
      if (_multiTouch) {
        turn?.release(complete: false);
      } else if (_startedPage == _page &&
          _enabled &&
          !_pannedColumns &&
          !(widget.columnsScreen != null &&
              _horizontal.hasClients &&
              _horizontal.position.maxScrollExtent > 0) &&
          !widget.model.continuousPresentation &&
          _readerFit(widget.model) == BoxFit.contain &&
          _distance.dx.abs() >= 18 &&
          _distance.dx.abs() >= _distance.dy.abs() * 1.5) {
        turn?.drag(_distance.dx);
      }
      if (!_multiTouch &&
          _zoomAnchor == null &&
          (widget.fittedZoom != null || widget.columnsScreen != null) &&
          _enabled) {
        for (final (controller, delta) in [
          (_horizontal, details.focalPointDelta.dx),
          (_vertical, details.focalPointDelta.dy),
        ]) {
          if (!controller.hasClients) continue;
          final position = controller.position;
          final target = (position.pixels - delta).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          );
          // Revealing overflow is not also a page turn. A fresh outward swipe
          // at the edge can still advance, including after a tiny overhang.
          if (widget.columnsScreen != null &&
              controller == _horizontal &&
              target != position.pixels) {
            _pannedColumns = true;
          }
          controller.jumpTo(target);
        }
      }
      if (_pointers.length == 2 &&
          _startSpan > 0 &&
          _canZoom &&
          _startedPage == _page &&
          _enabled) {
        final scale =
            (_pointers.values.first - _pointers.values.last).distance /
            _startSpan;
        setState(
          () => _previewScale =
              (_startZoom * scale).clamp(
                widget.columnsScreen == null ? .25 : 1,
                5,
              ) /
              _startZoom,
        );
      }
    },
    onScaleEnd: (details) {
      if (_multiTouch || _cancelled || !_enabled) return;
      for (final (controller, velocity) in [
        (_horizontal, details.velocity.pixelsPerSecond.dx),
        (_vertical, details.velocity.pixelsPerSecond.dy),
      ]) {
        if (controller.hasClients) {
          (controller.position as ScrollPositionWithSingleContext).goBallistic(
            -velocity,
          );
        }
      }
    },
    child: ClipRect(
      clipBehavior: _previewScale == 1 ? Clip.none : Clip.hardEdge,
      child: Transform.scale(
        // Columns detail adopts freshly clipped PDF pixels after the pinch;
        // it never magnifies the old strip bitmap, even as a preview. A page
        // grows about the point between the fingers.
        scale: widget.columnsScreen == null ? _previewScale : 1,
        alignment: Alignment.topLeft,
        origin: _focal,
        child: ScrollConfiguration(
          // Only the inner PDF owner pans its scroll controllers itself.
          // A furniture fallback must preserve descendant touch scrolling.
          behavior: widget.fittedZoom == null && widget.columnsScreen == null
              ? ScrollConfiguration.of(context)
              : ScrollConfiguration.of(context).copyWith(
                  scrollbars: widget.columnsScreen?.continuous == true
                      ? false
                      : null,
                  dragDevices: {...ScrollConfiguration.of(context).dragDevices}
                    ..remove(ui.PointerDeviceKind.touch),
                ),
          child: widget.builder(_horizontal, _vertical),
        ),
      ),
    ),
  );
}

/// A scroll controller whose next layout can start at [settleAt]: the
/// offset is applied while the content is laid out, so the first frame of
/// new content already paints there.
final class _SettlingScrollController extends ScrollController {
  double? settleAt;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _SettlingScrollPosition(
    this,
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

final class _SettlingScrollPosition extends ScrollPositionWithSingleContext {
  _SettlingScrollPosition(
    this._owner, {
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  final _SettlingScrollController _owner;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (_owner.settleAt case final target?) {
      _owner.settleAt = null;
      correctPixels(target.clamp(minScrollExtent, maxScrollExtent));
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// Scrolls a continuous EPUB chapter, and brings the location each explicit
/// request was for into view.
///
/// Every location request (an open, a chapter change, a Contents entry, a
/// bookmark, a search hit, a link) advances [revealRevision], and its page's
/// target line is scrolled to the top of the view — the chapter start
/// included, and the same location again after the reader scrolled away. A
/// passive relayout (a resize, a height refresh) installs a page with the same
/// revision and keeps the scroll offset the reader has.
///
/// The page lays out only a window of the chapter: the view reports the region
/// it shows, and the controller moves the window toward it. When a new window
/// measures nodes above the viewport, the content the reader sees moves in the
/// column; the view scrolls by the same amount so it stays in place.
class _ContinuousEpubScroll extends StatefulWidget {
  const _ContinuousEpubScroll({
    super.key,
    required this.page,
    required this.generation,
    required this.revealRevision,
    required this.dispatch,
    required this.child,
  });

  final ReaderEpubPage page;
  final int generation;

  /// The model's [ReaderModel.locationRequestRevision] [page] answers.
  final int revealRevision;
  final void Function(ReaderMessage) dispatch;
  final Widget child;

  @override
  State<_ContinuousEpubScroll> createState() => _ContinuousEpubScrollState();
}

class _ContinuousEpubScrollState extends State<_ContinuousEpubScroll> {
  final ScrollController _scroll = ScrollController();

  /// The revision whose target has been revealed; the view reports what it
  /// shows only for it.
  int? _revealed;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_report);
    _revealTarget();
  }

  @override
  void didUpdateWidget(_ContinuousEpubScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revealRevision != oldWidget.revealRevision) {
      _revealTarget();
      return;
    }
    final before = oldWidget.page.window;
    final after = widget.page.window;
    if (before == null ||
        after == null ||
        identical(before, after) ||
        !_scroll.hasClients ||
        before.nodeTops.length != after.nodeTops.length) {
      return;
    }
    // What the reader sees keeps its place ([continuousCorrectedTop]): a
    // correction, not a scroll, so the new extent is applied at the next
    // layout, in the same frame the new window paints.
    final position = _scroll.position;
    final shift =
        continuousCorrectedTop(
          before,
          after,
          position.pixels - kEpubPageMargin,
        ) -
        (position.pixels - kEpubPageMargin);
    if (shift != 0) position.correctBy(shift);
    // The controller moves the window toward what the view shows now.
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
  }

  /// Reports the region the view shows, in the page's coordinates.
  void _report() {
    if (!mounted || !_scroll.hasClients || _revealed != widget.revealRevision) {
      return;
    }
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    widget.dispatch(
      ReaderContinuousViewportChanged(
        generation: widget.generation,
        revision: widget.revealRevision,
        top: position.pixels,
        bottom: position.pixels + position.viewportDimension,
        window: widget.page.window,
      ),
    );
  }

  void _revealTarget() {
    final revision = widget.revealRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // A newer request scheduled its own reveal: this one is superseded and
      // must not move the view back. A passive relayout in between keeps the
      // revision, so the target is read from the page installed now.
      if (!mounted ||
          !_scroll.hasClients ||
          widget.revealRevision != revision) {
        return;
      }
      final page = widget.page;
      // The chapter start is a target like any other: it scrolls to the top.
      final top = page.targetScalar <= 0
          ? 0.0
          : (_continuousTargetTop(page) ?? kEpubPageMargin) - kEpubPageMargin;
      final position = _scroll.position;
      _revealed = revision;
      _scroll.jumpTo(
        top.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      // A jump to the offset the view already has notifies nothing.
      _report();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SingleChildScrollView(controller: _scroll, child: widget.child);
}

/// The top, in page coordinates, of the line holding [page]'s target scalar
/// (the first caret at or after it in the target's node), or of the target's
/// node when it has no such line (an image, a rule); null when the page has
/// no target node.
double? _continuousTargetTop(ReaderEpubPage page) {
  final window = page.window;
  final node = window?.targetNode;
  if (window == null || node == null || node >= window.nodeTops.length - 1) {
    return null;
  }
  final nodeTop = window.nodeTops[node] + kEpubPageMargin;
  final nodeEnd = window.nodeTops[node + 1] + kEpubPageMargin;
  final target = BigInt.from(page.targetScalar);
  FlutterSelectionEndpoint? best;
  for (final endpoint in page.surface.endpoints) {
    if (endpoint.offset < target || endpoint.rect.top >= nodeEnd) continue;
    if (best == null || endpoint.offset < best.offset) best = endpoint;
  }
  return best?.rect.top ?? nodeTop;
}

/// Reports the content box's laid-out size after it changes.
///
/// The action overlay positions itself from the content box's rendered
/// transform, and a size change (a resize, a new fit) does not necessarily
/// rebuild the document view: the probe schedules a post-layout notification so
/// the overlay re-reads the geometry instead of keeping a stale target.
class _ContentSizeProbe extends StatefulWidget {
  const _ContentSizeProbe({required this.onSizeChanged, required this.child});

  final VoidCallback onSizeChanged;
  final Widget child;

  @override
  State<_ContentSizeProbe> createState() => _ContentSizeProbeState();
}

class _ContentSizeProbeState extends State<_ContentSizeProbe> {
  Size? _reported;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (_reported != size) {
        _reported = size;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onSizeChanged();
        });
      }
      return widget.child;
    },
  );
}

/// Paints one Dart-engine page window's slices.
///
/// The painters are the measured ones the page's own selection surface was
/// built from, so what is painted and what a pointer addresses cannot drift.
class ReaderEpubPageContentPainter extends CustomPainter {
  const ReaderEpubPageContentPainter({required this.page, required this.fit});

  final ReaderEpubPage page;
  final BoxFit fit;

  @override
  void paint(Canvas canvas, Size size) {
    final source = Rect.fromLTWH(
      0,
      0,
      page.box.size.width,
      page.box.size.height,
    );
    final transform = SurfaceTransform.create(fit, source.size, size);
    canvas.save();
    transform.apply(canvas);
    canvas.drawRect(source, Paint()..color = page.palette.background);
    paintPageSlices(canvas, page.page, page.palette, page.box);
    if ((page.facing, page.facingBox) case (final facing?, final box?)) {
      paintPageSlices(canvas, facing, page.palette, box);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReaderEpubPageContentPainter oldDelegate) =>
      oldDelegate.page != page || oldDelegate.fit != fit;
}

class _SelectableSurface extends StatefulWidget {
  const _SelectableSurface({
    super.key,
    required this.surface,
    required this.image,
    required this.epubPage,
    required this.model,
    required this.fit,
    required this.dispatch,
    this.paintContent = true,
  });

  final FlutterSelectionSurface surface;
  final ui.Image? image;

  /// The Dart-engine page window to paint, or null for the retained raster.
  final ReaderEpubPage? epubPage;
  final ReaderModel model;
  final BoxFit fit;
  final void Function(ReaderMessage) dispatch;
  final bool paintContent;

  @override
  State<_SelectableSurface> createState() => _SelectableSurfaceState();
}

class _SelectableSurfaceState extends State<_SelectableSurface> {
  /// Movement past this many logical pixels turns a press into a drag.
  ///
  /// A press that never travels further is a tap. Objects and turn zones
  /// resolve before painted links; a drag selects and never activates a link.
  static const double _tapSlop = 6;
  Offset _doubleTap = Offset.zero;

  int? _touchPointer;

  /// The handle being dragged: its pointer, where it went down, and the
  /// caret it picked up, all in the surface's local coordinates.
  ({int pointer, Offset origin, Offset caret})? _handleDrag;

  bool get _handlesShown {
    final phase = widget.model.selectionPhase;
    return (widget.model.selectionTouch ??
            switch (defaultTargetPlatform) {
              TargetPlatform.iOS || TargetPlatform.android => true,
              _ => false,
            }) &&
        (phase == ReaderSelectionPhase.selecting ||
            phase == ReaderSelectionPhase.selected) &&
        widget.model.anchor != null &&
        widget.model.focus != null &&
        widget.model.anchor != widget.model.focus;
  }

  /// The pointer that may still become a tap, and where it went down.
  int? _tapPointer;
  Offset? _tapOrigin;
  Offset? _tapOriginGlobal;
  bool _tapDismissesSelection = false;
  final Set<int> _tapPointers = {};

  /// Starts a tap candidate for a primary press.
  void _beginTapCandidate(PointerDownEvent event) {
    _tapPointers.add(event.pointer);
    if (_tapPointers.length > 1) {
      _clearTapCandidate();
      return;
    }
    final primary =
        event.kind != ui.PointerDeviceKind.mouse || (event.buttons & 1) != 0;
    if (!primary) return;
    _tapPointer = event.pointer;
    _tapOrigin = event.localPosition;
    _tapOriginGlobal = event.position;
    _tapDismissesSelection =
        widget.model.selectionPhase == ReaderSelectionPhase.selected;
  }

  /// Drops the candidate once the press travels past [_tapSlop].
  void _moveTapCandidate(PointerMoveEvent event) {
    if (_tapPointer != event.pointer) return;
    final origin = _tapOrigin;
    if (origin == null || (event.localPosition - origin).distance > _tapSlop) {
      _tapPointer = null;
      _tapOrigin = null;
      _tapOriginGlobal = null;
    }
  }

  void _cancelTapCandidate(int pointer) {
    if (_tapPointer == pointer) _clearTapCandidate();
  }

  void _clearTapCandidate() {
    _tapPointer = null;
    _tapOrigin = null;
    _tapOriginGlobal = null;
  }

  /// Resolves a tap on a turn zone, figure's paper or painted link.
  ///
  /// EPUB uses its painted link geometry; PDF defers annotation lookup to the
  /// controller, which owns classification and destination resolution.
  void _endTapCandidate(TapUpDetails details, SurfaceTransform transform) {
    final position = details.localPosition;
    final origin = _tapOrigin;
    final originGlobal = _tapOriginGlobal;
    final isTap =
        _tapPointer != null &&
        origin != null &&
        (position - origin).distance <= _tapSlop;
    _tapPointer = null;
    _tapOrigin = null;
    _tapOriginGlobal = null;
    // A handle being dragged owns the selection; a tap elsewhere leaves it.
    if (!isTap || _handleDrag != null) return;
    // A touch tap anywhere on the page leaves a finished selection, as Esc
    // does; the capsule has no Cancel. (A mouse press already cancels on
    // pointer down.) It neither follows a link nor turns the page.
    if (details.kind != ui.PointerDeviceKind.mouse && _tapDismissesSelection) {
      widget.dispatch(const ReaderSelectionCancelled());
      return;
    }
    // Keyboard selection may have started while this single tap waited for
    // a possible second tap. It must not dismiss or navigate that selection.
    if (widget.model.selectionPhase != ReaderSelectionPhase.idle) return;
    // On a PDF or comic, a touch tap's zone is where the finger went down,
    // where double-tap zoom was admitted or refused, so a tap that drifts
    // across a zone edge is not routed one way at down and the other at up.
    // EPUB and pointer clicks keep the lift point.
    final fixedTouch =
        (widget.model.document?.format.fixedPages ?? false) &&
        details.kind == ui.PointerDeviceKind.touch;
    final pageTap = _ReaderPageTapScope.tap(
      context,
      fixedTouch && originGlobal != null
          ? originGlobal
          : details.globalPosition,
      details.kind,
    );
    final source = transform.toSource(position);
    // On touch, the outer quarters are navigation even over a reference.
    // Keep the middle half and pointer clicks available for following links.
    if (pageTap != null && readerTapTurns(widget.model, pageTap)) {
      widget.dispatch(pageTap);
      return;
    }
    final screen = widget.model.pdfColumns;
    if (pageTap != null &&
        pageTap.touch &&
        screen != null &&
        screen.strip == null) {
      for (final piece in screen.pieces) {
        if (piece.kind == PdfRegionKind.figure &&
            Rect.fromLTWH(
              piece.left,
              piece.top,
              piece.width,
              piece.height,
            ).contains(source)) {
          // Even an all-figure screen needs a middle single tap for chrome.
          // Inspection belongs to double tap or pinch, not ordinary page taps.
          widget.dispatch(pageTap);
          return;
        }
      }
    }
    final page = widget.epubPage;
    if (page == null) {
      if (widget.model.document?.format.fixedPages ?? false) {
        widget.dispatch(
          ReaderPdfLinkTapped(source.dx, source.dy, pageTap: pageTap),
        );
      }
      return;
    }
    final link =
        pageLinkAt(page.page, page.box, source) ??
        switch ((page.facing, page.facingBox)) {
          (final facing?, final box?) => pageLinkAt(facing, box, source),
          _ => null,
        };
    if (link != null) {
      widget.dispatch(ReaderLinkActivated(link.href, label: link.label));
    } else if (pageTap != null) {
      widget.dispatch(pageTap);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final transform = SurfaceTransform.create(
          widget.fit,
          Size(widget.surface.width, widget.surface.height),
          constraints.biggest,
        );
        FlutterSelectionEndpoint? endpoint(
          Offset position, {
          bool nearest = false,
        }) {
          if (!nearest && !transform.destination.contains(position)) {
            return null;
          }
          final source = transform.toSource(position, clamp: nearest);
          for (final endpoint in widget.surface.endpoints) {
            final rect = endpoint.rect;
            if (Rect.fromLTRB(
              rect.left,
              rect.top,
              rect.right,
              rect.bottom,
            ).contains(source)) {
              return endpoint;
            }
          }
          if (!nearest || widget.surface.endpoints.isEmpty) return null;
          FlutterSelectionEndpoint? closest;
          double? distance;
          for (final endpoint in widget.surface.endpoints) {
            final rect = endpoint.rect;
            final dx = source.dx.clamp(rect.left, rect.right) - source.dx;
            final dy = source.dy.clamp(rect.top, rect.bottom) - source.dy;
            final candidate = dx * dx + dy * dy;
            if (distance == null || candidate < distance) {
              closest = endpoint;
              distance = candidate;
            }
          }
          return closest;
        }

        final epubPage = widget.epubPage;
        final pdfPageShadow =
            epubPage == null &&
            (widget.model.document?.format.fixedPages ?? false) &&
            ShellLayout.forWidth(MediaQuery.sizeOf(context).width) !=
                ShellLayout.phone;
        final contentPainter = epubPage == null
            ? _PageContentPainter(
                image: widget.image,
                surface: widget.surface,
                backgroundColor: pageColors(
                  widget.model.typography.theme,
                ).background,
                foregroundColor: pageColors(
                  widget.model.typography.theme,
                ).foreground,
                recolorImage:
                    widget.model.document?.format == FlutterBookFormat.epub,
                fit: widget.fit,
              )
            : ReaderEpubPageContentPainter(page: epubPage, fit: widget.fit);
        final page = Listener(
          key: const ValueKey('reader-selection-surface'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            _beginTapCandidate(event);
            if (event.kind == ui.PointerDeviceKind.touch) {
              _touchPointer ??= event.pointer;
              return;
            }
            final primary =
                event.kind != ui.PointerDeviceKind.mouse ||
                (event.buttons & 1) != 0;
            if (!primary) return;
            final value = endpoint(event.localPosition);
            if (value == null) {
              widget.dispatch(
                ReaderSelectionPointerPressedOutside(event.pointer),
              );
            } else {
              final source = transform.toSource(event.localPosition);
              widget.dispatch(
                ReaderSelectionPointerStarted(
                  event.pointer,
                  value.offset.toInt(),
                  rangeStart: value.rangeStart.toInt(),
                  rangeEnd: value.rangeEnd.toInt(),
                  x: source.dx,
                  y: source.dy,
                  touch:
                      event.kind == ui.PointerDeviceKind.stylus ||
                      event.kind == ui.PointerDeviceKind.invertedStylus,
                ),
              );
            }
          },
          onPointerMove: (event) {
            _moveTapCandidate(event);
            if (event.kind == ui.PointerDeviceKind.touch) return;
            final value = endpoint(event.localPosition, nearest: true);
            if (value != null) {
              final source = transform.toSource(
                event.localPosition,
                clamp: true,
              );
              widget.dispatch(
                ReaderSelectionPointerMoved(
                  event.pointer,
                  value.offset.toInt(),
                  x: source.dx,
                  y: source.dy,
                ),
              );
            }
          },
          onPointerUp: (event) {
            _tapPointers.remove(event.pointer);
            if (event.kind != ui.PointerDeviceKind.touch) {
              widget.dispatch(ReaderSelectionPointerEnded(event.pointer));
            }
          },
          onPointerCancel: (event) {
            _tapPointers.remove(event.pointer);
            _cancelTapCandidate(event.pointer);
            if (event.kind != ui.PointerDeviceKind.touch ||
                _touchPointer == event.pointer) {
              widget.dispatch(ReaderSelectionPointerCancelled(event.pointer));
            }
            if (_touchPointer == event.pointer) _touchPointer = null;
          },
          child: RawGestureDetector(
            gestures: {
              _ReaderPdfDoubleTap:
                  GestureRecognizerFactoryWithHandlers<_ReaderPdfDoubleTap>(
                    () => _ReaderPdfDoubleTap(
                      supportedDevices: const {ui.PointerDeviceKind.touch},
                    ),
                    (recognizer) => recognizer
                      ..enabled = (event) {
                        final model = widget.model;
                        if (!(model.document?.format.fixedPages ?? false) ||
                            model.selectionPhase != ReaderSelectionPhase.idle) {
                          return false;
                        }
                        // A tap that turns the page turns it at once, so quick
                        // taps on an edge turn as many pages. Double-tap zoom
                        // stays with the middle of the page.
                        final pageTap = _ReaderPageTapScope.tap(
                          context,
                          event.position,
                          event.kind,
                        );
                        return pageTap == null ||
                            !readerTapTurns(model, pageTap);
                      }
                      ..onDoubleTapDown = (details) {
                        _doubleTap = transform.toSource(details.localPosition);
                      }
                      ..onDoubleTap = () => widget.dispatch(
                        ReaderPdfDoubleTapped(_doubleTap.dx, _doubleTap.dy),
                      ),
                  ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // The document semantics owns its guarded selection action. A
              // coordinate-based link tap is not a document-wide a11y action.
              excludeFromSemantics: true,
              // Let the gesture arena distinguish a tap from PDF double-tap
              // zoom, a pinch, a page swipe, and a long-press selection first.
              onTapUp: (details) => _endTapCandidate(details, transform),
              onTapCancel: _clearTapCandidate,
              onLongPressStart: (details) {
                // A long press is a selection gesture, never a link tap.
                _clearTapCandidate();
                final pointer = _touchPointer;
                final value = endpoint(details.localPosition);
                if (pointer == null || value == null) return;
                final source = transform.toSource(details.localPosition);
                widget.dispatch(
                  ReaderSelectionPointerStarted(
                    pointer,
                    value.offset.toInt(),
                    rangeStart: value.rangeStart.toInt(),
                    rangeEnd: value.rangeEnd.toInt(),
                    x: source.dx,
                    y: source.dy,
                    touch: true,
                  ),
                );
              },
              onLongPressMoveUpdate: (details) {
                final pointer = _touchPointer;
                final value = endpoint(details.localPosition, nearest: true);
                if (pointer == null || value == null) return;
                final source = transform.toSource(
                  details.localPosition,
                  clamp: true,
                );
                widget.dispatch(
                  ReaderSelectionPointerMoved(
                    pointer,
                    value.offset.toInt(),
                    x: source.dx,
                    y: source.dy,
                  ),
                );
              },
              onLongPressEnd: (_) {
                final pointer = _touchPointer;
                if (pointer != null) {
                  widget.dispatch(ReaderSelectionPointerEnded(pointer));
                }
                _touchPointer = null;
              },
              onLongPressCancel: () {
                final pointer = _touchPointer;
                if (pointer != null) {
                  widget.dispatch(ReaderSelectionPointerCancelled(pointer));
                }
                _touchPointer = null;
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // A PDF page lies on the stage like the EPUB page's paper,
                  // with `shadow-page` under the raster; a phone page is
                  // full-bleed and has none.
                  if (pdfPageShadow && widget.paintContent)
                    Positioned.fromRect(
                      rect: transform.destination,
                      child: DecoratedBox(
                        key: const ValueKey('reader-pdf-page-shadow'),
                        decoration: BoxDecoration(
                          boxShadow: _readerPageShadow(
                            ShellPalette.of(context),
                          ),
                        ),
                      ),
                    ),
                  if (widget.paintContent)
                    RepaintBoundary(
                      key: const ValueKey('reader-page-paint'),
                      child: KeyedSubtree(
                        key: ValueKey('reader-fit-${widget.fit.name}'),
                        child: CustomPaint(painter: contentPainter),
                      ),
                    ),
                  CustomPaint(
                    painter: PagePainter(
                      image: widget.image,
                      surface: widget.surface,
                      backgroundColor: pageColors(
                        widget.model.typography.theme,
                      ).background,
                      foregroundColor: pageColors(
                        widget.model.typography.theme,
                      ).foreground,
                      recolorImage:
                          widget.model.document?.format ==
                          FlutterBookFormat.epub,
                      fit: widget.fit,
                      anchor: widget.model.anchor,
                      focus: widget.model.focus,
                      savedSelections: widget.model.savedSelections,
                      annotations: widget.model.annotations
                          .where(
                            (item) =>
                                item.unit.toInt() == widget.model.unit ||
                                item.unit.toInt() ==
                                    widget.model.pdfSpread?.facingUnit ||
                                widget.model.columnsPresentation,
                          )
                          .toList(growable: false),
                      currentUnit: widget.model.unit,
                      spread: widget.model.pdfSpread,
                      columns: widget.model.pdfColumns,
                      paintContent: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        // The page keeps its place in this stack whether or not handles
        // show, so a long press that makes a range keeps its recognizers.
        final handles = _handlesShown;
        final anchor = widget.model.anchor;
        final focus = widget.model.focus;
        final carets = !handles || anchor == null || focus == null
            ? (start: null, end: null)
            : _selectionHandleCarets(
                widget.surface,
                math.min(anchor, focus),
                math.max(anchor, focus),
              );
        _HandleCaret? shown(_HandleCaret? caret) => caret == null
            ? null
            : (
                from: transform.toDestination(caret.from),
                to: transform.toDestination(caret.to),
              );
        final startHandle = shown(carets.start);
        final endHandle = shown(carets.end);
        Widget handleTarget(_HandleCaret caret, {required bool end}) {
          final target = Rect.fromCenter(
            center: _handleKnob(caret, end: end),
            width: ShosaiTokens.sizeTouchTarget,
            height: ShosaiTokens.sizeTouchTarget,
          );
          return Positioned.fromRect(
            key: ValueKey(
              'reader-selection-handle-slot-${end ? 'end' : 'start'}',
            ),
            rect: target,
            child: RawGestureDetector(
              key: ValueKey('reader-selection-handle-${end ? 'end' : 'start'}'),
              behavior: HitTestBehavior.opaque,
              // The screen reader selects through the surface's own actions.
              excludeFromSemantics: true,
              // A press on a handle is the handle's: it neither turns the
              // page, scrolls, zooms nor dismisses the selection.
              gestures: {
                EagerGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      EagerGestureRecognizer
                    >(EagerGestureRecognizer.new, (_) {}),
              },
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) {
                  if (_handleDrag != null) return;
                  // Only the primary button drags a handle, as on the page.
                  if (event.kind == ui.PointerDeviceKind.mouse &&
                      (event.buttons & 1) == 0) {
                    return;
                  }
                  // Close handles' targets overlap and the later one is hit
                  // first: a press inside both takes the nearer knob.
                  final at = target.topLeft + event.localPosition;
                  final other = end ? startHandle : endHandle;
                  final otherKnob = other == null
                      ? null
                      : _handleKnob(other, end: !end);
                  final takesOther =
                      otherKnob != null &&
                      Rect.fromCenter(
                        center: otherKnob,
                        width: ShosaiTokens.sizeTouchTarget,
                        height: ShosaiTokens.sizeTouchTarget,
                      ).contains(at) &&
                      (otherKnob - at).distance <
                          (_handleKnob(caret, end: end) - at).distance;
                  final picked = takesOther ? other! : caret;
                  // A press waiting on the page to become a tap must not
                  // dismiss the range this handle now owns.
                  _clearTapCandidate();
                  _handleDrag = (
                    pointer: event.pointer,
                    origin: event.localPosition,
                    caret: Offset.lerp(picked.from, picked.to, .5)!,
                  );
                  widget.dispatch(
                    ReaderSelectionHandleStarted(
                      event.pointer,
                      end: takesOther ? !end : end,
                    ),
                  );
                },
                onPointerMove: (event) {
                  final drag = _handleDrag;
                  if (drag == null || drag.pointer != event.pointer) return;
                  // The caret follows the finger from where it picked the
                  // handle up, so the knob never jumps under it.
                  final position =
                      drag.caret + (event.localPosition - drag.origin);
                  final value = endpoint(position, nearest: true);
                  if (value == null) return;
                  final source = transform.toSource(position, clamp: true);
                  widget.dispatch(
                    ReaderSelectionPointerMoved(
                      event.pointer,
                      value.offset.toInt(),
                      x: source.dx,
                      y: source.dy,
                    ),
                  );
                },
                onPointerUp: (event) {
                  if (_handleDrag?.pointer != event.pointer) return;
                  _handleDrag = null;
                  widget.dispatch(ReaderSelectionPointerEnded(event.pointer));
                },
                onPointerCancel: (event) {
                  if (_handleDrag?.pointer != event.pointer) return;
                  _handleDrag = null;
                  widget.dispatch(
                    ReaderSelectionPointerCancelled(event.pointer),
                  );
                },
              ),
            ),
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            page,
            if (startHandle != null || endHandle != null)
              IgnorePointer(
                child: CustomPaint(
                  key: const ValueKey('reader-selection-handles'),
                  painter: _SelectionHandlesPainter(
                    start: startHandle,
                    end: endHandle,
                    color: ShellPalette.of(context).accent,
                  ),
                ),
              ),
            if (startHandle != null) handleTarget(startHandle, end: false),
            if (endHandle != null) handleTarget(endHandle, end: true),
          ],
        );
      },
    );
  }
}

/// A selection handle's caret: a segment along the outer edge of the range's
/// first or last grapheme. The start handle's knob stands beyond [from] and
/// the end handle's beyond [to], so the knobs bracket the range.
typedef _HandleCaret = ({Offset from, Offset to});

/// The carets of the handles of the range from [start] to [end], in the
/// surface's coordinates, or null for an end the surface does not show.
///
/// A handle stands on the caret zone at its end of the range: the leading
/// half of the first grapheme and the trailing half of the last. Its edge is
/// the side of that zone away from the grapheme's other half, so a
/// right-to-left line puts the start handle on the right and a vertical
/// line puts it across the top. A surface with one zone per grapheme has no
/// other half and takes the left and right edges.
({_HandleCaret? start, _HandleCaret? end}) _selectionHandleCarets(
  FlutterSelectionSurface surface,
  int start,
  int end,
) {
  Rect rectOf(FlutterSelectionEndpoint endpoint) => Rect.fromLTRB(
    endpoint.rect.left,
    endpoint.rect.top,
    endpoint.rect.right,
    endpoint.rect.bottom,
  );

  /// The caret painted at [boundary] when no grapheme on its selected side
  /// has a box, such as a range ending after a paragraph's separator: the
  /// start handle takes the last such caret (a line's start rather than the
  /// previous line's end), the end handle the first.
  _HandleCaret? visibleCaret(int boundary, {required bool leading}) {
    FlutterSelectionCaret? found;
    for (final line in surface.visualLines) {
      for (final caret in line.carets) {
        if (caret.offset.toInt() != boundary) continue;
        found = caret;
        if (!leading) break;
      }
      if (found != null && !leading) break;
    }
    if (found == null) return null;
    if (!found.vertical) {
      return (
        from: Offset(found.x, found.top),
        to: Offset(found.x, found.bottom),
      );
    }
    // A vertical caret crosses its column: take the column's width from a
    // grapheme in it.
    final y = found.alongLine;
    var left = found.x - 8;
    var right = found.x + 8;
    for (final endpoint in surface.endpoints) {
      final rect = endpoint.rect;
      if (rect.left <= found.x && found.x <= rect.right) {
        left = rect.left;
        right = rect.right;
        break;
      }
    }
    return (from: Offset(right, y), to: Offset(left, y));
  }

  _HandleCaret? caret({required bool leading}) {
    final boundary = leading ? start : end;
    FlutterSelectionEndpoint? zone;
    for (final endpoint in surface.endpoints) {
      final edge = leading ? endpoint.rangeStart : endpoint.rangeEnd;
      if (edge.toInt() != boundary) continue;
      if (endpoint.offset.toInt() == boundary) {
        zone = endpoint;
        break;
      }
      zone ??= endpoint;
    }
    if (zone == null) return visibleCaret(boundary, leading: leading);
    final rect = rectOf(zone);
    Offset? other;
    for (final endpoint in surface.endpoints) {
      if (endpoint.rangeStart == zone.rangeStart &&
          endpoint.rangeEnd == zone.rangeEnd &&
          endpoint.rect != zone.rect) {
        other = rectOf(endpoint).center - rect.center;
        break;
      }
    }
    if (other == null || other.dx.abs() >= other.dy.abs()) {
      final x = switch (other) {
        null => leading ? rect.left : rect.right,
        final other => other.dx > 0 ? rect.left : rect.right,
      };
      return (from: Offset(x, rect.top), to: Offset(x, rect.bottom));
    }
    final y = other.dy > 0 ? rect.top : rect.bottom;
    return (from: Offset(rect.right, y), to: Offset(rect.left, y));
  }

  return (start: caret(leading: true), end: caret(leading: false));
}

/// The centre of a handle's knob on [caret], just beyond its end.
Offset _handleKnob(_HandleCaret caret, {required bool end}) {
  final along = caret.to - caret.from;
  final direction = along.distance == 0
      ? const Offset(0, 1)
      : along / along.distance;
  return end
      ? caret.to + direction * _SelectionHandlesPainter.knobRadius
      : caret.from - direction * _SelectionHandlesPainter.knobRadius;
}

/// The selection handles (`docs/design-system.md`, Highlight): a 2 px
/// `accent` stem along each end of the range, with a 12 px `accent` knob
/// beyond the start's leading end and the end's trailing end.
class _SelectionHandlesPainter extends CustomPainter {
  const _SelectionHandlesPainter({
    required this.start,
    required this.end,
    required this.color,
  });

  static const double knobRadius = 6;
  static const double stemWidth = 2;

  final _HandleCaret? start;
  final _HandleCaret? end;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stem = Paint()
      ..color = color
      ..strokeWidth = stemWidth
      ..strokeCap = StrokeCap.butt;
    final knob = Paint()..color = color;
    for (final (caret, end) in [(start, false), (this.end, true)]) {
      if (caret == null) continue;
      canvas.drawLine(caret.from, caret.to, stem);
      canvas.drawCircle(_handleKnob(caret, end: end), knobRadius, knob);
    }
  }

  @override
  bool shouldRepaint(_SelectionHandlesPainter oldDelegate) =>
      oldDelegate.start != start ||
      oldDelegate.end != end ||
      oldDelegate.color != color;
}

/// Keep the recognizer installed while selection changes. Disposing a pending
/// double tap during a build would release its held single tap during build.
class _ReaderPdfDoubleTap extends DoubleTapGestureRecognizer {
  _ReaderPdfDoubleTap({Set<ui.PointerDeviceKind>? supportedDevices})
    : this._(_PressAdmission(), supportedDevices);

  // A refused press must go through the base class's own refusal, which ends
  // any pending first tap, so a later tap cannot pair with a tap made before
  // it. The base class refuses presses through its button filter.
  _ReaderPdfDoubleTap._(
    this._admission,
    Set<ui.PointerDeviceKind>? supportedDevices,
  ) : super(
        supportedDevices: supportedDevices,
        allowedButtonsFilter: (buttons) =>
            _admission.allowed && buttons == kPrimaryButton,
      );

  final _PressAdmission _admission;
  bool Function(PointerDownEvent)? enabled;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    _admission.allowed = enabled?.call(event) ?? false;
    return super.isPointerAllowed(event);
  }
}

final class _PressAdmission {
  bool allowed = false;
}
