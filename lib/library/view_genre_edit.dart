part of 'view.dart';

/// _Edit genres_ (RFD 25): a book's genres, audiences and form, each with
/// the source its values come from. The shown file's values stand for the
/// book; a kind its files disagree on says so. Choosing values corrects
/// that kind for every file; a correction stands over the catalog's and
/// the file's values until the reader uses the source metadata again. The
/// first genre the reader chooses is the primary one; the catalog's primary
/// is starred only when the catalog names one. A book has at most one
/// form. Save returns the kinds the reader changed to the controller.
class _GenreEditDialog extends StatefulWidget {
  const _GenreEditDialog({required this.request});

  final GenreEditRequest request;

  @override
  State<_GenreEditDialog> createState() => _GenreEditDialogState();
}

class _GenreEditDialogState extends State<_GenreEditDialog> {
  late final Map<String, String> _kindOf = {
    for (final value in widget.request.taxonomy) value.id: value.kind,
  };

  late final BookGenres _shown = widget.request.files.first;

  /// What the sources below the reader say about the shown file, which
  /// _Use source metadata_ restores.
  late final _sources = BookGenres(file: _shown.file, catalog: _shown.catalog);

  /// Each kind's values as the dialog shows them.
  late final Map<String, List<String>> _values = {
    for (final kind in genreKinds) kind: _shown.values(kind, _kindOf),
  };

  /// The kinds the reader changed here: to their values, or back to the
  /// source metadata.
  final Set<String> _chosen = {};
  final Set<String> _reset = {};

  /// Whether the reader's values stand for [kind] as the dialog shows it.
  bool _corrected(String kind) =>
      _chosen.contains(kind) ||
      (!_reset.contains(kind) && _shown.corrections.containsKey(kind));

  /// Whether a file of the book has a correction of [kind] to drop.
  bool _resettable(String kind) =>
      _chosen.contains(kind) ||
      (!_reset.contains(kind) &&
          widget.request.files.any((f) => f.corrections.containsKey(kind)));

  /// Whether the book's files disagree on [kind]: on its values, where they
  /// come from, or, for genres, which one is primary. Until the reader
  /// chooses values for it, a correction on the shown file alone does not
  /// stand for the book.
  bool _mixed(String kind) {
    if (_chosen.contains(kind)) return false;
    Object said(BookGenres file) {
      final genres = _reset.contains(kind)
          ? BookGenres(file: file.file, catalog: file.catalog)
          : file;
      final source = genres.source(kind, _kindOf);
      final values = genres.values(kind, _kindOf);
      return (
        source,
        values.join('\u0000'),
        kind != 'genre'
            ? null
            : source == GenreSource.reader
            ? values.firstOrNull
            : source == GenreSource.catalog
            ? genres.catalog?.primary
            : null,
      );
    }

    final shown = said(_shown);
    return widget.request.files.any((file) => said(file) != shown);
  }

  void _toggle(String kind, String id) => setState(() {
    final values = _values[kind]!;
    _values[kind] = values.contains(id)
        ? [
            for (final value in values)
              if (value != id) value,
          ]
        : kind == 'form'
        ? [id]
        : [...values, id];
    _chosen.add(kind);
    _reset.remove(kind);
  });

  void _useSource(String kind) => setState(() {
    _values[kind] = _sources.values(kind, _kindOf);
    _chosen.remove(kind);
    _reset.add(kind);
  });

  /// The kinds the reader changed: their values, or null for corrections
  /// dropped.
  Map<String, List<String>?> get _changes => {
    for (final kind in _chosen) kind: _values[kind]!,
    for (final kind in _reset)
      if (widget.request.files.any((f) => f.corrections.containsKey(kind)))
        kind: null,
  };

