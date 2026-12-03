/// Personal-library genre filtering over the shared taxonomy (RFD 25).
library;

import 'genre_aliases.dart';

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
