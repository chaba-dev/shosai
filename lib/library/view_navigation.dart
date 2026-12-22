part of 'view.dart';

// Package 3A: the library's navigation composition.
//
// The shape is the pinned Iced reference — `library_header`, `library_sidebar`
// and `mobile_library_filters` in `crates/shosai-app/src/app.rs` at the pinned
// base `1e54270a6bb2`, with the values frozen in
// `docs/flutter-ui-reference-spec.md` §3.5: a header carrying the page title,
// a 380 px search and, on a phone, the add-books action, and a filter row
// carrying the format entries. Settings belongs to the shell navigation instead.
//
// Deliberate differences from the reference:
//
// * The Bookshelf shell's sidebar (RFD 12, 2026-10-20) replaced the reference's
//   184 px collection sidebar. The filter row carries only format entries;
//   Settings lives in the sidebar, reader rail, or phone's bottom navigation.

// * The compact row sizes its entries to their labels instead of filling the
//   width (chosen when a fifth CBZ entry could not share one equal-width row at
//   390 px without truncating "Settings"; CBZ left with its format support on
//   2026-10-20 and the sizing stays), and at 200% text it wraps onto a second
//   line rather than clipping or hiding an entry.
// * The header no longer carries Refresh or, beside a sidebar, Add books
//   (2026-11-03): the sidebar and rail hold Add books, the phone keeps it as a
//   "+" in its one-row header, and the library rescans its sources when the
//   app returns to the foreground or the shelf is pulled down.
//
// Every control here renders immutable [LibraryModel] state and dispatches a
// typed message; no widget owns an effect.

/// The library header: the title with the book and open counts beside it,
/// the title/author filter and, on a phone, the add-books action.
///
/// Add books and Refresh live elsewhere on wider windows: the sidebar or rail
/// carries Add books, and the library rescans its sources when the app comes
/// back to the foreground or the shelf is pulled down (RFD 12, 2026-11-03).
///
/// `compact` follows the shared 760 logical-pixel breakpoint. A phone
/// (`addBooks`) keeps the header to one row: title and counts, then a filter
/// icon that turns the row into the filter field, and the add-books icon. A
/// compact window with a sidebar stacks the filter under the title; a wide one
/// places it beside the title, capped at
/// [ShosaiTokens.layoutLibraryHeaderSearchMaxWidth].
class LibraryHeader extends StatefulWidget {
  const LibraryHeader({
    super.key,
    required this.compact,
    required this.model,
    this.addBooks = false,
    this.openCount = 0,
    required this.canCancelOperation,
    required this.onQueryChanged,
    required this.onImportRequested,
    required this.onImportCancelled,
    required this.onOperationCancelled,
  });

  final bool compact;
  final LibraryModel model;

  /// Whether the header carries Add books: only where no sidebar or rail
  /// does, which is the phone.
  final bool addBooks;

  /// How many books are open in Reading now.
  final int openCount;

  /// Whether a cancellable operation other than the add-books import is in
  /// flight, so the header keeps a cancel action for it.
  final bool canCancelOperation;

  final ValueChanged<String> onQueryChanged;
  final VoidCallback onImportRequested;
  final VoidCallback onImportCancelled;
  final VoidCallback onOperationCancelled;

  @override
  State<LibraryHeader> createState() => _LibraryHeaderState();
}

class _LibraryHeaderState extends State<LibraryHeader> {
  /// The reference's header search padding (`library_header` applies
  /// `[10, 12]`), which the Shad input's own theme does not carry.
  static const EdgeInsets _searchPadding = EdgeInsets.symmetric(
    vertical: 10,
    horizontal: 12,
  );

  /// Whether the phone's one-row header shows the filter field. It opens with
  /// a filter still applied, so returning to the library never hides one.
  late bool _filtering = widget.model.query.isNotEmpty;

  /// The filter field's focus. Autofocus loses to the icon that opened the
  /// field, which still holds focus as it unmounts, so opening the filter
  /// asks for focus once the field is built.
  final FocusNode _filterFocus = FocusNode(debugLabel: 'Library filter');

  @override
  void dispose() {
    _filterFocus.dispose();
    super.dispose();
  }

