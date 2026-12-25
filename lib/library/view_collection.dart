part of 'view.dart';

// The library as a shelf (`docs/design-system.md`, Library): the Continue
// reading hero, then the covers in a grid.
//
// | Layout | Columns | Gaps (column × row) | Hero |
// | --- | --- | --- | --- |
// | Phone | 3 | 14 × 20 | None: Reading now cards above |
// | Tablet | at least 118 px | 22 × 22 | 124 px cover; 72 px when narrow |
// | Desktop | at least 118 px | 28 × 28 | 168 px cover |
//
// Covers are the book's own at 2:3, or a typographic cover (the shell's
// [ShellGeneratedCover]). A tile reserves the cover and the text it paints,
// measured from the styles it renders with, so a scaled English, Japanese or
// mixed title is never clipped.
//
// Every card renders immutable [LibraryModel] state and dispatches a typed
// message through the callbacks [LibraryCollection] receives; no widget owns an
// effect. A card asks for its cover when it is first built, so the grid's lazy
// building bounds the requests and the controller bounds how many are in flight
// (LB-15).

/// The shelf's narrowest column (`sh-shelf`).
const double libraryShelfMinColumn = 118;

/// The shelf's geometry for one layout and width: how many columns, how wide,
/// and the gaps between them.
final class LibraryShelf {
  const LibraryShelf._({
    required this.columns,
    required this.columnWidth,
    required this.columnGap,
    required this.rowGap,
    required this.layout,
    required this.openTag,
    required this.editionCards,
    required this.seriesLine,
    required this.newBadge,
  });

  /// The shelf for [available] px of content width at [layout]: three
  /// columns on a phone, otherwise as many columns of at least
  /// [libraryShelfMinColumn] as fit (seven across at 1440 px, six on a
  /// tablet).
  ///
  /// [openTag] says a book on the shelf is open in Reading now, so every card
  /// keeps a line for the *Open* tag and the rows stay level.
  factory LibraryShelf.of(
    ShellLayout layout,
    double available, {
    bool openTag = false,
    bool editionCards = false,
    bool seriesLine = false,
    bool newBadge = false,
  }) {
    final columnGap = switch (layout) {
      ShellLayout.phone => 14.0,
      ShellLayout.tablet => 22.0,
      ShellLayout.desktop => 28.0,
    };
    final columns = libraryGridColumns(available, layout: layout);
    return LibraryShelf._(
      columns: columns,
      columnWidth: math.max(
        0,
        (available - columnGap * (columns - 1)) / columns,
      ),
      columnGap: columnGap,
      rowGap: layout == ShellLayout.phone ? 20 : columnGap,
      layout: layout,
      openTag: openTag,
      editionCards: editionCards,
      seriesLine: seriesLine,
      newBadge: newBadge,
    );
  }

  final int columns;
  final double columnWidth;
  final double columnGap;
  final double rowGap;
  final ShellLayout layout;

  /// Whether the cards keep a line for the *Open* tag.
  final bool openTag;

  /// Edition cards keep their format badges above the per-file reading status.
  final bool editionCards;

  /// Whether a book on the shelf names its series under its title (RFD 24),
  /// so every card keeps a run for that line and the rows stay level.
  final bool seriesLine;

  /// Whether a card on the shelf leads its badges with *New* (RFD 29), so
  /// every card keeps a run for the badges it pushes onto another line.
  final bool newBadge;

  bool get phone => layout == ShellLayout.phone;

  /// How the generated covers set their text at this shelf's size.
  ShellCoverType get coverType {
    final type = phone ? ShellCoverType.phoneShelf : ShellCoverType.shelf;
    return ShellCoverType(
      titleSize: type.titleSize,
      titleLineHeight: type.titleLineHeight,
      // Shelf actions occupy the cover's top-right corner. Keep the title
      // below that target without changing image covers or other surfaces.
      padding: type.padding.copyWith(top: ShosaiTokens.sizeTouchTarget),
    );
  }

  SliverGridDelegate gridDelegate(BuildContext context) =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: columnGap,
        mainAxisSpacing: rowGap,
        mainAxisExtent: libraryCardTileExtent(context, this),
      );
}

/// The number of shelf columns for [availableWidth] px of content width.
int libraryGridColumns(
  double availableWidth, {
  ShellLayout layout = ShellLayout.desktop,
}) {
  if (layout == ShellLayout.phone) return 3;
  if (availableWidth <= 0) return 1;
  final gap = layout == ShellLayout.tablet ? 22.0 : 28.0;
  return math.max(
    1,
    ((availableWidth + gap) / (libraryShelfMinColumn + gap)).floor(),
  );
}

/// The gap between a card's cover, title and meta line.
const double _cardSpacing = 8;

/// The card's progress bar: 3 px, shown while a book is under way.
const double _cardProgressHeight = 3;

/// The height one shelf tile occupies: the 2:3 cover, the two-line title box,
/// the meta line and the progress bar, with the gaps between them.
///
/// The title and meta boxes are measured from the styles the card paints with
/// at the ambient text scale, so the tile grows with scaled text instead of
/// cutting it.
double libraryCardTileExtent(BuildContext context, LibraryShelf shelf) =>
    shelf.columnWidth * 3 / 2 +
    _cardSpacing * 3 +
    (shelf.seriesLine ? _cardSeriesLineBox(context) + _cardSpacing : 0) +
    _cardTitleBox(context, shelf) +
    _cardMetadataBox(context, shelf) +
    _cardProgressHeight;

/// The title box: two lines of the card's editorial title, the second
/// keeping the face's own descent ([_cardTitleHeightBehavior]).
double _cardTitleBox(BuildContext context, LibraryShelf shelf) => _textHeight(
  context,
  _cardTitleStyle(shelf),
  lines: 2,
  textHeightBehavior: _cardTitleHeightBehavior,
);

/// The series line's run: up to two lines of the card's meta text inside a
/// Link, which keeps the touch target.
double _cardSeriesLineBox(BuildContext context) => math.max(
  math.max(ShosaiTokens.sizeTouchTarget, shosaiShadButtonHeight(context)),
  _textHeight(context, _cardMetaStyle(context), lines: _seriesLineLines),
);

/// The most lines a series line takes before it is ellipsized.
const int _seriesLineLines = 2;

/// A book's series line (RFD 24): _Chronicles of Barsetshire · Book 2_, by
/// unit in a manga series, or the series name alone when the position is
/// unknown or conflicting.
String _seriesLineText(AppLocalizations l10n, SeriesLine line) {
  final position = line.position;
  if (position == null) return line.series.name;
  final label = switch (line.unit) {
    SeriesUnit.volume => l10n.librarySeriesVolumePosition(position),
    SeriesUnit.chapter => l10n.librarySeriesChapterPosition(position),
    _ => l10n.librarySeriesPosition(position),
  };
  // A wrapped line breaks before the position, never inside it.
  return l10n.librarySeriesLine(
    line.series.name,
    label.replaceAll(' ', '\u00a0'),
  );
}

/// The series line under a book's title: a Link to the series page, or the
/// same words in `ink-muted` where opening it would leave a selection.
class _SeriesLine extends StatelessWidget {
  const _SeriesLine({required this.line, required this.onOpen});

  final SeriesLine line;
  final ValueChanged<SeriesSummary>? onOpen;

  @override
  Widget build(BuildContext context) {
    final text = _seriesLineText(AppLocalizations.of(context), line);
    final style = shosaiInterfaceStyleForText(_cardMetaStyle(context), text);
    final onOpen = this.onOpen;
    // Two lines fit the Link's touch target, so a long name keeps its
    // position.
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: onOpen == null
          ? Text(
              text,
              maxLines: _seriesLineLines,
              overflow: TextOverflow.ellipsis,
              style: style,
            )
          : ShellLink(
              key: ValueKey('series-line-${line.series.id}'),
              label: text,
              maxLines: _seriesLineLines,
              style: style.copyWith(color: ShellPalette.of(context).accent),
              onPressed: () => onOpen(line.series),
            ),
    );
  }
}

/// Whether the card's meta line wraps into a second run: above 100% text a
/// format badge and a status no longer share a column's width.
bool _cardMetadataWraps(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(12) > 12;

/// The meta line's height.
///
/// At 100% text it is one run: the format badge beside the status, or the
/// removal-pending chip, whichever is taller. Above it the line wraps: the
/// badge on a run of its own, then the status or the chip, each allowed a
/// second line so a scaled `Not started` in a phone's column is wrapped rather
/// than cut. A shelf with an open book adds a run for the *Open* tag, which
/// wraps onto it where it does not fit after the status.
double _cardMetadataBox(BuildContext context, LibraryShelf shelf) {
  final tag = shelf.openTag
      ? _cardMetadataRunSpacing + _lineHeight(context, _cardOpenTagStyle)
      : 0.0;
  // At larger text sizes the two format badges can occupy separate runs.
  // Keep those runs in addition to the existing status and open-tag budget.
  final formats = shelf.editionCards
      ? _lineHeight(context, shellInterfaceStyle(10, 12)) +
            _cardBadgePaddingVertical * 2 +
            _cardMetadataRunSpacing
      : 0.0;
  // A New badge before them can push another badge onto a run of its own.
  final fresh = shelf.editionCards && shelf.newBadge
      ? _lineHeight(context, shellInterfaceStyle(10, 12)) +
            _cardBadgePaddingVertical * 2 +
            _cardMetadataRunSpacing
      : 0.0;
  return _cardMetadataRuns(context) + formats + fresh + tag;
}

/// The badge and status runs of the meta line.
double _cardMetadataRuns(BuildContext context) {
  final status = _lineHeight(context, _cardMetaStyle(context));
  final badge =
      _lineHeight(context, shellInterfaceStyle(10, 12)) +
      _cardBadgePaddingVertical * 2;
  final chipChrome =
      (ShosaiTokens.layoutLibraryCardRemovePaddingVertical +
          ShosaiTokens.layoutLibraryCardBorderWidth) *
      2;
  if (!_cardMetadataWraps(context)) {
    return math.max(math.max(status, badge), status + chipChrome);
  }
  final lines = _cardMetadataWrappedLines;
  return badge +
      _cardMetadataRunSpacing +
      math.max(status * lines, status * lines + chipChrome);
}

/// The *Open* tag: `ui-label` weight in `accent`.
final TextStyle _cardOpenTagStyle = shellInterfaceStyle(
  11,
  14,
  weight: FontWeight.w600,
);

/// How many lines a wrapped meta line gives the status or the chip.
const int _cardMetadataWrappedLines = 2;

const double _cardBadgePaddingVertical = 3;
const double _cardMetadataRunSpacing = 4;

/// The height one line of [style] paints at the ambient text scale.
double _lineHeight(BuildContext context, TextStyle style) =>
    _textHeight(context, style);

/// The height [lines] lines of [style] paint at the ambient text scale.
///
/// Measured with a Japanese glyph as well as a Latin one, because a card's
/// title and status can each be Japanese and the tile has to fit the taller.
double _textHeight(
  BuildContext context,
  TextStyle style, {
  int lines = 1,
  TextHeightBehavior? textHeightBehavior,
}) {
  final painter = TextPainter(
    text: TextSpan(text: List.filled(lines, 'Mあ').join('\n'), style: style),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: TextDirection.ltr,
    textHeightBehavior: textHeightBehavior,
  )..layout();
  final height = painter.height;
  painter.dispose();
  return height;
}

/// The label of [edition]'s position in the open series: _Volume 3_ or
/// _Chapter 21_ in a manga series (RFD 24), _Book 3_ in every other. A card
/// whose files give differing positions names each as an alternative, as
/// _Edit series_ does: _Volume 3 or 4_, and _Book 2 or Chapter 2_ where
/// they count in different units.
String? _positionLabel(AppLocalizations l10n, LibraryModel model, String id) {
  if (model.chapterAlternatives[id] case final alternatives?) {
    return _seriesEditPositions(l10n, alternatives);
  }
  final positions = model.chapterPositions[id];
  if (positions == null || positions.isEmpty) return null;
  final position = _positionAlternatives(l10n, positions);
  return switch (model.chapterUnits[id]) {
    SeriesUnit.volume => l10n.librarySeriesVolumePosition(position),
    SeriesUnit.chapter => l10n.librarySeriesChapterPosition(position),
    // An unresolved card has no single unit. Keep its values without
    // inventing a Book label for a chapter/volume conflict.
    SeriesUnit.other => position,
    _ => l10n.librarySeriesPosition(position),
  };
}

/// The open series' shelf, split where its unit changes. A manga series
/// lists Volumes, then Chapters, Books and Other (RFD 24); one unit alone, and
/// every other series, keeps one shelf without a heading.
List<(SeriesUnit?, List<Object>)> _unitShelves(
  LibraryModel model,
  List<Object> items,
) {
  if (model.activeSeries == null || model.chapterUnits.isEmpty) {
    return [(null, items)];
  }
  final shelves = <(SeriesUnit?, List<Object>)>[];
  for (final item in items) {
    final unit = item is BookEdition
        ? model.chapterUnits[item.id] ?? SeriesUnit.other
        : SeriesUnit.other;
    if (shelves.isEmpty || shelves.last.$1 != unit) shelves.add((unit, []));
    shelves.last.$2.add(item);
  }
  return shelves.length == 1 ? [(null, items)] : shelves;
}

/// A heading over one unit's shelf in a manga series: `ed-section` at the
/// size of a card title's group, with a `line` rule to the right edge, as
/// the section head above the shelf.
///
/// The gaps a shelf of the open manga series names (RFD 24): the shelf
/// [unit]'s, or for a series shown on one shelf without a heading, the one
/// shelf's. Null when it names none.
(SeriesUnit, SeriesGaps)? _shelfGaps(LibraryModel model, SeriesUnit? unit) {
  if (model.activeSeries == null) return null;
  if (unit != null) {
    final gaps = model.seriesGaps[unit];
    return gaps == null ? null : (unit, gaps);
  }
  // One unheaded shelf names the gaps of its own unit only.
  if (model.seriesGaps.length != 1) return null;
  final MapEntry(key: only, value: gaps) = model.seriesGaps.entries.single;
  return model.chapterUnits.values.contains(only) ? (only, gaps) : null;
}

/// The muted line under a shelf naming its gaps, such as _Missing chapters:
/// 4–5, 9 and 3 more_.
class _ShelfGaps extends StatelessWidget {
  const _ShelfGaps(this.unit, this.gaps);

  final SeriesUnit unit;
  final SeriesGaps gaps;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ranges = [
      for (final (first, last) in gaps.ranges)
        first == last ? '$first' : '$first\u2013$last',
    ].join(l10n.librarySeriesMissingSeparator);
    final list = gaps.truncated
        ? l10n.librarySeriesMissingMore(ranges, '${gaps.missing - gaps.named}')
        : ranges;
    return Text(
      key: ValueKey('library-series-gaps-${unit.name}'),
      unit == SeriesUnit.volume
          ? l10n.librarySeriesMissingVolumes(list)
          : unit == SeriesUnit.book
          ? l10n.librarySeriesMissingBooks(list)
          : l10n.librarySeriesMissingChapters(list),
      style: shellInterfaceStyle(
        13,
        18,
      ).copyWith(color: ShellPalette.of(context).inkMuted),
    );
  }
}

