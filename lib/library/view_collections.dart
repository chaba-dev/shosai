part of 'view.dart';

// Collections (RFD 24): the view switch under the Library header, the grid of
// collection cards, and the dialogs that name and delete a collection. Every
// widget renders [LibraryModel] state and dispatches typed messages; naming
// and confirming run as controller-owned effects through injected adapters.

/// **All books** / **Collections** under the Library header, remembered on
/// the device. On a phone it spans the content width.
class _LibraryViewSwitch extends StatelessWidget {
  const _LibraryViewSwitch({
    required this.model,
    required this.layout,
    required this.onChanged,
  });

  final LibraryModel model;
  final ShellLayout layout;
  final ValueChanged<FlutterLibraryView> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final padding = _collectionPadding(layout);
    return Padding(
      padding: EdgeInsets.fromLTRB(padding.left, 8, padding.right, 0),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ShellSegmentedControl<FlutterLibraryView>(
          key: const ValueKey('library-view'),
          label: l10n.libraryViewLabel,
          touch: layout.touch,
          expand: layout == ShellLayout.phone,
          segments: [
            (value: FlutterLibraryView.books, label: l10n.filterAllBooks),
            (
              value: FlutterLibraryView.collections,
              label: l10n.libraryCollections,
            ),
          ],
          selected: model.view,
          onSelected: onChanged,
        ),
      ),
    );
  }
}

/// The Collections view: one stacked card per collection by name, ending
/// with a **New collection** tile; _No collections yet_ with a **New
/// collection** button when there are none, and _No collections match_ when
/// the filter names none.
class LibraryCollectionsGrid extends StatelessWidget {
  const LibraryCollectionsGrid({
    super.key,
    required this.model,
    required this.open,
    required this.create,
    required this.loadCover,
    required this.retry,
  });

  final LibraryModel model;
  final ValueChanged<CollectionSummary> open;
  final VoidCallback create;
  final bool Function(int) loadCover;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final collections = model.collections;
    final layout = _layoutOf(context);
    final padding = _collectionPadding(layout);
    final error = model.displayError;
    if (collections == null) {
      if (error == null) return const SizedBox.shrink();
      return _CollectionsNotice(
        heading: AppLocalizations.of(context).libraryCollections,
        body: error,
        action: AppLocalizations.of(context).libraryRetry,
        onAction: retry,
      );
    }
    if (collections.isEmpty) {
      final l10n = AppLocalizations.of(context);
      final filtered = model.query.isNotEmpty;
      // A warning about the books does not take away New collection.
      return _CollectionsNotice(
        alert: error == null
            ? null
            : _CollectionAlert(
                message: error,
                retry: retry,
                reconnectRequired: model.reconnectRequired,
              ),
        heading: filtered
            ? l10n.libraryCollectionsNoMatches
            : l10n.libraryCollectionsEmpty,
        body: filtered ? l10n.libraryCollectionsNoMatchesBody : null,
        action: filtered ? null : l10n.libraryCollectionNew,
        primary: true,
        onAction: model.busy ? null : create,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = math.max(
          0.0,
          constraints.maxWidth - padding.horizontal,
        );
        final shelf = _collectionShelf(layout, available);
        final spacing = _sectionSpacing(layout);
        return CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: padding,
              sliver: SliverMainAxisGroup(
                slivers: [
                  if (error != null)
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
                      child: _CollectionsSectionTitle(query: model.query),
                    ),
                  ),
                  SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: shelf.columns,
                      crossAxisSpacing: shelf.columnGap,
                      mainAxisSpacing: shelf.rowGap,
                      mainAxisExtent: _collectionTileExtent(context, shelf),
                    ),
                    itemCount: collections.length + 1,
                    itemBuilder: (context, index) => index < collections.length
                        ? _CollectionCard(
                            key: ValueKey(collections[index].id),
                            collection: collections[index],
                            model: model,
                            shelf: shelf,
                            loadCover: loadCover,
                            onOpen: model.busy
                                ? null
                                : () => open(collections[index]),
                          )
                        : _NewCollectionTile(
                            shelf: shelf,
                            onPressed: model.busy ? null : create,
                          ),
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

/// The collections' shelf: the book shelf's columns, but two across on a
/// phone, where a stack needs the room.
LibraryShelf _collectionShelf(ShellLayout layout, double available) {
  final books = LibraryShelf.of(layout, available);
  if (!books.phone) return books;
  const columns = 2;
  return LibraryShelf._(
    columns: columns,
    columnWidth: math.max(
      0,
      (available - books.columnGap * (columns - 1)) / columns,
    ),
    columnGap: books.columnGap,
    rowGap: books.rowGap,
    layout: layout,
    openTag: false,
    editionCards: false,
    seriesLine: false,
    newBadge: false,
  );
}

/// A collection tile: the 2:3 stack, two lines of name and the count.
double _collectionTileExtent(BuildContext context, LibraryShelf shelf) =>
    shelf.columnWidth * 3 / 2 +
    _cardSpacing * 2 +
    _cardTitleBox(context, shelf) +
    _lineHeight(context, _cardMetaStyle(context));

/// *Collections* in `ed-section` with a `line` rule to the order, which is
/// always by name; *Search results* while the filter is applied.
class _CollectionsSectionTitle extends StatelessWidget {
  const _CollectionsSectionTitle({required this.query});

  final String query;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final order = l10n.libraryCollectionsByName;
    final orderStyle = shellInterfaceStyle(
      13,
      18,
    ).copyWith(color: palette.inkMuted);
    // The head takes the width it needs and the rule the rest, as on the
    // shelf; a scaled head wraps and leaves the rule a stub.
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        spacing: 12,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.max(
                0,
                constraints.maxWidth -
                    _textWidth(context, order, orderStyle) -
                    24 -
                    _CollectionSectionTitle._minRule,
              ),
            ),
            child: Semantics(
              header: true,
              child: Text(
                query.isEmpty
                    ? l10n.libraryCollections
                    : l10n.librarySearchResults,
                style: shellEditorialStyle(22, 26).copyWith(color: palette.ink),
              ),
            ),
          ),
          Expanded(child: Container(height: 1, color: palette.line)),
          Text(order, style: orderStyle),
        ],
      ),
    );
  }
}

