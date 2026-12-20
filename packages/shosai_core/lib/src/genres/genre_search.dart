/// Personal-library genre filtering over the shared taxonomy (RFD 25).
library;

import '../library/editions.dart' show CatalogGenres, catalogTaxonomyVersion;
import 'genre_aliases.dart';

/// An SQL condition that a file is for adults only (RFD 25): the audience
/// that stands for it says so. [key] is an SQL expression for the file's
/// content key (`'hash:' || content_hash`) and [publication] one for its
/// stored publication JSON. The reader's audience correction stands first,
/// then the catalog's audiences, then the file's own.
String adultFileSql(String key, String publication) =>
    '''(CASE
  WHEN EXISTS (SELECT 1 FROM genre_corrections ac
    WHERE ac.file_key = $key AND ac.kind = 'audience')
  THEN EXISTS (SELECT 1 FROM genre_corrections ac, json_each(ac.ids) ai
    WHERE ac.file_key = $key AND ac.kind = 'audience' AND ai.value = 'adult')
  WHEN EXISTS (SELECT 1 FROM json_each($publication, '\$.genres') ag,
      json_each(ag.value, '\$.kinds') ak
    WHERE ag.value ->> 'source' = 'catalog'
      AND ag.value ->> 'taxonomy_version' = $catalogTaxonomyVersion AND ak.value = 'audience')
  THEN EXISTS (SELECT 1 FROM json_each($publication, '\$.genres') ag,
      json_each(ag.value, '\$.ids') ai
    WHERE ag.value ->> 'source' = 'catalog'
      AND ag.value ->> 'taxonomy_version' = $catalogTaxonomyVersion AND ai.value = 'adult')
  ELSE EXISTS (SELECT 1 FROM json_each($publication, '\$.genres') ag,
      json_each(ag.value, '\$.ids') ai
    WHERE ag.value ->> 'source' = 'file' AND ai.value = 'adult')
END)''';

/// The kinds of taxonomy value, in the order a book's values are listed.
const genreKinds = ['genre', 'audience', 'form'];

/// Where the values a book shows for one kind come from (RFD 25), highest
/// first.
enum GenreSource { reader, catalog, file }

/// What each source says about one book's genres, audiences and form
/// (RFD 25): the file's mapped values, the catalog's, and the reader's
/// corrections by kind. For each kind the highest source with something to
/// say replaces the lower ones; it does not merge with them. A correction
/// always says something, even no values.
final class BookGenres {
  const BookGenres({
    this.file = const [],
    this.catalog,
    this.corrections = const {},
  });

  final List<String> file;
  final CatalogGenres? catalog;
  final Map<String, List<String>> corrections;

  /// The source whose values stand for [kind], or null when none has any.
  /// [kindOf] gives a file value's kind; the catalog names its own.
  GenreSource? source(String kind, Map<String, String> kindOf) {
    if (corrections.containsKey(kind)) return GenreSource.reader;
    if (catalog?.kinds.contains(kind) ?? false) return GenreSource.catalog;
    if (file.any((id) => kindOf[id] == kind)) return GenreSource.file;
    return null;
  }

  /// What [source] says for [kind], in its own order.
  List<String> from(
    GenreSource source,
    String kind,
    Map<String, String> kindOf,
  ) => switch (source) {
    GenreSource.reader => corrections[kind] ?? const [],
    GenreSource.catalog => [
      if (catalog case final catalog?)
        for (final (i, id) in catalog.ids.indexed)
          if (catalog.kinds[i] == kind) id,
    ],
    GenreSource.file => [
      for (final id in file)
        if (kindOf[id] == kind) id,
    ],
  };

  /// The values that stand for [kind].
  List<String> values(String kind, Map<String, String> kindOf) =>
      switch (source(kind, kindOf)) {
        final source? => from(source, kind, kindOf),
        null => const [],
      };

  /// Every value that stands, genres first, then audiences, then the form.
  List<String> ids(Map<String, String> kindOf) => [
    for (final kind in genreKinds) ...values(kind, kindOf),
  ];
}

typedef GenreFacet = ({
  String id,
  String kind,
  String labelEn,
  String labelJa,
  int books,
});
typedef GenreFacets = ({int books, List<GenreFacet> values});

/// A snapshot of the visible library's assertions. Untagged books remain in
/// unfiltered searches; unknown selections match nothing. Counts are distinct
/// personal books, never assertions or note/text hits.
final class LibraryGenreIndex {
  const LibraryGenreIndex({this.taxonomy = const [], this.books = const {}});

  final List<GenreTaxonomyValue> taxonomy;
  final Map<int, List<String>> books;

  Set<int> matching(
    List<String> selected, {
    String? exceptKind,
    Map<String, String> genreKinds = const {},
  }) {
    final kinds = {
      for (final value in taxonomy) value.id: value.kind,
      ...genreKinds,
    };
    if (selected.any((id) => !kinds.containsKey(id))) return {};
    final groups = <String, Set<String>>{};
    for (final id in selected) {
      if (kinds[id] != exceptKind) {
        (groups[kinds[id]!] ??= {}).add(id);
      }
    }
    return {
      for (final entry in books.entries)
        if (groups.values.every((ids) => entry.value.any(ids.contains)))
          entry.key,
    };
  }

  /// Other kinds constrain each count; choices of its own kind do not.
  GenreFacets facets(
    List<String> selected, {
    Set<int>? matchingBooks,
    Map<String, String> genreKinds = const {},
  }) {
    final visible = matchingBooks ?? books.keys.toSet();
    final scopes = {
      for (final kind in const ['genre', 'audience', 'form'])
        kind: matching(
          selected,
          exceptKind: kind,
          genreKinds: genreKinds,
        ).intersection(visible),
    };
    final kinds = {for (final value in taxonomy) value.id: value.kind};
    final counts = <String, int>{};
    for (final scope in scopes.entries) {
      for (final id in scope.value) {
        for (final genre in books[id]!.toSet()) {
          if (kinds[genre] == scope.key) {
            counts.update(genre, (count) => count + 1, ifAbsent: () => 1);
          }
        }
      }
    }
    final values = <GenreFacet>[];
    for (final value in taxonomy) {
      final count = counts[value.id] ?? 0;
      if (count > 0) {
        values.add((
          id: value.id,
          kind: value.kind,
          labelEn: value.labelEn,
          labelJa: value.labelJa,
          books: count,
        ));
      }
    }
    return (
      books: matching(
        selected,
        genreKinds: genreKinds,
      ).intersection(visible).length,
      values: List.unmodifiable(values),
    );
  }
}
