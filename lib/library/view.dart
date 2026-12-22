import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/catalog.dart' show catalogAdultAudience;
import 'package:shosai_core/shosai_core.dart'
    show
        BookLocator,
        BookGenres,
        GenreSource,
        GenreTaxonomyValue,
        genreKinds,
        BookEdition,
        NewArrivals,
        CollectionSummary,
        CollectionSort,
        LibrarySort,
        collectionNameLimit,
        SeriesSummary,
        SeriesCandidate,
        SeriesUnit,
        SeriesLine,
        SeriesAssertion,
        SeriesEditLine,
        SeriesPosition,
        SeriesSource,
        SeriesGaps,
        seriesNameLimit,
        EditionFile,
        BookFormat,
        BookProtection,
        EditionMatchEvidence,
        downloadLimits;
import 'package:shosai_flutter/android_document_import_adapter.dart';
import 'package:shosai_flutter/app_theme.dart';
import 'package:shosai_flutter/core/records.dart';
import 'package:shosai_flutter/core/user_data_save.dart';
import 'package:shosai_flutter/shared/pdf_password_dialog.dart';
import 'package:shosai_flutter/shared/protected_book_dialog.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/core/connection_credentials.dart';
import 'package:shosai_flutter/core/download_storage.dart';
import 'package:shosai_flutter/core/platform_folder_location.dart';
import 'package:shosai_flutter/core/dropbox_authorization.dart';
import 'package:shosai_flutter/core/dropbox_connection.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/library/controller.dart';
import 'package:shosai_flutter/library/dropbox_dialog.dart';
import 'package:shosai_flutter/library/errors.dart';
import 'package:shosai_flutter/library/folders_controller.dart';
import 'package:shosai_flutter/library/folders_view.dart';
import 'package:shosai_flutter/library/storage_controller.dart';
import 'package:shosai_flutter/notices/library_notice_text.dart';
import 'package:shosai_flutter/notices/notices.dart';
import 'package:shosai_flutter/opened_documents.dart';
import 'package:shosai_flutter/reader/controller.dart';
import 'package:shosai_flutter/reader/view.dart'
    show
        ReaderStepper,
        ReaderThemeTile,
        readerLineSpacingSteps,
        readerPageTurnLabel,
        readerThemeLabel,
        readerThemes;
import 'package:shosai_flutter/shared/shad_widgets.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/shell/view.dart';
import 'package:shosai_flutter/theme_tokens.dart';
import 'package:url_launcher/url_launcher.dart';

export 'package:shosai_flutter/library/controller.dart';

part 'view_collection.dart';
part 'view_collections.dart';
part 'view_dialogs.dart';
part 'view_editions.dart';
part 'view_genre_edit.dart';
part 'view_list.dart';
part 'view_navigation.dart';
part 'view_series_edit.dart';
part 'view_settings.dart';

typedef ProductReaderBuilder = Widget Function(
  FlutterBridge bridge,
  FlutterLibraryBook book,
  FlutterReaderSettings? settings,
  String initialPath,
  int? initialBookId,
  void Function(String path, int? bookId) locatorChanged,
  ReaderNoticeReporter noticeReporter,
  Widget openBooksAction,
  ReaderDisplaySink displayChanged,
  ReaderPlaceRequests placeRequests,
);

class ProductShell extends StatefulWidget {
  const ProductShell({
    super.key,
    required this.bridgeFactory,
    required this.readerBuilder,
    this.androidImport,
    this.noticeReporter,
  });

  final FlutterBridge Function() bridgeFactory;
  final ProductReaderBuilder readerBuilder;
  final AndroidDocumentImportAdapter? androidImport;

  /// The application notice center's reporter, injected by the composition
  /// root. A shell built without one presents no library feedback.
  final NoticeReporter? noticeReporter;

  @override
  State<ProductShell> createState() => _ProductShellState();
}

class _ProductShellState extends State<ProductShell> with RestorationMixin {
  /// The open books and whether the reader was showing, kept across a
  /// platform restoration.
  final RestorableStringN _session = RestorableStringN(null);
  final Set<Route<Object?>> _dialogRoutes = {};
  NavigatorState? _navigator;
  _RestoredSession? _pendingRestoredSession;
  bool _restoredOpenScheduled = false;

  /// Whether a platform restoration brought a session back; it is newer than
  /// the open books saved with the library.
  bool _platformRestored = false;
  bool _started = false;

  /// The open book a restored session was reading: the library opens it
  /// once it is idle, unless the person has gone to a book first.
  int? _pendingResume;

  /// The open books are saved with the library through a bridge of their
  /// own, which outlives the shell until its last save settles.
  late final FlutterBridge _sessionBridge = widget.bridgeFactory();
  late final ShosaiRecords _sessionRecords = recordsOf(_sessionBridge);

  /// Actions chosen from the rail run after reader saves finish and the
  /// library becomes idle again. The book remains in Reading now.
  LibraryMessage? _pendingLibraryAction;

  late final ShellController _shell = ShellController(
    presentReader: _presentReader,
    dismissReader: _dismissReader,
    capturePageMiniature: _capturePageMiniature,
    loadOpenBooks: _sessionRecords.loadOpenBooks,
    saveOpenBooks: _sessionRecords.saveOpenBooks,
    resumeReading: (book) {
      _pendingResume = book.id;
      _scheduleRestoredOpen();
    },
  )..addListener(_shellChanged);
  ModalRoute<void>? _readerRoute;

  /// The Notes place's list; it lists again each time the place shows.
  late final ShellNotesController _notes = ShellNotesController(
    bridge: widget.bridgeFactory(),
  )..addListener(_notesChanged);
  bool _notesShowing = false;

  /// Whether the Add books chooser is open over the library.
  bool _choosingImport = false;

  /// The connections while Settings shows: created when it opens and
  /// closed when it goes, after which the library rescans its sources if a
  /// connection changed.
  FoldersController? _settingsFolders;
  bool _settingsShowing = false;

  /// The download storage while Settings shows; null where this build
  /// fetches no books from sources.
  StorageController? _settingsStorage;

  /// The search palette's searches; its query carries over between openings.
  late final ShellSearchController _search = ShellSearchController(
    bridge: widget.bridgeFactory(),
  );
  Route<ShellSearchChoice>? _searchRoute;