  /// The genre the dialog stars: the first the reader chose, or the one the
  /// catalog names primary while its values stand; none for the file's, or
  /// while the files disagree.
  String? get _primary => _mixed('genre')
      ? null
      : _corrected('genre')
      ? _values['genre']!.firstOrNull
      : _sources.source('genre', _kindOf) == GenreSource.catalog
      ? _sources.catalog!.primary
      : null;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final ja = Localizations.localeOf(context).languageCode == 'ja';
    final muted = shellInterfaceStyle(13, 19).copyWith(color: palette.inkMuted);
    String label(GenreTaxonomyValue value) => value.id == catalogAdultAudience
        ? '18+'
        : ja
        ? value.labelJa
        : value.labelEn;
    String source(String kind) => _mixed(kind)
        ? l10n.libraryGenreEditSourceMixed
        : _corrected(kind)
        ? l10n.libraryGenreEditSourceReader
        : switch (_sources.source(kind, _kindOf)) {
            GenreSource.catalog => l10n.libraryGenreEditSourceCatalog,
            GenreSource.file => l10n.libraryGenreEditSourceFile,
            GenreSource.reader || null => l10n.libraryGenreEditSourceNone,
          };
    Widget section(String kind, String heading, {String? hint}) {
      final chosen = _values[kind]!;
      return Padding(
        key: ValueKey('genre-edit-$kind'),
        padding: const EdgeInsets.only(bottom: ShosaiTokens.space5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      heading,
                      style: shellInterfaceStyle(
                        14,
                        20,
                        weight: FontWeight.w600,
                      ).copyWith(color: palette.ink),
                    ),
                  ),
                ),
                Text(
                  source(kind),
                  key: ValueKey('genre-edit-$kind-source'),
                  style: muted,
                ),
              ],
            ),
            if (hint != null) Text(hint, style: muted),
            const SizedBox(height: ShosaiTokens.space2),
            Wrap(
              spacing: ShosaiTokens.space2,
              runSpacing: ShosaiTokens.space2,
              children: [
                for (final value in [
                  ...widget.request.taxonomy,
                  // A value no taxonomy here knows, which a file's sources
                  // give, stays visible and removable.
                  for (final id in {
                    for (final file in widget.request.files)
                      ...file.values(kind, _kindOf),
                    ...chosen,
                  })
                    if (!_kindOf.containsKey(id))
                      (id: id, kind: kind, labelEn: id, labelJa: id),
                ])
                  if (value.kind == kind)
                    FilterChip(
                      key: ValueKey('genre-edit-${value.id}'),
                      avatar: kind == 'genre' && _primary == value.id
                          ? Icon(LucideIcons.star, size: 14, color: palette.ink)
                          : null,
                      // The primary genre says so; the star alone is not
                      // read.
                      label: Text(
                        label(value),
                        semanticsLabel: kind == 'genre' && _primary == value.id
                            ? '${label(value)}, '
                                  '${l10n.libraryGenreEditPrimaryLabel}'
                            : null,
                      ),
                      selected: chosen.contains(value.id),
                      showCheckmark: false,
                      onSelected: (_) => _toggle(kind, value.id),
                    ),
              ],
            ),
            if (_resettable(kind))
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: ShadButton.ghost(
                  key: ValueKey('genre-edit-$kind-use-source'),
                  height: shosaiShadButtonHeight(context),
                  // Its text starts where the chips do.
                  padding: EdgeInsets.zero,
                  foregroundColor: palette.accent,
                  hoverForegroundColor: palette.accent,
                  onPressed: () => _useSource(kind),
                  child: Text(l10n.libraryGenreEditUseSource),
                ),
              ),
          ],
        ),
      );
    }

    final title = widget.request.title;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: shosaiInterfaceStyleForText(
            shellInterfaceStyle(13, 19),
            title,
          ).copyWith(color: palette.inkMuted),
        ),
        const SizedBox(height: ShosaiTokens.space3),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                section(
                  'genre',
                  l10n.catalogGenre,
                  hint: l10n.libraryGenreEditPrimaryHint,
                ),
                section('audience', l10n.catalogAudience),
                section('form', l10n.catalogForm),
              ],
            ),
          ),
        ),
      ],
    );
    return _pickerSurface(
      context,
      l10n.libraryGenreEditTitle,
      content,
      actions: [
        ShadButton.outline(
          height: shosaiShadButtonHeight(context),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.locationCancel),
        ),
        ShadButton(
          key: const ValueKey('genre-edit-save'),
          height: shosaiShadButtonHeight(context),
          onPressed: () {
            final changes = _changes;
            Navigator.pop<Map<String, List<String>?>>(
              context,
              changes.isEmpty ? null : changes,
            );
          },
          child: Text(l10n.libraryGenreEditSave),
        ),
      ],
    );
  }
}
