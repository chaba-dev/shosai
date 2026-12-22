part of 'controller.dart';

enum DataExportStatus { idle, saving, saved, failed }

final class LibraryDataExportRequested extends LibraryMessage {
  const LibraryDataExportRequested();
}

final class _LibraryDataExportFinished extends LibraryMessage {
  const _LibraryDataExportFinished(this.status);
  final DataExportStatus status;
}

final class _LibrarySeriesBackfilled extends LibraryMessage {
  const _LibrarySeriesBackfilled();
}

/// A background catalog genre pass (RFD 25) changed books' genres.
final class _LibraryCatalogGenresChanged extends LibraryMessage {
  const _LibraryCatalogGenresChanged();
}

/// The reader accepts a creator-less ComicInfo series as one series.
final class LibrarySeriesAccepted extends LibraryMessage {
  const LibrarySeriesAccepted(this.candidate);
  final SeriesCandidate candidate;
}

/// The reader treats the runs of one series name as one series (RFD 24).
final class LibrarySeriesRunsMerged extends LibraryMessage {
  const LibrarySeriesRunsMerged(this.candidate);
  final SeriesCandidate candidate;
}

/// The reader undoes _Treat as one series_, or runs they merged by hand,
/// with _Use source metadata_ (RFD 24).
final class LibrarySeriesSourceRestored extends LibraryMessage {
  const LibrarySeriesSourceRestored(this.series);
  final SeriesSummary series;
}

/// The reader asks to name a series (RFD 24).
final class LibrarySeriesRenameRequested extends LibraryMessage {
  const LibrarySeriesRenameRequested(this.series);
  final SeriesSummary series;
}

/// The reader named [series] [name] as [naming] showed it; the decision its
/// Retry repeats, against the same series.
final class LibrarySeriesRenamed extends LibraryMessage {
  const LibrarySeriesRenamed(this.series, this.name, this.naming);
  final SeriesSummary series;
  final String name;
  final SeriesNaming naming;
}

/// The reader clears the name they gave [series] (RFD 24).
final class LibrarySeriesNameCleared extends LibraryMessage {
  const LibrarySeriesNameCleared(this.series);
  final SeriesSummary series;
}

/// The reader undoes an accepted series; its books return to the shelf.
final class LibrarySeriesUngrouped extends LibraryMessage {
  const LibrarySeriesUngrouped(this.series);
  final SeriesSummary series;
}

final class _LibrarySeriesDecisionFinished extends LibraryMessage {
  const _LibrarySeriesDecisionFinished(
    this.revision,
    this.decision,
    this.error,
  );

  /// The adapter revision the decision started under; a later intent
  /// supersedes it.
  final int revision;

  /// The series decision that finished, such as [LibrarySeriesAccepted].
  final LibraryMessage decision;
  final String? error;
}

/// Select mode starts, with [editionId] chosen when a long press started it.
/// Shows every book or the collections under the Library header (RFD 24).
final class LibraryViewChanged extends LibraryMessage {
  const LibraryViewChanged(this.view);
  final FlutterLibraryView view;
}

/// Opens [collection]'s page; null returns to Collections.
final class LibraryCollectionSelected extends LibraryMessage {
  const LibraryCollectionSelected(this.collection);
  final CollectionSummary? collection;
}

/// The open collection's page sorts by [sort] from now on; the collection
/// keeps it, and page one reloads in it.
final class LibraryCollectionSortChanged extends LibraryMessage {
  const LibraryCollectionSortChanged(this.sort);
  final CollectionSort sort;
}

/// The reader's sort choice [revision] for [collection] was saved, or
/// failed with [error].
final class _LibraryCollectionSortSaved extends LibraryMessage {
  const _LibraryCollectionSortSaved(this.revision, this.collection, this.error);
  final int revision;
  final String collection;
  final String? error;
}

/// Asks for a name, then creates an empty collection with it.
final class LibraryCollectionCreateRequested extends LibraryMessage {
  const LibraryCollectionCreateRequested();
}

/// Asks for [collection]'s new name, then renames it.
final class LibraryCollectionRenameRequested extends LibraryMessage {
  const LibraryCollectionRenameRequested(this.collection);
  final CollectionSummary collection;
}

