import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Listenable, VoidCallback;
import 'package:shosai_core/shosai_core.dart'
    show
        maxSelectedImportPaths,
        BookLocator,
        BookEdition,
        EditionPage,
        NewArrivals,
        SeriesSummary,
        SeriesCandidate,
        SeriesUnit,
        SeriesPosition,
        SeriesLine,
        SeriesAssertion,
        SeriesEditLine,
        SeriesEditRead,
        SeriesGaps,
        SeriesChoice,
        SeriesNaming,
        seriesChangedMessage,
        SeriesCorrections,
        SeriesFiles,
        seriesFilesOf,
        CollectionSummary,
        CollectionSort,
        LibraryCollections,
        collectionNameTakenMessage,
        collectionChangedMessage,
        collectionUnreadMessage,
        sourceEditionLocator,
        seriesCandidateLimit,
        LibraryEditions,
        CoreErrorKind,
        CoreException,
        sourceEditionKey,
        LibrarySort,
        CancellationToken,
        CancellationCheck,
        LocationFailure;
import 'package:shosai_flutter/core/core_records.dart' show ApplicationBridge;
import 'package:shosai_flutter/android_document_import_adapter.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/core/records.dart';
import 'package:shosai_flutter/core/document_access.dart';
import 'package:shosai_flutter/library/errors.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/l10n/app_localizations_en.dart';
import 'package:shosai_flutter/notices/library_notice_text.dart';
import 'package:shosai_flutter/notices/notices.dart';
import 'package:shosai_flutter/opened_documents.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/reader/controller.dart' show ReaderPlace;

part 'message.dart';
part 'model.dart';

class LibraryController implements Listenable {
  LibraryController({
    required FlutterBridge bridge,
    required this._confirmRemoval,
    required this._pickImport,
    required this._openBook,
    required this._drainReaderSaves,
    this._onBookRemoved,
    this._onSearchLibraryChanged,
    this._passwordPrompt,
    this._showLockedBook,
    this._pickEdition,
    this._groupEdition,
    this._pickSeries,
    this._seriesEditor,
    this._genreEditor,
    this._nameSeries,
    this._nameSplit,
    this._nameCollection,
    this._confirmCollectionDeletion,
    this._pickCollection,
    this._manageConnections,
    this._saveData,
    this._confirmAdult = _declineAdult,
    this._retryProviderCleanup = _ignoreProviderCleanupRetry,
    this._cancelImportAdapter = _ignoreImportAdapterCancellation,
    this._evictCover = _ignoreCoverEviction,
    NoticeReporter noticeReporter = ignoreNotice,
    this._localizations = AppLocalizationsEn.new,
    this._openedDocuments,
    this._now = DateTime.now,
  }) : _bridge = bridge,
       _records = recordsOf(bridge),
       _reportNotice = noticeReporter;

  final FlutterBridge _bridge;
  final DateTime Function() _now;

  /// When the sources were last scanned or rescanned; a resume within
  /// [resumeRescanInterval] of it does not scan again.
  DateTime? _sourcesScannedAt;

  /// The shortest time between two rescans started by returning to the app.
  static const resumeRescanInterval = Duration(minutes: 1);

  /// The library's books and settings, served beside [_bridge].
  final ShosaiRecords _records;
  final LibraryRemovalConfirmer _confirmRemoval;
  final LibraryAdultConfirmer _confirmAdult;
  final LibraryImportPicker _pickImport;
  final LibraryBookOpener _openBook;
  final LibraryReaderSaveDrainer _drainReaderSaves;
  final void Function(int bookId)? _onBookRemoved;

  /// Called once a changed Hide 18+ choice or a genre correction is saved,
  /// so lists kept outside the library, such as Search's title matches and
  /// genre filters, are read again.
  final VoidCallback? _onSearchLibraryChanged;
  final PdfPasswordPrompt? _passwordPrompt;
  final Future<void> Function()? _showLockedBook;
  final LibraryEditionPicker? _pickEdition;
  final LibraryEditionGrouper? _groupEdition;
  final LibrarySeriesPicker? _pickSeries;
  final LibrarySeriesEditor? _seriesEditor;
  final LibraryGenreEditor? _genreEditor;

  /// The open _Edit series_' book, the files its card shows, those files as
  /// decisions name them, and the revision its reads and corrections answer
  /// to.
  String? _seriesEditEdition;
  List<String>? _seriesEditShown;
  List<String>? _seriesEditFiles;
  int _seriesEditRevision = 0;

  /// The open _Edit series_' cancellation: a cancel turns its corrections
  /// away.
  CancellationToken? _seriesEditCancellation;

  /// The read, or correction and read, the open _Edit series_ last started.
  /// The dialog's effect ends only after it has.
  Future<void>? _seriesEditPending;

  /// The reader dismissed the open _Edit series_; a correction failing after
  /// that is reported on the shelf, as [_seriesEditLateError].
  bool _seriesEditDismissed = false;
  String? _seriesEditLateError;

  /// _Add to series_ chosen from _Edit series_ while the shelf was busy: it
  /// runs once nothing holds the shelf.
  LibrarySeriesAddRequested? _queuedSeriesAdd;

  /// A correction in the open _Edit series_ succeeded, so the shelf reads
  /// again when it closes.
  bool _seriesEditChanged = false;

  /// The series the open _Edit series_ leaves for, named once it closes.
  SeriesSummary? _seriesEditOpen;

  /// The series _Edit series_ left for, shown once nothing holds the shelf,
  /// a refresh included. Another place the reader goes, or a cancel, drops
  /// it.
  SeriesSummary? _queuedSeriesOpen;
  final LibrarySeriesNamer? _nameSeries;
  final LibrarySeriesSplitNamer? _nameSplit;
  final LibraryCollectionNamer? _nameCollection;
  final LibraryCollectionDeleteConfirmer? _confirmCollectionDeletion;
  final LibraryCollectionPicker? _pickCollection;
  final LibraryConnectionsManager? _manageConnections;
  final Future<bool> Function(Future<void> Function(String))? _saveData;
  final LibraryProviderCleanupRetrier _retryProviderCleanup;
  final LibraryImportAdapterCanceller _cancelImportAdapter;
  final LibraryCoverEvicter _evictCover;
  final AppLocalizations Function() _localizations;
  final OpenedDocuments? _openedDocuments;
  final Set<String> _openedPaths = {};
  bool _listeningForDocuments = false;

  /// Reports brief success feedback to the application notice center.
  ///
  /// The composition root injects the center's reporter; a controller built
  /// without one reports nothing.
  final NoticeReporter _reportNotice;
  LibraryModel _model = const LibraryModel();
  final Set<VoidCallback> _listeners = {};
  final Set<BigInt> _cancellations = {};
  final Set<BigInt> _foregroundCancellations = {};
  final Set<BigInt> _loadCancellations = {};
  final Map<int, BigInt> _coverRequests = {};
  final Set<BookLocator> _sourceCoverRequests = {};
  final Map<BookLocator, (int?, String?)> _sourceCoverVersions = {};

  /// Covers by book id, and preview covers of unopened files by locator.
  final Map<Object, Uint8List> _coverCache = {};
  final Set<Object> _coverFailures = {};
  int _coverCacheBytes = 0;

  /// The background preview pass over the shelf's unopened files, and its
  /// number: a completion from a replaced pass is ignored.
  CancellationToken? _previewCancellation;
  int _previewPass = 0;
  BookLocator? _backgroundPreviewAfter;
  bool _backgroundPreviewsFinished = false;
  int? _pendingPreviewRefresh;
  bool _pendingSeriesRefresh = false;
  StreamSubscription<void>? _catalogGenresChanged;

  /// The group or ungroup decision whose failure the alert's Retry repeats.
  LibraryMessage? _failedSeriesDecision;

  /// The series just ungrouped, offered on the All books it returns to.
  String? _ungroupedSeries;

  /// The open series page loses its last book to a decision: the next load
  /// that finds it empty returns to All books.
  bool _leaveEmptySeries = false;

  /// The files each selected book showed when the reader chose it; a
  /// decision names these, so files that changed since are refused.
  final Map<String, SeriesFiles> _chosenFiles = {};

  /// In a collection, the snapshot of the page the selection was chosen
  /// on, against which removing it is checked.
  String? _selectionSnapshot;

  /// Reading the chosen books' files before a decision; cancelling the
  /// selection or closing the library stops it.
  CancellationToken? _seriesPreparation;

  /// The series picker's latest search, and the series it leaves out.
  int _seriesSearchRevision = 0;
  String? _pickerExcluding;
  // Retained files get priority without retrying failures on every batch's
  // page refresh. Off-page attempts are bounded by the keyset cursor instead.
  final Set<(BookLocator, int?, String?)> _previewAttempts = {};

  /// Includes source admission and save draining, not just the reader route.
  /// PDF previews share the reader's PDFium worker and must yield to it.
  bool _readerActive = false;
  LibraryMessage? _pendingRead;
  (String, FlutterLibraryBook)? _admittedEdition;
  bool _editionsStale = false;
  String? _editionSnapshot;

  /// The sort the open collection's shown pages were read in: a page read
  /// in another is not appended to them.
  CollectionSort? _editionSort;

  /// Counts the reader's collection sort choices; each save runs after the
  /// one before, so the last choice is the one kept.
  int _collectionSortRevision = 0;
  int _collectionSortsSaving = 0;
  Future<void> _collectionSortSaves = Future.value();

  /// The listings the shown shelf was read at, as [EditionPage.listings]; an
  /// appended page keeps the earlier, so a file shown before is never bound
  /// to a later listing.
  Map<String, int> _listings = const {};
  Timer? _searchTimer;
  int _loadRevision = 0;
  int _queryRevision = 0;
  int _activeEffects = 0;
  int _activeBusyEffects = 0;
  int _activeLoadEffects = 0;
  int _adapterRevision = 0;
  int _cleanupRevision = 0;
  String? _displayedQuery;
  FlutterBookFormat? _displayedFormat;
  FlutterLibrarySort? _displayedSort;

  /// Whether the shelf's order was chosen in this session, so the saved one
  /// no longer applies.
  bool _sortChosen = false;
  bool _layoutChosen = false;

  /// A *Group series* choice made before the saved settings arrived, which
  /// outranks them.
  bool _groupChosen = false;

  /// A view chosen before the saved settings arrived, which outranks them.
  bool _viewChosen = false;

  /// Whether a settings write is running. Writes run one at a time, each
  /// with the settings as they are when it starts: a change made meanwhile
  /// sets [_settingsQueued] and is written next, and [_settingsNotify] says
  /// whether a written change came from the settings dialog.
  bool _settingsWriting = false;
  bool _settingsQueued = false;

  /// The Hide 18+ value last saved; null until a settings edit is made. The
  /// shelf reloads whenever a write changes it, whatever later writes do.
  bool? _savedHideAdult;
  bool _settingsNotify = false;
  int? _stalledAppendOffset;
  CancellationToken? _keepCancellation;
  CancellationToken? _sourceCancellation;
  CancellationToken? _discoveryCancellation;
  bool _closing = false;
  bool _bridgeDisposed = false;
  bool _pendingImportAdapter = false;

  LibraryModel get model => _model;
  bool get canCancel =>
      _pendingImportAdapter ||
      _foregroundCancellations.isNotEmpty ||
      _keepCancellation != null ||
      _sourceCancellation != null ||
      _seriesPreparation != null;

  bool requestCover(int bookId) {
    if (!_canLoadCover(bookId)) return false;
    dispatch(LibraryCoverRequested(bookId));
    return true;
  }

  /// Asks for the preview cover of the unopened file at [locator]; false
  /// when the request was not admitted.
  bool requestSourceCover(BookLocator locator) {
    if (!_canLoadSourceCover(locator)) return false;
    dispatch(LibrarySourceCoverRequested(locator));
    return true;
  }

  bool get canExportData => _saveData != null && _bridge is ApplicationBridge;

  Future<void> _exportData(ApplicationBridge bridge) async {
    DataExportStatus status;
    try {
      status = await _saveData!(bridge.writeUserData)
          ? DataExportStatus.saved
          : DataExportStatus.idle;
    } catch (_) {
      status = DataExportStatus.failed;
    }
    dispatch(_LibraryDataExportFinished(status));
  }