/// One collection: its first covers stacked (StackedCover), or a dashed
/// frame reading _No books yet_, then its name in `ed-title` and its count.
class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    super.key,
    required this.collection,
    required this.model,
    required this.shelf,
    required this.loadCover,
    required this.onOpen,
  });

  final CollectionSummary collection;
  final LibraryModel model;
  final LibraryShelf shelf;
  final bool Function(int) loadCover;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final covers = [
      for (final edition in collection.covers.take(3))
        _collectionCover(edition, palette),
    ];
    // One button announcing the name and the count; the covers are silent.
    return MergeSemantics(
      child: ShadButton.raw(
        variant: ShadButtonVariant.ghost,
        width: double.infinity,
        height: double.infinity,
        padding: EdgeInsets.zero,
        backgroundColor: _triggerNoFill,
        hoverBackgroundColor: _triggerNoFill,
        pressedBackgroundColor: _triggerNoFill,
        foregroundColor: palette.ink,
        onPressed: onOpen,
        child: Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: _cardSpacing,
            children: [
              SizedBox(
                height: shelf.columnWidth * 3 / 2,
                child: covers.isEmpty
                    ? _DashedFrame(label: l10n.libraryCollectionNoBooks)
                    : ShellStackedCover(covers: covers),
              ),
              // The count follows the name, which the tile gives two lines.
              Text(
                collection.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.start,
                textHeightBehavior: _cardTitleHeightBehavior,
                style: _cardTitleStyle(shelf).copyWith(color: palette.ink),
              ),
              Text(
                l10n.libraryCollectionBookCount(collection.bookCount),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.start,
                style: _cardMetaStyle(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// [edition]'s cover as its card on the shelf shows it: the book's own, or
  /// a typographic cover for a file not yet opened.
  Widget _collectionCover(BookEdition edition, ShellPalette palette) {
    final file = edition.coverFile;
    if (model.collectionBooks[file.book?.id] case final book?) {
      return LibraryBookCover(
        book: book,
        authors: file.publication.contributors,
        cover: model.covers[book.bookId],
        demandRevision: model.coverRevision,
        loadCover: loadCover,
        type: shelf.coverType,
        shadow: palette.shelfCoverShadow,
      );
    }
    return ShellGeneratedCover(
      title: file.title,
      author: file.author,
      authors: file.publication.contributors.isEmpty
          ? null
          : file.publication.contributors,
      type: shelf.coverType,
    );
  }
}

/// The tile that ends the grid: a dashed frame with **+ New collection**.
class _NewCollectionTile extends StatelessWidget {
  const _NewCollectionTile({required this.shelf, required this.onPressed});

  final LibraryShelf shelf;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        height: shelf.columnWidth * 3 / 2,
        child: ShadButton.raw(
          key: const ValueKey('library-collection-new'),
          variant: ShadButtonVariant.ghost,
          width: double.infinity,
          height: double.infinity,
          padding: EdgeInsets.zero,
          backgroundColor: _triggerNoFill,
          hoverBackgroundColor: palette.hover,
          pressedBackgroundColor: palette.hover,
          foregroundColor: palette.inkMuted,
          onPressed: onPressed,
          child: Expanded(
            child: _DashedFrame(
              label: l10n.libraryCollectionNew,
              icon: LucideIcons.plus,
              faint: true,
            ),
          ),
        ),
      ),
    );
  }
}

/// A 2:3 dashed `line-strong` frame around a centred muted label.
class _DashedFrame extends StatelessWidget {
  const _DashedFrame({required this.label, this.icon, this.faint = false});

  final String label;
  final IconData? icon;

  /// The New collection tile's lighter `line` dash.
  final bool faint;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final icon = this.icon;
    final style = shellInterfaceStyle(13, 18).copyWith(color: palette.inkMuted);
    return CustomPaint(
      painter: _DashedFramePainter(faint ? palette.line : palette.lineStrong),
      child: Padding(
        padding: const EdgeInsets.all(ShosaiTokens.space2),
        child: Center(
          child: Text.rich(
            TextSpan(
              children: [
                if (icon != null) ...[
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Icon(icon, size: 16, color: palette.inkMuted),
                  ),
                  const TextSpan(text: ' '),
                ],
                TextSpan(text: label),
              ],
            ),
            textAlign: TextAlign.center,
            style: shosaiInterfaceStyleForText(style, label),
          ),
        ),
      ),
    );
  }
}

