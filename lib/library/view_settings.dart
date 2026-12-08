part of 'view.dart';

/// A part of Settings: one section of its single page.
enum _SettingsSection { sources, reading, pdfComics, content, storage, data }

/// The Settings place (`docs/design-system.md`, Settings): the book sources,
/// then the settings every book opens with, as one page of sections. Where
/// there is room beside it, an index names the sections, marks the one being
/// read and scrolls to the one chosen. Changes apply and save as they are
/// made.
class _SettingsPage extends StatefulWidget {
  const _SettingsPage({
    required this.layout,
    required this.model,
    required this.folders,
    required this.storage,
    required this.onExportData,
    required this.onChanged,
    required this.onShowAdult,
    required this.onRetry,
  });

  final ShellLayout layout;
  final LibraryModel model;

  /// The connections while Settings shows; null where this build has none.
  final FoldersController? folders;

  /// The device's download storage; null where this build has none.
  final StorageController? storage;
  final VoidCallback? onExportData;
  final ValueChanged<FlutterReaderSettings> onChanged;

  /// Show adult free books (true) or hide them; showing asks for 18+ first.
  final ValueChanged<bool> onShowAdult;
  final VoidCallback onRetry;

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

/// The narrowest page column the index leaves beside it.
const double _settingsMinColumn = 560;
const double _settingsIndexWidth = 168;

class _SettingsPageState extends State<_SettingsPage> {
  final _scroll = ScrollController();
  final _keys = {
    for (final section in _SettingsSection.values) section: GlobalKey(),
  };

  /// The section the index marks: the last whose heading has reached the
  /// top of the page, or the last section once the page ends.
  _SettingsSection? _current;

  /// The section an index choice is scrolling to; it stays marked until the
  /// scroll ends, rather than each section passed on the way.
  _SettingsSection? _target;

  /// Counts index choices, so only the latest scroll's end releases
  /// tracking; an earlier scroll it cancelled must not.
  int _scrollRevision = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_track);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<_SettingsSection> get _sections => [
    if (widget.folders != null) _SettingsSection.sources,
    _SettingsSection.reading,
    _SettingsSection.pdfComics,
    _SettingsSection.content,
    if (widget.storage != null) _SettingsSection.storage,
    if (widget.onExportData != null) _SettingsSection.data,
  ];