  void dispatch(LibraryMessage message) {
    if (_closing && message is _LibraryDocumentsOpened) {
      unawaited(_openedDocuments?.discard(message.paths));
      return;
    }
    if (_closing &&
        message is! _LibraryLoaded &&
        message is! _LibraryFailed &&
        message is! _LibraryCollectionMissing &&
        message is! _LibraryMutationCompleted &&
        message is! _LibraryReaderClosed &&
        message is! _LibraryEffectFinished &&
        message is! _LibraryCoverLoaded &&
        message is! _LibraryCoverFailed &&
        message is! _LibraryCoverEffectFinished &&
        message is! _LibrarySourceCoverLoaded &&
        message is! _LibrarySourceCoverFailed &&
        message is! _LibrarySourceCoverEffectFinished &&
        message is! _LibrarySourcePreviewsFinished &&
        message is! _LibrarySettingsSaved &&
        message is! _LibrarySeriesDecisionFinished &&
        message is! _LibraryCollectionDecisionFinished &&
        message is! _LibraryCollectionSortSaved &&
        message is! _LibrarySeriesChoicesLoaded &&
        message is! _LibrarySeriesEditRead &&
        message is! _LibrarySeriesEditFinished &&
        message is! _LibrarySelectAllLoaded &&
        message is! _LibraryAdultConfirmed &&
        message is! _LibraryCleanupStatusChanged) {
      return;
    }
    if (_model.savingReader &&
        !_model.scanReadEnabled &&
        (message is LibraryBookOpened ||
            message is LibraryEditionOpened && !message.choose ||
            message is LibrarySourceFileOpened)) {
      _pendingRead = switch (message) {
        _LibraryQueuedEditionOpened() => message,
        LibraryEditionOpened(:final edition) => _LibraryQueuedEditionOpened(
          edition,
          _model.activeCollection?.id,
        ),
        _ => message,
      };
      return;
    }
    switch (message) {
      case LibraryStarted():
        if (_bridge case final ApplicationBridge bridge) {
          unawaited(
            bridge.seriesBackfill.then((changed) {
              if (changed) dispatch(const _LibrarySeriesBackfilled());
            }),
          );
          // A background catalog genre pass can finish after this shelf
          // and Search loaded; what it changed shows once it ends.
          _catalogGenresChanged ??= bridge.catalogGenresChanged.listen(
            (_) => dispatch(const _LibraryCatalogGenresChanged()),
          );
        }
        _retryCleanup();
        _sourcesScannedAt = _now();
        _load();
        if (!_listeningForDocuments && _openedDocuments != null) {
          _listeningForDocuments = true;
          unawaited(
            _openedDocuments.listen(
              (paths) => dispatch(_LibraryDocumentsOpened(paths)),
            ),
          );
        }
      case _LibraryDocumentsOpened(:final paths):
        _openedPaths.addAll(paths);
      case LibraryResumed():
        final scanned = _sourcesScannedAt;
        if (_model.busy ||
            _model.loading ||
            (scanned != null &&
                _now().difference(scanned) < resumeRescanInterval)) {
          break;
        }
        // Unlike Refresh, a resume keeps the covers it already has.
        _sourcesScannedAt = _now();
        _load(refreshSources: true);
      case LibraryRefreshed():
        _sourcesScannedAt = _now();
        _coverFailures.clear();
        _emit(_model.copyWith(coverRevision: _model.coverRevision + 1));
        _load(refreshSources: true);
      case _LibrarySeriesBackfilled():
        _pendingSeriesRefresh = true;
      case _LibraryCatalogGenresChanged():
        // The shelf reads again once idle, as after the series backfill.
        _pendingSeriesRefresh = true;
        _onSearchLibraryChanged?.call();
      case LibraryMoreRequested():
        // The scroll trigger can fire again before the model it was built with
        // is replaced, so the request is refused while a load is in flight:
        // one page is fetched per completed page, never two for one trigger.
        // A paging failure keeps its own recovery — its alert's Retry is the
        // way back — so the trigger cannot retry the failed page by itself,
        // and an append that added no books while still advertising another
        // page cannot make progress, so its offset is not asked for again.
        if (_model.hasMore &&
            !_model.loading &&
            _model.loadError == null &&
            _stalledAppendOffset != _model.shelfLength &&
            _displayedQuery == _model.query &&
            _displayedFormat == _model.format &&
            _displayedSort == _model.sort) {
          _load(append: true);
        }
      case LibraryMoreRetryRequested():
        // The paging row's Retry retries the page that failed, and only while
        // that failure still belongs to the displayed collection: a retry is
        // not a new trigger, so it obeys the same admission as the trigger.
        if (_model.pagingFailed &&
            _model.loadError != null &&
            !_model.loading &&
            _displayedQuery == _model.query &&
            _displayedFormat == _model.format &&
            _displayedSort == _model.sort) {
          _load(append: true);
        }
      case LibraryRetryRequested():
        if (_model.reconnectRequired) {
          _connections(null);
          return;
        }
        switch (_model.failure) {
          case LibraryFailure.load || LibraryFailure.none:
            _load(refreshSources: true);
          case LibraryFailure.import:
            _import();
          case LibraryFailure.removal:
            _load();
          case LibraryFailure.settings:
            _saveSettings();
          case LibraryFailure.collection ||
              LibraryFailure.collectionSort ||
              LibraryFailure.genres:
            // The reader names or confirms again on the collections as they
            // are now.
            _emit(_model.copyWith(error: null, failure: LibraryFailure.none));
            _load();
          case LibraryFailure.seen:
            _markAllSeen();
          case LibraryFailure.series:
            if (_failedSeriesDecision case final decision?) {
              dispatch(decision);
            } else {
              // Nothing to repeat: the reader decides again on the shelf as
              // it is now.
              _emit(_model.copyWith(error: null, failure: LibraryFailure.none));
              _load();
            }
        }
      case LibraryCleanupRetryRequested():
        _retryCleanup();
      case LibraryQueryChanged():
        _emit(
          _model.copyWith(
            query: message.query,
            seriesHidden: false,
            hasMore: false,
            provisional: const [],
            showingScanShelf: false,
          ),
        );
        _loadRevision += 1;
        _searchTimer?.cancel();
        final revision = ++_queryRevision;
        _searchTimer = Timer(
          const Duration(milliseconds: 250),
          () => dispatch(_LibraryDebounceElapsed(revision)),
        );
      case LibraryFormatChanged():
        _emit(
          _model.copyWith(
            format: message.format,
            seriesHidden: false,
            hasMore: false,
          ),
        );
        _loadRevision += 1;
        _load();
      case LibraryNewOnlyChanged(:final newOnly):
        if (newOnly == _model.newOnly) return;
        // The cards on screen were read under the other filter: until the
        // new first page arrives none of them can be chosen, and a failed or
        // cancelled read leaves Retry, not the old cards.
        _chosenFiles.clear();
        _selectionSnapshot = null;
        _emit(
          _model.copyWith(
            newOnly: newOnly,
            newLine: null,
            seriesHidden: false,
            selection: _model.selection == null ? null : <String>{},
            selectionAnchor: null,
            selectingThrough: false,
            editions: const <BookEdition>[],
            books: const [],
            sourceFiles: const [],
            series: const {},
            chapterPositions: const {},
            chapterUnits: const {},
            seriesLines: const {},
            newCards: const {},
            seriesGaps: const {},
            bookCount: null,
            hasMore: false,
          ),
        );
        _loadRevision += 1;
        _load();
      case LibraryMarkAllSeenRequested():
        _markAllSeen();
      case _LibraryMarkedAllSeen(:final error):
        if (error != null || _model.failure == LibraryFailure.seen) {
          _emit(
            _model.copyWith(
              error: error,
              failure: error == null
                  ? LibraryFailure.none
                  : LibraryFailure.seen,
            ),
          );
        }
        // With nothing New any more, the load turns the New filter off.
        if (error == null) {
          _loadRevision += 1;
          _load();
        }
      case LibrarySortChanged():
        if (message.sort == _model.sort) return;
        _sortChosen = true;
        final settings = _model.settings?.copyWith(librarySort: message.sort);
        _emit(
          _model.copyWith(
            sort: message.sort,
            settings: settings ?? _model.settings,
            hasMore: false,
          ),
        );
        if (settings != null) _saveSettings();
        _loadRevision += 1;
        _load();
      case LibraryGroupSeriesChanged(:final group):
        if (group == _model.groupSeries &&
            (_groupChosen || _model.settings != null)) {
          return;
        }
        _groupChosen = true;
        final settings = _model.settings?.copyWith(groupSeries: group);
        // The cards on screen were folded the other way: until the new first
        // page arrives none of them can be chosen, and a failed or cancelled
        // read leaves Retry, not the old cards.
        _chosenFiles.clear();
        _selectionSnapshot = null;
        _emit(
          _model.copyWith(
            groupSeries: group,
            seriesHidden: false,
            settings: settings ?? _model.settings,
            selection: _model.selection == null ? null : <String>{},
            selectionAnchor: null,
            selectingThrough: false,
            editions: const <BookEdition>[],
            books: const [],
            sourceFiles: const [],
            series: const {},
            chapterPositions: const {},
            chapterUnits: const {},
            chapterAlternatives: const {},
            seriesLines: const {},
            newCards: const {},
            seriesGaps: const {},
            bookCount: null,
            hasMore: false,
          ),
        );
        if (settings != null) _saveSettings();
        _loadRevision += 1;
        _load();
      case LibraryLayoutChanged():
        // A choice made before the settings arrive counts even when it is the
        // layout on screen: it still outranks the saved one.
        if (message.layout == _model.layout &&
            (_layoutChosen || _model.settings != null)) {
          return;
        }
        _layoutChosen = true;
        final settings = _model.settings?.copyWith(
          libraryLayout: message.layout,
        );
        _emit(
          _model.copyWith(
            layout: message.layout,
            settings: settings ?? _model.settings,
          ),
        );
        if (settings != null) _saveSettings();
      case LibraryViewChanged(:final view):
        if (_bridge is! LibraryEditionsHost) return;
        if (view == _model.view && (_viewChosen || _model.settings != null)) {
          return;
        }
        _viewChosen = true;
        _queuedSeriesOpen = null;
        final settings = _model.settings?.copyWith(libraryView: view);
        _emit(
          _model.copyWith(view: view, settings: settings ?? _model.settings),
        );
        if (settings != null) _saveSettings();
        // The list is read only while Collections shows it, so entering
        // reads it again; a load in flight for All books would drop it.
        if (view == FlutterLibraryView.collections) {
          _load(preserveVisible: true);
        }
      case LibraryCollectionSelected(:final collection):
        if (_model.busy || _model.activeCollection?.id == collection?.id) {
          break;
        }
        _showCollection(collection);
      case LibraryCollectionAddFromLibraryRequested():
        final collection = _model.activeCollection;
        if (_model.busy ||
            collection == null ||
            _bridge is! LibraryEditionsHost) {
          break;
        }
        // Every book shows in select mode; Cancel or the add returns to
        // the collection's page.
        _chosenFiles.clear();
        _selectionSnapshot = null;
        _emit(
          _model.copyWith(
            activeCollection: null,
            addingTo: collection,
            addingHeld: null,
            selection: <String>{},
            selectionAnchor: null,
            selectingThrough: false,
            editions: const <BookEdition>[],
            books: const [],
            sourceFiles: const [],
            series: const {},
            chapterPositions: const {},
            chapterUnits: const {},
            chapterAlternatives: const {},
            seriesLines: const {},
            newCards: const {},
            seriesGaps: const {},
            continueReading: null,
            bookCount: null,
            hasMore: false,
          ),
        );
        _load();
      case LibraryCollectionSortChanged(:final sort):
        final collection = _model.activeCollection;
        final host = _bridge;
        if (_closing ||
            collection == null ||
            collection.sort == sort ||
            host is! LibraryEditionsHost) {
          break;
        }
        final editions = (host as LibraryEditionsHost).editions;
        // The control shows each choice at once. Saves run one after
        // another, so the last choice is kept, and it reloads the page.
        _emit(_model.copyWith(activeCollection: collection.withSort(sort)));
        final revision = ++_collectionSortRevision;
        _collectionSortsSaving += 1;
        _activeEffects += 1;
        _collectionSortSaves = _collectionSortSaves.then((_) async {
          String? error;
          try {
            await editions.sortCollection(collection.id, sort);
          } catch (failure) {
            error = _collectionError(failure);
          }
          dispatch(_LibraryCollectionSortSaved(revision, collection.id, error));
        });
      case _LibraryCollectionSortSaved(
        :final revision,
        :final collection,
        :final error,
      ):
        _activeEffects -= 1;
        _collectionSortsSaving -= 1;
        // Only the latest choice speaks: an earlier one, failed or not, is
        // followed by it. On its collection's page it reloads in the sort
        // saved, which a failure leaves as it was, and says why, or ends an
        // earlier sort's failure there; on the Collections grid it reloads
        // the covers silently.
        if (!_closing && revision == _collectionSortRevision) {
          if (_model.activeCollection?.id == collection) {
            if (error != null) {
              _emit(
                _model.copyWith(
                  error: error,
                  failure: LibraryFailure.collectionSort,
                ),
              );
            } else if (_model.failure == LibraryFailure.collectionSort) {
              _emit(_model.copyWith(error: null, failure: LibraryFailure.none));
            }
            _loadRevision += 1;
            _load();
          } else if (_model.showingCollections) {
            _load(preserveVisible: true);
          }
        }
        _disposeBridgeIfIdle();
      case LibraryCollectionCreateRequested():
        _nameThenDecide(message, '', (editions, name) async {
          await editions.createCollection(name);
        }, creating: true);
      case LibraryCollectionRenameRequested(:final collection):
        _nameThenDecide(
          message,
          collection.name,
          (editions, name) => editions.renameCollection(collection.id, name),
        );
      case LibraryCollectionDeleteRequested(:final collection):
        _deleteCollection(collection);
      case LibraryCollectionAddRequested(:final editionIds, :final files)
          when editionIds != null:
        _addToCollection(
          LibraryCollectionAddRequested(editionIds, files ?? const {}),
        );
      case LibraryCollectionAddRequested():
        // The selection as it is now, naming the files each book showed when
        // it was chosen; choosing again while the add prepares changes
        // nothing about it. A collection sorts its books, so the order they
        // were chosen in is no matter.
        final selection = _model.selection?.toList() ?? const <String>[];
        if (selection.isEmpty) break;
        final files = _shownFiles(selection);
        _addToCollection(
          message,
          books: (_, _) async => (ids: selection, files: files),
          into: _model.addingTo?.id,
        );
      case LibraryCollectSeriesRequested(:final series):
        _addToCollection(
          message,
          books: (editions, locations) async {
            final files = await editions.shelfBooks(
              sourceLocations: locations,
              seriesId: series.id,
              hideAdult: await (_bridge as LibraryEditionsHost)
                  .hideAdultBooks(),
            );
            return (ids: files.keys.toList(), files: files);
          },
        );
      case LibraryCollectionRemoveRequested(:final editionIds, :final shown):
        // The selection as it is now, against the page it was chosen on.
        final ids = editionIds ?? _model.selection?.toList() ?? const [];
        final collection = _model.activeCollection?.id;
        final against =
            shown ??
            switch ((collection, _selectionSnapshot)) {
              (final String collection, final String snapshot) => (
                collection: collection,
                snapshot: snapshot,
              ),
              _ => null,
            };
        if (ids.isEmpty || against == null) break;
        _changeCollection(
          message,
          against.collection,
          (editions, locations) => editions.removeFromCollection(
            against.collection,
            ids,
            snapshot: against.snapshot,
            sourceLocations: locations,
          ),
        );
      case _LibraryCollectionDecisionFinished(:final decision, :final error):
        if (!_ownsAdapter(message.revision)) {
          dispatch(const _LibraryEffectFinished());
          break;
        }
        _emit(
          _model.copyWith(
            error: error,
            failure: error == null
                ? LibraryFailure.none
                : LibraryFailure.collection,
          ),
        );
        // Adding or removing the chosen books ends select mode, as a series
        // decision about them does.
        final removedSelection =
            decision is LibraryCollectionRemoveRequested &&
            decision.editionIds == null;
        if (error == null &&
            (decision is LibraryCollectionAddRequested || removedSelection) &&
            _model.selection != null) {
          _chosenFiles.clear();
          _selectionSnapshot = null;
          _emit(
            _model.copyWith(
              selection: null,
              selectionAnchor: null,
              selectingThrough: false,
            ),
          );
        } else if (error != null &&
            removedSelection &&
            _model.selection != null) {
          // The page changed since the books were chosen, so what they
          // name may have too: the reader chooses again on the page the
          // reload shows.
          _chosenFiles.clear();
          _selectionSnapshot = null;
          _emit(
            _model.copyWith(
              selection: <String>{},
              selectionAnchor: null,
              selectingThrough: false,
            ),
          );
        }
        // A deleted collection's open page returns to Collections, and Add
        // from library to the collection it added to.
        if (decision case LibraryCollectionDeleteRequested(:final collection)
            when error == null &&
                _model.activeCollection?.id == collection.id) {
          _showCollection(null);
        } else if (_model.addingTo case final target?
            when error == null && decision is LibraryCollectionAddRequested) {
          _showCollection(target);
        } else {
          _load(preserveVisible: true);
        }
        dispatch(const _LibraryEffectFinished());
      case LibraryDisplayChanged():
        final settings = _model.settings;
        if (settings == null) return;
        final changed = settings.copyWith(
          theme: message.theme,
          epubFontSize: message.fontSize,
          epubLineSpacing: message.lineSpacing,
          twoPages: message.twoPages,
          pageTurn: message.pageTurn,
          progress: message.progress,
          zonesHintDismissed: message.zonesHintDismissed,
        );
        if (changed == settings) return;
        _emit(_model.copyWith(settings: changed));
        _saveSettings();
      case LibraryDataExportRequested():
        if (_bridge case final ApplicationBridge bridge
            when _saveData != null &&
                _model.dataExport != DataExportStatus.saving) {
          _emit(_model.copyWith(dataExport: DataExportStatus.saving));
          unawaited(_exportData(bridge));
        }
      case _LibraryDataExportFinished(:final status):
        _emit(_model.copyWith(dataExport: status));
      case LibrarySettingsSaveRetried():
        // Retry the settings already in place, without leaving the page or
        // the reader where the change was made.
        if (_model.failure == LibraryFailure.settings &&
            _model.settings != null) {
          _saveSettings();
        }
      case LibrarySettingsFailureDismissed():
        if (_model.failure == LibraryFailure.settings) {
          _emit(_model.copyWith(error: null, failure: LibraryFailure.none));
        }
      case LibrarySettingsChanged():
        if (_model.settings == null) return;
        // Preserve the shelf order and reader-only settings when applying
        // the fields exposed by the settings page.
        final edited = message.settings;
        _savedHideAdult ??= _model.settings!.hideAdultBooks;
        _emit(
          _model.copyWith(
            settings: _model.settings!.copyWith(
              continuous: edited.continuous,
              theme: edited.theme,
              epubFontSize: edited.epubFontSize,
              epubLineSpacing: edited.epubLineSpacing,
              pdfZoom: edited.pdfZoom,
              pdfFit: edited.pdfFit,
              comicsRightToLeft: edited.comicsRightToLeft,
              twoPages: edited.twoPages,
              progress: edited.progress,
              pageTurn: edited.pageTurn,
              hideAdultBooks: edited.hideAdultBooks,
            ),
          ),
        );
        _saveSettings(notify: true);
      case _LibraryShowAdultSet(:final show):
        final settings = _model.settings;
        if (_closing || settings == null) return;
        _savedHideAdult ??= settings.hideAdultBooks;
        _emit(
          _model.copyWith(settings: settings.copyWith(showAdultBooks: show)),
        );
        _saveSettings(notify: true);
      case LibraryShowAdultRequested(:final show):
        final settings = _model.settings;
        if (_closing || settings == null || settings.showAdultBooks == show) {
          return;
        }
        if (!show) {
          dispatch(const _LibraryShowAdultSet(false));
          return;
        }
        _activeEffects += 1;
        unawaited(() async {
          var confirmed = false;
          try {
            confirmed = await _confirmAdult();
          } catch (_) {
            // A dialog that could not be shown confirms nothing.
          }
          dispatch(_LibraryAdultConfirmed(confirmed));
        }());
      case _LibraryAdultConfirmed(:final confirmed):
        _activeEffects -= 1;
        if (confirmed && !_closing) {
          dispatch(const _LibraryShowAdultSet(true));
        }
        _disposeBridgeIfIdle();
      case _LibrarySettingsSaved():
        _activeEffects -= 1;
        _settingsWriting = false;
        // The library lists what the saved setting says, so a write that
        // changed it reloads the shelf even if a later write fails.
        if (message.error == null &&
            _savedHideAdult != null &&
            message.hideAdult != _savedHideAdult) {
          _savedHideAdult = message.hideAdult;
          if (!_closing) {
            _loadRevision += 1;
            _load();
            _onSearchLibraryChanged?.call();
          }
        }
        if (_settingsQueued) {
          // The next write saves a newer change and reports for both.
          _settingsNotify = _settingsNotify || message.notify;
          _saveSettings();
        } else if (!_closing) {
          if (message.error case final error?) {
            _emit(
              _model.copyWith(error: error, failure: LibraryFailure.settings),
            );
          } else {
            if (message.notify) {
              _reportNotice(
                const NoticeRequest(
                  text: LibrarySettingsSavedNotice(),
                  kind: NoticeKind.success,
                ),
              );
            }
            if (_model.failure == LibraryFailure.settings) {
              _emit(_model.copyWith(error: null, failure: LibraryFailure.none));
            }
          }
        }
        _disposeBridgeIfIdle();
      case LibraryImportRequested():
        _import();
      case LibraryCoverRequested():
        _loadCover(message.bookId);
      case LibrarySourceCoverRequested():
        _loadSourceCover(message.locator);
      case LibraryOperationCancelled():
        _adapterRevision += 1;
        _queuedSeriesAdd = null;
        _queuedSeriesOpen = null;
        _seriesPreparation?.cancel();
        _keepCancellation?.cancel();
        _sourceCancellation?.cancel();
        _discoveryCancellation?.cancel();
        _pendingImportAdapter = false;
        _cancelImportAdapter();
        for (final cancellation in _foregroundCancellations) {
          _bridge.cancel(id: cancellation);
        }
        _emit(_model.copyWith(discoveryProgress: null, provisional: const []));
      case LibraryBookOpened():
        _open(message.book, place: message.place);
      case LibraryEditionOpened():
        _openEdition(
          message.edition,
          choose: message.choose,
          collection: message is _LibraryQueuedEditionOpened
              ? message.collection
              : _model.activeCollection?.id,
        );
      case LibrarySeriesAccepted(:final candidate):
        _decideSeries(
          message,
          (editions) => editions.acceptSeries(candidate.id),
        );
      case LibrarySeriesUngrouped(:final series):
        _decideSeries(message, (editions) => editions.ungroupSeries(series.id));
      case LibrarySeriesRunsMerged(:final candidate):
        _decideSeries(
          message,
          (editions) => editions.treatAsOneSeries(candidate.id),
        );
      case LibrarySeriesSourceRestored(:final series):
        _decideSeries(
          message,
          (editions) => editions.useSourceMetadata(series.id),
        );
      case LibrarySeriesRenameRequested(:final series):
        _renameSeries(series);
      case LibrarySeriesRenamed(:final series, :final name, :final naming):
        _renameSeries(series, name: name, naming: naming);
      case LibrarySeriesNameCleared(:final series):
        _decideSeries(
          message,
          (editions) async => editions.clearSeriesName(
            series.id,
            sourceLocations: _bridge is LibraryFoldersHost
                ? await (_bridge as LibraryFoldersHost).folders
                      .sourceLocations()
                : const [],
          ),
        );
      case _LibrarySeriesDecisionFinished(:final decision, :final error):
        // A superseded decision only releases its effect. A split written
        // past its cancellation is shown: the shelf leaves the series it
        // split, or reads again.
        if (!_ownsAdapter(message.revision)) {
          if (!_closing && error == null && decision is LibrarySeriesSplit) {
            if (_model.activeSeries?.id == decision.seriesId) {
              _showSeries(null);
            } else {
              _load(preserveVisible: true);
            }
          }
          dispatch(const _LibraryEffectFinished());
          break;
        }
        // The alert's Retry repeats the failed decision itself. A cleared
        // name is decided again on the series as it is now, so its Retry
        // reloads it.
        _failedSeriesDecision =
            error == null || decision is LibrarySeriesNameCleared
            ? null
            : decision;
        _emit(
          _model.copyWith(
            error: error,
            failure: error == null
                ? LibraryFailure.none
                : LibraryFailure.series,
          ),
        );
        // A decision about chosen books ends select mode.
        if (error == null && _model.selection != null) {
          _emit(
            _model.copyWith(
              selection: null,
              selectionAnchor: null,
              selectingThrough: false,
            ),
          );
        }
        // An ungrouped or merged series no longer exists, so its open view
        // returns to All books, where an ungrouped one is offered again; so
        // does a series left without the chapters just removed. An accepted
        // one appears on the shelf in place.
        final active = _model.activeSeries;
        switch (decision) {
          case LibrarySeriesUngrouped(:final series)
              when error == null && active?.id == series.id:
            _ungroupedSeries = series.id;
            _showSeries(null);
          case LibrarySeriesMergeRequested(:final series)
              when error == null && active?.id == series.id:
            _showSeries(null);
          // Its parts separate again, so the open view returns to All books.
          case LibrarySeriesSourceRestored(:final series)
              when error == null && active?.id == series.id:
            _showSeries(null);
          // A split series no longer exists, nor, once the split is cleared,
          // may the one it made.
          case LibrarySeriesSplit(:final seriesId)
              when error == null && active?.id == seriesId:
            _showSeries(null);
          case LibrarySeriesSplitCleared(:final series)
              when error == null && active?.id == series.id:
            _showSeries(null);
          case LibrarySeriesRemoveRequested() || LibrarySeriesAddRequested()
              when error == null && active != null:
            _leaveEmptySeries = true;
            _load(preserveVisible: true);
          default:
            _load(preserveVisible: true);
        }
        dispatch(const _LibraryEffectFinished());
      case LibrarySeriesSelected(:final series):
        if (_model.busy || _model.activeSeries?.id == series?.id) break;
        _showSeries(series);
      case LibrarySelectionStarted(:final editionId):
        if (_model.selection != null || _bridge is! LibraryEditionsHost) break;
        _chosenFiles.clear();
        _choose([?editionId]);
        _selectionSnapshot = editionId == null ? null : _editionSnapshot;
        _emit(
          _model.copyWith(
            selection: <String>{?editionId},
            selectionAnchor: editionId,
            selectingThrough: false,
          ),
        );
      case LibrarySelectionToggled(:final editionId):
        final selection = _model.selection;
        // A book the collection Add from library adds to holds already is
        // never chosen.
        final held = {
          if (_model.addingTo != null)
            for (final edition in _model.editions ?? const <BookEdition>[])
              if (_model.holds(edition)) edition.id,
        };
        if (selection == null || _model.series.containsKey(editionId)) break;
        // A selection begun again belongs to the page shown now.
        if (selection.isEmpty) _selectionSnapshot = _editionSnapshot;
        final anchor = _model.selectionAnchor;
        final shelf = [for (final e in _model.editions ?? const []) e.id];
        final from = anchor == null ? -1 : shelf.indexOf(anchor);
        final to = shelf.indexOf(editionId);
        if (_model.selectingThrough && from >= 0 && to >= 0) {
          // A range runs in shelf order, either way, over books only.
          final range = shelf.sublist(
            from < to ? from : to,
            (from < to ? to : from) + 1,
          );
          final chosen = <String>[
            for (final String id in range)
              if (!_model.series.containsKey(id) && !held.contains(id)) id,
          ];
          _choose(chosen);
          _emit(
            _model.copyWith(
              selection: <String>{...selection, ...chosen},
              selectionAnchor: editionId,
              selectingThrough: false,
            ),
          );
          break;
        }
        // A range may end on a held book; the book alone is not chosen.
        if (held.contains(editionId)) {
          if (_model.selectingThrough) {
            _emit(_model.copyWith(selectingThrough: false));
          }
          break;
        }
        final chosen = !selection.contains(editionId);
        if (chosen) _choose([editionId]);
        _emit(
          _model.copyWith(
            selection: chosen
                ? <String>{...selection, editionId}
                : (<String>{...selection}..remove(editionId)),
            selectionAnchor: chosen ? editionId : anchor,
            selectingThrough: false,
          ),
        );
      case LibrarySelectThroughRequested():
        if (_model.selection == null || _model.selectionAnchor == null) break;
        _emit(_model.copyWith(selectingThrough: !_model.selectingThrough));
      case LibrarySelectionCancelled():
        _chosenFiles.clear();
        _selectionSnapshot = null;
        _seriesPreparation?.cancel();
        if (_model.addingTo case final target?) {
          _showCollection(target);
          break;
        }
        _emit(
          _model.copyWith(
            selection: null,
            selectionAnchor: null,
            selectingThrough: false,
          ),
        );
      case LibrarySelectAllRequested():
        _selectAll();
      case _LibrarySelectAllLoaded(:final revision, :final books, :final error):
        if (!_closing &&
            revision == _adapterRevision &&
            identical(_model.selection, message.selection) &&
            message.shelf == _selectionShelf) {
          // A collection read under another page than the one shown would
          // mix its cards with those the reader sees: the page reads again
          // and the reader chooses on it.
          final stale =
              error == null &&
              message.snapshot != null &&
              message.snapshot != _editionSnapshot;
          if (stale) {
            _chosenFiles.clear();
            _selectionSnapshot = null;
            _emit(
              _model.copyWith(
                selection: <String>{},
                selectionAnchor: null,
                selectingThrough: false,
                error: _localizations().libraryCollectionChanged,
                failure: LibraryFailure.collection,
              ),
            );
            _load(preserveVisible: true);
          } else {
            // Add from library leaves out the books its collection holds.
            final chosen = {
              for (final MapEntry(:key, :value) in books.entries)
                if (_model.addingTo == null || !_model.holdsFiles(value))
                  key: value,
            };
            if (error == null) {
              _chosenFiles
                ..clear()
                ..addAll(chosen);
              _selectionSnapshot = message.snapshot;
            }
            _emit(
              _model.copyWith(
                selection: error == null
                    ? chosen.keys.toSet()
                    : _model.selection,
                selectingThrough: false,
                error: error,
                failure: error == null ? _model.failure : LibraryFailure.load,
              ),
            );
          }
        }
        dispatch(const _LibraryEffectFinished());
      case LibrarySeriesAddRequested(:final editionIds, :final files):
        final ids = editionIds ?? _model.selection?.toList() ?? const [];
        if (ids.isEmpty) break;
        final shown = files ?? _shownFiles(ids);
        _pickThenDecide(
          LibrarySeriesAddRequested(ids, shown),
          (changes, current, search) => SeriesPickerRequest(
            changes: changes,
            current: current,
            search: search,
            books: ids.length,
          ),
          (editions, pick, files, locations) => switch (pick) {
            (id: final String id, name: _) => editions.addToSeries(
              id,
              files,
              sourceLocations: locations,
            ),
            (id: _, name: final String name) => editions.createSeries(
              name,
              files,
            ),
            _ => Future<void>.value(),
          },
          books: ids,
          shown: shown,
        );
      case LibrarySeriesRemoveRequested(:final editionIds, :final files):
        final ids = editionIds ?? _model.selection?.toList() ?? const [];
        final series = _model.activeSeries;
        if (ids.isEmpty || series == null || _closing || _model.busy) break;
        final shown = files ?? _shownFiles(ids);
        final preparation = _seriesPreparation = CancellationToken();
        // The retry and the return to All books use the books it named.
        _decideSeries(LibrarySeriesRemoveRequested(ids, shown), (
          editions,
        ) async {
          final keys = await _seriesFileKeys(editions, ids, shown, preparation);
          preparation.throwIfCancelled();
          await editions.removeFromSeries(series.id, keys);
        }, cancellation: preparation);
      case LibrarySeriesSplitRequested(:final editionIds):
        final ids = editionIds ?? _model.selection?.toList() ?? const [];
        if (ids.isEmpty) break;
        _splitSeries(ids);
      // A Retry reads the digests of the files it names again, as the
      // split first did, and names the same files.
      case LibrarySeriesSplit(:final seriesId, :final groups):
        if (_closing || _model.busy) break;
        final preparation = _seriesPreparation = CancellationToken();
        _decideSeries(message, (editions) async {
          final locations = await _sourceLocations();
          await _readSourceDigests([
            for (final group in groups) ...group.files,
          ], preparation);
          // Cancellable until the write starts, not after.
          preparation.throwIfCancelled();
          if (identical(_seriesPreparation, preparation)) {
            _seriesPreparation = null;
          }
          await editions.splitSeries(
            seriesId,
            groups,
            sourceLocations: locations,
          );
        }, cancellation: preparation);
      case LibrarySeriesSplitCleared(:final series):
        _decideSeries(
          message,
          (editions) => editions.clearSeriesSplit(series.id),
        );
      case LibrarySeriesEditRequested(:final edition, :final files):
        _openSeriesEdit(edition, files);
      case _LibrarySeriesEditPrepared(:final revision, :final editionId):
        if (_closing || revision != _adapterRevision) break;
        _seriesEditEdition = editionId;
        _seriesEditShown = message.shown;
        _seriesEditFiles = message.files;
        _seriesEditChanged = false;
        _seriesEditDismissed = false;
        _seriesEditLateError = null;
        _readSeriesEdit();
      case LibraryGenreEditRequested(:final edition):
        _openGenreEdit(edition);
      case _LibraryGenreEditFinished(:final changed, :final error):
        if (!_closing) {
          if (error != null && _ownsAdapter(message.revision)) {
            _emit(
              _model.copyWith(error: error, failure: LibraryFailure.genres),
            );
          }
          // The shelf shows every correction written, also one before a
          // failure.
          if (changed) {
            _load(preserveVisible: true);
            _onSearchLibraryChanged?.call();
          }
        }
        dispatch(const _LibraryEffectFinished());
      case LibrarySeriesEditAssertionToggled(:final assertion):
        _correctSeriesEdit(
          (editions, _) => assertion.rejected
              ? editions.restoreAssertion(assertion)
              : editions.rejectAssertion(assertion),
        );
      case LibrarySeriesEditRemoveRequested(:final seriesId):
        _correctSeriesEdit(
          (editions, files) => editions.removeFromSeries(seriesId, files),
        );
      case LibrarySeriesEditOpenRequested(:final series):
        if (_model.seriesEdit != null) _seriesEditOpen = series;
      case _LibrarySeriesEditRead(:final revision, :final error):
        _activeEffects -= 1;
        if (!_closing &&
            revision == _seriesEditRevision &&
            _model.seriesEdit != null) {
          if (message.corrected) _seriesEditChanged = true;
          if (_seriesEditDismissed && error != null) {
            _seriesEditLateError = error;
          }
          _emit(
            _model.copyWith(
              seriesEdit: SeriesEditState(
                lines: message.lines ?? _model.seriesEdit!.lines,
                assertions: message.lines == null
                    ? _model.seriesEdit!.assertions
                    : message.assertions,
                error: error,
              ),
            ),
          );
        }
        _disposeBridgeIfIdle();
      case _LibrarySeriesEditDismissed():
        _seriesEditDismissed = true;
      case _LibrarySeriesEditClosed():
        _seriesEditRevision += 1;
        _seriesEditDismissed = false;
        _seriesEditEdition = null;
        _seriesEditShown = null;
        _seriesEditFiles = null;
        _seriesEditCancellation = null;
        _seriesEditPending = null;
        if (!_closing) _emit(_model.copyWith(seriesEdit: null));
      case _LibrarySeriesEditFinished(:final outcome):
        final changed = _seriesEditChanged;
        _seriesEditChanged = false;
        final late = _seriesEditLateError;
        _seriesEditLateError = null;
        final opening = _seriesEditOpen;
        _seriesEditOpen = null;
        final owned = !_closing && _ownsAdapter(message.revision);
        // A correction that failed after the dialog closed is the shelf's to
        // report, as is the effect's own failure.
        final error = (owned ? message.error : null) ?? late;
        if (!_closing && error != null) {
          // Retry reads the shelf again; no earlier decision is repeated.
          _failedSeriesDecision = null;
          _emit(_model.copyWith(error: error, failure: LibraryFailure.series));
        }
        if (owned &&
            outcome == SeriesEditOutcome.addToAnother &&
            error == null) {
          // It decides about the files the card showed, which it checks
          // again, and waits for anything holding the shelf, the reload
          // below included.
          _queuedSeriesAdd = LibrarySeriesAddRequested(
            [message.edition.id],
            {message.edition.id: message.files},
          );
        }
        final opens =
            owned &&
            outcome == SeriesEditOutcome.openSeries &&
            opening != null &&
            error == null;
        // It waits, as Add does, for anything holding the shelf.
        if (opens) _queuedSeriesOpen = opening;
        dispatch(const _LibraryEffectFinished());
        if (_closing) break;
        // A series page opened already reads the shelf with every
        // correction.
        if (opens && _queuedSeriesOpen == null) break;
        // The shelf shows every correction written, also after a cancel.
        if (changed) {
          if (_model.activeSeries != null) _leaveEmptySeries = true;
          _load(preserveVisible: true);
        }
      case LibrarySeriesMergeRequested(:final series):
        _pickThenDecide(
          message,
          (changes, current, search) => SeriesPickerRequest(
            changes: changes,
            current: current,
            search: search,
            merging: series.name,
          ),
          (editions, pick, _, _) => switch (pick) {
            (id: final String id, name: _) => editions.aliasSeries(
              series.id,
              id,
            ),
            _ => Future<void>.value(),
          },
          excluding: series.id,
        );
      case LibrarySeriesSearchRequested(:final query):
        final picker = _model.seriesPicker;
        if (picker == null || picker.query == query) break;
        _emit(
          _model.copyWith(
            seriesPicker: SeriesPickerState(query, choices: picker.choices),
          ),
        );
        _searchSeries(query);
      case _LibrarySeriesChoicesLoaded(:final query, :final choices):
        _activeEffects -= 1;
        if (!_closing &&
            message.revision == _seriesSearchRevision &&
            _model.seriesPicker != null) {
          _emit(
            _model.copyWith(
              seriesPicker: SeriesPickerState(
                query,
                choices: message.error == null ? choices : const [],
                failed: message.error != null,
              ),
            ),
          );
        }
        _disposeBridgeIfIdle();
      case _LibrarySeriesPickerClosed():
        _seriesSearchRevision += 1;
        if (!_closing) _emit(_model.copyWith(seriesPicker: null));
      case LibrarySourceFileOpened():
        _openSource(message.file);
      case _LibrarySourceFileAdmitted():
        if (!_closing && message.revision == _adapterRevision) {
          // Transfer to the reader before admission releases its busy effect,
          // so queued platform intake cannot steal the handoff.
          _openReader(message.book);
          if (message.editionId case final id?) {
            _admittedEdition = (id, message.book);
          }
        }
      case LibraryBookRemovalRequested():
        _requestRemoval(message.book);
      case LibraryBookKeepRequested():
        _keep(message.book);
      case _LibraryRemovalConfirmed():
        if (_closing) break;
        // The reference marks the card as removing once the removal is
        // confirmed and running; the mutation completion clears it again.
        _emit(_model.copyWith(removingBookId: message.book.bookId));
        _remove(message.book);
      case LibraryConnectionsRequested():
        _connections(message.start);
      case _LibraryDebounceElapsed():
        if (message.revision == _queryRevision) _load();
      case _LibrarySettingsLoaded():
        if (!_closing &&
            message.revision == _loadRevision &&
            _model.settings == null) {
          // A layout chosen while the settings loaded is the one kept, and
          // saved now that there are settings to save it with.
          final settings = message.settings.copyWith(
            libraryLayout: _layoutChosen ? _model.layout : null,
            libraryView: _viewChosen ? _model.view : null,
            groupSeries: _groupChosen ? _model.groupSeries : null,
          );
          _emit(
            _model.copyWith(
              settings: settings,
              layout: settings.libraryLayout,
              groupSeries: settings.groupSeries,
              // Only the production core keeps collections.
              view: _bridge is LibraryEditionsHost
                  ? settings.libraryView
                  : FlutterLibraryView.books,
            ),
          );
          if (settings != message.settings) _saveSettings();
        }
      case _LibraryDiscoveryProgressed():
        if (message.revision == _loadRevision &&
            _model.loading &&
            !(_discoveryCancellation?.isCancelled ?? true)) {
          _emit(_model.copyWith(discoveryProgress: message.progress));
        }
      case _LibraryProvisional():
        if (!_closing &&
            message.revision == _loadRevision &&
            !(_discoveryCancellation?.isCancelled ?? true)) {
          _invalidateSourceCovers(message.files);
          _emit(_model.copyWith(provisional: message.files));
        }
      case _LibraryLoaded():
        if (!message.cached) _releaseCancellation(message.cancellation);
        // A closed controller drains its effects but owns no model state: a
        // completion that arrives after disposal cannot write it.
        if (!_closing && message.revision == _loadRevision) {
          _editionSnapshot = message.editionSnapshot;
          _editionSort = message.editionSort;
          // Books chosen on a collection page belong to it: a page read
          // under another snapshot may show them otherwise, so the reader
          // chooses again on it.
          if (!message.cached &&
              !message.append &&
              _model.activeCollection != null &&
              _model.selection != null &&
              _selectionSnapshot != null &&
              message.editionSnapshot != _selectionSnapshot) {
            final chosen = _model.selection!.isNotEmpty;
            _chosenFiles.clear();
            _selectionSnapshot = null;
            _emit(
              _model.copyWith(
                selection: <String>{},
                selectionAnchor: null,
                selectingThrough: false,
                error: chosen
                    ? _localizations().libraryCollectionChanged
                    : _model.error,
                failure: chosen ? LibraryFailure.collection : _model.failure,
              ),
            );
          }
          _listings = message.append
              ? Map.unmodifiable({...message.listings, ..._listings})
              : message.listings;
          if (!message.cached && !message.append) _ungroupedSeries = null;
          if (!message.append) {
            _editionsStale = false;
            _displayedQuery = _model.query;
            _displayedFormat = _model.format;
            _displayedSort = message.sort;
            // A replacement load is a new collection: whatever offset stalled
            // before it is not this collection's.
            _stalledAppendOffset = null;
          } else if ((message.editions?.isEmpty ??
                  message.page.books.isEmpty) &&
              message.page.hasMore) {
            // The page claimed another page but added nothing, so the next
            // request would repeat this offset and return the same empty page.
            // Refusing the repeat bounds a malformed response instead of
            // looping on it.
            _stalledAppendOffset = _model.shelfLength;
          }
          _invalidateSourceCovers(message.sourceFiles);
          // The open series' header follows the core, as another series
          // joining it or a name given to it changes what it shows.
          final current = message.activeSeries;
          // An open series the shelf no longer shows, one that joined
          // another or that Hide 18+ hides, returns to All books.
          final gone =
              message.editions != null &&
              !message.cached &&
              !message.append &&
              _model.activeSeries != null &&
              current?.id != _model.activeSeries?.id;
          _emit(
            _model.copyWith(
              activeSeries:
                  current != null && current.id == _model.activeSeries?.id
                  ? current
                  : _model.activeSeries,
              // All books leaves no list, rather than one that may have
              // changed since; a collection's page keeps the grid's until it
              // returns, which reads it again.
              collections: message.append || message.openCollection != null
                  ? _model.collections
                  : message.collections,
              collectionBooks: message.append || message.openCollection != null
                  ? _model.collectionBooks
                  : Map.unmodifiable(message.collectionBooks),
              addingHeld: message.addingHeld ?? _model.addingHeld,
              // The open collection's header follows its name and count,
              // and the sort its page was read in unless the reader's
              // latest choice is still being saved.
              activeCollection: switch ((
                switch (message.openCollection) {
                  final open? when open.id == _model.activeCollection?.id =>
                    open,
                  _ => _model.activeCollection,
                },
                _collectionSortsSaving > 0
                    ? _model.activeCollection?.sort
                    : message.editionSort,
              )) {
                (final open?, final sort?) => open.withSort(sort),
                (final open, _) => open,
              },
              books: List.unmodifiable(
                message.append
                    ? [
                        ..._model.books,
                        ...message.page.books.map(_withoutCover),
                      ]
                    : message.page.books.map(_withoutCover).toList(),
              ),
              sourceFiles: List.unmodifiable(
                message.append && message.editions != null
                    ? [..._model.sourceFiles, ...message.sourceFiles]
                    : message.sourceFiles,
              ),
              editions: message.editions == null
                  ? null
                  : List<BookEdition>.unmodifiable(
                      message.append
                          ? [...?_model.editions, ...message.editions!]
                          : message.editions!,
                    ),
              series: Map.unmodifiable({
                if (message.append) ..._model.series,
                ...message.series,
              }),
              chapterPositions: Map.unmodifiable({
                if (message.append) ..._model.chapterPositions,
                ...message.chapterPositions,
              }),
              chapterUnits: Map.unmodifiable({
                if (message.append) ..._model.chapterUnits,
                ...message.chapterUnits,
              }),
              chapterAlternatives: Map.unmodifiable({
                if (message.append) ..._model.chapterAlternatives,
                ...message.chapterAlternatives,
              }),
              seriesLines: Map.unmodifiable({
                if (message.append) ..._model.seriesLines,
                ...message.seriesLines,
              }),
              newCards: Map.unmodifiable({
                if (message.append) ..._model.newCards,
                ...message.newCards,
              }),
              // A cached page's zero is not acted on until the authoritative
              // read, so it must not hide the chip of a filter left on.
              newCount:
                  message.cached && _model.newOnly && message.newCount == 0
                  ? null
                  : message.newCount,
              newLine: message.append ? _model.newLine : message.newLine,
              seriesGaps: message.append
                  ? _model.seriesGaps
                  : message.seriesGaps,
              seriesCandidates: message.append
                  ? _model.seriesCandidates
                  : _stableCandidates(
                      _model.seriesCandidates,
                      message.seriesCandidates,
                    ),
              // An order chosen while the settings loaded is the one kept.
              settings: (_model.settings ?? message.settings)?.copyWith(
                librarySort: message.sort,
              ),
              sort: message.sort,
              seriesHidden: message.append
                  ? _model.seriesHidden
                  : (message.editions?.isEmpty ?? false) &&
                        (message.page.bookCount ?? 0) > 0 &&
                        _model.query.isEmpty &&
                        _model.format == null &&
                        // A New shelf whose New books fold into hidden
                        // series offers the same way back.
                        (!_model.newOnly ||
                            (message.newCount ?? _model.newCount) > 0) &&
                        _model.activeCollection == null &&
                        _model.activeSeries == null &&
                        _model.addingTo == null &&
                        _model.groupSeries &&
                        ((_model.settings ?? message.settings)
                                ?.hideAdultBooks ??
                            false),
              bookCount: message.page.bookCount == null
                  ? null
                  : message.page.bookCount! +
                        (message.editions == null
                            ? message.sourceFiles.length
                            : 0),
              continueReading: switch (message.page.continueReading) {
                final book? => _withoutCover(book),
                null => null,
              },
              continueReadingNotes: message.page.continueReadingNotes,
              loaded: true,
              loading: message.cached,
              showingScanShelf: message.cached,
              provisional: const [],
              loadingMore: false,
              discoveryProgress: null,
              loadError: message.discoveryError,
              sourceWarning: message.sourceWarning,
              sourcesRequireReconnect: message.sourcesRequireReconnect,
              pagingFailed: false,
              hasMore: message.page.hasMore,
            ),
          );
          // A fresh read of what Add from library's collection holds drops
          // the chosen books it holds now, on the page or past it: they
          // can no longer be unchosen, and the add would not add them.
          final selection = _model.selection;
          if (message.addingHeld != null &&
              _model.addingTo != null &&
              selection != null) {
            final shelf = {
              for (final edition in _model.editions ?? const <BookEdition>[])
                edition.id: edition,
            };
            // A chosen book is held when the files it was chosen by are, or
            // when its card as read now is; the add still names the files
            // it was chosen by.
            bool held(String id) {
              final chosen = _chosenFiles[id];
              final edition = shelf[id];
              return (chosen != null && _model.holdsFiles(chosen)) ||
                  (edition != null && _model.holds(edition));
            }

            final dropped = {
              for (final id in selection)
                if (held(id)) id,
            };
            if (dropped.isNotEmpty) {
              _chosenFiles.removeWhere((id, _) => dropped.contains(id));
              final anchor = dropped.contains(_model.selectionAnchor)
                  ? null
                  : _model.selectionAnchor;
              _emit(
                _model.copyWith(
                  selection: selection.difference(dropped),
                  selectionAnchor: anchor,
                  selectingThrough: anchor != null && _model.selectingThrough,
                ),
              );
            }
          }
          // An order chosen before the saved settings arrived is saved now
          // that there are settings to save it with.
          if (message.settings case final loaded?
              when loaded.librarySort != message.sort) {
            _saveSettings();
          }
          if (!message.cached) {
            _previewSources(_model.sourceFiles, background: true);
          }
          // A series page a decision emptied returns to All books; its
          // count ignores the filter.
          // A series _Edit series_ left for goes there instead, once nothing
          // holds the shelf.
          if (gone) {
            _leaveEmptySeries = false;
            _leaveEmptyPage();
          } else if (!message.cached && !message.append && _leaveEmptySeries) {
            _leaveEmptySeries = false;
            if (_model.activeSeries != null && message.page.bookCount == 0) {
              _leaveEmptyPage();
            }
          }
          // With nothing New any more the New filter turns off and the
          // shelf returns (RFD 29).
          if (!gone &&
              !message.cached &&
              _model.newOnly &&
              message.newCount == 0) {
            _emit(_model.copyWith(newOnly: false, hasMore: false));
            _loadRevision += 1;
            _load();
          }
        }
      case _LibraryCollectionMissing():
        _releaseCancellation(message.cancellation);
        if (!_closing &&
            message.revision == _loadRevision &&
            (_model.activeCollection != null || _model.addingTo != null)) {
          _showCollection(null);
        }
      case _LibraryFailed():
        _releaseCancellation(message.cancellation);
        if (!_closing && message.revision == _loadRevision) {
          _emit(
            _model.copyWith(
              loading: false,
              provisional: const [],
              showingScanShelf: false,
              loadingMore: false,
              discoveryProgress: null,
              loadError: message.error,
              // A failed first page leaves the page state unknown; a failed
              // append does not, so its next page stays advertised until the
              // failure is retried — by the paging row's alert, in place.
              pagingFailed: message.append,
              hasMore: message.append ? _model.hasMore : false,
            ),
          );
        }
      case _LibraryMutationCompleted():
        if (message.cancellation case final cancellation?) {
          _releaseCancellation(cancellation);
        }
        if (_closing) break;
        if (message.notice case final notice?) _reportNotice(notice);
        if (message.error case final error?) {
          _emit(
            _model.copyWith(
              error: error,
              failure: message.failure,
              removingBookId: null,
            ),
          );
          if (message.refresh) _load();
        } else {
          if (message.removedBookId case final id?) _onBookRemoved?.call(id);
          _emit(
            _model.copyWith(
              error: null,
              failure: LibraryFailure.none,
              managedFileDeletionPending:
                  _model.managedFileDeletionPending ||
                  message.managedFileDeletionPending,
              // A completed mutation ends any pending removal state; only a
              // removal sets it, and a removal cannot run beside another
              // mutation because both take the busy flag.
              removingBookId: null,
            ),
          );
          if (message.failure == LibraryFailure.import ||
              message.failure == LibraryFailure.removal) {
            _load();
          }
          // Hand off before the import releases its busy effect, as a source
          // admission does, so queued intake cannot take the reader first.
          if (message.open case final book?) _openReader(book);
        }
      case _LibraryImportEnded():
        if (_closing) break;
        _emit(_model.copyWith(importing: false));
      case LibraryManagedDeletionNoticeDismissed():
        _emit(_model.copyWith(managedFileDeletionPending: false));
      case _LibraryBookUnlocked():
        if (!_ownsAdapter(message.revision)) break;
        // Unlocking commits publication facts before the reader opens. The
        // shell may keep that reader alive while showing the shelf again.
        final id = message.bookId;
        if (_coverRequests.remove(id) case final request?) {
          _bridge.cancel(id: request);
        }
        _coverFailures.remove(id);
        if (_coverCache.remove(id) case final cover?) {
          _coverCacheBytes -= cover.length;
          _evictCover(cover);
        }
        _publishCovers();
        _emit(_model.copyWith(coverRevision: _model.coverRevision + 1));
        _load();
      case _LibraryReaderDismissed():
        if (_ownsAdapter(message.revision)) {
          _emit(_model.copyWith(savingReader: true));
        }
      case _LibraryReaderClosed():
        _readerActive = false;
        if (message.finishAdmission) {
          _activeEffects -= 1;
          _activeBusyEffects -= 1;
          if (!_closing) _emit(_model.copyWith(busy: _activeBusyEffects > 0));
          _disposeBridgeIfIdle();
        }
        if (_closing) break;
        // A cancelled or superseded close refresh can leave the old page on
        // screen. It must not restore preferences changed by the reader.
        _editionsStale = true;
        if (message.error case final error?) {
          // The reader's failure is its own; the refresh after it retries.
          _emit(_model.copyWith(error: error, failure: LibraryFailure.load));
        }
        if (message.next case final next?) {
          dispatch(next);
        } else {
          _load();
        }
      case _LibraryEffectFinished():
        _activeEffects -= 1;
        _activeBusyEffects -= 1;
        if (message.loading) _activeLoadEffects -= 1;
        if (!_closing) {
          _emit(
            _model.copyWith(
              busy: _activeBusyEffects > 0,
              savingReader: _model.savingReader && _activeBusyEffects > 0,
            ),
          );
          if (_queuedSeriesAdd case final add? when !_model.busy) {
            _queuedSeriesAdd = null;
            dispatch(add);
          }
          if (_queuedSeriesOpen case final series? when !_model.busy) {
            _queuedSeriesOpen = null;
            if (_model.activeSeries?.id != series.id) _showSeries(series);
          }
        }
        _disposeBridgeIfIdle();
      case _LibraryCoverLoaded():
        _releaseCancellation(message.cancellation);
        if (!_closing &&
            _coverRequests[message.bookId] == message.cancellation) {
          _cacheCover(message.bookId, message.cover);
        }
      case _LibraryCoverFailed():
        _releaseCancellation(message.cancellation);
        if (_coverRequests[message.bookId] == message.cancellation) {
          _coverFailures.add(message.bookId);
        }
      case _LibraryCoverEffectFinished():
        if (_coverRequests[message.bookId] == message.cancellation) {
          _coverRequests.remove(message.bookId);
        }
        _activeEffects -= 1;
        if (!_closing) _emit(_model);
        _disposeBridgeIfIdle();
      case _LibrarySourceCoverLoaded():
        if (!_closing &&
            _sourceCoverVersions[message.locator] == message.version) {
          _cacheCover(message.locator, message.cover);
        }
      case _LibrarySourceCoverFailed():
        if (_sourceCoverVersions[message.locator] == message.version) {
          _coverFailures.add(message.locator);
        }
      case _LibrarySourceCoverEffectFinished():
        _sourceCoverRequests.remove(message.locator);
        _activeEffects -= 1;
        if (!_closing) _emit(_model);
        _disposeBridgeIfIdle();
      case _LibrarySourcePreviewAttempted(:final file):
        if (!_closing && message.pass == _previewPass) {
          _previewAttempts.add((
            file.locator,
            file.entry.size,
            file.entry.revision,
          ));
        }
      case _LibrarySourcePreviewed(:final file):
        if (_closing || message.pass != _previewPass) break;
        _invalidateSourceCovers([file]);
        // A pending comic cover belongs to the reconciled shelf, not the
        // provisional chapter card that happened to receive its metadata.
        if (_bridge is LibraryEditionsHost &&
            file.preview?.coverPending == true) {
          break;
        }
        // A cover asked for before the file was read was not there yet.
        _coverFailures.remove(file.locator);
        if (_coverCache.remove(file.locator) case final stale?) {
          _coverCacheBytes -= stale.length;
          _evictCover(stale);
          _publishCovers();
        }
        // The card keeps its place: the shelf is sorted again on its next
        // load, not while it is being looked at.
        _emit(
          _model.copyWith(
            sourceFiles: List.unmodifiable([
              for (final known in _model.sourceFiles)
                known.locator == file.locator &&
                        known.entry.size == file.entry.size &&
                        known.entry.revision == file.entry.revision
                    ? file
                    : known,
            ]),
          ),
        );
      case _LibrarySourcePreviewsFinished():
        _activeEffects -= 1;
        if (!_closing && message.pass == _previewPass) {
          _backgroundPreviewAfter = message.after;
          _backgroundPreviewsFinished = message.catalogFinished;
          if (message.changed && _bridge is LibraryEditionsHost) {
            _pendingPreviewRefresh = message.pass;
          }
        }
        _disposeBridgeIfIdle();
      case _LibraryCleanupStatusChanged():
        if (_closing) break;
        if (message.revision == _cleanupRevision) {
          _emit(_model.copyWith(providerCleanupPending: message.pending));
        }
    }
    // A visible shelf can receive Read while the dismissed reader still owns
    // its saves. Keep the last explicit choice, but never overlap readers or
    // let it bypass a mutation's busy effect.
    if (_pendingRead case final read?
        when !_closing &&
            !_readerActive &&
            (!_model.busy || _model.scanReadEnabled)) {
      _pendingRead = null;
      dispatch(read);
    }
    _importOpenedDocuments();
    // A picker or mutation may still own busy when previews finish. Keep the
    // continuation until idle, unless a newer load/reader cancelled its pass.
    if ((_pendingPreviewRefresh == _previewPass || _pendingSeriesRefresh) &&
        !_closing &&
        !_readerActive &&
        !_model.busy &&
        !_model.loading) {
      _pendingPreviewRefresh = null;
      _load(preserveVisible: true);
    }
  }