class _UnitShelfHeading extends StatelessWidget {
  const _UnitShelfHeading(this.unit);

  final SeriesUnit unit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final label = switch (unit) {
      SeriesUnit.volume => l10n.librarySeriesVolumesShelf,
      SeriesUnit.chapter => l10n.librarySeriesChaptersShelf,
      SeriesUnit.book => l10n.librarySeriesBooksShelf,
      SeriesUnit.other => l10n.librarySeriesOtherShelf,
    };
    return Semantics(
      header: true,
      child: Row(
        spacing: 12,
        children: [
          Text(
            label,
            style: shellEditorialStyle(18, 24).copyWith(color: palette.ink),
          ),
          Expanded(child: Container(height: 1, color: palette.line)),
        ],
      ),
    );
  }
}

/// The card title: `ed-title`, 14/18 on the shelf and 13/17 on a phone's.
TextStyle _cardTitleStyle(LibraryShelf shelf) =>
    shelf.phone ? shellEditorialStyle(13, 17) : shellEditorialStyle(14, 18);

/// The card title's last line keeps the face's own descent.
///
/// `ed-title` leading is tighter than Literata's ascent and descent, so a
/// descender on the last line reaches past the paragraph, and an ellipsized
/// title clips it to its box: on macOS the cut is a visible pixel row.
const _cardTitleHeightBehavior = TextHeightBehavior(
  applyHeightToLastDescent: false,
);

/// The card's meta line: `ui-caption` in `ink-muted`, with tabular figures so
/// percentages line up across the shelf.
TextStyle _cardMetaStyle(BuildContext context) =>
    shellInterfaceStyle(12, 16).copyWith(
      color: ShellPalette.of(context).inkMuted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

/// A heading of the empty states, at [style]'s size and the interface's
/// regular weight.
TextStyle _libraryHeadingStyle(BuildContext context, TextStyle style) =>
    style.copyWith(
      fontWeight: FontWeight.w400,
      color: ShadTheme.of(context).colorScheme.foreground,
    );

/// An interface label at [size] in the theme's muted foreground color.
TextStyle _libraryMutedStyle(BuildContext context, double size) =>
    (Theme.of(context).textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontSize: size,
      color: ShadTheme.of(context).colorScheme.mutedForeground,
    );

/// The placeholder cards shown while an empty library loads.
const int _libraryFirstLoadSkeletonCount = 8;

/// The window class the collection lays out for.
ShellLayout _layoutOf(BuildContext context) =>
    ShellLayout.forWidth(MediaQuery.sizeOf(context).width);

/// The library's margins (`mk-lib` in the mock): wider on a desktop, where
/// the shelf has room to breathe.
EdgeInsets _collectionPadding(ShellLayout layout) => switch (layout) {
  ShellLayout.phone => const EdgeInsets.all(16),
  ShellLayout.tablet => const EdgeInsets.fromLTRB(32, 24, 32, 32),
  ShellLayout.desktop => const EdgeInsets.fromLTRB(48, 28, 48, 40),
};

/// A phone's open series name, the first thing in the shelf's scroll view: it
/// wraps between words where a word fits and scrolls with the shelf, so a long
/// name at a large text size never takes the shelf's height.
List<Widget> _phoneSeriesTitle(
  BuildContext context,
  LibraryModel model,
  ShellLayout layout,
) => [
  if ((model.activeSeries?.name ?? model.activeCollection?.name)
      case final name? when layout == ShellLayout.phone)
    SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.only(bottom: _sectionSpacing(layout)),
        child: Semantics(
          container: true,
          header: true,
          child: Text(
            name,
            style: shellEditorialStyle(
              22,
              26,
            ).copyWith(color: ShellPalette.of(context).ink),
          ),
        ),
      ),
    ),
];

/// The space between the hero, the section head and the shelf.
double _sectionSpacing(ShellLayout layout) => switch (layout) {
  ShellLayout.phone => 16,
  ShellLayout.tablet => 18,
  ShellLayout.desktop => 22,
};

/// The library collection: the hero, the section head and the shelf.
///
/// Page-one loading shows a skeleton shelf, and an empty result shows its
/// empty-library or no-matches composition; each is a distinct state, never a
/// restyled grid.
class LibraryCollection extends StatelessWidget {
  const LibraryCollection({
    super.key,
    required this.model,
    this.openBookIds = const {},
    this.sortBooks,
    this.sortCollection,
    this.layoutBooks,
    this.groupBooks,
    required this.openBook,
    this.openSourceFile,
    this.openEdition,
    this.openSeries,
    this.collectSeries,
    this.acceptSeries,
    this.select,
    required this.openNotes,
    required this.removeBook,
    this.keepBook,
    required this.loadMore,
    required this.retryPaging,
    required this.loadCover,
    this.loadSourceCover,
    required this.retry,
    required this.addFirstBooks,
    required this.cancelImport,
    this.markAllSeen,
  });

  final LibraryModel model;

  /// The books open in Reading now; their cards carry the *Open* tag.
  final Set<int> openBookIds;

  /// The section head's sort control; null leaves it out.
  final ValueChanged<FlutterLibrarySort>? sortBooks;

  /// An open collection's sort controls; null leaves them out.
  final ValueChanged<CollectionSort>? sortCollection;

  /// The section head's Grid / List control; null leaves it out.
  final ValueChanged<FlutterLibraryLayout>? layoutBooks;

  /// The section head's *Group series* toggle; null leaves it out.
  final ValueChanged<bool>? groupBooks;
  final ValueChanged<FlutterLibraryBook> openBook;
  final ValueChanged<LibrarySourceFile>? openSourceFile;
  final void Function(BookEdition, bool choose)? openEdition;
  final ValueChanged<SeriesSummary>? openSeries;

  /// A series card's **Add to collection…**; null leaves it out.
  final ValueChanged<SeriesSummary>? collectSeries;

  /// Groups a creator-less ComicInfo series; null hides the offer.
  final ValueChanged<SeriesCandidate>? acceptSeries;

  /// Select mode's intents, such as [LibrarySelectionToggled]; null leaves
  /// select mode out.
  final ValueChanged<LibraryMessage>? select;

  /// The hero's Notes action: the Notes place.
  final VoidCallback openNotes;
  final ValueChanged<FlutterLibraryBook> removeBook;
  final ValueChanged<FlutterLibraryBook>? keepBook;
  final VoidCallback loadMore;

  /// The paging row's recovery: retry the page an appended load failed to add.
  ///
  /// It is separate from [retry] because the alert above the grid recovers a
  /// mutation or a collection-level load, and the paging row recovers only its
  /// own page.
  final VoidCallback retryPaging;
  final bool Function(int) loadCover;

  /// Asks for an unopened file's preview cover; null shows only generated
  /// covers for unopened files.
  final bool Function(BookLocator)? loadSourceCover;

  /// The failure alert's recovery action.
  final VoidCallback retry;

  /// The empty-library composition's action.
  final VoidCallback addFirstBooks;

  /// The empty-library composition's action while the add-books import is the
  /// foreground operation.
  final VoidCallback cancelImport;

  /// _Mark all as seen_ at the end of the line above the New shelf (RFD 29);
  /// null shows no line.
  final VoidCallback? markAllSeen;

  @override
  Widget build(BuildContext context) => switch (model.collectionState) {
    LibraryCollectionState.loading => LibrarySkeletonGrid(
      model: model,
      sortBooks: sortBooks,
      sortCollection: sortCollection,
      layoutBooks: layoutBooks,
      groupBooks: groupBooks,
      retry: retry,
    ),
    LibraryCollectionState.empty ||
    LibraryCollectionState.noMatches => _LibraryEmptyCollection(
      model: model,
      sortBooks: sortBooks,
      sortCollection: sortCollection,
      layoutBooks: layoutBooks,
      groupBooks: groupBooks,
      select: select,
      retry: retry,
      addFirstBooks: addFirstBooks,
      cancelImport: cancelImport,
      markAllSeen: markAllSeen,
    ),
    LibraryCollectionState.ready => _LibraryGrid(
      key: ValueKey((
        model.query,
        model.format,
        model.newOnly,
        model.sort,
        model.activeSeries?.id,
        model.activeCollection?.id,
        model.activeCollection?.sort,
      )),
      model: model,
      openBookIds: openBookIds,
      sortBooks: sortBooks,
      sortCollection: sortCollection,
      layoutBooks: layoutBooks,
      groupBooks: groupBooks,
      openBook: openBook,
      openSourceFile: openSourceFile,
      openEdition: openEdition,
      openSeries: openSeries,
      collectSeries: collectSeries,
      acceptSeries: acceptSeries,
      select: select,
      openNotes: openNotes,
      removeBook: removeBook,
      keepBook: keepBook,
      loadMore: loadMore,
      retryPaging: retryPaging,
      loadCover: loadCover,
      loadSourceCover: loadSourceCover,
      retry: retry,
      markAllSeen: markAllSeen,
    ),
  };
}

/// The line above the New shelf (RFD 29), first in the shelf's scroll so it
/// scrolls with the shelf, when New is on and the line has been read.
List<Widget> _newSummary(
  LibraryModel model,
  VoidCallback? markAllSeen,
  double spacing,
) => [
  if (markAllSeen != null &&
      model.newOnly &&
      model.newCount > 0 &&
      model.activeCollection == null &&
      model.newLine != null)
    SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.only(bottom: spacing),
        child: LibraryNewSummary(model: model, onMarkAllSeen: markAllSeen),
      ),
    ),
];

/// The section head above the shelf (`sh-section`): *All books*, or *Search
/// results* while a search is active, in `ed-section` with a `line` rule
/// running to the sort control at the right edge.
///
/// A filter alone keeps *All books*, because only a query changes what the
/// shelf is a list of. Where the head and the sort control do not share the
/// width, as on a phone, the sort control takes the line below, at the right.
///
/// The design system places the sort control at the right of the title row;
/// that row still carries the library search and Add books here, so the sort
/// sits with the shelf it orders and scrolls with it.
class _CollectionSectionTitle extends StatelessWidget {
  const _CollectionSectionTitle({
    required this.model,
    required this.layout,
    required this.sortBooks,
    this.sortCollection,
    this.layoutBooks,
    this.groupBooks,
    this.select,
  });

  final LibraryModel model;
  final ShellLayout layout;
  final ValueChanged<FlutterLibrarySort>? sortBooks;

  /// An open collection's sort: its head counts its books and ends in the
  /// sort and its direction instead of the shelf's sort and Grid / List.
  final ValueChanged<CollectionSort>? sortCollection;
  final ValueChanged<FlutterLibraryLayout>? layoutBooks;