  void _openFilter() {
    setState(() => _filtering = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _filtering) _filterFocus.requestFocus();
    });
  }

  void _closeFilter() {
    setState(() => _filtering = false);
    if (widget.model.query.isNotEmpty) widget.onQueryChanged('');
  }

  @override
  Widget build(BuildContext context) {
    final LibraryHeader(
      :compact,
      :model,
      :addBooks,
      :canCancelOperation,
      :onQueryChanged,
      :onImportCancelled,
      :onOperationCancelled,
    ) = widget;
    final scheme = ShadTheme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final oneRow = compact && addBooks;
    final title = _title(context, l10n, scheme);
    final search = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: oneRow
            ? double.infinity
            : ShosaiTokens.layoutLibraryHeaderSearchMaxWidth,
      ),
      child: ShadInput(
        // The input is recreated when the window crosses the breakpoint, so it
        // restores the query the controller still filters by instead of
        // starting empty.
        initialValue: model.query,
        focusNode: _filterFocus,
        padding: _searchPadding,
        // The input lays its placeholder out in a single-line box, so a scaled
        // placeholder that wraps is clipped rather than shown; an ellipsized
        // single line is the visible, non-clipping form.
        // Collections filters by collection name.
        placeholder: Text(
          model.showingCollections
              ? l10n.searchCollectionsPlaceholder
              : l10n.searchLibraryPlaceholder,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        leading: const Icon(LucideIcons.search, size: 16),
        onChanged: onQueryChanged,
      ),
    );
    // Without a header Add books, its import cancel joins the other
    // operations' cancel action.
    final cancel = canCancelOperation || (!addBooks && model.importing);
    final cancelAction = cancel && model.discoveryProgress == null
        ? ShadIconAction(
            tooltip: l10n.cancelOperationTooltip,
            onPressed: model.importing
                ? onImportCancelled
                : onOperationCancelled,
            icon: const Icon(LucideIcons.x),
          )
        : null;
    final Widget content;
    if (oneRow && _filtering) {
      content = Row(
        spacing: 8,
        children: [
          Expanded(child: search),
          ShadButton.ghost(
            height: ShosaiTokens.sizeTouchTarget,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            onPressed: _closeFilter,
            child: Text(l10n.cancelImportAction),
          ),
        ],
      );
    } else if (oneRow) {
      content = Row(
        spacing: 4,
        children: [
          Expanded(child: title),
          ?cancelAction,
          Tooltip(
            message: widget.model.showingCollections
                ? l10n.searchCollectionsPlaceholder
                : l10n.searchLibraryPlaceholder,
            child: ShadIconButton.ghost(
              width: ShosaiTokens.sizeTouchTarget,
              height: ShosaiTokens.sizeTouchTarget,
              onPressed: _openFilter,
              icon: const Icon(LucideIcons.search, size: 22),
            ),
          ),
          _addBooksIcon(context, l10n),
        ],
      );
    } else if (compact) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            children: [
              Expanded(child: title),
              ?cancelAction,
            ],
          ),
          // Stretch would hand the search a tight width that its 380 px
          // cap cannot narrow, so the capped search is aligned instead, at
          // the end, where the shelf ends.
          Align(alignment: AlignmentDirectional.centerEnd, child: search),
        ],
      );
    } else {
      content = Row(
        // The title region and the search share the width, and both are
        // flexible: a narrow wide window shrinks them instead of overflowing
        // the row. The 3:2 split keeps the search at the trailing edge and
        // reaches its 380 px cap at the primary wide reference (LB-07).
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: 16,
        children: [
          Expanded(flex: 3, child: title),
          // The search keeps the trailing edge, where the shelf ends, while
          // an operation shows its cancel action.
          ?cancelAction,
          Flexible(flex: 2, child: search),
        ],
      );
    }
    final inset = _collectionPadding(_layoutOf(context)).left;
    return Container(
      decoration: BoxDecoration(
        // The header surface is the mapped application surface: the pinned
        // Iced surface in the light theme and the retained dark palette's card
        // surface in the dark one, so the header cannot paint a light band
        // under a dark theme's foreground.
        color: scheme.card,
        boxShadow: [
          BoxShadow(
            color: ShosaiTokens.appShadowHairline,
            offset: const Offset(0, 1),
            blurRadius: 6,
          ),
        ],
      ),
      child: Column(
        children: [
          // The title, the view switch, the filter row and the shelf start on
          // one edge: the shelf's margin.
          Padding(
            padding: oneRow
                ? EdgeInsetsDirectional.fromSTEB(inset, 8, 12, 8)
                : EdgeInsets.symmetric(vertical: 16, horizontal: inset),
            child: content,
          ),
          if (model.discoveryProgress case final progress?)
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l10n.libraryCheckingSource(progress.source)),
                              Text(
                                l10n.libraryDiscoveryCount(
                                  progress.sourceIndex,
                                  progress.sourceCount,
                                  progress.booksFound,
                                ),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (cancel)
                        ShadButton.ghost(
                          onPressed: onOperationCancelled,
                          child: Text(l10n.cancelImportAction),
                        ),
                    ],
                  ),
                  const LinearProgressIndicator(),
                ],
              ),
            )
          else
            _LibraryActivityBar(active: model.busy),
        ],
      ),
    );
  }

  /// The title with the counts beside it on its baseline; where the two do
  /// not share the width, the counts take the line below. The phone's
  /// one-row header sets the title a step smaller, at the phone's section
  /// size, and counts the books only: Reading now shows the open ones.
  Widget _title(
    BuildContext context,
    AppLocalizations l10n,
    ShadColorScheme scheme,
  ) {
    final oneRow = widget.compact && widget.addBooks;
    final titleStyle =
        (oneRow
                ? shellEditorialStyle(26, 32).copyWith(letterSpacing: -.4)
                : shellScreenTitleStyle(
                    ShellLayout.forWidth(MediaQuery.sizeOf(context).width),
                  ))
            .copyWith(color: scheme.foreground);
    final title = Text(
      l10n.libraryTitle,
      style: titleStyle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final counts = _counts(l10n, openBooks: !oneRow);
    if (counts == null) return title;
    final countsStyle = shosaiInterfaceStyleForText(
      shellInterfaceStyle(12, 16).copyWith(
        color: scheme.mutedForeground,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      counts,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final countsText = Text(counts, style: countsStyle);
        final width =
            _textWidth(context, l10n.libraryTitle, titleStyle) +
            _titleCountsGap +
            _textWidth(context, counts, countsStyle);
        if (width > constraints.maxWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, countsText],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          spacing: oneRow ? 10 : _titleCountsGap,
          children: [title, countsText],
        );
      },
    );
  }

  static const double _titleCountsGap = 14;

  /// `12 books · 2 open`: the library's size, then the open books when there
  /// are any and [openBooks] asks for them; null until the library has
  /// reported its size.
  String? _counts(AppLocalizations l10n, {bool openBooks = true}) {
    final books = widget.model.bookCount;
    if (books == null || widget.model.provisional.isNotEmpty) return null;
    return [
      l10n.libraryBookCount(books),
      if (openBooks && widget.openCount > 0)
        l10n.libraryOpenCount(widget.openCount),
    ].join(' · ');
  }

  /// The phone's add-books action: the accent "+" at touch-target size, or
  /// the cancel action while the import is in flight. Its hovered fill is the
  /// design system's opaque accent-hover in each theme, not the Shad primary
  /// variant's translucent one.
  Widget _addBooksIcon(BuildContext context, AppLocalizations l10n) {
    final theme = ShadTheme.of(context);
    final model = widget.model;
    final hover = theme.brightness == Brightness.dark
        ? ShosaiTokens.appDarkPrimaryHovered
        : ShosaiTokens.appAccentHovered;
    final importing = model.importing;
    return Tooltip(
      message: importing ? l10n.cancelImportAction : l10n.addBooksAction,
      child: ShadIconButton(
        width: ShosaiTokens.sizeTouchTarget,
        height: ShosaiTokens.sizeTouchTarget,
        hoverBackgroundColor: hover,
        pressedBackgroundColor: hover,
        enabled: importing || !model.busy,
        onPressed: importing
            ? widget.onImportCancelled
            : model.busy
            ? null
            : widget.onImportRequested,
        icon: Icon(importing ? LucideIcons.x : LucideIcons.plus, size: 22),
      ),
    );
  }
}

