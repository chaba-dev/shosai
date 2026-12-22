part of 'controller.dart';

typedef LibraryRemovalConfirmer = Future<bool> Function(
  FlutterLibraryBook book,
);
typedef LibraryImportPicker = Future<LibraryImportSelection?> Function();

/// Asks the reader to confirm they are 18 or older before adult free books
/// are shown; true only when they confirm.
typedef LibraryAdultConfirmer = Future<bool> Function();

/// Asks the reader for a collection's name, starting from [current], for a
/// new collection when [creating], and saying why the last name was
/// refused, if it was; null when they cancel.
typedef LibraryCollectionNamer = Future<String?> Function(
  String current, {
  required bool creating,
  String? refusal,
});

/// What the line above the New shelf says (RFD 29): how many cards match
/// another filter, if one is on; when the New files arrived, by connection;
/// and the connections, to name them as the reader did.
typedef LibraryNewLine = ({
  int? matching,
  List<NewArrivals> arrivals,
  List<LibraryConnection> sources,
});

/// What the reader picked in the collection picker: a collection's [id], or
/// null for a new one they will name.
typedef CollectionPick = ({String? id});

/// Asks which collection to add [books] books to, from [collections] by
/// name, with those in [containing] checked; null when the reader cancels.
typedef LibraryCollectionPicker = Future<CollectionPick?> Function(
  List<CollectionSummary> collections, {
  required Set<String> containing,
  required int books,
});

/// Asks the reader to confirm deleting the collection named [name].
typedef LibraryCollectionDeleteConfirmer = Future<bool> Function(String name);

/// A storage connection Add books or Settings can start: device folders on
/// desktop, and storage accounts everywhere.
enum LibraryConnectionKind { folder, dropbox, googleDrive }

/// Opens the connections in Settings, starting the given connection when
/// there is one, or else showing one that must be reconnected.
typedef LibraryConnectionsManager = void Function(LibraryConnectionKind? start);
typedef LibraryImportRunner = Future<FlutterImportReport> Function(
  ShosaiRecords records,
  BigInt cancellation,
);
typedef LibraryBookOpener = Future<void> Function(FlutterLibraryBook book);
typedef LibraryReaderSaveDrainer = Future<void> Function(int bookId);
typedef LibraryImportAdapterCanceller = void Function();
typedef LibraryCoverEvicter = void Function(Uint8List bytes);
typedef LibraryProviderCleanupRetrier = Future<bool> Function();
void _ignoreImportAdapterCancellation() {}
void _ignoreCoverEviction(Uint8List _) {}
Future<bool> _ignoreProviderCleanupRetry() async => false;

Future<bool> _declineAdult() async => false;

/// The number of books one library page holds.
///
/// The controller requests this many books per page; the next page is asked
/// for as the shelf scrolls toward its end.
const int libraryPageSize = 50;

/// Which composition the collection column shows.
///
/// The pinned Iced `library_collection` (`crates/shosai-app/src/app.rs:7124`)
/// picks between these shapes in this order: a first-page load is the skeleton
/// grid, an empty result is the centred empty-library or no-matches
/// composition, and anything else is the grid with an optional failure alert
/// above it.
enum LibraryCollectionState {
  /// A first-page load is in flight: the reference's skeleton grid, which also
  /// replaces the grid while a search, filter or refresh reloads page one.
  loading,

  /// No books, no search and no format filter: the empty-library composition
  /// with its add-first-books action.
  empty,

  /// No books because a search or a format filter is active: the no-matches
  /// composition, which has no action.
  noMatches,

  /// Books to show. A failure is reported by the collection's alert above them
  /// instead of replacing them.
  ready,
}

final class LibraryImportSelection {
  const LibraryImportSelection({
    required this.paths,
    required this.managed,
    this.directory = false,
    this.handed = false,
    this.names,
    this.runner,
    this.cleanup,
    this.openSingleBook = false,
  }) : connect = null;

  /// Add books chose a connection rather than files: nothing is imported, and
  /// Settings opens on its sources and starts that connection.
  const LibraryImportSelection.connect(LibraryConnectionKind this.connect)
    : paths = const [],
      managed = false,
      directory = false,
      handed = false,
      names = null,
      runner = null,
      cleanup = null,
      openSingleBook = false;

  final List<String> paths;
  final bool managed;
  final bool directory;

  /// Files handed to Shōsai, by Choose files on a phone or tablet or by
  /// another app: saved to the _Save new books to_ location under their own
  /// names (RFD 12 outcome 6), not into private storage.
  final bool handed;

