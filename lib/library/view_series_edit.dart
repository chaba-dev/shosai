part of 'view.dart';

// The reader's own series grouping (RFD 24): select mode on the shelf, its
// capsule, and the series picker. Covers gain a check; the head shows the
// count, Cancel and Select all; an `inverse` capsule floats over the shelf's
// end with Select through… and the action.

/// The room the shelf leaves under its last row so the capsule covers none.
const double _selectionCapsuleRoom = 88;

/// A select-mode check on a cover or row: an `accent` disc with a check when
/// chosen, an `ink-muted` one on a book Add from library's collection holds,
/// an outlined disc otherwise.
class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected, this.held = false});

  final bool selected;

  /// The collection holds the book already; it cannot be chosen.
  final bool held;

  static const double size = 24;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: held
            ? palette.inkMuted
            : selected
            ? palette.accent
            : palette.surface.withValues(alpha: .9),
        border: Border.all(
          color: selected || held ? palette.surface : palette.inkMuted,
          width: 1.5,
        ),
        boxShadow: palette.thumbShadow,
      ),
      child: selected || held
          ? Icon(LucideIcons.check, size: 15, color: palette.surface)
          : null,
    );
  }
}

/// The section head in select mode: **Cancel**, the count (or, after Select
/// through…, what to tap next) and **Select all**. On a phone, whose capsule
/// has no room for it, the head also adds the chosen books to a collection.
class _SelectionHeader extends StatelessWidget {
  const _SelectionHeader({required this.model, required this.select});

  final LibraryModel model;
  final ValueChanged<LibraryMessage> select;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final label = model.selectingThrough
        ? l10n.librarySelectThroughHint
        : l10n.librarySelectionCount(model.selection?.length ?? 0);
    // Add from library names the collection the books join above the count.
    final adding = model.addingTo;
    final touch = ShellLayout.forWidth(MediaQuery.sizeOf(context).width).touch;
    final height = touch
        ? ShosaiTokens.sizeTouchTarget
        : ShosaiTokens.sizeControlHeight;
    final action = shellInterfaceStyle(15, 20, weight: FontWeight.w500);
    return Row(
      children: [
        ShadButton.ghost(
          key: const ValueKey('library-select-cancel'),
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          onPressed: () => select(const LibrarySelectionCancelled()),
          child: Text(l10n.locationCancel, style: action),
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (adding != null)
                Text(
                  l10n.libraryCollectionAddingTo(adding.name),
                  key: const ValueKey('library-adding-to'),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: shosaiInterfaceStyleForText(
                    shellInterfaceStyle(15, 20, weight: FontWeight.w600),
                    adding.name,
                  ).copyWith(color: palette.ink),
                ),
              Semantics(
                liveRegion: true,
                child: Text(
                  label,
                  key: const ValueKey('library-selection-count'),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: adding != null
                      ? shellInterfaceStyle(
                          12,
                          14,
                        ).copyWith(color: palette.inkMuted)
                      : shosaiInterfaceStyleForText(
                          shellInterfaceStyle(15, 20, weight: FontWeight.w600),
                          label,
                        ).copyWith(color: palette.ink),
                ),
              ),
            ],
          ),
        ),
        ShadButton.ghost(
          key: const ValueKey('library-select-all'),
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          onPressed: model.busy
              ? null
              : () => select(const LibrarySelectAllRequested()),
          child: Text(l10n.librarySelectAll, style: action),
        ),
        if (adding == null &&
            ShellLayout.forWidth(MediaQuery.sizeOf(context).width) ==
                ShellLayout.phone)
          Tooltip(
            message: l10n.libraryCollectionAddEllipsis,
            child: ShadIconButton.ghost(
              key: const ValueKey('library-selection-collect'),
              width: height,
              height: height,
              icon: Icon(
                LucideIcons.libraryBig,
                size: 18,
                semanticLabel: l10n.libraryCollectionAddEllipsis,
              ),
              onPressed: model.busy || (model.selection?.isEmpty ?? true)
                  ? null
                  : () => select(const LibraryCollectionAddRequested()),
            ),
          ),
        if (adding == null &&
            model.activeSeries != null &&
            ShellLayout.forWidth(MediaQuery.sizeOf(context).width) ==
                ShellLayout.phone)
          Tooltip(
            message: l10n.librarySeriesSplitOff,
            child: ShadIconButton.ghost(
              key: const ValueKey('library-selection-split'),
              width: height,
              height: height,
              icon: Icon(
                LucideIcons.scissors,
                size: 18,
                semanticLabel: l10n.librarySeriesSplitOff,
              ),
              onPressed: !model.busy && _canSplit(model)
                  ? () => select(const LibrarySeriesSplitRequested())
                  : null,
            ),
          ),
      ],
    );
  }
}