/// The library activity bar the reference shows under the header.
///
/// Iced always lays the bar out and fades it with the activity opacity, so the
/// slot keeps its height when nothing is in flight and only the bar itself is
/// absent.
class _LibraryActivityBar extends StatelessWidget {
  const _LibraryActivityBar({required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = ShadTheme.of(context).colorScheme;
    return SizedBox(
      height: ShosaiTokens.layoutProgressGirth,
      width: double.infinity,
      child: active
          ? ShadProgress(
              minHeight: ShosaiTokens.layoutProgressGirth,
              // The reference paints the track on the muted surface with its
              // own 2 px radius; Shad would use the secondary surface instead.
              backgroundColor: scheme.muted,
              color: scheme.primary,
              borderRadius: BorderRadius.circular(ShosaiTokens.radiusProgress),
              innerBorderRadius: BorderRadius.circular(
                ShosaiTokens.radiusProgress,
              ),
            )
          : null,
    );
  }
}

/// The filter row under the header.
///
/// All formats stay directly reachable; the entries size to
/// their labels so every one of them stays readable. On a phone the row
/// stays on one line and scrolls sideways, with a fade at its end, as
/// Search's applied filters do (RFD 29); elsewhere it wraps onto a second
/// line at large text instead of clipping or dropping an entry.
class LibraryFilterRow extends StatelessWidget {
  const LibraryFilterRow({
    super.key,
    required this.model,
    required this.onFormatChanged,
    required this.onNewOnlyChanged,
  });