  /// Intake is controller-owned work, not widget state. A reader or a load
  /// holds the busy effect; retain arrivals until that effect has drained.
  void _importOpenedDocuments() {
    if (_closing || !_model.loaded || _model.busy || _openedPaths.isEmpty) {
      return;
    }
    final paths = List<String>.unmodifiable(
      _openedPaths.take(maxSelectedImportPaths),
    );
    _openedPaths.removeAll(paths);
    _import(
      LibraryImportSelection(
        paths: paths,
        managed: true,
        handed: true,
        names: [
          for (final path in paths)
            _openedDocuments!.nameOf(path) ?? path.split('/').last,
        ],
        cleanup: () => _openedDocuments!.discard(paths),
        openSingleBook: true,
      ),
    );
  }

  void _beginEffect({bool importing = false, bool loading = false}) {
    _activeEffects += 1;
    _activeBusyEffects += 1;
    if (loading) _activeLoadEffects += 1;
    // Another effect may start while an import is still in flight (a search
    // change loads during one), so starting an effect never clears the import
    // state it did not start.
    _emit(
      _model.copyWith(busy: true, importing: _model.importing || importing),
    );
  }

  void _retryCleanup() {
    final revision = ++_cleanupRevision;
    unawaited(() async {
      bool pending;
      try {
        pending = await _retryProviderCleanup();
      } catch (_) {
        pending = true;
      }
      dispatch(_LibraryCleanupStatusChanged(pending, revision));
    }());
  }