  final _browseSearchFocus = FocusNode();
  final _browseFilterFocus = FocusNode(debugLabel: 'Search filters');
  late final BrowseController _browse = BrowseController(
    bridge: widget.bridgeFactory(),
    openBook: (book) => controller.dispatch(LibraryBookOpened(book)),
    libraryChanged: () => controller.dispatch(const LibraryRefreshed()),
    openLink: (uri) async {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw StateError('The source could not be opened');
      }
    },
  );
  bool _browseShowing = false;
  bool _browseAdult = false;

  /// The book a note or search hit was opened in and its place: the reader
  /// built next for that book opens there instead of where it was left.
  (int, ReaderPlace)? _openAt;

  /// The reader for the current open book, built once per book so a locator
  /// report does not rebuild it, and the places the shell asks it to go to.
  (int, Widget, ReaderPlaceRequests)? _reader;

  /// The open books the reader showed during one presentation; their saves
  /// are drained before the library reloads.
  final Set<int> _shownBooks = {};
  List<FlutterLibraryBook>? _listedBooks;
  final OpenedDocuments _openedDocuments = OpenedDocuments();
  late final AndroidDocumentImportAdapter _androidImport =
      widget.androidImport ?? AndroidDocumentImportAdapter();
  final Set<String> _providerOperations = {};
  int _providerRevision = 0;
  AppLocalizations _localizations = lookupAppLocalizations(const Locale('en'));
  late final LibraryController controller = LibraryController(
    bridge: widget.bridgeFactory(),
    saveData: saveUserData,
    confirmRemoval: _confirmRemoval,
    confirmAdult: _confirmAdult,
    pickImport: _pickImport,
    openBook: _openBook,
    onBookRemoved: (id) => _shell.dispatch(ShellBookClosed(id)),
    onSearchLibraryChanged: () =>
        _browse.dispatch(const BrowseLibraryChanged()),
    passwordPrompt: (request) =>
        _showOwnedDialog<String>((_) => PdfPasswordDialog(request: request)),
    showLockedBook: () async {
      await _showOwnedDialog<void>(
        (context) => ProtectedBookDialog(
          title: Text(_localizations.bookLockedTitle),
          description: Text(_localizations.bookDrmProtected),
          actions: [
            MergeSemantics(
              child: ShadButton.outline(
                onPressed: () => Navigator.pop(context),
                child: Text(_localizations.locationClose),
              ),
            ),
          ],
        ),
      );
    },
    pickEdition: (edition, format, {series}) => _showOwnedDialog<EditionChoice>(
      (context) => LibraryQuickPicker(
        edition: edition,
        format: format,
        inSeries: controller.model.activeSeries != null,
        series: series,
        inCollection: controller.bookMenuPlace != null,
      ),
    ),
    pickSeries: (request) => _showOwnedDialog<SeriesPick>(
      (context) => _SeriesPicker(request: request),
    ),
    seriesEditor: (request) => _showOwnedDialog<SeriesEditOutcome>(
      (context) => _SeriesEditDialog(request: request),
    ),
    genreEditor: (request) => _showOwnedDialog<Map<String, List<String>?>>(
      (context) => _GenreEditDialog(request: request),
    ),
    nameSeries: (current) => _showOwnedDialog<String>(
      (context) => _SeriesNameDialog(current: current),
    ),
    nameSplit: ({required current, required chosen, required rest}) =>
        _showOwnedDialog<SeriesSplitNames>(
          (context) =>
              _SeriesSplitDialog(current: current, chosen: chosen, rest: rest),
        ),
    nameCollection: (current, {required creating, refusal}) =>
        _showOwnedDialog<String>(
          (context) => _CollectionNameDialog(
            current: current,
            creating: creating,
            refusal: refusal,
          ),
        ),
    pickCollection: (collections, {required containing, required books}) =>
        _showOwnedDialog<CollectionPick>(
          (context) => _CollectionPicker(
            collections: collections,
            containing: containing,
            books: books,
          ),
        ),
    confirmCollectionDeletion: (name) async =>
        await _showOwnedDialog<bool>(
          (context) => _CollectionDeleteDialog(name: name),
        ) ??
        false,
    groupEdition: (edition, choices) => _showOwnedDialog<String>(
      (context) => _GroupEditionDialog(edition: edition, choices: choices),
    ),
    drainReaderSaves: _drainReaderSaves,
    manageConnections: _manageLocations,
    retryProviderCleanup: _androidImport.retryCleanup,
    cancelImportAdapter: _cancelImportAdapter,
    localizations: () => _localizations,
    openedDocuments: switch (defaultTargetPlatform) {
      TargetPlatform.iOS ||
      TargetPlatform.android ||
      TargetPlatform.macOS => _openedDocuments,
      _ => null,
    },
    noticeReporter: widget.noticeReporter ?? ignoreNotice,
    evictCover: (bytes) {
      final provider = MemoryImage(bytes);
      imageCache.evict(provider, includeLive: true);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => imageCache.evict(provider, includeLive: true),
      );
    },
  )..addListener(_changed);

  void _changed() {
    setState(() {});
    // A scan the library finished updates the sources Settings shows.
    _settingsFolders?.dispatch(const FoldersStatusChanged());
    final books = controller.model.books;
    if (!identical(books, _listedBooks)) {
      _listedBooks = books;
      _shell.dispatch(ShellLibraryBooksChanged(books));
      if (_browseShowing) _browse.dispatch(const BrowseLibraryChanged());
    }
    // Search shows adult free books only as Settings allows. Both start
    // hidden, so Search is not built just to be told so.
    final adult = controller.model.settings?.showAdultBooks ?? false;
    if (adult != _browseAdult) {
      _browseAdult = adult;
      _browse.dispatch(BrowseAdultChanged(adult));
    }
    _scheduleRestoredOpen();
    _schedulePendingLibraryAction();
  }

  void _shellChanged() {
    setState(() {});
    _session.value = _encodeSession(_shell.model);
    final model = _shell.model;
    // The person went to a book before a restoration could: theirs stands.
    if (model.openBooks.isNotEmpty) _pendingRestoredSession = null;
    if (model.reading) _pendingResume = null;
    final notesShowing = model.place == ShellPlace.notes && !model.reading;
    if (notesShowing && !_notesShowing) {
      _notes.dispatch(const ShellNotesRequested());
    }
    _notesShowing = notesShowing;
    final browseShowing = model.place == ShellPlace.search && !model.reading;
    if (browseShowing && !_browseShowing) {
      _browse.dispatch(const BrowseOpened());
      if (MediaQuery.sizeOf(context).width >= ShellLayout.tabletMinWidth) {
        _browseSearchFocus.requestFocus();
      }
    }
    _browseShowing = browseShowing;
    final settingsShowing =
        model.place == ShellPlace.settings && !model.reading;
    if (settingsShowing != _settingsShowing) {
      _settingsShowing = settingsShowing;
      if (settingsShowing) {
        _openSettingsFolders();
        if (_sessionBridge case final DownloadStorageHost host) {
          _settingsStorage = StorageController(host)
            ..dispatch(const StorageRefreshed());
        }
      } else {
        _settingsStorage?.dispose();
        _settingsStorage = null;
        unawaited(_closeSettingsFolders());
      }
    }
  }

  /// Starts Settings' connections, then [then] once they have loaded.
  void _openSettingsFolders([FoldersMessage? then]) {
    if (_settingsFolders != null) return;
    final folders = _createFolders();
    if (folders == null) return;
    var grants = folders.model.grants;
    // Disconnecting a source discards its downloads, so Storage reads the
    // space used again whenever the sources change.
    folders.addListener(() {
      if (identical(folders.model.grants, grants)) return;
      grants = folders.model.grants;
      _settingsStorage?.dispatch(const StorageRefreshed());
    });
    _settingsFolders = folders..dispatch(FoldersStarted(then: then));
  }

  Future<void> _closeSettingsFolders() async {
    final folders = _settingsFolders;
    if (folders == null) return;
    _settingsFolders = null;
    folders.dispose();
    // The shelf follows saved changes at once; a sign-in abandoned in the
    // browser is released whenever it returns.
    await folders.settled();
    if (folders.changed && mounted) {
      controller.dispatch(const LibraryRefreshed());
    }
    await folders.drain();
  }

  void _notesChanged() => setState(() {});

  /// Captures the current reader's page for the shell controller, which owns
  /// its admission, invalidation and disposal.
  Future<ui.Image?> _capturePageMiniature(int id) async {
    final source = switch (_reader) {
      (final reader, _, final requests) when reader == id => requests,
      _ => null,
    };
    var capture = source?.pageMiniature;
    if (capture == null) return null;
    if (capture() case final image?) return image;

    for (var attempt = 0; attempt < 16; attempt += 1) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      final current = switch (_reader) {
        (final reader, _, final requests) when reader == id => requests,
        _ => null,
      };
      if (!identical(current, source)) return null;
      capture = source?.pageMiniature;
      if (capture == null) return null;
      final image = capture();
      if (image != null) return image;
    }
    return null;
  }

  /// Opens [book] at [note]'s place; a book note opens where it was left.
  void _openNote(FlutterBookNotes book, FlutterNoteEntry note) {
    final unit = note.unit;
    _openBookAt(
      book.book,
      unit == null
          ? null
          : ReaderPlace(
              unit,
              offset: note.offset,
              annotationId: note.id,
              note: note.kind != FlutterNoteEntryKind.highlight,
            ),
    );
  }

  /// Focuses unified Search outside reading; the reader keeps its scoped
  /// search palette and opens a chosen hit at its passage or note.
  Future<void> _openSearch({String? query}) async {
    if (!mounted || _searchRoute != null) return;
    final shell = _shell.model;
    if (!shell.reading) {
      if (query != null) {
        final c = _browse.model.criteria;
        _browse.dispatch(
          BrowseChanged((
            query: query,
            filter: c.filter,
            category: c.category,
            language: c.language,
            source: c.source,
            author: c.author,
            genres: c.genres,
          )),
        );
      }
      _browse.dispatch(const BrowseBackRequested());
      _shell.dispatch(const ShellPlaceSelected(ShellPlace.search));
      _browseSearchFocus.requestFocus();
      return;
    }
    _search.dispatch(
      ShellSearchOpened(
        book: shell.reading ? shell.currentBook?.book : null,
        query:
            query ??
            (_search.model.query.isEmpty ? _browse.model.criteria.query : null),
      ),
    );
    final navigator = Navigator.of(context);
    final route = RawDialogRoute<ShellSearchChoice>(
      barrierDismissible: true,
      barrierLabel: AppLocalizations.of(context).shellSearchClose,
      barrierColor: ShellPalette.of(context).dark
          ? ShosaiTokens.colorDarkScrim
          : ShosaiTokens.colorLightScrim,
      pageBuilder: (context, _, _) => LayoutBuilder(
        builder: (context, constraints) => ListenableBuilder(
          listenable: _search,
          builder: (context, _) => ShellSearchPalette(
            layout: ShellLayout.forWidth(constraints.maxWidth),
            model: _search.model,
            onQuery: (query) =>
                _search.dispatch(ShellSearchQueryChanged(query)),
            onScope: (scope) =>
                _search.dispatch(ShellSearchScopeChanged(scope)),
            onFilter: (filter) =>
                _search.dispatch(ShellSearchFilterChanged(filter)),
            onChosen: (choice) => Navigator.of(context).pop(choice),
            onClose: () => Navigator.of(context).pop(),
          ),
        ),
      ),
    );
    _searchRoute = route;
    _dialogRoutes.add(route);
    final ShellSearchChoice? choice;
    try {
      choice = await navigator.push(route);
    } finally {
      _dialogRoutes.remove(route);
      _searchRoute = null;
    }
    if (!mounted || choice == null) return;
    final (book, place) = choice;
    _openBookAt(
      book,
      place == null
          ? null
          : ReaderPlace(
              place.unit,
              offset: place.offset,
              length: place.length,
              annotationId: place.annotationId,
              note: place.note,
            ),
    );
  }

  /// Ctrl+K or ⌘K, or `/` outside a text field, opens the search palette from
  /// any screen.
  KeyEventResult _searchShortcut(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || _sourceSheetOpen()) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final command = keyboard.isControlPressed || keyboard.isMetaPressed;
    final key = event.logicalKey;
    // Ctrl+R or Command+R rescans the library's sources on the shelf, where
    // a pointer has no pull-to-refresh.
    if (command &&
        !keyboard.isAltPressed &&
        key == LogicalKeyboardKey.keyR &&
        !_shell.model.reading) {
      controller.dispatch(const LibraryRefreshed());
      return KeyEventResult.handled;
    }
    final open =
        (command && !keyboard.isAltPressed && key == LogicalKeyboardKey.keyK) ||
        (!command &&
            !keyboard.isAltPressed &&
            key == LogicalKeyboardKey.slash &&
            !_typing());
    if (!open) return KeyEventResult.ignored;
    unawaited(_openSearch());
    return KeyEventResult.handled;
  }

  /// Whether a source's details cover the screen as a sheet: it is modal, so
  /// the shell's shortcuts wait until it closes.
  bool _sourceSheetOpen() =>
      _settingsFolders?.model.selected != null &&
      _shell.model.place == ShellPlace.settings &&
      !_shell.model.reading &&
      ShellLayout.forWidth(MediaQuery.sizeOf(context).width) !=
          ShellLayout.desktop;

  /// Whether the focused widget takes text, where `/` is typed.
  bool _typing() {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    return focused.widget is EditableText ||
        focused.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// [child] with the search shortcuts.
  Widget _searchShortcuts(Widget child) => Focus(
    // Focused while nothing inside is, so the keys still reach it.
    autofocus: true,
    skipTraversal: true,
    onKeyEvent: _searchShortcut,
    child: child,
  );

  /// Reads [book] at [place], or where it was left when [place] is null: the
  /// reader showing it goes there, and another opens there.
  void _openBookAt(FlutterLibraryBook book, ReaderPlace? place) {
    // The book's tab may hold another document its reader opened in the
    // book's place; the place is this book's, so the tab is bound back to it
    // and its reader built again.
    final entry = _shell.model.openBooks
        .where((open) => open.id == book.bookId)
        .firstOrNull;
    final rebound =
        entry != null &&
        (entry.path != book.pathKey || entry.bookId != book.bookId);
    if (rebound) {
      if (_reader?.$1 == book.bookId) _reader = null;
      _shell.dispatch(
        ShellLocatorChanged(
          book.bookId,
          path: book.pathKey,
          bookId: book.bookId,
        ),
      );
    }
    final shell = _shell.model;
    if (shell.reading) {
      if (_reader case (final id, _, final requests)
          when id == book.bookId && shell.currentBookId == id) {
        if (place != null) requests.go(place);
        return;
      }
      _openAt = place == null
          ? null
          : (book.bookId, _wayBackTo(shell.currentBook, book, place));
      // The library's open effect is still waiting on the reader, so the
      // shell opens or focuses the book itself.
      _shell.dispatch(ShellBookOpened(book));
      return;
    }
    // Book and destination are one intent, including while close saves defer
    // it. A later ordinary Read supersedes both, not just the book.
    controller.dispatch(LibraryBookOpened(book, place: place));
  }

  /// [place] in [to], opened from [from], the book being read, with the way
  /// Back leads from it: to [from] where it is read, then through the return
  /// points [from] had, or, when [place] is itself a Back, the ones it
  /// carries. Each point names the book it is in, except [to]'s own.
  ReaderPlace _wayBackTo(
    OpenBook? from,
    FlutterLibraryBook to,
    ReaderPlace place,
  ) {
    // A tab can temporarily show a document opened by path. Its reader's
    // return points belong to that document, not to the library book that
    // owns the tab, so do not mislabel them as places in the book.
    final fromOwnBook =
        from != null &&
        from.path == from.book.pathKey &&
        from.bookId == from.book.bookId;
    final points =
        place.returnPoints ??
        switch (_reader) {
          (final id, _, final requests) when fromOwnBook && id == from.id =>
            requests.wayBack?.call(),
          _ => null,
        };
    if (points == null || from == null) return place;
    return ReaderPlace(
      place.unit,
      offset: place.offset,
      length: place.length,
      annotationId: place.annotationId,
      note: place.note,
      returnPoints: [
        for (final point in points)
          (
            unit: point.unit,
            offset: point.offset,
            book: switch (point.book) {
              null => from.book,
              final book when book.bookId == to.bookId => null,
              final book => book,
            },
          ),
      ],
    );
  }

  void _scheduleRestoredOpen() {
    if ((_pendingRestoredSession != null || _pendingResume != null) &&
        controller.model.loaded &&
        !controller.model.busy &&
        !_restoredOpenScheduled) {
      _restoredOpenScheduled = true;
      scheduleMicrotask(() {
        _restoredOpenScheduled = false;
        if (!mounted || !controller.model.loaded || controller.model.busy) {
          return;
        }
        final restored = _pendingRestoredSession;
        _pendingRestoredSession = null;
        if (restored != null) {
          final before = _shell.model;
          _shell.dispatch(ShellRestored(restored.model));
          // A shell that already had books refused the session, and its
          // reader with it.
          if (restored.reading && !identical(_shell.model, before)) {
            _pendingResume = restored.model.currentBookId;
          }
        }
        final resume = _pendingResume;
        _pendingResume = null;
        final open = _shell.model.currentBook;
        if (resume != null && !_shell.model.reading && open?.id == resume) {
          controller.dispatch(LibraryBookOpened(open!.book));
        }
      });
    }
  }

  void _schedulePendingLibraryAction() {
    final action = _pendingLibraryAction;
    if (action == null ||
        _shell.model.reading ||
        !controller.model.loaded ||
        controller.model.busy) {
      return;
    }
    _pendingLibraryAction = null;
    scheduleMicrotask(() {
      if (mounted) controller.dispatch(action);
    });
  }

  @override
  String get restorationId => 'product-shell';

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) {
    registerForRestoration(_session, 'open-books');
    if (_session.value case final encoded?) {
      _platformRestored = true;
      _pendingRestoredSession = _decodeSession(encoded);
      _scheduleRestoredOpen();
    }
  }

  /// Returning to the app rescans the library's sources.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onResume: () => controller.dispatch(const LibraryResumed()),
  );

  @override
  void initState() {
    super.initState();
    controller.dispatch(const LibraryStarted());
    _lifecycle;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _localizations = AppLocalizations.of(context);
    // The first restoration has run by now, so the saved open books know
    // whether a newer session came back.
    if (!_started) {
      _started = true;
      _shell.dispatch(ShellStarted(restoring: _platformRestored));
    }
    _navigator = Navigator.maybeOf(context);
  }

  @override
  void dispose() {
    final navigator = _navigator;
    if (navigator != null) {
      for (final route in _dialogRoutes.toList()) {
        navigator.removeRoute(route);
      }
    }
    _lifecycle.dispose();
    final folders = _settingsFolders;
    _settingsFolders = null;
    folders?.dispose();
    _settingsStorage?.dispose();
    controller.removeListener(_changed);
    controller.dispose();
    _shell.removeListener(_shellChanged);
    _shell.dispose();
    final sessionBridge = _sessionBridge;
    unawaited(_shell.openBooksSaved.whenComplete(sessionBridge.dispose));
    _notes.removeListener(_notesChanged);
    _notes.dispose();
    _search.dispose();
    _browse.dispose();
    _browseSearchFocus.dispose();
    _browseFilterFocus.dispose();
    _session.dispose();
    super.dispose();
  }

  /// The library's open adapter: the shell opens or focuses [book] and the
  /// effect lasts until the reader has gone, so the library refreshes after it
  /// as it did when each book was a route of its own.
  Future<void> _openBook(FlutterLibraryBook book) async {
    final place = controller.model.readerPlace;
    _openAt = place == null ? null : (book.bookId, place);
    _shell.dispatch(ShellBookOpened(book));
    await _shell.readerDismissed;
  }

  Future<void> _drainReaderSaves(int bookId) async {
    // Dismissal must report before any save waits, including books switched
    // through the shell, so the visible shelf can retain the next Read.
    final shown = {bookId, ..._shownBooks};
    _shownBooks.clear();
    Object? failure;
    for (final id in shown) {
      try {
        await ReaderController.drainBookWrites(id);
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
    // Read every open book's current record, not just the filtered/paged
    // collection reloaded next.
    // Finish saving the tab list first so a just-opened tab is included too.
    await _shell.openBooksSaved;
    if (!mounted) return;
    final saved = await _sessionRecords.loadOpenBooks();
    if (!mounted || saved == null) return;
    _shell.dispatch(
      ShellLibraryBooksChanged([for (final open in saved.books) open.book]),
    );
  }

  /// Presents the reader inside the shell: the rail beside it on desktop and
  /// tablet, the reader alone on a phone. Completes when the route has gone.
  Future<void> _presentReader() async {
    if (!mounted) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => _searchShortcuts(
        ListenableBuilder(
          listenable: Listenable.merge([_shell, controller]),
          builder: (context, _) => _readerFrame(),
        ),
      ),
    );
    _readerRoute = route;
    try {
      unawaited(Navigator.of(context).push<void>(route));
      await route.completed;
    } finally {
      if (identical(_readerRoute, route)) _readerRoute = null;
      _reader = null;
      _openAt = null;
    }
  }

  void _dismissReader() {
    final route = _readerRoute;
    final navigator = route?.navigator;
    if (route == null || navigator == null) return;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  Widget _readerFrame() {
    final current = _shell.model.currentBook;
    return LayoutBuilder(
      builder: (context, constraints) => ShellFrame(
        layout: ShellLayout.forWidth(constraints.maxWidth),
        // The leaving route keeps its rail while it animates away.
        model: _shell.model.copyWith(reading: true),
        covers: controller.model.covers,
        pages: _shell.pages,
        actions: _shellActions,
        child: current == null
            ? const SizedBox.expand()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?_settingsFailure(),
                  Expanded(child: _readerFor(current)),
                ],
              ),
      ),
    );
  }

  /// The failed settings write, reported over the reader: the library's own
  /// alert is under the reader's route, and a Display change made in the
  /// reader is lost on the next launch unless it is saved. It stays until a retry
  /// saves the settings or it is dismissed.
  Widget? _settingsFailure() {
    final model = controller.model;
    final error = model.error;
    if (model.failure != LibraryFailure.settings || error == null) return null;
    return PersistentNoticeSurface(
      key: const ValueKey('reader-settings-failure'),
      notice: Notice(
        id: 0,
        kind: NoticeKind.failure,
        lifetime: NoticeLifetime.persistent,
        text: const LibrarySettingsSaveFailedNotice(),
        details: RawNoticeText(error),
        actions: const [
          NoticeAction(id: 'retry', label: NoticeRetryText(), primary: true),
        ],
        dedupeKey: NoticePolicy.librarySettingsKey,
      ),
      onDismiss: () =>
          controller.dispatch(const LibrarySettingsFailureDismissed()),
      onAction: (_) => controller.dispatch(const LibrarySettingsSaveRetried()),
    );
  }

  Widget _readerFor(OpenBook open) {
    if (_reader case (final id, final reader, _) when id == open.id) {
      return reader;
    }
    _shownBooks.add(open.id);
    // A note in the reader's All books opens its own book here.
    final requests = ReaderPlaceRequests(
      openSearch: ({query}) => unawaited(_openSearch(query: query)),
      openBook: (book, place) {
        // The reader can report twice before Flutter replaces it, or report
        // after it has become stale. Only the reader still current may move
        // the shell; otherwise a later callback can overwrite the way Back.
        if (mounted &&
            _shell.model.currentBookId == open.id &&
            _reader?.$1 == open.id) {
          _openBookAt(book, place);
        }
      },
    );
    if (_openAt case (final id, final place) when id == open.id) {
      requests.go(place);
      _openAt = null;
    }
    // A global key moves the reader when the layout changes (the rail beside
    // it on a tablet, alone on a phone) instead of remounting it: the reader
    // owns its bridge, and a remount would dispose it.
    final reader = KeyedSubtree(
      key: GlobalKey(debugLabel: 'reader ${open.id}'),
      child: widget.readerBuilder(
        widget.bridgeFactory(),
        open.book,
        controller.model.settings,
        open.path,
        open.bookId,
        (path, bookId) {
          if (mounted) {
            _shell.dispatch(
              ShellLocatorChanged(open.id, path: path, bookId: bookId),
            );
          }
        },
        // The reader route is pushed outside the shell's notice host, so the
        // composition root's reporter is handed to it (package 4C).
        widget.noticeReporter ?? ignoreNotice,
        // The phone toolbar's open-book count; it opens the tab switcher.
        ListenableBuilder(
          listenable: _shell,
          builder: (context, _) => ShellOpenBooksButton(
            count: _shell.model.openBooks.length,
            onPressed: () => _shell.dispatch(const ShellSwitcherOpened()),
          ),
        ),
        // The Display settings are saved with the library's settings, so the
        // next book opens with them too.
        (change) {
          if (mounted) {
            controller.dispatch(
              LibraryDisplayChanged(
                theme: change.theme,
                fontSize: change.fontSize,
                lineSpacing: change.lineSpacing,
                twoPages: change.twoPages,
                pageTurn: change.pageTurn,
                progress: change.progress,
                zonesHintDismissed: change.zonesHintDismissed,
              ),
            );
          }
        },
        requests,
      ),
    );
    _reader = (open.id, reader, requests);
    return reader;
  }

  ShellActions get _shellActions => ShellActions(
    selectPlace: (place) => place == ShellPlace.search
        ? unawaited(_openSearch())
        : _shell.dispatch(ShellPlaceSelected(place)),
    openBook: (open) => _shell.model.reading
        ? _shell.dispatch(ShellBookActivated(open.id))
        : controller.dispatch(LibraryBookOpened(open.book)),
    closeBook: (open) => _shell.dispatch(ShellBookClosed(open.id)),
    addBooks: _shell.model.reading
        ? () {
            _pendingLibraryAction = const LibraryImportRequested();
            _shell.dispatch(const ShellPlaceSelected(ShellPlace.library));
          }
        : controller.model.busy
        ? null
        : () => controller.dispatch(const LibraryImportRequested()),
    loadCover: controller.requestCover,
    settings: () =>
        _shell.dispatch(const ShellPlaceSelected(ShellPlace.settings)),
    closeSwitcher: () => _shell.dispatch(const ShellSwitcherClosed()),
  );

  /// Add books: files are copied in on every platform. Phones and tablets
  /// also offer the storage accounts, and desktop a folder that is connected
  /// in place unless its books are copied in instead (RFD 12 outcome 6).
  Future<LibraryImportSelection?> _pickImport() async {
    final mobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    final connections = _sessionBridge is LibraryFoldersHost;
    if (mobile && !connections) return _pickMobileFiles();
    setState(() => _choosingImport = true);
    final _AddBooksChoice? choice;
    try {
      choice = await _showOwnedDialog<_AddBooksChoice>(
        (context) => _AddBooksChooser(mobile: mobile, connections: connections),
      );
    } finally {
      if (mounted) setState(() => _choosingImport = false);
    }
    if (choice == null || !mounted) return null;
    switch (choice) {
      case _AddBooksChoice.files:
        if (mobile) return _pickMobileFiles();
      case _AddBooksChoice.dropbox:
        return const LibraryImportSelection.connect(
          LibraryConnectionKind.dropbox,
        );
      case _AddBooksChoice.googleDrive:
        return const LibraryImportSelection.connect(
          LibraryConnectionKind.googleDrive,
        );
      case _AddBooksChoice.folder:
        return const LibraryImportSelection.connect(
          LibraryConnectionKind.folder,
        );
      case _AddBooksChoice.folderCopy:
        break;
    }
    final directory = choice == _AddBooksChoice.folderCopy;
    final l10n = AppLocalizations.of(context);
    final paths = directory
        ? [await getDirectoryPath(confirmButtonText: l10n.importReviewBooks)]
              .whereType<String>()
              .toList()
        : (await openFiles(
            acceptedTypeGroups: [
              XTypeGroup(
                label: l10n.importBooksType,
                extensions: BookFormat.supportedExtensions,
              ),
            ],
            confirmButtonText: l10n.importReviewBooks,
          )).map((file) => file.path).toList();
    if (paths.isEmpty || !mounted) return null;
    // A folder is only copied when the copy was asked for; connecting it in
    // place is the other choice.
    return _reviewImport(paths, directory: directory, managedOnly: directory);
  }

  Future<LibraryImportSelection?> _pickMobileFiles() =>
      defaultTargetPlatform == TargetPlatform.android
      ? _pickAndroidImport()
      : _pickIosImport();

  /// Own the iOS picker's disposable inputs before waiting for Review.
  /// Admission still happens only after confirmation.
  Future<LibraryImportSelection?> _pickIosImport() async {
    final revision = _providerRevision;
    final l10n = AppLocalizations.of(context);
    final paths = (await openFiles(
      acceptedTypeGroups: [
        XTypeGroup(
          label: l10n.importBooksType,
          extensions: BookFormat.supportedExtensions,
          // iOS filters by UTI rather than extension.
          uniformTypeIdentifiers: BookFormat.iosTypeIdentifiers,
        ),
      ],
      confirmButtonText: l10n.importReviewBooks,
    )).map((file) => file.path).toList(growable: false);
    if (paths.isEmpty) return null;
    if (!mounted || revision != _providerRevision) {
      await _openedDocuments.discard(paths);
      return null;
    }
    final List<String> staged;
    try {
      staged = await _openedDocuments.stagePickerCopies(paths);
    } catch (_) {
      if (!mounted || revision != _providerRevision) return null;
      rethrow;
    } finally {
      await _openedDocuments.discard(paths);
    }
    var handedOff = false;
    try {
      // Keep the original selection labels; staging paths are an ownership
      // detail, not a new source or a library entry.
      final reviewed = mounted && revision == _providerRevision
          ? await _reviewImport(paths, directory: false, managedOnly: true)
          : null;
      if (reviewed == null || revision != _providerRevision) return null;
      final selection = LibraryImportSelection(
        paths: staged,
        managed: true,
        handed: true,
        cleanup: () => _openedDocuments.discard(staged),
      );
      handedOff = true;
      return selection;
    } finally {
      if (!handedOff) await _openedDocuments.discard(staged);
    }
  }

  Future<LibraryImportSelection?> _pickAndroidImport() async {
    final revision = _providerRevision;
    final selected = await _androidImport.selectFiles();
    if (revision != _providerRevision) {
      if (selected case DocumentSelection(:final documents)) {
        await Future.wait(
          documents.map(
            (document) => _androidImport.discardSelection(document.token),
          ),
        );
      }
      return null;
    }
    if (selected case DocumentSelectionFailure(:final error)) {
      if (!mounted) return null;
      throw SafeUserError(
        documentImportErrorText(error, AppLocalizations.of(context)),
      );
    }
    if (selected is! DocumentSelection || selected.documents.isEmpty) {
      return null;
    }
    final documents = selected.documents;
    final reviewed = await _reviewImport(
      documents.map((document) => document.name).toList(growable: false),
      directory: false,
      managedOnly: true,
    );
    if (reviewed == null || revision != _providerRevision) {
      await Future.wait(
        documents.map(
          (document) => _androidImport.discardSelection(document.token),
        ),
      );
      return null;
    }
    return LibraryImportSelection(
      paths: documents.map((item) => item.name).toList(growable: false),
      managed: true,
      runner: (records, cancellation) =>
          _importAndroidDocuments(documents, records, cancellation, revision),
      cleanup: () => _discardProviderDocuments(documents),
    );
  }

  Future<FlutterImportReport> _importAndroidDocuments(
    List<SelectedProviderDocument> documents,
    ShosaiRecords records,
    BigInt cancellation,
    int revision,
  ) async {
    final items = <FlutterImportItem>[];
    var imported = 0;
    var failed = 0;
    var cancelled = false;
    for (var index = 0; index < documents.length; index += 1) {
      final document = documents[index];
      if (revision != _providerRevision) {
        cancelled = true;
        break;
      }
      final operation = '${revision}_${index}_${document.token}';
      _providerOperations.add(operation);
      DocumentAcquisitionResult acquisition;
      try {
        acquisition = await _androidImport.acquire(
          document: document,
          operationId: operation,
        );
      } finally {
        _providerOperations.remove(operation);
      }
      switch (acquisition) {
        case DocumentAcquisitionFailure(:final error):
          if (error == DocumentImportError.cancelled) {
            cancelled = true;
          } else {
            failed += 1;
            items.add(
              FlutterImportItem(
                pathKey: document.name,
                error: documentImportErrorToken(error),
              ),
            );
          }
        case AcquiredProviderDocument():
          try {
            final beginUseError = await _androidImport.beginUse(
              acquisition.releaseToken,
            );
            if (beginUseError != null) {
              failed += 1;
              items.add(
                FlutterImportItem(
                  pathKey: document.name,
                  error: documentImportErrorToken(beginUseError),
                ),
              );
            } else {
              try {
                // The staged copy has no extension; the provider's display
                // name is the book's own name.
                final importedReport = await records.saveHandedBooks(
                  pathKeys: [acquisition.path],
                  names: [document.name],
                  cancellationId: cancellation,
                );
                imported += importedReport.imported.toInt();
                failed += importedReport.failed.toInt();
                for (final item in importedReport.items) {
                  final reviewedItem = FlutterImportItem(
                    pathKey: document.name,
                    book: item.book,
                    error: item.error,
                    warning: item.warning,
                  );
                  items.add(reviewedItem);
                }
                if (importedReport.cancelled) cancelled = true;
              } on FlutterBridgeError catch (error) {
                if (error.kind == FlutterBridgeErrorKind.cancelled) {
                  cancelled = true;
                } else {
                  failed += 1;
                  items.add(
                    FlutterImportItem(
                      pathKey: document.name,
                      error: safeError(error),
                    ),
                  );
                }
              }
            }
          } finally {
            try {
              await _androidImport.release(acquisition.releaseToken);
            } catch (_) {
              // The adapter retains cleanup ownership and retries below.
            }
          }
      }
      if (cancelled) break;
    }
    await _discardProviderDocuments(documents);
    controller.dispatch(const LibraryCleanupRetryRequested());
    return FlutterImportReport(
      imported: BigInt.from(imported),
      failed: BigInt.from(failed),
      cancelled: cancelled,
      items: List.unmodifiable(items.take(256)),
    );
  }

  Future<void> _discardProviderDocuments(
    Iterable<SelectedProviderDocument> documents,
  ) async {
    for (final document in documents) {
      try {
        await _androidImport.discardSelection(document.token);
      } catch (_) {
        // Selection tokens are also dropped when the Android host is destroyed.
      }
    }
  }

  void _cancelImportAdapter() {
    _providerRevision += 1;
    _openedDocuments.cancelPickerStaging();
    for (final operation in _providerOperations) {
      unawaited(_androidImport.cancel(operation));
    }
  }

  Future<LibraryImportSelection?> _reviewImport(
    List<String> paths, {
    required bool directory,
    bool managedOnly = false,
  }) async {
    var managed = true;
    final l10n = AppLocalizations.of(context);
    return _showOwnedDialog<LibraryImportSelection>(
      (context) => StatefulBuilder(
        builder: (context, setState) => ShadDialog(
          title: Text(
            directory ? l10n.importReviewFolder : l10n.importReviewBooks,
          ),
          actions: [
            ShadButton.outline(
              height: shosaiShadButtonHeight(context),
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancelImportAction),
            ),
            ShadButton(
              height: shosaiShadButtonHeight(context),
              onPressed: () => Navigator.pop(
                context,
                LibraryImportSelection(
                  paths: List.unmodifiable(paths),
                  managed: managed,
                  directory: directory,
                ),
              ),
              child: Text(l10n.importAction),
            ),
          ],
          child: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: paths.length,
                    itemBuilder: (_, index) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          Icon(
                            directory
                                ? LucideIcons.folder
                                : LucideIcons.fileText,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              paths[index],
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _SettingSwitch(
                  title: managedOnly && !directory
                      ? l10n.importHandedCopy
                      : l10n.importManagedCopy,
                  subtitle: managedOnly
                      ? directory
                            ? l10n.importPickedCopyHint
                            : l10n.importHandedCopyHint
                      : managed
                      ? l10n.importPrivateCopyHint
                      : l10n.importLinkedCopyHint,
                  value: managed,
                  onChanged: managedOnly
                      ? null
                      : (value) => setState(() => managed = value),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the connections in Settings: [start] begins
  /// adding that connection; without one, the first connection that must be
  /// reconnected opens.
  void _manageLocations([LibraryConnectionKind? start]) {
    if (!mounted || _sessionBridge is! LibraryFoldersHost) return;
    final then = switch (start) {
      LibraryConnectionKind.folder => const FoldersAddRequested(),
      LibraryConnectionKind.dropbox => const FoldersAddDropboxRequested(),
      LibraryConnectionKind.googleDrive =>
        const FoldersAddGoogleDriveRequested(),
      null => const FoldersAttentionRequested(),
    };
    final folders = _settingsFolders;
    if (folders == null) {
      _openSettingsFolders(then);
    } else {
      // Settings may be busy with a connection; the request waits for it.
      folders.dispatch(FoldersQueued(then));
    }
    _shell.dispatch(const ShellPlaceSelected(ShellPlace.settings));
  }

  /// The connections controller with this session's setup and confirmation
  /// adapters; null where the build connects no sources.
  FoldersController? _createFolders() {
    final host = _sessionBridge;
    if (host is! LibraryFoldersHost) return null;
    return FoldersController(
      folders: (host as LibraryFoldersHost).folders,
      supportsFolders: (host as LibraryFoldersHost).folders.folderSources,
      setup: (id) => (host as LibraryFoldersHost).folders.setup('folder', id),
      setupDropbox: (id, {appKey}) async {
        // A source reconnects to the Dropbox app it was connected with.
        final clientId = appKey ?? DropboxConnectionProvider.defaultClientId;
        if (clientId.isEmpty) {
          await _showOwnedDialog<void>(
            (context) => ShadDialog.alert(
              title: Text(AppLocalizations.of(context).dropboxConnect),
              description: Text(
                AppLocalizations.of(context).dropboxRegistrationRequired,
              ),
              actions: [
                ShadButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(AppLocalizations.of(context).locationClose),
                ),
              ],
            ),
          );
          return null;
        }
        return DropboxConnectionProvider(
          credentials: const PlatformConnectionCredentialStore(),
          clientId: clientId,
          authorizeRedirect: DropboxAuthorization.supported
              ? const DropboxAuthorization().authorize
              : null,
          authorize: (authorization) async {
            if (!await launchUrl(
              authorization,
              mode: LaunchMode.externalApplication,
            )) {
              throw StateError('The system browser could not be opened.');
            }
            if (!mounted) return null;
            return _showOwnedDialog<String>((_) => const DropboxCodeDialog());
          },
        ).setup(id);
      },
      dropboxSignsIn: (appKey) => DropboxAuthorization.returnsTo(
        appKey,
        buildKey: DropboxConnectionProvider.defaultClientId,
      ),
      setupGoogleDrive: (id) =>
          (host as LibraryFoldersHost).folders.setup('google-drive', id),
      confirmRemoval: (grant) async =>
          await _showOwnedDialog<bool>((context) {
            final l10n = AppLocalizations.of(context);
            return ShadDialog.alert(
              title: Text(l10n.sourceDisconnectConfirm(grant.label)),
              description: Text(
                grant.provider == FolderConnectionProvider.providerId
                    ? l10n.sourceDisconnectFolderHint
                    : l10n.sourceDisconnectAccountHint(
                        sourceTypeName(l10n, grant.provider),
                      ),
              ),
              actions: [
                ShadButton.outline(
                  height: shosaiShadButtonHeight(context),
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(l10n.locationCancel),
                ),
                ShadButton.destructive(
                  key: const ValueKey('settings-disconnect-confirm'),
                  height: shosaiShadButtonHeight(context),
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(l10n.sourceDisconnectAction),
                ),
              ],
            );
          }) ??
          false,
    );
  }

  Future<T?> _showOwnedDialog<T>(WidgetBuilder builder) async {
    if (!mounted) return null;
    final navigator = Navigator.of(context);
    final route = ShadDialogRoute<T>(
      pageBuilder: builder,
      barrierDismissible: true,
    );
    _dialogRoutes.add(route);
    try {
      return await navigator.push<T>(route);
    } finally {
      _dialogRoutes.remove(route);
    }
  }

  Future<bool> _confirmAdult() async =>
      await _showOwnedDialog<bool>((context) {
        final l10n = AppLocalizations.of(context);
        return ShadDialog.alert(
          title: Text(l10n.adultConfirmTitle),
          description: Text(l10n.adultConfirmBody),
          actions: [
            ShadButton.outline(
              height: shosaiShadButtonHeight(context),
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.locationCancel),
            ),
            ShadButton(
              height: shosaiShadButtonHeight(context),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.adultConfirmAction),
            ),
          ],
        );
      }) ??
      false;

  Future<bool> _confirmRemoval(FlutterLibraryBook book) async {
    if (!book.managed) return true;
    return await _showOwnedDialog<bool>(
          (context) => ShadDialog.alert(
            title: Text(AppLocalizations.of(context).libraryDeleteManagedTitle),
            description: Text(
              AppLocalizations.of(context).libraryDeleteManagedBody(book.title),
            ),
            actions: [
              ShadButton.outline(
                height: shosaiShadButtonHeight(context),
                onPressed: () => Navigator.pop(context, false),
                child: Text(AppLocalizations.of(context).locationCancel),
              ),
              ShadButton.destructive(
                height: shosaiShadButtonHeight(context),
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  AppLocalizations.of(context).libraryDeleteManagedAction,
                ),
              ),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // The shell's window class and the library's header breakpoint are both
      // measured on the client width, so the probes sit outside the safe
      // area, which insets the content rather than the window.
      body: _searchShortcuts(
        LayoutBuilder(
          builder: (context, constraints) {
            final layout = ShellLayout.forWidth(constraints.maxWidth);
            final shell = _shell.model;
            final frame = ShellFrame(
              layout: layout,
              model: shell.copyWith(reading: false),
              covers: controller.model.covers,
              actions: _shellActions,
              child: shell.place == ShellPlace.library
                  ? SafeArea(
                      bottom: layout != ShellLayout.phone,
                      child: _libraryPlace(layout),
                    )
                  : shell.place == ShellPlace.notes
                  ? ListenableBuilder(
                      listenable: _notes,
                      builder: (context, _) => ShellNotesPage(
                        layout: layout,
                        model: _notes.model,
                        onOpen: _openNote,
                        onRetry: () =>
                            _notes.dispatch(const ShellNotesRequested()),
                        onMore: () =>
                            _notes.dispatch(const ShellNotesMoreRequested()),
                      ),
                    )
                  : shell.place == ShellPlace.search
                  ? ListenableBuilder(
                      listenable: _browse,
                      builder: (context, _) => ShellBrowsePage(
                        layout: layout,
                        model: _browse.model,
                        local: _browse.local.model,
                        dispatch: _browse.dispatch,
                        searchFocus: _browseSearchFocus,
                        filterFocus: _browseFilterFocus,
                        hostsFilterSheet: false,
                        onChosen: (choice) {
                          final (book, place) = choice;
                          _openBookAt(
                            book,
                            place == null
                                ? null
                                : ReaderPlace(
                                    place.unit,
                                    offset: place.offset,
                                    length: place.length,
                                    annotationId: place.annotationId,
                                    note: place.note,
                                  ),
                          );
                        },
                      ),
                    )
                  : shell.place == ShellPlace.settings
                  ? _SettingsPage(
                      layout: layout,
                      model: controller.model,
                      folders: _settingsFolders,
                      storage: _settingsStorage,
                      onExportData: controller.canExportData
                          ? () => controller.dispatch(
                              const LibraryDataExportRequested(),
                            )
                          : null,
                      onChanged: (value) =>
                          controller.dispatch(LibrarySettingsChanged(value)),
                      onShowAdult: (show) =>
                          controller.dispatch(LibraryShowAdultRequested(show)),
                      onRetry: () => controller.dispatch(
                        const LibrarySettingsSaveRetried(),
                      ),
                    )
                  : ShellPlacePage(layout: layout, place: shell.place),
            );
            // Phones and tablets raise a source's details over the whole
            // screen, bottom bar included.
            if (layout == ShellLayout.phone &&
                shell.place == ShellPlace.search) {
              // Search's filter sheet likewise covers the whole frame, which
              // it hides from focus and assistive technology while open.
              return ListenableBuilder(
                listenable: _browse,
                child: frame,
                builder: (context, frame) {
                  final open = _browse.model.filtersOpen;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeFocus(
                        excluding: open,
                        child: ExcludeSemantics(excluding: open, child: frame!),
                      ),
                      if (open)
                        ShellBrowseFilterSheet(
                          layout: layout,
                          model: _browse.model,
                          dispatch: _browse.dispatch,
                          opener: _browseFilterFocus,
                        ),
                    ],
                  );
                },
              );
            }
            final folders = _settingsFolders;
            if (folders == null ||
                layout == ShellLayout.desktop ||
                shell.place != ShellPlace.settings) {
              return frame;
            }
            return ListenableBuilder(
              listenable: folders,
              child: frame,
              builder: (context, frame) => Stack(
                fit: StackFit.expand,
                children: [
                  ExcludeFocus(
                    excluding: folders.model.selected != null,
                    child: frame!,
                  ),
                  if (folders.model.selected != null)
                    SourceSheet(folders: folders, layout: layout),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// The Library place: the header and format filters, then the
  /// collection; on a phone the open books lead as Reading now cards.
  Widget _libraryPlace(ShellLayout layout) {
    // Nothing is imported yet while the Add books chooser is open, so the
    // library behind it shows no import in flight: no cancel, no activity.
    final model = _choosingImport
        ? controller.model.copyWith(importing: false, busy: false)
        : controller.model;
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LibraryHeader(
            compact:
                constraints.maxWidth <
                ShosaiTokens.layoutLibraryCompactBreakpoint,
            model: model,
            // Only the phone has no sidebar or rail to carry Add books.
            addBooks: layout == ShellLayout.phone,
            openCount: _shell.model.openBooks.length,
            // The header's add-books action is the import's cancel action;
            // every other cancellable operation keeps the separate cancel
            // action (the retained Flutter capability Iced has no
            // counterpart for).
            canCancelOperation:
                !_choosingImport && controller.canCancel && !model.importing,
            onQueryChanged: (query) =>
                controller.dispatch(LibraryQueryChanged(query)),
            onImportRequested: () =>
                controller.dispatch(const LibraryImportRequested()),
            onImportCancelled: () =>
                controller.dispatch(const LibraryOperationCancelled()),
            onOperationCancelled: () =>
                controller.dispatch(const LibraryOperationCancelled()),
          ),
          // A series or collection page has its own way back instead, and
          // only the production core keeps collections.
          if (_sessionBridge is LibraryEditionsHost &&
              model.activeSeries == null &&
              model.activeCollection == null &&
              model.addingTo == null)
            _LibraryViewSwitch(
              model: model,
              layout: layout,
              onChanged: (view) =>
                  controller.dispatch(LibraryViewChanged(view)),
            ),
          // Collections have no format; a collection's books do.
          if (!model.showingCollections)
            LibraryFilterRow(
              model: model,
              onFormatChanged: (format) =>
                  controller.dispatch(LibraryFormatChanged(format)),
              onNewOnlyChanged: (newOnly) =>
                  controller.dispatch(LibraryNewOnlyChanged(newOnly)),
            ),
          if (layout == ShellLayout.phone && _shell.model.openBooks.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: ShellReadingNowCards(
                model: _shell.model,
                covers: model.covers,
                actions: _shellActions,
              ),
            ),
          Expanded(child: _libraryContent(model, layout)),
        ],
      ),
    );
  }

  /// Pull-to-refresh rescans the connected storage. The indicator follows the
  /// controller's own load: it settles once the library reports no load or
  /// scan in flight, and the widget never awaits the effect itself.
  Future<void> _pulledToRefresh() {
    final settled = Completer<void>();
    var started = false;
    void check() {
      final model = controller.model;
      final active = model.loading || model.discoveryProgress != null;
      started |= active;
      if ((started && !active) || !mounted) {
        controller.removeListener(check);
        if (!settled.isCompleted) settled.complete();
      }
    }

    controller.addListener(check);
    controller.dispatch(const LibraryRefreshed());
    check();
    // A refresh refused while busy never starts a load to wait for.
    Future<void>.delayed(const Duration(seconds: 1), () {
      if (!started) {
        controller.removeListener(check);
        if (!settled.isCompleted) settled.complete();
      }
    });
    return settled.future;
  }

  /// The collection column, with the retained debt surfaces above it.
  ///
  /// The failure alert itself belongs to the collection (the reference draws it
  /// inside the scroll column above the grid), and the two debt states are
  /// retained Flutter surfaces with no Iced counterpart, so they stay above the
  /// collection with their own recovery actions.
  Widget _libraryContent(LibraryModel model, ShellLayout layout) {
    final l10n = AppLocalizations.of(context);
    final allBooks = ShadButton.ghost(
      onPressed: model.busy
          ? null
          : () => controller.dispatch(const LibrarySeriesSelected(null)),
      // A series returns to the view it was opened over.
      child: Text(
        model.view == FlutterLibraryView.collections
            ? l10n.libraryCollections
            : l10n.filterAllBooks,
      ),
    );
    final seriesActions = <Widget>[
      if (model.activeSeries case final series?) ...[
        if (model.selection == null && _sessionBridge is LibraryEditionsHost)
          ShadButton.ghost(
            key: const ValueKey('library-series-select'),
            onPressed: model.busy
                ? null
                : () => controller.dispatch(const LibrarySelectionStarted()),
            child: Text(l10n.librarySelectAction),
          ),
        // Grouping made by Treat as one series is undone with it.
        if (series.accepted && !series.runsMerged)
          ShadButton.outline(
            height: shosaiShadButtonHeight(context),
            onPressed: model.busy
                ? null
                : () => controller.dispatch(LibrarySeriesUngrouped(series)),
            child: Text(l10n.librarySeriesUngroupAction),
          ),
        PopupMenuButton<LibraryMessage>(
          key: const ValueKey('library-series-actions'),
          tooltip: l10n.librarySeriesActions,
          enabled: !model.busy,
          icon: Icon(
            LucideIcons.ellipsis,
            size: 18,
            color: ShellPalette.of(context).inkMuted,
          ),
          onSelected: controller.dispatch,
          itemBuilder: (_) => [
            PopupMenuItem(
              key: const ValueKey('library-series-rename'),
              value: LibrarySeriesRenameRequested(series),
              child: Text(l10n.librarySeriesRename),
            ),
            if (series.named)
              PopupMenuItem(
                key: const ValueKey('library-series-clear-name'),
                value: LibrarySeriesNameCleared(series),
                child: Text(l10n.librarySeriesClearName),
              ),
            PopupMenuItem(
              key: const ValueKey('library-series-merge'),
              value: LibrarySeriesMergeRequested(series),
              child: Text(l10n.librarySeriesMerge),
            ),
            if (series.split)
              PopupMenuItem(
                key: const ValueKey('library-series-split-undo'),
                value: LibrarySeriesSplitCleared(series),
                child: Text(l10n.librarySeriesSplitUndo),
              ),
            if (series.runsMerged)
              PopupMenuItem(
                key: const ValueKey('library-series-source'),
                value: LibrarySeriesSourceRestored(series),
                child: Text(l10n.librarySeriesUseSourceMetadata),
              ),
          ],
        ),
      ],
    ];
    final collectionsBack = ShadButton.ghost(
      key: const ValueKey('library-collections-back'),
      onPressed: model.busy
          ? null
          : () => controller.dispatch(const LibraryCollectionSelected(null)),
      child: Text(l10n.libraryCollections),
    );
    final collectionActions = <Widget>[
      if (model.activeCollection case final collection?) ...[
        // Every book shows in select mode, and the chosen ones join it. A
        // phone's one-row header has room for its icon only.
        if (model.selection == null)
          if (layout == ShellLayout.phone)
            Tooltip(
              message: l10n.libraryCollectionAddFromLibrary,
              child: ShadIconButton.ghost(
                key: const ValueKey('library-collection-add-from-library'),
                icon: Icon(
                  LucideIcons.plus,
                  size: 18,
                  semanticLabel: l10n.libraryCollectionAddFromLibrary,
                ),
                onPressed: model.busy
                    ? null
                    : () => controller.dispatch(
                        const LibraryCollectionAddFromLibraryRequested(),
                      ),
              ),
            )
          else
            ShadButton.outline(
              key: const ValueKey('library-collection-add-from-library'),
              height: shosaiShadButtonHeight(context),
              leading: const Icon(LucideIcons.plus, size: 16),
              onPressed: model.busy
                  ? null
                  : () => controller.dispatch(
                      const LibraryCollectionAddFromLibraryRequested(),
                    ),
              child: Text(l10n.libraryCollectionAddFromLibrary),
            ),
        // Only a shelf with books to choose offers Select.
        if (model.selection == null &&
            model.collectionState == LibraryCollectionState.ready)
          ShadButton.ghost(
            key: const ValueKey('library-collection-select'),
            onPressed: model.busy
                ? null
                : () => controller.dispatch(const LibrarySelectionStarted()),
            child: Text(l10n.librarySelectAction),
          ),
        PopupMenuButton<LibraryMessage>(
          key: const ValueKey('library-collection-actions'),
          tooltip: l10n.libraryCollectionActions,
          enabled: !model.busy,
          icon: Icon(
            LucideIcons.ellipsis,
            size: 18,
            color: ShellPalette.of(context).inkMuted,
          ),
          onSelected: controller.dispatch,
          itemBuilder: (_) => [
            PopupMenuItem(
              key: const ValueKey('library-collection-rename'),
              value: LibraryCollectionRenameRequested(collection),
              child: Text(l10n.libraryCollectionRename),
            ),
            PopupMenuItem(
              key: const ValueKey('library-collection-delete'),
              value: LibraryCollectionDeleteRequested(collection),
              child: Text(l10n.libraryCollectionDelete),
            ),
          ],
        ),
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (model.activeCollection case final collection?)
          Padding(
            padding: EdgeInsets.only(right: _collectionPadding(layout).right),
            // A phone's name opens the shelf's scroll view instead.
            child: layout == ShellLayout.phone
                ? Row(
                    children: [
                      collectionsBack,
                      const Spacer(),
                      ...collectionActions,
                    ],
                  )
                : Row(
                    children: [
                      collectionsBack,
                      Expanded(
                        child: Text(
                          collection.name,
                          style: shellEditorialStyle(22, 26),
                        ),
                      ),
                      ...collectionActions,
                    ],
                  ),
          ),
        if (model.activeSeries case final series?)
          Padding(
            // The back button's own inset aligns its label with the shelf;
            // Ungroup ends where the shelf does.
            padding: EdgeInsets.only(right: _collectionPadding(layout).right),
            // A phone's name opens the shelf's scroll view instead, and its
            // actions wrap under the back button when they do not fit.
            child: layout == ShellLayout.phone
                ? Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      allBooks,
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: seriesActions,
                      ),
                    ],
                  )
                : Row(
                    children: [
                      allBooks,
                      Expanded(
                        child: Text(
                          series.name,
                          style: shellEditorialStyle(22, 26),
                        ),
                      ),
                      ...seriesActions,
                    ],
                  ),
          ),
        if (model.providerCleanupPending)
          LibraryBanner(
            message: l10n.libraryCleanupPending,
            actionLabel: l10n.libraryCleanupRetry,
            onAction: () =>
                controller.dispatch(const LibraryCleanupRetryRequested()),
          ),
        if (model.managedFileDeletionPending)
          LibraryBanner(
            message: l10n.libraryDeletionPending,
            actionLabel: l10n.libraryDeletionDismiss,
            onAction: () => controller.dispatch(
              const LibraryManagedDeletionNoticeDismissed(),
            ),
          ),
        Expanded(
          child: _pullToRefresh(
            layout,
            model.showingCollections
                ? LibraryCollectionsGrid(
                    model: model,
                    open: (collection) => controller.dispatch(
                      LibraryCollectionSelected(collection),
                    ),
                    create: () => controller.dispatch(
                      const LibraryCollectionCreateRequested(),
                    ),
                    loadCover: controller.requestCover,
                    retry: () =>
                        controller.dispatch(const LibraryRetryRequested()),
                  )
                : LibraryCollection(
                    model: model,
                    markAllSeen: () => controller.dispatch(
                      const LibraryMarkAllSeenRequested(),
                    ),
                    openBookIds: {
                      for (final open in _shell.model.openBooks) open.id,
                    },
                    sortBooks: (sort) =>
                        controller.dispatch(LibrarySortChanged(sort)),
                    sortCollection: (sort) =>
                        controller.dispatch(LibraryCollectionSortChanged(sort)),
                    layoutBooks: (layout) =>
                        controller.dispatch(LibraryLayoutChanged(layout)),
                    groupBooks: _sessionBridge is LibraryEditionsHost
                        ? (group) => controller.dispatch(
                            LibraryGroupSeriesChanged(group),
                          )
                        : null,
                    openBook: (book) =>
                        controller.dispatch(LibraryBookOpened(book)),
                    openSourceFile: (file) =>
                        controller.dispatch(LibrarySourceFileOpened(file)),
                    openEdition: (edition, choose) => controller.dispatch(
                      LibraryEditionOpened(edition, choose: choose),
                    ),
                    collectSeries: _sessionBridge is LibraryEditionsHost
                        ? (series) => controller.dispatch(
                            LibraryCollectSeriesRequested(series),
                          )
                        : null,
                    openSeries: (series) =>
                        controller.dispatch(LibrarySeriesSelected(series)),
                    acceptSeries: (candidate) => controller.dispatch(
                      candidate.mergesRuns
                          ? LibrarySeriesRunsMerged(candidate)
                          : LibrarySeriesAccepted(candidate),
                    ),
                    select: _sessionBridge is LibraryEditionsHost
                        ? controller.dispatch
                        : null,
                    openNotes: () => _shell.dispatch(
                      const ShellPlaceSelected(ShellPlace.notes),
                    ),
                    removeBook: (book) =>
                        controller.dispatch(LibraryBookRemovalRequested(book)),
                    keepBook: (book) =>
                        controller.dispatch(LibraryBookKeepRequested(book)),
                    loadMore: () =>
                        controller.dispatch(const LibraryMoreRequested()),
                    retryPaging: () =>
                        controller.dispatch(const LibraryMoreRetryRequested()),
                    loadCover: controller.requestCover,
                    loadSourceCover: controller.requestSourceCover,
                    retry: () =>
                        controller.dispatch(const LibraryRetryRequested()),
                    addFirstBooks: () =>
                        controller.dispatch(const LibraryImportRequested()),
                    cancelImport: () =>
                        controller.dispatch(const LibraryOperationCancelled()),
                  ),
          ),
        ),
      ],
    );
  }

  /// Touch layouts rescan by pulling the shelf down; a pointer has no pull,
  /// and the rescan on returning to the app covers it.
  Widget _pullToRefresh(ShellLayout layout, Widget collection) {
    if (!layout.touch) return collection;
    final palette = ShellPalette.of(context);
    return RefreshIndicator.adaptive(
      color: palette.accent,
      backgroundColor: palette.surface,
      semanticsLabel: AppLocalizations.of(context).refreshLibraryTooltip,
      onRefresh: _pulledToRefresh,
      child: collection,
    );
  }
}

class LibraryBanner extends StatelessWidget {
  const LibraryBanner({
    super.key,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    this.destructive = false,
  });

  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final alert = destructive
        ? ShadAlert.destructive(
            icon: const Icon(LucideIcons.circleAlert),
            description: Semantics(liveRegion: true, child: Text(message)),
            trailing: ShadButton.ghost(
              onPressed: onAction,
              child: Text(actionLabel),
            ),
          )
        : ShadAlert(
            icon: const Icon(LucideIcons.info),
            description: Semantics(liveRegion: true, child: Text(message)),
            trailing: ShadButton.ghost(
              onPressed: onAction,
              child: Text(actionLabel),
            ),
          );
    // The banner spans the shelf's width, on the header's and shelf's edge.
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _collectionPadding(_layoutOf(context)).left,
        vertical: 4,
      ),
      child: alert,
    );
  }
}