  /// For [handed] paths that do not carry the book's name, its name, one per
  /// path.
  final List<String>? names;
  final LibraryImportRunner? runner;
  final Future<void> Function()? cleanup;
  final LibraryConnectionKind? connect;

  /// Whether the one book this selection lands opens in the reader: a
  /// document another app handed to Shōsai is imported to be read now.
  final bool openSingleBook;
}

final class LibraryModel {
  const LibraryModel({
    this.books = const [],
    this.sourceFiles = const [],
    this.provisional = const [],
    this.showingScanShelf = false,
    this.scanReadEnabled = false,
    this.editions,
    this.activeSeries,
    this.series = const {},
    this.chapterPositions = const {},
    this.chapterUnits = const {},
    this.chapterAlternatives = const {},
    this.seriesLines = const {},
    this.newCards = const {},
    this.seriesGaps = const {},
    this.seriesCandidates = const [],
    this.view = FlutterLibraryView.books,
    this.collections,
    this.collectionBooks = const {},
    this.activeCollection,
    this.addingTo,
    this.addingHeld,
    this.covers = const {},
    this.sourceCovers = const {},
    this.coverRevision = 0,
    this.query = '',
    this.format,
    this.newOnly = false,
    this.newCount = 0,
    this.newLine,
    this.sort = FlutterLibrarySort.recent,
    this.layout = FlutterLibraryLayout.grid,
    this.groupSeries = true,
    this.seriesHidden = false,
    this.bookCount,
    this.continueReading,
    this.continueReadingNotes,
    this.settings,
    this.busy = false,
    this.savingReader = false,
    this.dataExport = DataExportStatus.idle,
    this.readerPlace,
    this.importing = false,
    this.loading = false,
    this.loadingMore = false,
    this.discoveryProgress,
    this.loaded = false,
    this.error,
    this.loadError,
    this.sourceWarning,
    this.sourcesRequireReconnect = false,
    this.pagingFailed = false,
    this.hasMore = false,
    this.failure = LibraryFailure.none,
    this.providerCleanupPending = false,
    this.managedFileDeletionPending = false,
    this.removingBookId,
    this.selection,
    this.selectionAnchor,
    this.selectingThrough = false,
    this.seriesPicker,
    this.seriesEdit,
  });

  final List<FlutterLibraryBook> books;
  final List<LibrarySourceFile> sourceFiles;
  final List<LibrarySourceFile> provisional;
  final bool showingScanShelf;
  final bool scanReadEnabled;
  final List<BookEdition>? editions;
  final SeriesSummary? activeSeries;
  final Map<String, SeriesSummary> series;
  final Map<String, List<String>> chapterPositions;

  /// The shelf each listed edition of a manga series stands on (RFD 24);
  /// empty on every other page.
  final Map<String, SeriesUnit> chapterUnits;

  /// Each card of the open manga series whose values count in different
  /// units, with those units (RFD 24); empty on every other page.
  final Map<String, List<SeriesPosition>> chapterAlternatives;

  /// The series line under each book card listed outside a series page
  /// (RFD 24), by edition.
  final Map<String, SeriesLine> seriesLines;

  /// How many New books (RFD 29) each listed card shows, by edition: one
  /// for a book, the New books it folds for a series; cards with none are
  /// left out.
  final Map<String, int> newCards;

  /// The gaps each shelf of the open manga series names (RFD 24); empty on
  /// every other page.
  final Map<SeriesUnit, SeriesGaps> seriesGaps;

  /// Creator-less ComicInfo series All books offers to group (RFD 24).
  final List<SeriesCandidate> seriesCandidates;

  /// The view under the Library header (RFD 24): every book, or the
  /// collections.
  final FlutterLibraryView view;

  /// The reader's collections by name, as the filter matches their names;
  /// null until a page has listed them.
  final List<CollectionSummary>? collections;

  /// The books whose covers [collections]' cards show, by book id.
  final Map<int, FlutterLibraryBook> collectionBooks;

  /// The open collection, whose books the shelf lists in its sort;
  /// null outside one.
  final CollectionSummary? activeCollection;

  /// The collection _Add from library_ chooses books for (RFD 24): every
  /// book shows, unfolded, in select mode, and the chosen ones join it.
  /// Null outside it.
  final CollectionSummary? addingTo;

  /// The keys of the files [addingTo] holds, read with the shelf's first
  /// page; null until then.
  final Set<String>? addingHeld;

  /// Whether [addingTo] already holds every one of a book's [files], so
  /// choosing it would add nothing. A file not yet read cannot be held.
  bool holdsFiles(SeriesFiles files) {
    final held = addingHeld;
    return held != null &&
        files.unread.isEmpty &&
        files.keys.isNotEmpty &&
        files.keys.every(held.contains);
  }