class _DashedFramePainter extends CustomPainter {
  const _DashedFramePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final frame = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(.5),
          const Radius.circular(ShellGeneratedCover.radius),
        ),
      );
    for (final metric in frame.computeMetrics()) {
      for (var start = 0.0; start < metric.length; start += 7) {
        canvas.drawPath(metric.extractPath(start, start + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedFramePainter oldDelegate) =>
      color != oldDelegate.color;
}

/// A centred heading, an optional muted body and an optional action, for
/// the Collections view with nothing to show.
class _CollectionsNotice extends StatelessWidget {
  const _CollectionsNotice({
    this.alert,
    required this.heading,
    this.body,
    this.action,
    this.primary = false,
    this.onAction,
  });

  /// A failure or warning above the notice, with its own recovery.
  final Widget? alert;
  final String heading;
  final String? body;
  final String? action;

  /// The action is the view's one way forward, as **New collection** is.
  final bool primary;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final layout = _layoutOf(context);
    final body = this.body;
    final action = this.action;
    final dark = theme.brightness == Brightness.dark;
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (alert case final alert?)
          SliverPadding(
            padding: _collectionPadding(layout).copyWith(bottom: 0),
            sliver: SliverToBoxAdapter(child: alert),
          ),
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
                  if (body != null)
                    Text(
                      body,
                      textAlign: TextAlign.center,
                      style: shosaiInterfaceStyleForText(
                        theme.textTheme.muted.copyWith(
                          color: theme.colorScheme.mutedForeground,
                        ),
                        body,
                      ),
                    ),
                  if (action != null)
                    primary
                        ? ShadButton(
                            key: const ValueKey('library-collections-new'),
                            height: 0,
                            padding: const EdgeInsets.symmetric(
                              vertical: ShosaiTokens
                                  .layoutButtonPrimaryPaddingVertical,
                              horizontal: ShosaiTokens
                                  .layoutButtonPrimaryPaddingHorizontal,
                            ),
                            hoverBackgroundColor: dark
                                ? ShosaiTokens.appDarkPrimaryHovered
                                : ShosaiTokens.appAccentHovered,
                            pressedBackgroundColor: dark
                                ? ShosaiTokens.appDarkPrimaryHovered
                                : ShosaiTokens.appAccentHovered,
                            onPressed: onAction,
                            leading: const Icon(LucideIcons.plus),
                            child: Flexible(
                              child: Text(action, textAlign: TextAlign.center),
                            ),
                          )
                        : ShadButton.ghost(
                            height: shosaiShadButtonHeight(context),
                            onPressed: onAction,
                            child: Text(action),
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

/// **Add to collection** (RFD 24): the collections by name under a
/// COLLECTIONS head, each the book is already in checked and not offered,
/// and **New collection…** at the foot, which asks for a name. A sheet on
/// phones and a dialog elsewhere, as the series picker.
class _CollectionPicker extends StatelessWidget {
  const _CollectionPicker({
    required this.collections,
    required this.containing,
    required this.books,
  });

  final List<CollectionSummary> collections;
  final Set<String> containing;
  final int books;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final muted = shellInterfaceStyle(13, 19).copyWith(color: palette.inkMuted);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.libraryCollectionPickerHint, style: muted),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
          child: Text(
            l10n.libraryCollections.toUpperCase(),
            style: shellInterfaceStyle(
              11,
              16,
              weight: FontWeight.w600,
            ).copyWith(color: palette.inkMuted, letterSpacing: .6),
          ),
        ),
        if (collections.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(l10n.libraryCollectionsEmpty, style: muted),
          )
        else
          Flexible(
            child: ListView.builder(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              itemCount: collections.length,
              itemBuilder: (context, index) {
                final collection = collections[index];
                final contains = containing.contains(collection.id);
                return Semantics(
                  checked: contains,
                  child: _SeriesPickerRow(
                    key: ValueKey('collection-picker-${collection.id}'),
                    leading: contains
                        ? Icon(
                            LucideIcons.check,
                            size: 18,
                            color: palette.accent,
                          )
                        : DecoratedBox(
                            decoration: BoxDecoration(
                              color: palette.surfaceSunken,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Icon(
                              LucideIcons.libraryBig,
                              size: 16,
                              color: palette.inkMuted,
                            ),
                          ),
                    title: collection.name,
                    editorial: true,
                    subtitle: [
                      if (contains) l10n.libraryCollectionPickerIn,
                      l10n.libraryCollectionBookCount(collection.bookCount),
                    ].join(' · '),
                    onTap: contains
                        ? null
                        : () => Navigator.pop<CollectionPick>(context, (
                            id: collection.id,
                          )),
                  ),
                );
              },
            ),
          ),
        Divider(height: 17, color: palette.line),
        _SeriesPickerRow(
          key: const ValueKey('collection-picker-new'),
          leading: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: palette.lineStrong),
              borderRadius: BorderRadius.circular(ShosaiTokens.radiusSmall),
            ),
            child: Icon(LucideIcons.plus, size: 18, color: palette.accent),
          ),
          title: l10n.libraryCollectionPickerNew,
          titleColor: palette.accent,
          subtitle: l10n.libraryCollectionEmptyBody,
          onTap: () => Navigator.pop<CollectionPick>(context, (id: null)),
        ),
      ],
    );
    return _pickerSurface(
      context,
      l10n.libraryCollectionPickerTitle(books),
      content,
    );
  }
}