/// The open books, the current one and whether the reader was showing.
String _encodeSession(ShellModel model) => jsonEncode({
  'books': [
    for (final open in model.openBooks)
      {
        'id': open.book.bookId,
        'title': open.book.title,
        'author': open.book.author,
        'format': open.book.format.name,
        'path': open.book.pathKey,
        'managed': open.book.managed,
        'progress': open.book.progress,
        'added': open.book.dateAdded,
        'read': open.book.lastRead,
        'openPath': open.path,
        'openBookId': open.bookId,
      },
  ],
  'current': model.currentBookId,
  'reading': model.reading,
});

typedef _RestoredSession = ({ShellModel model, bool reading});

_RestoredSession? _decodeSession(String encoded) {
  try {
    final value = jsonDecode(encoded) as Map<String, Object?>;
    final books = [
      for (final entry in value['books']! as List<Object?>)
        if (entry case final Map<String, Object?> book)
          OpenBook(
            book: FlutterLibraryBook(
              bookId: book['id']! as int,
              title: book['title']! as String,
              author: book['author'] as String?,
              format: FlutterBookFormat.values.byName(
                book['format']! as String,
              ),
              pathKey: book['path']! as String,
              managed: book['managed']! as bool,
              cover: null,
              progress: (book['progress']! as num).toDouble(),
              dateAdded: book['added']! as String,
              lastRead: book['read'] as String?,
            ),
            path: book['openPath'] as String? ?? book['path']! as String,
            bookId: book['openBookId'] as int?,
          ),
    ];
    final current = value['current'] as int?;
    return (
      model: ShellModel(
        openBooks: List.unmodifiable(books),
        currentBookId: books.any((open) => open.id == current) ? current : null,
      ),
      reading: value['reading'] == true,
    );
  } catch (_) {
    return null;
  }
}
