import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/shosai_core.dart' show BookFormat, GenreAliasTable;
import 'package:shosai_flutter/app_theme.dart';
import 'package:shosai_flutter/core/app_diagnostics.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/user_data_save.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/notices/notices.dart';
import 'package:shosai_flutter/reader/controller.dart';
import 'package:shosai_flutter/reader/pdf/pdfrx_engine.dart';
import 'package:shosai_flutter/reader/view.dart';
import 'package:shosai_flutter/core/bridge.dart';

export 'package:shosai_flutter/reader/view.dart'
    show
        PagePainter,
        ReaderScreen,
        WelcomePanel,
        pageColors,
        pageImageSource,
        usesExplicitSelectionAnnouncements;

export 'package:shosai_flutter/reader/controller.dart'
    show
        AnnotationAssociationPicker,
        AnnotationAssociationPickerCanceller,
        AnnotationAssociationCancelled,
        AnnotationAssociationChoice,
        AnnotationAssociationNextPage,
        AnnotationAssociationPage,
        AnnotationAssociationPreviousPage,
        AnnotationAssociationSelected,
        PageDecoder,
        NoteEditorCanceller,
        ReaderController,
        ReaderPersistenceException,
        ReaderPickedDocument,
        ReaderAnnotationAssociationRequested,
        ReaderAnnotationReloadRequested,
        ReaderAnnotationDeleted,
        ReaderAnnotationNavigated,
        ReaderAnnotationNoteRequested,
        ReaderAnnotationNoteSaved,
        ReaderAnnotationUpdated,
        ReaderFocusTarget,
        ReaderLayout,
        ReaderLayoutChanged,
        ReaderViewportChanged,
        ReaderMemoryPressureReceived,
        ReaderMessage,
        ReaderModel,
        ReaderOpenRequested,
        ReaderPlace,
        ReaderPlaceRequested,
        ReaderPlaceRequests,
        ReaderReturnDismissed,
        ReaderReturnPoint,
        ReaderReturnRequested,
        ReaderResumed,
        ReaderSelection,
        ReaderSelectionAllRequested,
        ReaderSelectionAnnouncer,
        ReaderSelectionActionsRequested,
        ReaderSelectionCancelled,
        ReaderSelectionCommitted,
        ReaderSelectionCopyRequested,
        ReaderSelectionEnded,
        ReaderSelectionExtended,
        ReaderSelectionHandleStarted,
        ReaderSelectionKeyboardExtended,
        ReaderSelectionMovement,
        ReaderSelectionNoteRequested,
        ReaderSelectionPhase,
        ReaderSelectionPointerCancelled,
        ReaderSelectionPointerEnded,
        ReaderSelectionPointerMoved,
        ReaderSelectionPointerPressedOutside,
        ReaderSelectionPointerStarted,
        ReaderContentState,
        ReaderSelectionStarted,
        ReaderSuspended,
        ReaderUnitRequested,
        ReaderSearchRequested,
        ReaderBookmarkToggled,
        ReaderBookmarkDeleted,
        ReaderBookmarkNavigated,
        ReaderPageNoteRequested,
        ReaderBookNoteRequested,
        ReaderNoteSaved,
        ReaderNoteDeleted,
        ReaderNoteNavigated,
        ReaderPanel,
        ReaderPanelToggled,
        ReaderSearchToggled,
        ReaderBackRequested,
        ReaderPanelFocusRequested,
        ReaderDisplayUnit,
        ReaderProgressKind,
        ReaderProgressPresentation,
        ReaderModalEffect,
        ReaderNavigationAdapter,
        ReaderProgressSource;

Future<void> main() async {
  installAppDiagnostics();
  WidgetsFlutterBinding.ensureInitialized();
  await reclaimUserDataExports();
  final owner = await applicationCoreOwner();
  // The core outlives every reader and library bridge; it closes once, when
  // the application exits, after the bridges have drained.
  AppLifecycleListener(
    onExitRequested: () async {
      await closeApplicationCores();
      return AppExitResponse.exit;
    },
  );
  runApp(ShosaiApp(productBridgeFactory: owner.bridge));
}

/// The owner of the Dart core opened in each application-support directory:
/// one store owner per database, however many bridges share it.
final Map<String, Future<CoreOwner>> _cores = {};

/// The owner of the Dart core in [applicationSupportDirectory] (the
/// platform's application-support directory by default), opened on first
/// use and shared until [closeApplicationCores].
Future<CoreOwner> applicationCoreOwner({
  Future<Directory> Function()? applicationSupportDirectory,
}) async {
  final directory =
      await (applicationSupportDirectory ?? getApplicationSupportDirectory)();
  final pending = _cores[directory.path] ??= _openCore(directory.path);
  try {
    return await pending;
  } catch (_) {
    if (identical(_cores[directory.path], pending)) {
      _cores.remove(directory.path);
    }
    rethrow;
  }
}

Future<CoreOwner> _openCore(String directory) async => CoreOwner(
  await ShosaiCore.open(
    directory,
    pdfEngine: PdfrxPdfEngine(),
    genreAliases: GenreAliasTable.parse(
      await rootBundle.loadString('assets/genres/aliases.json'),
      await rootBundle.loadString('assets/genres/taxonomy.json'),
    ),
  ),
);

/// An application bridge over the Dart core in the application-support
/// directory, for tools that build their own bridges.
Future<FlutterBridge> createApplicationBridge({
  Future<Directory> Function()? applicationSupportDirectory,
}) async => (await applicationCoreOwner(
  applicationSupportDirectory: applicationSupportDirectory,
)).bridge();