/// Asks to confirm, then deletes [collection]; its books stay.
final class LibraryCollectionDeleteRequested extends LibraryMessage {
  const LibraryCollectionDeleteRequested(this.collection);
  final CollectionSummary collection;
}

/// Add the books [editionIds], in that order, to a collection the reader
/// picks, or to a new one they name, naming the files [files] showed for
/// them when chosen. Null adds the selection, in shelf order.
final class LibraryCollectionAddRequested extends LibraryMessage {
  const LibraryCollectionAddRequested([this.editionIds, this.files]);
  final List<String>? editionIds;
  final Map<String, SeriesFiles>? files;
}

/// The open collection's _Add from library_ (RFD 24): every book shows in
/// select mode, and the chosen ones join that collection.
final class LibraryCollectionAddFromLibraryRequested extends LibraryMessage {
  const LibraryCollectionAddFromLibraryRequested();
}

/// Add every book on [series]' page, in that page's order, to a collection
/// the reader picks (RFD 24).
final class LibraryCollectSeriesRequested extends LibraryMessage {
  const LibraryCollectSeriesRequested(this.series);
  final SeriesSummary series;
}

/// The collection page a card was shown on: its [collection] and the
/// [snapshot] of its membership, against which a change to the
/// card is checked, so a change made since is refused.
typedef CollectionShown = ({String collection, String snapshot});

/// Take the cards [editionIds], as [shown] showed them, out of their
/// collection together; the books stay in the library. Null takes the
/// selection out, as the page it was chosen on showed it.
final class LibraryCollectionRemoveRequested extends LibraryMessage {
  const LibraryCollectionRemoveRequested([this.editionIds, this.shown]);
  final List<String>? editionIds;
  final CollectionShown? shown;
}

/// A change to a collection or its books ended; [error] says why it
/// failed.
final class _LibraryCollectionDecisionFinished extends LibraryMessage {
  const _LibraryCollectionDecisionFinished(
    this.revision,
    this.decision,
    this.error,
  );
  final int revision;
  final LibraryMessage decision;
  final String? error;
}

final class LibrarySelectionStarted extends LibraryMessage {
  const LibrarySelectionStarted([this.editionId]);
  final String? editionId;
}

/// A book is chosen or unchosen in select mode. After Select through…, it
/// ends a range instead: every book from the last chosen one to it is chosen.
final class LibrarySelectionToggled extends LibraryMessage {
  const LibrarySelectionToggled(this.editionId);
  final String editionId;
}

/// The next book chosen ends a range from the last chosen book.
final class LibrarySelectThroughRequested extends LibraryMessage {
  const LibrarySelectThroughRequested();
}

/// Every book the shelf lists is chosen, loaded or not.
final class LibrarySelectAllRequested extends LibraryMessage {
  const LibrarySelectAllRequested();
}

/// Select all's ids for the shelf the reader chose it on. [selection] is
/// the selection it replaces: a later choice or another shelf supersedes it.
final class _LibrarySelectAllLoaded extends LibraryMessage {
  const _LibrarySelectAllLoaded(
    this.revision,
    this.selection,
    this.shelf,
    this.books,
    this.snapshot,
    this.error,
  );
  final int revision;
  final Set<String> selection;
  final (String, FlutterBookFormat?, bool, String?, String?) shelf;

  /// Every book the shelf lists, with its files as decisions name them.
  final Map<String, SeriesFiles> books;

  /// In a collection, the snapshot [books] were read under.
  final String? snapshot;
  final String? error;
}

/// The series picker's search text changed.
final class LibrarySeriesSearchRequested extends LibraryMessage {
  const LibrarySeriesSearchRequested(this.query);
  final String query;
}

final class _LibrarySeriesChoicesLoaded extends LibraryMessage {
  const _LibrarySeriesChoicesLoaded(
    this.revision,
    this.query,
    this.choices,
    this.error,
  );
  final int revision;
  final String query;
  final List<SeriesChoice> choices;
  final String? error;
}

/// The series picker closed, with or without a pick.
final class _LibrarySeriesPickerClosed extends LibraryMessage {
  const _LibrarySeriesPickerClosed();
}

/// Select mode ends without changing anything.
final class LibrarySelectionCancelled extends LibraryMessage {
  const LibrarySelectionCancelled();
}

