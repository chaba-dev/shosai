/// The book sources in Settings: the connections with their status, what
/// can be connected here, and one connection's details, docked beside the
/// page on desktop or in a bottom sheet on phones and tablets
/// (`docs/design-system.md`, Settings).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/shosai_core.dart'
    show LocationException, LocationFailure;
import 'package:shosai_flutter/app_theme.dart';
import 'package:shosai_flutter/core/google_drive_authorization.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/core/platform_folder_location.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/library/folders_controller.dart';
import 'package:shosai_flutter/shell/view.dart';
import 'package:shosai_flutter/theme_tokens.dart';

/// A small upper-case label over a group of rows.
class SettingsKicker extends StatelessWidget {
  const SettingsKicker(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: ShosaiTokens.space2),
    child: Semantics(
      header: true,
      child: Text(
        text.toUpperCase(),
        style: shellInterfaceStyle(
          11,
          14,
          weight: FontWeight.w600,
        ).copyWith(color: ShellPalette.of(context).inkMuted, letterSpacing: .6),
      ),
    ),
  );
}

/// A `surface` card lifted by `shadow-raised`, its rows split by hairlines.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(ShosaiTokens.radiusMd),
        boxShadow: palette.raised,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(ShosaiTokens.radiusMd),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, child) in children.indexed) ...[
                if (index > 0) Container(height: 1, color: palette.line),
                child,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Color settingsWarningColor(ShellPalette palette) => palette.dark
    ? ShosaiTokens.colorDarkWarning
    : ShosaiTokens.colorLightWarning;

Color _successColor(ShellPalette palette) => palette.dark
    ? ShosaiTokens.colorDarkSuccess
    : ShosaiTokens.colorLightSuccess;

Color _dangerColor(ShellPalette palette) =>
    palette.dark ? ShosaiTokens.colorDarkDanger : ShosaiTokens.colorLightDanger;

/// How a connection reads now.
enum _SourceStatus { connected, reconnect, unreachable, notRead }

/// A folder connection kept from an earlier build on a phone or tablet is
/// listed only so it can be disconnected.
bool _readsSource(FoldersController folders, LibraryConnection grant) =>
    folders.supportsFolders ||
    grant.provider != FolderConnectionProvider.providerId;

_SourceStatus _sourceStatus(
  FoldersController folders,
  LibraryConnection grant,
) {
  if (!_readsSource(folders, grant)) return _SourceStatus.notRead;
  final failures = folders.model.failures;
  if (!failures.containsKey(grant.id)) return _SourceStatus.connected;
  return failures[grant.id] == LocationFailure.revoked
      ? _SourceStatus.reconnect
      : _SourceStatus.unreachable;
}

/// Whether [grant] stopped allowing access and must be reconnected.
bool sourceNeedsReconnect(FoldersController folders, LibraryConnection grant) =>
    _sourceStatus(folders, grant) == _SourceStatus.reconnect;

bool _isAccount(LibraryConnection grant) =>
    grant.provider != FolderConnectionProvider.providerId;

/// The words a connection failure shows in Settings.
String _foldersErrorText(
  Object? error,
  AppLocalizations l10n,
) => switch (error) {
  GoogleDriveRegistrationRequired() =>
    l10n.locationGoogleDriveRegistrationRequired,
  GoogleDriveSetupException(
    stage: GoogleDriveSetupStage.tokenExchange,
    oauthError: final error,
  ) =>
    l10n.locationGoogleDriveTokenRejected(error!),
  GoogleDriveSetupException(stage: GoogleDriveSetupStage.permissions) =>
    l10n.locationGoogleDrivePermissionsIncomplete,
  GoogleDriveSetupException(stage: GoogleDriveSetupStage.credentialStorage) =>
    l10n.locationGoogleDriveCredentialStorageFailed,
  LocationException(failure: LocationFailure.offline) => l10n.locationOffline,
  LocationException(failure: LocationFailure.revoked) => l10n.locationRevoked,
  LocationException(failure: LocationFailure.missing) => l10n.locationMissing,
  _ => l10n.locationFailed,
};

/// What kind of source [provider] is, shown beside the name the reader gave
/// it.
String sourceTypeName(AppLocalizations l10n, String provider) =>
    switch (provider) {
      'dropbox' => l10n.sourceTypeDropbox,
      'google-drive' => l10n.sourceTypeGoogleDrive,
      _ => l10n.sourceTypeFolder,
    };

/// The folder a source reads from when no folder inside it was chosen: an
/// account's root, or the device folder that was picked, never the name the
/// reader gave the source.
String sourceRootName(AppLocalizations l10n, LibraryConnection grant) =>
    switch (grant.provider) {
      'google-drive' => l10n.locationMyDrive,
      'dropbox' => l10n.locationDropboxAppFolder,
      _ => grant.configuration['name'] ?? grant.label,
    };

/// A source's status: an icon and words, never colour alone.
class _SourceStatusLabel extends StatelessWidget {
  const _SourceStatusLabel(this.status);

  final _SourceStatus status;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final (icon, color, label, strong) = switch (status) {
      _SourceStatus.connected => (
        LucideIcons.circleCheck,
        _successColor(palette),
        l10n.sourceStatusConnected,
        false,
      ),
      _SourceStatus.reconnect => (
        LucideIcons.triangleAlert,
        settingsWarningColor(palette),
        l10n.sourceStatusReconnect,
        true,
      ),
      _SourceStatus.unreachable => (
        LucideIcons.cloudOff,
        settingsWarningColor(palette),
        l10n.sourceStatusUnreachable,
        false,
      ),
      _SourceStatus.notRead => (
        LucideIcons.circleSlash,
        palette.inkMuted,
        l10n.locationFolderNotRead,
        false,
      ),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Icon(icon, size: 14, color: color),
        Flexible(
          child: Text(
            label,
            style: shellInterfaceStyle(
              12,
              16,
              weight: strong ? FontWeight.w600 : FontWeight.w400,
            ).copyWith(color: strong ? palette.ink : palette.inkMuted),
          ),
        ),
      ],
    );
  }
}