/// Dispose every bridge over the cores [applicationCoreOwner] opened, wait
/// for them to drain and close the cores. A later bridge opens its core
/// again, so a test can check what a fresh store reads back.
Future<void> closeApplicationCores() async {
  final owners = List.of(_cores.values);
  _cores.clear();
  await Future.wait([
    for (final owner in owners)
      owner.then((owner) => owner.close(), onError: (_) {}),
  ]);
}

/// The production application composition: Shad and Material themes, the
/// localization delegates, the [NoticeHost] that presents controller notices
/// and the [ShadAppBuilder] layer that installs the toaster and sonner hosts.
/// [home] is the shell content, so widget tests can render the real composition
/// while substituting only the platform boundary beneath it.
///
/// [locale] is the test injection point for the application language. The
/// production app leaves it null, so the supported system locale is used and an
/// unsupported system language falls back to the first supported locale
/// (English).
///
/// [noticeCenter] is the center [ShosaiApp] creates so the same reporter can be
/// injected into the feature controllers it builds. A test may pass its own
/// center to drive notices through the real host; when omitted, the shell owns
/// one for the lifetime of the render.
class ShosaiShell extends StatefulWidget {
  const ShosaiShell({
    super.key,
    required this.home,
    this.locale,
    this.noticeCenter,
  });

  final Widget home;
  final Locale? locale;
  final NoticeCenter? noticeCenter;

  @override
  State<ShosaiShell> createState() => _ShosaiShellState();
}

class _ShosaiShellState extends State<ShosaiShell> {
  NoticeCenter? _ownedCenter;

  NoticeCenter get _center =>
      widget.noticeCenter ?? (_ownedCenter ??= NoticeCenter());

  @override
  void didUpdateWidget(ShosaiShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.noticeCenter != widget.noticeCenter) {
      _ownedCenter?.dispose();
      _ownedCenter = null;
    }
  }

  @override
  void dispose() {
    _ownedCenter?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ShadApp.custom(
      theme: shosaiShadTheme(Brightness.light),
      darkTheme: shosaiShadTheme(Brightness.dark),
      appBuilder: (context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: widget.locale,
        theme: shosaiMaterialTheme(context),
        darkTheme: shosaiMaterialTheme(context, Brightness.dark),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalShadLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => ShadAppBuilder(child: child!),
        restorationScopeId: 'shosai',
        // The notice host sits inside the navigator's route content so its
        // surfaces have an Overlay (tooltips, focus) and are covered by a modal
        // route the way the rest of the home surface is; the Sonner toasts it
        // presents live in the host ShadAppBuilder installs above the navigator.
        home: NoticeHost(center: _center, child: widget.home),
      ),
    );
  }
}

/// Chooses a supported document for the reader's more panel (RD-10).
///
/// The reader opens the picked document through its normal open path; a
/// cancellation returns null and stays neutral. The platform picker is the
/// same capability the library import flow uses.
Future<ReaderPickedDocument?> pickReaderDocument({
  AppLocalizations? localizations,
}) async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label:
            localizations?.importBooksType ??
            lookupAppLocalizations(const Locale('en')).importBooksType,
        extensions: BookFormat.supportedExtensions,
      ),
    ],
  );
  if (file == null) return null;
  return ReaderPickedDocument(file.path);
}

class ShosaiApp extends StatefulWidget {
  const ShosaiApp({
    super.key,
    this.bridge,
    this.productBridgeFactory,
    this.locale,
  }) : assert(
         (bridge == null) != (productBridgeFactory == null),
         'the app takes exactly one of bridge and productBridgeFactory',
       );

  final FlutterBridge? bridge;
  final FlutterBridge Function()? productBridgeFactory;

  /// Application language for tests; the production app leaves it null and uses
  /// the supported system locale.
  final Locale? locale;

  @override
  State<ShosaiApp> createState() => _ShosaiAppState();
}

class _ShosaiAppState extends State<ShosaiApp> {
  /// The application's single notice center.
  ///
  /// It outlives every feature controller, so a notice reported by one surface
  /// survives navigation and is presented by the one host the shell installs.
  final NoticeCenter _noticeCenter = NoticeCenter();

  @override
  void dispose() {
    _noticeCenter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ShosaiShell(
      locale: widget.locale,
      noticeCenter: _noticeCenter,
      home: widget.productBridgeFactory == null
          ? ReaderScreen(bridge: widget.bridge!)
          : ProductShell(
              bridgeFactory: widget.productBridgeFactory!,
              noticeReporter: _noticeCenter.reporter,
              readerBuilder:
                  (
                    bridge,
                    book,
                    settings,
                    path,
                    bookId,
                    locatorChanged,
                    noticeReporter,
                    openBooksAction,
                    displayChanged,
                    placeRequests,
                  ) => ReaderScreen(
                    bridge: bridge,
                    initialPath: path,
                    initialBookId: bookId,
                    placeRequests: placeRequests,
                    initialSettings: settings,
                    onLocatorChanged: locatorChanged,
                    noticeReporter: noticeReporter,
                    openBooksAction: openBooksAction,
                    onDisplayChanged: displayChanged,
                    // The more panel's open-book action uses the same platform
                    // picker capability as the library import flow; the reader
                    // opens the picked document through its normal open path.
                    documentPicker: () => pickReaderDocument(
                      localizations: lookupAppLocalizations(
                        basicLocaleListResolution([
                          widget.locale ??
                              WidgetsBinding.instance.platformDispatcher.locale,
                        ], AppLocalizations.supportedLocales),
                      ),
                    ),
                  ),
            ),
    );
  }
}