  final LibraryModel model;
  final ValueChanged<FlutterBookFormat?> onFormatChanged;

  /// Turns the New filter (RFD 29) on or off.
  final ValueChanged<bool> onNewOnlyChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final layout = _layoutOf(context);
    final inset = _collectionPadding(layout);
    // A phone's entries are touch targets.
    final minHeight = layout == ShellLayout.phone
        ? ShosaiTokens.sizeTouchTarget
        : 0.0;
    final entries = [
      // While anything in the library is New the row starts with the New
      // chip and a divider (RFD 29). A collection's books are not filtered
      // by it.
      if (model.newCount > 0 && model.activeCollection == null) ...[
        LibraryNavigationButton(
          key: const ValueKey('library-new-chip'),
          label: l10n.filterNew,
          count: model.newCount,
          toggle: true,
          selected: model.newOnly,
          onPressed: () => onNewOnlyChanged(!model.newOnly),
          fillWidth: false,
          minHeight: minHeight,
        ),
        const _FilterDivider(),
      ],
      ..._libraryFormatEntries(
        model: model,
        l10n: l10n,
        onFormatChanged: onFormatChanged,
        minHeight: minHeight,
      ),
    ];
    if (layout != ShellLayout.phone) {
      return Padding(
        padding: EdgeInsets.fromLTRB(inset.left, 8, inset.right, 8),
        child: Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: entries,
        ),
      );
    }
    // The row scrolls under the screen's edges; its end space lets the last
    // entry clear the fade once scrolled to it.
    final row = SingleChildScrollView(
      key: const ValueKey('library-filter-row'),
      scrollDirection: Axis.horizontal,
      // At the row's end, so the fade's side in either direction.
      padding: EdgeInsetsDirectional.fromSTEB(
        inset.left,
        8,
        inset.right + ShosaiTokens.space5,
        8,
      ),
      child: Row(spacing: 4, children: entries),
    );
    // The mask keeps only alpha: opaque ink shows the row, clear ink fades it.
    final ink = ShellPalette.of(context).ink;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => LinearGradient(
        begin: AlignmentDirectional.centerStart,
        end: AlignmentDirectional.centerEnd,
        colors: [ink, ink, ink.withValues(alpha: 0)],
        stops: [0, 1 - math.min(1, 28 / math.max(1, bounds.width)), 1],
      ).createShader(bounds, textDirection: Directionality.of(context)),
      child: row,
    );
  }
}

/// The line above the New shelf (RFD 29): the library's New count, the
/// matching count while another filter narrows the shelf, where the New
/// books came from and when, and _Mark all as seen_.
class LibraryNewSummary extends StatelessWidget {
  const LibraryNewSummary({
    super.key,
    required this.model,
    required this.onMarkAllSeen,
  });

  final LibraryModel model;
  final VoidCallback onMarkAllSeen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final line = model.newLine!;
    final text = newSummaryText(
      l10n,
      MaterialLocalizations.of(context),
      count: model.newCount,
      line: line,
      now: DateTime.now(),
      use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return Wrap(
      spacing: ShosaiTokens.space3,
      runSpacing: ShosaiTokens.space1,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          key: const ValueKey('library-new-summary'),
          text,
          style: shellInterfaceStyle(12, 16).copyWith(color: palette.inkMuted),
        ),
        ShadButton.ghost(
          key: const ValueKey('library-mark-all-seen'),
          height: shosaiShadButtonHeight(context),
          // Its words start where the line's do when it wraps under them.
          padding: EdgeInsets.zero,
          foregroundColor: palette.accent,
          hoverForegroundColor: palette.accent,
          onPressed: model.busy ? null : onMarkAllSeen,
          child: Text(l10n.markAllSeen),
        ),
      ],
    );
  }
}