  /// The section head's *Group series* toggle; null leaves it out.
  final ValueChanged<bool>? groupBooks;

  /// Starts select mode from the head's **Select**; null leaves it out.
  final ValueChanged<LibraryMessage>? select;

  /// The narrowest the rule between the head and the sort control gets.
  static const double _minRule = 24;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final collection = model.activeCollection;
    final label = model.query.isNotEmpty
        ? l10n.librarySearchResults
        : collection != null
        ? l10n.libraryCollectionBookCount(collection.bookCount)
        : l10n.filterAllBooks;
    // A collection's name heads its page, so its shelf's head is quiet.
    final style = collection == null
        ? shellEditorialStyle(22, 26).copyWith(color: palette.ink)
        : shellInterfaceStyle(13, 18).copyWith(color: palette.inkMuted);
    final sortCollection = this.sortCollection;
    // Choosing a target starts it in its natural direction: newest first
    // for Recent, A to Z otherwise.
    final sortBooks = collection == null
        ? this.sortBooks
        : sortCollection == null
        ? null
        : (FlutterLibrarySort by) {
            if (by.name == collection.sort.by.name) return;
            sortCollection(
              CollectionSort(
                LibrarySort.values.byName(by.name),
                descending: by == FlutterLibrarySort.recent,
              ),
            );
          };
    final select = this.select;
    // **Select** ends the head's rule, before the sort control.
    final selectStyle = shellInterfaceStyle(13, 18, weight: FontWeight.w500);
    final selectWidth = select == null
        ? 0.0
        : _textWidth(context, l10n.librarySelectAction, selectStyle) + 12 + 16;
    final selectButton = select == null
        ? null
        : ShadButton.ghost(
            key: const ValueKey('library-select'),
            height: layout.touch
                ? ShosaiTokens.sizeTouchTarget
                : ShosaiTokens.sizeControlHeight,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            onPressed: model.busy
                ? null
                : () => select(const LibrarySelectionStarted()),
            child: Text(l10n.librarySelectAction, style: selectStyle),
          );
    final segments = <ShellSegment<FlutterLibrarySort>>[
      (value: FlutterLibrarySort.recent, label: l10n.librarySortRecent),
      (value: FlutterLibrarySort.title, label: l10n.librarySortTitle),
      (value: FlutterLibrarySort.author, label: l10n.librarySortAuthor),
    ];
    return LayoutBuilder(
      // The head takes the width it needs and the rule the rest; a scaled
      // head that needs the whole line wraps and leaves the rule a stub.
      builder: (context, constraints) {
        Widget head({double reserved = 0}) => Semantics(
          header: true,
          child: Row(
            spacing: 12,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.max(
                    0,
                    constraints.maxWidth -
                        reserved -
                        selectWidth -
                        12 -
                        _minRule,
                  ),
                ),
                child: Text(label, style: style),
              ),
              Expanded(child: Container(height: 1, color: palette.line)),
              ?selectButton,
            ],
          ),
        );
        if (sortBooks == null) return head();
        final layoutBooks = this.layoutBooks;
        final sortControl = ShellSegmentedControl<FlutterLibrarySort>(
          label: l10n.librarySortLabel,
          touch: layout.touch,
          segments: segments,
          selected: collection == null
              ? model.sort
              : FlutterLibrarySort.values.byName(collection.sort.by.name),
          onSelected: sortBooks,
        );
        final recent = collection?.sort.by == LibrarySort.recent;
        // The control after the sort: a collection's direction, or the
        // shelf's Grid / List.
        final layoutControl = collection != null
            ? ShellSegmentedControl<bool>(
                key: const ValueKey('library-collection-sort-direction'),
                label: l10n.libraryCollectionSortDirection,
                touch: layout.touch,
                segments: [
                  (
                    value: false,
                    label: recent
                        ? l10n.libraryCollectionSortOldestFirst
                        : l10n.libraryCollectionSortAToZ,
                  ),
                  (
                    value: true,
                    label: recent
                        ? l10n.libraryCollectionSortNewestFirst
                        : l10n.libraryCollectionSortZToA,
                  ),
                ],
                selected: collection.sort.descending,
                onSelected: (descending) => sortCollection!(
                  CollectionSort(collection.sort.by, descending: descending),
                ),
                icons: const {
                  false: LucideIcons.arrowUpNarrowWide,
                  true: LucideIcons.arrowDownWideNarrow,
                },
              )
            : layoutBooks == null
            ? null
            : ShellSegmentedControl<FlutterLibraryLayout>(
                label: l10n.libraryLayout,
                touch: layout.touch,
                segments: [
                  (
                    value: FlutterLibraryLayout.grid,
                    label: l10n.libraryLayoutGrid,
                  ),
                  (
                    value: FlutterLibraryLayout.list,
                    label: l10n.libraryLayoutList,
                  ),
                ],
                selected: model.layout,
                onSelected: layoutBooks,
                icons: const {
                  FlutterLibraryLayout.grid: LucideIcons.layoutGrid,
                  FlutterLibraryLayout.list: LucideIcons.layoutList,
                },
              );
        final groupBooks = this.groupBooks;
        // *Group series* folds All books alone (RFD 24): not a series or
        // collection page, nor the shelf Add from library chooses on.
        final groupControl =
            layoutControl == null ||
                groupBooks == null ||
                collection != null ||
                model.activeSeries != null ||
                model.addingTo != null
            ? null
            : _GroupSeriesToggle(
                on: model.groupSeries,
                touch: layout.touch,
                onChanged: groupBooks,
              );
        final sortOnlyWidth = ShellSegmentedControl.widthOf(
          context,
          segments.map((segment) => segment.label),
        );
        // Two square icon options in the control's 2 px inset and gap.
        final option = layout.touch ? ShosaiTokens.sizeTouchTarget : 28.0;
        final layoutWidth =
            (layoutControl == null ? 0.0 : 2 * option + 6) +
            (groupControl == null
                ? 0.0
                : 8 + (layout.touch ? ShosaiTokens.sizeTouchTarget : 32.0));
        final controlsWidth =
            sortOnlyWidth + (layoutControl == null ? 0 : 8 + layoutWidth);
        final fits =
            _textWidth(context, label, style) +
                12 +
                _minRule +
                selectWidth +
                12 +
                controlsWidth <=
            constraints.maxWidth;
        if (fits) {
          return Row(
            spacing: 12,
            children: [
              Expanded(child: head(reserved: controlsWidth + 12)),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [sortControl, ?layoutControl, ?groupControl],
              ),
            ],
          );
        }
        // On their own line the sort starts it and the layout control ends
        // it; where both do not fit, the layout control takes the next line.
        final Widget? trailing = groupControl == null
            ? layoutControl
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [?layoutControl, groupControl],
              );
        final Widget controls;
        if (trailing == null) {
          controls = Align(
            alignment: AlignmentDirectional.centerStart,
            child: sortControl,
          );
        } else if (controlsWidth <= constraints.maxWidth) {
          controls = Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [sortControl, trailing],
          );
        } else {
          controls = Column(
            spacing: 8,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: sortControl,
              ),
              Align(alignment: AlignmentDirectional.centerEnd, child: trailing),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [head(), controls],
        );
      },
    );
  }
}

/// *Group series* (RFD 24): an icon-only toggle after Grid / List that folds
/// each series of All books into one card. On, it takes the `accent-soft`
/// fill of a selected toggle; its name and tooltip say what it does, and it
/// reads as toggled.
class _GroupSeriesToggle extends StatelessWidget {
  const _GroupSeriesToggle({
    required this.on,
    required this.touch,
    required this.onChanged,
  });

  final bool on;
  final bool touch;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final fill = palette.dark
        ? ShosaiTokens.colorDarkAccentSoft
        : ShosaiTokens.colorLightAccentSoft;
    final ink = on
        ? (palette.dark
              ? ShosaiTokens.colorDarkOnAccentSoft
              : ShosaiTokens.colorLightOnAccentSoft)
        : palette.inkMuted;
    // Matches a segmented option: 28 px, or a touch target on touch.
    final box = touch ? ShosaiTokens.sizeTouchTarget : 32.0;
    // One node: the button's own focus, enabled state and tap, with the
    // toggle's name and state merged in; the tooltip repeats the name.
    return MergeSemantics(
      key: const ValueKey('library-group-series'),
      child: Semantics(
        toggled: on,
        label: l10n.libraryGroupSeries,
        child: Tooltip(
          message: l10n.libraryGroupSeries,
          excludeFromSemantics: true,
          child: ShadButton.raw(
            variant: ShadButtonVariant.ghost,
            width: box,
            height: box,
            padding: EdgeInsets.zero,
            backgroundColor: on ? fill : null,
            hoverBackgroundColor: on ? fill : palette.hover,
            pressedBackgroundColor: on ? fill : palette.hover,
            foregroundColor: ink,
            hoverForegroundColor: ink,
            decoration: ShadDecoration(
              border: ShadBorder.all(
                radius: BorderRadius.circular(8),
                width: 0,
              ),
            ),
            onPressed: () => onChanged(!on),
            child: Icon(LucideIcons.layers2, size: touch ? 20 : 16, color: ink),
          ),
        ),
      ),
    );
  }
}

/// The width one line of [text] paints in [style] at the ambient text scale.
double _textWidth(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// The reference's failure alert: the 13 px danger text on the alert
/// background, with the retained Flutter retry action.
///
/// The reference draws the alert bar without an action; the retry is the
/// retained recovery path for the same failure, so it keeps the shared control
/// height instead of shrinking to the bar.
/// Creator-less ComicInfo series the shelf leaves as separate books until the
/// reader groups them (RFD 24): one row per series name, with its book count
/// and **Group as series**.
class _SeriesCandidates extends StatelessWidget {
  const _SeriesCandidates({
    required this.candidates,
    required this.enabled,
    required this.accept,
  });

  final List<SeriesCandidate> candidates;
  final bool enabled;
  final ValueChanged<SeriesCandidate> accept;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.librarySeriesCandidatesHint,
            style: shellInterfaceStyle(
              13,
              18,
            ).copyWith(color: palette.inkMuted),
          ),
          for (final candidate in candidates)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: palette.line)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  spacing: 12,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            candidate.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: shellEditorialStyle(
                              14,
                              19,
                            ).copyWith(color: palette.ink),
                          ),
                          Text(switch (candidate.run) {
                            _ when candidate.mergesRuns =>
                              l10n.librarySeriesCandidateRunsBooks(
                                candidate.runCount,
                                candidate.bookCount,
                              ),
                            final String run =>
                              l10n.librarySeriesCandidateRunBooks(
                                run,
                                candidate.bookCount,
                              ),
                            null => l10n.librarySeriesCandidateBooks(
                              candidate.bookCount,
                            ),
                          }, style: _cardMetaStyle(context)),
                        ],
                      ),
                    ),
                    ShadButton.outline(
                      height: shosaiShadButtonHeight(context),
                      onPressed: enabled ? () => accept(candidate) : null,
                      child: Text(
                        candidate.mergesRuns
                            ? l10n.librarySeriesTreatAsOneAction
                            : l10n.librarySeriesGroupAction,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CollectionAlert extends StatelessWidget {
  const _CollectionAlert({
    required this.message,
    required this.retry,
    this.reconnectRequired = false,
  });

  final String message;
  final VoidCallback retry;
  final bool reconnectRequired;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final dark = theme.brightness == Brightness.dark;
    // The reference's alert is a pinned light-theme surface; the dark theme
    // keeps its own raised surface and light danger foreground instead, so the
    // bar cannot paint a light band under the dark foreground.
    final background = dark
        ? theme.colorScheme.muted
        : ShosaiTokens.appAlertBackground;
    final foreground = dark
        ? theme.colorScheme.destructive
        : ShosaiTokens.appDanger;
    return Container(
      padding: const EdgeInsets.symmetric(
        vertical: ShosaiTokens.layoutLibraryAlertPaddingVertical,
        horizontal: ShosaiTokens.layoutLibraryAlertPaddingHorizontal,
      ),
      color: background,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                message,
                style:
                    (Theme.of(context).textTheme.bodyMedium ??
                            const TextStyle())
                        .copyWith(
                          fontSize: ShosaiTokens.typeSize13,
                          color: foreground,
                        ),
              ),
            ),
          ),
          ShadButton.ghost(
            height: shosaiShadButtonHeight(context),
            onPressed: retry,
            child: Text(
              reconnectRequired
                  ? AppLocalizations.of(context).libraryLocations
                  : AppLocalizations.of(context).libraryRetry,
            ),
          ),
        ],
      ),
    );
  }
}

