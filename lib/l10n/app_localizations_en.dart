// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get librarySeriesBadge => 'Series';

  @override
  String librarySeriesProgress(int read, int total) {
    return '$read of $total read';
  }

  @override
  String get librarySeriesCandidatesHint =>
      'These books share a series name but list no author. Group them to read them as one series.';

  @override
  String librarySeriesCandidateBooks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return '$_temp0';
  }

  @override
  String librarySeriesCandidateRunBooks(String run, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return 'Volume $run · $_temp0';
  }

  @override
  String get librarySeriesGroupAction => 'Group as series';

  @override
  String get libraryViewLabel => 'Library view';

  @override
  String get libraryCollections => 'Collections';

  @override
  String get libraryCollectionsByName => 'By name';

  @override
  String get libraryCollectionsEmpty => 'No collections yet';

  @override
  String get libraryCollectionsNoMatches => 'No collections match';

  @override
  String get searchCollectionsPlaceholder => 'Search collection names';

  @override
  String get libraryCollectionsNoMatchesBody =>
      'No collection names match your search.';

  @override
  String get libraryCollectionAddEllipsis => 'Add to collection…';

  @override
  String libraryCollectionPickerTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Add $count books to a collection',
      one: 'Add to collection',
    );
    return '$_temp0';
  }

  @override
  String get libraryCollectionPickerHint =>
      'Books go at the end. A book already in a collection keeps its place.';

  @override
  String get libraryCollectionPickerNew => 'New collection…';

  @override
  String get libraryCollectionPickerIn => 'Already in this collection';

  @override
  String get libraryCollectionRemoveBook => 'Remove from collection';

  @override
  String get libraryCollectionUnread =>
      'Couldn’t read these books to identify them. Check the connection, then try again.';

  @override
  String get libraryCollectionNew => 'New collection';

  @override
  String get libraryCollectionNoBooks => 'No books yet';

  @override
  String get libraryCollectionEmptyBody => 'Books you add appear here.';

  @override
  String get libraryCollectionAddFromLibrary => 'Add from library';

  @override
  String libraryCollectionAddingTo(String name) {
    return 'Add to $name';
  }

  @override
  String libraryCollectionAddBooks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Add $count books',
      one: 'Add 1 book',
      zero: 'Add books',
    );
    return '$_temp0';
  }

  @override
  String get libraryCollectionHeld => 'In this collection';

  @override
  String libraryCollectionBookCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return '$_temp0';
  }

  @override
  String get libraryCollectionSortDirection => 'Direction';

  @override
  String get libraryCollectionSortAToZ => 'A to Z';

  @override
  String get libraryCollectionSortZToA => 'Z to A';

  @override
  String get libraryCollectionSortOldestFirst => 'Oldest first';

  @override
  String get libraryCollectionSortNewestFirst => 'Newest first';

  @override
  String get libraryCollectionActions => 'Collection actions';

  @override
  String get libraryCollectionRename => 'Rename…';

  @override
  String get libraryCollectionRenameTitle => 'Rename collection';

  @override
  String get libraryCollectionDelete => 'Delete collection…';

  @override
  String get libraryCollectionName => 'Name';

  @override
  String get libraryCollectionCreate => 'Create';

  @override
  String get libraryCollectionNameTaken =>
      'A collection already has that name.';

  @override
  String get libraryCollectionChanged => 'The collection changed. Look again.';

  @override
  String libraryCollectionDeleteTitle(String name) {
    return 'Delete “$name”?';
  }

  @override
  String get libraryCollectionDeleteBody =>
      'The collection goes away. Its books stay in your library.';

  @override
  String get libraryCollectionDeleteAction => 'Delete';

  @override
  String get librarySeriesUngroupAction => 'Ungroup';

  @override
  String get librarySeriesTreatAsOneAction => 'Treat as one series';

  @override
  String librarySeriesCandidateRunsBooks(int runs, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return '$runs volumes · $_temp0';
  }

  @override
  String get librarySeriesUseSourceMetadata => 'Use source metadata';

  @override
  String librarySeriesLine(String series, String position) {
    return '$series · $position';
  }

  @override
  String librarySeriesPosition(String number) {
    return 'Book $number';
  }

  @override
  String librarySeriesVolumePosition(String number) {
    return 'Volume $number';
  }

  @override
  String librarySeriesChapterPosition(String number) {
    return 'Chapter $number';
  }

  @override
  String get librarySeriesVolumesShelf => 'Volumes';

  @override
  String get librarySeriesChaptersShelf => 'Chapters';

  @override
  String get librarySeriesBooksShelf => 'Books';

  @override
  String get librarySeriesOrderUnresolved =>
      'These books use different numbering systems. Numbered books are shown by title.';

  @override
  String librarySeriesMissingBooks(String list) {
    return 'Missing books: $list';
  }

  @override
  String get librarySeriesOtherShelf => 'Other';

  @override
  String librarySeriesMissingVolumes(String ranges) {
    return 'Missing volumes: $ranges';
  }

  @override
  String librarySeriesMissingChapters(String ranges) {
    return 'Missing chapters: $ranges';
  }

  @override
  String librarySeriesMissingMore(String ranges, String count) {
    return '$ranges and $count more';
  }

  @override
  String get librarySeriesMissingSeparator => ', ';

  @override
  String get librarySelectAction => 'Select';

  @override
  String librarySelectionCount(int count) {
    return '$count selected';
  }

  @override
  String get librarySelectAll => 'Select all';

  @override
  String get librarySelectThrough => 'Select through…';

  @override
  String get librarySelectionCollect => 'Collection';

  @override
  String get librarySelectionRemove => 'Remove';

  @override
  String get librarySelectThroughHint => 'Choose the last book';

  @override
  String get librarySelectionEnd => 'End selection';

  @override
  String get librarySeriesAdd => 'Add to series';

  @override
  String get librarySeriesAddEllipsis => 'Add to series…';

  @override
  String get librarySeriesRemove => 'Remove from series';

  @override
  String get librarySeriesEditEllipsis => 'Edit series…';

  @override
  String get librarySeriesEditTitle => 'Edit series';

  @override
  String get librarySeriesEditNone => 'This book isn\'t in a series.';

  @override
  String get librarySeriesEditConflict =>
      'These sources give different positions. Reject one to settle it.';

  @override
  String librarySeriesEditEither(String values, String last) {
    return '$values or $last';
  }

  @override
  String get librarySeriesEditSourceEpub3 => 'EPUB 3 metadata';

  @override
  String get librarySeriesEditSourceCalibre => 'calibre metadata';

  @override
  String get librarySeriesEditSourceComicInfo => 'ComicInfo';

  @override
  String get librarySeriesEditSourceCatalog => 'Catalog acquisition';

  @override
  String get librarySeriesEditKept =>
      'A split keeps this position until the split is cleared.';

  @override
  String get librarySeriesEditOutside => 'This book isn\'t in this series.';

  @override
  String get librarySeriesEditReject => 'Reject';

  @override
  String get librarySeriesEditRestore => 'Restore';

  @override
  String get librarySeriesEditRejected => 'Rejected';

  @override
  String get librarySeriesEditAddAnother => 'Add to another series…';

  @override
  String get librarySeriesEditDone => 'Done';

  @override
  String get librarySeriesEditOpen => 'Open series';

  @override
  String get librarySeriesEditHere => 'This page';

  @override
  String get libraryGenreEditEllipsis => 'Edit genres…';

  @override
  String get libraryGenreEditTitle => 'Edit genres';

  @override
  String get libraryGenreEditSourceCatalog => 'From the catalog';

  @override
  String get libraryGenreEditSourceFile => 'From the file';

  @override
  String get libraryGenreEditSourceReader => 'Set by you';

  @override
  String get libraryGenreEditSourceNone => 'Not set';

  @override
  String get libraryGenreEditSourceMixed => 'Varies by file';

  @override
  String get libraryGenreEditPrimaryHint =>
      'The first genre you choose is the primary one.';

  @override
  String get libraryGenreEditPrimaryLabel => 'Primary';

  @override
  String get libraryGenreEditUseSource => 'Use source metadata';

  @override
  String get libraryGenreEditSave => 'Save';

  @override
  String librarySeriesOpen(String name) {
    return 'Open $name';
  }

  @override
  String get librarySeriesMerge => 'Merge into…';

  @override
  String get librarySeriesRename => 'Rename series…';

  @override
  String get librarySeriesRenameTitle => 'Rename series';

  @override
  String get librarySeriesRenameSave => 'Save';

  @override
  String get librarySeriesClearName => 'Use original name';

  @override
  String get librarySeriesChanged => 'This series changed. Look at it again.';

  @override
  String get librarySeriesActions => 'Series actions';

  @override
  String librarySeriesPickerAddTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Add $count books to a series',
      one: 'Add 1 book to a series',
    );
    return '$_temp0';
  }

  @override
  String librarySeriesPickerMergeTitle(String name) {
    return 'Merge $name into…';
  }

  @override
  String get librarySeriesPickerAddHint => 'Your files are not changed.';

  @override
  String get librarySeriesPickerMergeHint =>
      'Its books join the series you pick. Notes stay with each book.';

  @override
  String get librarySeriesPickerSearch => 'Find a series';

  @override
  String get librarySeriesPickerNew => 'New series…';

  @override
  String get librarySeriesPickerNewHint => 'Name it next';

  @override
  String get librarySeriesPickerYours => 'Your series';

  @override
  String get librarySeriesPickerNone => 'No series match';

  @override
  String get librarySeriesFilesChanged =>
      'These books changed while you were choosing. Select them again.';

  @override
  String librarySeriesFileUnreadable(String name) {
    return 'Couldn’t read “$name” to identify it. Check the connection, then try again.';
  }

  @override
  String get librarySeriesPickerFailed => 'Couldn’t load series. Try again.';

  @override
  String get librarySeriesPickerName => 'Series name';

  @override
  String get librarySeriesPickerCreate => 'Create series';

  @override
  String librarySeriesBooks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return '$_temp0';
  }

  @override
  String get librarySeriesSplitOff => 'Split off…';

  @override
  String get librarySeriesSplitTitle => 'Split into two series';

  @override
  String get librarySeriesSplitHint =>
      'Your files are not changed. You can undo the split later.';

  @override
  String librarySeriesSplitChosen(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'The $count books you selected',
      one: 'The book you selected',
    );
    return '$_temp0';
  }

  @override
  String librarySeriesSplitRest(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'The other $count books',
      one: 'The other book',
    );
    return '$_temp0';
  }

  @override
  String get librarySeriesSplitAction => 'Split';

  @override
  String get librarySeriesSplitUndo => 'Undo split';

  @override
  String get libraryTitle => 'Library';

  @override
  String libraryCheckingSource(String source) {
    return 'Checking $source';
  }

  @override
  String libraryDiscoveryCount(int index, int total, int books) {
    String _temp0 = intl.Intl.pluralLogic(
      books,
      locale: localeName,
      other: '$books books found',
      one: '1 book found',
    );
    return 'Source $index of $total · $_temp0';
  }

  @override
  String get libraryCheckCancelled => 'Library check cancelled.';

  @override
  String get searchLibraryPlaceholder => 'Search title or author';

  @override
  String get filterAll => 'All';

  @override
  String get filterAllBooks => 'All books';

  @override
  String get filterSettings => 'Settings';

  @override
  String get addBooksAction => 'Add books';

  @override
  String get cancelImportAction => 'Cancel';

  @override
  String get cancelOperationTooltip => 'Cancel operation';

  @override
  String get refreshLibraryTooltip => 'Refresh library';

  @override
  String get cardUnknownAuthor => 'Unknown author';

  @override
  String get cardNotStarted => 'Not started';

  @override
  String get cardFinished => 'Finished';

  @override
  String cardPercentRead(int percentage) {
    return '$percentage%';
  }

  @override
  String cardCoverSemantics(String title) {
    return 'Cover of $title';
  }

  @override
  String cardTitleByAuthorSemantics(String title, String author) {
    return '$title, by $author';
  }

  @override
  String get cardActionsTooltip => 'Book actions';

  @override
  String get cardRemoveFromLibrary => 'Remove from library';

  @override
  String get cardRemoveManagedCopy => 'Remove and delete copy';

  @override
  String get cardRemoving => 'Removing…';

  @override
  String get libraryLoadingMore => 'Loading more…';

  @override
  String get libraryContinueReading => 'Continue reading';

  @override
  String get libraryContinue => 'Continue';

  @override
  String libraryPercentComplete(int percentage) {
    return '$percentage% complete';
  }

  @override
  String get librarySearchResults => 'Search results';

  @override
  String get libraryEmptyHeading => 'A quiet place for every book';

  @override
  String get libraryEmptyBody =>
      'No books in library. Import files to get started.';

  @override
  String get libraryNoMatchesHeading => 'No matching books';

  @override
  String get libraryNoMatchesBody => 'No books match your search or filter.';

  @override
  String get libraryAddFirstBooks => 'Add your first books';

  @override
  String get libraryRetry => 'Retry';

  @override
  String get libraryCleanupPending =>
      'Temporary import data could not be removed yet.';

  @override
  String get libraryCleanupRetry => 'Retry cleanup';

  @override
  String get libraryDeletionPending =>
      'Book removed. Its private copy will be deleted later.';

  @override
  String get libraryDeletionDismiss => 'Dismiss';

  @override
  String noticeImportSucceeded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Imported $count books.',
      one: 'Imported 1 book.',
    );
    return '$_temp0';
  }

  @override
  String get noticeImportPartialTitle => 'Some books could not be imported.';

  @override
  String get noticeImportFailedTitle => 'The import could not be completed.';

  @override
  String get noticeSettingsSaved => 'Reader settings saved.';

  @override
  String get noticeSettingsSaveFailed => 'Reader settings could not be saved.';

  @override
  String get noticeBookRemoved => 'Book removed.';

  @override
  String get noticeBookRemovalFailed => 'The book could not be removed.';

  @override
  String get noticeRetry => 'Retry';

  @override
  String get noticeDismiss => 'Dismiss';

  @override
  String get readerBackToLibrary => 'Back to library';

  @override
  String get readerFallbackTitle => 'Reader';

  @override
  String get readerContentsAction => 'Contents';

  @override
  String get readerAppearanceAction => 'Display settings';

  @override
  String get readerNotesAction => 'Notes';

  @override
  String get readerCloseNotes => 'Close notes';

  @override
  String get readerBookmarkPage => 'Bookmark this page';

  @override
  String get readerRemoveBookmark => 'Remove bookmark';

  @override
  String get readerOpeningDocument => 'Opening document…';

  @override
  String get readerNoBookOpen => 'No book open';

  @override
  String readerPercentStatus(int percentage) {
    return '$percentage%';
  }

  @override
  String readerPageStatus(int percentage, int page) {
    return '$percentage% · page $page';
  }

  @override
  String readerPageRangeStatus(int percentage, int first, int last) {
    return '$percentage% · pages $first–$last';
  }

  @override
  String readerChapterStatus(int percentage, int chapter) {
    return '$percentage% · chapter $chapter';
  }

  @override
  String readerChapterRangeStatus(int percentage, int first, int last) {
    return '$percentage% · chapters $first–$last';
  }

  @override
  String readerPageOfStatus(int percentage, int page, int total) {
    return '$percentage% · page $page of $total';
  }

  @override
  String readerPageRangeOfStatus(
    int percentage,
    int first,
    int last,
    int total,
  ) {
    return '$percentage% · pages $first–$last of $total';
  }

  @override
  String readerChapterOfStatus(int percentage, int chapter, int total) {
    return '$percentage% · chapter $chapter of $total';
  }

  @override
  String readerChapterRangeOfStatus(
    int percentage,
    int first,
    int last,
    int total,
  ) {
    return '$percentage% · chapters $first–$last of $total';
  }

  @override
  String get readerPreviousPage => 'Previous page';

  @override
  String get readerNextPage => 'Next page';

  @override
  String get readerRetryOpen => 'Retry';

  @override
  String get readerMissingBook =>
      'This book could not be found at its previous location.';

  @override
  String get readerLocateFile => 'Locate File…';

  @override
  String get readerRemoveFromLibrary => 'Remove from Library';

  @override
  String get readerContentsSubheading => 'Chapters and saved places';

  @override
  String get readerCloseContents => 'Close contents';

  @override
  String get readerChaptersHeading => 'Chapters';

  @override
  String readerPageEntry(int page) {
    return 'Page $page';
  }

  @override
  String readerChapterNumber(int number) {
    return 'Chapter $number';
  }

  @override
  String readerBookmarksHeading(int count) {
    return 'Bookmarks · $count';
  }

  @override
  String get readerNoBookmarks => 'No bookmarks yet';

  @override
  String get readerBookmarkEmptyHint => 'Save a page to keep it close at hand.';

  @override
  String readerPageShort(int page) {
    return 'Pg $page';
  }

  @override
  String readerPageAbbreviated(int page) {
    return 'p.$page';
  }

  @override
  String readerDeleteBookmark(String title) {
    return 'Delete $title';
  }

  @override
  String get readerEditNote => 'Edit note';

  @override
  String get readerAddNote => 'Add note';

  @override
  String get readerPageNoteTitle => 'Page note';

  @override
  String get readerBookNoteTitle => 'Book note';

  @override
  String get readerHighlightNoteTitle => 'Highlight note';

  @override
  String get readerNoteSave => 'Save';

  @override
  String get readerNoteCancel => 'Cancel';

  @override
  String readerBackToPage(int page) {
    return 'Back to page $page';
  }

  @override
  String readerBackTo(String place) {
    return 'Back to $place';
  }

  @override
  String get readerBackDismiss => 'Stay here';

  @override
  String readerNotesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes',
      one: '1 note',
    );
    return '$_temp0';
  }

  @override
  String get readerNotesScope => 'Show notes from';

  @override
  String get readerNotesEmpty =>
      'No notes yet. Select text to highlight it, or add a note to this page.';

  @override
  String readerPageNumber(int page) {
    return 'page $page';
  }

  @override
  String readerPageNoteAt(int page) {
    return 'Page note · page $page';
  }

  @override
  String get readerNoteActions => 'Note actions';

  @override
  String get readerDeleteNote => 'Delete note';

  @override
  String get readerExportMarkdown => 'Export as Markdown';

  @override
  String get readerExportAnnotatedPdf => 'Save annotated PDF copy';

  @override
  String get readerShareAnnotatedPdf => 'Share annotated PDF copy';

  @override
  String get readerPreparingAnnotatedPdf => 'Preparing PDF copy…';

  @override
  String get readerAnnotatedPdfSaved => 'Annotated PDF copy saved';

  @override
  String readerAnnotatedPdfSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'PDF copy saved. $count annotations could not be placed.',
      one: 'PDF copy saved. One annotation could not be placed.',
    );
    return '$_temp0';
  }

  @override
  String readerAnnotatedPdfShareSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count annotations could not be placed in the PDF copy.',
      one: 'One annotation could not be placed in the PDF copy.',
    );
    return '$_temp0';
  }

  @override
  String get readerAnnotatedPdfFailed =>
      'Couldn’t export an annotated PDF copy. Protected PDFs can’t be exported.';

  @override
  String get readerContentsLoading => 'Loading contents…';

  @override
  String get readerContentsEmpty => 'No chapters in this document';

  @override
  String get readerContentsUnavailable => 'Contents unavailable';

  @override
  String get readerRetry => 'Retry';

  @override
  String get readerReading => 'Reading';

  @override
  String get readerDecreaseFontSize => 'Decrease font size';

  @override
  String get readerIncreaseFontSize => 'Increase font size';

  @override
  String readerFontSizeValue(int size) {
    return '${size}px';
  }

  @override
  String get readerLineSpacingLabel => 'Line spacing';

  @override
  String readerLineSpacingValue(String spacing) {
    return '$spacing×';
  }

  @override
  String get readerThemeCycle => 'Reading theme';

  @override
  String get readerThemeLight => 'Paper';

  @override
  String get readerThemeDark => 'Night';

  @override
  String get readerThemeSepia => 'Sepia';

  @override
  String get readerProgressTrack => 'Reading progress';

  @override
  String get readerPageTheme => 'Page theme';

  @override
  String get readerPageTurn => 'Page turn';

  @override
  String get readerFlip => 'Flip';

  @override
  String get readerSlide => 'Slide';

  @override
  String get readerPageTurnNone => 'None';

  @override
  String get readerTextSize => 'Text size';

  @override
  String get readerTextSizeHint => 'Pages reflow; your place is kept.';

  @override
  String get readerZoom => 'Zoom';

  @override
  String get readerZoomOut => 'Zoom out';

  @override
  String get readerZoomIn => 'Zoom in';

  @override
  String get readerFitWidth => 'Fit width';

  @override
  String get readerColumns => 'Columns';

  @override
  String get readerColumnsSizeMaximum => '100% · max';

  @override
  String get readerFitPage => 'Fit page';

  @override
  String get readerPages => 'Pages';

  @override
  String get readerPagesHint => 'Two pages show when the window has room.';

  @override
  String get readerOnePage => 'One';

  @override
  String get readerTwoPages => 'Two';

  @override
  String get readerDirection => 'Direction';

  @override
  String get readerLeftToRight => 'Left to right';

  @override
  String get readerRightToLeft => 'Right to left';

  @override
  String get readerScrolling => 'Reading';

  @override
  String get readerTurnPages => 'Turn pages';

  @override
  String get readerScroll => 'Scroll';

  @override
  String get readerComicChoicesHint => 'Saved for this comic.';

  @override
  String get readerPageInputLabel => 'Page';

  @override
  String readerPageOf(int total) {
    return 'of $total';
  }

  @override
  String readerPageInputInvalid(int total) {
    return 'Enter a page between 1 and $total.';
  }

  @override
  String get readerGoToPage => 'Go to page';

  @override
  String get readerGoToChapter => 'Go to chapter';

  @override
  String get readerChapterInputLabel => 'Chapter';

  @override
  String readerChapterInputInvalid(int total) {
    return 'Enter a chapter between 1 and $total.';
  }

  @override
  String get readerSearchAction => 'Search';

  @override
  String get readerSearchPlaceholder => 'Search in document...';

  @override
  String get readerNoResults => 'No results';

  @override
  String readerSearchCount(int current, int total) {
    return '$current / $total';
  }

  @override
  String get readerPreviousResult => 'Previous result';

  @override
  String get readerNextResult => 'Next result';

  @override
  String get readerCloseSearch => 'Close search';

  @override
  String get readerSelectionActions => 'Selection actions';

  @override
  String get readerCopy => 'Copy';

  @override
  String get readerSelectionNote => 'Note';

  @override
  String get readerHighlightYellow => 'Yellow highlight';

  @override
  String get readerHighlightGreen => 'Green highlight';

  @override
  String get readerHighlightBlue => 'Blue highlight';

  @override
  String get readerHighlightPink => 'Pink highlight';

  @override
  String get readerHighlightPurple => 'Purple highlight';

  @override
  String get readerAnnotationRecovered => 'recovered';

  @override
  String get readerAnnotationAmbiguous => 'ambiguous';

  @override
  String get readerAnnotationUnavailable => 'unavailable';

  @override
  String get readerChangeColor => 'Change color';

  @override
  String get readerDeleteHighlight => 'Delete highlight';

  @override
  String get noticeReaderExportSucceeded => 'Bookmarks copied as Markdown';

  @override
  String get noticeReaderExportFailed => 'Bookmarks could not be exported';

  @override
  String get shellPlacesLabel => 'Places';

  @override
  String get shellPlaceLibrary => 'Library';

  @override
  String get shellPlaceNotes => 'Notes';

  @override
  String get shellPlaceBookmarks => 'Bookmarks';

  @override
  String get shellPlaceSearch => 'Search';

  @override
  String get shellReadingNow => 'Reading now';

  @override
  String shellCloseBook(String title) {
    return 'Close $title';
  }

  @override
  String get shellNotesEmptyHeading => 'No notes yet';

  @override
  String get shellNotesEmptyBody =>
      'Select text in a book to highlight it, or add a note to a page. Every note and highlight appears here.';

  @override
  String get shellNotesLoading => 'Loading notes…';

  @override
  String get shellNotesMore => 'More notes';

  @override
  String get shellSearchField => 'Search books and notes';

  @override
  String get shellSearchScope => 'Search in';

  @override
  String get shellSearchThisBook => 'This book';

  @override
  String get shellSearchAllBooks => 'All books';

  @override
  String get shellSearchFilter => 'Find';

  @override
  String get shellSearchEverything => 'Everything';

  @override
  String get shellSearchText => 'Text';

  @override
  String get shellSearchNotes => 'Notes';

  @override
  String get shellSearchHint =>
      'Type to search the text and notes of your books.';

  @override
  String get shellSearchSearching => 'Searching…';

  @override
  String get shellSearchClose => 'Close search';

  @override
  String get shellSearchPartial =>
      'Only the beginning of this long book was searched.';

  @override
  String shellSearchNoMatches(String query) {
    return 'No matches for “$query”';
  }

  @override
  String shellSearchNotesGroup(int count) {
    return 'Notes · $count';
  }

  @override
  String shellSearchMatches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count matches',
      one: '1 match',
    );
    return '$_temp0';
  }

  @override
  String shellSearchMoreMatches(int count) {
    return '$count+ matches';
  }

  @override
  String get shellSearchBookFailed =>
      'This book could not be searched. Try opening it again.';

  @override
  String get shellBookmarksEmptyHeading => 'No bookmarks yet';

  @override
  String get shellBookmarksEmptyBody =>
      'Bookmark a page from the reader’s toolbar and it appears here.';

  @override
  String libraryBookCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return '$_temp0';
  }

  @override
  String libraryOpenCount(int count) {
    return '$count open';
  }

  @override
  String get librarySortLabel => 'Sort';

  @override
  String get librarySortRecent => 'Recent';

  @override
  String get librarySortTitle => 'Title';

  @override
  String get librarySortAuthor => 'Author';

  @override
  String get libraryLayout => 'Layout';

  @override
  String get libraryLayoutGrid => 'Grid';

  @override
  String get libraryLayoutList => 'List';

  @override
  String get libraryFoldedHeading => 'No books to show';

  @override
  String get libraryFoldedBody =>
      'Each book here is in a series with a hidden 18+ book. Turn off Group series to see them.';

  @override
  String get libraryGroupSeries => 'Group series';

  @override
  String get libraryListTitle => 'Title';

  @override
  String get libraryListFormat => 'Format';

  @override
  String get libraryListProgress => 'Progress';

  @override
  String get libraryListLastRead => 'Last read';

  @override
  String get libraryListAdded => 'Added';

  @override
  String libraryListLastReadSemantics(String date) {
    return 'Last read $date';
  }

  @override
  String libraryListAddedSemantics(String date) {
    return 'Added $date';
  }

  @override
  String get cardOpenTag => 'Open';

  @override
  String get filterNew => 'New';

  @override
  String get cardNewBadge => 'New';

  @override
  String cardNewCount(int count) {
    return '$count new';
  }

  @override
  String newLineCount(int count) {
    return '$count new';
  }

  @override
  String newLineMatching(int matching, int count) {
    return '$matching matching · $count new in the library';
  }

  @override
  String newLineFrom(String source, String when) {
    return 'From $source $when';
  }

  @override
  String newLineFromSource(String source) {
    return 'From $source';
  }

  @override
  String newLineDayAt(String day, String times) {
    return '$day, at $times';
  }

  @override
  String newLineDayBetween(String day, String start, String end) {
    return '$day, between $start and $end';
  }

  @override
  String newLineDaysBetween(String start, String end) {
    return 'between $start and $end';
  }

  @override
  String get newLineToday => 'today';

  @override
  String get newLineYesterday => 'yesterday';

  @override
  String newLineOnDate(String date) {
    return 'on $date';
  }

  @override
  String newLineTimes(String times, String last) {
    return '$times and $last';
  }

  @override
  String get newLineTimesSeparator => ', ';

  @override
  String get markAllSeen => 'Mark all as seen';

  @override
  String shellOpenBooks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count open books',
      one: '1 open book',
    );
    return '$_temp0';
  }

  @override
  String get importChooseFiles => 'Choose files';

  @override
  String get importChooseFilesHint => 'Select one or more PDF or EPUB files';

  @override
  String get importChooseFolder => 'Connect a folder';

  @override
  String get importChooseFolderHint =>
      'Books stay in the folder, and new ones appear on the shelf. Works with Dropbox, iCloud Drive and other synced folders.';

  @override
  String get importCopyFolder => 'Copy into Shōsai instead';

  @override
  String get importCopyFolderHint =>
      'Keeps a private snapshot of the folder’s books';

  @override
  String get importStorageHint =>
      'Books stay in your storage, and new ones appear on the shelf';

  @override
  String get importReviewBooks => 'Review books';

  @override
  String get importReviewFolder => 'Review folder import';

  @override
  String get importBooksType => 'Books';

  @override
  String get importAction => 'Import';

  @override
  String get importManagedCopy => 'Copy into managed storage';

  @override
  String get importHandedCopy => 'Save a copy';

  @override
  String get importPickedCopyHint =>
      'Shōsai keeps its own copy of each picked book.';

  @override
  String get importHandedCopyHint =>
      'Shōsai saves a copy of each picked book where new books are saved.';

  @override
  String get importPrivateCopyHint =>
      'Shōsai keeps a private copy available to the reader.';

  @override
  String get importLinkedCopyHint => 'Keep books in their selected locations.';

  @override
  String importStatusImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count books',
      one: '1 book',
    );
    return 'Imported $_temp0.';
  }

  @override
  String importStatusFailed(int count) {
    return '$count failed.';
  }

  @override
  String get importDetailsUnavailable =>
      'Some imported book details could not be loaded.';

  @override
  String get importUnsupported => 'This file type is not supported.';

  @override
  String get importNotFound => 'The selected file could not be found.';

  @override
  String get importTooLarge =>
      'The selected book exceeds the supported size limits.';

  @override
  String get importFailed => 'The selected book could not be imported.';

  @override
  String get importOperationFailed => 'The operation could not be completed.';

  @override
  String get importProviderUnavailable =>
      'The document provider is unavailable.';

  @override
  String get importProviderBusy => 'The document provider is busy. Try again.';

  @override
  String get importPermissionDenied =>
      'Permission to read the selected document was denied.';

  @override
  String get importSelectionTooLarge =>
      'The selection or document exceeds the import limit.';

  @override
  String get importReadFailed => 'The selected document could not be read.';

  @override
  String get importCancelled => 'Import cancelled.';

  @override
  String get importInvalidRequest =>
      'The document provider request is no longer valid.';

  @override
  String get libraryBookUnavailable => 'Unavailable';

  @override
  String get libraryLocations => 'Connections';

  @override
  String get locationSourceFolder => 'Source folder';

  @override
  String get locationConfirmSource =>
      'Choose where to look for books, then select Use this folder to save the connection.';

  @override
  String get locationMyDrive => 'My Drive';

  @override
  String get locationDropboxAppFolder => 'Dropbox app folder';

  @override
  String get locationSourceDescription =>
      'EPUB and PDF files in this folder and its subfolders appear in your library automatically. Files are fetched only when opened or kept on this device.';

  @override
  String get locationChooseFolder => 'Change source folder';

  @override
  String get locationUseFolder => 'Use this folder';

  @override
  String get locationAddGoogleDrive => 'Connect Google Drive';

  @override
  String get locationReconnect => 'Reconnect';

  @override
  String get locationReconnectDescription =>
      'Sign in again with the same account. Your source folder, books, notes and bookmarks stay in place.';

  @override
  String get locationCheckBooks => 'Check book access';

  @override
  String get locationCheckBooksDescription =>
      'Reads unavailable book links online, including full book contents. Saved copies, notes and bookmarks stay in place.';

  @override
  String get locationCheckBooksEmpty => 'No unavailable book links to check.';

  @override
  String locationCheckBooksResult(int verified, int unavailable) {
    return 'Verified: $verified · Still unavailable: $unavailable';
  }

  @override
  String get locationGoogleDriveRegistrationRequired =>
      'Google Drive is not configured in this build. The app distributor must configure Google OAuth first.';

  @override
  String locationGoogleDriveTokenRejected(String error) {
    return 'Google rejected the token exchange ($error). The connection was not saved. Check the OAuth registration and try again.';
  }

  @override
  String get locationGoogleDrivePermissionsIncomplete =>
      'Google did not return persistent Drive authorization. The connection was not saved. Try again and allow Drive access.';

  @override
  String get locationGoogleDriveCredentialStorageFailed =>
      'Google authorization completed, but the device credential store could not save it. Unlock your keyring and try again. The connection was not saved.';

  @override
  String get dropboxConnect => 'Connect Dropbox';

  @override
  String get dropboxCodeDescription =>
      'Approve access in your browser, then paste the Dropbox authorization code here. Add your books to this app’s folder under Apps in Dropbox. Next, confirm that folder or choose a subfolder before the connection is saved. Books are fetched only when opened or kept on this device.';

  @override
  String get dropboxAuthorizationCode => 'Authorization code';

  @override
  String get dropboxRegistrationRequired =>
      'Dropbox is not configured in this build. A registered Dropbox app key is required. Device folders remain available.';

  @override
  String get locationClose => 'Close';

  @override
  String get locationCancel => 'Cancel';

  @override
  String get locationLoading => 'Loading folder';

  @override
  String get locationOffline =>
      'This location is offline. Try again when it is connected.';

  @override
  String get locationRevoked =>
      'Access to this folder was revoked. Connect it again. Your notes are still here.';

  @override
  String get locationMissing =>
      'The folder or book is missing. Your notes are still here.';

  @override
  String get locationFailed =>
      'The folder could not be accessed. Check its permission and connection, then try again.';

  @override
  String locationScanWarning(String source) {
    return 'Could not refresh “$source”. Check its connection and permissions, or choose a smaller source folder in Settings, then retry. Other books are still available.';
  }

  @override
  String locationReconnectWarning(String source) {
    return 'Reconnect “$source” to restore access. Your books, notes and bookmarks are still here.';
  }

  @override
  String get locationBack => 'Back';

  @override
  String get locationNoFolders =>
      'Connect a device folder or a folder offered by your system’s file provider.';

  @override
  String get locationNextPage => 'Next page';

  @override
  String get locationNoFoldersMobile =>
      'Connect Dropbox or Google Drive to read the books stored there.';

  @override
  String get locationFolderNotRead =>
      'Folders aren’t read on phones and tablets';

  @override
  String get shellSwitcherDone => 'Done';

  @override
  String get readerReference => 'Reference';

  @override
  String get readerReferenceClose => 'Close';

  @override
  String get readerReferenceGoTo => 'Go to';

  @override
  String readerReferencePage(int page) {
    return 'Page $page';
  }

  @override
  String get readerReferenceNoPreview =>
      'No text preview available. Go to the page to view this reference.';

  @override
  String get cardKeepOnDevice => 'Keep on this device';

  @override
  String get cardStopKeeping => 'Stop keeping on this device';

  @override
  String get readerProgressLabel => 'Progress';

  @override
  String get readerProgressPage => 'Page';

  @override
  String get readerProgressPercent => 'Percent';

  @override
  String get readerProgressOff => 'Off';

  @override
  String readerQuietPageOf(int page, int total) {
    return 'page $page of $total';
  }

  @override
  String readerQuietPagesOf(int first, int last, int total) {
    return 'pages $first–$last of $total';
  }

  @override
  String get readerControls => 'Controls';

  @override
  String get readerZonesTitle => 'How to turn pages';

  @override
  String get readerZonesInstruction =>
      'Tap the sides to turn, the middle for controls.\nYou can also swipe. Tap anywhere to begin.';

  @override
  String get readerZonesLeftward =>
      'This book turns leftward.\nTap the sides to turn, the middle for controls. You can also swipe. Tap anywhere to begin.';

  @override
  String get settingsContinuousReading => 'Continuous reading';

  @override
  String get settingsContinuousReadingHint =>
      'Scroll horizontal books and PDF Columns. Vertical books turn pages.';

  @override
  String get settingsComicDirectionHint =>
      'For comics not marked as manga. Manga always open right to left, and a direction chosen in a comic is kept for it.';

  @override
  String get settingsPdfZoom => 'PDF zoom';

  @override
  String get settingsPdfAutomatic => 'Automatic';

  @override
  String settingsCustomZoom(int percentage) {
    return '$percentage% (custom)';
  }

  @override
  String get libraryDeleteManagedTitle => 'Delete managed copy?';

  @override
  String libraryDeleteManagedBody(String title) {
    return '“$title” will be removed from the library and its managed file will be deleted.';
  }

  @override
  String get libraryDeleteManagedAction => 'Remove and delete';

  @override
  String get readerAssociateTitle => 'Associate highlights?';

  @override
  String get readerAssociateAction => 'Associate';

  @override
  String get readerAssociateBody =>
      'Choose the earlier document version this file replaces. Its notes and highlights will be shared with this version. Highlights whose location cannot be recovered will remain marked as ambiguous or unavailable.';

  @override
  String readerSavedHighlights(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count saved highlights',
      one: '1 saved highlight',
    );
    return '$_temp0';
  }

  @override
  String get readerAssociatePrevious => 'Previous';

  @override
  String get readerAssociateNext => 'Next';

  @override
  String get readerAssociateHighlights =>
      'Associate highlights from an earlier version…';

  @override
  String get readerRetryHighlights => 'Retry loading highlights';

  @override
  String get readerRetryNotes => 'Retry loading notes';

  @override
  String get readerUntitledDocument => 'Untitled document';

  @override
  String get readerContentUnavailable => 'Document content unavailable';

  @override
  String readerDocumentText(String text) {
    return 'Document text: $text';
  }

  @override
  String get readerSelectTextHint =>
      'Selects this text and shows selection actions.';

  @override
  String get readerDocumentPath => 'Document path';

  @override
  String get readerDocumentPathHint => '/path/to/book.pdf';

  @override
  String get readerOpenDocument => 'Open document';

  @override
  String get readerEnterDocumentPath =>
      'Enter a local document path to open it.';

  @override
  String get readerSelectionIdle => 'No text selected';

  @override
  String get readerSelectionSelecting => 'Selecting text';

  @override
  String readerSelectionSelectingText(String text) {
    return 'Selecting text: $text';
  }

  @override
  String get readerSelectionReady => 'Text selection ready';

  @override
  String readerSelectionSelectedText(String text) {
    return 'Selected text: $text';
  }

  @override
  String get readerSelectionSaving => 'Saving selected text';

  @override
  String get readerNotePlaceMissing =>
      'This note\'s place isn\'t in this edition of the book.';

  @override
  String readerNotePlaceFailed(String error) {
    return 'This note\'s place could not be found: $error';
  }

  @override
  String readerBookmarksNotSaved(String error) {
    return 'Bookmark changes were not saved: $error';
  }

  @override
  String readerNotesNotSaved(String error) {
    return 'Note changes were not saved: $error';
  }

  @override
  String readerNotesUnavailable(String error) {
    return 'Notes are unavailable: $error';
  }

  @override
  String readerPositionNotSaved(String error) {
    return 'Reading position was not saved: $error';
  }

  @override
  String readerPositionNotRestored(String error) {
    return 'Reading position could not be restored: $error';
  }

  @override
  String readerBookmarksUnavailable(String error) {
    return 'Bookmarks are unavailable: $error';
  }

  @override
  String readerLayoutFailed(String error) {
    return 'Layout failed: $error';
  }

  @override
  String readerHighlightsNotSaved(String error) {
    return 'Highlight changes were not saved: $error';
  }

  @override
  String readerEarlierHighlightNotSaved(String error) {
    return 'An earlier highlight could not be saved: $error';
  }

  @override
  String readerAssociationNotSaved(String error) {
    return 'Highlight association was not saved: $error';
  }

  @override
  String readerAssociationLoadFailed(String error) {
    return 'Association saved, but highlights could not be loaded: $error';
  }

  @override
  String readerSelectionUnavailable(String error) {
    return 'Selection unavailable: $error';
  }

  @override
  String readerSelectionActionFailed(String error) {
    return 'Selection action failed: $error';
  }

  @override
  String readerHighlightActionFailed(String error) {
    return 'Highlight action failed: $error';
  }

  @override
  String readerHighlightsUnavailable(String error) {
    return 'Highlights unavailable: $error';
  }

  @override
  String get readerNoteSelectionChanged =>
      'The note was not saved because the selection or reader layout changed. Try again.';

  @override
  String get readerNoteLayoutChanged =>
      'The note was not saved because the reader layout changed. Try again.';

  @override
  String get readerFinishHighlightChange =>
      'Finish the current highlight change, then save the note again.';

  @override
  String get readerNoteInterrupted =>
      'The note was not saved because the app was suspended. Try again.';

  @override
  String get readerBookmarksStillSaving =>
      'Bookmark changes are still saving. Try opening again shortly.';

  @override
  String get readerNotesStillSaving =>
      'Note changes are still saving. Try opening again shortly.';

  @override
  String get readerNoHighlightsToAssociate =>
      'No saved highlights are available to associate.';

  @override
  String readerChapterTextLimit(int chapter, int limit) {
    return 'Chapter $chapter is too large to display: one of its paragraphs is longer than $limit characters. Choose another chapter from Contents.';
  }

  @override
  String readerChapterNodeLimit(int chapter, int limit) {
    return 'Chapter $chapter is too large to display: one of its lists, tables or sections holds more than $limit parts. Choose another chapter from Contents.';
  }

  @override
  String get errorCancelled => 'The operation was cancelled.';

  @override
  String get errorNotFound =>
      'The file could not be found. Check its location and try again.';

  @override
  String get errorInaccessible =>
      'The file could not be accessed. Check its permissions and connection, then try again.';

  @override
  String get errorInvalidRequest =>
      'The operation is no longer available. Reopen the book and try again.';

  @override
  String get errorMalformed =>
      'The book could not be read. Try another copy of the file.';

  @override
  String get errorBackendUnavailable =>
      'The document engine is unavailable. Restart the app and try again.';

  @override
  String get errorRenderFailed =>
      'The page could not be displayed. Reopen the book and try again.';

  @override
  String get errorLocationOffline =>
      'The book’s location is offline. Try again when it is connected.';

  @override
  String get errorLocationRevoked =>
      'The book’s location is unavailable. Reconnect the folder to read it.';

  @override
  String get errorLocationMissing =>
      'The book is missing from its location. Your notes are still here.';

  @override
  String get shellSearchFailed => 'Search could not be completed. Try again.';

  @override
  String get shellNotesFailed => 'Notes could not be loaded. Try again.';

  @override
  String get locationAuthorizationReturned =>
      'Authorization response received. Return to Shōsai to check whether the connection completed. You may close this browser tab.';

  @override
  String get editionReadAs => 'Read as…';

  @override
  String get editionPickerExplanation =>
      'Choose a file for this edition. Shōsai remembers your choice; each file keeps its own reading position.';

  @override
  String get editionLastUsed => 'Last used';

  @override
  String get readerAnnotationOtherFile => 'Not placed in this file';

  @override
  String get readerAnnotationOpenOriginal => 'Open original file';

  @override
  String get readerAnnotationIncomplete =>
      'Matching could not finish; the original is unchanged';

  @override
  String get editionOnDevice => 'On this device';

  @override
  String get editionFileActions => 'File actions';

  @override
  String get editionSeparate => 'Separate from group';

  @override
  String get editionGroupWith => 'Group with…';

  @override
  String get editionGroupExplanation =>
      'Choose another entry for the same edition. Notes are shared; original files and reading positions stay separate. You can separate the files again.';

  @override
  String get editionPossibleMatches => 'Possible matches';

  @override
  String editionReviewMatches(int count) {
    return 'Review possible matches ($count)';
  }

  @override
  String get editionMatchExplanation =>
      'These entries may be the same edition. Check the files before grouping; notes will be shared. Original files and reading positions stay separate. You can separate them again.';

  @override
  String get editionMatchTitle => 'Matching title';

  @override
  String get editionMatchFilename => 'Matching filename';

  @override
  String get editionMatchFolder => 'Matching book folder';

  @override
  String get editionMatchIsbn => 'Matching ISBN';

  @override
  String get editionMatchConflict =>
      'Title or author differs — check the edition';

  @override
  String get editionSourceChanged =>
      'This file changed since it was listed. Refresh the library and try again.';

  @override
  String get editionAddedSeparately =>
      'The verified file couldn\'t be confirmed as part of this group. It was added separately; your original files and notes are unchanged.';

  @override
  String get bookLocked => 'Locked';

  @override
  String get bookLockedTitle => 'This book is locked';

  @override
  String get bookDrmProtected =>
      'This book is DRM-protected or encrypted. Shōsai can’t open it.';

  @override
  String get pdfUnlockTitle => 'Unlock PDF';

  @override
  String get pdfPasswordRequired =>
      'This PDF is password-protected. Enter the password to open it.';

  @override
  String get pdfPasswordLabel => 'Password';

  @override
  String get pdfPasswordSavedHint =>
      'The password will be saved securely on this device.';

  @override
  String get pdfPasswordIncorrect => 'That password didn’t work. Try again.';

  @override
  String get pdfPasswordSaveFailed =>
      'Secure password storage is unavailable. Check your device’s password store and try again.';

  @override
  String get pdfPasswordShow => 'Show password';

  @override
  String get pdfPasswordHide => 'Hide password';

  @override
  String get pdfUnlockAction => 'Open PDF';

  @override
  String get catalogSearchPlaceholder =>
      'Search your books, notes and free books';

  @override
  String get catalogClearSearch => 'Clear search';

  @override
  String get catalogAll => 'All';

  @override
  String get catalogYourBooks => 'Your books';

  @override
  String get catalogYourNotes => 'Your notes';

  @override
  String get catalogFreeBooks => 'Free books';

  @override
  String get catalogAuthors => 'Authors';

  @override
  String get catalogLayout => 'Free books layout';

  @override
  String get catalogLayoutGrid => 'Grid';

  @override
  String get catalogLayoutList => 'List';

  @override
  String get catalogBrowse => 'Browse free books';

  @override
  String get catalogRecentSearches => 'Recent searches';

  @override
  String catalogFromSources(String sources) {
    return 'From $sources';
  }

  @override
  String get catalogLanguage => 'Language';

  @override
  String get catalogSource => 'Source';

  @override
  String get catalogUpdating =>
      'Updating the free-book catalog… You can keep searching.';

  @override
  String get catalogOffline =>
      'The catalog could not be updated. Any previously saved catalog remains available offline.';

  @override
  String get catalogReadFailed =>
      'The catalog could not be read. Leave Search and try again.';

  @override
  String get catalogFirstDownload =>
      'Connect to the internet to get the free-book catalog on this device.';

  @override
  String get catalogShowMore => 'Show more';

  @override
  String catalogBookCount(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString books',
      one: '1 book',
    );
    return '$_temp0';
  }

  @override
  String get catalogChooseEdition => 'Choose an edition';

  @override
  String catalogKilobytes(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$countString KB';
  }

  @override
  String catalogMegabytes(double count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPatternDigits(
          locale: localeName,
          decimalDigits: 1,
        );
    final String countString = countNumberFormat.format(count);

    return '$countString MB';
  }

  @override
  String get catalogEdition => 'Edition';

  @override
  String catalogLanguageName(String code) {
    String _temp0 = intl.Intl.selectLogic(code, {
      'en': 'English',
      'fr': 'French',
      'de': 'German',
      'fi': 'Finnish',
      'nl': 'Dutch',
      'it': 'Italian',
      'es': 'Spanish',
      'pt': 'Portuguese',
      'la': 'Latin',
      'el': 'Greek',
      'sv': 'Swedish',
      'da': 'Danish',
      'eo': 'Esperanto',
      'hu': 'Hungarian',
      'ru': 'Russian',
      'pl': 'Polish',
      'zh': 'Chinese',
      'ja': 'Japanese',
      'other': '$code',
    });
    return '$_temp0';
  }

  @override
  String catalogReadingEase(int score) {
    return 'Reading ease $score';
  }

  @override
  String catalogYearBce(int year) {
    return '$year BCE';
  }

  @override
  String catalogMoreSubjects(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '+$countString more';
  }

  @override
  String get catalogShowAllSubjects => 'Show all subjects';

  @override
  String get catalogAboutBook => 'About this book';

  @override
  String get catalogGenre => 'Genre';

  @override
  String get catalogForm => 'Form';

  @override
  String get catalogAudience => 'Audience';

  @override
  String get catalogFilters => 'Filters';

  @override
  String catalogFiltersApplied(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Filters, $count applied',
      one: 'Filters, 1 applied',
    );
    return '$_temp0';
  }

  @override
  String get catalogShow => 'Show';

  @override
  String get catalogFor => 'For';

  @override
  String get catalogClearFilters => 'Clear all';

  @override
  String get catalogFiction => 'Fiction';

  @override
  String get catalogForms => 'Forms';

  @override
  String get catalogNonfiction => 'Nonfiction';

  @override
  String get catalogCloseFilters => 'Close filters';

  @override
  String catalogShowResults(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Show $countString results',
      one: 'Show 1 result',
    );
    return '$_temp0';
  }

  @override
  String get catalogShowAllResults => 'Show results';

  @override
  String catalogRemoveFilter(String filter) {
    return 'Remove $filter';
  }

  @override
  String get catalogSeries => 'Series';

  @override
  String catalogSeriesPosition(String series, int position) {
    return '$series, book $position';
  }

  @override
  String get catalogLength => 'Length';

  @override
  String catalogWordCount(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString words',
      one: '1 word',
    );
    return '$_temp0';
  }

  @override
  String get catalogReleased => 'Released';

  @override
  String catalogReleasedOn(DateTime date) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMMMMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return '$dateString';
  }

  @override
  String catalogReleasedBy(DateTime date, String source) {
    final intl.DateFormat dateDateFormat = intl.DateFormat.yMMMMd(localeName);
    final String dateString = dateDateFormat.format(date);

    return '$dateString by $source';
  }

  @override
  String catalogMoreByAuthor(String author) {
    return 'More by $author';
  }

  @override
  String catalogAllByAuthor(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'All $countString';
  }

  @override
  String get catalogViewSource => 'View at source';

  @override
  String catalogSupportSource(String project) {
    return 'Support $project';
  }

  @override
  String get catalogLinkFailed => 'The source could not be opened. Try again.';

  @override
  String get catalogSaveTo => 'Save to';

  @override
  String get catalogPrivateLibrary => 'Private library on this device';

  @override
  String get catalogAdd => 'Add to library';

  @override
  String get catalogAdding => 'Downloading and adding…';

  @override
  String get catalogCancelling => 'Cancelling…';

  @override
  String get catalogCancelled => 'Download cancelled.';

  @override
  String get catalogAddFailed =>
      'The book could not be added. Check your connection and save location, then try again.';

  @override
  String get catalogLocationChanged =>
      'The save location changed. Choose a save location again before adding.';

  @override
  String get catalogLocationsFailed => 'Save locations could not be loaded.';

  @override
  String get catalogLocationsLoading => 'Loading save locations…';

  @override
  String get catalogAdded => 'Added to your library';

  @override
  String get catalogAlreadyAdded => 'Already in your library';

  @override
  String get catalogRead => 'Read';

  @override
  String get catalogBackToSearch => 'Back to Search';

  @override
  String editionLocations(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count locations',
      one: '1 location',
    );
    return '$_temp0';
  }

  @override
  String get settingsSections => 'Settings sections';

  @override
  String get settingsSourcesTab => 'Sources';

  @override
  String get settingsReadingTab => 'Reading';

  @override
  String get settingsPdfComicsTab => 'PDF & comics';

  @override
  String get settingsSourcesIntro =>
      'Books in these folders appear on your shelf.';

  @override
  String get settingsReadingIntro =>
      'Every book opens with these. Aa in the reader changes them too.';

  @override
  String get settingsStorageTab => 'Storage';

  @override
  String get settingsDataTab => 'Your data';

  @override
  String get settingsExportData => 'Export your data';

  @override
  String get settingsExportDataHint =>
      'Save a JSON copy of your library details, collections, bookmarks, notes, reading positions, and reader preferences. Book files and connections aren’t included.';

  @override
  String get settingsExportDataButton => 'Export';

  @override
  String get settingsExportDataSaving => 'Exporting…';

  @override
  String get settingsExportDataSaved => 'Your data was saved.';

  @override
  String get settingsExportDataFailed =>
      'Couldn’t save your data. Try exporting again.';

  @override
  String get settingsStorageIntro =>
      'Books you open from a source are downloaded to this device, and open again without downloading while a copy is here.';

  @override
  String get settingsContentTab => 'Content';

  @override
  String get settingsContentIntro =>
      'Free books for readers 18 or older stay out of sight until you choose otherwise.';

  @override
  String get settingsShowAdult => 'Show 18+ free books';

  @override
  String get settingsShowAdultHint =>
      'Free books restricted to readers 18 or older appear in Search and can be filtered.';

  @override
  String get settingsHideAdult => 'Hide 18+ books in my library';

  @override
  String get settingsHideAdultHint =>
      'Your own books whose file marks them 18+ stay off your shelf.';

  @override
  String get adultConfirmTitle => 'Are you 18 or older?';

  @override
  String get adultConfirmBody =>
      'These free books are restricted to readers 18 or older. You can turn them off again in Settings.';

  @override
  String get adultConfirmAction => 'I’m 18 or older';

  @override
  String get storageDownloadLimit => 'Automatic download limit';

  @override
  String storageDownloadLimitHint(String used) {
    return '$used used. Kept books and books copied into Shōsai don’t count toward this limit.';
  }

  @override
  String get storageRemoveUnread => 'Remove downloads unread for 30 days';

  @override
  String get storageRemoveUnreadHint =>
      'A removed book downloads again the next time you open it, which needs a connection. Its notes and your place stay. Kept books are never removed.';

  @override
  String get storageFailed => 'Couldn’t read or save the storage settings.';

  @override
  String storageMegabytes(String size) {
    return '$size MB';
  }

  @override
  String storageGigabytes(String size) {
    return '$size GB';
  }

  @override
  String get settingsTextSizeHint => 'EPUB books open at this size.';

  @override
  String get settingsComicsRead => 'Comics read';

  @override
  String get settingsAddSource => 'Add a source';

  @override
  String get settingsAddDropboxHint => 'Books in this app’s folder under Apps';

  @override
  String get settingsAddGoogleDriveHint => 'Choose a folder in My Drive';

  @override
  String get settingsAddFolder => 'A folder on this computer';

  @override
  String get settingsAddFolderHint =>
      'Books stay where they are. Synced folders work too.';

  @override
  String get sourceStatusConnected => 'Connected';

  @override
  String get sourceStatusReconnect => 'Reconnect needed';

  @override
  String get sourceStatusUnreachable => 'Couldn’t refresh';

  @override
  String sourceRevokedTitle(String source) {
    return '$source stopped allowing access';
  }

  @override
  String get sourceChange => 'Change';

  @override
  String get sourceBookAccess => 'Book access';

  @override
  String get sourceSignIn => 'Sign-in';

  @override
  String sourceDisconnect(String source) {
    return 'Disconnect $source';
  }

  @override
  String sourceDisconnectAccountHint(String source) {
    return 'Removes the sign-in for this $source connection from this device. Books from this connection that you haven’t opened or added to your library no longer appear in it. Books you’ve opened or added stay, with their notes and bookmarks, but those available only through this connection won’t open until you connect it again, unless you kept them on this device. Nothing in $source is deleted.';
  }

  @override
  String get sourceDisconnectFolderHint =>
      'Stops reading this folder. Books from this folder that you haven’t opened or added to your library no longer appear in it. Books you’ve opened or added stay, with their notes and bookmarks, but those available only from this folder won’t open until you add it again, unless you kept them on this device. Nothing in the folder is deleted.';

  @override
  String sourceDisconnectConfirm(String source) {
    return 'Disconnect $source?';
  }

  @override
  String get sourceDisconnectAction => 'Disconnect';

  @override
  String get sourceChooseFolder => 'Choose a source folder';

  @override
  String get settingsReadingPage => 'Page';

  @override
  String get settingsReadingTurning => 'Turning pages';

  @override
  String get sourceDropbox => 'Dropbox';

  @override
  String get sourceGoogleDrive => 'Google Drive';

  @override
  String get readerDecreaseLineSpacing => 'Decrease line spacing';

  @override
  String get readerIncreaseLineSpacing => 'Increase line spacing';

  @override
  String get sourceReconnectFolderHint =>
      'Shōsai can no longer read this folder. Disconnect it, then add the folder again under Add a source. Your notes and bookmarks stay in your library.';

  @override
  String get sourceReconnectDropboxHint =>
      'This version of Shōsai can’t reconnect this source. To keep reading its folder, keep this source and try signing in again from the version of Shōsai that connected it. If this version can add Dropbox, adding it here may connect a different app folder. Your notes and bookmarks stay in your library.';

  @override
  String sourceCleanupFailed(String source) {
    return '$source is disconnected, but its sign-in couldn’t be removed from this device.';
  }

  @override
  String get sourceName => 'Name';

  @override
  String get sourceNameHint =>
      'Helps you tell sources apart. Kept on this device.';

  @override
  String get sourceNameSave => 'Save';

  @override
  String get sourceTypeDropbox => 'Dropbox';

  @override
  String get sourceTypeGoogleDrive => 'Google Drive';

  @override
  String get sourceTypeFolder => 'Folder';
}