/// A connection's icon: a cloud for an account, a folder for a device
/// folder, on `surface-sunken`.
class _SourceIcon extends StatelessWidget {
  const _SourceIcon(this.icon, {this.size = 36});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: palette.surfaceSunken,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, size: 18, color: palette.ink),
    );
  }
}

/// A pressable card row: the icon, a title with its lines under it, and a
/// trailing status and mark.
class _SourceTile extends StatelessWidget {
  const _SourceTile({
    super.key,
    required this.layout,
    required this.icon,
    required this.title,
    required this.lines,
    required this.trailing,
    required this.onPressed,
    this.selected = false,
  });

  final ShellLayout layout;
  final IconData icon;
  final String title;
  final List<Widget> lines;
  final Widget trailing;
  final VoidCallback? onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return Semantics(
      button: true,
      selected: selected,
      enabled: onPressed != null,
      child: InkWell(
        onTap: onPressed,
        hoverColor: palette.hover,
        child: Container(
          color: selected ? palette.surfaceSunken : null,
          constraints: BoxConstraints(minHeight: layout.touch ? 64 : 56),
          padding: const EdgeInsets.symmetric(
            horizontal: ShosaiTokens.space4,
            vertical: ShosaiTokens.space3,
          ),
          child: Row(
            spacing: ShosaiTokens.space3,
            children: [
              _SourceIcon(icon),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      title,
                      style: shosaiInterfaceStyleForText(
                        shellInterfaceStyle(
                          15,
                          20,
                          weight: FontWeight.w500,
                        ).copyWith(color: palette.ink),
                        title,
                      ),
                    ),
                    ...lines,
                  ],
                ),
              ),
              trailing,
            ],
          ),
        ),
      ),
    );
  }
}

/// The Sources section: the connections with their status, then the
/// sources that can be added here.
class SourcesSection extends StatelessWidget {
  const SourcesSection({
    super.key,
    required this.layout,
    required this.folders,
  });

  final ShellLayout layout;
  final FoldersController folders;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final model = folders.model;
    final phone = layout == ShellLayout.phone;
    final muted = shellInterfaceStyle(13, 18).copyWith(color: palette.inkMuted);
    // While a source's details are open they report their own work.
    final idle = model.selected == null;
    // A new connection waiting for its folder keeps the list until it is
    // saved or cancelled.
    final blocked = model.busy || model.pending != null;
    void add(FoldersMessage message) {
      if (!model.busy) folders.dispatch(message);
    }