/// The populated collection: the alert, the hero, the section head, the shelf
/// with its edge, and automatic paging with its feedback.
///
/// The ordinary "Load more books" control is gone: the collection asks for the
/// next page as the scroll approaches its end, and a page shorter than the
/// viewport asks for one after the frame instead of requiring an impossible
/// scroll. The trigger is presentation state this widget owns; the request it
/// dispatches is the same typed [LibraryMoreRequested] the button dispatched,
/// and the controller owns everything about it — admission, duplicate
/// suppression, exhaustion and stale completions — so the widget never awaits
/// anything and never writes model state.
class _LibraryGrid extends StatefulWidget {
  const _LibraryGrid({
    super.key,
    required this.model,
    required this.openBookIds,
    required this.sortBooks,
    required this.sortCollection,
    required this.layoutBooks,
    required this.groupBooks,
    required this.openBook,
    required this.openSourceFile,
    required this.openEdition,
    required this.openSeries,
    required this.collectSeries,
    required this.acceptSeries,
    required this.select,
    required this.openNotes,
    required this.removeBook,
    required this.keepBook,
    required this.loadMore,
    required this.retryPaging,
    required this.loadCover,
    required this.loadSourceCover,
    required this.retry,
    required this.markAllSeen,
  });

  final LibraryModel model;
  final Set<int> openBookIds;
  final ValueChanged<FlutterLibrarySort>? sortBooks;
  final ValueChanged<CollectionSort>? sortCollection;
  final ValueChanged<FlutterLibraryLayout>? layoutBooks;

  /// The section head's *Group series* toggle; null leaves it out.
  final ValueChanged<bool>? groupBooks;
  final ValueChanged<FlutterLibraryBook> openBook;
  final ValueChanged<LibrarySourceFile>? openSourceFile;
  final void Function(BookEdition, bool choose)? openEdition;
  final ValueChanged<SeriesSummary>? openSeries;
  final ValueChanged<SeriesSummary>? collectSeries;

  /// Groups a creator-less ComicInfo series; null hides the offer.
  final ValueChanged<SeriesCandidate>? acceptSeries;
  final ValueChanged<LibraryMessage>? select;
  final VoidCallback openNotes;
  final ValueChanged<FlutterLibraryBook> removeBook;
  final ValueChanged<FlutterLibraryBook>? keepBook;
  final VoidCallback loadMore;
  final VoidCallback retryPaging;
  final bool Function(int) loadCover;
  final bool Function(BookLocator)? loadSourceCover;
  final VoidCallback retry;
  final VoidCallback? markAllSeen;

  @override
  State<_LibraryGrid> createState() => _LibraryGridState();
}

class _LibraryGridState extends State<_LibraryGrid> {
  final ScrollController _scroll = ScrollController();
  final Set<int> _shelfPointers = {};
  List<Object>? _touchedItems;
  bool _retainedEditionCovers = false;
  final _editionCoverFiles = <BookEdition, EditionFile>{};
  final _editionBooks = <int, FlutterLibraryBook>{};
  final _editionSources = <BookLocator, LibrarySourceFile>{};

  void _releaseShelfTouch(PointerEvent event) {
    _shelfPointers.remove(event.pointer);
    // Let the tap recognizer dispatch before a reorder can unmount its card.
    // A cancelled tap/scroll releases the snapshot too; down never opens it.
    scheduleMicrotask(() {
      if (mounted && _shelfPointers.isEmpty && _touchedItems != null) {
        setState(() {
          _touchedItems = null;
          if (_retainedEditionCovers) {
            _retainedEditionCovers = false;
            _selectEditionCovers();
            _indexEditionCovers();
          }
        });
      }
    });
  }

  // Source previews replace backing records without changing the editions.
  // Select once per edition snapshot, including for coverless grouped files.
  void _selectEditionCovers() {
    _editionCoverFiles.clear();
    for (final edition in [
      ...?widget.model.editions,
      ...?_touchedItems?.whereType<BookEdition>(),
    ]) {
      _editionCoverFiles[edition] = edition.coverFile;
    }
  }

