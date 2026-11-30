part of 'view.dart';

class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onChanged == null ? null : () => onChanged!(!value),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: theme.textTheme.muted.fallback(
                        color: theme.colorScheme.mutedForeground,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          ShadSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// A full-width dialog choice that behaves like a button.
///
/// It is a [ShadCard] rather than a `ShadButton` because [ShadDialog] measures
/// its content with unbounded width: a button's fixed height and infinite
/// minimum width clip and overflow the two-line label. The card carries the
/// icon, title and subtitle, while the surrounding [Semantics] and
/// [FocusableActionDetector] supply the button role, the enabled state, a
/// visible focus ring and Enter/Space activation through [ActivateIntent].
class _DialogActionTile extends StatefulWidget {
  const _DialogActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onPressed;

  @override
  State<_DialogActionTile> createState() => _DialogActionTileState();
}

class _DialogActionTileState extends State<_DialogActionTile> {
  bool _focused = false;

  void _activate() => widget.onPressed();

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final radius = theme.cardTheme.radius ?? theme.radius;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Semantics(
        container: true,
        button: true,
        enabled: true,
        onTap: _activate,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (focused) => setState(() => _focused = focused),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                _activate();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: _activate,
            child: Container(
              foregroundDecoration: _focused
                  ? BoxDecoration(
                      border: Border.all(
                        color: theme.colorScheme.ring,
                        width: 2,
                      ),
                      borderRadius: radius,
                    )
                  : null,
              child: ShadCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(widget.icon),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.title),
                          Text(
                            widget.subtitle,
                            style: theme.textTheme.muted.fallback(
                              color: theme.colorScheme.mutedForeground,
                            ),
                          ),
                        ],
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
}

/// What Add books was asked to do.
enum _AddBooksChoice { files, dropbox, googleDrive, folder, folderCopy }

/// Add books: Choose files everywhere, then the storage accounts on phones
/// and tablets, or a folder connected in place on desktop with a switch that
/// copies its books in instead. On a phone it rises from the bottom edge.
class _AddBooksChooser extends StatefulWidget {
  const _AddBooksChooser({required this.mobile, required this.connections});

  /// Phones and tablets never read folders (RFD 12 outcome 6).
  final bool mobile;

  /// Whether storage connections exist in this session at all.
  final bool connections;

  @override
  State<_AddBooksChooser> createState() => _AddBooksChooserState();
}

class _AddBooksChooserState extends State<_AddBooksChooser> {
  bool _copyFolder = false;

  void _choose(_AddBooksChoice choice) => Navigator.pop(context, choice);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final options = [
      _DialogActionTile(
        icon: LucideIcons.file,
        title: l10n.importChooseFiles,
        subtitle: widget.mobile
            ? l10n.importPickedCopyHint
            : l10n.importChooseFilesHint,
        onPressed: () => _choose(_AddBooksChoice.files),
      ),
      if (widget.mobile && widget.connections) ...[
        _DialogActionTile(
          icon: LucideIcons.cloud,
          title: l10n.dropboxConnect,
          subtitle: l10n.importStorageHint,
          onPressed: () => _choose(_AddBooksChoice.dropbox),
        ),
        _DialogActionTile(
          icon: LucideIcons.cloud,
          title: l10n.locationAddGoogleDrive,
          subtitle: l10n.importStorageHint,
          onPressed: () => _choose(_AddBooksChoice.googleDrive),
        ),
      ],
      if (!widget.mobile) ...[
        _DialogActionTile(
          icon: LucideIcons.folder,
          title: l10n.importChooseFolder,
          subtitle: l10n.importChooseFolderHint,
          onPressed: () => _choose(
            _copyFolder || !widget.connections
                ? _AddBooksChoice.folderCopy
                : _AddBooksChoice.folder,
          ),
        ),
        // A session without connections can only copy a folder in.
        if (widget.connections)
          _SettingSwitch(
            title: l10n.importCopyFolder,
            subtitle: l10n.importCopyFolderHint,
            value: _copyFolder,
            onChanged: (value) => setState(() => _copyFolder = value),
          ),
      ],
    ];
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: options,
    );
    final phone =
        ShellLayout.forWidth(MediaQuery.sizeOf(context).width) ==
        ShellLayout.phone;
    if (!phone) {
      return ShadDialog(
        title: Text(l10n.addBooksAction),
        child: SizedBox(width: 480, child: column),
      );
    }
    final palette = ShellPalette.of(context);
    final title = l10n.addBooksAction;
    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .9,
        ),
        child: Material(
          color: palette.chrome,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(ShosaiTokens.radiusLg),
          ),
          clipBehavior: Clip.antiAlias,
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
                      padding: const EdgeInsetsDirectional.only(
                        start: 4,
                        bottom: 8,
                      ),
                      child: Text(
                        title,
                        style: shosaiInterfaceStyleForText(
                          shellInterfaceStyle(
                            17,
                            22,
                            weight: FontWeight.w600,
                          ).copyWith(color: palette.ink),
                          title,
                        ),
                      ),
                    ),
                  ),
                  // Large text scrolls the choices rather than overflowing.
                  Flexible(child: SingleChildScrollView(child: column)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
