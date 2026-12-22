library;

import 'package:flutter/foundation.dart' show Listenable;
import 'package:shosai_core/shosai_core.dart';

import 'bridge.dart';

/// The production shelf's core, alongside the file-based reader records.
abstract interface class LibraryEditionsHost {
  LibraryEditions get editions;

  /// The saved Hide 18+ choice every shelf query applies.
  Future<bool> hideAdultBooks();

  /// Clears every New mark on this device (RFD 29's _Mark all as seen_),
  /// including those of books a filter hides.
  Future<void> markAllSeen();

  /// What each source says book [hash] is, with the reader's corrections
  /// (RFD 25).
  Future<BookGenres> bookGenres(String hash);

  /// Sets or, with null, drops the reader's corrections of every content in
  /// [hashes], as [Library.setGenreCorrections].
  Future<void> setGenreCorrections(
    List<String> hashes,
    Map<String, List<String>?> corrections,
  );

  FlutterLibraryBook editionBook(Book book);

  Future<EditionPage> editionPage({
    List<BookLocator>? sources,
    List<String>? sourceLocations,
    required String query,
    required BookFormat? format,
    required LibrarySort sort,
    bool groupSeries = false,
    bool? offerSeries,
    String? seriesId,
    List<String> offeredSeries = const [],
    bool newOnly = false,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  });

  /// One page of [collectionId]'s books in the collection's sort (RFD 24).
  Future<EditionPage> collectionPage(
    String collectionId, {
    required List<String> sourceLocations,
    required String query,
    required BookFormat? format,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  });
}

enum EditionAction {
  read,
  separate,
  group,
  remove,
  keep,

  /// Place the edition in a series the reader picks.
  addToSeries,

  /// Take the edition out of the open series.
  removeFromSeries,

  /// Open the series the edition belongs to.
  openSeries,

  /// Correct the edition's series: _Edit series_ (RFD 24).
  editSeries,

  /// Correct the edition's genres, audiences and form: _Edit genres_
  /// (RFD 25).
  editGenres,

  /// Add the edition to a collection the reader picks.
  addToCollection,

  /// Take the edition out of the open collection.
  removeFromCollection,
}

final class EditionChoice {
  const EditionChoice(this.action, [this.fileKey]);
  final EditionAction action;
  final String? fileKey;
}

/// Asks which file to read or what to do with [edition]. [series] is the
/// series a book outside its series page belongs to, which it can open.
typedef LibraryEditionPicker = Future<EditionChoice?> Function(
  BookEdition edition,
  FlutterBookFormat? format, {
  SeriesSummary? series,
});
typedef LibraryEditionGrouper = Future<String?> Function(
  BookEdition edition,
  List<BookEdition> choices,
);

/// What the reader picked in the series picker: an existing series' [id], or
/// the [name] of a new one.
typedef SeriesPick = ({String? id, String? name});

/// The open series picker's latest search, as the controller ran it.
final class SeriesPickerState {
  const SeriesPickerState(this.query, {this.choices, this.failed = false});
  final String query;

  /// The series found, or null before the first search ends.
  final List<SeriesChoice>? choices;

  /// The search failed, which differs from finding nothing.
  final bool failed;
}

/// One series picker: adding [books] books to a series, or merging the
/// series named [merging] into another. The picker shows [current] and
/// rebuilds on [changes]; typing dispatches [search], which the controller
/// runs.
final class SeriesPickerRequest {
  const SeriesPickerRequest({
    required this.changes,
    required this.current,
    required this.search,
    this.books = 0,
    this.merging,
  });
  final Listenable changes;
  final SeriesPickerState? Function() current;
  final void Function(String query) search;
  final int books;
  final String? merging;
}

typedef LibrarySeriesPicker = Future<SeriesPick?> Function(
  SeriesPickerRequest request,
);

/// The open _Edit series_ dialog's book, as the controller last read it:
/// every series it is in, with what each source says about it.
final class SeriesEditState {
  const SeriesEditState({
    this.lines,
    this.assertions = const [],
    this.working = false,
    this.error,
  });

  /// The series the book is in, or null before the first read ends.
  final List<SeriesEditLine>? lines;

  /// Every source's assertion about the book's series, rejected included.
  final List<SeriesAssertion> assertions;

  /// A correction is being written; the dialog's actions wait for it.
  final bool working;

  /// Why the last correction or read failed.
  final String? error;
}

/// What the reader left _Edit series_ for: [openSeries] opens the series
/// the request's [SeriesEditRequest.open] named last.
enum SeriesEditOutcome { done, addToAnother, openSeries }

/// One _Edit series_ dialog for the book titled [title]. It shows [current]
/// and rebuilds on [changes]; [toggle] rejects an assertion, or restores a
/// rejected one, [remove] takes the book out of a series, and [open] names
/// the series whose page the dialog leaves for, each run by the controller.
/// [here] is the series whose page is open, which the dialog does not open
/// again.
final class SeriesEditRequest {
  const SeriesEditRequest({
    required this.title,
    required this.changes,
    required this.current,
    required this.toggle,
    required this.remove,
    required this.open,
    this.here,
  });
  final String title;
  final Listenable changes;
  final SeriesEditState? Function() current;
  final void Function(SeriesAssertion assertion) toggle;
  final void Function(String seriesId) remove;
  final void Function(SeriesSummary series) open;
  final String? here;
}

typedef LibrarySeriesEditor = Future<SeriesEditOutcome?> Function(
  SeriesEditRequest request,
);

/// One _Edit genres_ dialog (RFD 25) for the book titled [title]: what
/// each of its files' sources and corrections say, the shown file first,
/// valued from [taxonomy].
final class GenreEditRequest {
  const GenreEditRequest({
    required this.title,
    required this.files,
    required this.taxonomy,
  });
  final String title;
  final List<BookGenres> files;
  final List<GenreTaxonomyValue> taxonomy;
}

/// Asks the reader to correct a book's genres. The result maps each kind
/// the reader changed to its correction for every file, null for one
/// dropped so the sources' values stand again; null when the reader cancels
/// or changes nothing.
typedef LibraryGenreEditor = Future<Map<String, List<String>?>?> Function(
  GenreEditRequest request,
);

/// Asks the reader for a series' name, starting from [current]. Null when
/// the reader cancels.
typedef LibrarySeriesNamer = Future<String?> Function(String current);

/// The names a split gives: [chosen] for the books the reader selected and
/// [rest] for the other books of the series.
typedef SeriesSplitNames = ({String chosen, String rest});

/// Asks the reader to name the two series a split makes of the series
/// named [current]: one for the [chosen] books they selected and one for
/// the [rest]. Null when the reader cancels.
typedef LibrarySeriesSplitNamer = Future<SeriesSplitNames?> Function({
  required String current,
  required int chosen,
  required int rest,
});