  void _loadCover(int bookId) {
    if (!_canLoadCover(bookId)) return;
    late final BigInt cancellation;
    try {
      cancellation = _bridge.createCancellation();
    } catch (_) {
      return;
    }
    _cancellations.add(cancellation);
    _coverRequests[bookId] = cancellation;
    _activeEffects += 1;
    unawaited(() async {
      try {
        final cover = await _records.libraryCover(
          bookId: bookId,
          cancellationId: cancellation,
        );
        dispatch(_LibraryCoverLoaded(bookId, cover, cancellation));
      } catch (_) {
        dispatch(_LibraryCoverFailed(bookId, cancellation));
      } finally {
        dispatch(_LibraryCoverEffectFinished(bookId, cancellation));
      }
    }());
  }

  bool _canLoadCover(int bookId) =>
      !_closing &&
      !_coverRequests.containsKey(bookId) &&
      !_coverCache.containsKey(bookId) &&
      !_coverFailures.contains(bookId) &&
      _coverRequests.length + _sourceCoverRequests.length < _coverLoadLimit;

  bool _canLoadSourceCover(BookLocator locator) =>
      !_closing &&
      _bridge is LibraryFoldersHost &&
      !_sourceCoverRequests.contains(locator) &&
      !_coverCache.containsKey(locator) &&
      !_coverFailures.contains(locator) &&
      _coverRequests.length + _sourceCoverRequests.length < _coverLoadLimit;

  void _loadSourceCover(BookLocator locator) {
    if (!_canLoadSourceCover(locator)) return;
    final folders = (_bridge as LibraryFoldersHost).folders;
    final file = [
      ..._model.provisional,
      ..._model.sourceFiles,
    ].where((file) => file.locator == locator).firstOrNull;
    final version = (file?.entry.size, file?.entry.revision);
    _sourceCoverVersions[locator] = version;
    _sourceCoverRequests.add(locator);
    _activeEffects += 1;
    unawaited(() async {
      try {
        final cover = await folders.sourceCover(locator, file: file);
        dispatch(_LibrarySourceCoverLoaded(locator, version, cover));
      } catch (_) {
        dispatch(_LibrarySourceCoverFailed(locator, version));
      } finally {
        dispatch(_LibrarySourceCoverEffectFinished(locator));
      }
    }());
  }

  void _invalidateSourceCovers(List<LibrarySourceFile> files) {
    var changed = false;
    for (final file in files) {
      final locator = file.locator;
      final version = _sourceCoverVersions[locator];
      if (version == null ||
          version == (file.entry.size, file.entry.revision)) {
        continue;
      }
      _sourceCoverVersions.remove(locator);
      _coverFailures.remove(locator);
      if (_coverCache.remove(locator) case final stale?) {
        _coverCacheBytes -= stale.length;
        _evictCover(stale);
        changed = true;
      }
    }
    if (changed) _publishCovers();
  }

  /// Keeps [cover] for [key], a book id or an unopened file's locator, within
  /// the cache's bounds, and publishes the covers.
  void _cacheCover(Object key, Uint8List? loaded) {
    _coverFailures.remove(key);
    final cover = loaded ?? Uint8List(0);
    final previous = _coverCache.remove(key);
    _coverCacheBytes -= previous?.length ?? 0;
    _coverCache[key] = cover;
    _coverCacheBytes += cover.length;
    while ((_coverCacheBytes > _coverCacheByteLimit ||
            _coverCache.length > _coverCacheEntryLimit) &&
        _coverCache.isNotEmpty) {
      final oldest = _coverCache.keys.first;
      final removed = _coverCache.remove(oldest)!;
      if (oldest is BookLocator) _sourceCoverVersions.remove(oldest);
      _coverCacheBytes -= removed.length;
      _evictCover(removed);
    }
    _publishCovers();
  }

  void _publishCovers() {
    _emit(
      _model.copyWith(
        covers: Map.unmodifiable({
          for (final MapEntry(:key, :value) in _coverCache.entries)
            if (key is int) key: value,
        }),
        sourceCovers: Map.unmodifiable({
          for (final MapEntry(:key, :value) in _coverCache.entries)
            if (key is BookLocator) key: value,
        }),
      ),
    );
  }

  /// Reads unopened files in the background only while the shelf is in use.
  /// Cancelling the pass also cancels its ranged I/O, releasing PDFium's
  /// worker if it is waiting for cloud bytes. A native call already executing
  /// finishes cooperatively; no further previews are admitted while reading.
  void _previewSources(
    List<LibrarySourceFile> files, {
    bool background = false,
  }) {
    _previewCancellation?.cancel();
    _previewCancellation = null;
    _pendingPreviewRefresh = null;
    final pass = ++_previewPass;
    final host = _bridge;
    if (_closing ||
        _readerActive ||
        host is! LibraryFoldersHost ||
        (!files.any((file) => file.previewable) &&
            (!background || _backgroundPreviewsFinished))) {
      return;
    }
    final folders = (host as LibraryFoldersHost).folders;
    final cancellation = _previewCancellation = CancellationToken();
    var changed = false;
    var after = _backgroundPreviewAfter;
    var finished = _backgroundPreviewsFinished;
    final retained = {
      for (final file in files)
        (file.locator, file.entry.size, file.entry.revision),
    };
    _previewAttempts.retainWhere(retained.contains);
    final attempted = {..._previewAttempts};
    _activeEffects += 1;
    unawaited(() async {
      try {
        bool shouldPreview(LibrarySourceFile file) => !attempted.contains((
          file.locator,
          file.entry.size,
          file.entry.revision,
        ));

        void onAttempted(LibrarySourceFile file) {
          final key = (file.locator, file.entry.size, file.entry.revision);
          if (retained.contains(key)) {
            attempted.add(key);
            dispatch(_LibrarySourcePreviewAttempted(pass, file));
          }
        }

        void previewed(LibrarySourceFile file) {
          changed = true;
          dispatch(_LibrarySourcePreviewed(pass, file));
        }

        await folders.previewSourceFiles(
          files,
          cancellation: cancellation,
          onPreviewed: previewed,
          shouldPreview: shouldPreview,
          onAttempted: onAttempted,
        );
        // Publish visible changes first. Subsequent passes discover off-page
        // metadata in bounded batches and refresh the active query after each.
        while (!changed && background && !finished) {
          final last = await folders.previewCatalogBatch(
            after: after,
            onPreviewed: previewed,
            shouldPreview: shouldPreview,
            onAttempted: onAttempted,
            cancellation: cancellation,
          );
          if (last == null) {
            finished = true;
          } else {
            after = last;
          }
        }
      } catch (_) {
        // A preview is optional: the shelf keeps the generated covers.
      } finally {
        dispatch(
          _LibrarySourcePreviewsFinished(pass, changed, after, finished),
        );
      }
    }());
  }