/// The words of the line above the New shelf, such as _62 new · From
/// Dropbox today, at 14:10 and 16:25_, in [now]'s time zone.
///
/// Each connection is named by its kind, or by the name the reader gave it
/// when another connection is of the same kind; a device folder always by
/// its name. Its New files' added times are grouped by day: on one day, up
/// to three times are listed and more are given as a range; over several
/// days, the first and last day. A connection whose New files have no added
/// time is named alone.
@visibleForTesting
String newSummaryText(
  AppLocalizations l10n,
  MaterialLocalizations strings, {
  required int count,
  required LibraryNewLine line,
  required DateTime now,
  required bool use24Hour,
}) {
  // By calendar date, so a day that changes the clocks is still one day.
  DateTime dayOf(DateTime time) =>
      DateTime.utc(time.year, time.month, time.day);
  int daysAgo(DateTime time) => dayOf(now).difference(dayOf(time)).inDays;
  String day(DateTime date) => switch (daysAgo(date)) {
    0 => l10n.newLineToday,
    1 => l10n.newLineYesterday,
    _ =>
      date.year == now.year
          ? strings.formatShortMonthDay(date)
          : strings.formatShortDate(date),
  };
  String time(DateTime time) => strings.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: use24Hour,
  );
  String source(LibraryConnection connection) =>
      // Dropbox and Google Drive name their kind unless two are connected.
      connection.provider == 'dropbox' || connection.provider == 'google-drive'
      ? line.sources.where((s) => s.provider == connection.provider).length > 1
            ? connection.label
            : sourceTypeName(l10n, connection.provider)
      : connection.label;
  String when(NewArrivals arrival) {
    final times = [for (final t in arrival.times.reversed) t.toLocal()];
    final first = arrival.first!.toLocal();
    final last = times.last;
    if (dayOf(first) != dayOf(last)) {
      return l10n.newLineDaysBetween(day(first), day(last));
    }
    final date = switch (daysAgo(last)) {
      0 || 1 => day(last),
      _ => l10n.newLineOnDate(day(last)),
    };
    if (!arrival.complete || times.length > 3) {
      return l10n.newLineDayBetween(date, time(first), time(last));
    }
    final listed = [for (final t in times) time(t)];
    return l10n.newLineDayAt(
      date,
      listed.length == 1
          ? listed.single
          : l10n.newLineTimes(
              listed.take(listed.length - 1).join(l10n.newLineTimesSeparator),
              listed.last,
            ),
    );
  }

  return [
    if (line.matching case final matching?)
      l10n.newLineMatching(matching, count)
    else
      l10n.newLineCount(count),
    for (final arrival in line.arrivals)
      if (line.sources.where((s) => s.id == arrival.location).firstOrNull
          case final connection?)
        // A source may give no added time; the connection is still named.
        arrival.times.isEmpty
            ? l10n.newLineFromSource(source(connection))
            : l10n.newLineFrom(source(connection), when(arrival)),
  ].join(' · ');
}

/// `sh-filter-divider`: a `line` rule 18 px tall between the New chip and
/// the formats.
class _FilterDivider extends StatelessWidget {
  const _FilterDivider();

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 18,
    margin: const EdgeInsets.symmetric(horizontal: ShosaiTokens.space1),
    color: ShellPalette.of(context).line,
  );
}

/// One format entry per retained filter, in the reference's order. Format
/// names stay Latin in both catalogs, as they are in the reference.
List<Widget> _libraryFormatEntries({
  required LibraryModel model,
  required AppLocalizations l10n,
  required ValueChanged<FlutterBookFormat?> onFormatChanged,
  double minHeight = 0,
}) => [
  for (final filter in [null, ...BookFormat.shelfOrder])
    LibraryNavigationButton(
      label: filter?.displayName ?? l10n.filterAll,
      selected: model.format == filter,
      onPressed: () => onFormatChanged(filter),
      fillWidth: false,
      minHeight: minHeight,
    ),
];