/// **New collection** and **Rename collection**: the name field, and why
/// the last name was refused, if it was.
class _CollectionNameDialog extends StatefulWidget {
  const _CollectionNameDialog({
    required this.current,
    required this.creating,
    this.refusal,
  });

  final String current;

  /// The name is for a new collection, also when a taken one is asked for
  /// again.
  final bool creating;
  final String? refusal;

  @override
  State<_CollectionNameDialog> createState() => _CollectionNameDialogState();
}

class _CollectionNameDialogState extends State<_CollectionNameDialog> {
  late final _name = TextEditingController(text: widget.current)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.current.length,
    );
  late String? _refusal = widget.refusal;

  bool get _creating => widget.creating;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _canSave => _name.text.trim().isNotEmpty;

  void _save() {
    if (_canSave) Navigator.pop<String>(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final refusal = _refusal;
    return ShadDialog(
      constraints: const BoxConstraints(maxWidth: 520),
      title: Text(
        _creating
            ? l10n.libraryCollectionNew
            : l10n.libraryCollectionRenameTitle,
      ),
      actions: [
        ShadButton.outline(
          height: shosaiShadButtonHeight(context),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.locationCancel),
        ),
        ShadButton(
          key: const ValueKey('collection-name-save'),
          height: shosaiShadButtonHeight(context),
          onPressed: _canSave ? _save : null,
          child: Text(
            _creating
                ? l10n.libraryCollectionCreate
                : l10n.librarySeriesRenameSave,
          ),
        ),
      ],
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              ShadInput(
                key: const ValueKey('collection-name'),
                controller: _name,
                autofocus: true,
                maxLength: collectionNameLimit,
                placeholder: Text(l10n.libraryCollectionName),
                onChanged: (_) => setState(() => _refusal = null),
                onSubmitted: (_) => _save(),
              ),
              if (refusal != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    refusal,
                    style: shellInterfaceStyle(13, 18).copyWith(
                      color: ShadTheme.of(context).colorScheme.destructive,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Confirms deleting the collection named [name]; its books stay.
class _CollectionDeleteDialog extends StatelessWidget {
  const _CollectionDeleteDialog({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ShadDialog.alert(
      title: Text(l10n.libraryCollectionDeleteTitle(name)),
      description: Text(l10n.libraryCollectionDeleteBody),
      actions: [
        ShadButton.outline(
          height: shosaiShadButtonHeight(context),
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.locationCancel),
        ),
        ShadButton.destructive(
          key: const ValueKey('collection-delete-confirm'),
          height: shosaiShadButtonHeight(context),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.libraryCollectionDeleteAction),
        ),
      ],
    );
  }
}