/// Place books in a series the reader picks, or names: [editionIds], or the
/// selection when null. [files] names each book's files as the reader saw
/// them; without it, the files the selection showed, else as they are now.
final class LibrarySeriesAddRequested extends LibraryMessage {
  const LibrarySeriesAddRequested([this.editionIds, this.files]);
  final List<String>? editionIds;
  final Map<String, SeriesFiles>? files;
}

/// Take books out of the open series: [editionIds], or the selection when
/// null. [files] is as for [LibrarySeriesAddRequested].
final class LibrarySeriesRemoveRequested extends LibraryMessage {
  const LibrarySeriesRemoveRequested([this.editionIds, this.files]);
  final List<String>? editionIds;
  final Map<String, SeriesFiles>? files;
}

/// Split the open series in two (RFD 24): [editionIds], or the selection
/// when null, go to one new series and its other books to another.
final class LibrarySeriesSplitRequested extends LibraryMessage {
  const LibrarySeriesSplitRequested([this.editionIds]);
  final List<String>? editionIds;
}

/// The split the reader named: [seriesId] into [groups], each the new
/// series' name and the member files it takes, as a Retry repeats it.
final class LibrarySeriesSplit extends LibraryMessage {
  const LibrarySeriesSplit(this.seriesId, this.groups);
  final String seriesId;
  final List<({String name, List<String> files})> groups;
}

/// The reader clears the split that made [series] (RFD 24): its books go
/// back to the series it split.
final class LibrarySeriesSplitCleared extends LibraryMessage {
  const LibrarySeriesSplitCleared(this.series);
  final SeriesSummary series;
}

/// Open _Edit series_ (RFD 24) for [edition], whose files the shelf showed
/// as [files].
final class LibrarySeriesEditRequested extends LibraryMessage {
  const LibrarySeriesEditRequested(this.edition, this.files);
  final BookEdition edition;
  final SeriesFiles files;
}

/// In _Edit series_, reject [assertion], or restore it when it is rejected.
/// The reader asked to correct [edition]'s genres: _Edit genres_ (RFD 25).
final class LibraryGenreEditRequested extends LibraryMessage {
  const LibraryGenreEditRequested(this.edition);
  final BookEdition edition;
}

final class _LibraryGenreEditFinished extends LibraryMessage {
  const _LibraryGenreEditFinished(this.revision, this.changed, this.error);
  final int revision;

  /// A correction was written, so the shelf and Search read again.
  final bool changed;
  final String? error;
}

final class LibrarySeriesEditAssertionToggled extends LibraryMessage {
  const LibrarySeriesEditAssertionToggled(this.assertion);
  final SeriesAssertion assertion;
}

/// In _Edit series_, take the book out of the series [seriesId].
final class LibrarySeriesEditRemoveRequested extends LibraryMessage {
  const LibrarySeriesEditRemoveRequested(this.seriesId);
  final String seriesId;
}

/// In _Edit series_, leave for the page of [series] once the dialog closes.
final class LibrarySeriesEditOpenRequested extends LibraryMessage {
  const LibrarySeriesEditOpenRequested(this.series);
  final SeriesSummary series;
}

/// The files _Edit series_ decides about, read as it opened.
final class _LibrarySeriesEditPrepared extends LibraryMessage {
  const _LibrarySeriesEditPrepared(
    this.revision,
    this.editionId,
    this.shown,
    this.files,
  );
  final int revision;
  final String editionId;

  /// The files the book's card showed, whose series the dialog reads.
  final List<String> shown;
  final List<String> files;
}

/// The book's series and assertions, read for the open _Edit series_;
/// [error] is why the read, or the correction before it, failed.
final class _LibrarySeriesEditRead extends LibraryMessage {
  const _LibrarySeriesEditRead(
    this.revision,
    this.lines,
    this.assertions,
    this.error, {
    this.corrected = false,
  });
  final int revision;
  final List<SeriesEditLine>? lines;
  final List<SeriesAssertion> assertions;
  final String? error;

  /// A correction succeeded before this read.
  final bool corrected;
}

/// The reader left _Edit series_; a correction may still be written.
final class _LibrarySeriesEditDismissed extends LibraryMessage {
  const _LibrarySeriesEditDismissed();
}

/// _Edit series_ closed.
final class _LibrarySeriesEditClosed extends LibraryMessage {
  const _LibrarySeriesEditClosed();
}