/// A split needs books on both sides: some chosen, and not every book.
bool _canSplit(LibraryModel model) {
  final count = model.selection?.length ?? 0;
  final series = model.activeSeries;
  return series != null && count > 0 && count < series.memberCount;
}

/// The select-mode capsule (`inverse`, `shadow-menu`): the count, **Select
/// through…**, **Collection**, the action, and a close button. In an open
/// series or collection the action is **Remove**, which takes the books out
/// of it; elsewhere it is **Add to series**.
class _SelectionCapsule extends StatelessWidget {
  const _SelectionCapsule({required this.model, required this.select});

  final LibraryModel model;
  final ValueChanged<LibraryMessage> select;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final background = palette.dark
        ? ShosaiTokens.colorDarkInverse
        : ShosaiTokens.colorLightInverse;
    final foreground = palette.dark
        ? ShosaiTokens.colorDarkOnInverse
        : ShosaiTokens.colorLightOnInverse;
    final count = model.selection?.length ?? 0;
    final idle = !model.busy;
    final style = shellInterfaceStyle(
      14,
      18,
      weight: FontWeight.w500,
    ).copyWith(color: foreground);
    final inSeries = model.activeSeries != null;
    final inCollection = model.activeCollection != null;
    // Add from library has one action: the chosen books join its collection.
    final adding = model.addingTo != null;
    // A phone's capsule has no room for a third action: Collection sits in
    // the select-mode head there instead.
    final compact =
        ShellLayout.forWidth(MediaQuery.sizeOf(context).width) ==
        ShellLayout.phone;
    Widget pill({
      required Key key,
      required String label,
      IconData? icon,
      required VoidCallback? onTap,
      bool filled = false,
    }) => Material(
      color: foreground.withValues(alpha: filled ? .14 : 0),
      shape: const StadiumBorder(),
      child: InkWell(
        key: key,
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ShosaiTokens.sizeTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (icon != null)
                  Icon(
                    icon,
                    size: 16,
                    color: onTap == null
                        ? foreground.withValues(alpha: .4)
                        : foreground,
                  ),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: shosaiInterfaceStyleForText(style, label).copyWith(
                      color: onTap == null
                          ? foreground.withValues(alpha: .4)
                          : foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Semantics(
      key: const ValueKey('library-selection-capsule'),
      container: true,
      explicitChildNodes: true,
      // The shadow sits under the capsule's own fill, never over it.
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: background,
          shape: const StadiumBorder(),
          shadows: palette.menu,
        ),
        child: Material(
          type: MaterialType.transparency,
          shape: const StadiumBorder(),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                  child: Text(
                    '$count',
                    style: style.copyWith(
                      fontFeatures: const [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Flexible(
                  child: pill(
                    key: const ValueKey('library-select-through'),
                    label: l10n.librarySelectThrough,
                    filled: model.selectingThrough,
                    onTap: model.selectionAnchor == null
                        ? null
                        : () => select(const LibrarySelectThroughRequested()),
                  ),
                ),
                // Chosen books join a collection from any shelf, also
                // another collection's.
                if (!compact && !adding)
                  Flexible(
                    child: pill(
                      key: const ValueKey('library-selection-collect'),
                      label: l10n.librarySelectionCollect,
                      icon: LucideIcons.libraryBig,
                      onTap: count == 0 || !idle
                          ? null
                          : () => select(const LibraryCollectionAddRequested()),
                    ),
                  ),
                // A phone's head offers it instead.
                if (!compact && inSeries && !adding)
                  Flexible(
                    child: pill(
                      key: const ValueKey('library-selection-split'),
                      label: l10n.librarySeriesSplitOff,
                      icon: LucideIcons.scissors,
                      onTap: _canSplit(model) && idle
                          ? () => select(const LibrarySeriesSplitRequested())
                          : null,
                    ),
                  ),
                Flexible(
                  child: pill(
                    key: const ValueKey('library-selection-action'),
                    // The page names its series or collection, so a phone
                    // fits the short label.
                    label: adding
                        ? l10n.libraryCollectionAddBooks(count)
                        : inSeries || inCollection
                        ? l10n.librarySelectionRemove
                        : l10n.librarySeriesAdd,
                    icon: adding
                        ? LucideIcons.plus
                        : inSeries || inCollection
                        ? LucideIcons.listMinus
                        : LucideIcons.layers,
                    filled: true,
                    onTap: count == 0 || !idle
                        ? null
                        : () =>
                              select(switch ((adding, inSeries, inCollection)) {
                                (true, _, _) =>
                                  const LibraryCollectionAddRequested(),
                                (_, true, _) =>
                                  const LibrarySeriesRemoveRequested(),
                                (_, _, true) =>
                                  const LibraryCollectionRemoveRequested(),
                                _ => const LibrarySeriesAddRequested(),
                              }),
                  ),
                ),
                Tooltip(
                  message: l10n.librarySelectionEnd,
                  child: InkWell(
                    key: const ValueKey('library-selection-end'),
                    customBorder: const CircleBorder(),
                    onTap: () => select(const LibrarySelectionCancelled()),
                    child: SizedBox.square(
                      dimension: ShosaiTokens.sizeTouchTarget,
                      child: Icon(LucideIcons.x, size: 18, color: foreground),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The series picker: a bottom sheet on phones and a dialog elsewhere, the
/// same shape as Add books. Lists series by name, bounded and searchable, and
/// when adding books offers **New series…**, which asks for a name.
class _SeriesPicker extends StatefulWidget {
  const _SeriesPicker({required this.request});

  final SeriesPickerRequest request;

  @override
  State<_SeriesPicker> createState() => _SeriesPickerState();
}

class _SeriesPickerState extends State<_SeriesPicker> {
  Timer? _debounce;
  bool _naming = false;
  final _name = TextEditingController();

  /// The search, kept while the reader names a new series and comes back.
  final _query = TextEditingController();

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _query.dispose();
    super.dispose();
  }

  void _queryChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 150),
      () => widget.request.search(query),
    );
  }

  void _create() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    Navigator.pop<SeriesPick>(context, (id: null, name: name));
  }

  // The controller runs each search; the picker shows its latest state.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.request.changes,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final request = widget.request;
    final merging = request.merging;
    final title = merging != null
        ? l10n.librarySeriesPickerMergeTitle(merging)
        : l10n.librarySeriesPickerAddTitle(request.books);
    final hint = merging != null
        ? l10n.librarySeriesPickerMergeHint
        : l10n.librarySeriesPickerAddHint;
    final muted = shellInterfaceStyle(13, 19).copyWith(color: palette.inkMuted);
    final state = request.current();
    final choices = state?.choices;
    final List<Widget> body;
    if (_naming) {
      body = [
        ShadInput(
          key: const ValueKey('series-picker-name'),
          controller: _name,
          autofocus: true,
          maxLength: seriesNameLimit,
          placeholder: Text(l10n.librarySeriesPickerName),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _create(),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: 8,
          children: [
            ShadButton.outline(
              height: shosaiShadButtonHeight(context),
              onPressed: () => setState(() => _naming = false),
              child: Text(l10n.locationCancel),
            ),
            ShadButton(
              key: const ValueKey('series-picker-create'),
              height: shosaiShadButtonHeight(context),
              onPressed: _name.text.trim().isEmpty ? null : _create,
              child: Text(l10n.librarySeriesPickerCreate),
            ),
          ],
        ),
      ];
    } else {
      body = [
        ShadInput(
          key: const ValueKey('series-picker-search'),
          leading: Icon(LucideIcons.search, size: 16, color: palette.inkMuted),
          controller: _query,
          placeholder: Text(l10n.librarySeriesPickerSearch),
          onChanged: _queryChanged,
        ),
        const SizedBox(height: 8),
        if (merging == null)
          _SeriesPickerRow(
            key: const ValueKey('series-picker-new'),
            leading: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: palette.lineStrong),
                borderRadius: BorderRadius.circular(ShosaiTokens.radiusSmall),
              ),
              child: Icon(LucideIcons.plus, size: 18, color: palette.accent),
            ),
            title: l10n.librarySeriesPickerNew,
            titleColor: palette.accent,
            subtitle: l10n.librarySeriesPickerNewHint,
            onTap: () => setState(() => _naming = true),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
          child: Text(
            l10n.librarySeriesPickerYours.toUpperCase(),
            style: shellInterfaceStyle(
              11,
              16,
              weight: FontWeight.w600,
            ).copyWith(color: palette.inkMuted, letterSpacing: .6),
          ),
        ),
        Flexible(
          child: state?.failed ?? false
              ? Padding(
                  key: const ValueKey('series-picker-failed'),
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    l10n.librarySeriesPickerFailed,
                    style: muted.copyWith(color: palette.ink),
                  ),
                )
              : choices == null
              ? const SizedBox(height: 96)
              : choices.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(l10n.librarySeriesPickerNone, style: muted),
                )
              : ListView.builder(
                  // A list adds the screen's safe-area insets by default,
                  // which on a phone opened a gap under the heading.
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  itemCount: choices.length,
                  itemBuilder: (context, index) {
                    final choice = choices[index];
                    return _SeriesPickerRow(
                      key: ValueKey('series-picker-${choice.id}'),
                      leading: DecoratedBox(
                        decoration: BoxDecoration(
                          color: palette.surfaceSunken,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Icon(
                          LucideIcons.layers,
                          size: 16,
                          color: palette.inkMuted,
                        ),
                      ),
                      title: choice.name,
                      editorial: true,
                      // A creator and run tell namesakes apart.
                      subtitle: [
                        l10n.librarySeriesBadge,
                        if (choice.author case final author?
                            when choices.any(
                              (other) =>
                                  other != choice && other.name == choice.name,
                            ))
                          author,
                        switch (choice.run) {
                          final run? => l10n.librarySeriesCandidateRunBooks(
                            run,
                            choice.memberCount,
                          ),
                          null => l10n.librarySeriesBooks(choice.memberCount),
                        },
                      ].join(' · '),
                      onTap: () => Navigator.pop<SeriesPick>(context, (
                        id: choice.id,
                        name: null,
                      )),
                    );
                  },
                ),
        ),
      ];
    }
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(hint, style: muted),
        const SizedBox(height: 12),
        ...body,
      ],
    );
    return _pickerSurface(context, title, content);
  }
}