  // Retain only cover records referenced by loaded editions. Scan each input
  // once per changed list, rather than once per card and scrolling rebuild.
  void _indexEditionCovers() {
    _editionBooks.clear();
    _editionSources.clear();
    final books = <int>{
      for (final file in _editionCoverFiles.values) ?file.book?.id,
    };
    final sources = <BookLocator>{
      for (final file in _editionCoverFiles.values) ?file.locator,
    };
    for (final book in widget.model.books) {
      if (books.isEmpty) break;
      if (books.remove(book.bookId)) _editionBooks[book.bookId] = book;
    }
    for (final source in widget.model.sourceFiles) {
      if (sources.isEmpty) break;
      if (sources.remove(source.locator)) {
        _editionSources[source.locator] = source;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _selectEditionCovers();
    _indexEditionCovers();
    _scroll.addListener(_maybeRequestNextPage);
  }

  @override
  void didUpdateWidget(_LibraryGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final editionsChanged = !identical(
      oldWidget.model.editions,
      widget.model.editions,
    );
    if (editionsChanged) {
      if (_touchedItems != null) _retainedEditionCovers = true;
      _selectEditionCovers();
    }
    if (editionsChanged ||
        !identical(oldWidget.model.books, widget.model.books) ||
        !identical(oldWidget.model.sourceFiles, widget.model.sourceFiles)) {
      _indexEditionCovers();
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_maybeRequestNextPage);
    _scroll.dispose();
    super.dispose();
  }

  /// Whether another page may be asked for.
  ///
  /// Exhaustion stops the trigger, a load failure keeps its own recovery
  /// instead of looping, and a load in flight is never asked twice; the
  /// controller repeats the same checks on its side, because this predicate
  /// reads the model the widget was last built with. A mutation error (a
  /// partial import, say) is a different surface and does not stop paging.
  bool get _canRequestNextPage =>
      // The held page's extent does not describe the refreshed shelf. Release
      // rebuilds it and the post-frame trigger checks the live extent instead.
      _touchedItems == null &&
      widget.model.hasMore &&
      !widget.model.loading &&
      widget.model.loadError == null &&
      widget.model.collectionState == LibraryCollectionState.ready;

  /// Dispatches the typed paging intent when the scroll is within
  /// [ShosaiTokens.layoutLibraryPagingTriggerDistance] of the collection's end.
  void _maybeRequestNextPage() {
    if (!mounted || !_canRequestNextPage || !_scroll.hasClients) return;
    final position = _scroll.position;
    final remaining = position.maxScrollExtent - position.pixels;
    if (remaining > ShosaiTokens.layoutLibraryPagingTriggerDistance) return;
    widget.loadMore();
  }

  /// One shelf item as a list row: a book, a grouped edition or an unopened
  /// file, with the same status, actions and cover requests as its card.
  Widget _listRow(BuildContext context, Object item, bool wide) {
    final model = widget.model;
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    Widget statusText(String text) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: shosaiInterfaceStyleForText(_cardMetaStyle(context), text),
    );
    if (item is BookEdition) {
      final coverFile = _editionCoverFiles[item]!;
      final book = _editionBooks[coverFile.book?.id];
      final source = _editionSources[coverFile.locator];
      final reading = item.readingFile;
      final progress = reading.book?.progress ?? 0.0;
      final series = model.series[item.id];
      final select = widget.select;
      final selecting = model.selection != null && select != null;
      final held = selecting && model.addingTo != null && model.holds(item);
      return _LibraryListRow(
        key: ValueKey('edition-${item.id}'),
        dimmed: selecting && (series != null || held),
        selected: selecting && series == null
            ? model.selection!.contains(item.id)
            : null,
        onLongPress: select == null || selecting || series != null || model.busy
            ? null
            : () => select(LibrarySelectionStarted(item.id)),
        wide: wide,
        cover: book != null
            ? LibraryBookCover(
                book: book,
                cover: model.covers[book.bookId],
                demandRevision: model.coverRevision,
                loadCover: widget.loadCover,
                type: ShellCoverType.thumbnail,
                shadow: palette.shelfCoverShadow,
              )
            : source != null
            ? AspectRatio(
                aspectRatio: 2 / 3,
                child: _SourceFileCover(
                  file: source,
                  cover: model.sourceCovers[source.locator],
                  demandRevision: model.coverRevision,
                  loadCover: widget.loadSourceCover,
                  type: ShellCoverType.thumbnail,
                ),
              )
            : const SizedBox.shrink(),
        title: series?.name ?? item.displayFile.title,
        series: switch (series == null ? model.seriesLines[item.id] : null) {
          final line? => _SeriesLine(
            line: line,
            // Opening it would leave the selection.
            onOpen: selecting || model.busy ? null : widget.openSeries,
          ),
          null => null,
        },
        author: series != null
            ? l10n.librarySeriesBadge
            : _positionLabel(l10n, model, item.id) ?? item.displayFile.author,
        formats: [
          for (final format in BookFormat.shelfOrder)
            if (item.formats.contains(format)) format,
        ],
        newBadge: switch (model.newCards[item.id]) {
          null => null,
          final count when series != null => l10n.cardNewCount(count),
          _ => l10n.cardNewBadge,
        },
        status: series != null
            ? statusText(
                l10n.librarySeriesProgress(
                  series.finishedCount,
                  series.assignedCount,
                ),
              )
            : held
            ? statusText(l10n.libraryCollectionHeld)
            : !reading.unavailable && reading.protection != BookProtection.none
            ? const _LockedBookStatus()
            : statusText(
                reading.unavailable
                    ? l10n.libraryBookUnavailable
                    : reading.book == null
                    ? reading.source
                    : shellReadingStatus(l10n, progress),
              ),
        progress: progress,
        lastRead: reading.book?.lastRead,
        added: reading.book?.dateAdded,
        open: item.files.any(
          (file) =>
              !file.unavailable && widget.openBookIds.contains(file.book?.id),
        ),
        // A held book can only end a range.
        onPressed: selecting
            ? series == null && (!held || model.selectingThrough)
                  ? () => select(LibrarySelectionToggled(item.id))
                  : null
            : model.busy && !model.savingReader && !model.scanReadEnabled
            ? null
            : series != null
            ? () => widget.openSeries?.call(series)
            : () => widget.openEdition?.call(item, false),
        action: selecting
            ? series == null
                  ? Center(
                      child: _SelectionMark(
                        selected: model.selection!.contains(item.id),
                        held: held,
                      ),
                    )
                  : null
            : series != null
            ? widget.collectSeries == null || model.busy
                  ? null
                  : _BookActionsMenu(
                      key: ValueKey('series-actions-${series.id}'),
                      flat: true,
                      onAddToCollection: () => widget.collectSeries!(series),
                    )
            : ShadTooltip(
                builder: (_) => Text(l10n.editionReadAs),
                // The tooltip's popup is not the button's accessible name.
                child: Semantics(
                  button: true,
                  label: l10n.editionReadAs,
                  excludeSemantics: true,
                  onTap: model.busy
                      ? null
                      : () => widget.openEdition?.call(item, true),
                  child: ShadButton.ghost(
                    key: ValueKey('edition-read-as-${item.id}'),
                    onPressed: model.busy
                        ? null
                        : () => widget.openEdition?.call(item, true),
                    width: 40,
                    height: 40,
                    padding: EdgeInsets.zero,
                    child: const _CardTriggerSurface(active: false, flat: true),
                  ),
                ),
              ),
      );
    }
    if (item is LibrarySourceFile) {
      return _LibraryListRow(
        wide: wide,
        cover: AspectRatio(
          aspectRatio: 2 / 3,
          child: _SourceFileCover(
            file: item,
            cover: model.sourceCovers[item.locator],
            demandRevision: model.coverRevision,
            loadCover: widget.loadSourceCover,
            type: ShellCoverType.thumbnail,
          ),
        ),
        title: item.title,
        author: item.author,
        formats: [?item.format],
        status: item.failure == null && item.protection != BookProtection.none
            ? const _LockedBookStatus()
            : statusText(
                item.failure == null
                    ? item.source
                    : l10n.libraryBookUnavailable,
              ),
        progress: 0,
        onPressed: model.busy && !model.savingReader && !model.scanReadEnabled
            ? null
            : () => widget.openSourceFile?.call(item),
      );
    }
    final book = item as FlutterLibraryBook;
    final removing = model.removingBookId == book.bookId;
    return _LibraryListRow(
      key: ValueKey('book-${book.bookId}'),
      wide: wide,
      cover: LibraryBookCover(
        book: book,
        cover: model.covers[book.bookId],
        demandRevision: model.coverRevision,
        loadCover: widget.loadCover,
        type: ShellCoverType.thumbnail,
        shadow: palette.shelfCoverShadow,
      ),
      title: book.title,
      author: book.author,
      formats: [book.format],
      status: removing
          ? statusText(l10n.cardRemoving)
          : !book.unavailable && book.protection != FlutterBookProtection.none
          ? const _LockedBookStatus()
          : statusText(
              book.unavailable
                  ? l10n.libraryBookUnavailable
                  : shellReadingStatus(l10n, book.progress),
            ),
      progress: book.progress,
      lastRead: book.lastRead,
      added: book.dateAdded,
      open:
          !removing &&
          !book.unavailable &&
          widget.openBookIds.contains(book.bookId),
      onPressed: removing ? null : () => widget.openBook(book),
      action: removing
          ? null
          : _BookActionsMenu(
              managed: book.managed,
              onRemove: () => widget.removeBook(book),
              kept: book.keptOnDevice,
              onKeep: book.located && widget.keepBook != null && !model.busy
                  ? () => widget.keepBook!(book)
                  : null,
              flat: true,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final continueBook = widget.model.continueBook;
    final selecting = widget.model.selection != null && widget.select != null;
    // A paging failure is recovered where it happened, at the paging row below
    // the grid, so the alert above the grid carries only collection-level
    // failures and mutation errors.
    final loadError = widget.model.loadError;
    final pagingFailure = loadError != null && widget.model.pagingFailed;
    final error =
        widget.model.error ??
        (pagingFailure ? null : loadError) ??
        widget.model.sourceWarning;
    // A page shorter than the viewport has no end to scroll to, so the next
    // page is requested after the frame. Every request is bounded by
    // `_canRequestNextPage` and by the controller's own admission, so a short
    // library fills without looping.
    if (_canRequestNextPage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeRequestNextPage();
      });
    }
    final layout = _layoutOf(context);
    final padding = _collectionPadding(layout);
    final spacing = _sectionSpacing(layout);
    final loadingMore = widget.model.loadingMore;
    var items = <Object>[
      ...?widget.model.editions,
      if (widget.model.editions == null) ...[
        ...widget.model.books,
        ...widget.model.sourceFiles,
      ],
      ...widget.model.provisional,
    ];
    if (widget.model.editions == null &&
        widget.model.sourceFiles.isNotEmpty &&
        widget.model.sort != FlutterLibrarySort.recent) {
      String title(Object item) => switch (item) {
        FlutterLibraryBook() => item.title,
        LibrarySourceFile() => item.title,
        _ => throw StateError('Unknown shelf item'),
      };
      String author(Object item) =>
          item is FlutterLibraryBook ? item.author ?? '' : '';
      items.sort((a, b) {
        if (widget.model.sort == FlutterLibrarySort.author) {
          if (author(a).isEmpty != author(b).isEmpty) {
            return author(a).isEmpty ? 1 : -1;
          }
          final order = author(a)
              .toLowerCase()
              .compareTo(author(b).toLowerCase());
          if (order != 0) return order;
        }
        return title(a).toLowerCase().compareTo(title(b).toLowerCase());
      });
    }
    // Even keyed lazy children are disposed when Recent moves them offscreen.
    // Hold the visible order until all pointers end, not the controller state.
    items = _touchedItems ?? items;
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - padding.horizontal;
        final shelf = LibraryShelf.of(
          layout,
          available,
          editionCards: widget.model.editions != null,
          seriesLine: widget.model.seriesLines.isNotEmpty,
          newBadge: widget.model.newCards.isNotEmpty,
          openTag: widget.model.books.any(
            (book) => widget.openBookIds.contains(book.bookId),
          ),
        );
        return CustomScrollView(
          controller: _scroll,
          // A short shelf still answers pull-to-refresh on touch.
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: padding.copyWith(bottom: 0),
              sliver: SliverMainAxisGroup(
                slivers: [
                  ..._newSummary(widget.model, widget.markAllSeen, spacing),
                  ..._phoneSeriesTitle(context, widget.model, layout),
                  if (error != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: spacing),
                        child: _CollectionAlert(
                          message: error,
                          retry: widget.retry,
                          reconnectRequired: widget.model.reconnectRequired,
                        ),
                      ),
                    ),
                  // Phones list the open books as Reading now cards above the
                  // collection instead of a hero.
                  if (continueBook != null && !shelf.phone)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: spacing),
                        child: LibraryContinueCard(
                          book: continueBook,
                          notes: widget.model.continueReadingNotes,
                          cover: widget.model.covers[continueBook.bookId],
                          demandRevision: widget.model.coverRevision,
                          layout: layout,
                          loadCover: widget.loadCover,
                          openBook: widget.openBook,
                          openNotes: widget.openNotes,
                        ),
                      ),
                    ),
                  // A series page names its series above the shelf, where
                  // Select starts; its selection header shows here.
                  if (widget.model.activeSeries == null ||
                      (selecting && widget.select != null))
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: spacing),
                        child: switch (widget.select) {
                          final select? when selecting => _SelectionHeader(
                            model: widget.model,
                            select: select,
                          ),
                          // A collection's page starts Select in its header.
                          final select => _CollectionSectionTitle(
                            model: widget.model,
                            layout: layout,
                            sortBooks: widget.sortBooks,
                            sortCollection: widget.sortCollection,
                            layoutBooks: widget.layoutBooks,
                            groupBooks: widget.groupBooks,
                            select: widget.model.activeCollection == null
                                ? select
                                : null,
                          ),
                        },
                      ),
                    ),
                  if (widget.acceptSeries case final accept?
                      when widget.model.activeSeries == null &&
                          widget.model.activeCollection == null &&
                          !selecting &&
                          widget.model.query.isEmpty &&
                          widget.model.seriesCandidates.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: spacing),
                        child: _SeriesCandidates(
                          candidates: widget.model.seriesCandidates,
                          enabled: !widget.model.busy,
                          accept: accept,
                        ),
                      ),
                    ),
                  if (widget.model.activeSeries?.orderUnresolved ?? false)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: spacing),
                        child: Text(
                          AppLocalizations.of(context)
                              .librarySeriesOrderUnresolved,
                          style: shellInterfaceStyle(
                            13,
                            18,
                          ).copyWith(color: ShellPalette.of(context).inkMuted),
                        ),
                      ),
                    ),
                  for (final (index, (unit, items)) in _unitShelves(
                    widget.model,
                    items,
                  ).indexed) ...[
                    if (unit != null || _shelfGaps(widget.model, unit) != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: index == 0 ? 0 : spacing,
                            bottom: spacing / 2,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 4,
                            children: [
                              if (unit != null) _UnitShelfHeading(unit),
                              if (_shelfGaps(widget.model, unit) case (
                                final gapUnit,
                                final gaps,
                              ))
                                _ShelfGaps(gapUnit, gaps),
                            ],
                          ),
                        ),
                      ),
                    if (widget.model.layout == FlutterLibraryLayout.list) ...[
                      if (_listIsWide(available) && index == 0)
                        const SliverToBoxAdapter(child: _LibraryListHeader()),
                      SliverList.builder(
                        itemCount: items.length,
                        itemBuilder: (context, index) => _listRow(
                          context,
                          items[index],
                          _listIsWide(available),
                        ),
                      ),
                    ] else
                      SliverGrid.builder(
                        gridDelegate: shelf.gridDelegate(context),
                        itemCount: items.length,
                        itemBuilder: (context, index) {
                          final item = items[index];
                          if (item is BookEdition) {
                            final coverFile = _editionCoverFiles[item]!;
                            final series = widget.model.series[item.id];
                            final select = widget.select;
                            final held =
                                selecting &&
                                widget.model.addingTo != null &&
                                widget.model.holds(item);
                            return _EditionCard(
                              key: ValueKey(series?.id ?? 'edition-${item.id}'),
                              selected: selecting && series == null
                                  ? widget.model.selection!.contains(item.id)
                                  : null,
                              dimmed: selecting && (series != null || held),
                              held: held,
                              onLongPress:
                                  select == null ||
                                      selecting ||
                                      series != null ||
                                      widget.model.busy
                                  ? null
                                  : () => select(
                                      LibrarySelectionStarted(item.id),
                                    ),
                              edition: item,
                              authors: coverFile.publication.contributors,
                              book: _editionBooks[coverFile.book?.id],
                              source: _editionSources[coverFile.locator],
                              model: widget.model,
                              shelf: shelf,
                              open: item.files.any(
                                (file) =>
                                    !file.unavailable &&
                                    widget.openBookIds.contains(file.book?.id),
                              ),
                              loadCover: widget.loadCover,
                              loadSourceCover: widget.loadSourceCover,
                              series: series,
                              chapterPosition: _positionLabel(
                                AppLocalizations.of(context),
                                widget.model,
                                item.id,
                              ),
                              seriesLine: series == null
                                  ? widget.model.seriesLines[item.id]
                                  : null,
                              // Opening it would leave the selection.
                              openSeries: selecting || widget.model.busy
                                  ? null
                                  : widget.openSeries,
                              // A held book can only end a range.
                              onOpen: selecting
                                  ? series == null &&
                                            (!held ||
                                                widget.model.selectingThrough)
                                        ? () => select?.call(
                                            LibrarySelectionToggled(item.id),
                                          )
                                        : null
                                  : widget.model.busy &&
                                        !widget.model.savingReader &&
                                        !widget.model.scanReadEnabled
                                  ? null
                                  : series != null
                                  ? () => widget.openSeries?.call(series)
                                  : () => widget.openEdition?.call(item, false),
                              onChoose:
                                  widget.model.busy ||
                                      series != null ||
                                      selecting
                                  ? null
                                  : () => widget.openEdition?.call(item, true),
                              onCollect:
                                  series == null ||
                                      selecting ||
                                      widget.model.busy ||
                                      widget.collectSeries == null
                                  ? null
                                  : () => widget.collectSeries!(series),
                            );
                          }
                          if (item is LibrarySourceFile) {
                            final file = item;
                            return _SourceFileCard(
                              file: file,
                              cover: widget.model.sourceCovers[file.locator],
                              demandRevision: widget.model.coverRevision,
                              loadCover: widget.loadSourceCover,
                              shelf: shelf,
                              onPressed:
                                  widget.model.busy &&
                                      !widget.model.savingReader &&
                                      !widget.model.scanReadEnabled
                                  ? null
                                  : () => widget.openSourceFile?.call(file),
                            );
                          }
                          final book = item as FlutterLibraryBook;
                          return LibraryBookCard(
                            book: book,
                            cover: widget.model.covers[book.bookId],
                            demandRevision: widget.model.coverRevision,
                            shelf: shelf,
                            open: widget.openBookIds.contains(book.bookId),
                            removing:
                                widget.model.removingBookId == book.bookId,
                            loadCover: widget.loadCover,
                            openBook: widget.openBook,
                            removeBook: widget.removeBook,
                            keepBook: widget.model.busy
                                ? null
                                : widget.keepBook,
                          );
                        },
                      ),
                  ],
                ],
              ),
            ),
            SliverPadding(
              padding: padding.copyWith(top: 0),
              sliver: SliverMainAxisGroup(
                slivers: [
                  if (pagingFailure && !loadingMore)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: shelf.rowGap),
                        child: _CollectionAlert(
                          message: loadError,
                          retry: widget.retryPaging,
                        ),
                      ),
                    ),
                  // The selection capsule floats over the shelf's end.
                  if (selecting)
                    const SliverToBoxAdapter(
                      child: SizedBox(height: _selectionCapsuleRoom),
                    ),
                  if (loadingMore)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: shelf.rowGap),
                        child: Center(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              AppLocalizations.of(context).libraryLoadingMore,
                              style: _libraryMutedStyle(
                                context,
                                ShosaiTokens.typeSize16,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
    final select = widget.select;
    return Listener(
      onPointerDown: (event) {
        _shelfPointers.add(event.pointer);
        _touchedItems ??= items;
      },
      onPointerUp: _releaseShelfTouch,
      onPointerCancel: _releaseShelfTouch,
      child: !selecting || select == null
          ? content
          : Stack(
              children: [
                content,
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 16,
                  child: Center(
                    child: _SelectionCapsule(
                      model: widget.model,
                      select: select,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// The page-one loading composition: the section head above a shelf of
/// placeholder cards in the loaded shelf's geometry, so the swap to content
/// cannot move the shelf.
///
/// An unresolved failure keeps the collection's alert above the placeholders:
/// a failure stays visible until it is resolved, and a reload is not a
/// resolution.
class LibrarySkeletonGrid extends StatelessWidget {
  const LibrarySkeletonGrid({
    super.key,
    required this.model,
    this.sortBooks,
    this.sortCollection,
    this.layoutBooks,
    this.groupBooks,
    required this.retry,
  });

  final LibraryModel model;

  /// The section head's sort control; null leaves it out.
  final ValueChanged<FlutterLibrarySort>? sortBooks;

  /// An open collection's sort controls; null leaves them out.
  final ValueChanged<CollectionSort>? sortCollection;

  /// The section head's Grid / List control; null leaves it out.
  final ValueChanged<FlutterLibraryLayout>? layoutBooks;

  /// The section head's *Group series* toggle; null leaves it out.
  final ValueChanged<bool>? groupBooks;

  /// The failure alert's recovery action.
  final VoidCallback retry;

  /// Eight placeholders for an empty library, otherwise as many as the page
  /// being replaced held.
  int get _placeholderCount => model.books.isEmpty
      ? _libraryFirstLoadSkeletonCount
      : math.min(model.books.length, libraryPageSize);

  @override
  Widget build(BuildContext context) {
    final layout = _layoutOf(context);
    final padding = _collectionPadding(layout);
    final spacing = _sectionSpacing(layout);
    return LayoutBuilder(
      builder: (context, constraints) {
        final shelf = LibraryShelf.of(
          layout,
          constraints.maxWidth - padding.horizontal,
        );
        return CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: padding,
              sliver: SliverMainAxisGroup(
                slivers: [
                  ..._phoneSeriesTitle(context, model, layout),
                  if (model.displayError case final error?)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: spacing),
                        child: _CollectionAlert(
                          message: error,
                          retry: retry,
                          reconnectRequired: model.reconnectRequired,
                        ),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(bottom: spacing),
                      child: _CollectionSectionTitle(
                        model: model,
                        layout: layout,
                        sortBooks: sortBooks,
                        sortCollection: sortCollection,
                        layoutBooks: layoutBooks,
                        groupBooks: groupBooks,
                      ),
                    ),
                  ),
                  if (model.layout == FlutterLibraryLayout.list)
                    SliverList.builder(
                      itemCount: _placeholderCount,
                      itemBuilder: (context, index) =>
                          const _LibraryListSkeletonRow(),
                    )
                  else
                    SliverGrid.builder(
                      gridDelegate: shelf.gridDelegate(context),
                      itemCount: _placeholderCount,
                      itemBuilder: (context, index) =>
                          const LibrarySkeletonCard(),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A placeholder card: the 2:3 cover block and the title and meta bars, in
/// the loaded card's spacing.
class LibrarySkeletonCard extends StatelessWidget {
  const LibrarySkeletonCard({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    Widget bar(double widthFactor, double height) => FractionallySizedBox(
      alignment: AlignmentDirectional.centerStart,
      widthFactor: widthFactor,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: palette.surfaceSunken,
          borderRadius: BorderRadius.circular(ShosaiTokens.radiusXs),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _cardSpacing,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.surfaceSunken,
              borderRadius: BorderRadius.circular(ShellGeneratedCover.radius),
            ),
          ),
        ),
        bar(.85, 12),
        bar(.5, 9),
      ],
    );
  }
}

/// The reference's empty-library and no-matches compositions.
///
/// Both are a centred column: a 24 px heading, a 14 px muted body, and the
/// empty-library action. A failure replaces the body with its own text,
/// suppresses the add action — offering to add books while the library failed
/// to load would misstate the state — and shows the retained Retry instead, so
/// every collection shape keeps a recovery path.
class _LibraryEmptyCollection extends StatelessWidget {
  const _LibraryEmptyCollection({
    required this.model,
    this.sortBooks,
    this.sortCollection,
    this.layoutBooks,
    this.groupBooks,
    this.select,
    required this.retry,
    required this.addFirstBooks,
    required this.cancelImport,
    this.markAllSeen,
  });

  final LibraryModel model;
  final ValueChanged<FlutterLibrarySort>? sortBooks;
  final ValueChanged<CollectionSort>? sortCollection;
  final ValueChanged<FlutterLibraryLayout>? layoutBooks;
  final ValueChanged<bool>? groupBooks;

  /// Select mode's messages: a selection the shelf no longer shows keeps
  /// its head above the notice, so it can still be cancelled.
  final ValueChanged<LibraryMessage>? select;

  /// The failure's retained recovery action: an empty composition is still a
  /// failure surface, so it keeps the same retry the alert offers.
  final VoidCallback retry;

  final VoidCallback addFirstBooks;
  final VoidCallback cancelImport;
  final VoidCallback? markAllSeen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = ShadTheme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final empty = model.collectionState == LibraryCollectionState.empty;
    // An empty collection is not an empty library: it offers no import.
    final inCollection = model.activeCollection != null;
    // All books holds books, but each folds into a series hidden by Hide
    // 18+: the head keeps *Group series*, which unfolds them.
    final folded =
        empty &&
        !inCollection &&
        model.activeSeries == null &&
        model.addingTo == null &&
        model.seriesHidden;
    final heading = folded
        ? l10n.libraryFoldedHeading
        : empty
        ? inCollection
              ? l10n.libraryCollectionNoBooks
              : l10n.libraryEmptyHeading
        : l10n.libraryNoMatchesHeading;
    final body =
        model.displayError ??
        (folded
            ? l10n.libraryFoldedBody
            : empty
            ? inCollection
                  ? l10n.libraryCollectionEmptyBody
                  : l10n.libraryEmptyBody
            : l10n.libraryNoMatchesBody);
    final layout = _layoutOf(context);
    final seriesTitle = _phoneSeriesTitle(context, model, layout);
    final showSort =
        (inCollection && sortCollection != null || folded) &&
        model.selection == null;
    final summary = _newSummary(model, markAllSeen, _sectionSpacing(layout));
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        // Under New, the line above the shelf stays above its notice too.
        if (summary.isNotEmpty)
          SliverPadding(
            padding: _collectionPadding(layout).copyWith(bottom: 0),
            sliver: SliverMainAxisGroup(slivers: summary),
          ),
        // An open series filtered to nothing keeps its name above the notice.
        if (seriesTitle.isNotEmpty || showSort)
          SliverPadding(
            padding: _collectionPadding(layout).copyWith(bottom: 0),
            sliver: SliverMainAxisGroup(
              slivers: [
                ...seriesTitle,
                if (showSort)
                  SliverToBoxAdapter(
                    child: _CollectionSectionTitle(
                      model: model,
                      layout: layout,
                      sortBooks: folded ? sortBooks : null,
                      sortCollection: sortCollection,
                      layoutBooks: folded ? layoutBooks : null,
                      groupBooks: folded ? groupBooks : null,
                    ),
                  ),
              ],
            ),
          ),
        if (select case final select? when model.selection != null)
          SliverPadding(
            padding: _collectionPadding(layout).copyWith(bottom: 0),
            sliver: SliverToBoxAdapter(
              child: _SelectionHeader(model: model, select: select),
            ),
          ),
        // The composition is centred while it fits and scrolls once a scaled
        // heading, body and action no longer do, instead of overflowing the
        // collection area.
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: _collectionPadding(layout),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: ShosaiTokens.layoutLibraryEmptyStateSpacing,
                children: [
                  Text(
                    heading,
                    textAlign: TextAlign.center,
                    style: shosaiInterfaceStyleForText(
                      _libraryHeadingStyle(context, theme.textTheme.h3),
                      heading,
                    ),
                  ),
                  Text(
                    body,
                    textAlign: TextAlign.center,
                    style: shosaiInterfaceStyleForText(
                      // The reference's muted body colour, not the package's
                      // own muted role.
                      theme.textTheme.muted.copyWith(
                        color: scheme.mutedForeground,
                      ),
                      body,
                    ),
                  ),
                  if (model.displayError != null)
                    ShadButton.ghost(
                      height: shosaiShadButtonHeight(context),
                      onPressed: retry,
                      child: Text(
                        model.reconnectRequired
                            ? l10n.libraryLocations
                            : l10n.libraryRetry,
                      ),
                    ),
                  if (empty &&
                      !inCollection &&
                      !folded &&
                      model.displayError == null)
                    ShadButton(
                      // The shared single-line control height would cut a
                      // scaled label, so the action is content-sized with a
                      // flexible label that wraps: the reference's own button
                      // grows with its text.
                      height: 0,
                      padding: const EdgeInsets.symmetric(
                        vertical:
                            ShosaiTokens.layoutButtonPrimaryPaddingVertical,
                        horizontal:
                            ShosaiTokens.layoutButtonPrimaryPaddingHorizontal,
                      ),
                      // The primary button has an opaque hovered fill, the
                      // design system's accent-hover; the Shad primary
                      // variant's is translucent (the header's add-books
                      // action does the same).
                      hoverBackgroundColor: dark
                          ? ShosaiTokens.appDarkPrimaryHovered
                          : ShosaiTokens.appAccentHovered,
                      pressedBackgroundColor: dark
                          ? ShosaiTokens.appDarkPrimaryHovered
                          : ShosaiTokens.appAccentHovered,
                      onPressed: model.importing ? cancelImport : addFirstBooks,
                      leading: model.importing
                          ? null
                          : const Icon(LucideIcons.plus),
                      child: Flexible(
                        child: Text(
                          model.importing
                              ? l10n.cancelImportAction
                              : l10n.libraryAddFirstBooks,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The Continue reading hero (`sh-hero`): the book last opened for reading, on
/// the one lifted card of the library canvas.
///
/// The cover, the kicker, the title in `ed-screen`, the author and format, the
/// book's latest highlight or note quoted in the editorial face, the place
/// over a progress bar at most 480 px wide, then **Continue** beside **Notes**
/// with its count. A book with nothing to quote shows no quote, never a
/// placeholder, and the count hides at zero. A hero narrower than
/// [compactWidth] takes the compact form: a 72 px cover, an 18 px title and
/// no quote.
///
/// Continue dispatches [LibraryBookOpened] with the book the hero was built
/// with, so the book and its saved position are the ones it showed even if a
/// reload lands while the open effect runs.
class LibraryContinueCard extends StatelessWidget {
  const LibraryContinueCard({
    super.key,
    required this.book,
    this.notes,
    required this.cover,
    required this.demandRevision,
    required this.layout,
    required this.loadCover,
    required this.openBook,
    required this.openNotes,
  });

  static const double compactWidth = 560;
  static const double placeMaxWidth = 480;

  /// The quote's longest run of lines before it ends in an ellipsis.
  static const int quoteMaxLines = 3;

  /// The quote's measure: 52 em at 18 px.
  static const double quoteMaxWidth = 52 * 18;

  final FlutterLibraryBook book;

  /// [book]'s notes: the quote and the Notes count; null while unknown.
  final FlutterNotesSummary? notes;
  final Uint8List? cover;
  final int demandRevision;
  final ShellLayout layout;
  final bool Function(int) loadCover;
  final ValueChanged<FlutterLibraryBook> openBook;
  final VoidCallback openNotes;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < compactWidth;
      final tablet = layout != ShellLayout.desktop;
      final palette = ShellPalette.of(context);
      final l10n = AppLocalizations.of(context);
      // Touch layouts take the 20 px touch icon, padded to `touch-target`.
      final (buttonPadding, iconSize) = layout.touch
          ? (_heroTouchButtonPadding, 20.0)
          : (_heroButtonPadding, 16.0);
      final (coverWidth, coverType) = compact
          ? (72.0, ShellCoverType.heroCompact)
          : tablet
          ? (124.0, ShellCoverType.heroTablet)
          : (168.0, ShellCoverType.hero);
      final titleStyle = compact
          ? shellEditorialStyle(18, 23)
          : tablet
          ? shellEditorialStyle(28, 34)
          : shellEditorialStyle(34, 40).copyWith(letterSpacing: -.34);
      // The hero's book is under way (below 1.0), so it never rounds to 100%;
      // a started book never rounds to 0% either.
      final percentage = (book.progress.clamp(0.0, 1.0) * 100).round().clamp(
        book.progress > 0 ? 1 : 0,
        99,
      );
      final place = l10n.libraryPercentComplete(percentage);
      final author = book.author ?? l10n.cardUnknownAuthor;
      final metaStyle = shellInterfaceStyle(
        13,
        18,
      ).copyWith(color: palette.inkMuted);
      final dark = palette.dark;
      final quote = compact ? null : notes?.latest;
      final noteCount = notes?.count ?? 0;
      final body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: compact ? 6 : 10,
        children: [
          _Kicker(label: l10n.libraryContinueReading),
          Text(
            book.title,
            maxLines: compact ? 2 : 3,
            overflow: TextOverflow.ellipsis,
            style: titleStyle.copyWith(color: palette.ink),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                author,
                style: shosaiInterfaceStyleForText(metaStyle, author),
              ),
              ShellFormatBadge(format: book.format),
            ],
          ),
          if (quote != null)
            Container(
              padding: const EdgeInsets.only(top: 4),
              constraints: const BoxConstraints(maxWidth: quoteMaxWidth),
              child: Text(
                '“$quote”',
                maxLines: quoteMaxLines,
                overflow: TextOverflow.ellipsis,
                style: shellEditorialStyle(
                  18,
                  27,
                  weight: FontWeight.w400,
                ).copyWith(color: palette.ink),
              ),
            ),
          Padding(
            padding: EdgeInsets.only(top: compact ? 0 : 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text(
                  place,
                  style: shosaiInterfaceStyleForText(
                    metaStyle.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    place,
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: placeMaxWidth),
                  child: ShellProgressBar(value: book.progress, height: 4),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: compact ? 2 : 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ShadButton(
                  height: 0,
                  padding: buttonPadding,
                  // The primary button has an opaque hovered fill, the design
                  // system's accent-hover; the Shad primary variant's is
                  // translucent.
                  hoverBackgroundColor: dark
                      ? ShosaiTokens.appDarkPrimaryHovered
                      : ShosaiTokens.appAccentHovered,
                  pressedBackgroundColor: dark
                      ? ShosaiTokens.appDarkPrimaryHovered
                      : ShosaiTokens.appAccentHovered,
                  onPressed: () => openBook(book),
                  leading: Icon(LucideIcons.arrowRight, size: iconSize),
                  child: Text(l10n.libraryContinue),
                ),
                ShadButton.outline(
                  height: 0,
                  padding: buttonPadding,
                  backgroundColor: palette.surface,
                  onPressed: openNotes,
                  leading: Icon(LucideIcons.messageSquareText, size: iconSize),
                  trailing: noteCount > 0 ? ShellCount(count: noteCount) : null,
                  child: Text(l10n.shellPlaceNotes),
                ),
              ],
            ),
          ),
        ],
      );
      return DecoratedBox(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(
            compact ? ShosaiTokens.radiusMd : ShosaiTokens.radiusLg,
          ),
          boxShadow: compact ? palette.raised : palette.hero,
        ),
        child: Padding(
          padding: compact
              ? const EdgeInsets.all(16)
              : tablet
              ? const EdgeInsets.symmetric(horizontal: 22, vertical: 20)
              : const EdgeInsets.fromLTRB(26, 26, 28, 26),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: compact
                ? 16
                : tablet
                ? 24
                : 32,
            children: [
              LibraryBookCover(
                book: book,
                cover: cover,
                demandRevision: demandRevision,
                loadCover: loadCover,
                type: coverType,
                shadow: palette.heroCoverShadow,
                width: coverWidth,
              ),
              Expanded(child: body),
            ],
          ),
        ),
      );
    },
  );
}

/// The hero's buttons are content-sized, so a scaled label grows the button
/// instead of being cut; at 100% text they are the 32 px control height.
const EdgeInsets _heroButtonPadding = EdgeInsets.symmetric(
  horizontal: 12,
  vertical: 7,
);

/// On touch layouts the same buttons are at least `touch-target` (44 px)
/// tall: 12 px above and below the 20 px icon.
const EdgeInsets _heroTouchButtonPadding = EdgeInsets.symmetric(
  horizontal: 14,
  vertical: (ShosaiTokens.sizeTouchTarget - 20) / 2,
);

/// A kicker (`sh-kicker`): `ui-label` small capitals over a title. Japanese
/// has no capitals to set, so it reads in `ui-caption` without the tracking.
class _Kicker extends StatelessWidget {
  const _Kicker({required this.label});

  final String label;

  /// [label] as a kicker shows it: uppercase Latin, Japanese as written.
  static String textOf(BuildContext context, String label) =>
      Localizations.localeOf(context).languageCode == 'ja'
      ? label
      : label.toUpperCase();

  /// `ui-label` for Latin, and `ui-caption` untracked for Japanese.
  static TextStyle styleOf(BuildContext context, String label) =>
      shosaiInterfaceStyleForText(
        Localizations.localeOf(context).languageCode == 'ja'
            // Untracked, not the ambient text style's tracking.
            ? shellInterfaceStyle(
                12,
                16,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0)
            : shellInterfaceStyle(
                11,
                14,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: .88),
        label,
      ).copyWith(color: ShellPalette.of(context).inkMuted);

  @override
  Widget build(BuildContext context) =>
      Text(textOf(context, label), style: styleOf(context, label));
}

/// An unopened file: its preview cover, title and author once its contents
/// were read through byte ranges, else a generated cover and its file name,
/// until opening it makes it a book.
class _SourceFileCard extends StatelessWidget {
  const _SourceFileCard({
    required this.file,
    required this.cover,
    required this.demandRevision,
    required this.loadCover,
    required this.shelf,
    required this.onPressed,
  });
  final LibrarySourceFile file;
  final Uint8List? cover;
  final int demandRevision;
  final bool Function(BookLocator)? loadCover;
  final LibraryShelf shelf;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ShadButton.raw(
    variant: ShadButtonVariant.ghost,
    width: double.infinity,
    height: double.infinity,
    padding: EdgeInsets.zero,
    backgroundColor: _triggerNoFill,
    hoverBackgroundColor: _triggerNoFill,
    pressedBackgroundColor: _triggerNoFill,
    foregroundColor: ShellPalette.of(context).ink,
    onPressed: onPressed,
    child: Flexible(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: shelf.columnWidth * 1.5,
            child: _SourceFileCover(
              file: file,
              cover: cover,
              demandRevision: demandRevision,
              loadCover: loadCover,
              // This discovery-only card has no cover action to reserve.
              type: shelf.phone
                  ? ShellCoverType.phoneShelf
                  : ShellCoverType.shelf,
            ),
          ),
          const SizedBox(height: _cardSpacing),
          SizedBox(
            height: _cardTitleBox(context, shelf),
            child: Text(
              file.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.start,
              style: _cardTitleStyle(shelf),
            ),
          ),
          const SizedBox(height: _cardSpacing),
          Row(
            spacing: 6,
            children: [
              ShellFormatBadge(format: file.format!),
              Flexible(
                child:
                    file.failure == null &&
                        file.protection != BookProtection.none
                    ? const _LockedBookStatus()
                    : Text(
                        file.failure == null
                            ? file.source
                            : AppLocalizations.of(context)
                                  .libraryBookUnavailable,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _cardMetaStyle(context),
                      ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// An unopened file's cover box: its preview cover once loaded, else the
/// generated cover. Like [LibraryBookCover], the preview cover is requested
/// once the box is built, so only visible cards load one.
class _SourceFileCover extends StatefulWidget {
  const _SourceFileCover({
    required this.file,
    required this.cover,
    required this.demandRevision,
    required this.loadCover,
    required this.type,
    this.authors = const [],
  });

  final LibrarySourceFile file;
  final Uint8List? cover;
  final int demandRevision;
  final bool Function(BookLocator)? loadCover;
  final ShellCoverType type;

  /// The file's credited authors, when the caller has them; empty uses the
  /// file's one author.
  final List<String> authors;

  @override
  State<_SourceFileCover> createState() => _SourceFileCoverState();
}

class _SourceFileCoverState extends State<_SourceFileCover> {
  late bool _requested;

  bool get _wanted =>
      widget.file.preview?.hasCover == true ||
      widget.file.preview?.coverPending == true;

  @override
  void initState() {
    super.initState();
    _requested = widget.cover != null;
  }

  @override
  void didUpdateWidget(_SourceFileCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.locator != widget.file.locator ||
        oldWidget.file.entry.size != widget.file.entry.size ||
        oldWidget.file.entry.revision != widget.file.entry.revision ||
        oldWidget.file.preview?.hasCover != widget.file.preview?.hasCover ||
        oldWidget.file.preview?.coverPending !=
            widget.file.preview?.coverPending ||
        oldWidget.demandRevision != widget.demandRevision) {
      _requested = widget.cover != null;
    } else if (widget.cover != null) {
      _requested = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final load = widget.loadCover;
    if (_wanted && load != null && widget.cover == null && !_requested) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && load(widget.file.locator)) {
          setState(() => _requested = true);
        }
      });
    }
    final bytes = widget.cover;
    final generated = ShellGeneratedCover(
      title: widget.file.title,
      author: widget.file.author,
      authors: widget.authors.isEmpty ? null : widget.authors,
      type: widget.type,
    );
    if (bytes == null || bytes.isEmpty) return generated;
    final radius = BorderRadius.circular(ShellGeneratedCover.radius);
    return ClipRRect(
      borderRadius: radius,
      child: Semantics(
        container: true,
        image: true,
        label: AppLocalizations.of(context)
            .cardCoverSemantics(widget.file.title),
        child: Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          // The generated cover stays until the preview decodes, so a card
          // never shows an empty box between the two.
          frameBuilder: (_, image, frame, synchronous) =>
              frame == null && !synchronous ? generated : image,
          errorBuilder: (_, _, _) => generated,
        ),
      ),
    );
  }
}

class _LockedBookStatus extends StatelessWidget {
  const _LockedBookStatus();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: [
      Icon(
        LucideIcons.lockKeyhole,
        size: 12,
        color: ShellPalette.of(context).inkMuted,
      ),
      Flexible(
        child: Text(
          AppLocalizations.of(context).bookLocked,
          maxLines: _cardMetadataWraps(context) ? _cardMetadataWrappedLines : 1,
          overflow: TextOverflow.ellipsis,
          style: _cardMetaStyle(context),
        ),
      ),
    ],
  );
}

/// One identified book on the shelf, with its cover, format, reading state
/// and actions. Discovery-only files never receive record-only actions.
class LibraryBookCard extends StatelessWidget {
  const LibraryBookCard({
    super.key,
    required this.book,
    required this.cover,
    required this.demandRevision,
    required this.shelf,
    this.open = false,
    required this.removing,
    required this.loadCover,
    required this.openBook,
    required this.removeBook,
    this.keepBook,
  });

  final FlutterLibraryBook book;
  final Uint8List? cover;
  final int demandRevision;
  final LibraryShelf shelf;

  /// Whether the book is open in Reading now: the meta line ends on the
  /// *Open* tag, and opening the card switches to it.
  final bool open;

  /// Whether this card's removal is in flight: the action is hidden, opening
  /// is disabled and the meta line says so.
  final bool removing;

  final bool Function(int) loadCover;
  final ValueChanged<FlutterLibraryBook> openBook;
  final ValueChanged<FlutterLibraryBook> removeBook;
  final ValueChanged<FlutterLibraryBook>? keepBook;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final l10n = AppLocalizations.of(context);
    final metaStyle = _cardMetaStyle(context);
    final status = book.unavailable
        ? l10n.libraryBookUnavailable
        : book.protection != FlutterBookProtection.none
        ? l10n.bookLocked
        : shellReadingStatus(l10n, book.progress);
    final wraps = _cardMetadataWraps(context);
    final statusLabel = removing
        ? Container(
            padding: const EdgeInsets.symmetric(
              vertical: ShosaiTokens.layoutLibraryCardRemovePaddingVertical,
              horizontal: ShosaiTokens.layoutLibraryCardRemovePaddingHorizontal,
            ),
            decoration: BoxDecoration(
              color: palette.surface,
              border: Border.all(
                color: palette.line,
                width: ShosaiTokens.layoutLibraryCardBorderWidth,
              ),
              borderRadius: BorderRadius.circular(ShosaiTokens.radiusSmall),
            ),
            child: Text(
              l10n.cardRemoving,
              maxLines: wraps ? _cardMetadataWrappedLines : 1,
              overflow: TextOverflow.ellipsis,
              style: shosaiInterfaceStyleForText(metaStyle, l10n.cardRemoving),
            ),
          )
        : !book.unavailable && book.protection != FlutterBookProtection.none
        ? const _LockedBookStatus()
        : Text(
            status,
            maxLines: wraps ? _cardMetadataWrappedLines : 1,
            overflow: TextOverflow.ellipsis,
            style: shosaiInterfaceStyleForText(metaStyle, status),
          );
    // The tag follows the status, or takes the next run where it does not
    // fit, so neither cuts the other. An unavailable book cannot be read, so
    // its stale reader tab does not count as open.
    final tag = open && !removing && !book.unavailable
        ? Text(
            l10n.cardOpenTag,
            maxLines: 1,
            softWrap: false,
            style: shosaiInterfaceStyleForText(
              _cardOpenTagStyle,
              l10n.cardOpenTag,
            ).copyWith(color: palette.accent),
          )
        : null;
    final badge = ShellFormatBadge(format: book.format);
    final radius = BorderRadius.circular(ShosaiTokens.radiusSm);
    return Stack(
      children: [
        ShadButton.raw(
          variant: ShadButtonVariant.ghost,
          // The card fills its tile: the button's own size theme would pin the
          // content inside a single-line control box, and an infinite bound is
          // resolved against the grid cell.
          width: double.infinity,
          height: double.infinity,
          padding: EdgeInsets.zero,
          // The cover is the card's face, so hovering paints nothing behind
          // it; the focus ring still outlines the whole card.
          backgroundColor: _triggerNoFill,
          hoverBackgroundColor: _triggerNoFill,
          pressedBackgroundColor: _triggerNoFill,
          foregroundColor: palette.ink,
          decoration: ShadDecoration(
            border: ShadBorder.all(radius: radius, width: 0),
            focusedBorder:
                (ShadTheme.of(context).decoration.focusedBorder ??
                        ShadBorder.none)
                    .copyWith(radius: radius),
          ),
          enabled: !removing,
          onPressed: removing ? null : () => openBook(book),
          child: Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: _cardSpacing,
              children: [
                LibraryBookCover(
                  book: book,
                  cover: cover,
                  demandRevision: demandRevision,
                  loadCover: loadCover,
                  type: shelf.coverType,
                  shadow: palette.shelfCoverShadow,
                ),
                SizedBox(
                  height: _cardTitleBox(context, shelf),
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    // The card prints the author only on a generated cover,
                    // which is decoration; assistive technology hears it with
                    // the title. The label sits outside the Text so the title
                    // stays a plain paragraph.
                    child: Semantics(
                      label: book.author == null
                          ? null
                          : l10n.cardTitleByAuthorSemantics(
                              book.title,
                              book.author!,
                            ),
                      excludeSemantics: book.author != null,
                      child: Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.start,
                        textHeightBehavior: _cardTitleHeightBehavior,
                        style: _cardTitleStyle(shelf)
                            .copyWith(color: palette.ink),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  height: _cardMetadataBox(context, shelf),
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    child: wraps
                        ? Wrap(
                            spacing: 6,
                            runSpacing: _cardMetadataRunSpacing,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [badge, statusLabel, ?tag],
                          )
                        : tag == null
                        ? Row(
                            spacing: 6,
                            children: [
                              badge,
                              Flexible(child: statusLabel),
                            ],
                          )
                        : Wrap(
                            spacing: 6,
                            runSpacing: _cardMetadataRunSpacing,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 6,
                                children: [
                                  badge,
                                  Flexible(child: statusLabel),
                                ],
                              ),
                              tag,
                            ],
                          ),
                  ),
                ),
                // The bar shows while the book is under way: not before it is
                // started, and not once it is finished.
                SizedBox(
                  height: _cardProgressHeight,
                  child: book.progress > 0 && book.progress < 1
                      ? ShellProgressBar(
                          value: book.progress,
                          height: _cardProgressHeight,
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
        if (!removing)
          // Flush with the cover's top-right corner.
          Positioned(
            top: 0,
            right: 0,
            child: _BookActionsMenu(
              managed: book.managed,
              onRemove: () => removeBook(book),
              kept: book.keptOnDevice,
              onKeep: book.located && keepBook != null
                  ? () => keepBook!(book)
                  : null,
            ),
          ),
      ],
    );
  }
}

/// A book's cover box at 2:3: the decoded cover, or the typographic cover
/// while it is missing, pending or failed.
///
/// The box keeps its size either way (LB-12). The cover is requested once the
/// box is built, which is what makes loading lazy and bounded: the grid only
/// builds visible cards, and the controller refuses a request it cannot admit.
class LibraryBookCover extends StatefulWidget {
  const LibraryBookCover({
    super.key,
    required this.book,
    required this.cover,
    required this.demandRevision,
    required this.loadCover,
    required this.type,
    required this.shadow,
    this.width,
    this.authors,
  });

  final FlutterLibraryBook book;

  /// The cover file's credited authors, when the caller has the file.
  final List<String>? authors;
  final Uint8List? cover;
  final int demandRevision;
  final bool Function(int) loadCover;

  /// How the typographic cover sets its text at this size.
  final ShellCoverType type;
  final List<BoxShadow> shadow;

  /// The box width; null fills the available width, as a shelf column does.
  final double? width;

  @override
  State<LibraryBookCover> createState() => _LibraryBookCoverState();
}

class _LibraryBookCoverState extends State<LibraryBookCover> {
  late bool _requested;

  @override
  void initState() {
    super.initState();
    _requested = widget.cover != null;
  }

  @override
  void didUpdateWidget(LibraryBookCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.bookId != widget.book.bookId ||
        oldWidget.demandRevision != widget.demandRevision) {
      _requested = widget.cover != null;
    } else if (widget.cover != null) {
      _requested = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.cover == null && !_requested) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.loadCover(widget.book.bookId)) {
          setState(() => _requested = true);
        }
      });
    }
    return SizedBox(
      width: widget.width,
      child: ShellBookCoverFace(
        book: widget.book,
        cover: widget.cover,
        type: widget.type,
        shadow: widget.shadow,
        authors: widget.authors,
        semanticLabel: AppLocalizations.of(context)
            .cardCoverSemantics(widget.book.title),
      ),
    );
  }
}

/// The card's `•••` action and its removal menu.
///
/// The popover controller is presentation state the card owns; the removal
/// itself is dispatched through [onRemove], never awaited here.
class _BookActionsMenu extends StatefulWidget {
  const _BookActionsMenu({
    super.key,
    this.managed = false,
    this.onRemove,
    this.onKeep,
    this.kept = false,
    this.flat = false,
    this.onAddToCollection,
    this.centred = false,
  });

  final bool managed;

  /// Null leaves removal out, as on a series card.
  final VoidCallback? onRemove;
  final VoidCallback? onKeep;
  final bool kept;

  /// **Add to collection…**; null leaves it out.
  final VoidCallback? onAddToCollection;

  /// The trigger's paint is centred in its target, as the edition card's
  /// **Read as…** is, rather than in the cover's corner.
  final bool centred;

  /// The trigger sits on the page, in a list row, rather than on a cover.
  final bool flat;

  @override
  State<_BookActionsMenu> createState() => _BookActionsMenuState();
}

class _BookActionsMenuState extends State<_BookActionsMenu> {
  final ShadPopoverController _controller = ShadPopoverController();
  final ShadStatesController _triggerStates = ShadStatesController();

  @override
  void dispose() {
    _triggerStates.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// The card's quiet `•••` trigger.
  ///
  /// The painted box is the reference's trigger — its 13 px glyph in the
  /// reference's `[5, 8]` padding at `radiusSmall` — at the retained Flutter
  /// cover-corner placement (the reference insets its own box 8 px inside that
  /// corner), inside the unchanged 40 px icon-button target, so the touch,
  /// keyboard and focus affordances do not shrink with the paint.
  ///
  /// The owner asked for a subtler trigger than the reference's opaque `SURFACE`
  /// square with its `BORDER`: the fill is a translucent ink scrim that deepens
  /// while the trigger is hovered, pressed or holding an open menu, so the
  /// persistent control reads as an overlay on the cover instead of a white
  /// block. The action, the hit target, the tooltip, the keyboard path and the
  /// shared focus ring are unchanged.
  Widget _trigger() {
    final l10n = AppLocalizations.of(context);
    // The shared icon-button control size: the hit target this refinement keeps.
    final target = ShadTheme.of(context).buttonSizesTheme.icon!;
    return Tooltip(
      message: l10n.cardActionsTooltip,
      child: ShadIconButton.ghost(
        onPressed: _controller.toggle,
        statesController: _triggerStates,
        iconSize: ShosaiTokens.typeSize13,
        width: target.width,
        height: target.height,
        padding: EdgeInsets.zero,
        // The button paints nothing in any state: the surface child owns the
        // paint, so the hit target can stay the full control size without a
        // visible fill. `app_*` colours are token-derived; the scanner rejects
        // `Colors.*` in `lib/`, and a zero alpha is the absence of paint rather
        // than a design value.
        backgroundColor: _triggerNoFill,
        hoverBackgroundColor: _triggerNoFill,
        pressedBackgroundColor: _triggerNoFill,
        // The paint is the reference's box at the retained cover-corner
        // placement: the target's top-right corner, not centred in it.
        icon: SizedBox(
          width: target.width,
          height: target.height,
          child: Align(
            alignment: widget.flat || widget.centred
                ? Alignment.center
                : Alignment.topRight,
            child: ListenableBuilder(
              listenable: Listenable.merge(<Listenable>[
                _triggerStates,
                _controller,
              ]),
              builder: (context, _) => _CardTriggerSurface(
                flat: widget.flat,
                active:
                    _controller.isOpen ||
                    _triggerStates.value.contains(ShadState.hovered) ||
                    _triggerStates.value.contains(ShadState.pressed),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = ShadTheme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final danger = scheme.destructive;
    return ShadPopover(
      controller: _controller,
      popover: (context) => ConstrainedBox(
        // The reference's action is 164 px wide; the constraint is a minimum so
        // a scaled label grows the menu instead of being cut.
        constraints: const BoxConstraints(
          minWidth: ShosaiTokens.layoutLibraryCardMenuWidth,
        ),
        child: Padding(
          padding: const EdgeInsets.all(
            ShosaiTokens.layoutLibraryCardMenuPadding,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.onAddToCollection case final add?)
                ShadButton.ghost(
                  key: const ValueKey('card-add-to-collection'),
                  height: 0,
                  padding: const EdgeInsets.symmetric(
                    vertical:
                        ShosaiTokens.layoutLibraryCardMenuActionPaddingVertical,
                    horizontal: ShosaiTokens
                        .layoutLibraryCardMenuActionPaddingHorizontal,
                  ),
                  mainAxisAlignment: MainAxisAlignment.start,
                  onPressed: () {
                    _controller.hide();
                    add();
                  },
                  child: Text(
                    l10n.libraryCollectionAddEllipsis,
                    style: shosaiInterfaceStyleForText(
                      shellInterfaceStyle(12, 16),
                      l10n.libraryCollectionAddEllipsis,
                    ),
                  ),
                ),
              if (widget.onKeep != null)
                ShadButton.ghost(
                  height: 0,
                  padding: const EdgeInsets.symmetric(
                    vertical:
                        ShosaiTokens.layoutLibraryCardMenuActionPaddingVertical,
                    horizontal: ShosaiTokens
                        .layoutLibraryCardMenuActionPaddingHorizontal,
                  ),
                  mainAxisAlignment: MainAxisAlignment.start,
                  onPressed: () {
                    _controller.hide();
                    widget.onKeep!();
                  },
                  child: Text(
                    widget.kept ? l10n.cardStopKeeping : l10n.cardKeepOnDevice,
                    style: shosaiInterfaceStyleForText(
                      shellInterfaceStyle(12, 16),
                      widget.kept
                          ? l10n.cardStopKeeping
                          : l10n.cardKeepOnDevice,
                    ),
                  ),
                ),
              if (widget.onRemove case final remove?)
                ShadButton.raw(
                  variant: ShadButtonVariant.ghost,
                  // `height: 0` is the package's content-sized mode: without it the
                  // button pins its label inside the theme's single-line control
                  // height, which a scaled label overflows. The reference's 164 px is
                  // the menu's minimum (below), so a scaled label grows the menu
                  // instead of being cut.
                  height: 0,
                  padding: const EdgeInsets.symmetric(
                    vertical:
                        ShosaiTokens.layoutLibraryCardMenuActionPaddingVertical,
                    horizontal: ShosaiTokens
                        .layoutLibraryCardMenuActionPaddingHorizontal,
                  ),
                  mainAxisAlignment: MainAxisAlignment.start,
                  foregroundColor: danger,
                  hoverForegroundColor: danger,
                  hoverBackgroundColor: danger.withValues(
                    alpha: ShosaiTokens.layoutLibraryCardMenuActionHoverAlpha,
                  ),
                  pressedBackgroundColor: danger.withValues(
                    alpha: ShosaiTokens.layoutLibraryCardMenuActionHoverAlpha,
                  ),
                  onPressed: () {
                    _controller.hide();
                    remove();
                  },
                  child: Flexible(
                    child: Text(
                      widget.managed
                          ? l10n.cardRemoveManagedCopy
                          : l10n.cardRemoveFromLibrary,
                      style: shosaiInterfaceStyleForText(
                        shellInterfaceStyle(12, 16).copyWith(color: danger),
                        widget.managed
                            ? l10n.cardRemoveManagedCopy
                            : l10n.cardRemoveFromLibrary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      child: _trigger(),
    );
  }
}

/// No paint: the trigger button's own surface is transparent in every state, so
/// only [_CardTriggerSurface] paints. Derived from the token source because the
/// literal scan rejects `Colors.*` in `lib/`.
Color get _triggerNoFill => ShosaiTokens.appShadowBase.withValues(alpha: 0);

/// The card trigger's painted box.
///
/// The geometry is the reference's: a [ShosaiTokens.typeSize13] glyph in the
/// reference's trigger padding at the shared small radius. The fill is the
/// refinement's translucent ink scrim rather than the reference's opaque
/// surface; [active] deepens it for hover, press and the open menu.
class _CardTriggerSurface extends StatelessWidget {
  const _CardTriggerSurface({required this.active, this.flat = false});

  /// Whether the trigger is hovered, pressed or holding an open menu.
  final bool active;

  /// On the page rather than a cover: `ink-muted` on no fill, taking `hover`
  /// while active.
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: flat
            ? (active ? palette.hover : _triggerNoFill)
            : ShosaiTokens.appShadowBase.withValues(
                alpha: active
                    ? ShosaiTokens.layoutLibraryCardTriggerScrimActiveAlpha
                    : ShosaiTokens.layoutLibraryCardTriggerScrimAlpha,
              ),
        borderRadius: BorderRadius.circular(ShosaiTokens.radiusSmall),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          vertical: ShosaiTokens.layoutLibraryCardTriggerPaddingVertical,
          horizontal: ShosaiTokens.layoutLibraryCardTriggerPaddingHorizontal,
        ),
        child: Icon(
          LucideIcons.ellipsis,
          color: flat ? palette.inkMuted : ShosaiTokens.appTextOnAccent,
        ),
      ),
    );
  }
}