/// The _Edit series_ effect ended with [outcome], or with [error].
final class _LibrarySeriesEditFinished extends LibraryMessage {
  const _LibrarySeriesEditFinished(
    this.revision,
    this.edition,
    this.files,
    this.outcome,
    this.error,
  );
  final int revision;
  final BookEdition edition;

  /// The files the book's card showed when the dialog opened.
  final SeriesFiles files;
  final SeriesEditOutcome? outcome;
  final String? error;
}

/// Merge [series] into another series the reader picks.
final class LibrarySeriesMergeRequested extends LibraryMessage {
  const LibrarySeriesMergeRequested(this.series);
  final SeriesSummary series;
}

final class LibrarySeriesSelected extends LibraryMessage {
  const LibrarySeriesSelected(this.series);
  final SeriesSummary? series;
}

sealed class LibraryMessage {
  const LibraryMessage();
}

final class LibraryEditionOpened extends LibraryMessage {
  const LibraryEditionOpened(this.edition, {this.choose = false});
  final BookEdition edition;
  final bool choose;
}

/// A Read queued while the reader's saves drain, still bound to the
/// collection whose page it came from; null for any other shelf.
final class _LibraryQueuedEditionOpened extends LibraryEditionOpened {
  const _LibraryQueuedEditionOpened(super.edition, this.collection);
  final String? collection;
}

final class LibraryStarted extends LibraryMessage {
  const LibraryStarted();
}

final class LibraryRefreshed extends LibraryMessage {
  const LibraryRefreshed();
}

/// The app came back to the foreground (or its window regained focus): the
/// library rescans its sources unless it did so a moment ago, so books added
/// to Dropbox, Drive or a folder elsewhere appear without a Refresh button.
final class LibraryResumed extends LibraryMessage {
  const LibraryResumed();
}

final class LibraryMoreRequested extends LibraryMessage {
  const LibraryMoreRequested();
}

final class LibraryRetryRequested extends LibraryMessage {
  const LibraryRetryRequested();
}

/// The paging row's recovery: retry the page an appended load failed to add.
///
/// It is a separate intent from [LibraryRetryRequested] because the collection
/// alert above the grid recovers a mutation (an import, a removal, a settings
/// save) or a collection-level load, while the paging row recovers only the
/// page it asked for. Sharing one intent would let the paging row's Retry run
/// an unrelated mutation's recovery and vice versa.
final class LibraryMoreRetryRequested extends LibraryMessage {
  const LibraryMoreRetryRequested();
}

final class LibraryCleanupRetryRequested extends LibraryMessage {
  const LibraryCleanupRetryRequested();
}

final class LibraryManagedDeletionNoticeDismissed extends LibraryMessage {
  const LibraryManagedDeletionNoticeDismissed();
}

final class LibraryQueryChanged extends LibraryMessage {
  const LibraryQueryChanged(this.query);
  final String query;
}

final class LibraryFormatChanged extends LibraryMessage {
  const LibraryFormatChanged(this.format);
  final FlutterBookFormat? format;
}

/// The New chip (RFD 29) turned the New filter on or off.
final class LibraryNewOnlyChanged extends LibraryMessage {
  const LibraryNewOnlyChanged(this.newOnly);
  final bool newOnly;
}

/// _Mark all as seen_ (RFD 29): clear every New mark on this device,
/// including those of books a filter hides.
final class LibraryMarkAllSeenRequested extends LibraryMessage {
  const LibraryMarkAllSeenRequested();
}

/// _Mark all as seen_ finished, or failed with [error].
final class _LibraryMarkedAllSeen extends LibraryMessage {
  const _LibraryMarkedAllSeen(this.error);
  final String? error;
}

/// The shelf's order changed; page one reloads in the new order.
final class LibrarySortChanged extends LibraryMessage {
  const LibrarySortChanged(this.sort);
  final FlutterLibrarySort sort;
}

/// The books show as a shelf of covers or as rows; the choice is saved with
/// the settings.
final class LibraryLayoutChanged extends LibraryMessage {
  const LibraryLayoutChanged(this.layout);
  final FlutterLibraryLayout layout;
}

/// All books folds each series into one card, or shows every book on its
/// own (RFD 24, *Group series*); the choice is saved with the settings.
final class LibraryGroupSeriesChanged extends LibraryMessage {
  const LibraryGroupSeriesChanged(this.group);
  final bool group;
}