  /// [holdsFiles] for [edition]'s files as the shelf shows them.
  bool holds(BookEdition edition) =>
      holdsFiles(seriesFilesOf(edition, const {}));

  /// Whether the Collections grid shows instead of a shelf of books.
  bool get showingCollections =>
      view == FlutterLibraryView.collections &&
      activeCollection == null &&
      activeSeries == null &&
      addingTo == null;

  int get shelfLength => editions?.length ?? books.length;
  final Map<int, Uint8List> covers;

  /// Preview covers of unopened files, by locator.
  final Map<BookLocator, Uint8List> sourceCovers;
  final int coverRevision;
  final String query;
  final FlutterBookFormat? format;

  /// Whether the shelf lists only New books (RFD 29), beside [format].
  final bool newOnly;

  /// How many cards in the library are New (RFD 29), before series fold and
  /// any filter: the New chip's count, which shows the chip while above 0.
  final int newCount;

  /// What the line above the New shelf says; null while New is off, and
  /// until the New shelf's first page is read.
  final LibraryNewLine? newLine;

  /// The shelf's order.
  final FlutterLibrarySort sort;

  /// Whether the books show as a shelf of covers or as rows.
  final FlutterLibraryLayout layout;

  /// Whether All books folds each series into one card (RFD 24).
  final bool groupSeries;

  /// Whether the shown first page of All books, read unfiltered with series
  /// grouped and Hide 18+ on, had books but no cards: each folds into a
  /// series an 18+ book hides.
  final bool seriesHidden;

  /// How many books the whole library holds, as the last page reported it;
  /// null until a page has said.
  final int? bookCount;

  /// The book last opened for reading and not yet finished, as the last page
  /// reported it, whatever the shelf's query, format and order.
  final FlutterLibraryBook? continueReading;

  /// [continueReading]'s notes: the hero's quote and its Notes count.
  final FlutterNotesSummary? continueReadingNotes;

  final FlutterReaderSettings? settings;
  final bool busy;

  /// The reader has gone, but its writes and shelf refresh still own the
  /// shelf. Read can queue; mutations must still wait for [busy] to clear.
  final bool savingReader;
  final DataExportStatus dataExport;

  /// The destination owned by the admitted Read, not a later queued choice.
  final ReaderPlace? readerPlace;

  /// True while the add-books import is the foreground operation.
  ///
  /// The header's add-books action becomes the cancel action for this effect
  /// only; a library load is cancellable through the header's separate cancel
  /// action instead, so the two states are deliberately distinct.
  final bool importing;

  /// True while a library load effect is in flight.
  ///
  /// A load is the one effect that owns this flag, and only a completion that
  /// still owns the current load revision clears it, so a superseded load
  /// cannot end the skeleton a newer load started.
  final bool loading;

  /// True while the in-flight load appends a later page instead of page one.
  ///
  /// The reference's skeleton branch is `library_loading && library_offset ==
  /// 0`: a later page keeps the grid and shows its loading-more state instead.
  final bool loadingMore;

  final LibraryDiscoveryProgress? discoveryProgress;

  final bool loaded;
  final String? error;
  final String? loadError;

  /// A partial source scan failed; healthy books and paging remain available.
  final String? sourceWarning;
  final bool sourcesRequireReconnect;

  /// A source authorization failure needs Settings, not another scan. First-
  /// page and mutation failures take precedence; paging has its own retry row.
  bool get reconnectRequired =>
      sourcesRequireReconnect &&
      error == null &&
      (loadError == null || pagingFailed);

  /// True when the last load failure was an appended page rather than page one.
  ///
  /// A paging failure keeps the loaded collection and its next page advertised,
  /// so its recovery is the collection's alert at the paging row: it retries
  /// the page that failed instead of reloading the collection.
  final bool pagingFailed;

  String? get displayError => error ?? loadError ?? sourceWarning;
  final bool hasMore;
  final LibraryFailure failure;
  final bool providerCleanupPending;
  final bool managedFileDeletionPending;

  /// The book whose confirmed removal is in flight, or null.
  ///
  /// The card shows the reference's removal-pending state for this book while
  /// the controller-owned removal effect runs; only the controller sets it, and
  /// only after the confirmation, so a cancelled confirmation leaves no card
  /// pending.
  final int? removingBookId;

  /// The edition ids chosen in select mode, loaded or not; null outside it.
  final Set<String>? selection;

  /// The book a Select through… range starts from: the last one chosen.
  final String? selectionAnchor;