  void _track() {
    if (_target != null || !_scroll.hasClients) return;
    final sections = _sections;
    var current = sections.first;
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 1) {
      current = sections.last;
    } else {
      final viewport = _scroll.position.context.storageContext
          .findRenderObject();
      for (final section in sections) {
        final box = _keys[section]!.currentContext?.findRenderObject();
        if (box is! RenderBox || viewport is! RenderBox) continue;
        final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (top <= ShosaiTokens.space7) current = section;
      }
    }
    if (current != _current) setState(() => _current = current);
  }

  Future<void> _show(_SettingsSection section) async {
    final target = _keys[section]!.currentContext;
    if (target == null) return;
    final revision = ++_scrollRevision;
    setState(() => _current = _target = section);
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        View.of(context).platformDispatcher.accessibilityFeatures.reduceMotion;
    await Scrollable.ensureVisible(
      target,
      duration: still ? Duration.zero : const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
    if (!mounted || revision != _scrollRevision) return;
    // The chosen section stays marked, even one too near the end to reach
    // the top, until the reader scrolls or the page changes size.
    _target = null;
  }

  /// The reader's own scroll, drag or tap on the page ends a jump in
  /// progress: the index then follows wherever the page comes to rest.
  void _interrupt() {
    if (_target == null) return;
    _scrollRevision++;
    _target = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _track();
    });
  }

  @override
  Widget build(BuildContext context) {
    final folders = widget.folders;
    return ListenableBuilder(
      listenable: Listenable.merge([folders, widget.storage]),
      builder: (context, _) => _build(context, folders),
    );
  }

  Widget _build(BuildContext context, FoldersController? folders) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final layout = widget.layout;
    final model = widget.model;
    final phone = layout == ShellLayout.phone;
    final gutter = switch (layout) {
      ShellLayout.phone => ShosaiTokens.space4,
      ShellLayout.tablet => ShosaiTokens.space6,
      ShellLayout.desktop => ShosaiTokens.space7,
    };
    final sections = _sections;
    final settings = model.settings;
    Widget body(_SettingsSection section) => switch (section) {
      _SettingsSection.sources => SourcesSection(
        layout: layout,
        folders: folders!,
      ),
      _SettingsSection.storage => _StorageSettings(
        layout: layout,
        storage: widget.storage!,
      ),
      _SettingsSection.data => SettingsCard(
        children: [
          _SettingRow(
            layout: layout,
            label: l10n.settingsExportData,
            hint: l10n.settingsExportDataHint,
            control: ShadButton.outline(
              enabled: model.dataExport != DataExportStatus.saving,
              onPressed: model.dataExport == DataExportStatus.saving
                  ? null
                  : widget.onExportData,
              child: Text(l10n.settingsExportDataButton),
            ),
          ),
          if (model.dataExport != DataExportStatus.idle)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ShosaiTokens.space4,
                0,
                ShosaiTokens.space4,
                ShosaiTokens.space3,
              ),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  switch (model.dataExport) {
                    DataExportStatus.idle => '',
                    DataExportStatus.saving => l10n.settingsExportDataSaving,
                    DataExportStatus.saved => l10n.settingsExportDataSaved,
                    DataExportStatus.failed => l10n.settingsExportDataFailed,
                  },
                  style: shellInterfaceStyle(
                    13,
                    18,
                  ).copyWith(color: ShellPalette.of(context).inkMuted),
                ),
              ),
            ),
        ],
      ),
      _ when settings == null => const Center(
        child: CircularProgressIndicator(),
      ),
      _SettingsSection.reading => _ReadingSettings(
        layout: layout,
        value: settings,
        onChanged: widget.onChanged,
      ),
      _SettingsSection.pdfComics => _PdfComicsSettings(
        layout: layout,
        value: settings,
        onChanged: widget.onChanged,
      ),
      _SettingsSection.content => _ContentSettings(
        layout: layout,
        value: settings,
        onChanged: widget.onChanged,
        onShowAdult: widget.onShowAdult,
      ),
    };
    String? intro(_SettingsSection section) => switch (section) {
      _SettingsSection.sources => l10n.settingsSourcesIntro,
      _SettingsSection.reading => l10n.settingsReadingIntro,
      _SettingsSection.pdfComics => null,
      _SettingsSection.content => l10n.settingsContentIntro,
      _SettingsSection.storage => l10n.settingsStorageIntro,
      _SettingsSection.data => null,
    };
    final attention =
        folders?.model.grants.any(
          (grant) => sourceNeedsReconnect(folders, grant),
        ) ??
        false;
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.filterSettings,
            style: shellScreenTitleStyle(layout).copyWith(color: palette.ink),
          ),
        ),
        SizedBox(height: phone ? ShosaiTokens.space6 : ShosaiTokens.space5),
        if (model.failure == LibraryFailure.settings) ...[
          ShadAlert.destructive(
            title: Text(l10n.noticeSettingsSaveFailed),
            description: ShadButton.outline(
              onPressed: widget.onRetry,
              child: Text(l10n.libraryRetry),
            ),
          ),
          const SizedBox(height: ShosaiTokens.space5),
        ],
        for (final (index, section) in sections.indexed) ...[
          if (index > 0) const SizedBox(height: 40),
          KeyedSubtree(
            key: _keys[section],
            child: _SettingsHeading(
              title: _sectionLabel(l10n, section),
              intro: intro(section),
            ),
          ),
          body(section),
        ],
      ],
    );
    final page = ColoredBox(
      color: palette.canvas,
      child: SafeArea(
        bottom: !phone,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Desktop names the sections beside the page where both fit.
            final indexed =
                layout == ShellLayout.desktop &&
                constraints.maxWidth >=
                    _settingsMinColumn +
                        _settingsIndexWidth +
                        ShosaiTokens.space6 +
                        gutter * 2;
            return Stack(
              children: [
                // A resize or content change moves headings without a
                // scroll, so the marked section is worked out again.
                NotificationListener<ScrollMetricsNotification>(
                  onNotification: (_) {
                    _track();
                    return false;
                  },
                  child: Listener(
                    onPointerDown: (_) => _interrupt(),
                    onPointerSignal: (_) => _interrupt(),
                    onPointerPanZoomStart: (_) => _interrupt(),
                    child: SingleChildScrollView(
                      key: const ValueKey('settings-page'),
                      controller: _scroll,
                      padding: EdgeInsetsDirectional.fromSTEB(
                        gutter,
                        gutter * .75,
                        indexed
                            ? gutter + _settingsIndexWidth + ShosaiTokens.space6
                            : gutter,
                        gutter,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: column,
                        ),
                      ),
                    ),
                  ),
                ),
                if (indexed)
                  PositionedDirectional(
                    top: gutter * .75 + 104,
                    end: gutter,
                    width: _settingsIndexWidth,
                    child: _SettingsIndex(
                      sections: sections,
                      current: _current ?? sections.first,
                      attention: attention,
                      onSelected: _show,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
    // Desktop docks a source's details beside the page; phones and tablets
    // raise them in a sheet over the whole screen ([SourceSheet]).
    if (layout != ShellLayout.desktop ||
        folders == null ||
        folders.model.selected == null) {
      return page;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: page),
        SourcePanel(folders: folders, layout: layout),
      ],
    );
  }
}

String _sectionLabel(AppLocalizations l10n, _SettingsSection section) =>
    switch (section) {
      _SettingsSection.sources => l10n.settingsSourcesTab,
      _SettingsSection.reading => l10n.settingsReadingTab,
      _SettingsSection.pdfComics => l10n.settingsPdfComicsTab,
      _SettingsSection.content => l10n.settingsContentTab,
      _SettingsSection.storage => l10n.settingsStorageTab,
      _SettingsSection.data => l10n.settingsDataTab,
    };

/// The desktop index of Settings' sections: a hairline with each section's
/// name, the one being read marked in `ink` against an `accent` bar, and a
/// warning on Sources while a source must be reconnected.
class _SettingsIndex extends StatelessWidget {
  const _SettingsIndex({
    required this.sections,
    required this.current,
    required this.attention,
    required this.onSelected,
  });

  final List<_SettingsSection> sections;
  final _SettingsSection current;
  final bool attention;
  final ValueChanged<_SettingsSection> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    return Semantics(
      container: true,
      label: l10n.settingsSections,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(start: BorderSide(color: palette.line)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final section in sections)
              _SettingsIndexEntry(
                key: ValueKey('settings-index-${section.name}'),
                label: _sectionLabel(l10n, section),
                selected: section == current,
                warning: attention && section == _SettingsSection.sources,
                onTap: () => onSelected(section),
              ),
          ],
        ),
      ),
    );
  }
}