/// The reader's Display panel changed settings the library saves: the
/// theme, the EPUB text size and line spacing, or the Pages setting (two pages
/// side by side, or one). Null fields are unchanged.
final class LibraryDisplayChanged extends LibraryMessage {
  const LibraryDisplayChanged({
    this.theme,
    this.fontSize,
    this.lineSpacing,
    this.twoPages,
    this.pageTurn,
    this.progress,
    this.zonesHintDismissed,
  });
  final String? theme;
  final double? fontSize;
  final double? lineSpacing;
  final bool? twoPages;
  final FlutterPageTurn? pageTurn;
  final FlutterReaderProgress? progress;
  final bool? zonesHintDismissed;
}

/// Save the settings again after their last write failed.
final class LibrarySettingsSaveRetried extends LibraryMessage {
  const LibrarySettingsSaveRetried();
}

/// The failed settings write's report was dismissed.
final class LibrarySettingsFailureDismissed extends LibraryMessage {
  const LibrarySettingsFailureDismissed();
}

final class LibraryImportRequested extends LibraryMessage {
  const LibraryImportRequested();
}

/// A generation-guarded platform intake completion; the controller owns it.
final class _LibraryDocumentsOpened extends LibraryMessage {
  const _LibraryDocumentsOpened(this.paths);
  final List<String> paths;
}

final class LibraryCoverRequested extends LibraryMessage {
  const LibraryCoverRequested(this.bookId);
  final int bookId;
}

final class LibrarySourceCoverRequested extends LibraryMessage {
  const LibrarySourceCoverRequested(this.locator);
  final BookLocator locator;
}

final class LibraryOperationCancelled extends LibraryMessage {
  const LibraryOperationCancelled();
}

final class LibraryBookOpened extends LibraryMessage {
  const LibraryBookOpened(this.book, {this.place});
  final FlutterLibraryBook book;
  final ReaderPlace? place;
}

final class LibrarySourceFileOpened extends LibraryMessage {
  const LibrarySourceFileOpened(this.file);
  final LibrarySourceFile file;
}

final class _LibrarySourceFileAdmitted extends LibraryMessage {
  const _LibrarySourceFileAdmitted(this.book, this.revision, {this.editionId});
  final FlutterLibraryBook book;
  final int revision;
  final String? editionId;
}

final class LibraryBookRemovalRequested extends LibraryMessage {
  const LibraryBookRemovalRequested(this.book);
  final FlutterLibraryBook book;
}

final class LibraryBookKeepRequested extends LibraryMessage {
  const LibraryBookKeepRequested(this.book);
  final FlutterLibraryBook book;
}

final class LibraryConnectionsRequested extends LibraryMessage {
  const LibraryConnectionsRequested({this.start});

  /// The connection to start once Settings shows them, if any.
  final LibraryConnectionKind? start;
}

final class _LibraryDiscoveryProgressed extends LibraryMessage {
  const _LibraryDiscoveryProgressed(this.revision, this.progress);
  final int revision;
  final LibraryDiscoveryProgress progress;
}

final class _LibraryLoaded extends LibraryMessage {
  const _LibraryLoaded(
    this.revision,
    this.page,
    this.settings,
    this.append,
    this.cancellation,
    this.sort,
    this.sourceFiles, {
    this.cached = false,
    this.editions,
    this.series = const {},
    this.chapterPositions = const {},
    this.chapterUnits = const {},
    this.chapterAlternatives = const {},
    this.seriesLines = const {},
    this.newCards = const {},
    this.newCount,
    this.newLine,
    this.seriesGaps = const {},
    this.seriesCandidates = const [],
    this.editionSnapshot,
    this.listings = const {},
    this.discoveryError,
    this.sourceWarning,
    this.sourcesRequireReconnect = false,
    this.activeSeries,
    this.collections,
    this.collectionBooks = const {},
    this.openCollection,
    this.editionSort,
    this.addingHeld,
  });
  final int revision;
  final FlutterLibraryPage page;
  final FlutterReaderSettings? settings;
  final bool append;
  final BigInt cancellation;

  /// The order [page] is listed in.
  final FlutterLibrarySort sort;
  final List<LibrarySourceFile> sourceFiles;
  final bool cached;
  final List<BookEdition>? editions;
  final Map<String, SeriesSummary> series;
  final Map<String, List<String>> chapterPositions;
  final Map<String, SeriesUnit> chapterUnits;
  final Map<String, List<SeriesPosition>> chapterAlternatives;
  final Map<String, SeriesLine> seriesLines;
  final Map<String, int> newCards;