    Widget addTile(
      String key,
      IconData icon,
      String title,
      String hint,
      FoldersMessage message,
    ) => _SourceTile(
      key: ValueKey('settings-add-$key'),
      layout: layout,
      icon: icon,
      title: title,
      lines: [Text(hint, style: muted)],
      trailing: Icon(
        LucideIcons.plus,
        size: 16,
        color: blocked ? palette.inkMuted : palette.accent,
      ),
      onPressed: blocked ? null : () => add(message),
    );

    final adds = [
      if (folders.supportsDropbox)
        addTile(
          'dropbox',
          LucideIcons.cloud,
          l10n.sourceDropbox,
          l10n.settingsAddDropboxHint,
          const FoldersAddDropboxRequested(),
        ),
      if (folders.canAddGoogleDrive)
        addTile(
          'google-drive',
          LucideIcons.cloud,
          l10n.sourceGoogleDrive,
          l10n.settingsAddGoogleDriveHint,
          const FoldersAddGoogleDriveRequested(),
        ),
      if (folders.supportsFolders)
        addTile(
          'folder',
          LucideIcons.folder,
          l10n.settingsAddFolder,
          l10n.settingsAddFolderHint,
          const FoldersAddRequested(),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (idle && model.busy)
          Padding(
            padding: const EdgeInsets.only(bottom: ShosaiTokens.space3),
            child: LinearProgressIndicator(
              semanticsLabel: l10n.locationLoading,
            ),
          ),
        if (folders.cleanupPending case final releases when releases.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: ShosaiTokens.space4),
            child: ShadAlert.destructive(
              key: const ValueKey('settings-cleanup-failed'),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final grant in releases)
                    Text(l10n.sourceCleanupFailed(grant.label)),
                ],
              ),
              description: Padding(
                padding: const EdgeInsets.only(top: ShosaiTokens.space2),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ShadButton.outline(
                    key: const ValueKey('settings-cleanup-retry'),
                    height: shosaiShadButtonHeight(context),
                    enabled: folders.canRetryCleanup,
                    onPressed: folders.canRetryCleanup
                        ? () => folders.dispatch(const FoldersCleanupRetried())
                        : null,
                    child: Text(l10n.libraryRetry),
                  ),
                ),
              ),
            ),
          ),
        if (idle && model.error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: ShosaiTokens.space4),
            child: ShadAlert.destructive(
              title: Text(_foldersErrorText(model.error, l10n)),
            ),
          ),
        if (model.grants.isNotEmpty)
          SettingsCard(
            children: [
              for (final grant in model.grants)
                _SourceTile(
                  key: ValueKey('settings-source-${grant.id}'),
                  layout: layout,
                  icon: _isAccount(grant)
                      ? LucideIcons.cloud
                      : LucideIcons.folder,
                  title: grant.label,
                  selected: grant.id == model.selected,
                  lines: [
                    Text(
                      '${sourceTypeName(l10n, grant.provider)} · '
                      '${l10n.locationSourceFolder}: '
                      '${grant.directoryLabel ?? sourceRootName(l10n, grant)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                    if (phone)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: _SourceStatusLabel(
                          _sourceStatus(folders, grant),
                        ),
                      ),
                  ],
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: ShosaiTokens.space3,
                    children: [
                      if (!phone)
                        _SourceStatusLabel(_sourceStatus(folders, grant)),
                      Icon(
                        LucideIcons.chevronRight,
                        size: 16,
                        color: palette.inkMuted,
                      ),
                    ],
                  ),
                  onPressed: blocked
                      ? null
                      : () => folders.dispatch(FoldersSelected(grant.id)),
                ),
            ],
          )
        else if (!model.busy)
          Text(
            folders.supportsFolders
                ? l10n.locationNoFolders
                : l10n.locationNoFoldersMobile,
            style: shellInterfaceStyle(14, 20).copyWith(color: palette.ink),
          ),
        if (adds.isNotEmpty) ...[
          SizedBox(height: phone ? ShosaiTokens.space4 : 28),
          SettingsKicker(l10n.settingsAddSource),
          SettingsCard(children: adds),
        ],
      ],
    );
  }
}

/// A source's details docked beside the page on desktop; Escape closes it.
class SourcePanel extends StatefulWidget {
  const SourcePanel({super.key, required this.folders, required this.layout});

  final FoldersController folders;
  final ShellLayout layout;

  @override
  State<SourcePanel> createState() => _SourcePanelState();
}

