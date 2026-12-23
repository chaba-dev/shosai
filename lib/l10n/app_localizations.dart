// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ja.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ja'),
  ];

  /// No description provided for @librarySeriesBadge.
  ///
  /// In en, this message translates to:
  /// **'Series'**
  String get librarySeriesBadge;

  /// No description provided for @librarySeriesProgress.
  ///
  /// In en, this message translates to:
  /// **'{read} of {total} read'**
  String librarySeriesProgress(int read, int total);

  /// No description provided for @librarySeriesCandidatesHint.
  ///
  /// In en, this message translates to:
  /// **'These books share a series name but list no author. Group them to read them as one series.'**
  String get librarySeriesCandidatesHint;

  /// No description provided for @librarySeriesCandidateBooks.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 book} other{{count} books}}'**
  String librarySeriesCandidateBooks(int count);

  /// A series candidate's ComicInfo Volume, which tells runs with one name apart, and its book count.
  ///
  /// In en, this message translates to:
  /// **'Volume {run} · {count, plural, =1{1 book} other{{count} books}}'**
  String librarySeriesCandidateRunBooks(String run, int count);

  /// No description provided for @librarySeriesGroupAction.
  ///
  /// In en, this message translates to:
  /// **'Group as series'**
  String get librarySeriesGroupAction;

  /// Accessible name of the All books / Collections switch under the Library header (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'Library view'**
  String get libraryViewLabel;

  /// The Collections view of the library, its section head, and the way back from an open collection.
  ///
  /// In en, this message translates to:
  /// **'Collections'**
  String get libraryCollections;

  /// The order of the Collections view, which is always by name.
  ///
  /// In en, this message translates to:
  /// **'By name'**
  String get libraryCollectionsByName;

  /// No description provided for @libraryCollectionsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No collections yet'**
  String get libraryCollectionsEmpty;

  /// No description provided for @libraryCollectionsNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No collections match'**
  String get libraryCollectionsNoMatches;

  /// The Library filter's placeholder and tooltip while Collections shows, which filters by collection name.
  ///
  /// In en, this message translates to:
  /// **'Search collection names'**
  String get searchCollectionsPlaceholder;

  /// No description provided for @libraryCollectionsNoMatchesBody.
  ///
  /// In en, this message translates to:
  /// **'No collection names match your search.'**
  String get libraryCollectionsNoMatchesBody;

  /// No description provided for @libraryCollectionAddEllipsis.
  ///
  /// In en, this message translates to:
  /// **'Add to collection…'**
  String get libraryCollectionAddEllipsis;

  /// No description provided for @libraryCollectionPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Add to collection} other{Add {count} books to a collection}}'**
  String libraryCollectionPickerTitle(int count);

  /// No description provided for @libraryCollectionPickerHint.
  ///
  /// In en, this message translates to:
  /// **'Books go at the end. A book already in a collection keeps its place.'**
  String get libraryCollectionPickerHint;

  /// No description provided for @libraryCollectionPickerNew.
  ///
  /// In en, this message translates to:
  /// **'New collection…'**
  String get libraryCollectionPickerNew;

  /// Beside a checked collection in the collection picker: the book is in it.
  ///
  /// In en, this message translates to:
  /// **'Already in this collection'**
  String get libraryCollectionPickerIn;

  /// Takes a book out of the open collection; the book stays in the library.
  ///
  /// In en, this message translates to:
  /// **'Remove from collection'**
  String get libraryCollectionRemoveBook;

  /// No description provided for @libraryCollectionUnread.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t read these books to identify them. Check the connection, then try again.'**
  String get libraryCollectionUnread;

  /// Creates a collection: the tile ending the Collections grid, the empty view's button and the naming dialog's title.
  ///
  /// In en, this message translates to:
  /// **'New collection'**
  String get libraryCollectionNew;

  /// An empty collection: inside its card's dashed frame and over its empty page.
  ///
  /// In en, this message translates to:
  /// **'No books yet'**
  String get libraryCollectionNoBooks;

  /// No description provided for @libraryCollectionEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Books you add appear here.'**
  String get libraryCollectionEmptyBody;

  /// A collection page's action: every book shows in select mode, and the chosen ones join the collection.
  ///
  /// In en, this message translates to:
  /// **'Add from library'**
  String get libraryCollectionAddFromLibrary;

  /// The select-mode head while Add from library chooses books for the collection named name.
  ///
  /// In en, this message translates to:
  /// **'Add to {name}'**
  String libraryCollectionAddingTo(String name);

  /// Add from library's capsule action: adds the chosen books to the collection.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{Add books} =1{Add 1 book} other{Add {count} books}}'**
  String libraryCollectionAddBooks(int count);

  /// Add from library: under a book the collection already holds, which cannot be chosen.
  ///
  /// In en, this message translates to:
  /// **'In this collection'**
  String get libraryCollectionHeld;

  /// A collection card's count.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 book} other{{count} books}}'**
  String libraryCollectionBookCount(int count);

  /// Names the control beside a collection's sort that sorts ascending or descending.
  ///
  /// In en, this message translates to:
  /// **'Direction'**
  String get libraryCollectionSortDirection;

  /// A collection sorted by title or author, ascending.
  ///
  /// In en, this message translates to:
  /// **'A to Z'**
  String get libraryCollectionSortAToZ;

  /// A collection sorted by title or author, descending.
  ///
  /// In en, this message translates to:
  /// **'Z to A'**
  String get libraryCollectionSortZToA;

  /// A collection sorted by Recent, ascending: the book read or added longest ago first.
  ///
  /// In en, this message translates to:
  /// **'Oldest first'**
  String get libraryCollectionSortOldestFirst;

  /// A collection sorted by Recent, descending: the book read or added most recently first.
  ///
  /// In en, this message translates to:
  /// **'Newest first'**
  String get libraryCollectionSortNewestFirst;

  /// No description provided for @libraryCollectionActions.
  ///
  /// In en, this message translates to:
  /// **'Collection actions'**
  String get libraryCollectionActions;

  /// No description provided for @libraryCollectionRename.
  ///
  /// In en, this message translates to:
  /// **'Rename…'**
  String get libraryCollectionRename;

  /// No description provided for @libraryCollectionRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename collection'**
  String get libraryCollectionRenameTitle;

  /// No description provided for @libraryCollectionDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete collection…'**
  String get libraryCollectionDelete;

  /// No description provided for @libraryCollectionName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get libraryCollectionName;

  /// No description provided for @libraryCollectionCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get libraryCollectionCreate;

  /// No description provided for @libraryCollectionNameTaken.
  ///
  /// In en, this message translates to:
  /// **'A collection already has that name.'**
  String get libraryCollectionNameTaken;

  /// No description provided for @libraryCollectionChanged.
  ///
  /// In en, this message translates to:
  /// **'The collection changed. Look again.'**
  String get libraryCollectionChanged;

  /// No description provided for @libraryCollectionDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete “{name}”?'**
  String libraryCollectionDeleteTitle(String name);

  /// No description provided for @libraryCollectionDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'The collection goes away. Its books stay in your library.'**
  String get libraryCollectionDeleteBody;

  /// No description provided for @libraryCollectionDeleteAction.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get libraryCollectionDeleteAction;

  /// No description provided for @librarySeriesUngroupAction.
  ///
  /// In en, this message translates to:
  /// **'Ungroup'**
  String get librarySeriesUngroupAction;

  /// Merges the runs of one series name, told apart only by ComicInfo Volume, into one series.
  ///
  /// In en, this message translates to:
  /// **'Treat as one series'**
  String get librarySeriesTreatAsOneAction;

  /// A series name asserted under several ComicInfo Volume values: how many, and its book count.
  ///
  /// In en, this message translates to:
  /// **'{runs} volumes · {count, plural, =1{1 book} other{{count} books}}'**
  String librarySeriesCandidateRunsBooks(int runs, int count);

  /// Undoes how the library regrouped a series and groups its books by their own metadata again.
  ///
  /// In en, this message translates to:
  /// **'Use source metadata'**
  String get librarySeriesUseSourceMetadata;

  /// A book's series line under its title: the series name and the book's position label, such as Book 2.
  ///
  /// In en, this message translates to:
  /// **'{series} · {position}'**
  String librarySeriesLine(String series, String position);

  /// No description provided for @librarySeriesPosition.
  ///
  /// In en, this message translates to:
  /// **'Book {number}'**
  String librarySeriesPosition(String number);

  /// The position of a collected volume in a manga series.
  ///
  /// In en, this message translates to:
  /// **'Volume {number}'**
  String librarySeriesVolumePosition(String number);

  /// The position of a chapter in a manga series.
  ///
  /// In en, this message translates to:
  /// **'Chapter {number}'**
  String librarySeriesChapterPosition(String number);

  /// The heading over a manga series' collected volumes.
  ///
  /// In en, this message translates to:
  /// **'Volumes'**
  String get librarySeriesVolumesShelf;

  /// The heading over a manga series' chapters.
  ///
  /// In en, this message translates to:
  /// **'Chapters'**
  String get librarySeriesChaptersShelf;

  /// The heading over a manga series' numbered EPUBs.
  ///
  /// In en, this message translates to:
  /// **'Books'**
  String get librarySeriesBooksShelf;

  /// Shown when EPUB component positions and decimal fractions cannot be compared.
  ///
  /// In en, this message translates to:
  /// **'These books use different numbering systems. Numbered books are shown by title.'**
  String get librarySeriesOrderUnresolved;

  /// Missing whole-number positions on the Books shelf.
  ///
  /// In en, this message translates to:
  /// **'Missing books: {list}'**
  String librarySeriesMissingBooks(String list);

  /// The heading over a manga series' unnumbered books.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get librarySeriesOtherShelf;

  /// Under a manga series' Volumes shelf: the volume numbers missing between those in the library, such as 2–3, 7.
  ///
  /// In en, this message translates to:
  /// **'Missing volumes: {ranges}'**
  String librarySeriesMissingVolumes(String ranges);

  /// Under a manga series' Chapters shelf: the chapter numbers missing between those in the library, such as 4–5, 9.
  ///
  /// In en, this message translates to:
  /// **'Missing chapters: {ranges}'**
  String librarySeriesMissingChapters(String ranges);

  /// The missing numbers named, and how many more are missing beyond them.
  ///
  /// In en, this message translates to:
  /// **'{ranges} and {count} more'**
  String librarySeriesMissingMore(String ranges, String count);

  /// Between two ranges of missing numbers.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get librarySeriesMissingSeparator;

  /// No description provided for @librarySelectAction.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get librarySelectAction;

  /// No description provided for @librarySelectionCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String librarySelectionCount(int count);

  /// No description provided for @librarySelectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get librarySelectAll;

  /// No description provided for @librarySelectThrough.
  ///
  /// In en, this message translates to:
  /// **'Select through…'**
  String get librarySelectThrough;

  /// Select mode: adds the chosen books to a collection the reader picks.
  ///
  /// In en, this message translates to:
  /// **'Collection'**
  String get librarySelectionCollect;

  /// No description provided for @librarySelectionRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get librarySelectionRemove;

  /// No description provided for @librarySelectThroughHint.
  ///
  /// In en, this message translates to:
  /// **'Choose the last book'**
  String get librarySelectThroughHint;

  /// No description provided for @librarySelectionEnd.
  ///
  /// In en, this message translates to:
  /// **'End selection'**
  String get librarySelectionEnd;

  /// No description provided for @librarySeriesAdd.
  ///
  /// In en, this message translates to:
  /// **'Add to series'**
  String get librarySeriesAdd;

  /// No description provided for @librarySeriesAddEllipsis.
  ///
  /// In en, this message translates to:
  /// **'Add to series…'**
  String get librarySeriesAddEllipsis;

  /// No description provided for @librarySeriesRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove from series'**
  String get librarySeriesRemove;

  /// A book menu action that opens Edit series: the series the book is in and what each source says about it (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'Edit series…'**
  String get librarySeriesEditEllipsis;

  /// No description provided for @librarySeriesEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit series'**
  String get librarySeriesEditTitle;

  /// No description provided for @librarySeriesEditNone.
  ///
  /// In en, this message translates to:
  /// **'This book isn\'t in a series.'**
  String get librarySeriesEditNone;

  /// Shown under a series in Edit series when the book's sources disagree on its position; rejecting one source's assertion settles it.
  ///
  /// In en, this message translates to:
  /// **'These sources give different positions. Reject one to settle it.'**
  String get librarySeriesEditConflict;

  /// A conflicting position given as every value, such as 6 or 7; values is the comma-separated list of all but the last.
  ///
  /// In en, this message translates to:
  /// **'{values} or {last}'**
  String librarySeriesEditEither(String values, String last);

  /// No description provided for @librarySeriesEditSourceEpub3.
  ///
  /// In en, this message translates to:
  /// **'EPUB 3 metadata'**
  String get librarySeriesEditSourceEpub3;

  /// calibre is the e-book manager's name and stays lower case.
  ///
  /// In en, this message translates to:
  /// **'calibre metadata'**
  String get librarySeriesEditSourceCalibre;

  /// The ComicInfo.xml metadata file of a comic archive; the name stays Latin in every locale.
  ///
  /// In en, this message translates to:
  /// **'ComicInfo'**
  String get librarySeriesEditSourceComicInfo;

  /// The free book catalog the book was downloaded from, which gave its series.
  ///
  /// In en, this message translates to:
  /// **'Catalog acquisition'**
  String get librarySeriesEditSourceCatalog;

  /// Shown under a series in Edit series when a series split assigned the book there: its position, even a conflict, stays as it was when the split was made (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'A split keeps this position until the split is cleared.'**
  String get librarySeriesEditKept;

  /// Shown under a series in Edit series that a source of the book names but the book is not in: it left it, by a rejection or a removal, or the series has not formed yet (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'This book isn\'t in this series.'**
  String get librarySeriesEditOutside;

  /// Stops one source's series assertion from counting; other sources still count.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get librarySeriesEditReject;

  /// Lets a rejected source's series assertion count again.
  ///
  /// In en, this message translates to:
  /// **'Restore'**
  String get librarySeriesEditRestore;

  /// No description provided for @librarySeriesEditRejected.
  ///
  /// In en, this message translates to:
  /// **'Rejected'**
  String get librarySeriesEditRejected;

  /// No description provided for @librarySeriesEditAddAnother.
  ///
  /// In en, this message translates to:
  /// **'Add to another series…'**
  String get librarySeriesEditAddAnother;

  /// No description provided for @librarySeriesEditDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get librarySeriesEditDone;

  /// On a series in Edit series: closes Edit series and opens that series' page, so a series folded inside another stays reachable from its books (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'Open series'**
  String get librarySeriesEditOpen;

  /// On the series in Edit series whose page is already open, in place of Open series (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'This page'**
  String get librarySeriesEditHere;

  /// A book menu action that opens Edit genres: the book's genres, audiences and form, which the reader can correct (RFD 25).
  ///
  /// In en, this message translates to:
  /// **'Edit genres…'**
  String get libraryGenreEditEllipsis;

  /// No description provided for @libraryGenreEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit genres'**
  String get libraryGenreEditTitle;

  /// Beside a kind in Edit genres: its values come from the free book catalog's record of this book.
  ///
  /// In en, this message translates to:
  /// **'From the catalog'**
  String get libraryGenreEditSourceCatalog;

  /// Beside a kind in Edit genres: its values come from the book file's own metadata.
  ///
  /// In en, this message translates to:
  /// **'From the file'**
  String get libraryGenreEditSourceFile;

  /// Beside a kind in Edit genres: the reader chose its values, which stand over the catalog's and the file's.
  ///
  /// In en, this message translates to:
  /// **'Set by you'**
  String get libraryGenreEditSourceReader;

  /// Beside a kind in Edit genres: no source gives the book a value of this kind.
  ///
  /// In en, this message translates to:
  /// **'Not set'**
  String get libraryGenreEditSourceNone;

  /// Beside a kind in Edit genres: the book's files have different values of this kind; the shown file's values are listed.
  ///
  /// In en, this message translates to:
  /// **'Varies by file'**
  String get libraryGenreEditSourceMixed;

  /// No description provided for @libraryGenreEditPrimaryHint.
  ///
  /// In en, this message translates to:
  /// **'The first genre you choose is the primary one.'**
  String get libraryGenreEditPrimaryHint;

  /// Read by screen readers on the genre chip that is the book's primary genre.
  ///
  /// In en, this message translates to:
  /// **'Primary'**
  String get libraryGenreEditPrimaryLabel;

  /// Drops the reader's correction of one kind in Edit genres, so the catalog's or the file's values stand again.
  ///
  /// In en, this message translates to:
  /// **'Use source metadata'**
  String get libraryGenreEditUseSource;

  /// No description provided for @libraryGenreEditSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get libraryGenreEditSave;

  /// No description provided for @librarySeriesOpen.
  ///
  /// In en, this message translates to:
  /// **'Open {name}'**
  String librarySeriesOpen(String name);

  /// No description provided for @librarySeriesMerge.
  ///
  /// In en, this message translates to:
  /// **'Merge into…'**
  String get librarySeriesMerge;

  /// Series menu item that opens a dialog to name the open series.
  ///
  /// In en, this message translates to:
  /// **'Rename series…'**
  String get librarySeriesRename;

  /// No description provided for @librarySeriesRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename series'**
  String get librarySeriesRenameTitle;

  /// No description provided for @librarySeriesRenameSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get librarySeriesRenameSave;

  /// Series menu item that removes the name the reader gave the open series; it shows the name its files give, or the one it was made with, again. Other corrections stay.
  ///
  /// In en, this message translates to:
  /// **'Use original name'**
  String get librarySeriesClearName;

  /// Shown when the reader acted on a series that another series has joined, or that changed otherwise, since it was shown; nothing was changed.
  ///
  /// In en, this message translates to:
  /// **'This series changed. Look at it again.'**
  String get librarySeriesChanged;

  /// No description provided for @librarySeriesActions.
  ///
  /// In en, this message translates to:
  /// **'Series actions'**
  String get librarySeriesActions;

  /// No description provided for @librarySeriesPickerAddTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Add 1 book to a series} other{Add {count} books to a series}}'**
  String librarySeriesPickerAddTitle(int count);

  /// The series being merged, by its name.
  ///
  /// In en, this message translates to:
  /// **'Merge {name} into…'**
  String librarySeriesPickerMergeTitle(String name);

  /// No description provided for @librarySeriesPickerAddHint.
  ///
  /// In en, this message translates to:
  /// **'Your files are not changed.'**
  String get librarySeriesPickerAddHint;

  /// No description provided for @librarySeriesPickerMergeHint.
  ///
  /// In en, this message translates to:
  /// **'Its books join the series you pick. Notes stay with each book.'**
  String get librarySeriesPickerMergeHint;

  /// No description provided for @librarySeriesPickerSearch.
  ///
  /// In en, this message translates to:
  /// **'Find a series'**
  String get librarySeriesPickerSearch;

  /// No description provided for @librarySeriesPickerNew.
  ///
  /// In en, this message translates to:
  /// **'New series…'**
  String get librarySeriesPickerNew;

  /// No description provided for @librarySeriesPickerNewHint.
  ///
  /// In en, this message translates to:
  /// **'Name it next'**
  String get librarySeriesPickerNewHint;

  /// No description provided for @librarySeriesPickerYours.
  ///
  /// In en, this message translates to:
  /// **'Your series'**
  String get librarySeriesPickerYours;

  /// No description provided for @librarySeriesPickerNone.
  ///
  /// In en, this message translates to:
  /// **'No series match'**
  String get librarySeriesPickerNone;

  /// No description provided for @librarySeriesFilesChanged.
  ///
  /// In en, this message translates to:
  /// **'These books changed while you were choosing. Select them again.'**
  String get librarySeriesFilesChanged;

  /// No description provided for @librarySeriesFileUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t read “{name}” to identify it. Check the connection, then try again.'**
  String librarySeriesFileUnreadable(String name);

  /// No description provided for @librarySeriesPickerFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t load series. Try again.'**
  String get librarySeriesPickerFailed;

  /// No description provided for @librarySeriesPickerName.
  ///
  /// In en, this message translates to:
  /// **'Series name'**
  String get librarySeriesPickerName;

  /// No description provided for @librarySeriesPickerCreate.
  ///
  /// In en, this message translates to:
  /// **'Create series'**
  String get librarySeriesPickerCreate;

  /// No description provided for @librarySeriesBooks.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 book} other{{count} books}}'**
  String librarySeriesBooks(int count);

  /// Select mode in a series: moves the chosen books into a series of their own and the other books into another (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'Split off…'**
  String get librarySeriesSplitOff;

  /// No description provided for @librarySeriesSplitTitle.
  ///
  /// In en, this message translates to:
  /// **'Split into two series'**
  String get librarySeriesSplitTitle;

  /// No description provided for @librarySeriesSplitHint.
  ///
  /// In en, this message translates to:
  /// **'Your files are not changed. You can undo the split later.'**
  String get librarySeriesSplitHint;

  /// No description provided for @librarySeriesSplitChosen.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{The book you selected} other{The {count} books you selected}}'**
  String librarySeriesSplitChosen(int count);

  /// No description provided for @librarySeriesSplitRest.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{The other book} other{The other {count} books}}'**
  String librarySeriesSplitRest(int count);

  /// No description provided for @librarySeriesSplitAction.
  ///
  /// In en, this message translates to:
  /// **'Split'**
  String get librarySeriesSplitAction;

  /// Series menu: puts the books of a split series back in the series it was split from.
  ///
  /// In en, this message translates to:
  /// **'Undo split'**
  String get librarySeriesSplitUndo;

  /// Iced reference key: library (crates/shosai-app/locales/en-US/main.ftl).
  ///
  /// In en, this message translates to:
  /// **'Library'**
  String get libraryTitle;

  /// No description provided for @libraryCheckingSource.
  ///
  /// In en, this message translates to:
  /// **'Checking {source}'**
  String libraryCheckingSource(String source);

  /// Metadata candidates found in the current source; the total book count is unknown until the scan completes.
  ///
  /// In en, this message translates to:
  /// **'Source {index} of {total} · {books, plural, =1{1 book found} other{{books} books found}}'**
  String libraryDiscoveryCount(int index, int total, int books);

  /// No description provided for @libraryCheckCancelled.
  ///
  /// In en, this message translates to:
  /// **'Library check cancelled.'**
  String get libraryCheckCancelled;

  /// Iced reference key: search-library-placeholder. The retained Flutter string keeps the approved candidate wording.
  ///
  /// In en, this message translates to:
  /// **'Search title or author'**
  String get searchLibraryPlaceholder;

  /// Iced reference key: all (compact filter row).
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get filterAll;

  /// Iced reference key: all-books (wide sidebar).
  ///
  /// In en, this message translates to:
  /// **'All books'**
  String get filterAllBooks;

  /// Iced reference key: settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get filterSettings;

  /// Iced reference key: add-books. The Flutter action draws the plus as an icon, so the label carries no plus sign.
  ///
  /// In en, this message translates to:
  /// **'Add books'**
  String get addBooksAction;

  /// Iced reference key: cancel. Iced's cancel-adding-books-progress variant needs import progress the Flutter model does not carry yet.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancelImportAction;

  /// Retained Flutter capability (load cancellation); no Iced library-header counterpart.
  ///
  /// In en, this message translates to:
  /// **'Cancel operation'**
  String get cancelOperationTooltip;

  /// Retained Flutter capability; no Iced library-header counterpart.
  ///
  /// In en, this message translates to:
  /// **'Refresh library'**
  String get refreshLibraryTooltip;

  /// Iced reference key: unknown-author. Shown on the card when a book has no author.
  ///
  /// In en, this message translates to:
  /// **'Unknown author'**
  String get cardUnknownAuthor;

  /// Iced reference key: not-started. The card's reading status at zero progress.
  ///
  /// In en, this message translates to:
  /// **'Not started'**
  String get cardNotStarted;

  /// A book's reading status once it is read to the end.
  ///
  /// In en, this message translates to:
  /// **'Finished'**
  String get cardFinished;

  /// Iced reference key: percent. The card's reading status above zero progress; the placeholder is the rounded percentage, never concatenated in Dart.
  ///
  /// In en, this message translates to:
  /// **'{percentage}%'**
  String cardPercentRead(int percentage);

  /// Retained Flutter semantics label for the card's cover image.
  ///
  /// In en, this message translates to:
  /// **'Cover of {title}'**
  String cardCoverSemantics(String title);

  /// Semantics label for a shelf card's title: the title with its author, which the card shows only on a generated cover.
  ///
  /// In en, this message translates to:
  /// **'{title}, by {author}'**
  String cardTitleByAuthorSemantics(String title, String author);

  /// Retained Flutter tooltip for the card's overflow action; no Iced counterpart (Iced draws a bare glyph).
  ///
  /// In en, this message translates to:
  /// **'Book actions'**
  String get cardActionsTooltip;

  /// Iced reference key: remove-from-library. The card menu's action for a referenced book.
  ///
  /// In en, this message translates to:
  /// **'Remove from library'**
  String get cardRemoveFromLibrary;

  /// Retained Flutter variant of the card menu's action: a managed book also deletes the private copy. The confirmation dialog still explains the deletion.
  ///
  /// In en, this message translates to:
  /// **'Remove and delete copy'**
  String get cardRemoveManagedCopy;

  /// Iced reference key: removing. The card's status while its removal is in flight.
  ///
  /// In en, this message translates to:
  /// **'Removing…'**
  String get cardRemoving;

  /// Iced reference key: loading-more. The collection's paging feedback; the owner replaced the retained Load more button with automatic next-page loading (2026-09-25).
  ///
  /// In en, this message translates to:
  /// **'Loading more…'**
  String get libraryLoadingMore;

  /// Iced reference key: continue-reading. The collection section heading above the continue card.
  ///
  /// In en, this message translates to:
  /// **'Continue reading'**
  String get libraryContinueReading;

  /// The Continue reading hero's primary action, which opens the book at its saved place.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get libraryContinue;

  /// Iced reference key: percent-complete. The continue card's progress label; the placeholder is the rounded percentage, never concatenated in Dart.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% complete'**
  String libraryPercentComplete(int percentage);

  /// Iced reference key: search-results. The collection section title while a search is active; the unfiltered title reuses filterAllBooks (Iced all-books).
  ///
  /// In en, this message translates to:
  /// **'Search results'**
  String get librarySearchResults;

  /// Iced reference key: empty-library-heading. The empty-library composition's 24 px heading.
  ///
  /// In en, this message translates to:
  /// **'A quiet place for every book'**
  String get libraryEmptyHeading;

  /// Iced reference key: empty-library. The empty-library composition's body; a library failure replaces it with the failure's own text.
  ///
  /// In en, this message translates to:
  /// **'No books in library. Import files to get started.'**
  String get libraryEmptyBody;

  /// Iced reference key: no-matching-books. The no-matches composition's 24 px heading.
  ///
  /// In en, this message translates to:
  /// **'No matching books'**
  String get libraryNoMatchesHeading;

  /// Iced reference key: empty-search. The no-matches composition's body; a library failure replaces it with the failure's own text.
  ///
  /// In en, this message translates to:
  /// **'No books match your search or filter.'**
  String get libraryNoMatchesBody;

  /// Iced reference key: add-first-books. The empty-library action; the Flutter action draws the plus as an icon, so the label carries no plus sign.
  ///
  /// In en, this message translates to:
  /// **'Add your first books'**
  String get libraryAddFirstBooks;

  /// Retained Flutter recovery action on the collection's failure alert; Iced's alert bar carries no action.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get libraryRetry;

  /// Retained Flutter debt state (provider cleanup pending); Iced has no counterpart. The wording is the pre-3C surface, now translated.
  ///
  /// In en, this message translates to:
  /// **'Temporary import data could not be removed yet.'**
  String get libraryCleanupPending;

  /// Retained Flutter recovery action for the provider-cleanup debt state.
  ///
  /// In en, this message translates to:
  /// **'Retry cleanup'**
  String get libraryCleanupRetry;

  /// Retained Flutter debt state (managed file deletion pending); Iced has no counterpart. The wording is the pre-3C surface, now translated.
  ///
  /// In en, this message translates to:
  /// **'Book removed. Its private copy will be deleted later.'**
  String get libraryDeletionPending;

  /// Retained Flutter acknowledgement action for the managed-deletion debt state.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get libraryDeletionDismiss;

  /// Package 2D notice copy: brief success after a clean import. Owned by 2D; the catalog entry is added by 3C so the notice module compiles.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Imported 1 book.} other{Imported {count} books.}}'**
  String noticeImportSucceeded(int count);

  /// Package 2D notice copy: persistent failure title after a partial import.
  ///
  /// In en, this message translates to:
  /// **'Some books could not be imported.'**
  String get noticeImportPartialTitle;

  /// Package 2D notice copy: persistent failure title after a failed import.
  ///
  /// In en, this message translates to:
  /// **'The import could not be completed.'**
  String get noticeImportFailedTitle;

  /// Package 2D notice copy: brief success after saving reader settings.
  ///
  /// In en, this message translates to:
  /// **'Reader settings saved.'**
  String get noticeSettingsSaved;

  /// Package 2D notice copy: persistent failure after a failed settings save.
  ///
  /// In en, this message translates to:
  /// **'Reader settings could not be saved.'**
  String get noticeSettingsSaveFailed;

  /// Package 2D notice copy: brief success after a removal.
  ///
  /// In en, this message translates to:
  /// **'Book removed.'**
  String get noticeBookRemoved;

  /// Package 2D notice copy: persistent failure after a failed removal.
  ///
  /// In en, this message translates to:
  /// **'The book could not be removed.'**
  String get noticeBookRemovalFailed;

  /// Package 2D notice copy: recovery action label.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get noticeRetry;

  /// Package 2D notice copy: acknowledgement action label.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get noticeDismiss;

  /// The phone reader toolbar back control (a chevron); its accessible name and tooltip.
  ///
  /// In en, this message translates to:
  /// **'Back to library'**
  String get readerBackToLibrary;

  /// Iced reference key: reader. The reader chrome title when no document title is available.
  ///
  /// In en, this message translates to:
  /// **'Reader'**
  String get readerFallbackTitle;

  /// Iced reference key: contents.
  ///
  /// In en, this message translates to:
  /// **'Contents'**
  String get readerContentsAction;

  /// The reader toolbar Aa control and the popover it opens: page theme, text size, zoom.
  ///
  /// In en, this message translates to:
  /// **'Display settings'**
  String get readerAppearanceAction;

  /// The reader toolbar Notes control and the panel it opens: bookmarks and highlights in this book.
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get readerNotesAction;

  /// The Notes panel close control.
  ///
  /// In en, this message translates to:
  /// **'Close notes'**
  String get readerCloseNotes;

  /// The reader toolbar bookmark control while the page is not bookmarked.
  ///
  /// In en, this message translates to:
  /// **'Bookmark this page'**
  String get readerBookmarkPage;

  /// The reader toolbar bookmark control while the page is bookmarked.
  ///
  /// In en, this message translates to:
  /// **'Remove bookmark'**
  String get readerRemoveBookmark;

  /// Iced reference key: opening-document.
  ///
  /// In en, this message translates to:
  /// **'Opening document…'**
  String get readerOpeningDocument;

  /// Iced reference key: no-book-open.
  ///
  /// In en, this message translates to:
  /// **'No book open'**
  String get readerNoBookOpen;

  /// The reader place while the page's number is still being counted: percent read only.
  ///
  /// In en, this message translates to:
  /// **'{percentage}%'**
  String readerPercentStatus(int percentage);

  /// The reader place under the page: percent read, then the page.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · page {page}'**
  String readerPageStatus(int percentage, int page);

  /// The reader place under the page: percent read, then the pages shown.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · pages {first}–{last}'**
  String readerPageRangeStatus(int percentage, int first, int last);

  /// The reader place under the page: percent read, then the chapter (EPUB without page numbers).
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · chapter {chapter}'**
  String readerChapterStatus(int percentage, int chapter);

  /// The reader place under the page: percent read, then the chapters shown.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · chapters {first}–{last}'**
  String readerChapterRangeStatus(int percentage, int first, int last);

  /// The reader place under the page: percent read, then the page and the page count.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · page {page} of {total}'**
  String readerPageOfStatus(int percentage, int page, int total);

  /// The reader place under the page: percent read, then the pages shown and the page count.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · pages {first}–{last} of {total}'**
  String readerPageRangeOfStatus(
    int percentage,
    int first,
    int last,
    int total,
  );

  /// The reader place under the page: percent read, then the chapter and the chapter count.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · chapter {chapter} of {total}'**
  String readerChapterOfStatus(int percentage, int chapter, int total);

  /// The reader place under the page: percent read, then the chapters shown and the chapter count.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% · chapters {first}–{last} of {total}'**
  String readerChapterRangeOfStatus(
    int percentage,
    int first,
    int last,
    int total,
  );

  /// NEW: no Iced string. The reader edge navigation; Iced paints ‹/› glyphs (app.rs reader_edge_button), these are their accessible labels.
  ///
  /// In en, this message translates to:
  /// **'Previous page'**
  String get readerPreviousPage;

  /// NEW: no Iced string, the same accessible labels as readerPreviousPage.
  ///
  /// In en, this message translates to:
  /// **'Next page'**
  String get readerNextPage;

  /// NEW: no Iced string. The reader open-failure retry action.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get readerRetryOpen;

  /// Iced reference key: missing-book.
  ///
  /// In en, this message translates to:
  /// **'This book could not be found at its previous location.'**
  String get readerMissingBook;

  /// Iced reference key: locate-file.
  ///
  /// In en, this message translates to:
  /// **'Locate File…'**
  String get readerLocateFile;

  /// Iced reference key: remove-from-library.
  ///
  /// In en, this message translates to:
  /// **'Remove from Library'**
  String get readerRemoveFromLibrary;

  /// Iced reference key: chapters-saved-places. The Contents panel subheading.
  ///
  /// In en, this message translates to:
  /// **'Chapters and saved places'**
  String get readerContentsSubheading;

  /// NEW: no Iced string. The Contents panel close control; Iced paints a x glyph (app.rs bookmarks_panel).
  ///
  /// In en, this message translates to:
  /// **'Close contents'**
  String get readerCloseContents;

  /// Iced reference key: chapters.
  ///
  /// In en, this message translates to:
  /// **'Chapters'**
  String get readerChaptersHeading;

  /// The page fallback for an untitled Contents entry of a PDF.
  ///
  /// In en, this message translates to:
  /// **'Page {page}'**
  String readerPageEntry(int page);

  /// Iced reference key: chapter-number. The chapter fallback for an untitled Contents entry.
  ///
  /// In en, this message translates to:
  /// **'Chapter {number}'**
  String readerChapterNumber(int number);

  /// Iced reference key: bookmark-count.
  ///
  /// In en, this message translates to:
  /// **'Bookmarks · {count}'**
  String readerBookmarksHeading(int count);

  /// Iced reference key: no-bookmarks.
  ///
  /// In en, this message translates to:
  /// **'No bookmarks yet'**
  String get readerNoBookmarks;

  /// Iced reference key: bookmark-empty-hint.
  ///
  /// In en, this message translates to:
  /// **'Save a page to keep it close at hand.'**
  String get readerBookmarkEmptyHint;

  /// Iced reference key: page-short. The saved-place title fallback.
  ///
  /// In en, this message translates to:
  /// **'Pg {page}'**
  String readerPageShort(int page);

  /// Iced reference key: page-abbreviated.
  ///
  /// In en, this message translates to:
  /// **'p.{page}'**
  String readerPageAbbreviated(int page);

  /// NEW: no Iced string. The saved-place delete control; Iced paints a x glyph (app.rs bookmarks_panel).
  ///
  /// In en, this message translates to:
  /// **'Delete {title}'**
  String readerDeleteBookmark(String title);

  /// Iced reference key: edit-note.
  ///
  /// In en, this message translates to:
  /// **'Edit note'**
  String get readerEditNote;

  /// Iced reference key: add-note.
  ///
  /// In en, this message translates to:
  /// **'Add note'**
  String get readerAddNote;

  /// A note on a page or place in the book, with no text range: the note dialog title and the Notes panel's new-note action.
  ///
  /// In en, this message translates to:
  /// **'Page note'**
  String get readerPageNoteTitle;

  /// A note about the whole book: the note dialog title and the Notes panel's new-note action.
  ///
  /// In en, this message translates to:
  /// **'Book note'**
  String get readerBookNoteTitle;

  /// The controller-injected note dialog title for a highlight (retained selection behavior).
  ///
  /// In en, this message translates to:
  /// **'Highlight note'**
  String get readerHighlightNoteTitle;

  /// The note dialog save action.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get readerNoteSave;

  /// The note dialog cancel action.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get readerNoteCancel;

  /// The BackPill after a jump: returns to the PDF page the jump left from.
  ///
  /// In en, this message translates to:
  /// **'Back to page {page}'**
  String readerBackToPage(int page);

  /// The BackPill after a jump: returns to the EPUB section the jump left from, by its contents title, or to the book a note or search hit was opened from, by its title.
  ///
  /// In en, this message translates to:
  /// **'Back to {place}'**
  String readerBackTo(String place);

  /// Closes the BackPill without going back.
  ///
  /// In en, this message translates to:
  /// **'Stay here'**
  String get readerBackDismiss;

  /// Notes panel: how many highlights, page notes and book notes are listed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 note} other{{count} notes}}'**
  String readerNotesCount(int count);

  /// The Notes panel: the group of scope options (This book / All books).
  ///
  /// In en, this message translates to:
  /// **'Show notes from'**
  String get readerNotesScope;

  /// Notes panel: the empty state.
  ///
  /// In en, this message translates to:
  /// **'No notes yet. Select text to highlight it, or add a note to this page.'**
  String get readerNotesEmpty;

  /// A note card's place on a PDF page.
  ///
  /// In en, this message translates to:
  /// **'page {page}'**
  String readerPageNumber(int page);

  /// A page note card's meta line on a PDF page.
  ///
  /// In en, this message translates to:
  /// **'Page note · page {page}'**
  String readerPageNoteAt(int page);

  /// Notes panel: opens a note card's actions.
  ///
  /// In en, this message translates to:
  /// **'Note actions'**
  String get readerNoteActions;

  /// Notes panel: deletes a page note or book note.
  ///
  /// In en, this message translates to:
  /// **'Delete note'**
  String get readerDeleteNote;

  /// Iced reference key: export-markdown. 4C's delivery is the clipboard plus a brief notice (contract 9.2 item 1).
  ///
  /// In en, this message translates to:
  /// **'Export as Markdown'**
  String get readerExportMarkdown;

  /// No description provided for @readerExportAnnotatedPdf.
  ///
  /// In en, this message translates to:
  /// **'Save annotated PDF copy'**
  String get readerExportAnnotatedPdf;

  /// No description provided for @readerShareAnnotatedPdf.
  ///
  /// In en, this message translates to:
  /// **'Share annotated PDF copy'**
  String get readerShareAnnotatedPdf;

  /// No description provided for @readerPreparingAnnotatedPdf.
  ///
  /// In en, this message translates to:
  /// **'Preparing PDF copy…'**
  String get readerPreparingAnnotatedPdf;

  /// No description provided for @readerAnnotatedPdfSaved.
  ///
  /// In en, this message translates to:
  /// **'Annotated PDF copy saved'**
  String get readerAnnotatedPdfSaved;

  /// No description provided for @readerAnnotatedPdfSkipped.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{PDF copy saved. One annotation could not be placed.} other{PDF copy saved. {count} annotations could not be placed.}}'**
  String readerAnnotatedPdfSkipped(int count);

  /// No description provided for @readerAnnotatedPdfShareSkipped.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{One annotation could not be placed in the PDF copy.} other{{count} annotations could not be placed in the PDF copy.}}'**
  String readerAnnotatedPdfShareSkipped(int count);

  /// No description provided for @readerAnnotatedPdfFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t export an annotated PDF copy. Protected PDFs can’t be exported.'**
  String get readerAnnotatedPdfFailed;

  /// NEW: no Iced string. The Contents panel's loading state (RD-07).
  ///
  /// In en, this message translates to:
  /// **'Loading contents…'**
  String get readerContentsLoading;

  /// NEW: no Iced string. The Contents panel's empty state (RD-07).
  ///
  /// In en, this message translates to:
  /// **'No chapters in this document'**
  String get readerContentsEmpty;

  /// NEW: no Iced string. The Contents panel's failure fallback (RD-07).
  ///
  /// In en, this message translates to:
  /// **'Contents unavailable'**
  String get readerContentsUnavailable;

  /// NEW: no Iced string. The Contents panel's retry action (RD-07).
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get readerRetry;

  /// Iced reference key: reading. The compact typography row label.
  ///
  /// In en, this message translates to:
  /// **'Reading'**
  String get readerReading;

  /// NEW: no Iced string. The EPUB A- control's accessible label (RD-09).
  ///
  /// In en, this message translates to:
  /// **'Decrease font size'**
  String get readerDecreaseFontSize;

  /// NEW: no Iced string. The EPUB A+ control's accessible label (RD-09).
  ///
  /// In en, this message translates to:
  /// **'Increase font size'**
  String get readerIncreaseFontSize;

  /// Iced reference format: the pinned reader_settings_panel renders `{}px` (app.rs:5914).
  ///
  /// In en, this message translates to:
  /// **'{size}px'**
  String readerFontSizeValue(int size);

  /// Iced reference key: default-epub-line-spacing. The line-spacing control's accessible label (contract 4.8).
  ///
  /// In en, this message translates to:
  /// **'Line spacing'**
  String get readerLineSpacingLabel;

  /// NEW: no Iced string. The line-spacing control's numeric label; the pinned settings pick list shows the raw value.
  ///
  /// In en, this message translates to:
  /// **'{spacing}×'**
  String readerLineSpacingValue(String spacing);

  /// NEW: no Iced string. The theme cycle control's accessible label; Iced shows only the theme name (RD-09).
  ///
  /// In en, this message translates to:
  /// **'Reading theme'**
  String get readerThemeCycle;

  /// The default page theme: warm paper.
  ///
  /// In en, this message translates to:
  /// **'Paper'**
  String get readerThemeLight;

  /// The dark page theme.
  ///
  /// In en, this message translates to:
  /// **'Night'**
  String get readerThemeDark;

  /// Iced reference key: sepia.
  ///
  /// In en, this message translates to:
  /// **'Sepia'**
  String get readerThemeSepia;

  /// The status line's progress track, read out as a slider; its value is the place.
  ///
  /// In en, this message translates to:
  /// **'Reading progress'**
  String get readerProgressTrack;

  /// Display settings: the page theme section heading.
  ///
  /// In en, this message translates to:
  /// **'Page theme'**
  String get readerPageTheme;

  /// Display settings: how a page turns, a curl (Flip), a horizontal slide or at once (None).
  ///
  /// In en, this message translates to:
  /// **'Page turn'**
  String get readerPageTurn;

  /// No description provided for @readerFlip.
  ///
  /// In en, this message translates to:
  /// **'Flip'**
  String get readerFlip;

  /// No description provided for @readerSlide.
  ///
  /// In en, this message translates to:
  /// **'Slide'**
  String get readerSlide;

  /// No description provided for @readerPageTurnNone.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get readerPageTurnNone;

  /// Display settings: the EPUB text size section heading.
  ///
  /// In en, this message translates to:
  /// **'Text size'**
  String get readerTextSize;

  /// Display settings: under the text size stepper.
  ///
  /// In en, this message translates to:
  /// **'Pages reflow; your place is kept.'**
  String get readerTextSizeHint;

  /// Display settings: the PDF zoom section heading.
  ///
  /// In en, this message translates to:
  /// **'Zoom'**
  String get readerZoom;

  /// NEW: no Iced string. The raster zoom-out control's accessible label (RD-09).
  ///
  /// In en, this message translates to:
  /// **'Zoom out'**
  String get readerZoomOut;

  /// NEW: no Iced string. The raster zoom-in control's accessible label (RD-09).
  ///
  /// In en, this message translates to:
  /// **'Zoom in'**
  String get readerZoomIn;

  /// Iced reference key: fit-width.
  ///
  /// In en, this message translates to:
  /// **'Fit width'**
  String get readerFitWidth;

  /// PDF reading mode showing original page pieces in column reading order.
  ///
  /// In en, this message translates to:
  /// **'Columns'**
  String get readerColumns;

  /// No description provided for @readerColumnsSizeMaximum.
  ///
  /// In en, this message translates to:
  /// **'100% · max'**
  String get readerColumnsSizeMaximum;

  /// Iced reference key: fit-page.
  ///
  /// In en, this message translates to:
  /// **'Fit page'**
  String get readerFitPage;

  /// NEW: no Iced string. The Display settings field that chooses one or two pages (RFD 12).
  ///
  /// In en, this message translates to:
  /// **'Pages'**
  String get readerPages;

  /// NEW: no Iced string. The hint under the Pages field: phones and narrow windows show one page.
  ///
  /// In en, this message translates to:
  /// **'Two pages show when the window has room.'**
  String get readerPagesHint;

  /// NEW: no Iced string. The one-page choice of the Pages field.
  ///
  /// In en, this message translates to:
  /// **'One'**
  String get readerOnePage;

  /// NEW: no Iced string. The two-page (spread) choice of the Pages field.
  ///
  /// In en, this message translates to:
  /// **'Two'**
  String get readerTwoPages;

  /// The comic Display field that chooses the reading direction; saved for that comic.
  ///
  /// In en, this message translates to:
  /// **'Direction'**
  String get readerDirection;

  /// The left-to-right choice of the comic Direction field, as Western comics read.
  ///
  /// In en, this message translates to:
  /// **'Left to right'**
  String get readerLeftToRight;

  /// The right-to-left choice of the comic Direction field, as manga read.
  ///
  /// In en, this message translates to:
  /// **'Right to left'**
  String get readerRightToLeft;

  /// The comic Display field that chooses turning pages or scrolling through them; saved for that comic.
  ///
  /// In en, this message translates to:
  /// **'Reading'**
  String get readerScrolling;

  /// The page-turning choice of the comic Reading field.
  ///
  /// In en, this message translates to:
  /// **'Turn pages'**
  String get readerTurnPages;

  /// The continuous-scrolling choice of the comic Reading field.
  ///
  /// In en, this message translates to:
  /// **'Scroll'**
  String get readerScroll;

  /// The hint under a comic's Direction, Reading and Pages fields: each comic keeps its own choices.
  ///
  /// In en, this message translates to:
  /// **'Saved for this comic.'**
  String get readerComicChoicesHint;

  /// Iced reference key: page. The more panel's page-input placeholder.
  ///
  /// In en, this message translates to:
  /// **'Page'**
  String get readerPageInputLabel;

  /// Iced reference key: of-pages.
  ///
  /// In en, this message translates to:
  /// **'of {total}'**
  String readerPageOf(int total);

  /// NEW: no Iced string; the contract requires an inline error instead of the pinned field reset (contract 4.9).
  ///
  /// In en, this message translates to:
  /// **'Enter a page between 1 and {total}.'**
  String readerPageInputInvalid(int total);

  /// Contents: the label of the page field at the bottom.
  ///
  /// In en, this message translates to:
  /// **'Go to page'**
  String get readerGoToPage;

  /// No description provided for @readerGoToChapter.
  ///
  /// In en, this message translates to:
  /// **'Go to chapter'**
  String get readerGoToChapter;

  /// No description provided for @readerChapterInputLabel.
  ///
  /// In en, this message translates to:
  /// **'Chapter'**
  String get readerChapterInputLabel;

  /// No description provided for @readerChapterInputInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a chapter between 1 and {total}.'**
  String readerChapterInputInvalid(int total);

  /// Iced reference key: search.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get readerSearchAction;

  /// Iced reference key: search-document-placeholder.
  ///
  /// In en, this message translates to:
  /// **'Search in document...'**
  String get readerSearchPlaceholder;

  /// Iced reference key: no-results.
  ///
  /// In en, this message translates to:
  /// **'No results'**
  String get readerNoResults;

  /// Iced reference format: the pinned search_bar renders `{current} / {total}` (app.rs:6247).
  ///
  /// In en, this message translates to:
  /// **'{current} / {total}'**
  String readerSearchCount(int current, int total);

  /// NEW: no Iced string. The search previous-result control's accessible label (RD-11).
  ///
  /// In en, this message translates to:
  /// **'Previous result'**
  String get readerPreviousResult;

  /// NEW: no Iced string. The search next-result control's accessible label (RD-11).
  ///
  /// In en, this message translates to:
  /// **'Next result'**
  String get readerNextResult;

  /// NEW: no Iced string. The search close control's accessible label (RD-11).
  ///
  /// In en, this message translates to:
  /// **'Close search'**
  String get readerCloseSearch;

  /// NEW: no Iced string (RFD 16 authority). The selection action surface's container label (RD-12).
  ///
  /// In en, this message translates to:
  /// **'Selection actions'**
  String get readerSelectionActions;

  /// NEW: no Iced string (RFD 16 authority). The selection copy action, enabled only for a copy-eligible surface (RD-12).
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get readerCopy;

  /// The selection capsule action that saves a yellow highlight and opens its note editor (design system, Highlight).
  ///
  /// In en, this message translates to:
  /// **'Note'**
  String get readerSelectionNote;

  /// The yellow swatch in the selection capsule: its accessible name and tooltip (design system, Highlight).
  ///
  /// In en, this message translates to:
  /// **'Yellow highlight'**
  String get readerHighlightYellow;

  /// The green swatch in the selection capsule: its accessible name and tooltip (design system, Highlight).
  ///
  /// In en, this message translates to:
  /// **'Green highlight'**
  String get readerHighlightGreen;

  /// The blue swatch in the selection capsule: its accessible name and tooltip (design system, Highlight).
  ///
  /// In en, this message translates to:
  /// **'Blue highlight'**
  String get readerHighlightBlue;

  /// The pink swatch in the selection capsule: its accessible name and tooltip (design system, Highlight).
  ///
  /// In en, this message translates to:
  /// **'Pink highlight'**
  String get readerHighlightPink;

  /// The purple swatch in the selection capsule: its accessible name and tooltip (design system, Highlight).
  ///
  /// In en, this message translates to:
  /// **'Purple highlight'**
  String get readerHighlightPurple;

  /// NEW: no Iced string (RFD 16 authority). The resolution suffix of a highlight recovered by quote context (RD-12).
  ///
  /// In en, this message translates to:
  /// **'recovered'**
  String get readerAnnotationRecovered;

  /// NEW: no Iced string (RFD 16 authority). The resolution suffix of a highlight with several candidate locations (RD-12).
  ///
  /// In en, this message translates to:
  /// **'ambiguous'**
  String get readerAnnotationAmbiguous;

  /// NEW: no Iced string (RFD 16 authority). The resolution suffix of an orphaned highlight (RD-12).
  ///
  /// In en, this message translates to:
  /// **'unavailable'**
  String get readerAnnotationUnavailable;

  /// NEW: no Iced string (RFD 16 authority). The recolor annotation action and its menu entry (RD-12, salvaged from #114).
  ///
  /// In en, this message translates to:
  /// **'Change color'**
  String get readerChangeColor;

  /// NEW: no Iced string (RFD 16 authority). The delete annotation action and its menu entry (RD-12, salvaged from #114).
  ///
  /// In en, this message translates to:
  /// **'Delete highlight'**
  String get readerDeleteHighlight;

  /// Package 4C notice copy: brief success after copying the Markdown bookmark export.
  ///
  /// In en, this message translates to:
  /// **'Bookmarks copied as Markdown'**
  String get noticeReaderExportSucceeded;

  /// Package 4C notice copy: persistent failure title after a failed Markdown bookmark export.
  ///
  /// In en, this message translates to:
  /// **'Bookmarks could not be exported'**
  String get noticeReaderExportFailed;

  /// The Bookshelf shell: accessible name of the sidebar, rail and bottom bar that hold the places.
  ///
  /// In en, this message translates to:
  /// **'Places'**
  String get shellPlacesLabel;

  /// The Bookshelf shell: the Library place in the sidebar, rail and bottom bar.
  ///
  /// In en, this message translates to:
  /// **'Library'**
  String get shellPlaceLibrary;

  /// The Bookshelf shell: the Notes place (notes and highlights across all books).
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get shellPlaceNotes;

  /// The Bookshelf shell: the Bookmarks place (bookmarks across all books).
  ///
  /// In en, this message translates to:
  /// **'Bookmarks'**
  String get shellPlaceBookmarks;

  /// The Bookshelf shell: the Search place and the sidebar's field-shaped search button.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get shellPlaceSearch;

  /// The Bookshelf shell: heading of the open books in the sidebar and on the phone's library.
  ///
  /// In en, this message translates to:
  /// **'Reading now'**
  String get shellReadingNow;

  /// The Bookshelf shell: accessible name and tooltip of an open book's close button.
  ///
  /// In en, this message translates to:
  /// **'Close {title}'**
  String shellCloseBook(String title);

  /// The Bookshelf shell: the Notes place before any note or highlight exists.
  ///
  /// In en, this message translates to:
  /// **'No notes yet'**
  String get shellNotesEmptyHeading;

  /// The Bookshelf shell: the Notes place's empty state, saying what to do.
  ///
  /// In en, this message translates to:
  /// **'Select text in a book to highlight it, or add a note to a page. Every note and highlight appears here.'**
  String get shellNotesEmptyBody;

  /// The Bookshelf shell: the Notes place while the library's notes are listed.
  ///
  /// In en, this message translates to:
  /// **'Loading notes…'**
  String get shellNotesLoading;

  /// The Bookshelf shell: lists the next books' notes in the Notes place.
  ///
  /// In en, this message translates to:
  /// **'More notes'**
  String get shellNotesMore;

  /// The search palette's field: its placeholder and accessible name.
  ///
  /// In en, this message translates to:
  /// **'Search books and notes'**
  String get shellSearchField;

  /// The search palette: the group of scope options.
  ///
  /// In en, this message translates to:
  /// **'Search in'**
  String get shellSearchScope;

  /// The search palette: search only the book being read.
  ///
  /// In en, this message translates to:
  /// **'This book'**
  String get shellSearchThisBook;

  /// The search palette: search every library book.
  ///
  /// In en, this message translates to:
  /// **'All books'**
  String get shellSearchAllBooks;

  /// The search palette: the group of filter options.
  ///
  /// In en, this message translates to:
  /// **'Find'**
  String get shellSearchFilter;

  /// The search palette: find book text and notes.
  ///
  /// In en, this message translates to:
  /// **'Everything'**
  String get shellSearchEverything;

  /// The search palette: find book text only.
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get shellSearchText;

  /// The search palette: find notes and highlights only.
  ///
  /// In en, this message translates to:
  /// **'Notes'**
  String get shellSearchNotes;

  /// The search palette before a query is typed.
  ///
  /// In en, this message translates to:
  /// **'Type to search the text and notes of your books.'**
  String get shellSearchHint;

  /// The search palette while books are still being searched.
  ///
  /// In en, this message translates to:
  /// **'Searching…'**
  String get shellSearchSearching;

  /// The search palette's close button.
  ///
  /// In en, this message translates to:
  /// **'Close search'**
  String get shellSearchClose;

  /// A search result group: the book was too long to search whole.
  ///
  /// In en, this message translates to:
  /// **'Only the beginning of this long book was searched.'**
  String get shellSearchPartial;

  /// The search palette when nothing matched.
  ///
  /// In en, this message translates to:
  /// **'No matches for “{query}”'**
  String shellSearchNoMatches(String query);

  /// The search palette's notes group heading with how many notes matched.
  ///
  /// In en, this message translates to:
  /// **'Notes · {count}'**
  String shellSearchNotesGroup(int count);

  /// A search result group: how many matches a book has.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 match} other{{count} matches}}'**
  String shellSearchMatches(int count);

  /// A search result group: a book with more matches than are shown.
  ///
  /// In en, this message translates to:
  /// **'{count}+ matches'**
  String shellSearchMoreMatches(int count);

  /// A search result group whose book could not be read.
  ///
  /// In en, this message translates to:
  /// **'This book could not be searched. Try opening it again.'**
  String get shellSearchBookFailed;

  /// The Bookshelf shell: the Bookmarks place before any bookmark exists.
  ///
  /// In en, this message translates to:
  /// **'No bookmarks yet'**
  String get shellBookmarksEmptyHeading;

  /// The Bookshelf shell: the Bookmarks place's empty state, saying what to do.
  ///
  /// In en, this message translates to:
  /// **'Bookmark a page from the reader’s toolbar and it appears here.'**
  String get shellBookmarksEmptyBody;

  /// The library title row: how many books the library holds.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 book} other{{count} books}}'**
  String libraryBookCount(int count);

  /// The library title row, after the book count and a middle dot: how many books are open (Reading now). Hidden at zero.
  ///
  /// In en, this message translates to:
  /// **'{count} open'**
  String libraryOpenCount(int count);

  /// The accessible name of the library's sort control.
  ///
  /// In en, this message translates to:
  /// **'Sort'**
  String get librarySortLabel;

  /// The library's sort control: most recently read first.
  ///
  /// In en, this message translates to:
  /// **'Recent'**
  String get librarySortRecent;

  /// The library's sort control: by title.
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get librarySortTitle;

  /// The library's sort control: by author.
  ///
  /// In en, this message translates to:
  /// **'Author'**
  String get librarySortAuthor;

  /// The accessible name of the library's Grid / List control.
  ///
  /// In en, this message translates to:
  /// **'Layout'**
  String get libraryLayout;

  /// The library's layout control: the books as a shelf of covers. Its tooltip and accessible name; the option shows only an icon.
  ///
  /// In en, this message translates to:
  /// **'Grid'**
  String get libraryLayoutGrid;

  /// The library's layout control: the books as rows. Its tooltip and accessible name; the option shows only an icon.
  ///
  /// In en, this message translates to:
  /// **'List'**
  String get libraryLayoutList;

  /// All books' heading when it holds books but each is in a series a hidden 18+ book keeps off the shelf (RFD 24).
  ///
  /// In en, this message translates to:
  /// **'No books to show'**
  String get libraryFoldedHeading;

  /// All books' body under libraryFoldedHeading; names the Group series toggle in the head above it.
  ///
  /// In en, this message translates to:
  /// **'Each book here is in a series with a hidden 18+ book. Turn off Group series to see them.'**
  String get libraryFoldedBody;

  /// The All books toggle that folds each series into one card (RFD 24). Its tooltip and accessible name; the toggle shows only an icon.
  ///
  /// In en, this message translates to:
  /// **'Group series'**
  String get libraryGroupSeries;

  /// The library list's column label over each book's title and author.
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get libraryListTitle;

  /// The library list's column label over each book's format (EPUB, PDF).
  ///
  /// In en, this message translates to:
  /// **'Format'**
  String get libraryListFormat;

  /// The library list's column label over how far each book is read.
  ///
  /// In en, this message translates to:
  /// **'Progress'**
  String get libraryListProgress;

  /// The library list's column label over the date each book was last read.
  ///
  /// In en, this message translates to:
  /// **'Last read'**
  String get libraryListLastRead;

  /// The library list's column label over the date each book was added to the library.
  ///
  /// In en, this message translates to:
  /// **'Added'**
  String get libraryListAdded;

  /// Semantics label for a wide library list row's Last read date, which the column label shows only visually.
  ///
  /// In en, this message translates to:
  /// **'Last read {date}'**
  String libraryListLastReadSemantics(String date);

  /// Semantics label for a wide library list row's Added date, which the column label shows only visually.
  ///
  /// In en, this message translates to:
  /// **'Added {date}'**
  String libraryListAddedSemantics(String date);

  /// The shelf card's meta line: the book is open (in Reading now).
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get cardOpenTag;

  /// The library's New chip, first in the format filter row: shows only books that arrived and have not been opened or marked seen (RFD 29).
  ///
  /// In en, this message translates to:
  /// **'New'**
  String get filterNew;

  /// The badge leading a shelf card's meta line: the book arrived in a connected source and has not been opened or marked seen (RFD 29).
  ///
  /// In en, this message translates to:
  /// **'New'**
  String get cardNewBadge;

  /// The badge on a series card: how many of the books it folds are New (RFD 29).
  ///
  /// In en, this message translates to:
  /// **'{count} new'**
  String cardNewCount(int count);

  /// The line above the New shelf (RFD 29): how many cards in the library are New.
  ///
  /// In en, this message translates to:
  /// **'{count} new'**
  String newLineCount(int count);

  /// The line above the New shelf (RFD 29) while a format or text filter also narrows it: the cards that match, then the library's New count.
  ///
  /// In en, this message translates to:
  /// **'{matching} matching · {count} new in the library'**
  String newLineMatching(int matching, int count);

  /// The line above the New shelf (RFD 29): the connection New books came from and when they arrived, such as 'From Dropbox today, at 14:10 and 16:25'.
  ///
  /// In en, this message translates to:
  /// **'From {source} {when}'**
  String newLineFrom(String source, String when);

  /// The line above the New shelf (RFD 29): a connection New books came from, when its source gave no added time for them.
  ///
  /// In en, this message translates to:
  /// **'From {source}'**
  String newLineFromSource(String source);

  /// When New books arrived, on one day at a few times, such as 'today, at 14:10 and 16:25'.
  ///
  /// In en, this message translates to:
  /// **'{day}, at {times}'**
  String newLineDayAt(String day, String times);

  /// When New books arrived, on one day at many times, such as 'today, between 9:02 and 16:25'.
  ///
  /// In en, this message translates to:
  /// **'{day}, between {start} and {end}'**
  String newLineDayBetween(String day, String start, String end);

  /// When New books arrived, over several days, such as 'between Dec 18 and today'.
  ///
  /// In en, this message translates to:
  /// **'between {start} and {end}'**
  String newLineDaysBetween(String start, String end);

  /// The day New books arrived: today.
  ///
  /// In en, this message translates to:
  /// **'today'**
  String get newLineToday;

  /// The day New books arrived: yesterday.
  ///
  /// In en, this message translates to:
  /// **'yesterday'**
  String get newLineYesterday;

  /// The one day New books arrived, when it is neither today nor yesterday, such as 'on Dec 18'.
  ///
  /// In en, this message translates to:
  /// **'on {date}'**
  String newLineOnDate(String date);

  /// The last of the times New books arrived on one day, after the others, such as '9:02, 14:10 and 16:25'.
  ///
  /// In en, this message translates to:
  /// **'{times} and {last}'**
  String newLineTimes(String times, String last);

  /// Between two times New books arrived, except before the last.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get newLineTimesSeparator;

  /// The action ending the line above the New shelf (RFD 29): clears every New mark on this device.
  ///
  /// In en, this message translates to:
  /// **'Mark all as seen'**
  String get markAllSeen;

  /// The phone reader's open-book count button (its tooltip and accessible name) and the tab switcher's title.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 open book} other{{count} open books}}'**
  String shellOpenBooks(int count);

  /// No description provided for @importChooseFiles.
  ///
  /// In en, this message translates to:
  /// **'Choose files'**
  String get importChooseFiles;

  /// No description provided for @importChooseFilesHint.
  ///
  /// In en, this message translates to:
  /// **'Select one or more PDF or EPUB files'**
  String get importChooseFilesHint;

  /// No description provided for @importChooseFolder.
  ///
  /// In en, this message translates to:
  /// **'Connect a folder'**
  String get importChooseFolder;

  /// No description provided for @importChooseFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Books stay in the folder, and new ones appear on the shelf. Works with Dropbox, iCloud Drive and other synced folders.'**
  String get importChooseFolderHint;

  /// No description provided for @importCopyFolder.
  ///
  /// In en, this message translates to:
  /// **'Copy into Shōsai instead'**
  String get importCopyFolder;

  /// No description provided for @importCopyFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Keeps a private snapshot of the folder’s books'**
  String get importCopyFolderHint;

  /// No description provided for @importStorageHint.
  ///
  /// In en, this message translates to:
  /// **'Books stay in your storage, and new ones appear on the shelf'**
  String get importStorageHint;

  /// No description provided for @importReviewBooks.
  ///
  /// In en, this message translates to:
  /// **'Review books'**
  String get importReviewBooks;

  /// No description provided for @importReviewFolder.
  ///
  /// In en, this message translates to:
  /// **'Review folder import'**
  String get importReviewFolder;

  /// No description provided for @importBooksType.
  ///
  /// In en, this message translates to:
  /// **'Books'**
  String get importBooksType;

  /// No description provided for @importAction.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get importAction;

  /// No description provided for @importManagedCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy into managed storage'**
  String get importManagedCopy;

  /// No description provided for @importHandedCopy.
  ///
  /// In en, this message translates to:
  /// **'Save a copy'**
  String get importHandedCopy;

  /// No description provided for @importPickedCopyHint.
  ///
  /// In en, this message translates to:
  /// **'Shōsai keeps its own copy of each picked book.'**
  String get importPickedCopyHint;

  /// No description provided for @importHandedCopyHint.
  ///
  /// In en, this message translates to:
  /// **'Shōsai saves a copy of each picked book where new books are saved.'**
  String get importHandedCopyHint;

  /// No description provided for @importPrivateCopyHint.
  ///
  /// In en, this message translates to:
  /// **'Shōsai keeps a private copy available to the reader.'**
  String get importPrivateCopyHint;

  /// No description provided for @importLinkedCopyHint.
  ///
  /// In en, this message translates to:
  /// **'Keep books in their selected locations.'**
  String get importLinkedCopyHint;

  /// No description provided for @importStatusImported.
  ///
  /// In en, this message translates to:
  /// **'Imported {count, plural, =1{1 book} other{{count} books}}.'**
  String importStatusImported(int count);

  /// No description provided for @importStatusFailed.
  ///
  /// In en, this message translates to:
  /// **'{count} failed.'**
  String importStatusFailed(int count);

  /// No description provided for @importDetailsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Some imported book details could not be loaded.'**
  String get importDetailsUnavailable;

  /// No description provided for @importUnsupported.
  ///
  /// In en, this message translates to:
  /// **'This file type is not supported.'**
  String get importUnsupported;

  /// No description provided for @importNotFound.
  ///
  /// In en, this message translates to:
  /// **'The selected file could not be found.'**
  String get importNotFound;

  /// No description provided for @importTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The selected book exceeds the supported size limits.'**
  String get importTooLarge;

  /// No description provided for @importFailed.
  ///
  /// In en, this message translates to:
  /// **'The selected book could not be imported.'**
  String get importFailed;

  /// No description provided for @importOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'The operation could not be completed.'**
  String get importOperationFailed;

  /// No description provided for @importProviderUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The document provider is unavailable.'**
  String get importProviderUnavailable;

  /// No description provided for @importProviderBusy.
  ///
  /// In en, this message translates to:
  /// **'The document provider is busy. Try again.'**
  String get importProviderBusy;

  /// No description provided for @importPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Permission to read the selected document was denied.'**
  String get importPermissionDenied;

  /// No description provided for @importSelectionTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The selection or document exceeds the import limit.'**
  String get importSelectionTooLarge;

  /// No description provided for @importReadFailed.
  ///
  /// In en, this message translates to:
  /// **'The selected document could not be read.'**
  String get importReadFailed;

  /// No description provided for @importCancelled.
  ///
  /// In en, this message translates to:
  /// **'Import cancelled.'**
  String get importCancelled;

  /// No description provided for @importInvalidRequest.
  ///
  /// In en, this message translates to:
  /// **'The document provider request is no longer valid.'**
  String get importInvalidRequest;

  /// No description provided for @libraryBookUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Unavailable'**
  String get libraryBookUnavailable;

  /// No description provided for @libraryLocations.
  ///
  /// In en, this message translates to:
  /// **'Connections'**
  String get libraryLocations;

  /// No description provided for @locationSourceFolder.
  ///
  /// In en, this message translates to:
  /// **'Source folder'**
  String get locationSourceFolder;

  /// No description provided for @locationConfirmSource.
  ///
  /// In en, this message translates to:
  /// **'Choose where to look for books, then select Use this folder to save the connection.'**
  String get locationConfirmSource;

  /// No description provided for @locationMyDrive.
  ///
  /// In en, this message translates to:
  /// **'My Drive'**
  String get locationMyDrive;

  /// No description provided for @locationDropboxAppFolder.
  ///
  /// In en, this message translates to:
  /// **'Dropbox app folder'**
  String get locationDropboxAppFolder;

  /// No description provided for @locationSourceDescription.
  ///
  /// In en, this message translates to:
  /// **'EPUB and PDF files in this folder and its subfolders appear in your library automatically. Files are fetched only when opened or kept on this device.'**
  String get locationSourceDescription;

  /// No description provided for @locationChooseFolder.
  ///
  /// In en, this message translates to:
  /// **'Change source folder'**
  String get locationChooseFolder;

  /// No description provided for @locationUseFolder.
  ///
  /// In en, this message translates to:
  /// **'Use this folder'**
  String get locationUseFolder;

  /// No description provided for @locationAddGoogleDrive.
  ///
  /// In en, this message translates to:
  /// **'Connect Google Drive'**
  String get locationAddGoogleDrive;

  /// No description provided for @locationReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get locationReconnect;

  /// No description provided for @locationReconnectDescription.
  ///
  /// In en, this message translates to:
  /// **'Sign in again with the same account. Your source folder, books, notes and bookmarks stay in place.'**
  String get locationReconnectDescription;

  /// No description provided for @locationCheckBooks.
  ///
  /// In en, this message translates to:
  /// **'Check book access'**
  String get locationCheckBooks;

  /// No description provided for @locationCheckBooksDescription.
  ///
  /// In en, this message translates to:
  /// **'Reads unavailable book links online, including full book contents. Saved copies, notes and bookmarks stay in place.'**
  String get locationCheckBooksDescription;

  /// No description provided for @locationCheckBooksEmpty.
  ///
  /// In en, this message translates to:
  /// **'No unavailable book links to check.'**
  String get locationCheckBooksEmpty;

  /// No description provided for @locationCheckBooksResult.
  ///
  /// In en, this message translates to:
  /// **'Verified: {verified} · Still unavailable: {unavailable}'**
  String locationCheckBooksResult(int verified, int unavailable);

  /// No description provided for @locationGoogleDriveRegistrationRequired.
  ///
  /// In en, this message translates to:
  /// **'Google Drive is not configured in this build. The app distributor must configure Google OAuth first.'**
  String get locationGoogleDriveRegistrationRequired;

  /// No description provided for @locationGoogleDriveTokenRejected.
  ///
  /// In en, this message translates to:
  /// **'Google rejected the token exchange ({error}). The connection was not saved. Check the OAuth registration and try again.'**
  String locationGoogleDriveTokenRejected(String error);

  /// No description provided for @locationGoogleDrivePermissionsIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Google did not return persistent Drive authorization. The connection was not saved. Try again and allow Drive access.'**
  String get locationGoogleDrivePermissionsIncomplete;

  /// No description provided for @locationGoogleDriveCredentialStorageFailed.
  ///
  /// In en, this message translates to:
  /// **'Google authorization completed, but the device credential store could not save it. Unlock your keyring and try again. The connection was not saved.'**
  String get locationGoogleDriveCredentialStorageFailed;

  /// No description provided for @dropboxConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect Dropbox'**
  String get dropboxConnect;

  /// No description provided for @dropboxCodeDescription.
  ///
  /// In en, this message translates to:
  /// **'Approve access in your browser, then paste the Dropbox authorization code here. Add your books to this app’s folder under Apps in Dropbox. Next, confirm that folder or choose a subfolder before the connection is saved. Books are fetched only when opened or kept on this device.'**
  String get dropboxCodeDescription;

  /// No description provided for @dropboxAuthorizationCode.
  ///
  /// In en, this message translates to:
  /// **'Authorization code'**
  String get dropboxAuthorizationCode;

  /// No description provided for @dropboxRegistrationRequired.
  ///
  /// In en, this message translates to:
  /// **'Dropbox is not configured in this build. A registered Dropbox app key is required. Device folders remain available.'**
  String get dropboxRegistrationRequired;

  /// No description provided for @locationClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get locationClose;

  /// No description provided for @locationCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get locationCancel;

  /// No description provided for @locationLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading folder'**
  String get locationLoading;

  /// No description provided for @locationOffline.
  ///
  /// In en, this message translates to:
  /// **'This location is offline. Try again when it is connected.'**
  String get locationOffline;

  /// No description provided for @locationRevoked.
  ///
  /// In en, this message translates to:
  /// **'Access to this folder was revoked. Connect it again. Your notes are still here.'**
  String get locationRevoked;

  /// No description provided for @locationMissing.
  ///
  /// In en, this message translates to:
  /// **'The folder or book is missing. Your notes are still here.'**
  String get locationMissing;

  /// No description provided for @locationFailed.
  ///
  /// In en, this message translates to:
  /// **'The folder could not be accessed. Check its permission and connection, then try again.'**
  String get locationFailed;

  /// No description provided for @locationScanWarning.
  ///
  /// In en, this message translates to:
  /// **'Could not refresh “{source}”. Check its connection and permissions, or choose a smaller source folder in Settings, then retry. Other books are still available.'**
  String locationScanWarning(String source);

  /// No description provided for @locationReconnectWarning.
  ///
  /// In en, this message translates to:
  /// **'Reconnect “{source}” to restore access. Your books, notes and bookmarks are still here.'**
  String locationReconnectWarning(String source);

  /// No description provided for @locationBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get locationBack;

  /// No description provided for @locationNoFolders.
  ///
  /// In en, this message translates to:
  /// **'Connect a device folder or a folder offered by your system’s file provider.'**
  String get locationNoFolders;

  /// No description provided for @locationNextPage.
  ///
  /// In en, this message translates to:
  /// **'Next page'**
  String get locationNextPage;

  /// No description provided for @locationNoFoldersMobile.
  ///
  /// In en, this message translates to:
  /// **'Connect Dropbox or Google Drive to read the books stored there.'**
  String get locationNoFoldersMobile;

  /// No description provided for @locationFolderNotRead.
  ///
  /// In en, this message translates to:
  /// **'Folders aren’t read on phones and tablets'**
  String get locationFolderNotRead;

  /// The tab switcher's action that returns to the current book.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get shellSwitcherDone;

  /// No description provided for @readerReference.
  ///
  /// In en, this message translates to:
  /// **'Reference'**
  String get readerReference;

  /// No description provided for @readerReferenceClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get readerReferenceClose;

  /// No description provided for @readerReferenceGoTo.
  ///
  /// In en, this message translates to:
  /// **'Go to'**
  String get readerReferenceGoTo;

  /// No description provided for @readerReferencePage.
  ///
  /// In en, this message translates to:
  /// **'Page {page}'**
  String readerReferencePage(int page);

  /// No description provided for @readerReferenceNoPreview.
  ///
  /// In en, this message translates to:
  /// **'No text preview available. Go to the page to view this reference.'**
  String get readerReferenceNoPreview;

  /// No description provided for @cardKeepOnDevice.
  ///
  /// In en, this message translates to:
  /// **'Keep on this device'**
  String get cardKeepOnDevice;

  /// No description provided for @cardStopKeeping.
  ///
  /// In en, this message translates to:
  /// **'Stop keeping on this device'**
  String get cardStopKeeping;

  /// No description provided for @readerProgressLabel.
  ///
  /// In en, this message translates to:
  /// **'Progress'**
  String get readerProgressLabel;

  /// No description provided for @readerProgressPage.
  ///
  /// In en, this message translates to:
  /// **'Page'**
  String get readerProgressPage;

  /// No description provided for @readerProgressPercent.
  ///
  /// In en, this message translates to:
  /// **'Percent'**
  String get readerProgressPercent;

  /// No description provided for @readerProgressOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get readerProgressOff;

  /// No description provided for @readerQuietPageOf.
  ///
  /// In en, this message translates to:
  /// **'page {page} of {total}'**
  String readerQuietPageOf(int page, int total);

  /// No description provided for @readerQuietPagesOf.
  ///
  /// In en, this message translates to:
  /// **'pages {first}–{last} of {total}'**
  String readerQuietPagesOf(int first, int last, int total);

  /// No description provided for @readerControls.
  ///
  /// In en, this message translates to:
  /// **'Controls'**
  String get readerControls;

  /// No description provided for @readerZonesTitle.
  ///
  /// In en, this message translates to:
  /// **'How to turn pages'**
  String get readerZonesTitle;

  /// No description provided for @readerZonesInstruction.
  ///
  /// In en, this message translates to:
  /// **'Tap the sides to turn, the middle for controls.\nYou can also swipe. Tap anywhere to begin.'**
  String get readerZonesInstruction;

  /// No description provided for @readerZonesLeftward.
  ///
  /// In en, this message translates to:
  /// **'This book turns leftward.\nTap the sides to turn, the middle for controls. You can also swipe. Tap anywhere to begin.'**
  String get readerZonesLeftward;

  /// No description provided for @settingsContinuousReading.
  ///
  /// In en, this message translates to:
  /// **'Continuous reading'**
  String get settingsContinuousReading;

  /// No description provided for @settingsContinuousReadingHint.
  ///
  /// In en, this message translates to:
  /// **'Scroll horizontal books and PDF Columns. Vertical books turn pages.'**
  String get settingsContinuousReadingHint;

  /// No description provided for @settingsComicDirectionHint.
  ///
  /// In en, this message translates to:
  /// **'For comics not marked as manga. Manga always open right to left, and a direction chosen in a comic is kept for it.'**
  String get settingsComicDirectionHint;

  /// No description provided for @settingsPdfZoom.
  ///
  /// In en, this message translates to:
  /// **'PDF zoom'**
  String get settingsPdfZoom;

  /// PDF fit with no explicit choice: phones detect columns, while larger screens keep page fit.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get settingsPdfAutomatic;

  /// No description provided for @settingsCustomZoom.
  ///
  /// In en, this message translates to:
  /// **'{percentage}% (custom)'**
  String settingsCustomZoom(int percentage);

  /// No description provided for @libraryDeleteManagedTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete managed copy?'**
  String get libraryDeleteManagedTitle;

  /// No description provided for @libraryDeleteManagedBody.
  ///
  /// In en, this message translates to:
  /// **'“{title}” will be removed from the library and its managed file will be deleted.'**
  String libraryDeleteManagedBody(String title);

  /// No description provided for @libraryDeleteManagedAction.
  ///
  /// In en, this message translates to:
  /// **'Remove and delete'**
  String get libraryDeleteManagedAction;

  /// No description provided for @readerAssociateTitle.
  ///
  /// In en, this message translates to:
  /// **'Associate highlights?'**
  String get readerAssociateTitle;

  /// No description provided for @readerAssociateAction.
  ///
  /// In en, this message translates to:
  /// **'Associate'**
  String get readerAssociateAction;

  /// No description provided for @readerAssociateBody.
  ///
  /// In en, this message translates to:
  /// **'Choose the earlier document version this file replaces. Its notes and highlights will be shared with this version. Highlights whose location cannot be recovered will remain marked as ambiguous or unavailable.'**
  String get readerAssociateBody;

  /// No description provided for @readerSavedHighlights.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 saved highlight} other{{count} saved highlights}}'**
  String readerSavedHighlights(int count);

  /// No description provided for @readerAssociatePrevious.
  ///
  /// In en, this message translates to:
  /// **'Previous'**
  String get readerAssociatePrevious;

  /// No description provided for @readerAssociateNext.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get readerAssociateNext;

  /// No description provided for @readerAssociateHighlights.
  ///
  /// In en, this message translates to:
  /// **'Associate highlights from an earlier version…'**
  String get readerAssociateHighlights;

  /// No description provided for @readerRetryHighlights.
  ///
  /// In en, this message translates to:
  /// **'Retry loading highlights'**
  String get readerRetryHighlights;

  /// No description provided for @readerRetryNotes.
  ///
  /// In en, this message translates to:
  /// **'Retry loading notes'**
  String get readerRetryNotes;

  /// No description provided for @readerUntitledDocument.
  ///
  /// In en, this message translates to:
  /// **'Untitled document'**
  String get readerUntitledDocument;

  /// No description provided for @readerContentUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Document content unavailable'**
  String get readerContentUnavailable;

  /// No description provided for @readerDocumentText.
  ///
  /// In en, this message translates to:
  /// **'Document text: {text}'**
  String readerDocumentText(String text);

  /// No description provided for @readerSelectTextHint.
  ///
  /// In en, this message translates to:
  /// **'Selects this text and shows selection actions.'**
  String get readerSelectTextHint;

  /// No description provided for @readerDocumentPath.
  ///
  /// In en, this message translates to:
  /// **'Document path'**
  String get readerDocumentPath;

  /// No description provided for @readerDocumentPathHint.
  ///
  /// In en, this message translates to:
  /// **'/path/to/book.pdf'**
  String get readerDocumentPathHint;

  /// No description provided for @readerOpenDocument.
  ///
  /// In en, this message translates to:
  /// **'Open document'**
  String get readerOpenDocument;

  /// No description provided for @readerEnterDocumentPath.
  ///
  /// In en, this message translates to:
  /// **'Enter a local document path to open it.'**
  String get readerEnterDocumentPath;

  /// No description provided for @readerSelectionIdle.
  ///
  /// In en, this message translates to:
  /// **'No text selected'**
  String get readerSelectionIdle;

  /// No description provided for @readerSelectionSelecting.
  ///
  /// In en, this message translates to:
  /// **'Selecting text'**
  String get readerSelectionSelecting;

  /// No description provided for @readerSelectionSelectingText.
  ///
  /// In en, this message translates to:
  /// **'Selecting text: {text}'**
  String readerSelectionSelectingText(String text);

  /// No description provided for @readerSelectionReady.
  ///
  /// In en, this message translates to:
  /// **'Text selection ready'**
  String get readerSelectionReady;

  /// No description provided for @readerSelectionSelectedText.
  ///
  /// In en, this message translates to:
  /// **'Selected text: {text}'**
  String readerSelectionSelectedText(String text);

  /// No description provided for @readerSelectionSaving.
  ///
  /// In en, this message translates to:
  /// **'Saving selected text'**
  String get readerSelectionSaving;

  /// No description provided for @readerNotePlaceMissing.
  ///
  /// In en, this message translates to:
  /// **'This note\'s place isn\'t in this edition of the book.'**
  String get readerNotePlaceMissing;

  /// No description provided for @readerNotePlaceFailed.
  ///
  /// In en, this message translates to:
  /// **'This note\'s place could not be found: {error}'**
  String readerNotePlaceFailed(String error);

  /// No description provided for @readerBookmarksNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Bookmark changes were not saved: {error}'**
  String readerBookmarksNotSaved(String error);

  /// No description provided for @readerNotesNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Note changes were not saved: {error}'**
  String readerNotesNotSaved(String error);

  /// No description provided for @readerNotesUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Notes are unavailable: {error}'**
  String readerNotesUnavailable(String error);

  /// No description provided for @readerPositionNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Reading position was not saved: {error}'**
  String readerPositionNotSaved(String error);

  /// No description provided for @readerPositionNotRestored.
  ///
  /// In en, this message translates to:
  /// **'Reading position could not be restored: {error}'**
  String readerPositionNotRestored(String error);

  /// No description provided for @readerBookmarksUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Bookmarks are unavailable: {error}'**
  String readerBookmarksUnavailable(String error);

  /// No description provided for @readerLayoutFailed.
  ///
  /// In en, this message translates to:
  /// **'Layout failed: {error}'**
  String readerLayoutFailed(String error);

  /// No description provided for @readerHighlightsNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Highlight changes were not saved: {error}'**
  String readerHighlightsNotSaved(String error);

  /// No description provided for @readerEarlierHighlightNotSaved.
  ///
  /// In en, this message translates to:
  /// **'An earlier highlight could not be saved: {error}'**
  String readerEarlierHighlightNotSaved(String error);

  /// No description provided for @readerAssociationNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Highlight association was not saved: {error}'**
  String readerAssociationNotSaved(String error);

  /// No description provided for @readerAssociationLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Association saved, but highlights could not be loaded: {error}'**
  String readerAssociationLoadFailed(String error);

  /// No description provided for @readerSelectionUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Selection unavailable: {error}'**
  String readerSelectionUnavailable(String error);

  /// No description provided for @readerSelectionActionFailed.
  ///
  /// In en, this message translates to:
  /// **'Selection action failed: {error}'**
  String readerSelectionActionFailed(String error);

  /// No description provided for @readerHighlightActionFailed.
  ///
  /// In en, this message translates to:
  /// **'Highlight action failed: {error}'**
  String readerHighlightActionFailed(String error);

  /// No description provided for @readerHighlightsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Highlights unavailable: {error}'**
  String readerHighlightsUnavailable(String error);

  /// No description provided for @readerNoteSelectionChanged.
  ///
  /// In en, this message translates to:
  /// **'The note was not saved because the selection or reader layout changed. Try again.'**
  String get readerNoteSelectionChanged;

  /// No description provided for @readerNoteLayoutChanged.
  ///
  /// In en, this message translates to:
  /// **'The note was not saved because the reader layout changed. Try again.'**
  String get readerNoteLayoutChanged;

  /// No description provided for @readerFinishHighlightChange.
  ///
  /// In en, this message translates to:
  /// **'Finish the current highlight change, then save the note again.'**
  String get readerFinishHighlightChange;

  /// No description provided for @readerNoteInterrupted.
  ///
  /// In en, this message translates to:
  /// **'The note was not saved because the app was suspended. Try again.'**
  String get readerNoteInterrupted;

  /// No description provided for @readerBookmarksStillSaving.
  ///
  /// In en, this message translates to:
  /// **'Bookmark changes are still saving. Try opening again shortly.'**
  String get readerBookmarksStillSaving;

  /// No description provided for @readerNotesStillSaving.
  ///
  /// In en, this message translates to:
  /// **'Note changes are still saving. Try opening again shortly.'**
  String get readerNotesStillSaving;

  /// No description provided for @readerNoHighlightsToAssociate.
  ///
  /// In en, this message translates to:
  /// **'No saved highlights are available to associate.'**
  String get readerNoHighlightsToAssociate;

  /// No description provided for @readerChapterTextLimit.
  ///
  /// In en, this message translates to:
  /// **'Chapter {chapter} is too large to display: one of its paragraphs is longer than {limit} characters. Choose another chapter from Contents.'**
  String readerChapterTextLimit(int chapter, int limit);

  /// No description provided for @readerChapterNodeLimit.
  ///
  /// In en, this message translates to:
  /// **'Chapter {chapter} is too large to display: one of its lists, tables or sections holds more than {limit} parts. Choose another chapter from Contents.'**
  String readerChapterNodeLimit(int chapter, int limit);

  /// No description provided for @errorCancelled.
  ///
  /// In en, this message translates to:
  /// **'The operation was cancelled.'**
  String get errorCancelled;

  /// No description provided for @errorNotFound.
  ///
  /// In en, this message translates to:
  /// **'The file could not be found. Check its location and try again.'**
  String get errorNotFound;

  /// No description provided for @errorInaccessible.
  ///
  /// In en, this message translates to:
  /// **'The file could not be accessed. Check its permissions and connection, then try again.'**
  String get errorInaccessible;

  /// No description provided for @errorInvalidRequest.
  ///
  /// In en, this message translates to:
  /// **'The operation is no longer available. Reopen the book and try again.'**
  String get errorInvalidRequest;

  /// No description provided for @errorMalformed.
  ///
  /// In en, this message translates to:
  /// **'The book could not be read. Try another copy of the file.'**
  String get errorMalformed;

  /// No description provided for @errorBackendUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The document engine is unavailable. Restart the app and try again.'**
  String get errorBackendUnavailable;

  /// No description provided for @errorRenderFailed.
  ///
  /// In en, this message translates to:
  /// **'The page could not be displayed. Reopen the book and try again.'**
  String get errorRenderFailed;

  /// No description provided for @errorLocationOffline.
  ///
  /// In en, this message translates to:
  /// **'The book’s location is offline. Try again when it is connected.'**
  String get errorLocationOffline;

  /// No description provided for @errorLocationRevoked.
  ///
  /// In en, this message translates to:
  /// **'The book’s location is unavailable. Reconnect the folder to read it.'**
  String get errorLocationRevoked;

  /// No description provided for @errorLocationMissing.
  ///
  /// In en, this message translates to:
  /// **'The book is missing from its location. Your notes are still here.'**
  String get errorLocationMissing;

  /// No description provided for @shellSearchFailed.
  ///
  /// In en, this message translates to:
  /// **'Search could not be completed. Try again.'**
  String get shellSearchFailed;

  /// No description provided for @shellNotesFailed.
  ///
  /// In en, this message translates to:
  /// **'Notes could not be loaded. Try again.'**
  String get shellNotesFailed;

  /// No description provided for @locationAuthorizationReturned.
  ///
  /// In en, this message translates to:
  /// **'Authorization response received. Return to Shōsai to check whether the connection completed. You may close this browser tab.'**
  String get locationAuthorizationReturned;

  /// No description provided for @editionReadAs.
  ///
  /// In en, this message translates to:
  /// **'Read as…'**
  String get editionReadAs;

  /// No description provided for @editionPickerExplanation.
  ///
  /// In en, this message translates to:
  /// **'Choose a file for this edition. Shōsai remembers your choice; each file keeps its own reading position.'**
  String get editionPickerExplanation;

  /// No description provided for @editionLastUsed.
  ///
  /// In en, this message translates to:
  /// **'Last used'**
  String get editionLastUsed;

  /// No description provided for @readerAnnotationOtherFile.
  ///
  /// In en, this message translates to:
  /// **'Not placed in this file'**
  String get readerAnnotationOtherFile;

  /// No description provided for @readerAnnotationOpenOriginal.
  ///
  /// In en, this message translates to:
  /// **'Open original file'**
  String get readerAnnotationOpenOriginal;

  /// No description provided for @readerAnnotationIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Matching could not finish; the original is unchanged'**
  String get readerAnnotationIncomplete;

  /// No description provided for @editionOnDevice.
  ///
  /// In en, this message translates to:
  /// **'On this device'**
  String get editionOnDevice;

  /// No description provided for @editionFileActions.
  ///
  /// In en, this message translates to:
  /// **'File actions'**
  String get editionFileActions;

  /// No description provided for @editionSeparate.
  ///
  /// In en, this message translates to:
  /// **'Separate from group'**
  String get editionSeparate;

  /// No description provided for @editionGroupWith.
  ///
  /// In en, this message translates to:
  /// **'Group with…'**
  String get editionGroupWith;

  /// No description provided for @editionGroupExplanation.
  ///
  /// In en, this message translates to:
  /// **'Choose another entry for the same edition. Notes are shared; original files and reading positions stay separate. You can separate the files again.'**
  String get editionGroupExplanation;

  /// No description provided for @editionPossibleMatches.
  ///
  /// In en, this message translates to:
  /// **'Possible matches'**
  String get editionPossibleMatches;

  /// No description provided for @editionReviewMatches.
  ///
  /// In en, this message translates to:
  /// **'Review possible matches ({count})'**
  String editionReviewMatches(int count);

  /// No description provided for @editionMatchExplanation.
  ///
  /// In en, this message translates to:
  /// **'These entries may be the same edition. Check the files before grouping; notes will be shared. Original files and reading positions stay separate. You can separate them again.'**
  String get editionMatchExplanation;

  /// No description provided for @editionMatchTitle.
  ///
  /// In en, this message translates to:
  /// **'Matching title'**
  String get editionMatchTitle;

  /// No description provided for @editionMatchFilename.
  ///
  /// In en, this message translates to:
  /// **'Matching filename'**
  String get editionMatchFilename;

  /// No description provided for @editionMatchFolder.
  ///
  /// In en, this message translates to:
  /// **'Matching book folder'**
  String get editionMatchFolder;

  /// No description provided for @editionMatchIsbn.
  ///
  /// In en, this message translates to:
  /// **'Matching ISBN'**
  String get editionMatchIsbn;

  /// No description provided for @editionMatchConflict.
  ///
  /// In en, this message translates to:
  /// **'Title or author differs — check the edition'**
  String get editionMatchConflict;

  /// No description provided for @editionSourceChanged.
  ///
  /// In en, this message translates to:
  /// **'This file changed since it was listed. Refresh the library and try again.'**
  String get editionSourceChanged;

  /// No description provided for @editionAddedSeparately.
  ///
  /// In en, this message translates to:
  /// **'The verified file couldn\'t be confirmed as part of this group. It was added separately; your original files and notes are unchanged.'**
  String get editionAddedSeparately;

  /// No description provided for @bookLocked.
  ///
  /// In en, this message translates to:
  /// **'Locked'**
  String get bookLocked;

  /// No description provided for @bookLockedTitle.
  ///
  /// In en, this message translates to:
  /// **'This book is locked'**
  String get bookLockedTitle;

  /// No description provided for @bookDrmProtected.
  ///
  /// In en, this message translates to:
  /// **'This book is DRM-protected or encrypted. Shōsai can’t open it.'**
  String get bookDrmProtected;

  /// No description provided for @pdfUnlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Unlock PDF'**
  String get pdfUnlockTitle;

  /// No description provided for @pdfPasswordRequired.
  ///
  /// In en, this message translates to:
  /// **'This PDF is password-protected. Enter the password to open it.'**
  String get pdfPasswordRequired;

  /// No description provided for @pdfPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get pdfPasswordLabel;

  /// No description provided for @pdfPasswordSavedHint.
  ///
  /// In en, this message translates to:
  /// **'The password will be saved securely on this device.'**
  String get pdfPasswordSavedHint;

  /// No description provided for @pdfPasswordIncorrect.
  ///
  /// In en, this message translates to:
  /// **'That password didn’t work. Try again.'**
  String get pdfPasswordIncorrect;

  /// No description provided for @pdfPasswordSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Secure password storage is unavailable. Check your device’s password store and try again.'**
  String get pdfPasswordSaveFailed;

  /// No description provided for @pdfPasswordShow.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get pdfPasswordShow;

  /// No description provided for @pdfPasswordHide.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get pdfPasswordHide;

  /// No description provided for @pdfUnlockAction.
  ///
  /// In en, this message translates to:
  /// **'Open PDF'**
  String get pdfUnlockAction;

  /// No description provided for @catalogSearchPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Search your books, notes and free books'**
  String get catalogSearchPlaceholder;

  /// No description provided for @catalogClearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get catalogClearSearch;

  /// No description provided for @catalogAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get catalogAll;

  /// No description provided for @catalogYourBooks.
  ///
  /// In en, this message translates to:
  /// **'Your books'**
  String get catalogYourBooks;

  /// No description provided for @catalogYourNotes.
  ///
  /// In en, this message translates to:
  /// **'Your notes'**
  String get catalogYourNotes;

  /// No description provided for @catalogFreeBooks.
  ///
  /// In en, this message translates to:
  /// **'Free books'**
  String get catalogFreeBooks;

  /// No description provided for @catalogAuthors.
  ///
  /// In en, this message translates to:
  /// **'Authors'**
  String get catalogAuthors;

  /// No description provided for @catalogLayout.
  ///
  /// In en, this message translates to:
  /// **'Free books layout'**
  String get catalogLayout;

  /// No description provided for @catalogLayoutGrid.
  ///
  /// In en, this message translates to:
  /// **'Grid'**
  String get catalogLayoutGrid;

  /// No description provided for @catalogLayoutList.
  ///
  /// In en, this message translates to:
  /// **'List'**
  String get catalogLayoutList;

  /// No description provided for @catalogBrowse.
  ///
  /// In en, this message translates to:
  /// **'Browse free books'**
  String get catalogBrowse;

  /// No description provided for @catalogRecentSearches.
  ///
  /// In en, this message translates to:
  /// **'Recent searches'**
  String get catalogRecentSearches;

  /// No description provided for @catalogFromSources.
  ///
  /// In en, this message translates to:
  /// **'From {sources}'**
  String catalogFromSources(String sources);

  /// No description provided for @catalogLanguage.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get catalogLanguage;

  /// No description provided for @catalogSource.
  ///
  /// In en, this message translates to:
  /// **'Source'**
  String get catalogSource;

  /// No description provided for @catalogUpdating.
  ///
  /// In en, this message translates to:
  /// **'Updating the free-book catalog… You can keep searching.'**
  String get catalogUpdating;

  /// No description provided for @catalogOffline.
  ///
  /// In en, this message translates to:
  /// **'The catalog could not be updated. Any previously saved catalog remains available offline.'**
  String get catalogOffline;

  /// No description provided for @catalogReadFailed.
  ///
  /// In en, this message translates to:
  /// **'The catalog could not be read. Leave Search and try again.'**
  String get catalogReadFailed;

  /// No description provided for @catalogFirstDownload.
  ///
  /// In en, this message translates to:
  /// **'Connect to the internet to get the free-book catalog on this device.'**
  String get catalogFirstDownload;

  /// No description provided for @catalogShowMore.
  ///
  /// In en, this message translates to:
  /// **'Show more'**
  String get catalogShowMore;

  /// No description provided for @catalogBookCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 book} other{{count} books}}'**
  String catalogBookCount(int count);

  /// No description provided for @catalogChooseEdition.
  ///
  /// In en, this message translates to:
  /// **'Choose an edition'**
  String get catalogChooseEdition;

  /// No description provided for @catalogKilobytes.
  ///
  /// In en, this message translates to:
  /// **'{count} KB'**
  String catalogKilobytes(int count);

  /// No description provided for @catalogMegabytes.
  ///
  /// In en, this message translates to:
  /// **'{count} MB'**
  String catalogMegabytes(double count);

  /// No description provided for @catalogEdition.
  ///
  /// In en, this message translates to:
  /// **'Edition'**
  String get catalogEdition;

  /// No description provided for @catalogLanguageName.
  ///
  /// In en, this message translates to:
  /// **'{code, select, en{English} fr{French} de{German} fi{Finnish} nl{Dutch} it{Italian} es{Spanish} pt{Portuguese} la{Latin} el{Greek} sv{Swedish} da{Danish} eo{Esperanto} hu{Hungarian} ru{Russian} pl{Polish} zh{Chinese} ja{Japanese} other{{code}}}'**
  String catalogLanguageName(String code);

  /// No description provided for @catalogReadingEase.
  ///
  /// In en, this message translates to:
  /// **'Reading ease {score}'**
  String catalogReadingEase(int score);

  /// No description provided for @catalogYearBce.
  ///
  /// In en, this message translates to:
  /// **'{year} BCE'**
  String catalogYearBce(int year);

  /// No description provided for @catalogMoreSubjects.
  ///
  /// In en, this message translates to:
  /// **'+{count} more'**
  String catalogMoreSubjects(int count);

  /// No description provided for @catalogShowAllSubjects.
  ///
  /// In en, this message translates to:
  /// **'Show all subjects'**
  String get catalogShowAllSubjects;

  /// No description provided for @catalogAboutBook.
  ///
  /// In en, this message translates to:
  /// **'About this book'**
  String get catalogAboutBook;

  /// Label for a free book's genres in About this book.
  ///
  /// In en, this message translates to:
  /// **'Genre'**
  String get catalogGenre;

  /// Label for a free book's form, such as Novel or Short stories.
  ///
  /// In en, this message translates to:
  /// **'Form'**
  String get catalogForm;

  /// Label for who a free book is written for, such as Children.
  ///
  /// In en, this message translates to:
  /// **'Audience'**
  String get catalogAudience;

  /// Search's filter button and the title of its filter panel.
  ///
  /// In en, this message translates to:
  /// **'Filters'**
  String get catalogFilters;

  /// Accessible name of Search's filter button while filters apply.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Filters, 1 applied} other{Filters, {count} applied}}'**
  String catalogFiltersApplied(int count);

  /// Filter panel section choosing which kinds of results Search shows.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get catalogShow;

  /// Filter panel section of audiences, such as Children.
  ///
  /// In en, this message translates to:
  /// **'For'**
  String get catalogFor;

  /// Removes every applied search filter.
  ///
  /// In en, this message translates to:
  /// **'Clear all'**
  String get catalogClearFilters;

  /// Filter panel group of fiction genres.
  ///
  /// In en, this message translates to:
  /// **'Fiction'**
  String get catalogFiction;

  /// Filter panel group of literary forms: novels, short stories, comics, poetry, plays and essays.
  ///
  /// In en, this message translates to:
  /// **'Forms'**
  String get catalogForms;

  /// Filter panel group of nonfiction genres.
  ///
  /// In en, this message translates to:
  /// **'Nonfiction'**
  String get catalogNonfiction;

  /// No description provided for @catalogCloseFilters.
  ///
  /// In en, this message translates to:
  /// **'Close filters'**
  String get catalogCloseFilters;

  /// Closes the phone filter sheet.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Show 1 result} other{Show {count} results}}'**
  String catalogShowResults(int count);

  /// Closes the phone filter sheet when the number of results is not known.
  ///
  /// In en, this message translates to:
  /// **'Show results'**
  String get catalogShowAllResults;

  /// No description provided for @catalogRemoveFilter.
  ///
  /// In en, this message translates to:
  /// **'Remove {filter}'**
  String catalogRemoveFilter(String filter);

  /// No description provided for @catalogSeries.
  ///
  /// In en, this message translates to:
  /// **'Series'**
  String get catalogSeries;

  /// No description provided for @catalogSeriesPosition.
  ///
  /// In en, this message translates to:
  /// **'{series}, book {position}'**
  String catalogSeriesPosition(String series, int position);

  /// No description provided for @catalogLength.
  ///
  /// In en, this message translates to:
  /// **'Length'**
  String get catalogLength;

  /// No description provided for @catalogWordCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 word} other{{count} words}}'**
  String catalogWordCount(int count);

  /// No description provided for @catalogReleased.
  ///
  /// In en, this message translates to:
  /// **'Released'**
  String get catalogReleased;

  /// A source's edition release date, never a publication date.
  ///
  /// In en, this message translates to:
  /// **'{date}'**
  String catalogReleasedOn(DateTime date);

  /// A source's edition release date and the source's name, never a publication date.
  ///
  /// In en, this message translates to:
  /// **'{date} by {source}'**
  String catalogReleasedBy(DateTime date, String source);

  /// No description provided for @catalogMoreByAuthor.
  ///
  /// In en, this message translates to:
  /// **'More by {author}'**
  String catalogMoreByAuthor(String author);

  /// No description provided for @catalogAllByAuthor.
  ///
  /// In en, this message translates to:
  /// **'All {count}'**
  String catalogAllByAuthor(int count);

  /// No description provided for @catalogViewSource.
  ///
  /// In en, this message translates to:
  /// **'View at source'**
  String get catalogViewSource;

  /// No description provided for @catalogSupportSource.
  ///
  /// In en, this message translates to:
  /// **'Support {project}'**
  String catalogSupportSource(String project);

  /// No description provided for @catalogLinkFailed.
  ///
  /// In en, this message translates to:
  /// **'The source could not be opened. Try again.'**
  String get catalogLinkFailed;

  /// No description provided for @catalogSaveTo.
  ///
  /// In en, this message translates to:
  /// **'Save to'**
  String get catalogSaveTo;

  /// No description provided for @catalogPrivateLibrary.
  ///
  /// In en, this message translates to:
  /// **'Private library on this device'**
  String get catalogPrivateLibrary;

  /// No description provided for @catalogAdd.
  ///
  /// In en, this message translates to:
  /// **'Add to library'**
  String get catalogAdd;

  /// No description provided for @catalogAdding.
  ///
  /// In en, this message translates to:
  /// **'Downloading and adding…'**
  String get catalogAdding;

  /// No description provided for @catalogCancelling.
  ///
  /// In en, this message translates to:
  /// **'Cancelling…'**
  String get catalogCancelling;

  /// No description provided for @catalogCancelled.
  ///
  /// In en, this message translates to:
  /// **'Download cancelled.'**
  String get catalogCancelled;

  /// No description provided for @catalogAddFailed.
  ///
  /// In en, this message translates to:
  /// **'The book could not be added. Check your connection and save location, then try again.'**
  String get catalogAddFailed;

  /// No description provided for @catalogLocationChanged.
  ///
  /// In en, this message translates to:
  /// **'The save location changed. Choose a save location again before adding.'**
  String get catalogLocationChanged;

  /// No description provided for @catalogLocationsFailed.
  ///
  /// In en, this message translates to:
  /// **'Save locations could not be loaded.'**
  String get catalogLocationsFailed;

  /// No description provided for @catalogLocationsLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading save locations…'**
  String get catalogLocationsLoading;

  /// No description provided for @catalogAdded.
  ///
  /// In en, this message translates to:
  /// **'Added to your library'**
  String get catalogAdded;

  /// No description provided for @catalogAlreadyAdded.
  ///
  /// In en, this message translates to:
  /// **'Already in your library'**
  String get catalogAlreadyAdded;

  /// No description provided for @catalogRead.
  ///
  /// In en, this message translates to:
  /// **'Read'**
  String get catalogRead;

  /// No description provided for @catalogBackToSearch.
  ///
  /// In en, this message translates to:
  /// **'Back to Search'**
  String get catalogBackToSearch;

  /// No description provided for @editionLocations.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 location} other{{count} locations}}'**
  String editionLocations(int count);

  /// No description provided for @settingsSections.
  ///
  /// In en, this message translates to:
  /// **'Settings sections'**
  String get settingsSections;

  /// No description provided for @settingsSourcesTab.
  ///
  /// In en, this message translates to:
  /// **'Sources'**
  String get settingsSourcesTab;

  /// No description provided for @settingsReadingTab.
  ///
  /// In en, this message translates to:
  /// **'Reading'**
  String get settingsReadingTab;

  /// No description provided for @settingsPdfComicsTab.
  ///
  /// In en, this message translates to:
  /// **'PDF & comics'**
  String get settingsPdfComicsTab;

  /// No description provided for @settingsSourcesIntro.
  ///
  /// In en, this message translates to:
  /// **'Books in these folders appear on your shelf.'**
  String get settingsSourcesIntro;

  /// No description provided for @settingsReadingIntro.
  ///
  /// In en, this message translates to:
  /// **'Every book opens with these. Aa in the reader changes them too.'**
  String get settingsReadingIntro;

  /// No description provided for @settingsStorageTab.
  ///
  /// In en, this message translates to:
  /// **'Storage'**
  String get settingsStorageTab;

  /// No description provided for @settingsDataTab.
  ///
  /// In en, this message translates to:
  /// **'Your data'**
  String get settingsDataTab;

  /// No description provided for @settingsExportData.
  ///
  /// In en, this message translates to:
  /// **'Export your data'**
  String get settingsExportData;

  /// No description provided for @settingsExportDataHint.
  ///
  /// In en, this message translates to:
  /// **'Save a JSON copy of your library details, collections, bookmarks, notes, reading positions, and reader preferences. Book files and connections aren’t included.'**
  String get settingsExportDataHint;

  /// No description provided for @settingsExportDataButton.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get settingsExportDataButton;

  /// No description provided for @settingsExportDataSaving.
  ///
  /// In en, this message translates to:
  /// **'Exporting…'**
  String get settingsExportDataSaving;

  /// No description provided for @settingsExportDataSaved.
  ///
  /// In en, this message translates to:
  /// **'Your data was saved.'**
  String get settingsExportDataSaved;

  /// No description provided for @settingsExportDataFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save your data. Try exporting again.'**
  String get settingsExportDataFailed;

  /// No description provided for @settingsStorageIntro.
  ///
  /// In en, this message translates to:
  /// **'Books you open from a source are downloaded to this device, and open again without downloading while a copy is here.'**
  String get settingsStorageIntro;

  /// No description provided for @settingsContentTab.
  ///
  /// In en, this message translates to:
  /// **'Content'**
  String get settingsContentTab;

  /// No description provided for @settingsContentIntro.
  ///
  /// In en, this message translates to:
  /// **'Free books for readers 18 or older stay out of sight until you choose otherwise.'**
  String get settingsContentIntro;

  /// No description provided for @settingsShowAdult.
  ///
  /// In en, this message translates to:
  /// **'Show 18+ free books'**
  String get settingsShowAdult;

  /// No description provided for @settingsShowAdultHint.
  ///
  /// In en, this message translates to:
  /// **'Free books restricted to readers 18 or older appear in Search and can be filtered.'**
  String get settingsShowAdultHint;

  /// No description provided for @settingsHideAdult.
  ///
  /// In en, this message translates to:
  /// **'Hide 18+ books in my library'**
  String get settingsHideAdult;

  /// No description provided for @settingsHideAdultHint.
  ///
  /// In en, this message translates to:
  /// **'Your own books whose file marks them 18+ stay off your shelf.'**
  String get settingsHideAdultHint;

  /// No description provided for @adultConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Are you 18 or older?'**
  String get adultConfirmTitle;

  /// No description provided for @adultConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'These free books are restricted to readers 18 or older. You can turn them off again in Settings.'**
  String get adultConfirmBody;

  /// No description provided for @adultConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'I’m 18 or older'**
  String get adultConfirmAction;

  /// No description provided for @storageDownloadLimit.
  ///
  /// In en, this message translates to:
  /// **'Automatic download limit'**
  String get storageDownloadLimit;

  /// No description provided for @storageDownloadLimitHint.
  ///
  /// In en, this message translates to:
  /// **'{used} used. Kept books and books copied into Shōsai don’t count toward this limit.'**
  String storageDownloadLimitHint(String used);

  /// No description provided for @storageRemoveUnread.
  ///
  /// In en, this message translates to:
  /// **'Remove downloads unread for 30 days'**
  String get storageRemoveUnread;

  /// No description provided for @storageRemoveUnreadHint.
  ///
  /// In en, this message translates to:
  /// **'A removed book downloads again the next time you open it, which needs a connection. Its notes and your place stay. Kept books are never removed.'**
  String get storageRemoveUnreadHint;

  /// No description provided for @storageFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t read or save the storage settings.'**
  String get storageFailed;

  /// No description provided for @storageMegabytes.
  ///
  /// In en, this message translates to:
  /// **'{size} MB'**
  String storageMegabytes(String size);

  /// No description provided for @storageGigabytes.
  ///
  /// In en, this message translates to:
  /// **'{size} GB'**
  String storageGigabytes(String size);

  /// No description provided for @settingsTextSizeHint.
  ///
  /// In en, this message translates to:
  /// **'EPUB books open at this size.'**
  String get settingsTextSizeHint;

  /// No description provided for @settingsComicsRead.
  ///
  /// In en, this message translates to:
  /// **'Comics read'**
  String get settingsComicsRead;

  /// No description provided for @settingsAddSource.
  ///
  /// In en, this message translates to:
  /// **'Add a source'**
  String get settingsAddSource;

  /// No description provided for @settingsAddDropboxHint.
  ///
  /// In en, this message translates to:
  /// **'Books in this app’s folder under Apps'**
  String get settingsAddDropboxHint;

  /// No description provided for @settingsAddGoogleDriveHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a folder in My Drive'**
  String get settingsAddGoogleDriveHint;

  /// No description provided for @settingsAddFolder.
  ///
  /// In en, this message translates to:
  /// **'A folder on this computer'**
  String get settingsAddFolder;

  /// No description provided for @settingsAddFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Books stay where they are. Synced folders work too.'**
  String get settingsAddFolderHint;

  /// No description provided for @sourceStatusConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get sourceStatusConnected;

  /// No description provided for @sourceStatusReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect needed'**
  String get sourceStatusReconnect;

  /// No description provided for @sourceStatusUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t refresh'**
  String get sourceStatusUnreachable;

  /// No description provided for @sourceRevokedTitle.
  ///
  /// In en, this message translates to:
  /// **'{source} stopped allowing access'**
  String sourceRevokedTitle(String source);

  /// No description provided for @sourceChange.
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get sourceChange;

  /// No description provided for @sourceBookAccess.
  ///
  /// In en, this message translates to:
  /// **'Book access'**
  String get sourceBookAccess;

  /// No description provided for @sourceSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign-in'**
  String get sourceSignIn;

  /// No description provided for @sourceDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect {source}'**
  String sourceDisconnect(String source);

  /// No description provided for @sourceDisconnectAccountHint.
  ///
  /// In en, this message translates to:
  /// **'Removes the sign-in for this {source} connection from this device. Books from this connection that you haven’t opened or added to your library no longer appear in it. Books you’ve opened or added stay, with their notes and bookmarks, but those available only through this connection won’t open until you connect it again, unless you kept them on this device. Nothing in {source} is deleted.'**
  String sourceDisconnectAccountHint(String source);

  /// No description provided for @sourceDisconnectFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Stops reading this folder. Books from this folder that you haven’t opened or added to your library no longer appear in it. Books you’ve opened or added stay, with their notes and bookmarks, but those available only from this folder won’t open until you add it again, unless you kept them on this device. Nothing in the folder is deleted.'**
  String get sourceDisconnectFolderHint;

  /// No description provided for @sourceDisconnectConfirm.
  ///
  /// In en, this message translates to:
  /// **'Disconnect {source}?'**
  String sourceDisconnectConfirm(String source);

  /// No description provided for @sourceDisconnectAction.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get sourceDisconnectAction;

  /// No description provided for @sourceChooseFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose a source folder'**
  String get sourceChooseFolder;

  /// No description provided for @settingsReadingPage.
  ///
  /// In en, this message translates to:
  /// **'Page'**
  String get settingsReadingPage;

  /// No description provided for @settingsReadingTurning.
  ///
  /// In en, this message translates to:
  /// **'Turning pages'**
  String get settingsReadingTurning;

  /// No description provided for @sourceDropbox.
  ///
  /// In en, this message translates to:
  /// **'Dropbox'**
  String get sourceDropbox;

  /// No description provided for @sourceGoogleDrive.
  ///
  /// In en, this message translates to:
  /// **'Google Drive'**
  String get sourceGoogleDrive;

  /// No description provided for @readerDecreaseLineSpacing.
  ///
  /// In en, this message translates to:
  /// **'Decrease line spacing'**
  String get readerDecreaseLineSpacing;

  /// No description provided for @readerIncreaseLineSpacing.
  ///
  /// In en, this message translates to:
  /// **'Increase line spacing'**
  String get readerIncreaseLineSpacing;

  /// No description provided for @sourceReconnectFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Shōsai can no longer read this folder. Disconnect it, then add the folder again under Add a source. Your notes and bookmarks stay in your library.'**
  String get sourceReconnectFolderHint;

  /// No description provided for @sourceReconnectDropboxHint.
  ///
  /// In en, this message translates to:
  /// **'This version of Shōsai can’t reconnect this source. To keep reading its folder, keep this source and try signing in again from the version of Shōsai that connected it. If this version can add Dropbox, adding it here may connect a different app folder. Your notes and bookmarks stay in your library.'**
  String get sourceReconnectDropboxHint;

  /// No description provided for @sourceCleanupFailed.
  ///
  /// In en, this message translates to:
  /// **'{source} is disconnected, but its sign-in couldn’t be removed from this device.'**
  String sourceCleanupFailed(String source);

  /// No description provided for @sourceName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get sourceName;

  /// No description provided for @sourceNameHint.
  ///
  /// In en, this message translates to:
  /// **'Helps you tell sources apart. Kept on this device.'**
  String get sourceNameHint;

  /// No description provided for @sourceNameSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get sourceNameSave;

  /// No description provided for @sourceTypeDropbox.
  ///
  /// In en, this message translates to:
  /// **'Dropbox'**
  String get sourceTypeDropbox;

  /// No description provided for @sourceTypeGoogleDrive.
  ///
  /// In en, this message translates to:
  /// **'Google Drive'**
  String get sourceTypeGoogleDrive;

  /// No description provided for @sourceTypeFolder.
  ///
  /// In en, this message translates to:
  /// **'Folder'**
  String get sourceTypeFolder;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ja'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ja':
      return AppLocalizationsJa();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