class _SettingsIndexEntry extends StatelessWidget {
  const _SettingsIndexEntry({
    super.key,
    required this.label,
    required this.selected,
    required this.warning,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool warning;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ShosaiTokens.radiusSm),
        child: Container(
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsetsDirectional.only(
            start: ShosaiTokens.space3,
            end: ShosaiTokens.space2,
          ),
          decoration: BoxDecoration(
            border: BorderDirectional(
              start: BorderSide(
                color: palette.accent.withValues(alpha: selected ? 1 : 0),
                width: 2,
              ),
            ),
          ),
          child: Row(
            spacing: ShosaiTokens.space2,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: shellInterfaceStyle(13, 18).copyWith(
                    color: selected ? palette.ink : palette.inkMuted,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                  ),
                ),
              ),
              if (warning)
                Icon(
                  LucideIcons.triangleAlert,
                  size: 14,
                  color: settingsWarningColor(palette),
                  semanticLabel: l10n.sourceStatusReconnect,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A section's heading: the editorial title over a hairline that runs
/// to the edge, then its introduction.
class _SettingsHeading extends StatelessWidget {
  const _SettingsHeading({required this.title, this.intro});

  final String title;
  final String? intro;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final intro = this.intro;
    return Padding(
      padding: const EdgeInsets.only(bottom: ShosaiTokens.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          // The title keeps its width and the rule takes the rest; a long
          // title wraps before the rule is squeezed away.
          LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * .8,
                  ),
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: shellEditorialStyle(
                        22,
                        26,
                      ).copyWith(color: palette.ink),
                    ),
                  ),
                ),
                const SizedBox(width: ShosaiTokens.space3),
                Expanded(child: Container(height: 1, color: palette.line)),
              ],
            ),
          ),
          if (intro != null)
            Text(
              intro,
              style: shellInterfaceStyle(
                14,
                20,
              ).copyWith(color: palette.inkMuted),
            ),
        ],
      ),
    );
  }
}