  /// Select through… is armed: the next book chosen ends the range.
  final bool selectingThrough;

  /// The open series picker's search; null while no picker is open.
  final SeriesPickerState? seriesPicker;

  /// The open _Edit series_ dialog's book, as last read; null when closed.
  final SeriesEditState? seriesEdit;

  /// Which composition the collection column shows.
  LibraryCollectionState get collectionState {
    // Closing refreshes progress behind the existing cards: replacing them
    // with a skeleton would cancel a Read gesture that has already started.
    if (loading && !loadingMore && !savingReader && !showingScanShelf) {
      return LibraryCollectionState.loading;
    }
    if (provisional.isNotEmpty ||
        (editions?.isNotEmpty ??
            (books.isNotEmpty || sourceFiles.isNotEmpty))) {
      return LibraryCollectionState.ready;
    }
    if (loading && showingScanShelf) return LibraryCollectionState.loading;
    // A collection's books are not filtered by New.
    if (seriesHidden ||
        (query.isEmpty &&
            format == null &&
            (!newOnly || activeCollection != null))) {
      return LibraryCollectionState.empty;
    }
    return LibraryCollectionState.noMatches;
  }

  /// The book the Continue reading hero shows, or null.
  ///
  /// The store picks the book last opened for reading whose progress is still
  /// below 1.0, so a finished book and a book never opened are both skipped,
  /// and the shelf's order cannot change it. The hero hides while a search or
  /// a format or New filter is active, because the shelf is then a list of
  /// results.
  /// The card dispatches the book it was built with, so a later reload cannot
  /// change which book opens.
  FlutterLibraryBook? get continueBook =>
      query.isNotEmpty || format != null || newOnly ? null : continueReading;