  /// The library's New count from the load's first page; null when no page
  /// read counted it, such as an append or a collection's page.
  final int? newCount;

  /// What the line above the New shelf says, from the load's first page;
  /// null without the New filter and on an append.
  final LibraryNewLine? newLine;

  /// The gaps each shelf of the open manga series names, from its first page.
  final Map<SeriesUnit, SeriesGaps> seriesGaps;
  final List<SeriesCandidate> seriesCandidates;
  final String? editionSnapshot;
  final Map<String, int> listings;
  final String? discoveryError;
  final String? sourceWarning;
  final bool sourcesRequireReconnect;

  /// The open series as the core names it now, on its page.
  final SeriesSummary? activeSeries;

  /// The collections a first page of Collections listed with it; null
  /// elsewhere and on later pages.
  final List<CollectionSummary>? collections;

  /// The open collection's name and count, read with its first page.
  final CollectionSummary? openCollection;

  /// The sort the collection's pages were read in; null outside one.
  final CollectionSort? editionSort;

  /// The books whose covers [collections]' cards show, by book id.
  final Map<int, FlutterLibraryBook> collectionBooks;

  /// The keys of the files the collection _Add from library_ adds to holds,
  /// read with its first page; null elsewhere.
  final Set<String>? addingHeld;
}

/// The load of the open collection found it gone.
final class _LibraryCollectionMissing extends LibraryMessage {
  const _LibraryCollectionMissing(this.revision, this.cancellation);
  final int revision;
  final BigInt cancellation;
}

final class _LibraryProvisional extends LibraryMessage {
  const _LibraryProvisional(this.revision, this.files);
  final int revision;
  final List<LibrarySourceFile> files;
}

final class _LibrarySettingsLoaded extends LibraryMessage {
  const _LibrarySettingsLoaded(this.revision, this.settings);
  final int revision;
  final FlutterReaderSettings settings;
}

/// A field on the settings page changed.
final class LibrarySettingsChanged extends LibraryMessage {
  const LibrarySettingsChanged(this.settings);
  final FlutterReaderSettings settings;
}

/// Settings asked to show or hide adult free books. Showing them waits for
/// the reader to confirm they are 18 or older.
final class LibraryShowAdultRequested extends LibraryMessage {
  const LibraryShowAdultRequested(this.show);
  final bool show;
}

/// Show 18+ free books after its confirmation, or off; the only path that
/// changes it, so a stale settings snapshot cannot turn it back on.
final class _LibraryShowAdultSet extends LibraryMessage {
  const _LibraryShowAdultSet(this.show);
  final bool show;
}

final class _LibraryAdultConfirmed extends LibraryMessage {
  const _LibraryAdultConfirmed(this.confirmed);
  final bool confirmed;
}

/// A settings write finished, with its error if it failed.
final class _LibrarySettingsSaved extends LibraryMessage {
  const _LibrarySettingsSaved(
    this.error, {
    required this.notify,
    required this.hideAdult,
  });
  final String? error;

  /// The Hide 18+ value this write carried.
  final bool hideAdult;

  /// Whether the write carried a change from the settings page, whose
  /// success is reported.
  final bool notify;
}

final class _LibraryFailed extends LibraryMessage {
  const _LibraryFailed(
    this.revision,
    this.error,
    this.failure,
    this.cancellation, {
    this.append = false,
  });
  final int revision;
  final String error;
  final LibraryFailure failure;
  final BigInt cancellation;

  /// Whether the failed load was appending a later page rather than page one.
  final bool append;
}

final class _LibraryDebounceElapsed extends LibraryMessage {
  const _LibraryDebounceElapsed(this.revision);
  final int revision;
}

final class _LibraryMutationCompleted extends LibraryMessage {
  const _LibraryMutationCompleted({
    required this.failure,
    this.error,
    this.cancellation,
    this.refresh = false,
    this.managedFileDeletionPending = false,
    this.notice,
    this.open,
    this.removedBookId,
  });
  final LibraryFailure failure;
  final String? error;
  final BigInt? cancellation;
  final bool refresh;
  final bool managedFileDeletionPending;