/// One setting in a card: its label and hint, with the control beside them
/// or, on a phone, under them. A switch stays beside its label everywhere.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.layout,
    required this.label,
    required this.control,
    this.hint,
    this.inline = false,
  });

  final ShellLayout layout;
  final String label;
  final String? hint;
  final Widget control;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final hint = this.hint;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: [
        Text(
          label,
          style: shellInterfaceStyle(
            14,
            20,
            weight: FontWeight.w500,
          ).copyWith(color: palette.ink),
        ),
        if (hint != null)
          Text(
            hint,
            style: shellInterfaceStyle(
              13,
              18,
            ).copyWith(color: palette.inkMuted),
          ),
      ],
    );
    final stacked = layout == ShellLayout.phone && !inline;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ShosaiTokens.space4,
        vertical: ShosaiTokens.space3,
      ),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [text, control],
            )
          : Row(
              // The control keeps to the trailing edge.
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: text),
                const SizedBox(width: 20),
                // At large text the control wraps rather than overflowing; a
                // switch keeps its size and leaves the label the rest.
                if (inline) control else Flexible(child: control),
              ],
            ),
    );
  }
}

/// A labelled switch row: the whole row toggles it.
class _SettingToggle extends StatelessWidget {
  const _SettingToggle({
    required this.layout,
    required this.label,
    required this.value,
    required this.onChanged,
    this.hint,
  });

  final ShellLayout layout;
  final String label;
  final String? hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: InkWell(
      onTap: () => onChanged(!value),
      excludeFromSemantics: true,
      canRequestFocus: false,
      child: _SettingRow(
        layout: layout,
        label: label,
        hint: hint,
        inline: true,
        control: ShadSwitch(value: value, onChanged: onChanged),
      ),
    ),
  );
}

/// The Reading section: Aa's page and page-turning settings, saved as the
/// ones every book opens with.
class _ReadingSettings extends StatelessWidget {
  const _ReadingSettings({
    required this.layout,
    required this.value,
    required this.onChanged,
  });

  final ShellLayout layout;
  final FlutterReaderSettings value;
  final ValueChanged<FlutterReaderSettings> onChanged;

  /// Aa's text sizes: a share of 18 pt in tenths, from 70 % to 160 %.
  static const double baseFontSize = 18;
  static const int minTextPercent = 70;
  static const int maxTextPercent = 160;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final touch = layout.touch;
    final percent =
        ((value.epubFontSize / baseFontSize * 100) / 10).round() * 10;
    // A step moves the size itself by a tenth of the base, as Aa does, so a
    // step up and a step down return to the same size.
    void textSize(int direction) {
      final size = (value.epubFontSize + direction * baseFontSize / 10).clamp(
        baseFontSize * minTextPercent / 100,
        baseFontSize * maxTextPercent / 100,
      );
      onChanged(value.copyWith(epubFontSize: (size * 100).round() / 100));
    }

