library;

import 'package:flutter/foundation.dart' show Listenable;
import 'package:shosai_core/shosai_core.dart';

import 'bridge.dart';

/// The production shelf's core, alongside the file-based reader records.
abstract interface class LibraryEditionsHost {
  LibraryEditions get editions;

  /// The saved Hide 18+ choice every shelf query applies.
  Future<bool> hideAdultBooks();

  FlutterLibraryBook editionBook(Book book);

  Future<EditionPage> editionPage({
    List<BookLocator>? sources,
    List<String>? sourceLocations,
    required String query,
    required BookFormat? format,
    required LibrarySort sort,
    bool groupSeries = false,
    String? seriesId,
    List<String> offeredSeries = const [],
    required int limit,
    required int offset,
    required BigInt cancellationId,
  });

  /// One page of [collectionId]'s books in the reader's order (RFD 24).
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

  /// Add the edition to a collection the reader picks.
  addToCollection,

  /// Take the edition out of the open collection.
  removeFromCollection,

  /// Move the edition one place earlier in the open collection.
  moveEarlier,

  /// Move the edition one place later in the open collection.
  moveLater,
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
/// the [name] of a new one. [part] is the one of [SeriesChoice.parts] the
/// reader picked to hold the books, where the series offers parts.
typedef SeriesPick = ({String? id, String? name, String? part});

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

/// Asks the reader for a series' name, starting from [current] and offering
/// [offers], the names its parts carry that it does not show. Null when the
/// reader cancels.
typedef LibrarySeriesNamer = Future<String?> Function(
  String current,
  List<String> offers,
);