class _SourcePanelState extends State<SourcePanel> {
  /// The panel takes focus for each source it opens on: a source chosen with
  /// the pointer leaves focus on the page, where Escape would not reach it.
  final _scope = FocusScopeNode(debugLabel: 'Source panel');
  String? _focused;

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final folders = widget.folders;
    final palette = ShellPalette.of(context);
    void close() => folders.dispatch(const FoldersClosed());
    final selected = folders.model.selected;
    if (selected != _focused) {
      _focused = selected;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_scope.hasFocus) _scope.requestFocus();
      });
    }
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
      child: FocusScope(
        node: _scope,
        child: Container(
          key: const ValueKey('settings-source-panel'),
          width: ShosaiTokens.sizePanelWidth,
          decoration: BoxDecoration(
            color: palette.chrome,
            border: Border(left: BorderSide(color: palette.line)),
          ),
          child: SafeArea(
            left: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: _SourceDetails(
                folders: folders,
                layout: widget.layout,
                onClose: close,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A source's details in a bottom sheet on phones and tablets, over the
/// whole screen; the scrim, Escape and Back close it.
class SourceSheet extends StatefulWidget {
  const SourceSheet({super.key, required this.folders, required this.layout});

  final FoldersController folders;
  final ShellLayout layout;

  @override
  State<SourceSheet> createState() => _SourceSheetState();
}

class _SourceSheetState extends State<SourceSheet> {
  /// The sheet takes focus when it opens: the screen behind it already holds
  /// focus, so autofocus alone would leave Escape with the page.
  final _scope = FocusScopeNode(debugLabel: 'Source sheet');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final folders = widget.folders;
    final layout = widget.layout;
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    void close() => folders.dispatch(const FoldersClosed());
    final size = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) close();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
        child: FocusScope(
          node: _scope,
          child: Stack(
            children: [
              Positioned.fill(
                child: ModalBarrier(
                  key: const ValueKey('settings-source-scrim'),
                  color: palette.dark
                      ? ShosaiTokens.colorDarkScrim
                      : ShosaiTokens.colorLightScrim,
                  onDismiss: close,
                  semanticsLabel: l10n.locationClose,
                ),
              ),
              // The sheet takes at most 88 % of the screen, and never the
              // status bar: while the keyboard is open, the space above it
              // can be shorter than that 88 %.
              LayoutBuilder(
                builder: (context, constraints) => Align(
                  alignment: Alignment.bottomCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(
                        0,
                        math.min(
                          size.height * .88,
                          constraints.maxHeight -
                              MediaQuery.paddingOf(context).top -
                              ShosaiTokens.space2,
                        ),
                      ),
                      maxWidth: 640,
                    ),
                    child: Material(
                      key: const ValueKey('settings-source-sheet'),
                      color: palette.chrome,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(ShosaiTokens.radiusLg),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SafeArea(
                        top: false,
                        // The handle scrolls with the details, so a sheet
                        // squeezed shorter than the handle still lays out
                        // and grows back with its field still focused.
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(
                            ShosaiTokens.space4,
                            0,
                            ShosaiTokens.space4,
                            ShosaiTokens.space6,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: Container(
                                  width: 36,
                                  height: 4,
                                  margin: const EdgeInsets.fromLTRB(
                                    0,
                                    ShosaiTokens.space2,
                                    0,
                                    ShosaiTokens.space2 * 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: palette.lineStrong,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                              _SourceDetails(
                                folders: folders,
                                layout: layout,
                                onClose: close,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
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

/// A source's name, edited in place and saved explicitly.
class _SourceName extends StatefulWidget {
  const _SourceName({
    super.key,
    required this.name,
    required this.enabled,
    required this.onSave,
  });

  final String name;
  final bool enabled;
  final ValueChanged<String> onSave;

  @override
  State<_SourceName> createState() => _SourceNameState();
}

class _SourceNameState extends State<_SourceName> {
  late final _name = TextEditingController(text: widget.name)
    ..addListener(() => setState(() {}));

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _canSave {
    final name = _name.text.trim();
    return widget.enabled &&
        name.isNotEmpty &&
        name != widget.name &&
        name.runes.length <= LibraryFolders.maxNameLength;
  }

  void _save() {
    if (_canSave) widget.onSave(_name.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final height = shosaiShadButtonHeight(context);
    return Row(
      spacing: ShosaiTokens.space2,
      children: [
        Expanded(
          child: MergeSemantics(
            child: Semantics(
              textField: true,
              label: l10n.sourceName,
              child: ShadInput(
                key: const ValueKey('settings-source-name'),
                controller: _name,
                enabled: widget.enabled,
                maxLength: LibraryFolders.maxNameLength,
                style: ShadTheme.of(
                  context,
                ).textTheme.small.copyWith(fontSize: 14, height: 20 / 14),
                // As tall as the Save button beside it.
                padding: EdgeInsets.symmetric(
                  horizontal: ShosaiTokens.space3,
                  vertical: (height - 20) / 2,
                ),
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
              ),
            ),
          ),
        ),
        ShadButton.outline(
          key: const ValueKey('settings-source-name-save'),
          height: height,
          enabled: _canSave,
          onPressed: _canSave ? _save : null,
          child: Text(l10n.sourceNameSave),
        ),
      ],
    );
  }
}

/// A labelled part of a source's details.
class _SourceField extends StatelessWidget {
  const _SourceField({required this.label, required this.child, this.hint});

  final String label;
  final Widget child;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final hint = this.hint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Semantics(
          header: true,
          child: Text(
            label,
            style: shellInterfaceStyle(
              12,
              16,
              weight: FontWeight.w600,
            ).copyWith(color: palette.ink),
          ),
        ),
        child,
        if (hint != null)
          Text(
            hint,
            style: shellInterfaceStyle(
              12,
              16,
            ).copyWith(color: palette.inkMuted),
          ),
      ],
    );
  }
}

/// A connection's details: its status, the reconnect notice when it stopped
/// allowing access, its source folder, the book check, signing in again and
/// disconnecting; or the folder chooser while a folder is being chosen.
class _SourceDetails extends StatelessWidget {
  const _SourceDetails({
    required this.folders,
    required this.layout,
    required this.onClose,
  });

  final FoldersController folders;
  final ShellLayout layout;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final palette = ShellPalette.of(context);
    final model = folders.model;
    final grant =
        model.pending ??
        model.grants.where((grant) => grant.id == model.selected).firstOrNull;
    if (grant == null) return const SizedBox.shrink();
    final buttonHeight = shosaiShadButtonHeight(context);
    final status = model.pending == null ? _sourceStatus(folders, grant) : null;
    final enabled = !model.busy;
    final muted = shellInterfaceStyle(13, 18).copyWith(color: palette.inkMuted);
    final danger = _dangerColor(palette);
    final account = _isAccount(grant);

    final header = Row(
      spacing: ShosaiTokens.space3,
      children: [
        _SourceIcon(account ? LucideIcons.cloud : LucideIcons.folder, size: 40),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Semantics(
                header: true,
                child: Text(
                  grant.label,
                  style: shellEditorialStyle(
                    20,
                    24,
                  ).copyWith(color: palette.ink),
                ),
              ),
              Text(sourceTypeName(l10n, grant.provider), style: muted),
              if (status != null) _SourceStatusLabel(status),
            ],
          ),
        ),
        Tooltip(
          message: l10n.locationClose,
          child: ShadIconButton.ghost(
            key: const ValueKey('settings-source-close'),
            icon: Icon(LucideIcons.x, size: 18, color: palette.inkMuted),
            onPressed: model.saving ? null : onClose,
          ),
        ),
      ],
    );

    final children = <Widget>[
      header,
      if (model.busy)
        LinearProgressIndicator(semanticsLabel: l10n.locationLoading),
      if (model.error != null)
        Text(
          _foldersErrorText(model.error, l10n),
          style: shellInterfaceStyle(13, 18).copyWith(color: danger),
        ),
    ];

    if (model.choosingDirectory) {
      final startingFolder = sourceRootName(l10n, grant);
      final directory = model.parents.lastOrNull?.name ?? startingFolder;
      children.addAll([
        _SourceField(
          label: model.pending != null
              ? l10n.sourceChooseFolder
              : l10n.locationChooseFolder,
          hint: model.pending != null ? l10n.locationConfirmSource : null,
          child: Row(
            children: [
              Tooltip(
                message: l10n.locationBack,
                child: ShadIconButton.ghost(
                  key: const ValueKey('settings-folder-back'),
                  icon: const Icon(LucideIcons.arrowLeft, size: 18),
                  onPressed:
                      model.saving || (model.busy && model.pending == null)
                      ? null
                      : () => folders.dispatch(const FoldersBackRequested()),
                ),
              ),
              Expanded(
                child: Text(
                  directory,
                  overflow: TextOverflow.ellipsis,
                  style: shosaiInterfaceStyleForText(
                    shellInterfaceStyle(
                      14,
                      20,
                      weight: FontWeight.w500,
                    ).copyWith(color: palette.ink),
                    directory,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (model.error != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ShadButton.outline(
              height: buttonHeight,
              enabled: enabled,
              onPressed: enabled
                  ? () => folders.dispatch(const FoldersRetryRequested())
                  : null,
              child: Text(l10n.libraryRetry),
            ),
          ),
        if (model.entries.any((entry) => entry.isDirectory))
          SettingsCard(
            children: [
              for (final entry in model.entries.where(
                (entry) => entry.isDirectory,
              ))
                _SourceTile(
                  layout: layout,
                  icon: LucideIcons.folder,
                  title: entry.name,
                  lines: const [],
                  trailing: Icon(
                    LucideIcons.chevronRight,
                    size: 16,
                    color: palette.inkMuted,
                  ),
                  onPressed: enabled
                      ? () => folders.dispatch(FoldersEntryChosen(entry))
                      : null,
                ),
            ],
          ),
        if (model.nextCursor != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ShadButton.outline(
              height: buttonHeight,
              enabled: enabled,
              onPressed: enabled
                  ? () => folders.dispatch(const FoldersNextRequested())
                  : null,
              child: Text(l10n.locationNextPage),
            ),
          ),
        Wrap(
          spacing: ShosaiTokens.space2,
          runSpacing: ShosaiTokens.space2,
          children: [
            ShadButton(
              key: const ValueKey('settings-folder-use'),
              height: buttonHeight,
              enabled: enabled && model.error == null,
              onPressed: enabled && model.error == null
                  ? () => folders.dispatch(const FoldersDirectorySaved())
                  : null,
              child: Text(l10n.locationUseFolder),
            ),
            ShadButton.outline(
              height: buttonHeight,
              enabled: !(model.saving || (model.busy && model.pending == null)),
              onPressed: model.saving || (model.busy && model.pending == null)
                  ? null
                  : model.pending != null
                  ? () => folders.dispatch(const FoldersCancelRequested())
                  : () => folders.dispatch(FoldersSelected(grant.id)),
              child: Text(l10n.locationCancel),
            ),
          ],
        ),
      ]);
    } else if (status == _SourceStatus.notRead) {
      children.add(Text(l10n.locationFolderNotRead, style: muted));
    } else {
      final reconnect = folders.canReconnect(grant);
      void reconnectNow() =>
          folders.dispatch(const FoldersReconnectRequested());
      if (status == _SourceStatus.reconnect) {
        children.add(
          _SourceNotice(
            title: l10n.sourceRevokedTitle(grant.label),
            // A folder is not chosen again in place: another folder with the
            // same layout could take its books' place.
            body: reconnect
                ? l10n.locationReconnectDescription
                : grant.provider == 'dropbox'
                ? l10n.sourceReconnectDropboxHint
                : account
                ? l10n.locationRevoked
                : l10n.sourceReconnectFolderHint,
            action: reconnect
                ? ShadButton(
                    key: const ValueKey('settings-source-reconnect'),
                    height: buttonHeight,
                    enabled: enabled,
                    onPressed: enabled ? reconnectNow : null,
                    child: Text(l10n.locationReconnect),
                  )
                : null,
          ),
        );
      }
      if (status == _SourceStatus.unreachable) {
        children.add(
          _SourceNotice(
            title: l10n.sourceStatusUnreachable,
            body: switch (model.failures[grant.id]) {
              final failure? => _foldersErrorText(
                LocationException(failure),
                l10n,
              ),
              null => l10n.locationFailed,
            },
          ),
        );
      }
      final folder = grant.directoryLabel ?? sourceRootName(l10n, grant);
      children.addAll([
        _SourceField(
          label: l10n.sourceName,
          hint: l10n.sourceNameHint,
          child: _SourceName(
            // A new name or another source starts the field afresh.
            key: ValueKey('settings-source-name-${grant.id}-${grant.label}'),
            name: grant.label,
            enabled: enabled,
            onSave: (name) => folders.dispatch(FoldersRenameRequested(name)),
          ),
        ),
        _SourceField(
          label: l10n.locationSourceFolder,
          hint: l10n.locationSourceDescription,
          child: Row(
            spacing: ShosaiTokens.space2,
            children: [
              Icon(LucideIcons.folder, size: 16, color: palette.inkMuted),
              Expanded(
                child: Text(
                  folder,
                  style: shosaiInterfaceStyleForText(
                    shellInterfaceStyle(14, 20).copyWith(color: palette.ink),
                    folder,
                  ),
                ),
              ),
              ShellLink(
                key: const ValueKey('settings-source-change'),
                label: l10n.sourceChange,
                style: shellInterfaceStyle(14, 20),
                onPressed: () =>
                    folders.dispatch(const FoldersChooseDirectoryRequested()),
              ),
            ],
          ),
        ),
        _SourceField(
          label: l10n.sourceBookAccess,
          hint: l10n.locationCheckBooksDescription,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              ShadButton.outline(
                key: const ValueKey('settings-source-check'),
                height: buttonHeight,
                enabled: enabled,
                onPressed: enabled
                    ? () => folders.dispatch(const FoldersCheckBooksRequested())
                    : null,
                child: Text(l10n.locationCheckBooks),
              ),
              if (model.verification case final verification?)
                Text(
                  verification.verified + verification.unavailable == 0
                      ? l10n.locationCheckBooksEmpty
                      : l10n.locationCheckBooksResult(
                          verification.verified,
                          verification.unavailable,
                        ),
                  style: shellInterfaceStyle(
                    13,
                    18,
                  ).copyWith(color: palette.ink),
                ),
            ],
          ),
        ),
        if (reconnect && account && status != _SourceStatus.reconnect)
          _SourceField(
            label: l10n.sourceSignIn,
            hint: l10n.locationReconnectDescription,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ShadButton.outline(
                key: const ValueKey('settings-source-sign-in'),
                height: buttonHeight,
                enabled: enabled,
                onPressed: enabled ? reconnectNow : null,
                child: Text(l10n.locationReconnect),
              ),
            ),
          ),
      ]);
    }

    if (model.pending == null && !model.choosingDirectory) {
      children.addAll([
        Container(height: 1, color: palette.line),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: buttonHeight),
              child: ShadButton.outline(
                key: const ValueKey('settings-source-disconnect'),
                foregroundColor: danger,
                hoverForegroundColor: danger,
                pressedForegroundColor: danger,
                enabled: enabled,
                onPressed: enabled
                    ? () => folders.dispatch(FoldersRemoveRequested(grant.id))
                    : null,
                // The label names the source, so at large text it wraps and
                // the button grows with it instead of cutting it.
                height: 0,
                padding: const EdgeInsets.symmetric(
                  vertical: ShosaiTokens.space2,
                  horizontal: ShosaiTokens.space4,
                ),
                child: Flexible(
                  child: Text(
                    l10n.sourceDisconnect(grant.label),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
            Text(
              account
                  ? l10n.sourceDisconnectAccountHint(
                      sourceTypeName(l10n, grant.provider),
                    )
                  : l10n.sourceDisconnectFolderHint,
              style: shellInterfaceStyle(
                12,
                16,
              ).copyWith(color: palette.inkMuted),
            ),
          ],
        ),
      ]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: children,
    );
  }
}

/// A notice at the top of a source's details: a warning with its title,
/// what happened and the action that recovers, if there is one.
class _SourceNotice extends StatelessWidget {
  const _SourceNotice({required this.title, required this.body, this.action});

  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final action = this.action;
    return Container(
      padding: const EdgeInsets.all(ShosaiTokens.space3),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(ShosaiTokens.radiusMd),
        boxShadow: palette.raised,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              LucideIcons.triangleAlert,
              size: 18,
              color: settingsWarningColor(palette),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  title,
                  style: shellInterfaceStyle(
                    14,
                    20,
                    weight: FontWeight.w600,
                  ).copyWith(color: palette.ink),
                ),
                Text(
                  body,
                  style: shellInterfaceStyle(
                    13,
                    18,
                  ).copyWith(color: palette.inkMuted),
                ),
                if (action != null) ...[const SizedBox(height: 6), action],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