    final spacing = value.epubLineSpacing;
    final lower = readerLineSpacingSteps
        .where((step) => step < spacing - .001)
        .lastOrNull;
    final higher = readerLineSpacingSteps
        .where((step) => step > spacing + .001)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsKicker(l10n.settingsReadingPage),
        SettingsCard(
          children: [
            _SettingRow(
              layout: layout,
              label: l10n.readerPageTheme,
              control: SizedBox(
                width: 290,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Row(
                    spacing: ShosaiTokens.space3,
                    children: [
                      for (final theme in readerThemes)
                        Expanded(
                          child: ReaderThemeTile(
                            key: ValueKey('settings-theme-$theme'),
                            theme: theme,
                            label: readerThemeLabel(l10n, theme),
                            selected: value.theme == theme,
                            onPressed: () =>
                                onChanged(value.copyWith(theme: theme)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            _SettingRow(
              layout: layout,
              label: l10n.readerPageTurn,
              control: ShellSegmentedControl<FlutterPageTurn>(
                label: l10n.readerPageTurn,
                touch: touch,
                segments: [
                  for (final turn in FlutterPageTurn.values)
                    (value: turn, label: readerPageTurnLabel(l10n, turn)),
                ],
                selected: value.pageTurn,
                onSelected: (pageTurn) =>
                    onChanged(value.copyWith(pageTurn: pageTurn)),
              ),
            ),
            _SettingRow(
              layout: layout,
              label: l10n.readerTextSize,
              hint: l10n.settingsTextSizeHint,
              control: SizedBox(
                width: touch ? 200 : 176,
                child: ReaderStepper(
                  decreaseKey: const ValueKey('settings-font-decrease'),
                  increaseKey: const ValueKey('settings-font-increase'),
                  decreaseLabel: l10n.readerDecreaseFontSize,
                  increaseLabel: l10n.readerIncreaseFontSize,
                  value: '$percent%',
                  onDecrease: percent > minTextPercent
                      ? () => textSize(-1)
                      : null,
                  onIncrease: percent < maxTextPercent
                      ? () => textSize(1)
                      : null,
                ),
              ),
            ),
            _SettingRow(
              layout: layout,
              label: l10n.readerLineSpacingLabel,
              control: SizedBox(
                width: touch ? 200 : 176,
                child: ReaderStepper(
                  decreaseKey: const ValueKey('settings-line-spacing-decrease'),
                  increaseKey: const ValueKey('settings-line-spacing-increase'),
                  decreaseLabel: l10n.readerDecreaseLineSpacing,
                  increaseLabel: l10n.readerIncreaseLineSpacing,
                  value: l10n.readerLineSpacingValue(
                    spacing.toStringAsFixed(1),
                  ),
                  onDecrease: lower == null
                      ? null
                      : () => onChanged(value.copyWith(epubLineSpacing: lower)),
                  onIncrease: higher == null
                      ? null
                      : () =>
                            onChanged(value.copyWith(epubLineSpacing: higher)),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: ShosaiTokens.space5),
        SettingsKicker(l10n.settingsReadingTurning),
        SettingsCard(
          children: [
            _SettingRow(
              layout: layout,
              label: l10n.readerPages,
              hint: l10n.readerPagesHint,
              control: ShellSegmentedControl<bool>(
                label: l10n.readerPages,
                touch: touch,
                segments: [
                  (value: false, label: l10n.readerOnePage),
                  (value: true, label: l10n.readerTwoPages),
                ],
                selected: value.twoPages,
                onSelected: (twoPages) =>
                    onChanged(value.copyWith(twoPages: twoPages)),
              ),
            ),
            _SettingRow(
              layout: layout,
              label: l10n.readerProgressLabel,
              control: ShellSegmentedControl<FlutterReaderProgress>(
                label: l10n.readerProgressLabel,
                touch: touch,
                segments: [
                  (
                    value: FlutterReaderProgress.page,
                    label: l10n.readerProgressPage,
                  ),
                  (
                    value: FlutterReaderProgress.percent,
                    label: l10n.readerProgressPercent,
                  ),
                  (
                    value: FlutterReaderProgress.off,
                    label: l10n.readerProgressOff,
                  ),
                ],
                selected: value.progress,
                onSelected: (progress) =>
                    onChanged(value.copyWith(progress: progress)),
              ),
            ),
            _SettingToggle(
              layout: layout,
              label: l10n.settingsContinuousReading,
              // A vertical chapter's columns would scroll sideways, so it
              // reads in pages whatever this says.
              hint: l10n.settingsContinuousReadingHint,
              value: value.continuous,
              onChanged: (continuous) =>
                  onChanged(value.copyWith(continuous: continuous)),
            ),
          ],
        ),
      ],
    );
  }
}

/// The PDF & comics section: the PDF zoom default and the direction comics
/// not marked as manga read in.
class _PdfComicsSettings extends StatelessWidget {
  const _PdfComicsSettings({
    required this.layout,
    required this.value,
    required this.onChanged,
  });

  final ShellLayout layout;
  final FlutterReaderSettings value;
  final ValueChanged<FlutterReaderSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final custom = !const [0.0, -1.0, 1.0, 1.5, 2.0].contains(value.pdfZoom);
    return SettingsCard(
      children: [
        _SettingRow(
          layout: layout,
          label: l10n.settingsPdfZoom,
          control: SizedBox(
            width: 220,
            child: ShadSelect<Object>(
              initialValue:
                  value.pdfFit ??
                  switch (value.pdfZoom) {
                    -1 => FlutterPdfFit.fitWidth,
                    final zoom => zoom,
                  },
              minWidth: 220,
              options: [
                ShadOption<Object>(
                  value: 0.0,
                  child: Text(l10n.settingsPdfAutomatic),
                ),
                ShadOption<Object>(
                  value: FlutterPdfFit.columns,
                  child: Text(l10n.readerColumns),
                ),
                ShadOption<Object>(
                  value: FlutterPdfFit.fitPage,
                  child: Text(l10n.readerFitPage),
                ),
                ShadOption<Object>(
                  value: FlutterPdfFit.fitWidth,
                  child: Text(l10n.readerFitWidth),
                ),
                const ShadOption<Object>(value: 1.0, child: Text('100%')),
                const ShadOption<Object>(value: 1.5, child: Text('150%')),
                const ShadOption<Object>(value: 2.0, child: Text('200%')),
                if (custom)
                  ShadOption<Object>(
                    value: value.pdfZoom,
                    child: Text(
                      l10n.settingsCustomZoom((value.pdfZoom * 100).round()),
                    ),
                  ),
              ],
              selectedOptionBuilder: (context, pdfZoom) =>
                  Text(_pdfZoomLabel(pdfZoom, l10n)),
              onChanged: (pdfZoom) {
                if (pdfZoom is FlutterPdfFit) {
                  onChanged(value.copyWith(pdfFit: pdfZoom));
                } else if (pdfZoom is double) {
                  onChanged(value.copyWith(pdfFit: null, pdfZoom: pdfZoom));
                }
              },
            ),
          ),
        ),
        _SettingRow(
          layout: layout,
          label: l10n.settingsComicsRead,
          hint: l10n.settingsComicDirectionHint,
          control: ShellSegmentedControl<bool>(
            label: l10n.settingsComicsRead,
            touch: layout.touch,
            segments: [
              (value: false, label: l10n.readerLeftToRight),
              (value: true, label: l10n.readerRightToLeft),
            ],
            selected: value.comicsRightToLeft,
            onSelected: (rightToLeft) =>
                onChanged(value.copyWith(comicsRightToLeft: rightToLeft)),
          ),
        ),
      ],
    );
  }
}

/// The Content section: whether 18+ free books show in Search, and whether
/// the reader's own 18+ books are hidden from the library (RFD 25).
class _ContentSettings extends StatelessWidget {
  const _ContentSettings({
    required this.layout,
    required this.value,
    required this.onChanged,
    required this.onShowAdult,
  });

  final ShellLayout layout;
  final FlutterReaderSettings value;
  final ValueChanged<FlutterReaderSettings> onChanged;
  final ValueChanged<bool> onShowAdult;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SettingsCard(
      children: [
        _SettingToggle(
          layout: layout,
          label: l10n.settingsShowAdult,
          hint: l10n.settingsShowAdultHint,
          value: value.showAdultBooks,
          onChanged: onShowAdult,
        ),
        _SettingToggle(
          layout: layout,
          label: l10n.settingsHideAdult,
          hint: l10n.settingsHideAdultHint,
          value: value.hideAdultBooks,
          onChanged: (hide) => onChanged(value.copyWith(hideAdultBooks: hide)),
        ),
      ],
    );
  }
}

String _pdfZoomLabel(Object pdfZoom, AppLocalizations l10n) =>
    switch (pdfZoom) {
      0 => l10n.settingsPdfAutomatic,
      FlutterPdfFit.columns => l10n.readerColumns,
      FlutterPdfFit.fitPage => l10n.readerFitPage,
      FlutterPdfFit.fitWidth => l10n.readerFitWidth,
      1 => '100%',
      1.5 => '150%',
      2 => '200%',
      _ => l10n.settingsCustomZoom(((pdfZoom as double) * 100).round()),
    };

/// The Storage section: the automatic download limit with the space those
/// downloads take now, and the removal of downloads left unread.
class _StorageSettings extends StatelessWidget {
  const _StorageSettings({required this.layout, required this.storage});

  final ShellLayout layout;
  final StorageController storage;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final model = storage.model;
    final value = model.storage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (model.failed) ...[
          ShadAlert.destructive(
            title: Text(l10n.storageFailed),
            description: ShadButton.outline(
              onPressed: () => storage.dispatch(const StorageRetried()),
              child: Text(l10n.libraryRetry),
            ),
          ),
          const SizedBox(height: ShosaiTokens.space5),
        ],
        if (value == null)
          if (!model.failed)
            const Center(child: CircularProgressIndicator())
          else
            const SizedBox.shrink()
        else
          SettingsCard(
            children: [
              _SettingRow(
                layout: layout,
                label: l10n.storageDownloadLimit,
                hint: l10n.storageDownloadLimitHint(
                  _storageSize(l10n, value.used),
                ),
                control: SizedBox(
                  width: 160,
                  child: ShadSelect<int>(
                    key: const ValueKey('settings-storage-limit'),
                    initialValue: value.limit,
                    minWidth: 160,
                    options: [
                      for (final limit in downloadLimits)
                        ShadOption<int>(
                          value: limit,
                          child: Text(_storageSize(l10n, limit)),
                        ),
                    ],
                    selectedOptionBuilder: (context, limit) =>
                        Text(_storageSize(l10n, limit)),
                    onChanged: (limit) {
                      if (limit != null && limit != value.limit) {
                        storage.dispatch(StorageLimitChanged(limit));
                      }
                    },
                  ),
                ),
              ),
              _SettingToggle(
                layout: layout,
                label: l10n.storageRemoveUnread,
                hint: l10n.storageRemoveUnreadHint,
                value: value.removeUnread,
                onChanged: (remove) =>
                    storage.dispatch(StorageRemoveUnreadChanged(remove)),
              ),
            ],
          ),
      ],
    );
  }
}

/// [bytes] in binary megabytes under a gigabyte, else gigabytes, so the
/// limits read 256 MB … 4 GB.
String _storageSize(AppLocalizations l10n, int bytes) {
  const mebibyte = 1024 * 1024, gibibyte = 1024 * mebibyte;
  if (bytes < gibibyte) {
    return l10n.storageMegabytes((bytes / mebibyte).round().toString());
  }
  final size = bytes / gibibyte;
  return l10n.storageGigabytes(
    size == size.roundToDouble()
        ? size.round().toString()
        : size.toStringAsFixed(1),
  );
}