  LibraryModel copyWith({
    List<FlutterLibraryBook>? books,
    List<LibrarySourceFile>? sourceFiles,
    List<LibrarySourceFile>? provisional,
    bool? showingScanShelf,
    bool? scanReadEnabled,
    Object? editions = _same,
    Object? activeSeries = _same,
    Map<String, SeriesSummary>? series,
    Map<String, List<String>>? chapterPositions,
    Map<String, SeriesUnit>? chapterUnits,
    Map<String, List<SeriesPosition>>? chapterAlternatives,
    Map<String, SeriesLine>? seriesLines,
    Map<String, int>? newCards,
    Map<SeriesUnit, SeriesGaps>? seriesGaps,
    List<SeriesCandidate>? seriesCandidates,
    FlutterLibraryView? view,
    Object? collections = _same,
    Map<int, FlutterLibraryBook>? collectionBooks,
    Object? activeCollection = _same,
    Object? addingTo = _same,
    Object? addingHeld = _same,
    Map<int, Uint8List>? covers,
    Map<BookLocator, Uint8List>? sourceCovers,
    int? coverRevision,
    String? query,
    Object? format = _same,
    bool? newOnly,
    int? newCount,
    Object? newLine = _same,
    FlutterLibrarySort? sort,
    FlutterLibraryLayout? layout,
    bool? groupSeries,
    bool? seriesHidden,
    Object? bookCount = _same,
    Object? continueReading = _same,
    Object? continueReadingNotes = _same,
    Object? settings = _same,
    bool? busy,
    bool? savingReader,
    DataExportStatus? dataExport,
    Object? readerPlace = _same,
    bool? importing,
    bool? loading,
    bool? loadingMore,
    Object? discoveryProgress = _same,
    bool? loaded,
    Object? error = _same,
    Object? loadError = _same,
    Object? sourceWarning = _same,
    bool? sourcesRequireReconnect,
    bool? pagingFailed,
    bool? hasMore,
    LibraryFailure? failure,
    bool? providerCleanupPending,
    bool? managedFileDeletionPending,
    Object? removingBookId = _same,
    Object? selection = _same,
    Object? selectionAnchor = _same,
    bool? selectingThrough,
    Object? seriesPicker = _same,
    Object? seriesEdit = _same,
  }) => LibraryModel(
    books: books ?? this.books,
    sourceFiles: sourceFiles ?? this.sourceFiles,
    provisional: provisional ?? this.provisional,
    showingScanShelf: showingScanShelf ?? this.showingScanShelf,
    scanReadEnabled: scanReadEnabled ?? this.scanReadEnabled,
    editions: identical(editions, _same)
        ? this.editions
        : editions as List<BookEdition>?,
    activeSeries: identical(activeSeries, _same)
        ? this.activeSeries
        : activeSeries as SeriesSummary?,
    series: series ?? this.series,
    chapterPositions: chapterPositions ?? this.chapterPositions,
    chapterUnits: chapterUnits ?? this.chapterUnits,
    chapterAlternatives: chapterAlternatives ?? this.chapterAlternatives,
    seriesLines: seriesLines ?? this.seriesLines,
    newCards: newCards ?? this.newCards,
    seriesGaps: seriesGaps ?? this.seriesGaps,
    seriesCandidates: seriesCandidates ?? this.seriesCandidates,
    view: view ?? this.view,
    collections: identical(collections, _same)
        ? this.collections
        : collections as List<CollectionSummary>?,
    collectionBooks: collectionBooks ?? this.collectionBooks,
    activeCollection: identical(activeCollection, _same)
        ? this.activeCollection
        : activeCollection as CollectionSummary?,
    addingTo: identical(addingTo, _same)
        ? this.addingTo
        : addingTo as CollectionSummary?,
    addingHeld: identical(addingHeld, _same)
        ? this.addingHeld
        : addingHeld as Set<String>?,
    covers: covers ?? this.covers,
    sourceCovers: sourceCovers ?? this.sourceCovers,
    coverRevision: coverRevision ?? this.coverRevision,
    query: query ?? this.query,
    format: identical(format, _same)
        ? this.format
        : format as FlutterBookFormat?,
    newOnly: newOnly ?? this.newOnly,
    newCount: newCount ?? this.newCount,
    newLine: identical(newLine, _same)
        ? this.newLine
        : newLine as LibraryNewLine?,
    sort: sort ?? this.sort,
    layout: layout ?? this.layout,
    groupSeries: groupSeries ?? this.groupSeries,
    seriesHidden: seriesHidden ?? this.seriesHidden,
    bookCount: identical(bookCount, _same) ? this.bookCount : bookCount as int?,
    continueReading: identical(continueReading, _same)
        ? this.continueReading
        : continueReading as FlutterLibraryBook?,
    continueReadingNotes: identical(continueReadingNotes, _same)
        ? this.continueReadingNotes
        : continueReadingNotes as FlutterNotesSummary?,
    settings: identical(settings, _same)
        ? this.settings
        : settings as FlutterReaderSettings?,
    busy: busy ?? this.busy,
    savingReader: savingReader ?? this.savingReader,
    dataExport: dataExport ?? this.dataExport,
    readerPlace: identical(readerPlace, _same)
        ? this.readerPlace
        : readerPlace as ReaderPlace?,
    importing: importing ?? this.importing,
    loading: loading ?? this.loading,
    loadingMore: loadingMore ?? this.loadingMore,
    discoveryProgress: identical(discoveryProgress, _same)
        ? this.discoveryProgress
        : discoveryProgress as LibraryDiscoveryProgress?,
    loaded: loaded ?? this.loaded,
    error: identical(error, _same) ? this.error : error as String?,
    loadError: identical(loadError, _same)
        ? this.loadError
        : loadError as String?,
    sourceWarning: identical(sourceWarning, _same)
        ? this.sourceWarning
        : sourceWarning as String?,
    sourcesRequireReconnect:
        sourcesRequireReconnect ?? this.sourcesRequireReconnect,
    pagingFailed: pagingFailed ?? this.pagingFailed,
    hasMore: hasMore ?? this.hasMore,
    failure: failure ?? this.failure,
    providerCleanupPending:
        providerCleanupPending ?? this.providerCleanupPending,
    managedFileDeletionPending:
        managedFileDeletionPending ?? this.managedFileDeletionPending,
    removingBookId: identical(removingBookId, _same)
        ? this.removingBookId
        : removingBookId as int?,
    selection: identical(selection, _same)
        ? this.selection
        : selection as Set<String>?,
    selectionAnchor: identical(selectionAnchor, _same)
        ? this.selectionAnchor
        : selectionAnchor as String?,
    selectingThrough: selectingThrough ?? this.selectingThrough,
    seriesPicker: identical(seriesPicker, _same)
        ? this.seriesPicker
        : seriesPicker as SeriesPickerState?,
    seriesEdit: identical(seriesEdit, _same)
        ? this.seriesEdit
        : seriesEdit as SeriesEditState?,
  );
}

enum LibraryFailure {
  none,
  load,
  import,
  removal,
  settings,
  series,
  collection,

  /// A genre correction could not be written; the reader corrects again on
  /// the shelf as it is now.
  genres,

  /// The open collection's sort could not be saved; the reader's next sort
  /// saved there ends it.
  collectionSort,

  /// _Mark all as seen_ could not be saved; Retry marks again.
  seen,
}

const _same = Object();