  FlutterLibraryBook _withoutCover(FlutterLibraryBook book) =>
      FlutterLibraryBook(
        bookId: book.bookId,
        title: book.title,
        author: book.author,
        format: book.format,
        pathKey: book.pathKey,
        managed: book.managed,
        cover: null,
        progress: book.progress,
        dateAdded: book.dateAdded,
        lastRead: book.lastRead,
        unavailable: book.unavailable,
        located: book.located,
        keptOnDevice: book.keptOnDevice,
        protection: book.protection,
      );

  void _load({
    bool append = false,
    bool refreshSources = false,
    bool preserveVisible = false,
  }) {
    if (_closing) return;
    if (refreshSources) {
      _backgroundPreviewAfter = null;
      _backgroundPreviewsFinished = false;
      _previewAttempts.clear();
    }
    for (final cancellation in _loadCancellations) {
      _bridge.cancel(id: cancellation);
    }
    final revision = ++_loadRevision;
    final query = _model.query;
    final format = _model.format;
    final newOnly = _model.newOnly;
    final sort = _model.sort;
    final activeSeries = _model.activeSeries;
    final activeCollection = _model.activeCollection;
    final addingTo = _model.addingTo;
    final view = _model.view;
    final viewChosen = _viewChosen;
    final groupSeries = _model.groupSeries;
    final groupChosen = _groupChosen;
    // The rows on screen stay in the core's bounded window while eligible,
    // and a series just ungrouped is offered again on the All books it
    // returns to. A cached publication of this load replaces them below.
    var offeredSeries = {
      ?_ungroupedSeries,
      for (final candidate in _model.seriesCandidates) candidate.id,
    }.take(seriesCandidateLimit).toList();
    final sortChosen = _sortChosen;
    final offset = append ? _model.shelfLength : 0;
    final visibleCount = preserveVisible && _model.shelfLength > libraryPageSize
        ? _model.shelfLength
        : libraryPageSize;
    late final BigInt cancellation;
    try {
      cancellation = _bridge.createCancellation();
    } catch (error) {
      // A load that cannot even start still ends the skeleton: this is the
      // newest load, so nothing else owns the flags.
      _emit(
        _model.copyWith(
          loading: false,
          loadingMore: false,
          discoveryProgress: null,
          loadError: safeError(error, _localizations()),
          // A first page that cannot start leaves the collection's length
          // unknown; an append keeps the next page it was advertising.
          pagingFailed: append,
          hasMore: append ? _model.hasMore : false,
        ),
      );
      return;
    }
    _cancellations.add(cancellation);
    _foregroundCancellations.add(cancellation);
    _loadCancellations.add(cancellation);
    if (!append) _pendingSeriesRefresh = false;
    _beginEffect(loading: true);
    // Regrouping loaded previews must not unmount the scrolled shelf.
    _emit(
      _model.copyWith(
        loading: true,
        provisional: const [],
        showingScanShelf: false,
        loadingMore: append || preserveVisible,
        discoveryProgress: null,
      ),
    );
    _discoveryCancellation?.cancel();
    // A rescan can change the files; the next load starts a new pass.
    _previewSources(const []);
    final discovery = _discoveryCancellation = CancellationToken();
    unawaited(() async {
      try {
        final settings = _model.settings == null
            ? await _records.loadReaderSettings(cancellationId: cancellation)
            : null;
        if (settings != null) {
          dispatch(_LibrarySettingsLoaded(revision, settings));
        }
        // The first page lists the shelf in its saved order, unless an order
        // was chosen before the settings arrived.
        final pageSort = settings != null && !sortChosen
            ? settings.librarySort
            : sort;
        final pageGroups = settings != null && !groupChosen
            ? settings.groupSeries
            : groupSeries;
        final host = _bridge;
        var sourceFiles = <LibrarySourceFile>[];
        var sourceLocations = <String>[];
        String? discoveryError;
        String? sourceWarning;
        var sourcesRequireReconnect = false;
        bool matches(LibrarySourceFile f) =>
            (format == null || f.format?.name == format.name) &&
            (f.title.toLowerCase().contains(query.toLowerCase()) ||
                (f.author?.toLowerCase().contains(query.toLowerCase()) ??
                    false));
        Future<void> publishPage(
          List<LibrarySourceFile> files, {
          bool cached = false,
        }) async {
          var sourceFiles = files
              .where((f) => host is LibraryEditionsHost || matches(f))
              .toList();
          sourceFiles.sort(
            (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
          );
          var page = host is ApplicationBridge
              ? activeSeries == null &&
                        activeCollection == null &&
                        addingTo == null
                    ? await host.editionHero(cancellation)
                    : const FlutterLibraryPage(books: [], hasMore: false)
              : await _records.libraryPage(
                  query: query,
                  format: format,
                  sort: pageSort,
                  limit: libraryPageSize,
                  offset: offset,
                  cancellationId: cancellation,
                );
          List<BookEdition>? editions;
          final series = <String, SeriesSummary>{};
          final chapterPositions = <String, List<String>>{};
          final chapterUnits = <String, SeriesUnit>{};
          final chapterAlternatives = <String, List<SeriesPosition>>{};
          final seriesLines = <String, SeriesLine>{};
          final newCards = <String, int>{};
          int? newCount;
          LibraryNewLine? newLine;
          var seriesGaps = const <SeriesUnit, SeriesGaps>{};
          var seriesCandidates = const <SeriesCandidate>[];
          String? editionSnapshot;
          CollectionSort? editionSort;
          var listings = const <String, int>{};
          var appendPage = append;
          SeriesSummary? currentSeries;
          List<CollectionSummary>? collections;
          CollectionSummary? openCollection;
          Set<String>? addingHeld;
          final collectionBooks = <int, FlutterLibraryBook>{};
          if (host is LibraryEditionsHost) {
            discovery.throwIfCancelled();
            final editionsHost = host as LibraryEditionsHost;
            // The list is read only while Collections shows it; a
            // collection's page reads only its own name and count. A view
            // chosen before the settings arrived outranks the saved one.
            final showing = settings != null && !viewChosen
                ? settings.libraryView
                : view;
            if (!append && activeCollection != null) {
              openCollection = await editionsHost.editions.collection(
                activeCollection.id,
                sourceLocations: sourceLocations,
                hideAdult: await editionsHost.hideAdultBooks(),
              );
              if (openCollection == null) throw _collectionNotFound;
              discovery.throwIfCancelled();
            } else if (!append && addingTo != null) {
              // Add from library marks the books its collection holds.
              addingHeld = await editionsHost.editions.collectionFiles(
                addingTo.id,
              );
              discovery.throwIfCancelled();
            } else if (!append && showing == FlutterLibraryView.collections) {
              collections = await editionsHost.editions.collections(
                sourceLocations: sourceLocations,
                query: query,
                hideAdult: await editionsHost.hideAdultBooks(),
              );
              for (final collection in collections) {
                for (final edition in collection.covers) {
                  if (edition.coverFile.book case final book?) {
                    collectionBooks[book.id] = editionsHost.editionBook(book);
                  }
                }
              }
              discovery.throwIfCancelled();
            }
            late EditionPage grouped;
            var pageOffset = offset;
            var wanted = visibleCount;
            for (var attempt = 0; ; attempt++) {
              editions = <BookEdition>[];
              series.clear();
              chapterPositions.clear();
              chapterUnits.clear();
              chapterAlternatives.clear();
              seriesLines.clear();
              newCards.clear();
              editionSnapshot = null;
              editionSort = null;
              Map<String, int>? attemptListings;
              var changed = false;
              do {
                grouped = activeCollection != null
                    ? await editionsHost.collectionPage(
                        activeCollection.id,
                        sourceLocations: sourceLocations,
                        query: query,
                        format: format,
                        limit: libraryPageSize,
                        offset: pageOffset + editions.length,
                        cancellationId: cancellation,
                      )
                    : await editionsHost.editionPage(
                        sourceLocations: sourceLocations,
                        query: query,
                        format: format,
                        sort: LibrarySort.values.byName(pageSort.name),
                        // Add from library chooses among every book.
                        groupSeries: addingTo == null && pageGroups,
                        offerSeries: addingTo == null,
                        seriesId: activeSeries?.id,
                        offeredSeries: offeredSeries,
                        newOnly: newOnly,
                        limit: libraryPageSize,
                        offset: pageOffset + editions.length,
                        cancellationId: cancellation,
                      );
                discovery.throwIfCancelled();
                // A collection's pages also continue only in one sort.
                changed =
                    (appendPage &&
                        (grouped.snapshot != _editionSnapshot ||
                            grouped.collectionSort != _editionSort)) ||
                    (editions.isNotEmpty &&
                        (grouped.snapshot != editionSnapshot ||
                            grouped.collectionSort != editionSort));
                if (changed) break;
                editionSnapshot = grouped.snapshot;
                editionSort = grouped.collectionSort;
                attemptListings ??= grouped.listings;
                listings = attemptListings;
                if (pageOffset + editions.length == 0) {
                  seriesCandidates = grouped.seriesCandidates;
                  seriesGaps = grouped.seriesGaps;
                  newLine = activeCollection == null && newOnly
                      ? (
                          matching: grouped.newMatching,
                          arrivals: grouped.newArrivals,
                          sources: const <LibraryConnection>[],
                        )
                      : null;
                }
                currentSeries = grouped.activeSeries;
                editions.addAll(grouped.editions);
                series.addAll(grouped.series);
                chapterPositions.addAll(grouped.chapterPositions);
                chapterUnits.addAll(grouped.chapterUnits);
                chapterAlternatives.addAll(grouped.chapterAlternatives);
                seriesLines.addAll(grouped.seriesLines);
                newCards.addAll(grouped.newCards);
                newCount = grouped.newCount ?? newCount;
              } while (grouped.hasMore &&
                  grouped.editions.isNotEmpty &&
                  editions.length < wanted);
              if (!changed) break;
              if (attempt == 2) {
                throw EditionAdmissionConflict.sourceChanged;
              }
              // OFFSET is meaningful only within one snapshot. Replace the
              // loaded prefix and next page together after previews reorder it.
              appendPage = false;
              pageOffset = 0;
              wanted = append ? offset + libraryPageSize : visibleCount;
            }
            if (host is LibraryFoldersHost) {
              final keys = {
                for (final edition in editions)
                  for (final file in edition.files) file.key,
              };
              sourceFiles =
                  (await (host as LibraryFoldersHost).folders.sourceFiles([
                        for (final edition in editions)
                          for (final file in edition.files) ?file.locator,
                      ]))
                      .where(
                        (file) => keys.contains(
                          sourceEditionKey(
                            file.locator,
                            file.entry.size,
                            file.entry.revision,
                          ),
                        ),
                      )
                      .toList();
              discovery.throwIfCancelled();
            }
            page = FlutterLibraryPage(
              books: [
                for (final e in editions)
                  for (final f in e.files)
                    if (f.book case final book?)
                      (host as LibraryEditionsHost).editionBook(book),
              ],
              hasMore: grouped.hasMore,
              bookCount: grouped.bookCount,
              continueReading:
                  activeSeries == null &&
                      activeCollection == null &&
                      addingTo == null
                  ? page.continueReading
                  : null,
              continueReadingNotes:
                  activeSeries == null &&
                      activeCollection == null &&
                      addingTo == null
                  ? page.continueReadingNotes
                  : null,
            );
          }
          // The line above the New shelf names the connections the New
          // books came from, as the reader named them.
          if (newLine case (:final matching, :final arrivals, sources: _)
              when arrivals.isNotEmpty && host is LibraryFoldersHost) {
            newLine = (
              matching: matching,
              arrivals: arrivals,
              sources: await (host as LibraryFoldersHost).folders
                  .sourceConnections(),
            );
          }
          discovery.throwIfCancelled();
          dispatch(
            _LibraryLoaded(
              revision,
              page,
              settings,
              appendPage,
              cancellation,
              pageSort,
              List.unmodifiable(sourceFiles),
              cached: cached,
              editions: editions,
              series: series,
              chapterPositions: chapterPositions,
              chapterUnits: chapterUnits,
              chapterAlternatives: chapterAlternatives,
              seriesLines: seriesLines,
              newCards: newCards,
              newCount: newCount,
              newLine: newLine,
              seriesGaps: seriesGaps,
              seriesCandidates: seriesCandidates,
              editionSnapshot: editionSnapshot,
              editionSort: editionSort,
              listings: listings,
              discoveryError: discoveryError,
              sourceWarning: sourceWarning,
              sourcesRequireReconnect: sourcesRequireReconnect,
              activeSeries: currentSeries,
              collections: collections,
              collectionBooks: collectionBooks,
              openCollection: openCollection,
              addingHeld: addingHeld,
            ),
          );
          // The stable merge reorders these rows without changing which are
          // shown, so they are the rows the next publication keeps.
          if (!appendPage && host is LibraryEditionsHost) {
            offeredSeries = [for (final c in seriesCandidates) c.id];
          }
        }

        if (host is LibraryFoldersHost) {
          final folders = (host as LibraryFoldersHost).folders;
          final provisional = <BookLocator, LibrarySourceFile>{};
          // A first-scan row has not met the shelf's audience filter (RFD
          // 25), so with Hide 18+ on the filtered edition page shows files.
          final withhold =
              host is LibraryEditionsHost &&
              await (host as LibraryEditionsHost).hideAdultBooks();
          try {
            void batch(
              String id,
              List<String> changed,
              List<LibrarySourceFile> files,
            ) {
              if (changed.isEmpty) {
                provisional.removeWhere((key, _) => key.locationId == id);
              } else {
                for (final key in changed) {
                  provisional.remove((locationId: id, key: key));
                }
                for (final f in files.where(matches)) {
                  if (!withhold && provisional.length < libraryPageSize) {
                    provisional[f.locator] = f;
                  }
                }
              }
              dispatch(
                _LibraryProvisional(
                  revision,
                  List.unmodifiable(provisional.values),
                ),
              );
            }

            void progress(LibraryDiscoveryProgress value) =>
                dispatch(_LibraryDiscoveryProgressed(revision, value));
            if (host is LibraryEditionsHost) {
              sourceLocations = await folders.discoverLocations(
                refresh: refreshSources,
                cancellation: discovery,
                onCached: append
                    ? null
                    : (locations) async {
                        sourceLocations = locations;
                        await publishPage(const [], cached: true);
                      },
                // Add from library chooses among editions; a provisional row
                // opens a reader instead.
                // Provisional rows are unfiltered; the New shelf waits for
                // the classified editions.
                onBatch:
                    append ||
                        activeCollection != null ||
                        addingTo != null ||
                        newOnly
                    ? null
                    : batch,
                onProgress: progress,
              );
            } else {
              sourceFiles = await folders.discover(
                refresh: refreshSources,
                cancellation: discovery,
                onCached: append
                    ? null
                    : (files) async {
                        sourceFiles = files;
                        await publishPage(files, cached: true);
                      },
                // Add from library chooses among editions; a provisional row
                // opens a reader instead.
                // Provisional rows are unfiltered; the New shelf waits for
                // the classified editions.
                onBatch:
                    append ||
                        activeCollection != null ||
                        addingTo != null ||
                        newOnly
                    ? null
                    : batch,
                onProgress: progress,
              );
            }
            final warnings = folders.scanWarnings;
            if (warnings.isNotEmpty) {
              sourcesRequireReconnect = warnings.any(
                (w) => w.failure == LocationFailure.revoked,
              );
              sourceWarning = warnings
                  .map(
                    (w) => w.failure == LocationFailure.revoked
                        ? _localizations().locationReconnectWarning(w.source)
                        : _localizations().locationScanWarning(w.source),
                  )
                  .join('\n');
            }
          } catch (error) {
            discovery.throwIfCancelled();
            discoveryError = safeError(error, _localizations());
          }
        }
        discovery.throwIfCancelled();
        await publishPage(sourceFiles);
      } catch (error) {
        // The open collection, or the one Add from library adds to, went
        // away: its page returns to Collections.
        if ((activeCollection != null || addingTo != null) &&
            !discovery.isCancelled &&
            (error is CoreException && error.kind == CoreErrorKind.notFound ||
                error is FlutterBridgeError &&
                    error.kind == FlutterBridgeErrorKind.notFound)) {
          dispatch(_LibraryCollectionMissing(revision, cancellation));
          return;
        }
        dispatch(
          _LibraryFailed(
            revision,
            discovery.isCancelled
                ? _localizations().libraryCheckCancelled
                : safeError(error, _localizations()),
            LibraryFailure.load,
            cancellation,
            append: append,
          ),
        );
      } finally {
        dispatch(const _LibraryEffectFinished(loading: true));
      }
    }());
  }

  void _import([LibraryImportSelection? chosen]) {
    if (_closing || _model.busy) {
      unawaited(chosen?.cleanup?.call());
      return;
    }
    final l10n = _localizations();
    _beginEffect(importing: true);
    _pendingImportAdapter = true;
    final adapterRevision = ++_adapterRevision;
    unawaited(() async {
      BigInt? cancellation;
      LibraryImportSelection? selection;
      LibraryConnectionKind? connect;
      try {
        selection = chosen ?? await _pickImport();
        _pendingImportAdapter = false;
        if (!_closing) _emit(_model);
        connect = selection?.connect;
        if (selection == null || selection.paths.isEmpty) return;
        if (!_ownsAdapter(adapterRevision)) return;
        cancellation = _bridge.createCancellation();
        _cancellations.add(cancellation);
        _foregroundCancellations.add(cancellation);
        late final List<FlutterImportItem> items;
        var refresh = false;
        String? terminalStatus;
        NoticeRequest? successNotice;
        if (selection.runner case final runner?) {
          final report = await runner(_records, cancellation);
          items = report.items;
          refresh = report.imported > BigInt.zero;
          terminalStatus = _importReportStatus(report, l10n);
          successNotice = _importSuccessNotice(report);
        } else if (selection.directory) {
          final report = await _records.importDirectory(
            pathKey: selection.paths.single,
            managed: selection.managed,
            cancellationId: cancellation,
          );
          items = report.items;
          refresh = report.imported > BigInt.zero;
          terminalStatus = _importReportStatus(report, l10n);
          successNotice = _importSuccessNotice(report);
        } else {
          final report = selection.handed
              ? await _records.saveHandedBooks(
                  pathKeys: selection.paths,
                  names: selection.names,
                  cancellationId: cancellation,
                )
              : await _records.importPaths(
                  pathKeys: selection.paths,
                  managed: selection.managed,
                  cancellationId: cancellation,
                );
          items = report.items;
          refresh = report.imported > BigInt.zero;
          terminalStatus = _importReportStatus(report, l10n);
          successNotice = _importSuccessNotice(report);
        }
        final failure = items.where((item) => item.error != null).firstOrNull;
        // The book an opened document landed, whether it is new or was already
        // in the library: the report lists the existing book for a duplicate.
        final landed = items
            .map((item) => item.book)
            .whereType<FlutterLibraryBook>()
            .toList(growable: false);
        dispatch(
          _LibraryMutationCompleted(
            failure: LibraryFailure.import,
            error:
                terminalStatus ??
                (failure == null
                    ? null
                    : _safeImportError(failure.error!, l10n)),
            cancellation: cancellation,
            refresh: refresh,
            notice: successNotice,
            open:
                selection.openSingleBook &&
                    terminalStatus == null &&
                    failure == null &&
                    items.length == 1 &&
                    landed.length == 1
                ? landed.single
                : null,
          ),
        );
        cancellation = null;
      } catch (error) {
        dispatch(
          _LibraryMutationCompleted(
            failure: LibraryFailure.import,
            error: error is SafeUserError
                ? error.message
                : l10n.importOperationFailed,
            cancellation: cancellation,
          ),
        );
        cancellation = null;
      } finally {
        _pendingImportAdapter = false;
        dispatch(const _LibraryImportEnded());
        try {
          await selection?.cleanup?.call();
        } catch (_) {
          // The import result is authoritative; cleanup is best effort here and
          // the Android host also removes retained acquisitions on teardown.
        }
        if (cancellation != null) {
          _releaseCancellation(cancellation);
        }
        dispatch(const _LibraryEffectFinished());
        if (connect != null && _ownsAdapter(adapterRevision)) {
          dispatch(LibraryConnectionsRequested(start: connect));
        }
      }
    }());
  }

  /// Opens [collection]'s page, or returns to Collections when null.
  void _showCollection(CollectionSummary? collection) {
    final collectionFailure =
        _model.failure == LibraryFailure.collection ||
        _model.failure == LibraryFailure.collectionSort;
    _emit(
      _model.copyWith(
        error: collectionFailure ? null : _model.error,
        failure: collectionFailure ? LibraryFailure.none : _model.failure,
        activeCollection: collection,
        activeSeries: null,
        addingTo: null,
        addingHeld: null,
        selection: null,
        selectionAnchor: null,
        selectingThrough: false,
        editions: const <BookEdition>[],
        books: const [],
        sourceFiles: const [],
        series: const {},
        chapterPositions: const {},
        chapterUnits: const {},
        chapterAlternatives: const {},
        seriesLines: const {},
        newCards: const {},
        seriesGaps: const {},
        continueReading: null,
        bookCount: null,
        hasMore: false,
      ),
    );
    _load();
  }

  /// Asks the reader for a collection's name with the injected namer, starting
  /// from [current], then records [decide] with it. A name in use is asked
  /// for again, saying so; a dismissed dialog changes nothing.
  void _nameThenDecide(
    LibraryMessage decision,
    String current,
    Future<void> Function(LibraryEditions editions, String name) decide, {
    bool creating = false,
  }) {
    final host = _bridge;
    final nameCollection = _nameCollection;
    if (_closing ||
        _model.busy ||
        nameCollection == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    unawaited(() async {
      String? error;
      try {
        final named = await _nameUntilFree(
          nameCollection,
          revision,
          current,
          creating: creating,
          (name) => decide(editions, name),
        );
        if (!named) {
          dispatch(const _LibraryEffectFinished());
          return;
        }
      } catch (failure) {
        error = _collectionError(failure);
      }
      dispatch(_LibraryCollectionDecisionFinished(revision, decision, error));
    }());
  }

  /// Asks for a name with [nameCollection], starting from [current], until
  /// [decide] takes it; a name in use is asked for again, saying so. False
  /// when the reader dismisses the dialog or a newer adapter owns the shelf.
  Future<bool> _nameUntilFree(
    LibraryCollectionNamer nameCollection,
    int revision,
    String current,
    Future<void> Function(String name) decide, {
    required bool creating,
  }) async {
    var name = current;
    String? refusal;
    while (true) {
      final named = _ownsAdapter(revision)
          ? await nameCollection(name, creating: creating, refusal: refusal)
          : null;
      if (named == null || !_ownsAdapter(revision)) return false;
      name = named;
      try {
        await decide(named);
        return true;
      } on CoreException catch (failure) {
        if (failure.kind != CoreErrorKind.conflict ||
            failure.message != collectionNameTakenMessage) {
          rethrow;
        }
        refusal = _localizations().libraryCollectionNameTaken;
      }
    }
  }

  /// Reads every book the shelf lists now, loaded or not, in its order and
  /// with its files: the open collection's cards, each with its member
  /// files and the snapshot they were read under, else the library shelf's
  /// books with its query, format, series and sort.
  Future<({Map<String, SeriesFiles> books, String? snapshot})> Function(
    LibraryEditions,
    List<String>,
  )
  _shelfBooks() {
    final query = _model.query;
    final format = _model.format;
    final newOnly = _model.newOnly;
    final collection = _model.activeCollection?.id;
    final series = _model.activeSeries?.id;
    final sort = LibrarySort.values.byName(_model.sort.name);
    final groupSeries = _model.addingTo == null && _model.groupSeries;
    return (editions, sourceLocations) async {
      final hideAdult = await (_bridge as LibraryEditionsHost).hideAdultBooks();
      if (collection != null) {
        return editions.collectionBooks(
          collection,
          sourceLocations: sourceLocations,
          query: query,
          format: format,
          hideAdult: hideAdult,
        );
      }
      return (
        books: await editions.shelfBooks(
          sourceLocations: sourceLocations,
          query: query,
          format: format,
          seriesId: series,
          sort: sort,
          hideAdult: hideAdult,
          groupSeries: groupSeries,
          newOnly: newOnly,
        ),
        snapshot: null,
      );
    };
  }

  /// Asks which collection to add [decision]'s books to, or for a new one's
  /// name, then adds their files in the order given. A series card's add,
  /// or the selection's, reads its books in order with [books] first, with
  /// the files known for them; others are read as they are now. Files not
  /// yet known by their content are read first, since a collection holds
  /// only content (RFD 24); the read can be cancelled, through [canCancel],
  /// until the books are added. With [into], as from _Add from library_,
  /// they join that collection without asking.
  void _addToCollection(
    LibraryMessage decision, {
    Future<({List<String> ids, Map<String, SeriesFiles> files})> Function(
      LibraryEditions editions,
      List<String> sourceLocations,
    )?
    books,
    String? into,
  }) {
    final host = _bridge;
    final pickCollection = _pickCollection;
    final nameCollection = _nameCollection;
    final chosen = decision is LibraryCollectionAddRequested && books == null
        ? decision.editionIds!
        : null;
    // A shelf load alone does not hold the action back: the reader chose it
    // from a menu while the shelf read again, and the reload after it reads
    // the change.
    if (_closing ||
        _activeBusyEffects > _activeLoadEffects ||
        (chosen != null && chosen.isEmpty) ||
        (into == null && (pickCollection == null || nameCollection == null)) ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    final preparation = _seriesPreparation = CancellationToken();
    void finish(LibraryMessage outcome) {
      if (identical(_seriesPreparation, preparation)) _seriesPreparation = null;
      dispatch(outcome);
    }

    unawaited(() async {
      String? error;
      try {
        final locations = await _sourceLocations();
        final (:ids, files: listed) = books == null
            ? (
                ids: chosen!,
                files: (decision as LibraryCollectionAddRequested).files!,
              )
            : await books(editions, locations);
        if (ids.isEmpty) {
          throw const CoreException.notFound(
            'The books are no longer in the library.',
          );
        }
        final CollectionPick? pick;
        if (into != null) {
          pick = (id: into);
        } else {
          final collections = await editions.collections(
            sourceLocations: locations,
            hideAdult: await (host as LibraryEditionsHost).hideAdultBooks(),
          );
          // Checked where every file the add names is already a member; a
          // file still to read cannot be one yet, nor can a book not shown.
          final shown = listed.values;
          final containing =
              listed.length < ids.length ||
                  shown.any((files) => files.unread.isNotEmpty)
              ? const <String>{}
              : await editions.collectionsOf([
                  for (final files in shown) ...files.keys,
                ]);
          pick = !preparation.isCancelled && _ownsAdapter(revision)
              ? await pickCollection!(
                  collections,
                  containing: containing,
                  books: ids.length,
                )
              : null;
        }
        if (pick == null ||
            preparation.isCancelled ||
            !_ownsAdapter(revision)) {
          finish(const _LibraryEffectFinished());
          return;
        }
        // Read once, after the reader commits, whatever name they settle on.
        List<String>? files;
        Future<List<String>> filesNow() async => files ??=
            await _collectionFileKeys(editions, ids, listed, preparation);
        if (pick.id case final id?) {
          final keys = await filesNow();
          preparation.throwIfCancelled();
          if (!_ownsAdapter(revision)) {
            finish(const _LibraryEffectFinished());
            return;
          }
          await editions.addToCollection(id, keys);
        } else if (!await _nameUntilFree(
          nameCollection!,
          revision,
          '',
          creating: true,
          (name) async {
            final keys = await filesNow();
            preparation.throwIfCancelled();
            if (!_ownsAdapter(revision)) throw const _Superseded();
            await editions.createCollection(name, files: keys);
          },
        )) {
          finish(const _LibraryEffectFinished());
          return;
        }
      } catch (failure) {
        // A cancelled read is neutral: no change and no error.
        if (preparation.isCancelled || failure is _Superseded) {
          finish(const _LibraryEffectFinished());
          return;
        }
        error = switch (failure) {
          CoreException(kind: CoreErrorKind.conflict, :final message)
              when message == collectionUnreadMessage =>
            _localizations().libraryCollectionUnread,
          CoreException(kind: CoreErrorKind.conflict, :final message)
              when message != collectionChangedMessage =>
            _localizations().librarySeriesFilesChanged,
          _ => _collectionError(failure),
        };
      }
      finish(_LibraryCollectionDecisionFinished(revision, decision, error));
    }());
  }

  /// The keys an add to a collection names for [editionIds], as for a series
  /// decision; files known only by their listed revision are read through
  /// their connection too.
  Future<List<String>> _collectionFileKeys(
    LibraryEditions editions,
    List<String> editionIds,
    Map<String, SeriesFiles> shown,
    CancellationToken cancellation,
  ) async {
    final keys = await _seriesFileKeys(
      editions,
      editionIds,
      shown,
      cancellation,
    );
    await _readSourceDigests(keys, cancellation);
    return keys;
  }

  /// Reads the digests of the files of [keys] that only a listed revision
  /// names, since a decision about content names them by it.
  Future<void> _readSourceDigests(
    List<String> keys,
    CancellationToken cancellation,
  ) async {
    final listed = [for (final key in keys) ?sourceEditionLocator(key)];
    final host = _bridge;
    if (listed.isNotEmpty && host is LibraryFoldersHost) {
      await (host as LibraryFoldersHost).folders.readSeriesFiles(
        listed,
        cancellation: cancellation,
      );
      cancellation.throwIfCancelled();
    }
  }

  /// Records [change] to [collection] while its page is open; the
  /// collection then reloads. A change asked for once that page is gone, or
  /// cancelled before it is written, writes nothing.
  void _changeCollection(
    LibraryMessage decision,
    String collection,
    Future<void> Function(LibraryEditions editions, List<String> locations)
    change,
  ) {
    final host = _bridge;
    // As for an add, a shelf load alone does not hold it back; a removal
    // checks the page its books were chosen on by that page's snapshot.
    if (_closing ||
        _activeBusyEffects > _activeLoadEffects ||
        _model.activeCollection?.id != collection ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    unawaited(() async {
      String? error;
      try {
        final locations = await _sourceLocations();
        if (!_ownsAdapter(revision)) {
          dispatch(const _LibraryEffectFinished());
          return;
        }
        await change(editions, locations);
      } catch (failure) {
        error = _collectionError(failure);
      }
      dispatch(_LibraryCollectionDecisionFinished(revision, decision, error));
    }());
  }

  /// The collection page a book's menu was opened from, as that page showed
  /// it; null outside a collection.
  CollectionShown? get bookMenuPlace => _bookMenuPlace;
  CollectionShown? _bookMenuPlace;

  /// Asks the reader to confirm, then deletes [collection].
  void _deleteCollection(CollectionSummary collection) {
    final host = _bridge;
    final confirm = _confirmCollectionDeletion;
    if (_closing ||
        _model.busy ||
        confirm == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    unawaited(() async {
      String? error;
      try {
        if (!await confirm(collection.name) || !_ownsAdapter(revision)) {
          dispatch(const _LibraryEffectFinished());
          return;
        }
        await editions.deleteCollection(collection.id);
      } catch (failure) {
        error = _collectionError(failure);
      }
      dispatch(
        _LibraryCollectionDecisionFinished(
          revision,
          LibraryCollectionDeleteRequested(collection),
          error,
        ),
      );
    }());
  }

  /// Clears every New mark on this device (RFD 29), including those of
  /// books a filter hides.
  void _markAllSeen() {
    final host = _bridge;
    if (_closing || _model.busy || host is! LibraryEditionsHost) return;
    _beginEffect();
    unawaited(() async {
      String? error;
      try {
        await (host as LibraryEditionsHost).markAllSeen();
      } catch (failure) {
        error = safeError(failure, _localizations());
      } finally {
        // The result is dropped once the library closes; the effect still
        // settles, so closing can finish.
        dispatch(_LibraryMarkedAllSeen(error));
        dispatch(const _LibraryEffectFinished());
      }
    }());
  }

  /// A change refused because the collection changed or went away asks the
  /// reader to look again.
  String _collectionError(Object failure) =>
      failure is CoreException &&
          (failure.kind == CoreErrorKind.conflict ||
              failure.kind == CoreErrorKind.notFound)
      ? _localizations().libraryCollectionChanged
      : safeError(failure, _localizations());

  /// Leaves a series page that is gone or empty: for the series _Edit
  /// series_ left for, which waits while the shelf is held, else All books.
  void _leaveEmptyPage() {
    switch (_queuedSeriesOpen) {
      case final series? when !_model.busy:
        _showSeries(series);
      case _?:
        break;
      case null:
        _showSeries(null);
    }
  }

  void _showSeries(SeriesSummary? series) {
    _leaveEmptySeries = false;
    _queuedSeriesOpen = null;
    // A failed group or ungroup belongs to the shelf it was tried on, as a
    // failed sort does to the collection a series is opened from.
    final seriesFailure =
        _model.failure == LibraryFailure.series ||
        _model.failure == LibraryFailure.collectionSort;
    if (seriesFailure) _failedSeriesDecision = null;
    _emit(
      _model.copyWith(
        error: seriesFailure ? null : _model.error,
        failure: seriesFailure ? LibraryFailure.none : _model.failure,
        activeSeries: series,
        // A series opened from a collection's book leaves the collection.
        activeCollection: series == null ? _model.activeCollection : null,
        addingTo: null,
        addingHeld: null,
        selection: null,
        selectionAnchor: null,
        selectingThrough: false,
        editions: const <BookEdition>[],
        books: const [],
        sourceFiles: const [],
        series: const {},
        chapterPositions: const {},
        chapterUnits: const {},
        chapterAlternatives: const {},
        seriesLines: const {},
        newCards: const {},
        seriesGaps: const {},
        continueReading: null,
        bookCount: null,
        hasMore: false,
      ),
    );
    _load();
  }

  /// Every book the shelf lists, loaded or not, becomes the selection.
  void _selectAll() {
    final host = _bridge;
    // A shelf whose first page failed or was cancelled has no cards to
    // choose from; an empty result still replaces the selection.
    if (_closing ||
        _model.busy ||
        _model.selection == null ||
        (_model.loadError != null &&
            _model.collectionState != LibraryCollectionState.ready) ||
        host is! LibraryEditionsHost) {
      return;
    }
    _beginEffect();
    final revision = ++_adapterRevision;
    final selection = _model.selection!;
    final shelf = _selectionShelf;
    final read = _shelfBooks();
    unawaited(() async {
      var books = const <String, SeriesFiles>{};
      String? snapshot;
      String? error;
      try {
        (:books, :snapshot) = await read(
          (host as LibraryEditionsHost).editions,
          await _sourceLocations(),
        );
      } catch (failure) {
        error = safeError(failure, _localizations());
      }
      dispatch(
        _LibrarySelectAllLoaded(
          revision,
          selection,
          shelf,
          books,
          snapshot,
          error,
        ),
      );
    }());
  }

  /// The shelf select mode chooses from, as Select all names it.
  (String, FlutterBookFormat?, bool, String?, String?) get _selectionShelf => (
    _model.query,
    _model.format,
    _model.newOnly,
    _model.activeSeries?.id,
    _model.activeCollection?.id,
  );

  /// Asks the reader for a series with the injected picker, then records
  /// [decide]'s decision; a dismissed picker changes nothing.
  void _pickThenDecide(
    LibraryMessage decision,
    SeriesPickerRequest Function(
      Listenable changes,
      SeriesPickerState? Function() current,
      void Function(String query) search,
    )
    request,
    Future<void> Function(
      LibraryEditions editions,
      SeriesPick pick,
      List<String> files,
      List<String> sourceLocations,
    )
    decide, {
    String? excluding,
    List<String>? books,
    Map<String, SeriesFiles> shown = const {},
  }) {
    final host = _bridge;
    final pickSeries = _pickSeries;
    if (_closing ||
        _model.busy ||
        pickSeries == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    _pickerExcluding = excluding;
    final preparation = _seriesPreparation = CancellationToken();
    _emit(_model.copyWith(seriesPicker: const SeriesPickerState('')));
    _searchSeries('');
    // The preparation can be cancelled, through [canCancel], until it ends.
    void finish(LibraryMessage outcome) {
      if (identical(_seriesPreparation, preparation)) _seriesPreparation = null;
      dispatch(outcome);
    }

    unawaited(() async {
      String? error;
      try {
        SeriesPick? pick;
        var files = const <String>[];
        try {
          // The files the chosen books showed: a decision about them is
          // refused if they changed since, or while the picker is open.
          if (books != null) {
            files = await _seriesFileKeys(editions, books, shown, preparation);
          }
          if (!preparation.isCancelled && _ownsAdapter(revision)) {
            pick = await pickSeries(
              request(
                this,
                () => _model.seriesPicker,
                (query) => dispatch(LibrarySeriesSearchRequested(query)),
              ),
            );
          }
        } finally {
          dispatch(const _LibrarySeriesPickerClosed());
        }
        // The shelf's sources, read before the last check so a cancel
        // while they load still stops the decision.
        final locations = pick == null
            ? const <String>[]
            : await _sourceLocations();
        if (pick == null ||
            preparation.isCancelled ||
            !_ownsAdapter(revision)) {
          finish(const _LibraryEffectFinished());
          return;
        }
        await decide(editions, pick, files, locations);
      } catch (failure) {
        // A cancelled preparation is neutral: no picker, error or change.
        if (preparation.isCancelled) {
          finish(const _LibraryEffectFinished());
          return;
        }
        error = _seriesError(failure);
      }
      finish(_LibrarySeriesDecisionFinished(revision, decision, error));
    }());
  }

  /// Records the files the shelf shows for [ids], as the reader chooses them.
  void _choose(List<String> ids) {
    final chosen = ids.toSet();
    for (final edition in _model.editions ?? const <BookEdition>[]) {
      if (chosen.contains(edition.id)) {
        _chosenFiles[edition.id] = seriesFilesOf(edition, _listings);
      }
    }
  }

  /// The files the selection showed for [ids], where it did.
  Map<String, SeriesFiles> _shownFiles(List<String> ids) => {
    for (final id in ids)
      if (_chosenFiles.containsKey(id)) id: _chosenFiles[id]!,
  };

  /// The keys a decision names for [editionIds]: the files [shown] when they
  /// were chosen, others as they are now. Files with neither a digest nor a
  /// revision are read through their connection first.
  Future<List<String>> _seriesFileKeys(
    LibraryEditions editions,
    List<String> editionIds,
    Map<String, SeriesFiles> shown,
    CancellationToken cancellation,
  ) async {
    final missing = [
      for (final id in editionIds)
        if (!shown.containsKey(id)) id,
    ];
    final files = {
      ...shown,
      // Those on the shelf the reader chose from, as it is now.
      if (missing.isNotEmpty)
        ...await editions.seriesFiles(
          missing,
          sourceLocations: _bridge is LibraryFoldersHost
              ? await (_bridge as LibraryFoldersHost).folders.sourceLocations()
              : const [],
        ),
    };
    cancellation.throwIfCancelled();
    // In the order of [editionIds].
    final chosen = [for (final id in editionIds) ?files[id]];
    final unread = [for (final f in chosen) ...f.unread];
    var read = const <String>[];
    if (unread.isNotEmpty) {
      final host = _bridge;
      if (host is LibraryFoldersHost) {
        await (host as LibraryFoldersHost).folders.readSeriesFiles([
          for (final file in unread)
            (locationId: file.locationId, key: file.key),
        ], cancellation: cancellation);
      }
      cancellation.throwIfCancelled();
      final resolved = await editions.resolveUnread(unread);
      if (resolved.unread case [final first, ...]) {
        throw SeriesFileUnreadable(first.name);
      }
      // Each file read, in the order asked for.
      read = resolved.keys;
    }
    var next = 0;
    final keys = <String>{
      for (final f in chosen) ...[
        ...f.keys,
        for (final _ in f.unread) read[next++],
      ],
    };
    if (keys.isEmpty) {
      throw const CoreException.notFound(
        'The books are no longer in the library.',
      );
    }
    return keys.toList();
  }

  /// A conflict about [decision]'s series itself, as a cleared name's,
  /// says the series changed; any other says the chosen books did.
  String _seriesError(Object failure, [LibraryMessage? decision]) =>
      failure is CoreException && failure.kind == CoreErrorKind.conflict
      ? decision is LibrarySeriesNameCleared ||
                failure.message == seriesChangedMessage
            ? _localizations().librarySeriesChanged
            : _localizations().librarySeriesFilesChanged
      : safeError(failure, _localizations());

  /// Lists series for the open picker; only the latest search reports.
  void _searchSeries(String query) {
    final host = _bridge;
    if (_closing || host is! LibraryEditionsHost) return;
    final revision = ++_seriesSearchRevision;
    final excluding = _pickerExcluding;
    _activeEffects += 1;
    unawaited(() async {
      var choices = const <SeriesChoice>[];
      String? error;
      try {
        final editions = host as LibraryEditionsHost;
        choices = await editions.editions.seriesChoices(
          query: query,
          excluding: excluding,
          hideAdult: await editions.hideAdultBooks(),
        );
      } catch (failure) {
        error = safeError(failure, _localizations());
      }
      dispatch(_LibrarySeriesChoicesLoaded(revision, query, choices, error));
    }());
  }

  /// Asks for [series]' name, then records it as [LibrarySeriesRenamed],
  /// which a Retry repeats. A [name] already given is written against
  /// [naming], the series the reader saw; when it changed since, the reader
  /// is asked again with its name as it is now.
  void _renameSeries(
    SeriesSummary series, {
    String? name,
    SeriesNaming? naming,
  }) {
    final host = _bridge;
    final nameSeries = _nameSeries;
    if (_closing ||
        _model.busy ||
        nameSeries == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    unawaited(() async {
      LibraryMessage decision = LibrarySeriesRenameRequested(series);
      String? error;
      try {
        var (pending, target) = (name, naming);
        while (true) {
          if (pending == null || target == null) {
            target = await editions.seriesNaming(
              series.id,
              sourceLocations: host is LibraryFoldersHost
                  ? await (host as LibraryFoldersHost).folders.sourceLocations()
                  : const [],
            );
            pending = _ownsAdapter(revision)
                ? await nameSeries(target.name)
                : null;
            if (pending == null || !_ownsAdapter(revision)) {
              dispatch(const _LibraryEffectFinished());
              return;
            }
          }
          decision = LibrarySeriesRenamed(series, pending, target);
          try {
            await editions.renameSeries(target, pending);
            break;
          } on CoreException catch (failure) {
            if (failure.kind != CoreErrorKind.conflict) rethrow;
            pending = null;
          }
        }
      } catch (failure) {
        error = _seriesError(failure);
      }
      dispatch(_LibrarySeriesDecisionFinished(revision, decision, error));
    }());
  }

  /// Splits the open series in two (RFD 24): reads every book of the
  /// series with its files in it, whatever the shelf's filter shows, checks
  /// [ids] still hold the files the selection showed, asks the reader to
  /// name one series for them and one for the other books, reads the
  /// content of files not yet known by it, and splits. The
  /// split itself is a [LibrarySeriesSplit] of the files read here, which a
  /// Retry repeats, so a series that changed since is refused rather than
  /// split anew.
  void _splitSeries(List<String> ids) {
    final host = _bridge;
    final nameSplit = _nameSplit;
    final series = _model.activeSeries;
    if (_closing ||
        _model.busy ||
        series == null ||
        nameSplit == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    final preparation = _seriesPreparation = CancellationToken();
    // Cancelling the selection cancels [preparation]; a later intent takes
    // the adapter.
    bool live() => !preparation.isCancelled && _ownsAdapter(revision);
    void release() {
      if (identical(_seriesPreparation, preparation)) {
        _seriesPreparation = null;
      }
    }

    unawaited(() async {
      LibraryMessage decision = LibrarySeriesSplitRequested(ids);
      var writing = false;
      String? error;
      try {
        final locations = await _sourceLocations();
        final books = await editions.seriesSplitFiles(
          series.id,
          sourceLocations: locations,
        );
        // Each chosen book is in the series with files the selection
        // showed, so the split names what the reader chose. A file shown
        // by its revision, or unread, that is still listed as it was names
        // the content read for it since.
        final shown = _shownFiles(ids);
        if (ids.any((id) => books[id] == null || shown[id] == null)) {
          throw const CoreException.conflict(seriesChangedMessage);
        }
        // Per book: one book's files never vouch for another's.
        final shownKeys = [
          for (final id in ids)
            for (final key in shown[id]!.keys) (id, key),
        ];
        final proven = {
          for (final id in ids) id: <String>{...shown[id]!.keys},
        };
        final contents = await editions.contentKeys([
          for (final (_, key) in shownKeys) key,
        ]);
        for (final (i, (id, _)) in shownKeys.indexed) {
          if (contents[i] case final content?) proven[id]!.add(content);
        }
        for (final id in ids) {
          for (final file in shown[id]!.unread) {
            try {
              proven[id]!.addAll((await editions.resolveUnread([file])).keys);
            } on CoreException catch (failure) {
              if (failure.kind != CoreErrorKind.conflict) rethrow;
            }
          }
        }
        if (!ids.every(
          (id) =>
              books[id]!.keys.every(proven[id]!.contains) &&
              books[id]!.unread.every(shown[id]!.unread.contains),
        )) {
          throw const CoreException.conflict(seriesChangedMessage);
        }
        final chosen = ids.toSet();
        final rest = [
          for (final id in books.keys)
            if (!chosen.contains(id)) id,
        ];
        final names = rest.isEmpty || !live()
            ? null
            : await nameSplit(
                current: series.name,
                chosen: ids.length,
                rest: rest.length,
              );
        if (names == null || !live()) {
          release();
          dispatch(const _LibraryEffectFinished());
          return;
        }
        Future<List<String>> keysOf(List<String> side) => _collectionFileKeys(
          editions,
          side,
          {for (final id in side) id: books[id]!},
          preparation,
        );
        final picked = await keysOf(ids);
        final others = await keysOf(rest);
        if (!live()) {
          release();
          dispatch(const _LibraryEffectFinished());
          return;
        }
        // From here the write is not cancelled; its outcome is shown.
        release();
        final split = LibrarySeriesSplit(series.id, [
          (name: names.chosen, files: picked),
          (name: names.rest, files: others),
        ]);
        decision = split;
        writing = true;
        await editions.splitSeries(
          split.seriesId,
          split.groups,
          sourceLocations: locations,
        );
      } catch (failure) {
        if (!writing && preparation.isCancelled) {
          release();
          dispatch(const _LibraryEffectFinished());
          return;
        }
        error = _seriesError(failure);
      }
      release();
      dispatch(_LibrarySeriesDecisionFinished(revision, decision, error));
    }());
  }

  /// The shelf's source locations, as its pages read them.
  Future<List<String>> _sourceLocations() async => _bridge is LibraryFoldersHost
      ? await (_bridge as LibraryFoldersHost).folders.sourceLocations()
      : const [];

  /// _Edit genres_ (RFD 25) for [edition]: names every file of the book on
  /// the shelf by its content, as an add to a collection does, reading a
  /// file only a listed revision names through its connection, so the same
  /// files are corrected wherever the book shows. The dialog shows what each
  /// file's sources and corrections say, the shown file first, and the
  /// reader's changes are written to all of them in one transaction.
  void _openGenreEdit(BookEdition edition) {
    final host = _bridge;
    final editor = _genreEditor;
    if (_closing ||
        _model.busy ||
        editor == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final genresHost = host as LibraryEditionsHost;
    final editions = genresHost.editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    // Cancel and disposal stop reading the files, as for a series decision.
    final preparation = _seriesPreparation = CancellationToken();
    void release() {
      if (identical(_seriesPreparation, preparation)) {
        _seriesPreparation = null;
      }
    }

    unawaited(() async {
      var changed = false;
      String? error;
      try {
        final keys = await _collectionFileKeys(
          editions,
          [edition.id],
          const {},
          preparation,
        );
        // Every file is corrected by its content; one that is gone or still
        // unread refuses the whole edit rather than skipping it.
        final [shownKey, ...resolved] = await editions.contentKeys([
          edition.displayFile.key,
          ...keys,
        ]);
        preparation.throwIfCancelled();
        String? hashOf(String? key) => key != null && key.startsWith('hash:')
            ? key.substring('hash:'.length)
            : null;
        // The file the reader opened the dialog from must still be one of
        // the book's, or the dialog would name a book it no longer edits.
        if (resolved.isEmpty ||
            resolved.any((key) => hashOf(key) == null) ||
            hashOf(shownKey) == null ||
            !resolved.contains(shownKey)) {
          throw const CoreException.conflict(
            'The books changed. Choose them again.',
          );
        }
        final hashes = {
          hashOf(shownKey)!,
          for (final key in resolved) hashOf(key)!,
        }.toList();
        release();
        final files = [
          for (final hash in hashes) await genresHost.bookGenres(hash),
        ];
        final edit = _ownsAdapter(revision)
            ? await editor(
                GenreEditRequest(
                  title: edition.displayFile.title,
                  files: files,
                  taxonomy: _records.genreTaxonomy,
                ),
              )
            : null;
        if (edit != null && _ownsAdapter(revision)) {
          await genresHost.setGenreCorrections(hashes, edit);
          changed = true;
        }
      } catch (failure) {
        if (preparation.isCancelled && !changed) {
          release();
          dispatch(const _LibraryEffectFinished());
          return;
        }
        error = _seriesError(failure);
      }
      release();
      dispatch(_LibraryGenreEditFinished(revision, changed, error));
    }());
  }

  /// Opens _Edit series_ (RFD 24) for [edition]: reads the files the shelf
  /// showed as decisions name them, then the book's series and assertions,
  /// and keeps the dialog's busy effect until it closes.
  void _openSeriesEdit(BookEdition edition, SeriesFiles files) {
    final host = _bridge;
    final editor = _seriesEditor;
    if (_closing ||
        _model.busy ||
        editor == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final editions = (host as LibraryEditionsHost).editions;
    _beginEffect();
    final revision = ++_adapterRevision;
    final preparation = _seriesPreparation = CancellationToken();
    _seriesEditCancellation = preparation;
    _emit(_model.copyWith(seriesEdit: const SeriesEditState()));
    unawaited(() async {
      SeriesEditOutcome? outcome;
      String? error;
      try {
        try {
          final keys = await _seriesFileKeys(
            editions,
            [edition.id],
            {edition.id: files},
            preparation,
          );
          dispatch(
            _LibrarySeriesEditPrepared(revision, edition.id, [
              for (final file in edition.files) file.key,
            ], keys),
          );
          if (!preparation.isCancelled && _ownsAdapter(revision)) {
            outcome = await editor(
              SeriesEditRequest(
                title: edition.displayFile.title,
                changes: this,
                current: () => _model.seriesEdit,
                toggle: (assertion) =>
                    dispatch(LibrarySeriesEditAssertionToggled(assertion)),
                remove: (seriesId) =>
                    dispatch(LibrarySeriesEditRemoveRequested(seriesId)),
                open: (series) =>
                    dispatch(LibrarySeriesEditOpenRequested(series)),
                here: _model.activeSeries?.id,
              ),
            );
          }
        } finally {
          // A correction still being written lands first, so the shelf
          // reloads with it, and reports it if it fails.
          dispatch(const _LibrarySeriesEditDismissed());
          await _seriesEditPending;
          dispatch(const _LibrarySeriesEditClosed());
        }
      } catch (failure) {
        if (!preparation.isCancelled) error = _seriesError(failure);
      }
      if (identical(_seriesPreparation, preparation)) {
        _seriesPreparation = null;
      }
      dispatch(
        _LibrarySeriesEditFinished(revision, edition, files, outcome, error),
      );
    }());
  }

  /// Reads the open _Edit series_' book again: its series and assertions,
  /// after [correct] when given. The dialog's actions wait meanwhile.
  void _readSeriesEdit([
    Future<void> Function(LibraryEditions editions, List<String> files)?
    correct,
  ]) {
    final host = _bridge;
    final edition = _seriesEditEdition;
    final shown = _seriesEditShown;
    final files = _seriesEditFiles;
    final state = _model.seriesEdit;
    if (_closing ||
        edition == null ||
        shown == null ||
        files == null ||
        state == null ||
        host is! LibraryEditionsHost) {
      return;
    }
    final revision = _seriesEditRevision;
    _emit(
      _model.copyWith(
        seriesEdit: SeriesEditState(
          lines: state.lines,
          assertions: state.assertions,
          working: true,
        ),
      ),
    );
    _activeEffects += 1;
    final done = Completer<void>();
    _seriesEditPending = done.future;
    unawaited(() async {
      try {
        final editionsHost = host as LibraryEditionsHost;
        final editions = editionsHost.editions;
        String? error;
        var corrected = false;
        if (correct != null) {
          try {
            await correct(editions, files);
            corrected = true;
          } catch (failure) {
            error = _seriesError(failure);
          }
        }
        SeriesEditRead? read;
        try {
          read = await editions.seriesEdit(
            edition,
            shownFiles: shown,
            files: files,
            sourceLocations: await _sourceLocations(),
            hideAdult: await editionsHost.hideAdultBooks(),
          );
        } catch (failure) {
          error ??= safeError(failure, _localizations());
        }
        dispatch(
          _LibrarySeriesEditRead(
            revision,
            read?.lines,
            read?.assertions ?? const [],
            error,
            corrected: corrected,
          ),
        );
      } finally {
        done.complete();
      }
    }());
  }

  /// One correction in the open _Edit series_, then a read of the result;
  /// ignored while the previous one is still being written.
  void _correctSeriesEdit(
    Future<void> Function(LibraryEditions editions, List<String> files) correct,
  ) {
    if (_seriesEditCancellation?.isCancelled ?? true) return;
    if (_model.seriesEdit case final state? when !state.working) {
      _readSeriesEdit(correct);
    }
  }

  /// Records the reader's grouping decision; the shelf then reloads.
  void _decideSeries(
    LibraryMessage decision,
    Future<void> Function(LibraryEditions editions) decide, {
    CancellationToken? cancellation,
  }) {
    final host = _bridge;
    if (_closing || _model.busy || host is! LibraryEditionsHost) {
      if (identical(_seriesPreparation, cancellation)) {
        _seriesPreparation = null;
      }
      return;
    }
    _beginEffect();
    final revision = ++_adapterRevision;
    void finish(LibraryMessage outcome) {
      if (cancellation != null && identical(_seriesPreparation, cancellation)) {
        _seriesPreparation = null;
      }
      dispatch(outcome);
    }

    unawaited(() async {
      String? error;
      try {
        await decide((host as LibraryEditionsHost).editions);
      } catch (failure) {
        if (cancellation?.isCancelled ?? false) {
          finish(const _LibraryEffectFinished());
          return;
        }
        error = _seriesError(failure, decision);
      }
      finish(_LibrarySeriesDecisionFinished(revision, decision, error));
    }());
  }

  void _requestRemoval(FlutterLibraryBook book) {
    if (_closing || _model.busy) return;
    _beginEffect();
    final adapterRevision = ++_adapterRevision;
    unawaited(() async {
      bool confirmed;
      try {
        confirmed = await _confirmRemoval(book);
      } catch (error) {
        dispatch(
          _LibraryMutationCompleted(
            failure: LibraryFailure.removal,
            error: safeError(error, _localizations()),
          ),
        );
        dispatch(const _LibraryEffectFinished());
        return;
      }
      if (!confirmed) {
        // A declined confirmation is neutral: no error and no pending card.
        dispatch(const _LibraryEffectFinished());
        return;
      }
      if (!_ownsAdapter(adapterRevision)) {
        dispatch(const _LibraryEffectFinished());
        return;
      }
      // The confirmation is a completion like any other: it reports back as a
      // typed message and the handler owns the transition and the removal
      // effect, so no continuation writes model state.
      dispatch(_LibraryRemovalConfirmed(book));
    }());
  }

  void _remove(FlutterLibraryBook book) {
    unawaited(() async {
      try {
        final outcome = await _records.removeLibraryBook(bookId: book.bookId);
        dispatch(
          _LibraryMutationCompleted(
            failure: LibraryFailure.removal,
            removedBookId: book.bookId,
            managedFileDeletionPending: outcome.managedFileDeletionPending,
          ),
        );
      } catch (error) {
        dispatch(
          _LibraryMutationCompleted(
            failure: LibraryFailure.removal,
            error: safeError(error, _localizations()),
          ),
        );
      } finally {
        dispatch(const _LibraryEffectFinished());
      }
    }());
  }

  void _keep(FlutterLibraryBook book) {
    final host = _bridge;
    if (_closing ||
        _model.busy ||
        !book.located ||
        host is! LibraryFoldersHost) {
      return;
    }
    _beginEffect();
    final revision = ++_adapterRevision;
    final cancellation = _keepCancellation = CancellationToken();
    unawaited(() async {
      try {
        await (host as LibraryFoldersHost).folders.setKept(
          book.bookId,
          !book.keptOnDevice,
          cancellation: cancellation,
        );
        if (_ownsAdapter(revision)) dispatch(const LibraryRefreshed());
      } catch (error) {
        if (_ownsAdapter(revision)) {
          dispatch(
            _LibraryMutationCompleted(
              failure: LibraryFailure.load,
              error: safeError(error, _localizations()),
            ),
          );
        }
      } finally {
        if (identical(_keepCancellation, cancellation)) {
          _keepCancellation = null;
        }
        dispatch(const _LibraryEffectFinished());
      }
    }());
  }

  void _open(FlutterLibraryBook book, {ReaderPlace? place}) {
    // A read is independent of a shelf refresh, but not another reader or
    // mutation. In particular Add's refresh must not swallow explicit Read.
    if (_closing || _activeBusyEffects > _activeLoadEffects) return;
    if (_model.scanReadEnabled) _discoveryCancellation?.cancel();
    _openReader(book, place: place);
  }

  /// Opens [requested] as the shelf it was chosen on shows it: within
  /// [collection], only its member files.
  void _openEdition(
    BookEdition requested, {
    required bool choose,
    String? collection,
  }) {
    final host = _bridge;
    if (_closing ||
        (_model.busy && !_model.scanReadEnabled) ||
        host is! LibraryEditionsHost) {
      return;
    }
    if (_model.scanReadEnabled) _discoveryCancellation?.cancel();
    // Changes to the card from its menu are checked against the page that
    // opened it, not one loaded while the menu is open.
    final snapshot = _editionSnapshot;
    final place = _bookMenuPlace =
        collection != null &&
            collection == _model.activeCollection?.id &&
            snapshot != null
        ? (collection: collection, snapshot: snapshot)
        : null;
    final visible = !_editionsStale && _model.loadError == null
        ? _model.editions
              ?.where((edition) => edition.id == requested.id)
              .firstOrNull
        : null;
    final editions = (host as LibraryEditionsHost).editions;
    final revision = ++_adapterRevision;
    final filter = _model.format;
    final cancellation = _sourceCancellation = CancellationToken();
    _readerActive = true;
    _previewSources(const []);
    _beginEffect();
    unawaited(() async {
      var opening = false;
      String? error;
      LibraryMessage? next;
      try {
        // Close refresh resets paging. A queued card can be outside that first
        // page and carry a preference that Read as has since replaced. Shelf
        // rows omit suggestions; resolve them only for this requested edition.
        final sourceLocations = host is LibraryFoldersHost
            ? await (host as LibraryFoldersHost).folders.sourceLocations()
            : <String>[];
        cancellation.throwIfCancelled();
        if (!_ownsAdapter(revision)) return;
        // Read before the lookup, so a rescan after it refuses a series
        // decision about the files it shows.
        final listings = await editions.seriesListings();
        final edition = collection != null
            ? await editions.collectionEdition(
                collection,
                requested.id,
                sourceLocations: sourceLocations,
              )
            : await editions.find(
                id: requested.id,
                sourceLocations: sourceLocations,
              );
        cancellation.throwIfCancelled();
        if (!_ownsAdapter(revision)) return;
        if (edition == null) {
          // Only a vanished provisional edition can use the admission mapping.
          // Resolve its admitted file again rather than reopening stale state.
          if (_admittedEdition case (final id, final book)
              when !choose && id == requested.id) {
            var resolved = await editions.find(
              bookId: book.bookId,
              sourceLocations: sourceLocations,
            );
            // From a collection, the admitted file must still be a member.
            if (collection != null && resolved != null) {
              resolved = await editions.collectionEdition(
                collection,
                resolved.id,
                sourceLocations: sourceLocations,
              );
            }
            cancellation.throwIfCancelled();
            if (!_ownsAdapter(revision)) return;
            final admitted = resolved?.files
                .where((file) => file.book?.id == book.bookId)
                .firstOrNull;
            if (admitted?.book case final current?
                when filter == null || admitted!.format == filter) {
              opening = true;
              dispatch(
                _LibrarySourceFileAdmitted(
                  (host as LibraryEditionsHost).editionBook(current),
                  revision,
                ),
              );
            }
          } else if (visible != null) {
            if (visible.files.any((file) => file.book != null)) {
              throw const FlutterBridgeError(
                kind: FlutterBridgeErrorKind.notFound,
                message: 'The book is not in the library.',
              );
            }
            throw EditionAdmissionConflict.sourceChanged;
          }
          return;
        }
        final candidates = edition.files
            .where((f) => filter == null || f.format == filter)
            .toList();
        final selected = edition.preferred;
        final previous = visible?.preferred;
        if (!choose &&
            selected == null &&
            previous != null &&
            !previous.unavailable &&
            (filter == null || previous.format == filter) &&
            !edition.files.any((file) => file.key == previous.key)) {
          // Read must not silently replace the preferred file when only
          // another format survives. A fresh explicit preference still wins.
          if (previous.book != null) {
            throw const FlutterBridgeError(
              kind: FlutterBridgeErrorKind.notFound,
              message: 'The book is not in the library.',
            );
          }
          throw EditionAdmissionConflict.sourceChanged;
        }
        final resume =
            selected != null &&
                !selected.unavailable &&
                candidates.any((f) => f.key == selected.key)
            ? selected
            : candidates.length == 1 &&
                  !candidates.single.unavailable &&
                  edition.possibleMatches.isEmpty
            ? candidates.single
            : null;
        // Outside a series page, the picker can open the book's series.
        final series = !choose && resume != null
            ? null
            : _model.activeSeries == null
            ? await editions.seriesOf(
                edition.id,
                hideAdult: await (host as LibraryEditionsHost).hideAdultBooks(),
              )
            : null;
        if (!_ownsAdapter(revision)) return;
        final choice = !choose && resume != null
            ? EditionChoice(EditionAction.read, resume.key)
            : await _pickEdition?.call(edition, filter, series: series);
        if (!_ownsAdapter(revision) || choice == null) return;
        cancellation.throwIfCancelled();
        final file = edition.files
            .where((f) => f.key == choice.fileKey)
            .firstOrNull;
        switch (choice.action) {
          case EditionAction.read:
            if (file == null) return;
            LibrarySourceFile? source;
            if (file.book == null) {
              if (host is! LibraryFoldersHost || file.locator == null) return;
              source =
                  (await (host as LibraryFoldersHost).folders.sourceFiles([
                        file.locator!,
                      ]))
                      .where(
                        (source) =>
                            sourceEditionKey(
                              source.locator,
                              source.entry.size,
                              source.entry.revision,
                            ) ==
                            file.key,
                      )
                      .firstOrNull;
              cancellation.throwIfCancelled();
              if (!_ownsAdapter(revision)) return;
              if (source == null) throw EditionAdmissionConflict.sourceChanged;
            }
            await editions.prefer(edition.id, file.key);
            cancellation.throwIfCancelled();
            FlutterLibraryBook book;
            if (file.book case final admitted?) {
              book = (host as LibraryEditionsHost).editionBook(admitted);
            } else {
              book = await (host as LibraryFoldersHost).admitSourceFile(
                source!,
                cancellation: cancellation,
              );
            }
            cancellation.throwIfCancelled();
            if (!_ownsAdapter(revision)) return;
            opening = true;
            dispatch(
              _LibrarySourceFileAdmitted(
                book,
                revision,
                editionId: file.book == null ? edition.id : null,
              ),
            );
          case EditionAction.separate:
            if (file != null) await editions.separate(edition.id, file.key);
          case EditionAction.group:
            final choices = await editions.all(
              sourceLocations: host is LibraryFoldersHost
                  ? await (host as LibraryFoldersHost).folders.sourceLocations()
                  : <String>[],
              includePossibleMatches: false,
            );
            if (!_ownsAdapter(revision)) return;
            final target = await _groupEdition?.call(
              edition,
              choices.where(edition.canGroupWith).toList(),
            );
            if (!_ownsAdapter(revision) || target == null) return;
            cancellation.throwIfCancelled();
            await editions.group(
              edition.id,
              target,
              sources: [
                for (final choice in choices)
                  for (final file in choice.files) ?file.locator,
              ],
            );
          case EditionAction.remove:
            if (file?.book case final admitted?) {
              next = LibraryBookRemovalRequested(
                (host as LibraryEditionsHost).editionBook(admitted),
              );
            }
          case EditionAction.keep:
            if (file?.book case final admitted?) {
              next = LibraryBookKeepRequested(
                (host as LibraryEditionsHost).editionBook(admitted),
              );
            }
          case EditionAction.addToSeries:
            next = LibrarySeriesAddRequested(
              [edition.id],
              {edition.id: seriesFilesOf(edition, listings)},
            );
          case EditionAction.removeFromSeries:
            next = LibrarySeriesRemoveRequested(
              [edition.id],
              {edition.id: seriesFilesOf(edition, listings)},
            );
          case EditionAction.openSeries:
            if (series != null) next = LibrarySeriesSelected(series);
          case EditionAction.editSeries:
            next = LibrarySeriesEditRequested(
              edition,
              seriesFilesOf(edition, listings),
            );
          case EditionAction.editGenres:
            next = LibraryGenreEditRequested(edition);
          case EditionAction.addToCollection:
            next = LibraryCollectionAddRequested(
              [edition.id],
              {edition.id: seriesFilesOf(edition, listings)},
            );
          case EditionAction.removeFromCollection:
            if (place != null) {
              next = LibraryCollectionRemoveRequested([edition.id], place);
            }
        }
      } catch (failure) {
        if (_ownsAdapter(revision) && !cancellation.isCancelled) {
          error = safeError(failure, _localizations());
        }
      } finally {
        if (identical(_sourceCancellation, cancellation)) {
          _sourceCancellation = null;
        }
        // Until this busy effect is released no newer reader can own the
        // shelf. Cancellation must relinquish ownership and reload any
        // committed admission before queued platform intake starts.
        if (!opening) {
          dispatch(
            _LibraryReaderClosed(
              _ownsAdapter(revision) ? error : null,
              finishAdmission: true,
              next: _ownsAdapter(revision) && !cancellation.isCancelled
                  ? next
                  : null,
            ),
          );
        } else {
          dispatch(const _LibraryEffectFinished());
        }
      }
    }());
  }

  void _openReader(FlutterLibraryBook book, {ReaderPlace? place}) {
    final revision = ++_adapterRevision;
    _admittedEdition = null;
    _readerActive = true;
    _previewSources(const []);
    _beginEffect();
    _emit(_model.copyWith(readerPlace: place));
    unawaited(() async {
      BigInt? cancellation;
      String? error;
      try {
        final host = _bridge;
        var protection = book.protection;
        if (host is DocumentAccessHost) {
          cancellation = _bridge.createCancellation();
          _cancellations.add(cancellation);
          _foregroundCancellations.add(cancellation);
          protection = await (host as DocumentAccessHost).bookProtection(
            bookId: book.bookId,
            cancellationId: cancellation,
          );
          if (!_ownsAdapter(revision)) return;
        }
        if (protection == FlutterBookProtection.drm) {
          if (_showLockedBook case final show?) {
            await show();
          } else {
            error = _localizations().bookDrmProtected;
          }
          return;
        }
        if (protection == FlutterBookProtection.password &&
            host is DocumentAccessHost &&
            _passwordPrompt != null) {
          final unlocked = await unlockPdfWithPrompt(
            host: host as DocumentAccessHost,
            prompt: _passwordPrompt,
            title: book.title,
            pathKey: book.pathKey,
            bookId: book.bookId,
            cancellationId: cancellation!,
            isCurrent: () => _ownsAdapter(revision),
            localizations: _localizations,
          );
          if (!unlocked) return;
          dispatch(_LibraryBookUnlocked(book.bookId, revision));
        }
        if (!_ownsAdapter(revision)) return;
        await _openBook(book);
        dispatch(_LibraryReaderDismissed(revision));
        await _drainReaderSaves(book.bookId);
      } catch (failure) {
        if (_ownsAdapter(revision)) {
          error = safeError(failure, _localizations());
        }
      } finally {
        if (cancellation != null) _releaseCancellation(cancellation);
        // No other reader can start while this busy effect owns the shelf.
        // Even a cancelled prompt must release that ownership.
        dispatch(_LibraryReaderClosed(error));
        dispatch(const _LibraryEffectFinished());
      }
    }());
  }

  void _openSource(LibrarySourceFile requested) {
    final host = _bridge;
    if (_closing ||
        (_model.busy && !_model.scanReadEnabled) ||
        host is! LibraryFoldersHost) {
      return;
    }
    final file = _model.provisional
        .followedBy(_model.sourceFiles)
        .where(
          (f) =>
              f.locator == requested.locator &&
              f.failure == null &&
              f.entry.name == requested.entry.name &&
              f.entry.size == requested.entry.size &&
              f.entry.revision == requested.entry.revision &&
              f.entry.folderName == requested.entry.folderName &&
              f.entry.sha256 == requested.entry.sha256 &&
              f.entry.dropboxContentHash == requested.entry.dropboxContentHash,
        )
        .firstOrNull;
    if (file == null) return;
    if (_model.scanReadEnabled) _discoveryCancellation?.cancel();
    _readerActive = true;
    _previewSources(const []);
    final revision = ++_adapterRevision;
    final cancellation = _sourceCancellation = CancellationToken();
    _beginEffect();
    unawaited(() async {
      try {
        final book = await (host as LibraryFoldersHost).admitSourceFile(
          file,
          cancellation: cancellation,
        );
        cancellation.throwIfCancelled();
        dispatch(_LibrarySourceFileAdmitted(book, revision));
      } catch (error) {
        // A cancelled admission must resume previews too, without presenting
        // cancellation as a reader error. This still owns the busy effect,
        // so another reader cannot have started before this completion.
        dispatch(
          _LibraryReaderClosed(
            _ownsAdapter(revision) && !cancellation.isCancelled
                ? safeError(error, _localizations())
                : null,
          ),
        );
      } finally {
        if (identical(_sourceCancellation, cancellation)) {
          _sourceCancellation = null;
        }
        dispatch(const _LibraryEffectFinished());
      }
    }());
  }

  /// Opens the connections in Settings. Settings keeps them open as long as
  /// it shows and refreshes the library after a change, so the library stays
  /// usable meanwhile.
  void _connections(LibraryConnectionKind? start) {
    if (_closing) return;
    _manageConnections?.call(start);
  }

  /// Saves the model's settings in the background, after the write already
  /// running if there is one. A change takes effect before it is saved; a
  /// failed write reports as a settings failure unless a newer one follows,
  /// and [notify] reports the settings page's success.
  void _saveSettings({bool notify = false}) {
    _settingsNotify = _settingsNotify || notify;
    if (_settingsWriting) {
      _settingsQueued = true;
      return;
    }
    final settings = _model.settings!;
    final reports = _settingsNotify;
    _settingsWriting = true;
    _settingsQueued = false;
    _settingsNotify = false;
    _activeEffects += 1;
    unawaited(() async {
      String? error;
      try {
        await _records.saveReaderSettings(value: settings);
      } catch (caught) {
        error = safeError(caught, _localizations());
      }
      dispatch(
        _LibrarySettingsSaved(
          error,
          notify: reports,
          hideAdult: settings.hideAdultBooks,
        ),
      );
    }());
  }

  bool _ownsAdapter(int revision) => !_closing && revision == _adapterRevision;

  String _safeImportError(String error, AppLocalizations l10n) {
    if (error.startsWith('provider_error:')) {
      final name = error.substring('provider_error:'.length);
      final providerError = DocumentImportError.values
          .where((value) => value.name == name)
          .firstOrNull;
      if (providerError != null) {
        return documentImportErrorText(providerError, l10n);
      }
    }
    final lower = error.toLowerCase();
    if (lower.contains('unsupported')) {
      return l10n.importUnsupported;
    }
    if (lower.contains('not found') || lower.contains('no such file')) {
      return l10n.importNotFound;
    }
    if (lower.contains('limit') || lower.contains('too large')) {
      return l10n.importTooLarge;
    }
    return l10n.importFailed;
  }

  /// The brief success notice for an import that landed books without failures
  /// or warnings, or null.
  ///
  /// A clean, completed import is decision 13's brief success feedback. A
  /// cancellation reports nothing: cancellation is neutral, and the books a
  /// cancelled import did land are reloaded into the grid by the completion.
  /// A cancelled import that also failed or warned keeps its inline failure
  /// summary.
  NoticeRequest? _importSuccessNotice(FlutterImportReport report) {
    if (report.cancelled) return null;
    if (report.imported <= BigInt.zero) return null;
    if (report.failed > BigInt.zero) return null;
    if (report.items.any(
      (item) => item.error != null || item.warning != null,
    )) {
      return null;
    }
    return NoticeRequest(
      text: LibraryImportSucceededNotice(count: report.imported.toInt()),
      kind: NoticeKind.success,
    );
  }

  String? _importReportStatus(
    FlutterImportReport report,
    AppLocalizations l10n,
  ) {
    final failure = report.items
        .where((item) => item.error != null)
        .firstOrNull;
    final warnings = report.items
        .map((item) => item.warning)
        .whereType<String>()
        .toList(growable: false);
    if (report.failed == BigInt.zero && failure == null && warnings.isEmpty) {
      // A clean import needs no failure surface (its success feedback belongs
      // to the notice policy), and a cancellation on its own is neutral rather
      // than an error (plan decision 13): the books a cancelled import did land
      // are in the grid after the reload. A cancelled import that also failed
      // or warned keeps the summary below.
      return null;
    }
    final parts = <String>[];
    if (report.imported > BigInt.zero) {
      parts.add(l10n.importStatusImported(report.imported.toInt()));
    }
    if (report.failed > BigInt.zero) {
      parts.add(l10n.importStatusFailed(report.failed.toInt()));
      if (failure != null) parts.add(_safeImportError(failure.error!, l10n));
    }
    if (warnings.isNotEmpty) {
      parts.add(l10n.importDetailsUnavailable);
    }
    return parts.isEmpty ? null : parts.join(' ');
  }

  void _releaseCancellation(BigInt cancellation) {
    if (_cancellations.remove(cancellation)) {
      _foregroundCancellations.remove(cancellation);
      _loadCancellations.remove(cancellation);
      _bridge.releaseCancellation(id: cancellation);
    }
  }

  void _emit(LibraryModel model) {
    _model = model.copyWith(
      scanReadEnabled:
          model.showingScanShelf &&
          _activeBusyEffects == _activeLoadEffects &&
          !(_discoveryCancellation?.isCancelled ?? true),
    );
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void dispose() {
    if (_closing) return;
    _closing = true;
    _seriesPreparation?.cancel();
    _keepCancellation?.cancel();
    _sourceCancellation?.cancel();
    _discoveryCancellation?.cancel();
    _previewCancellation?.cancel();
    _openedDocuments?.cancel();
    unawaited(_catalogGenresChanged?.cancel());
    final queued = List<String>.of(_openedPaths);
    _openedPaths.clear();
    unawaited(_openedDocuments?.discard(queued));
    for (final cover in _coverCache.values) {
      _evictCover(cover);
    }
    _coverCache.clear();
    _coverCacheBytes = 0;
    _model = _model.copyWith(covers: const {}, sourceCovers: const {});
    _adapterRevision += 1;
    _cancelImportAdapter();
    _searchTimer?.cancel();
    for (final cancellation in _cancellations) {
      _bridge.cancel(id: cancellation);
    }
    _listeners.clear();
    _disposeBridgeIfIdle();
  }

  void _disposeBridgeIfIdle() {
    if (_closing && _activeEffects == 0 && !_bridgeDisposed) {
      _bridgeDisposed = true;
      _bridge.dispose();
    }
  }
}

/// Offered rows keep their places while previews arrive and counts change, so
/// a tap lands on the series it aimed at; newly offered series join the end.
List<SeriesCandidate> _stableCandidates(
  List<SeriesCandidate> shown,
  List<SeriesCandidate> offered,
) {
  final byId = {for (final candidate in offered) candidate.id: candidate};
  return List.unmodifiable([
    for (final candidate in shown) ?byId.remove(candidate.id),
    ...byId.values,
  ]);
}

/// The open collection is gone: its load reports it as missing.
const _collectionNotFound = CoreException.notFound('Collection not found.');

/// A collection change whose adapter a newer one replaced: it writes nothing.
final class _Superseded implements Exception {
  const _Superseded();
}