  /// The book now absent from the library, even if file deletion is pending.
  final int? removedBookId;

  /// The brief success feedback for this mutation, or null.
  ///
  /// The notice travels on the completion message so the handler owns raising
  /// it: a completion that arrives after disposal never reports feedback for an
  /// operation whose controller is gone.
  final NoticeRequest? notice;

  /// The book this completed import hands to the reader, or null.
  ///
  /// A document opened in Shōsai from another app is imported to be read, so
  /// the one book it lands (new, or already in the library) opens as if its
  /// card had been tapped.
  final FlutterLibraryBook? open;
}

/// The add-books import effect has unwound.
///
/// The import's completion is its own transition: it clears the state the
/// header's cancel action renders, before the generic effect-finished message
/// updates the busy count.
final class _LibraryImportEnded extends LibraryMessage {
  const _LibraryImportEnded();
}

/// The removal confirmation accepted the request.
///
/// The confirmation is an effect result like any other: it reports back as a
/// typed message, and the handler owns the pending-card transition and starts
/// the removal effect. A declined or stale confirmation never reaches the
/// handler.
final class _LibraryRemovalConfirmed extends LibraryMessage {
  const _LibraryRemovalConfirmed(this.book);

  final FlutterLibraryBook book;
}

final class _LibraryBookUnlocked extends LibraryMessage {
  const _LibraryBookUnlocked(this.bookId, this.revision);
  final int bookId;
  final int revision;
}

final class _LibraryReaderDismissed extends LibraryMessage {
  const _LibraryReaderDismissed(this.revision);
  final int revision;
}

final class _LibraryReaderClosed extends LibraryMessage {
  const _LibraryReaderClosed(
    this.error, {
    this.next,
    this.finishAdmission = false,
  });
  final String? error;
  final LibraryMessage? next;
  final bool finishAdmission;
}

final class _LibraryEffectFinished extends LibraryMessage {
  const _LibraryEffectFinished({this.loading = false});
  final bool loading;
}

final class _LibraryCoverLoaded extends LibraryMessage {
  const _LibraryCoverLoaded(this.bookId, this.cover, this.cancellation);
  final int bookId;
  final Uint8List? cover;
  final BigInt cancellation;
}

final class _LibraryCoverFailed extends LibraryMessage {
  const _LibraryCoverFailed(this.bookId, this.cancellation);
  final int bookId;
  final BigInt cancellation;
}

final class _LibraryCoverEffectFinished extends LibraryMessage {
  const _LibraryCoverEffectFinished(this.bookId, this.cancellation);
  final int bookId;
  final BigInt cancellation;
}

final class _LibrarySourceCoverLoaded extends LibraryMessage {
  const _LibrarySourceCoverLoaded(this.locator, this.version, this.cover);
  final BookLocator locator;
  final (int?, String?) version;
  final Uint8List? cover;
}

final class _LibrarySourceCoverFailed extends LibraryMessage {
  const _LibrarySourceCoverFailed(this.locator, this.version);
  final BookLocator locator;
  final (int?, String?) version;
}

final class _LibrarySourceCoverEffectFinished extends LibraryMessage {
  const _LibrarySourceCoverEffectFinished(this.locator);
  final BookLocator locator;
}

/// An unopened file whose preview pass [pass] read and stored its preview.
final class _LibrarySourcePreviewed extends LibraryMessage {
  const _LibrarySourcePreviewed(this.pass, this.file);
  final int pass;
  final LibrarySourceFile file;
}

final class _LibrarySourcePreviewAttempted extends LibraryMessage {
  const _LibrarySourcePreviewAttempted(this.pass, this.file);
  final int pass;
  final LibrarySourceFile file;
}

final class _LibrarySourcePreviewsFinished extends LibraryMessage {
  const _LibrarySourcePreviewsFinished(
    this.pass,
    this.changed,
    this.after,
    this.catalogFinished,
  );
  final int pass;
  final bool changed;
  final BookLocator? after;
  final bool catalogFinished;
}

final class _LibraryCleanupStatusChanged extends LibraryMessage {
  const _LibraryCleanupStatusChanged(this.pending, this.revision);
  final bool pending;
  final int revision;
}

const _coverCacheByteLimit = 16 * 1024 * 1024;
const _coverCacheEntryLimit = 64;
const _coverLoadLimit = 4;
