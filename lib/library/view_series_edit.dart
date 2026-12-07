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
      ],
    );
  }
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

  /// The joined series whose parts the reader is choosing among.
  SeriesChoice? _joined;
  final _name = TextEditingController();

  /// The search, kept while the reader chooses a part and comes back.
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
    Navigator.pop<SeriesPick>(context, (id: null, name: name, part: null));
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
    final joined = _joined;
    final title = merging != null
        ? l10n.librarySeriesPickerMergeTitle(merging)
        : joined != null
        ? l10n.librarySeriesPickerPartTitle(joined.name)
        : l10n.librarySeriesPickerAddTitle(request.books);
    final hint = merging != null
        ? l10n.librarySeriesPickerMergeHint
        : joined != null
        ? l10n.librarySeriesPickerPartHint
        : l10n.librarySeriesPickerAddHint;
    final muted = shellInterfaceStyle(13, 19).copyWith(color: palette.inkMuted);
    final state = request.current();
    final choices = state?.choices;
    final List<Widget> body;
    if (joined != null) {
      // Where the parts share several identities, the one the reader picks
      // alone holds the books (RFD 24).
      body = [
        // The parts scroll; Back stays under them.
        Flexible(
          child: ListView(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            children: [
              for (final part in joined.parts)
                _SeriesPickerRow(
                  key: ValueKey('series-picker-part-${part.id}'),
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
                  title: part.name,
                  editorial: true,
                  subtitle: [
                    if (part.author case final author?
                        when joined.parts.any(
                          (other) => other != part && other.name == part.name,
                        ))
                      author,
                    switch (part.run) {
                      final run? => l10n.librarySeriesCandidateRunBooks(
                        run,
                        part.memberCount,
                      ),
                      null => l10n.librarySeriesBooks(part.memberCount),
                    },
                  ].join(' · '),
                  onTap: () => Navigator.pop<SeriesPick>(context, (
                    id: joined.id,
                    name: null,
                    part: part.id,
                  )),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ShadButton.outline(
              key: const ValueKey('series-picker-part-back'),
              height: shosaiShadButtonHeight(context),
              onPressed: () => setState(() => _joined = null),
              child: Text(l10n.librarySeriesPickerBack),
            ),
          ],
        ),
      ];
    } else if (_naming) {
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
                      // Adding to a series that offers parts asks which.
                      onTap: merging == null && choice.parts.length > 1
                          ? () => setState(() => _joined = choice)
                          : () => Navigator.pop<SeriesPick>(context, (
                              id: choice.id,
                              name: null,
                              part: null,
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
Widget _pickerSurface(BuildContext context, String title, Widget content) {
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

/// _Rename series…_ (RFD 24): the series' name to edit, and the names its
/// parts carry that it does not show, which a tap puts in the field.
class _SeriesNameDialog extends StatefulWidget {
  const _SeriesNameDialog({required this.current, required this.offers});

  final String current;
  final List<String> offers;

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

  // The name it shows is a name too: saving it records it on every part.
  bool get _canSave => _name.text.trim().isNotEmpty;

  void _save() {
    if (_canSave) Navigator.pop<String>(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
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
              if (widget.offers.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
                  child: Text(
                    l10n.librarySeriesRenameEarlier.toUpperCase(),
                    style: shellInterfaceStyle(
                      11,
                      16,
                      weight: FontWeight.w600,
                    ).copyWith(color: palette.inkMuted, letterSpacing: .6),
                  ),
                ),
                for (final name in widget.offers)
                  InkWell(
                    key: ValueKey('series-name-offer-$name'),
                    onTap: () => setState(
                      () => _name.value = TextEditingValue(
                        text: name,
                        selection: TextSelection.collapsed(offset: name.length),
                      ),
                    ),
                    borderRadius: BorderRadius.circular(
                      ShosaiTokens.radiusSmall,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 10,
                      ),
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: shellEditorialStyle(
                          15,
                          20,
                        ).copyWith(color: palette.ink),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