/// A library navigation entry, styled from the reference's navigation button
/// (`app.button.navigation`): a 14 px label, `[9, 12]` padding, the accent-soft
/// surface and accent text for the selected entry, the muted surface on hover.
///
/// The selected entry is exclusive because [LibraryModel.format] holds at most
/// one format. The button is a real Shad button, so it keeps the shared focus
/// ring, Enter/Space activation and button semantics (LB-09).
class LibraryNavigationButton extends StatelessWidget {
  const LibraryNavigationButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    required this.fillWidth,
    this.minHeight = 0,
    this.count,
    this.toggle = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onPressed;

  /// A ShellCount after the label, such as the New chip's (RFD 29).
  final int? count;

  /// Whether the entry is an on/off toggle, announced as toggled while
  /// [selected], rather than one choice of several.
  final bool toggle;

  /// The least height, such as a phone's touch target.
  final double minHeight;

  /// Whether the entry fills its container's width (the sidebar) or sizes to
  /// its label (the compact filter row).
  final bool fillWidth;

  /// Scrolls this entry to the middle of its viewport when it takes focus.
  ///
  /// Keyboard traversal reveals an offscreen control flush with the viewport
  /// edge, and the shared focus ring paints outside the control, so a reveal
  /// without clearance would clip the ring. Centering leaves the ring inside
  /// the viewport; a sidebar with nothing to scroll does not move.
  void _revealFocused(BuildContext context) {
    if (Scrollable.maybeOf(context) == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: Duration.zero,
      );
    });
  }

  static const EdgeInsets _padding = EdgeInsets.symmetric(
    vertical: ShosaiTokens.layoutButtonNavigationPaddingVertical,
    horizontal: ShosaiTokens.layoutButtonNavigationPaddingHorizontal,
  );

  @override
  Widget build(BuildContext context) {
    // The mapped roles resolve to the pinned Iced values in the light theme
    // (`app.accentSoft`, `app.accent`, `app.text`, `app.surfaceMuted`) and to
    // the retained dark palette in the dark one, so a selected entry stays
    // distinct from a hovered one under either theme.
    final scheme = ShadTheme.of(context).colorScheme;
    final foreground = selected ? scheme.accentForeground : scheme.foreground;
    final hover = selected ? scheme.selection : scheme.muted;
    final count = this.count;
    final button = ShadButton.raw(
      variant: ShadButtonVariant.ghost,
      // A null callback alone leaves a Shad button looking active; the entry
      // has to carry its disabled state so it dims and reports itself
      // disabled to assistive technology.
      enabled: onPressed != null,
      width: fillWidth ? double.infinity : null,
      height: math.max(
        minHeight,
        shosaiShadButtonHeight(context, padding: _padding),
      ),
      padding: _padding,
      mainAxisAlignment: MainAxisAlignment.start,
      backgroundColor: selected ? scheme.selection : null,
      hoverBackgroundColor: hover,
      pressedBackgroundColor: hover,
      foregroundColor: foreground,
      hoverForegroundColor: foreground,
      onFocusChange: (focused) {
        if (focused) _revealFocused(context);
      },
      onPressed: onPressed,
      gap: ShosaiTokens.space1,
      trailing: count == null
          ? null
          : ShellCount(count: count, selected: selected),
      child: Flexible(
        // A Shad button lays its content out in a Row, whose non-flexible
        // children receive an unbounded width; the label has to be a flexible
        // child of that row so a scaled or long label ellipsizes inside the
        // button instead of overflowing it (LB-10).
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _navigationLabelStyle(label),
        ),
      ),
    );
    // One node, so the toggled state is heard with the label.
    return toggle
        ? MergeSemantics(
            child: Semantics(toggled: selected, child: button),
          )
        : button;
  }
}

/// The family override that keeps a Japanese label on the bundled face.
///
/// The button's own text style supplies the size and color, so only the family
/// is overridden here: a fallback run would be positioned against the primary
/// font's metrics and can paint outside the paragraph box (see
/// [shosaiInterfaceStyleForText]).
TextStyle? _navigationLabelStyle(String label) =>
    shosaiInterfaceFontForText(label) == shosaiJapaneseInterfaceFontFamily
    ? const TextStyle(
        fontFamily: shosaiJapaneseInterfaceFontFamily,
        fontFamilyFallback: [shosaiInterfaceFontFamily],
      )
    : null;