/// A picker's surface, the same shape as Add books: a bottom sheet headed
/// [title] on phones and a dialog elsewhere.
/// [actions] stay in view below [content] while it scrolls.
Widget _pickerSurface(
  BuildContext context,
  String title,
  Widget content, {
  List<Widget> actions = const [],
}) {
  final palette = ShellPalette.of(context);
  final phone =
      ShellLayout.forWidth(MediaQuery.sizeOf(context).width) ==
      ShellLayout.phone;
  if (!phone) {
    return ShadDialog(
      constraints: BoxConstraints(
        maxWidth: 520,
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      title: Text(title),
      actions: actions,
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox(width: 480, child: content),
      ),
    );
  }
  return Align(
    alignment: Alignment.bottomCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .88,
      ),
      child: Material(
        color: palette.chrome,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(ShosaiTokens.radiusLg),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          // The keyboard lifts the sheet with the name field.
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 16),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: palette.line,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Semantics(
                    header: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        title,
                        style: shellEditorialStyle(
                          20,
                          24,
                        ).copyWith(color: palette.ink),
                      ),
                    ),
                  ),
                  Flexible(child: content),
                  if (actions.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: ShosaiTokens.space3),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        spacing: ShosaiTokens.space2,
                        children: actions,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _SeriesPickerRow extends StatelessWidget {
  const _SeriesPickerRow({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.titleColor,
    this.editorial = false,
  });

  final Widget leading;
  final String title;
  final String subtitle;

  /// Null for a row that cannot be picked.
  final VoidCallback? onTap;
  final Color? titleColor;

  /// A series name, which names books, is set in the editorial face.
  final bool editorial;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(ShosaiTokens.radiusSmall),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Row(
          spacing: 12,
          children: [
            SizedBox(width: 32, height: 44, child: leading),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (editorial
                                ? shellEditorialStyle(15, 20)
                                : shosaiInterfaceStyleForText(
                                    shellInterfaceStyle(
                                      15,
                                      20,
                                      weight: FontWeight.w600,
                                    ),
                                    title,
                                  ))
                            .copyWith(color: titleColor ?? palette.ink),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: shosaiInterfaceStyleForText(
                      shellInterfaceStyle(12, 16),
                      subtitle,
                    ).copyWith(color: palette.inkMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// _Rename series…_ (RFD 24): the series' name to edit.
class _SeriesNameDialog extends StatefulWidget {
  const _SeriesNameDialog({required this.current});

  final String current;

  @override
  State<_SeriesNameDialog> createState() => _SeriesNameDialogState();
}

class _SeriesNameDialogState extends State<_SeriesNameDialog> {
  late final _name = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  // The name it shows is a name too: saving it records it as given.
  bool get _canSave => _name.text.trim().isNotEmpty;

  void _save() {
    if (_canSave) Navigator.pop<String>(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ShadDialog(
      constraints: const BoxConstraints(maxWidth: 520),
      title: Text(l10n.librarySeriesRenameTitle),
      actions: [
        ShadButton.outline(
          height: shosaiShadButtonHeight(context),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.locationCancel),
        ),
        ShadButton(
          key: const ValueKey('series-name-save'),
          height: shosaiShadButtonHeight(context),
          onPressed: _canSave ? _save : null,
          child: Text(l10n.librarySeriesRenameSave),
        ),
      ],
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ShadInput(
                key: const ValueKey('series-name'),
                controller: _name,
                autofocus: true,
                maxLength: seriesNameLimit,
                placeholder: Text(l10n.librarySeriesPickerName),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// _Split off…_ (RFD 24): names the series the selected books go to and
/// the one the series' other books go to, which starts as its name.
class _SeriesSplitDialog extends StatefulWidget {
  const _SeriesSplitDialog({
    required this.current,
    required this.chosen,
    required this.rest,
  });

  final String current;
  final int chosen;
  final int rest;

  @override
  State<_SeriesSplitDialog> createState() => _SeriesSplitDialogState();
}

class _SeriesSplitDialogState extends State<_SeriesSplitDialog> {
  final _chosen = TextEditingController();
  late final _rest = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _chosen.dispose();
    _rest.dispose();
    super.dispose();
  }

  // The field counts characters as the reader sees them; a name is held to
  // the limit in UTF-16 code units.
  bool _valid(TextEditingController name) {
    final text = name.text.trim();
    return text.isNotEmpty && text.length <= seriesNameLimit;
  }

  bool get _canSplit => _valid(_chosen) && _valid(_rest);

  void _split() {
    if (_canSplit) {
      Navigator.pop<SeriesSplitNames>(context, (
        chosen: _chosen.text.trim(),
        rest: _rest.text.trim(),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final label = shellInterfaceStyle(
      13,
      18,
      weight: FontWeight.w600,
    ).copyWith(color: palette.ink);
    Widget field(Key key, String text, TextEditingController controller) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Text(text, style: label),
            ShadInput(
              key: key,
              controller: controller,
              autofocus: identical(controller, _chosen),
              maxLength: seriesNameLimit,
              placeholder: Text(l10n.librarySeriesPickerName),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _split(),
            ),
          ],
        );
    return _pickerSurface(
      context,
      l10n.librarySeriesSplitTitle,
      SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.librarySeriesSplitHint,
              style: shellInterfaceStyle(
                13,
                19,
              ).copyWith(color: palette.inkMuted),
            ),
            const SizedBox(height: 16),
            field(
              const ValueKey('series-split-chosen'),
              l10n.librarySeriesSplitChosen(widget.chosen),
              _chosen,
            ),
            const SizedBox(height: 12),
            field(
              const ValueKey('series-split-rest'),
              l10n.librarySeriesSplitRest(widget.rest),
              _rest,
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              spacing: 8,
              children: [
                ShadButton.outline(
                  height: shosaiShadButtonHeight(context),
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.locationCancel),
                ),
                ShadButton(
                  key: const ValueKey('series-split-save'),
                  height: shosaiShadButtonHeight(context),
                  onPressed: _canSplit ? _split : null,
                  child: Text(l10n.librarySeriesSplitAction),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// _Edit series_ (RFD 24): one card per series the book is in, with its
/// position and what each source says about it. A reader rejects or
/// restores one source's assertion, or takes the book out of a series; the
/// controller runs each and the dialog shows its latest read. A series a
/// source names that the book is not in, such as one it left, has a card too,
/// so the reader sees that claim and can reject or restore it.
class _SeriesEditDialog extends StatelessWidget {
  const _SeriesEditDialog({required this.request});

  final SeriesEditRequest request;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: request.changes,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final state = request.current();
    final lines = state?.lines;
    final enabled = lines != null && !(state?.working ?? true);
    final muted = shellInterfaceStyle(13, 19).copyWith(color: palette.inkMuted);
    final assertions = state?.assertions ?? const <SeriesAssertion>[];
    final shown = {
      for (final line in lines ?? const <SeriesEditLine>[]) line.series.id,
    };
    // Every source that names a series the book is not in, such as one it
    // left by a rejection or a removal, or a creator-less name that forms no
    // series yet, keeps its card: the reader sees each source's claim.
    final left = <String, List<SeriesAssertion>>{};
    for (final assertion in assertions) {
      if (!shown.contains(assertion.seriesId)) {
        (left[assertion.seriesId] ??= []).add(assertion);
      }
    }
    final leftIds = left.keys.toList()
      ..sort((a, b) => left[a]!.first.name.compareTo(left[b]!.first.name));
    final error = state?.error;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          request.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: shosaiInterfaceStyleForText(
            shellInterfaceStyle(13, 19),
            request.title,
          ).copyWith(color: palette.inkMuted),
        ),
        const SizedBox(height: 12),
        if (error != null)
          Padding(
            key: const ValueKey('series-edit-error'),
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(error, style: muted.copyWith(color: palette.ink)),
          ),
        Flexible(
          child: lines == null
              ? const SizedBox(height: 96)
              : lines.isEmpty && leftIds.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(l10n.librarySeriesEditNone, style: muted),
                )
              : ListView(
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  children: [
                    for (final line in lines)
                      _SeriesEditCard(
                        key: ValueKey('series-edit-${line.series.id}'),
                        name: line.series.name,
                        positions: line.positions,
                        unit: line.unit,
                        kept: line.kept,
                        assertions: [
                          for (final assertion in assertions)
                            if (assertion.seriesId == line.series.id) assertion,
                        ],
                        onToggle: enabled ? request.toggle : null,
                        member: true,
                        onRemove: enabled
                            ? () => request.remove(line.series.id)
                            : null,
                        here: line.series.id == request.here,
                        onOpen: enabled
                            ? () {
                                request.open(line.series);
                                Navigator.pop<SeriesEditOutcome>(
                                  context,
                                  SeriesEditOutcome.openSeries,
                                );
                              }
                            : null,
                      ),
                    for (final id in leftIds)
                      _SeriesEditCard(
                        key: ValueKey('series-edit-$id'),
                        name: left[id]!.first.name,
                        positions: const [],
                        unit: null,
                        kept: false,
                        assertions: left[id]!,
                        onToggle: enabled ? request.toggle : null,
                        member: false,
                        onRemove: null,
                        here: false,
                        onOpen: null,
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 12),
        // Add and Done share a line while they fit and stack when enlarged
        // text does not.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            ShadButton.ghost(
              key: const ValueKey('series-edit-add'),
              height: shosaiShadButtonHeight(context),
              // Its text starts where the cards do.
              padding: EdgeInsets.zero,
              foregroundColor: palette.accent,
              hoverForegroundColor: palette.accent,
              leading: Icon(LucideIcons.plus, size: 16, color: palette.accent),
              onPressed: enabled
                  ? () => Navigator.pop<SeriesEditOutcome>(
                      context,
                      SeriesEditOutcome.addToAnother,
                    )
                  : null,
              child: Text(
                lines?.isEmpty ?? true
                    ? l10n.librarySeriesAddEllipsis
                    : l10n.librarySeriesEditAddAnother,
              ),
            ),
            ShadButton(
              key: const ValueKey('series-edit-done'),
              height: shosaiShadButtonHeight(context),
              onPressed: () => Navigator.pop<SeriesEditOutcome>(
                context,
                SeriesEditOutcome.done,
              ),
              child: Text(l10n.librarySeriesEditDone),
            ),
          ],
        ),
      ],
    );
    return _pickerSurface(context, l10n.librarySeriesEditTitle, content);
  }
}

/// One series in _Edit series_: its name and the book's position in it, a
/// warning where its sources disagree on the position, each source's
/// assertion with **Reject** or **Restore**, and **Remove from series**
/// while the book is in it, beside **Open series**, or _This page_ for the
/// series whose page is open, so a series folded inside another stays
/// reachable from its books.
class _SeriesEditCard extends StatelessWidget {
  const _SeriesEditCard({
    super.key,
    required this.name,
    required this.positions,
    required this.unit,
    required this.kept,
    required this.assertions,
    required this.onToggle,
    required this.member,
    required this.onRemove,
    required this.here,
    required this.onOpen,
  });

  final String name;

  /// Each value of the book's position there: two or more in a conflict.
  final List<SeriesPosition> positions;
  final SeriesUnit? unit;

  /// A split keeps [positions] until it is cleared.
  final bool kept;
  final List<SeriesAssertion> assertions;

  /// Null while a correction is written.
  final void Function(SeriesAssertion assertion)? onToggle;

  /// The book is in the series, which it can be removed from; false for a
  /// series it left.
  final bool member;

  /// Null while a correction is written.
  final VoidCallback? onRemove;

  /// The series' page is the one open, so it is not offered again.
  final bool here;

  /// Leaves for the series' page; null while a correction is written.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final theme = ShadTheme.of(context);
    final danger = theme.colorScheme.destructive;
    final warning = palette.dark
        ? ShosaiTokens.colorDarkWarning
        : ShosaiTokens.colorLightWarning;
    final conflict = positions.length > 1;
    final body = shellInterfaceStyle(14, 20);
    final rule = Divider(height: 1, thickness: 1, color: palette.line);
    return Semantics(
      container: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        decoration: BoxDecoration(
          color: palette.surface,
          border: Border.all(color: palette.line),
          borderRadius: BorderRadius.circular(ShosaiTokens.radiusMd),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              spacing: 12,
              children: [
                Expanded(
                  child: Semantics(
                    container: true,
                    header: true,
                    child: Text(
                      name,
                      style: shellEditorialStyle(
                        17,
                        24,
                      ).copyWith(color: palette.ink),
                    ),
                  ),
                ),
                if (positions.isNotEmpty)
                  Text(
                    _seriesEditPositions(l10n, positions),
                    style: body.copyWith(color: palette.ink),
                  ),
              ],
            ),
            if (!member)
              Padding(
                key: const ValueKey('series-edit-outside'),
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  l10n.librarySeriesEditOutside,
                  style: shellInterfaceStyle(
                    13,
                    19,
                  ).copyWith(color: palette.inkMuted),
                ),
              )
            else if (kept)
              Padding(
                key: const ValueKey('series-edit-kept'),
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  l10n.librarySeriesEditKept,
                  style: shellInterfaceStyle(
                    13,
                    19,
                  ).copyWith(color: palette.inkMuted),
                ),
              )
            else if (conflict)
              Padding(
                key: const ValueKey('series-edit-conflict'),
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        LucideIcons.triangleAlert,
                        size: 15,
                        color: warning,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        l10n.librarySeriesEditConflict,
                        style: shellInterfaceStyle(
                          13,
                          19,
                        ).copyWith(color: palette.ink),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            for (final assertion in assertions) ...[
              rule,
              _SeriesEditSourceRow(assertion: assertion, onToggle: onToggle),
            ],
            if (member) ...[
              if (assertions.isNotEmpty) rule,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                // Both actions share a line while they fit and stack, at the
                // card's start, when enlarged text does not.
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    ShadButton.ghost(
                      key: const ValueKey('series-edit-remove'),
                      height: shosaiShadButtonHeight(context),
                      // Its text starts where the sources' names do.
                      padding: EdgeInsets.zero,
                      foregroundColor: danger,
                      hoverForegroundColor: danger,
                      hoverBackgroundColor: danger.withValues(alpha: .08),
                      onPressed: onRemove,
                      child: Text(l10n.librarySeriesRemove),
                    ),
                    if (here)
                      Text(
                        l10n.librarySeriesEditHere,
                        key: const ValueKey('series-edit-here'),
                        style: shellInterfaceStyle(
                          13,
                          19,
                        ).copyWith(color: palette.inkMuted),
                      )
                    else
                      ShadButton.ghost(
                        key: const ValueKey('series-edit-open'),
                        height: shosaiShadButtonHeight(context),
                        // Its text ends where the sources' buttons do.
                        padding: EdgeInsets.zero,
                        onPressed: onOpen,
                        child: Text(l10n.librarySeriesEditOpen),
                      ),
                  ],
                ),
              ),
            ] else
              const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _SeriesEditSourceRow extends StatelessWidget {
  const _SeriesEditSourceRow({required this.assertion, required this.onToggle});

  final SeriesAssertion assertion;
  final void Function(SeriesAssertion assertion)? onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final source = switch (assertion.source) {
      SeriesSource.epub3 => l10n.librarySeriesEditSourceEpub3,
      SeriesSource.calibre => l10n.librarySeriesEditSourceCalibre,
      SeriesSource.comicinfo => l10n.librarySeriesEditSourceComicInfo,
      SeriesSource.catalog => l10n.librarySeriesEditSourceCatalog,
    };
    final rejected = assertion.rejected;
    final position = assertion.position;
    final detail = [
      // Each source's value as its file spells it, in its own unit.
      if (position != null) _seriesEditPosition(l10n, assertion.unit, position),
      if (rejected) l10n.librarySeriesEditRejected,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ConstrainedBox(
        // Every row keeps the height of its button.
        constraints: BoxConstraints(minHeight: shosaiShadButtonHeight(context)),
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: source,
                      style: shellInterfaceStyle(14, 20).copyWith(
                        color: rejected ? palette.inkMuted : palette.ink,
                        decoration: rejected
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    if (detail.isNotEmpty)
                      TextSpan(
                        text: '  $detail',
                        style: shellInterfaceStyle(
                          13,
                          20,
                        ).copyWith(color: palette.inkMuted),
                      ),
                  ],
                ),
              ),
            ),
            // A source a split holds can be rejected too: the split keeps the
            // position it shows, and the rejection counts once it is cleared.
            ShadButton.ghost(
              key: ValueKey(
                'series-edit-${rejected ? 'restore' : 'reject'}-'
                '${assertion.source.name}-${assertion.fileKey}',
              ),
              height: shosaiShadButtonHeight(context),
              // Its text ends where the series' position does.
              padding: EdgeInsets.zero,
              onPressed: switch (onToggle) {
                final toggle? => () => toggle(assertion),
                null => null,
              },
              child: Text(
                rejected
                    ? l10n.librarySeriesEditRestore
                    : l10n.librarySeriesEditReject,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [value] as a position in [unit]: _Volume 3_ or _Chapter 21_ in a manga
/// series, the value alone where the card has no single unit, _Book 3_ in
/// every other series.
String _seriesEditPosition(
  AppLocalizations l10n,
  SeriesUnit? unit,
  String value,
) => switch (unit) {
  SeriesUnit.volume => l10n.librarySeriesVolumePosition(value),
  SeriesUnit.chapter => l10n.librarySeriesChapterPosition(value),
  SeriesUnit.other => value,
  _ => l10n.librarySeriesPosition(value),
};

/// The values of a conflicting position as alternatives: _6 or 7_, _3, 4 or
/// 5_; one value alone.
String _positionAlternatives(AppLocalizations l10n, List<String> values) =>
    values.length < 2
    ? values.single
    : l10n.librarySeriesEditEither(
        values.sublist(0, values.length - 1).join(', '),
        values.last,
      );

/// [positions] as one label: _Book 6 or 7_ where they share a unit, _Book 2
/// or Chapter 2_ where they do not.
String _seriesEditPositions(
  AppLocalizations l10n,
  List<SeriesPosition> positions,
) {
  final unit = positions.first.unit;
  return positions.every((p) => p.unit == unit)
      ? _seriesEditPosition(
          l10n,
          unit,
          _positionAlternatives(l10n, [for (final p in positions) p.value]),
        )
      : _positionAlternatives(l10n, [
          for (final p in positions) _seriesEditPosition(l10n, p.unit, p.value),
        ]);
}
