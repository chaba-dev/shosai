/// Reversible shelf membership, independent of content and annotation identity.
library;

import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;

import 'package:shosai_epub/shosai_epub.dart' show EpubSeriesSource;

import '../annotations/quote.dart';
import '../annotations/records.dart' show newUuid, checkAnnotationSnapshot;
import '../errors.dart';
import '../genres/genre_search.dart' show adultFileSql;
import '../search/case_fold.dart';
import '../store/store.dart';
import 'book.dart';
import 'book_names.dart' show bookNameKey;
import 'location.dart';
import 'locations.dart';
import 'records.dart' show bookColumns, bookFromRow;

part 'collections.dart';
part 'edition_paging.dart';
part 'series_paging.dart';

/// Publication facts, never inferred from a folder or an arbitrary UUID.
final class PublicationMetadata {
  const PublicationMetadata({
    this.title,
    this.contributors = const [],
    this.identifiers = const [],
    this.language,
    this.edition,
    this.volume,
    this.comicSeries,
    this.comicNumber,
    this.comicManga,
    this.comicInspected = false,
    this.epubSeries,
    this.epubSeriesComplete = true,
    this.genreStrings,
    this.genres,
    this.catalogGenres,
    this.catalogSeries,
    this.otherGenres = const [],
  });

  final String? title;
  final List<String> contributors;
  final List<String> identifiers;
  final String? language;
  final String? edition;
  final String? volume;
  final String? comicSeries;
  final String? comicNumber;

  /// Whether ComicInfo's `Manga` field says yes (`Yes` or
  /// `YesAndRightToLeft`): then `Volume` is the collected volume, not the run
  /// (RFD 24). Null when the file was read before `Manga` was kept, or is not
  /// a comic.
  final bool? comicManga;
  final bool comicInspected;

  /// The series an EPUB's own metadata names (RFD 24), EPUB 3 collections
  /// then calibre's, as written; null when the file is not an EPUB or was
  /// read before they were kept.
  final List<EpubSeriesAssertion>? epubSeries;

  /// Whether a non-null [epubSeries] holds the whole inspection result.
  /// Older rows lack this marker and may hold only a prefix.
  final bool epubSeriesComplete;

  /// Backfill ComicInfo without fitting away previously stored evidence.
  /// A result that cannot be stored whole leaves the original row pending.
  PublicationMetadata? withComicInfo(
    PublicationMetadata comic, {
    required bool hasStoredPublication,
  }) {
    final candidate = PublicationMetadata(
      title: title,
      contributors:
          (hasStoredPublication && contributors.isNotEmpty) ||
              comic.contributors.isEmpty
          ? contributors
          : comic.contributors,
      identifiers: identifiers,
      language: language,
      edition: edition,
      volume: volume ?? comic.volume,
      comicSeries: comicSeries ?? comic.comicSeries,
      comicNumber: comicNumber ?? comic.comicNumber,
      comicManga: comicManga ?? comic.comicManga,
      comicInspected: true,
      epubSeries: epubSeries,
      epubSeriesComplete: epubSeriesComplete,
      genreStrings: genreStrings,
      genres: genres,
      catalogGenres: catalogGenres,
      catalogSeries: catalogSeries,
      otherGenres: otherGenres,
    );
    return candidate.fitsWhole ? candidate : null;
  }

  /// Optional ComicInfo evidence must not crowd out existing facts. Omit
  /// whole fields rather than inventing a truncated identity or position.
  PublicationMetadata fitComicInfo() {
    bool fits(PublicationMetadata facts) =>
        (facts.genres == null ? facts._withGenres(null, null) : facts)._fits;
    if ((comicSeries == null && comicNumber == null) || fits(this)) return this;
    PublicationMetadata withEvidence(String? series, String? number) =>
        PublicationMetadata(
          title: title,
          contributors: contributors,
          identifiers: identifiers,
          language: language,
          edition: edition,
          volume: volume,
          comicSeries: series,
          comicNumber: number,
          comicManga: comicManga,
          comicInspected: comicInspected,
          epubSeries: epubSeries,
          epubSeriesComplete: epubSeriesComplete,
          genreStrings: genreStrings,
          genres: genres,
          catalogGenres: catalogGenres,
          catalogSeries: catalogSeries,
          otherGenres: otherGenres,
        );
    final seriesOnly = withEvidence(comicSeries, null);
    if (fits(seriesOnly)) return seriesOnly;
    final numberOnly = withEvidence(null, comicNumber);
    return fits(numberOnly) ? numberOnly : withEvidence(null, null);
  }

  /// The file's own genre metadata (RFD 25), as [genreStrings] keeps it, or
  /// null when the file was read before genre metadata was kept.
  final List<GenreString>? genreStrings;

  /// The taxonomy values [genreStrings] map to, or null until they are
  /// mapped.
  final FileGenres? genres;

  /// The genres, audiences and form the acquisition catalog gives this
  /// book's work (RFD 25), or null when no catalog work is known.
  final CatalogGenres? catalogGenres;

  /// These facts with [catalog] as the catalog's assertion, in its own room
  /// beside the file's facts (see [fitsWhole]). An assertion too large for
  /// that room drops the old one, so an obsolete audience never stays. Null
  /// only when the file's facts do not fit even then.
  PublicationMetadata? withCatalogGenres(CatalogGenres? catalog) {
    for (final candidate in [_withCatalog(catalog), _withCatalog(null)]) {
      if (candidate.fitsWhole) return candidate;
      if (candidate.epubSeries case final series? when candidate._fits) {
        return candidate.withEpubSeries(series);
      }
    }
    return null;
  }

  /// The series the acquisition catalog gives this book's work (RFD 24), as
  /// the installed catalog has them, or null when no catalog work with
  /// series is known.
  final CatalogSeries? catalogSeries;

  /// These facts with [series] as the catalog's series assertion, in a room
  /// of its own like the catalog's genres: series are kept in order up to
  /// the first that does not fit. Null only when the file's facts do not
  /// fit.
  PublicationMetadata? withCatalogSeries(CatalogSeries? series) {
    final kept = <CatalogSeriesEntry>[];
    if (series != null) {
      var bytes = utf8
          .encode(
            jsonEncode(_catalogSeriesJson((bookId: series.bookId, series: []))),
          )
          .length;
      for (final entry in series.series) {
        final size =
            utf8.encode(jsonEncode(_catalogSeriesEntryJson(entry))).length +
            (kept.isEmpty ? 0 : 1);
        if (bytes + size > _maxCatalogBytes) break;
        bytes += size;
        kept.add(entry);
      }
    }
    final candidate = _withSeriesSnapshot(
      kept.isEmpty ? null : (bookId: series!.bookId, series: kept),
    );
    return candidate.fitsWhole ? candidate : null;
  }

  /// These facts with the catalog's assertions [other] holds, genres and
  /// series, when it holds any: a file read again keeps what the catalog
  /// said about the same content.
  PublicationMetadata withCatalogOf(PublicationMetadata other) {
    var result = this;
    if (other.catalogGenres case final genres?) {
      result = result.withCatalogGenres(genres) ?? result;
    }
    if (other.catalogSeries case final series?) {
      result = result.withCatalogSeries(series) ?? result;
    }
    return result;
  }

  PublicationMetadata _withSeriesSnapshot(CatalogSeries? series) =>
      PublicationMetadata(
        title: title,
        contributors: contributors,
        identifiers: identifiers,
        language: language,
        edition: edition,
        volume: volume,
        comicSeries: comicSeries,
        comicNumber: comicNumber,
        comicManga: comicManga,
        comicInspected: comicInspected,
        epubSeries: epubSeries,
        epubSeriesComplete: epubSeriesComplete,
        genreStrings: genreStrings,
        genres: genres,
        catalogGenres: catalogGenres,
        catalogSeries: series,
        otherGenres: otherGenres,
      );

  PublicationMetadata _withCatalog(CatalogGenres? catalog) =>
      PublicationMetadata(
        title: title,
        contributors: contributors,
        identifiers: identifiers,
        language: language,
        edition: edition,
        volume: volume,
        comicSeries: comicSeries,
        comicNumber: comicNumber,
        comicManga: comicManga,
        comicInspected: comicInspected,
        epubSeries: epubSeries,
        epubSeriesComplete: epubSeriesComplete,
        genreStrings: genreStrings,
        genres: genres,
        catalogGenres: catalog,
        catalogSeries: catalogSeries,
        otherGenres: otherGenres,
      );

  /// Genre assertions from sources other than the file and the catalog,
  /// kept as stored.
  final List<Object?> otherGenres;

  /// These facts with [strings] and the values [assign] maps them to, as the
  /// file's genre metadata. When the result would exceed the stored limit,
  /// strings are dropped from the end and the rest mapped again; when none
  /// fit, the facts keep an empty list and no file assertion, so the file
  /// is not read again for them, or, when even that does not fit, no genre
  /// metadata of the file at all. A string that marks the file adult is
  /// kept ahead of the strings after it, so a lack of room never shows a
  /// book that should be hidden.
  PublicationMetadata withFileGenres(
    List<GenreString> strings,
    FileGenres Function(List<GenreString> strings) assign,
  ) {
    bool adult(List<GenreString> kept) => assign(kept).ids.contains('adult');
    final reserved = adult(strings)
        ? strings.indexWhere((string) => adult([string]))
        : -1;
    for (var length = strings.length; length >= 0; length--) {
      final kept = reserved < length
          ? strings.sublist(0, length)
          : [...strings.sublist(0, length), strings[reserved]];
      final candidate = _withGenres(kept, assign(kept));
      if (candidate._fits) return candidate;
    }
    final empty = _withGenres(const [], null);
    return empty._fits ? empty : _withGenres(null, null);
  }

  /// Remap already stored strings without fitting away any publication facts.
  PublicationMetadata? remapFileGenres(
    FileGenres Function(List<GenreString> strings) assign,
  ) {
    final strings = genreStrings;
    if (strings == null) return null;
    final candidate = _withGenres(strings, assign(strings));
    return candidate.fitsWhole ? candidate : null;
  }

  PublicationMetadata _withGenres(
    List<GenreString>? genreStrings,
    FileGenres? genres,
  ) => PublicationMetadata(
    title: title,
    contributors: contributors,
    identifiers: identifiers,
    language: language,
    edition: edition,
    volume: volume,
    comicSeries: comicSeries,
    comicNumber: comicNumber,
    comicManga: comicManga,
    comicInspected: comicInspected,
    epubSeries: epubSeries,
    epubSeriesComplete: epubSeriesComplete,
    genreStrings: genreStrings,
    genres: genres,
    catalogGenres: catalogGenres,
    catalogSeries: catalogSeries,
    otherGenres: otherGenres,
  );

  PublicationMetadata _withSeries(
    List<EpubSeriesAssertion>? series, {
    bool complete = false,
  }) => PublicationMetadata(
    title: title,
    contributors: contributors,
    identifiers: identifiers,
    language: language,
    edition: edition,
    volume: volume,
    comicSeries: comicSeries,
    comicNumber: comicNumber,
    comicManga: comicManga,
    comicInspected: comicInspected,
    epubSeries: series,
    epubSeriesComplete: complete,
    genreStrings: genreStrings,
    genres: genres,
    catalogGenres: catalogGenres,
    catalogSeries: catalogSeries,
    otherGenres: otherGenres,
  );

  /// Whether these facts fit the stored limit, leaving out EPUB series: genre
  /// evidence is fitted first, so a series never crowds out a string that
  /// marks the book adult; [encode] fits series into what is left.
  bool get _fits => _withSeries(null).fitsWhole;

  /// Whether the library can store these facts without dropping any of them.
  /// The catalog's genre and series assertions each have their own allowance
  /// beside the file's facts, so a catalog audience never crowds out file
  /// facts or is lost to them, or to the catalog's series.
  bool get fitsWhole =>
      utf8.encode(_json(catalog: false)).length <= _maxEncodedBytes &&
      (catalogGenres == null ||
          utf8.encode(jsonEncode(_catalogJson(catalogGenres!))).length <=
              _maxCatalogBytes) &&
      (catalogSeries == null ||
          utf8.encode(jsonEncode(_catalogSeriesJson(catalogSeries!))).length <=
              _maxCatalogBytes);

  /// Backfill all series assertions or leave the existing record pending.
  PublicationMetadata? withWholeEpubSeries(List<EpubSeriesAssertion> series) {
    final candidate = _withSeries(series, complete: true);
    return candidate.fitsWhole ? candidate : null;
  }

  /// Add whole EPUB assertions in order without displacing existing facts.
  /// If none fit, leave the series unknown rather than recording no series.
  PublicationMetadata withEpubSeries(List<EpubSeriesAssertion> series) {
    if (epubSeriesComplete) {
      final complete = withWholeEpubSeries(series);
      if (complete != null) return complete;
    }
    // If the marker alone exceeds the limit, keep all assertions pending.
    for (var kept = series.length; kept >= 0; kept--) {
      if (kept == 0 && series.isNotEmpty) break;
      final candidate = _withSeries(series.sublist(0, kept));
      if (candidate.fitsWhole) return candidate;
    }
    return _withSeries(null);
  }

  String _json({bool catalog = true}) => jsonEncode({
    'title': title,
    'contributors': contributors,
    'identifiers': identifiers,
    'language': language,
    'edition': edition,
    'volume': volume,
    if (comicSeries != null) 'comic_series': comicSeries,
    if (comicNumber != null) 'comic_number': comicNumber,
    if (comicManga != null) 'comic_manga': comicManga,
    if (comicInspected) 'comic_inspected': true,
    if (epubSeries case final series?)
      'epub_series': [
        for (final s in series)
          {
            'source': s.source.name,
            'name': s.name,
            if (s.position != null) 'position': s.position,
            if (s.identifier != null) 'identifier': s.identifier,
          },
      ],
    if (epubSeries != null && epubSeriesComplete) 'epub_series_complete': true,
    if (genreStrings case final strings?)
      'genre_strings': [
        for (final s in strings) {'field': s.field.name, 'value': s.value},
      ],
    if (catalogSeries case final series? when catalog)
      'catalog_series': _catalogSeriesJson(series),
    if (genres != null ||
        (catalog && catalogGenres != null) ||
        otherGenres.isNotEmpty)
      'genres': [
        ...otherGenres,
        if (catalogGenres case final genres? when catalog) _catalogJson(genres),
        if (genres case final genres?)
          {
            'source': 'file',
            'taxonomy_version': genres.taxonomyVersion,
            'aliases': genres.aliases,
            'ids': genres.ids,
          },
      ],
  });

  static Map<String, Object?> _catalogJson(CatalogGenres catalog) => {
    'source': 'catalog',
    'taxonomy_version': catalogTaxonomyVersion,
    'book_id': catalog.bookId,
    'ids': catalog.ids,
    'kinds': catalog.kinds,
    'primary': ?catalog.primary,
  };

  static Map<String, Object?> _catalogSeriesJson(CatalogSeries series) => {
    'book_id': series.bookId,
    'series': [for (final s in series.series) _catalogSeriesEntryJson(s)],
  };

  static Map<String, Object?> _catalogSeriesEntryJson(CatalogSeriesEntry s) => {
    'name': s.name,
    'position': ?s.position,
  };

  /// The most catalog series one book can keep: each takes at least 13
  /// bytes of its allowance.
  static const maxCatalogSeries = _maxCatalogBytes ~/ 13;

  /// The JSON the library stores. Unmapped genre strings, as a source
  /// preview or an import without a table keeps them, are dropped from the
  /// end until it fits; only facts too large on their own are refused.
  String encode() {
    var fitted = this;
    final strings = genreStrings;
    if (genres == null && strings != null && !_fits) {
      fitted = _withGenres(null, null);
      for (var length = strings.length - 1; length >= 0; length--) {
        final candidate = _withGenres(strings.sublist(0, length), null);
        if (candidate._fits) {
          fitted = candidate;
          break;
        }
      }
    }
    if (fitted.epubSeries case final series?) {
      fitted = fitted.withEpubSeries(series);
    }
    final encoded = fitted._json();
    if (!fitted.fitsWhole) {
      throw const CoreException.limitExceeded(
        'Publication metadata is too large.',
      );
    }
    return encoded;
  }

  static const _maxEncodedBytes = 16384;

  /// The most the catalog's assertion takes beyond [_maxEncodedBytes].
  static const _maxCatalogBytes = 4096;

  static PublicationMetadata decode(String? encoded) {
    if (encoded == null) return const PublicationMetadata();
    final value = jsonDecode(encoded) as Map<String, dynamic>;
    final assertions = (value['genres'] as List?) ?? const [];
    return PublicationMetadata(
      title: value['title'] as String?,
      contributors: (value['contributors'] as List).cast<String>(),
      identifiers: (value['identifiers'] as List).cast<String>(),
      language: value['language'] as String?,
      edition: value['edition'] as String?,
      volume: value['volume'] as String?,
      comicSeries: value['comic_series'] as String?,
      comicNumber: value['comic_number'] as String?,
      comicManga: value['comic_manga'] as bool?,
      comicInspected: value['comic_inspected'] == true,
      epubSeries: switch (value['epub_series']) {
        final List series => [
          for (final s in series)
            if (EpubSeriesSource.values.asNameMap()[s['source']]
                case final source?)
              (
                source: source,
                name: s['name'] as String,
                position: s['position'] as String?,
                identifier: s['identifier'] as String?,
              ),
        ],
        _ => null,
      },
      epubSeriesComplete: value['epub_series_complete'] == true,
      genreStrings: switch (value['genre_strings']) {
        final List strings => [
          for (final s in strings)
            if (GenreField.values.asNameMap()[s['field']] case final field?)
              (field: field, value: s['value'] as String),
        ],
        _ => null,
      },
      genres: [
        for (final g in assertions)
          if (g is Map && g['source'] == 'file')
            (
              taxonomyVersion: g['taxonomy_version'] as int,
              aliases: g['aliases'] as String,
              ids: (g['ids'] as List).cast<String>(),
            ),
      ].firstOrNull,
      catalogGenres: assertions.map(storedCatalogGenres).nonNulls.firstOrNull,
      catalogSeries: switch (value['catalog_series']) {
        {'book_id': final String bookId, 'series': final List series} => (
          bookId: bookId,
          series: [
            for (final s in series)
              if (s case {
                'name': final String name,
              } when s['position'] is int? && name.trim().isNotEmpty)
                (name: name, position: s['position'] as int?),
          ],
        ),
        _ => null,
      },
      otherGenres: [
        for (final g in assertions)
          if ((g is! Map || g['source'] != 'file') &&
              storedCatalogGenres(g) == null)
            g,
      ],
    );
  }
}

/// A stored catalog genre assertion, or null for anything else, such as an
/// assertion in a shape this version does not know, which is kept as is.
CatalogGenres? storedCatalogGenres(Object? stored) => switch (stored) {
  {
    'source': 'catalog',
    'taxonomy_version': catalogTaxonomyVersion,
    'book_id': final String bookId,
    'ids': final List ids,
    'kinds': final List kinds,
  }
      when ids.length == kinds.length &&
          ids.every((id) => id is String) &&
          kinds.every((kind) => kind is String) &&
          switch ((stored as Map)['primary']) {
            null => true,
            final String primary => ids.contains(primary),
            _ => false,
          } =>
    (
      bookId: bookId,
      ids: ids.cast<String>(),
      kinds: kinds.cast<String>(),
      primary: (stored as Map)['primary'] as String?,
    ),
  _ => null,
};

/// One series an EPUB's own metadata names (RFD 24): its source, the name,
/// and the raw position and identifier, unparsed.
typedef EpubSeriesAssertion = ({
  EpubSeriesSource source,
  String name,
  String? position,
  String? identifier,
});

/// A book's stored publication facts; a record from before they were kept
/// stands for its title and author.
PublicationMetadata publicationOf(String? encoded, Book book) =>
    encoded == null && book.author != null
    ? PublicationMetadata(title: book.title, contributors: [book.author!])
    : PublicationMetadata.decode(encoded);

/// Where a genre metadata string came from; each field is looked up in the
/// alias table by its own rule (RFD 25).
enum GenreField { genre, tags, subject, ageRating }

typedef GenreString = ({GenreField field, String value});

/// Taxonomy IDs mapped from a file's genre strings through the alias table
/// whose hash is [aliases]: genres first, the primary first, then
/// audiences, then the form (RFD 25).
typedef FileGenres = ({int taxonomyVersion, String aliases, List<String> ids});

/// The values a catalog work has (RFD 25), as the catalog published them:
/// genres first, the [primary] first when it names one, then audiences,
/// then the form. [kinds]
/// gives each value's kind, `genre`, `audience` or `form`, in step with
/// [ids], so a value the bundled taxonomy does not know yet still counts
/// for its kind. [bookId] is the catalog work.
typedef CatalogGenres = ({
  String bookId,
  List<String> ids,
  List<String> kinds,

  /// The genre the catalog names primary, or null when it names none.
  String? primary,
});

/// One series a catalog work belongs to (RFD 24), and its position when the
/// catalog gives one.
typedef CatalogSeriesEntry = ({String name, int? position});

/// The series catalog work [bookId] belongs to (RFD 24).
typedef CatalogSeries = ({String bookId, List<CatalogSeriesEntry> series});

/// What the installed catalog says about one matched work: its genres
/// (RFD 25), null when it has none, and its series (RFD 24), null when it
/// has none.
typedef CatalogWork = ({CatalogGenres? genres, CatalogSeries? series});

/// The taxonomy version (RFD 25) a profile-1 catalog's values are in, which
/// a stored catalog assertion records.
const catalogTaxonomyVersion = 1;

/// Most genre strings a book keeps.
const maxGenreStrings = 32;

/// Longest genre string a book keeps, in characters.
const maxGenreStringLength = 64;

/// The genre strings of a file, in RFD 25's reading order: ComicInfo `Genre`
/// and `Tags` split on `,` and `、`, then each `dc:subject` and the
/// `AgeRating` whole. Empty and repeated parts and parts longer than
/// [maxGenreStringLength] are dropped; at most [maxGenreStrings] are kept.
List<GenreString> genreStrings({
  String? genre,
  String? tags,
  List<String> subjects = const [],
  String? ageRating,
}) {
  final result = <GenreString>[];
  final seen = <(GenreField, String)>{};
  void add(GenreField field, String raw) {
    final value = raw.trim();
    if (value.isEmpty ||
        value.runes.length > maxGenreStringLength ||
        result.length == maxGenreStrings ||
        !seen.add((field, value))) {
      return;
    }
    result.add((field: field, value: value));
  }

  for (final part in (genre ?? '').split(RegExp('[,、]'))) {
    add(GenreField.genre, part);
  }
  for (final part in (tags ?? '').split(RegExp('[,、]'))) {
    add(GenreField.tags, part);
  }
  for (final subject in subjects) {
    add(GenreField.subject, subject);
  }
  if (ageRating != null) add(GenreField.ageRating, ageRating);
  return List.unmodifiable(result);
}

/// Canonical publication ISBN-13, including checked ISBN-10 equivalents.
/// An arbitrary numeric identifier is not an ISBN unless its checksum agrees.
String? publicationIsbn(String value) {
  var digits = value
      .replaceFirst(RegExp(r'^(urn:isbn:|isbn[: ]*)', caseSensitive: false), '')
      .replaceAll(RegExp(r'[-\s]'), '')
      .toUpperCase();
  if (RegExp(r'^\d{9}[\dX]$').hasMatch(digits)) {
    var sum = 0;
    for (var i = 0; i < 10; i++) {
      sum += (10 - i) * (digits[i] == 'X' ? 10 : int.parse(digits[i]));
    }
    if (sum % 11 != 0) return null;
    digits = '978${digits.substring(0, 9)}';
    var check = 0;
    for (var i = 0; i < 12; i++) {
      check += int.parse(digits[i]) * (i.isEven ? 1 : 3);
    }
    return '$digits${(10 - check % 10) % 10}';
  }
  if (!RegExp(r'^97[89]\d{10}$').hasMatch(digits)) return null;
  var sum = 0;
  for (var i = 0; i < 13; i++) {
    sum += int.parse(digits[i]) * (i.isEven ? 1 : 3);
  }
  return sum % 10 == 0 ? digits : null;
}

String _normalized(String value) => caseFold(normalizeQuoteV1(value))
    .replaceAll(RegExp('[’‘]'), "'")
    .replaceAll(RegExp('[“”]'), '"')
    .replaceAll(RegExp('[‐‑–—]'), '-');

String sourceEditionKey(BookLocator locator, int? size, String? revision) =>
    'source:${jsonEncode([locator.locationId, locator.key, size, revision])}';
String contentEditionKey(String hash) => 'hash:$hash';

/// The file a [sourceEditionKey] names by its listing, or null for a key
/// that names content.
BookLocator? sourceEditionLocator(String key) {
  if (!key.startsWith('source:')) return null;
  final [location, locator, ...] =
      jsonDecode(key.substring('source:'.length)) as List;
  return (locationId: location as String, key: locator as String);
}

/// One distinct file. Equal verified hashes have one member and many locations.
final class EditionFile {
  const EditionFile({
    required this.key,
    required this.title,
    required this.author,
    required this.format,
    required this.name,
    required this.source,
    required this.size,
    required this.hasCover,
    required this.publication,
    this.book,
    this.locator,
    this.unavailable = false,
    this.locations = const [],
    this.folderName,
    this.protection = BookProtection.none,
    this.digest,
  });

  final BookProtection protection;

  /// An unopened file's provider-verified or read SHA-256, when known.
  final String? digest;

  /// The content this file is known by, which the reader's genre
  /// corrections (RFD 25) are kept under: an opened book's hash, else a
  /// verified digest; null while neither is known.
  String? get contentHash =>
      book?.contentHash ??
      (key.startsWith('hash:') ? key.substring('hash:'.length) : digest);
  final String key;
  final String title;
  final String? author;
  final BookFormat format;
  final String name;
  final String source;
  final int? size;
  final bool hasCover;
  final PublicationMetadata publication;
  final Book? book;
  final BookLocator? locator;
  final bool unavailable;
  final List<({String label, String key, bool unavailable})> locations;
  final String? folderName;
}

enum EditionMatchEvidence { title, filename, folder, isbn, metadataConflict }

final class BookEdition {
  const BookEdition(
    this.id,
    this.files, {
    this.preferredKey,
    this.possibleMatches = const {},
  });
  final String id;
  final List<EditionFile> files;
  final String? preferredKey;
  final Map<String, Set<EditionMatchEvidence>> possibleMatches;

  EditionFile get displayFile =>
      files.reduce((a, b) => _quality(a) >= _quality(b) ? a : b);
  EditionFile get coverFile =>
      files.where((file) => file.hasCover).firstOrNull ?? displayFile;
  EditionFile? get preferred =>
      files.where((file) => file.key == preferredKey).firstOrNull;
  Set<BookFormat> get formats => {for (final file in files) file.format};

  /// The file whose lock and progress appear on the shelf card.
  EditionFile get readingFile {
    if (preferred case final file?) return file;
    var selected = displayFile;
    for (final candidate in files) {
      if (candidate.book != null &&
          (selected.book == null ||
              (candidate.book!.lastRead ?? '').compareTo(
                    selected.book!.lastRead ?? '',
                  ) >
                  0)) {
        selected = candidate;
      }
    }
    return selected;
  }

  /// Manual confirmation can fill missing facts, never override known conflicts.
  bool canGroupWith(BookEdition other) =>
      id != other.id &&
      !files.any((a) => other.files.any((b) => _conflicts(a, b)));

  static int _quality(EditionFile file) =>
      (file.hasCover ? 4 : 0) +
      (file.publication.title != null ? 8 : 0) +
      (_bookFilename(file) ? 2 : 0) +
      (_bookFolder(file) ? 1 : 0) +
      (file.author != null ? 1 : 0);
}

/// The whole numbers missing between a shelf's numbered members, as
/// [ranges] of first and last missing number, at most [seriesGapRanges] of
/// them, and how many numbers are [missing] in all.
final class SeriesGaps {
  const SeriesGaps(this.ranges, this.missing);

  final List<(BigInt, BigInt)> ranges;
  final BigInt missing;

  /// How many numbers [ranges] names.
  BigInt get named =>
      ranges.fold(BigInt.zero, (sum, r) => sum + r.$2 - r.$1 + BigInt.one);

  /// Whether more numbers are missing than [ranges] names.
  bool get truncated => missing > named;
}

/// The most gap ranges one shelf names.
const seriesGapRanges = 8;

/// When the New files (RFD 29) listed by one connection arrived, by their
/// added times to the minute, for the line above the New shelf.
final class NewArrivals {
  const NewArrivals(
    this.location,
    this.times, {
    required this.first,
    required this.complete,
  });

  /// The connection's location id.
  final String location;

  /// The distinct added minutes, in UTC, newest first; at most
  /// [newArrivalTimes]. Empty when no New file has an added time.
  final List<DateTime> times;

  /// The earliest added minute, in UTC; null when [times] is empty.
  final DateTime? first;

  /// Whether [times] holds every distinct added minute.
  final bool complete;
}

/// The most distinct added minutes [NewArrivals] lists for one connection.
const newArrivalTimes = 8;

final class EditionPage {
  const EditionPage(
    this.editions, {
    required this.hasMore,
    required this.bookCount,
    this.snapshot,
    this.series = const {},
    this.chapterPositions = const {},
    this.chapterUnits = const {},
    this.chapterAlternatives = const {},
    this.seriesGaps = const {},
    this.seriesCandidates = const [],
    this.listings = const {},
    this.activeSeries,
    this.collectionSort,
    this.seriesLines = const {},
    this.newCards = const {},
    this.newCount,
    this.newMatching,
    this.newArrivals = const [],
  });
  final List<BookEdition> editions;
  final bool hasMore;
  final int bookCount;

  /// How many New books (RFD 29) each card on this page shows, by its
  /// edition id: one for a New book, and for a series card the New books it
  /// folds. Cards with none are absent.
  final Map<String, int> newCards;

  /// How many cards in the library are New (RFD 29), counted before series
  /// fold and before any format, text or New filter, on a shelf's first
  /// page; null on later pages and collection pages.
  final int? newCount;

  /// How many cards the New shelf lists under its format or text filter, on
  /// its first page; null without the New filter or without another filter.
  final int? newMatching;

  /// When the library's New files arrived, by connection, latest arrival
  /// first, on the New shelf's first page; empty on other pages. Hidden
  /// adult books' files are left out, as their cards are.
  final List<NewArrivals> newArrivals;

  /// Series cards keyed by their representative edition. Only that edition,
  /// not its sibling chapters, is included in [editions].
  final Map<String, SeriesSummary> series;

  /// On a series page, each listed card's position there: one value, or
  /// every distinct value its files give where they differ (RFD 24), in
  /// order. Values the files spell differently but number alike are one; a
  /// value given in two units, such as Book 2 and Chapter 2, is two.
  final Map<String, List<String>> chapterPositions;

  /// In a manga series, each card whose values count in different units,
  /// such as Book 2 and Chapter 2 (RFD 24): those values with their units,
  /// in the order of [chapterPositions], as _Edit series_ names them. Such a
  /// card stands with Other.
  final Map<String, List<SeriesPosition>> chapterAlternatives;

  /// In a manga series, the shelf each listed edition stands on (RFD 24):
  /// pages list Volumes, then Chapters, then Other. Empty in every
  /// other series, whose positions are _Book N_.
  final Map<String, SeriesUnit> chapterUnits;

  /// In a manga series, the gaps each shelf names (RFD 24), on the series'
  /// first page: whole numbers missing between the shelf's numbered
  /// members, none before the first or after the last. No gap is named
  /// among the chapters when the series has volumes, as a missing chapter
  /// may be inside one. Empty in every other series and on later pages.
  final Map<SeriesUnit, SeriesGaps> seriesGaps;

  /// Creator-less ComicInfo series the reader may accept, on the first
  /// unfiltered page of All books when offers are requested, folded or not.
  /// Accepting one is [LibraryEditions.acceptSeries].
  final List<SeriesCandidate> seriesCandidates;

  /// How many listing scans each connection had when this page was read;
  /// [seriesFilesOf] binds the files it shows that are known only by their
  /// listing to it.
  final Map<String, int> listings;

  /// The open series a page of one series lists, as the shelf names it now;
  /// null on other pages and once it has no chapters.
  final SeriesSummary? activeSeries;

  /// The sort a collection's page was read in, read with it; null on other
  /// pages. Paging on under another sort would repeat and skip books.
  final CollectionSort? collectionSort;

  /// The series line of each book card listed outside a series page (RFD
  /// 24), keyed by edition: the series the book folds into, as
  /// [SeriesCorrections.seriesOf] names it. Books in no series, series
  /// cards and every book on a series page have none.
  final Map<String, SeriesLine> seriesLines;

  /// Opaque materialized-page generation within this library. Unrelated writes
  /// do not change it; callers must not combine different generations.
  final String? snapshot;
}

/// Builds membership from all candidates, then serves indexed pages. Decisions
/// and the selected file live in normalized tables, not a bounded preferences
/// blob. Originals, content hashes, positions and annotation documents are
/// never merged.
final class LibraryEditions {
  const LibraryEditions(this._store);
  final Store _store;

  /// Resolve one edition, or the edition containing an admitted book, on the
  /// worker. Reconcile the same permitted scope as paging before looking it up.
  /// Suggestions are computed for this edition, including hidden-member checks.
  Future<BookEdition?> find({
    String? id,
    int? bookId,
    required List<String> sourceLocations,
  }) {
    if ((id == null) == (bookId == null)) {
      throw const CoreException.invalidRequest('Select one edition or book.');
    }
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      final key =
          id ??
          db
              .select(
                '''SELECT m.edition_id FROM shelf_members m
        JOIN books b ON m.file_key = 'hash:' || b.content_hash WHERE b.id = ?''',
                [bookId],
              )
              .firstOrNull
              ?.columnAt(0);
      final payload =
          db
                  .select('SELECT payload FROM edition_pages WHERE id = ?', [
                    key,
                  ])
                  .firstOrNull
                  ?.columnAt(0)
              as String?;
      return payload == null
          ? null
          : _withPossibleMatches(db, _decodeEdition(payload));
    });
  }

  /// The local catalog for the searchable, explicit Group with… chooser.
  Future<List<BookEdition>> all({
    List<BookLocator>? sources,
    List<String>? sourceLocations,
    bool includePossibleMatches = true,
  }) {
    if ((sources == null) == (sourceLocations == null)) {
      throw const CoreException.invalidRequest('Invalid edition scope.');
    }
    final allowed = sources
        ?.map((s) => jsonEncode([s.locationId, s.key]))
        .toSet();
    return _store.transaction(
      (db) => List.unmodifiable(
        _snapshot(
          db,
          allowed ??
              {
                for (final source in LibraryLocations.catalogKeysInTransaction(
                  db,
                  sourceLocations!,
                ))
                  jsonEncode([source.locationId, source.key]),
              },
          includePossibleMatches: includePossibleMatches,
        ),
      ),
    );
  }

  /// Supply either an explicit file scope or connection IDs. Connection scopes
  /// resolve persisted visibility on the worker, without transferring all files.
  /// Shelves can omit suggestions and use [find] when an edition is opened.
  /// The default retains the detailed page contract for explicit callers.
  /// [offerSeries], which defaults to [groupSeries], lists series candidates
  /// on the first unfiltered page. [newOnly] lists only New books (RFD 29);
  /// while [groupSeries] is on, a series with New books keeps its card.
  Future<EditionPage> page({
    List<BookLocator>? sources,
    List<String>? sourceLocations,
    String query = '',
    BookFormat? format,
    LibrarySort sort = LibrarySort.recent,
    bool groupSeries = false,
    bool? offerSeries,
    String? seriesId,
    int limit = 50,
    int offset = 0,
    bool hideAdult = false,
    bool includePossibleMatches = true,
    List<String> offeredSeries = const [],
    bool newOnly = false,
  }) {
    if (limit < 1 ||
        limit > 500 ||
        offset < 0 ||
        offeredSeries.length > seriesCandidateLimit ||
        (sources == null) == (sourceLocations == null)) {
      throw const CoreException.invalidRequest('Invalid edition page.');
    }
    final allowed = sources
        ?.map((s) => jsonEncode([s.locationId, s.key]))
        .toSet();
    final locations = sourceLocations?.toSet().toList()?..sort();
    return _store.transaction(
      (db) => _indexedPage(
        db,
        allowed,
        locations,
        query,
        format,
        sort,
        limit,
        offset,
        hideAdult,
        includePossibleMatches,
        groupSeries: groupSeries,
        offerSeries: offerSeries ?? groupSeries,
        seriesId: seriesId,
        offeredSeries: offeredSeries,
        newOnly: newOnly,
      ),
    );
  }

  /// Merge series [identity] into [target]: its books, and books the reader
  /// placed in it, join [target], which keeps its name. Aliases are flattened
  /// so refreshes and later imports resolve directly to the chosen series. A
  /// series the reader named is folded into [target] and forgotten. Where
  /// both series hold a decision about one file, the later stands.
  Future<void> aliasSeries(String identity, String target) =>
      _store.transaction((db) {
        _reconcileShown(db);
        final source = _canonicalSeries(db, identity);
        final destination = _canonicalSeries(db, target);
        if (source == destination) return;
        for (final key in [source, destination]) {
          if (!_seriesExists(db, key) || _splitAway(db, key)) {
            throw const CoreException.notFound('Series not found.');
          }
        }
        // Runs of one name and creators merged by hand read Volume as the
        // collected volume, recorded by identity so a later merge of the
        // result elsewhere keeps the reading (RFD 24).
        final joined = _recordJoinedRuns(db, source, destination);
        db.execute('UPDATE series_aliases SET target = ? WHERE target = ?', [
          destination,
          source,
        ]);
        if (!_readerNamed(source)) {
          db.execute('INSERT INTO series_aliases VALUES (?, ?)', [
            source,
            destination,
          ]);
        }
        db.execute('DELETE FROM series_names WHERE id = ?', [source]);
        db.execute('DELETE FROM series_given_names WHERE series_id = ?', [
          source,
        ]);
        // A file's decisions about the merged series follow it to [target].
        db.execute(_copyDecisions(db, 'file_key', '?1', 'series_id = ?2'), [
          destination,
          source,
        ]);
        db.execute('DELETE FROM series_file_corrections WHERE series_id = ?', [
          source,
        ]);
        // A split's assignments to it follow it.
        db.execute(
          'UPDATE series_split_members SET series_id = ? WHERE series_id = ?',
          [destination, source],
        );
        _keepSeriesName(db, destination);
        _rederiveIdentities(db, joined);
        db.execute('UPDATE edition_page_state SET generation = generation + 1');
      });

  /// Group the books asserting candidate [identity] into one series. Their
  /// files and annotations are unchanged; later books asserting the same name
  /// and run without creators join it. Accepting an identity that already
  /// forms a series changes nothing.
  Future<void> acceptSeries(String identity) => _store.transaction((db) {
    final resolved = db.select(
      '''SELECT $_resolvedEvidence FROM series_evidence e
      LEFT JOIN series_aliases a USING (identity) WHERE e.identity = ? LIMIT 1''',
      [identity],
    );
    if (resolved.isEmpty) {
      throw const CoreException.notFound('Series not found.');
    }
    if (resolved.single.columnAt(0) == 1) return;
    db.execute(
      'INSERT INTO series_accepted VALUES (?, ?) ON CONFLICT DO NOTHING',
      [identity, DateTime.now().toUtc().toIso8601String()],
    );
    db.execute('UPDATE edition_page_state SET generation = generation + 1');
  });

  /// Undo [acceptSeries] or a series the reader named: its books return to
  /// the shelf as separate books, and an accepted series is offered again.
  /// Files and annotations are unchanged, and books the reader took out of
  /// an accepted series stay out of it. A series an alias joins stays grouped
  /// without the acceptance, so it is refused rather than reported ungrouped.
  Future<void> ungroupSeries(String identity) => _store.transaction((db) {
    // A split's series ends with the split.
    if (db.select('SELECT 1 FROM ($_splitMade) WHERE series_id = ?', [
      identity,
    ]).isNotEmpty) {
      throw const CoreException.conflict(seriesChangedMessage);
    }
    const unaliased = '''?1 NOT IN (SELECT identity FROM series_aliases)
      AND ?1 NOT IN (SELECT target FROM series_aliases)''';
    final table = _readerNamed(identity)
        ? 'series_names WHERE id'
        : 'series_accepted WHERE identity';
    db.execute('DELETE FROM $table = ?1 AND $unaliased', [identity]);
    if (db.updatedRows == 0) {
      throw const CoreException.notFound('Series not found.');
    }
    // The books the reader placed leave with the grouping.
    db.execute(
      '''DELETE FROM series_file_corrections WHERE series_id = ?
      AND (removed = 0 OR series_id GLOB 'manual:*')''',
      [identity],
    );
    _forgetIfEmpty(db, identity);
    db.execute('UPDATE edition_page_state SET generation = generation + 1');
  });

  Future<void> prefer(String editionId, String fileKey) =>
      _store.transaction((db) {
        if (db.select(
          'SELECT 1 FROM shelf_members WHERE edition_id = ? AND file_key = ?',
          [editionId, fileKey],
        ).isEmpty) {
          throw const CoreException.notFound(
            'The file is no longer in this edition.',
          );
        }
        db.execute('UPDATE shelf_editions SET preferred_key = ? WHERE id = ?', [
          fileKey,
          editionId,
        ]);
      });

  /// Explicit confirmation groups whole entries. The user's decision overrides
  /// missing metadata, but never an observed edition/language/volume conflict.
  Future<void> group(
    String from,
    String into, {
    required List<BookLocator> sources,
  }) {
    return _store.transaction((db) {
      // Visibility cannot shrink the membership this whole-entry edit moves.
      final entries = _snapshot(db, null, includePossibleMatches: false);
      final a = entries.where((e) => e.id == from).firstOrNull;
      final b = entries.where((e) => e.id == into).firstOrNull;
      if (a == null || b == null || a.id == b.id) {
        throw const CoreException.notFound(
          'Choose two different library entries.',
        );
      }
      final known = {
        for (final file in [...a.files, ...b.files]) file.key,
      };
      if (db
          .select(
            'SELECT file_key FROM shelf_members WHERE edition_id IN (?, ?)',
            [from, into],
          )
          .any((row) => !known.contains(row.columnAt(0)))) {
        throw const CoreException.invalidRequest(
          'Restore missing files to the library before grouping these entries.',
        );
      }
      if (!a.canGroupWith(b)) {
        throw const CoreException.invalidRequest(
          'These files describe different editions, languages or volumes.',
        );
      }
      checkAnnotationSnapshot(db, [
        for (final file in [...a.files, ...b.files])
          if (file.book case final book?) book.contentHash,
      ]);
      db.execute(
        'UPDATE shelf_members SET edition_id = ?, manual = 1 WHERE edition_id IN (?, ?)',
        [into, from, into],
      );
      final preferred = b.preferredKey ?? a.preferredKey;
      db.execute('UPDATE shelf_editions SET preferred_key = ? WHERE id = ?', [
        preferred,
        into,
      ]);
    });
  }

  /// Locks both sides against automatic regrouping. Notes keep their original
  /// owners; removing this relationship immediately stops sharing them.
  Future<void> separate(
    String editionId,
    String fileKey,
  ) => _store.transaction((db) {
    final rows = db.select(
      'SELECT file_key FROM shelf_members WHERE edition_id = ?',
      [editionId],
    );
    if (rows.length < 2 || !rows.any((r) => r.columnAt(0) == fileKey)) {
      throw const CoreException.notFound(
        'The file is no longer in this group.',
      );
    }
    final id = newUuid();
    db.execute('INSERT INTO shelf_editions(id) VALUES (?)', [id]);
    db.execute('UPDATE shelf_members SET manual = 1 WHERE edition_id = ?', [
      editionId,
    ]);
    db.execute('UPDATE shelf_members SET edition_id = ? WHERE file_key = ?', [
      id,
      fileKey,
    ]);
    db.execute(
      'UPDATE shelf_editions SET preferred_key = NULL WHERE id = ? AND preferred_key = ?',
      [editionId, fileKey],
    );
  });
}

// Normalize sort fields once while materializing an edition's read-model row.
final class _EditionSortKeys {
  _EditionSortKeys(this.edition);
  final BookEdition edition;
  late final EditionFile displayFile = edition.displayFile;
  late final String title = _normalized(displayFile.title);
  late final String author = _normalized(displayFile.author ?? '');
  late final String recent = edition.files
      .map((f) => f.book?.lastRead ?? f.book?.dateAdded ?? '')
      .fold('', (a, b) => a.compareTo(b) > 0 ? a : b);
}

List<BookEdition> _snapshot(
  Database db,
  Set<String>? allowed, {
  List<EditionFile>? componentFiles,
  Set<String>? componentIds,
  bool includePossibleMatches = true,
}) {
  final files = componentFiles ?? <EditionFile>[];
  if (componentFiles == null) {
    for (final row in db.select(
      'SELECT $bookColumns, publication_metadata, display_name, source_folder FROM books',
    )) {
      final book = bookFromRow(row);
      final locations = [
        for (final copy in db.select(
          '''SELECT l.label, b.locator_key, b.failure, l.removed
      FROM book_locators b JOIN library_locations l ON l.id = b.location_id
      WHERE b.content_hash = ? ORDER BY l.label, b.locator_key''',
          [book.contentHash],
        ))
          (
            label: copy.columnAt(0) as String,
            key: copy.columnAt(1) as String,
            unavailable: copy.columnAt(2) != null || copy.columnAt(3) == 1,
          ),
      ];
      files.add(
        EditionFile(
          key: contentEditionKey(book.contentHash),
          book: book,
          protection: book.protection,
          title: book.title,
          author: book.author,
          format: book.format,
          name:
              row['display_name'] as String? ??
              book.originalPath.replaceAll('\\', '/').split('/').last,
          source: locations.isEmpty ? 'On this device' : locations.first.label,
          size: book.fileSize,
          hasCover: book.hasCover,
          unavailable: book.locationFailure != null,
          locations: List.unmodifiable(locations),
          publication: publicationOf(
            row['publication_metadata'] as String?,
            book,
          ),
          folderName: row['source_folder'] as String?,
        ),
      );
    }
    files.addAll(_sourceFiles(db));
  }
  files.sort((a, b) => a.key.compareTo(b.key));
  final existing = {
    for (final row in db.select(
      '''SELECT file_key, edition_id, manual FROM shelf_members
      ${componentIds == null ? '' : 'WHERE edition_id IN (SELECT value FROM json_each(?))'}''',
      componentIds == null ? const [] : [jsonEncode(componentIds.toList())],
    ))
      row.columnAt(0) as String: (
        id: row.columnAt(1) as String,
        manual: row.columnAt(2) == 1,
      ),
  };
  final preferred = {
    for (final row in db.select(
      '''SELECT id, preferred_key FROM shelf_editions
      ${componentIds == null ? '' : 'WHERE id IN (SELECT value FROM json_each(?))'}''',
      componentIds == null ? const [] : [jsonEncode(componentIds.toList())],
    ))
      row.columnAt(0) as String: row.columnAt(1) as String?,
  };
  final known = {for (final file in files) file.key};
  final incomplete = {
    for (final member in existing.entries)
      if (!known.contains(member.key)) member.value.id,
  };
  bool anchored(EditionFile file) =>
      (existing[file.key]?.manual ?? false) ||
      incomplete.contains(existing[file.key]?.id);
  final groups = <String, List<EditionFile>>{};
  // Keep explicit choices and incomplete groups intact. Missing originals
  // still own annotations; inference may not silently split their members.
  for (final file in files.where(anchored)) {
    (groups[existing[file.key]!.id] ??= []).add(file);
  }
  final evidence = <String, Set<String>>{};
  for (final entry in groups.entries) {
    for (final file in entry.value) {
      for (final key in _evidence(file)) {
        (evidence[key] ??= {}).add(entry.key);
      }
    }
  }
  final insertGroup = db.prepare(
    'INSERT OR IGNORE INTO shelf_editions(id) VALUES (?)',
  );
  final assignMember = db.prepare(
    '''INSERT INTO shelf_members(file_key, edition_id)
    VALUES (?, ?) ON CONFLICT(file_key) DO UPDATE SET edition_id = excluded.edition_id
    WHERE edition_id != excluded.edition_id''',
  );
  try {
    for (final file in files.where((file) => !anchored(file))) {
      final keys = _evidence(file);
      final candidates = <String>[];
      for (final id in <String>{for (final key in keys) ...?evidence[key]}) {
        if (incomplete.contains(id) ||
            !groups[id]!.every((other) => _autoMatch(file, other))) {
          continue;
        }
        try {
          checkAnnotationSnapshot(db, [
            for (final member in [file, ...groups[id]!])
              if (member.book case final book?) book.contentHash,
          ]);
          candidates.add(id);
        } on CoreException catch (error) {
          if (error.kind != CoreErrorKind.limitExceeded &&
              error.kind != CoreErrorKind.unsupported) {
            rethrow;
          }
          // A matching edition must not make its existing notes unloadable,
          // nor join notes saved with a fingerprint this core does not read.
        }
      }
      // More than one compatible group is ambiguous, not a transitive bridge.
      var id = candidates.length == 1 ? candidates.single : null;
      if (id == null) {
        final old = existing[file.key]?.id;
        id = old != null && !groups.containsKey(old) ? old : newUuid();
        groups[id] = [];
        insertGroup.execute([id]);
      }
      groups[id]!.add(file);
      assignMember.execute([file.key, id]);
      for (final key in keys) {
        (evidence[key] ??= {}).add(id);
      }
    }
  } finally {
    insertGroup.close();
    assignMember.close();
  }
  final result = <BookEdition>[];
  for (final entry in groups.entries) {
    final selected =
        [
              preferred[entry.key],
              ...entry.value.map((f) => preferred[existing[f.key]?.id]),
            ]
            .whereType<String>()
            .where(
              (key) =>
                  entry.value.any((f) => f.key == key) ||
                  (!known.contains(key) && existing[key]?.id == entry.key),
            )
            .firstOrNull;
    if (selected != preferred[entry.key]) {
      db.execute('UPDATE shelf_editions SET preferred_key = ? WHERE id = ?', [
        selected,
        entry.key,
      ]);
    }
    result.add(
      BookEdition(
        entry.key,
        List.unmodifiable(entry.value),
        preferredKey: selected,
      ),
    );
  }
  // Inference and durable choices use the complete catalog. A caller's source
  // set controls only which unopened files are shown, never what an edit owns.
  final visible = [
    for (final edition in result)
      BookEdition(
        edition.id,
        List<EditionFile>.unmodifiable(
          edition.files.where(
            (file) =>
                file.book != null ||
                allowed == null ||
                allowed.contains(
                  jsonEncode([file.locator!.locationId, file.locator!.key]),
                ),
          ),
        ),
        preferredKey: edition.preferredKey,
      ),
  ].where((edition) => edition.files.isNotEmpty).toList();
  if (!includePossibleMatches) return visible;
  // Index candidate names too: weak evidence suggests, but never joins groups.
  final byId = {for (final edition in result) edition.id: edition};
  final candidateIndex = <String, Set<String>>{};
  for (final edition in visible) {
    for (final file in edition.files) {
      for (final key in _candidateKeys(file)) {
        (candidateIndex[key] ??= {}).add(edition.id);
      }
    }
  }
  // Reuse the indexed buckets instead of normalizing every filename again.
  // A bucket with one edition cannot suggest a different edition.
  final candidateBuckets = <String, List<Set<String>>>{};
  for (final bucket in candidateIndex.values) {
    if (bucket.length < 2) continue;
    for (final id in bucket) {
      (candidateBuckets[id] ??= []).add(bucket);
    }
  }
  return [
    for (final edition in visible)
      BookEdition(
        edition.id,
        edition.files,
        preferredKey: edition.preferredKey,
        possibleMatches: Map.unmodifiable({
          for (final id in {
            for (final bucket
                in candidateBuckets.remove(edition.id) ?? const <Set<String>>[])
              ...bucket,
          })
            if (!incomplete.contains(edition.id) &&
                !incomplete.contains(id) &&
                byId[edition.id]!.canGroupWith(byId[id]!) &&
                // An explicit separation must not keep asking to regroup.
                !(edition.files.every(
                      (f) => existing[f.key]?.manual ?? false,
                    ) &&
                    byId[id]!.files.every(
                      (f) => existing[f.key]?.manual ?? false,
                    )))
              id: Set.unmodifiable({
                for (final a in edition.files)
                  for (final b in byId[id]!.files) ..._matchEvidence(a, b),
              }),
        }),
      ),
  ];
}

List<String> _evidence(EditionFile file) {
  final p = file.publication;
  return [
    for (final id in p.identifiers.map(publicationIsbn).nonNulls) 'isbn:$id',
    if (p.title != null && _authorKey(p).isNotEmpty)
      'title:${jsonEncode([_titleKey(p.title!), _authorKey(p)])}',
  ];
}

const _editionPattern =
    r'\b(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|\d+(?:st|nd|rd|th)?)\s+(?:edition|editio|ed)\b\.?|第\s*\d+\s*版';

String? _edition(EditionFile file) {
  final value =
      file.publication.edition ??
      _qualifier('${file.title} ${file.name}', _editionPattern) ??
      _qualifier(file.folderName ?? '', _editionPattern);
  if (value == null) return null;
  final normalized = _normalized(value);
  final number = RegExp(r'\d+').firstMatch(normalized)?.group(0);
  if (number != null) return number.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  const ordinals = [
    'first',
    'second',
    'third',
    'fourth',
    'fifth',
    'sixth',
    'seventh',
    'eighth',
    'ninth',
    'tenth',
  ];
  final word = normalized.split(' ').first;
  final index = ordinals.indexOf(word);
  return index < 0 ? normalized : '${index + 1}';
}

String? _volume(EditionFile file) => file.publication.volume == null
    ? _qualifier(
        '${file.title} ${file.name} ${file.folderName ?? ''}',
        r'\b(?:volume|vol\.?|part)\s+[\divxlc]+\b|第\s*\d+\s*巻',
      )
    : _normalized(file.publication.volume!);
String? _qualifier(String text, String pattern) => RegExp(
  pattern,
  caseSensitive: false,
).firstMatch(_normalized(text.replaceAll('_', ' ')))?.group(0);

bool _conflicts(EditionFile a, EditionFile b) {
  bool different(String? a, String? b) =>
      a != null && b != null && _normalized(a) != _normalized(b);
  final status = r'\b(?:abridged|unabridged|draft|final|early access|meap)\b';
  return different(_edition(a), _edition(b)) ||
      different(_volume(a), _volume(b)) ||
      _differentComicIssues(a.publication, b.publication) ||
      different(_revision(a), _revision(b)) ||
      different(a.publication.language, b.publication.language) ||
      (_qualifier('${a.title} ${a.name}', status) !=
          _qualifier('${b.title} ${b.name}', status));
}

bool _autoMatch(EditionFile a, EditionFile b) {
  if (_conflicts(a, b)) return false;
  final leftTitle = a.publication.title;
  final rightTitle = b.publication.title;
  if (leftTitle != null &&
      rightTitle != null &&
      _titleKey(leftTitle) != _titleKey(rightTitle)) {
    return false;
  }
  final leftAuthors = _authorKey(a.publication);
  final rightAuthors = _authorKey(b.publication);
  if (leftAuthors.isNotEmpty &&
      rightAuthors.isNotEmpty &&
      leftAuthors != rightAuthors) {
    return false;
  }
  // Unknown edition/volume never stands in for an explicitly named one.
  if ((_edition(a) == null) != (_edition(b) == null) ||
      (_volume(a) == null) != (_volume(b) == null) ||
      (_revision(a) == null) != (_revision(b) == null)) {
    return false;
  }
  final isbns = a.publication.identifiers.map(publicationIsbn).nonNulls.toSet();
  if (b.publication.identifiers
      .map(publicationIsbn)
      .nonNulls
      .any(isbns.contains)) {
    return true;
  }
  if (leftTitle == null ||
      rightTitle == null ||
      leftAuthors.isEmpty ||
      rightAuthors.isEmpty) {
    return false;
  }
  // Publication facts remain sufficient. Missing facts need corroboration
  // from the export, not a title-only guess that could share the wrong notes.
  return (_edition(a) != null &&
          a.publication.language != null &&
          a.publication.language == b.publication.language) ||
      (_bookFilename(a) &&
          _bookFilename(b) &&
          _filenameKey(a) == _filenameKey(b)) ||
      (_bookFolder(a) &&
          _bookFolder(b) &&
          _titleKey(a.folderName!) == _titleKey(b.folderName!));
}

// Two bits per code point: unknown, retained, or separator. The lazy cache
// stays at 272 KiB per isolate regardless of the number of books. Ask this
// runtime's Unicode regex once per non-ASCII character, rather than pinning
// another Unicode table that could disagree with its letter/number classes.
final _wordCharacterClasses = Uint8List(0x110000 ~/ 4);
final _unicodeWordCharacter = RegExp(r'^[\p{L}\p{N}]$', unicode: true);

bool _isWordCharacter(int point) {
  if (point < 128) {
    return (point >= 65 && point <= 90) ||
        (point >= 97 && point <= 122) ||
        (point >= 48 && point <= 57) ||
        point == 46 ||
        point == 43 ||
        point == 35;
  }
  final index = point >> 2;
  final shift = (point & 3) * 2;
  var kind = (_wordCharacterClasses[index] >> shift) & 3;
  if (kind == 0) {
    kind = _unicodeWordCharacter.hasMatch(String.fromCharCode(point)) ? 1 : 2;
    _wordCharacterClasses[index] |= kind << shift;
  }
  return kind == 1;
}

String _replaceWordSeparators(String value) {
  StringBuffer? result;
  var copyFrom = 0;
  var inSeparator = false;
  for (var i = 0; i < value.length;) {
    final start = i;
    var point = value.codeUnitAt(i++);
    // Dart's Unicode regex treats NUL differently in one- and two-byte
    // strings. Preserve the original result for these unusual titles too.
    if (point == 0) {
      return value.replaceAll(RegExp(r'[^\p{L}\p{N}.+#]+', unicode: true), ' ');
    }
    if (point >= 0xd800 && point <= 0xdbff && i < value.length) {
      final low = value.codeUnitAt(i);
      if (low >= 0xdc00 && low <= 0xdfff) {
        point = 0x10000 + ((point - 0xd800) << 10) + low - 0xdc00;
        i++;
      }
    }
    if (_isWordCharacter(point)) {
      inSeparator = false;
      continue;
    }
    result ??= StringBuffer();
    if (!inSeparator) {
      result.write(value.substring(copyFrom, start));
      result.write(' ');
    }
    copyFrom = i;
    inSeparator = true;
  }
  if (result == null) return value;
  result.write(value.substring(copyFrom));
  return result.toString();
}

String _words(String value) {
  final normalized = _normalized(
    value,
  ).replaceAll('_', ' ').replaceAll(RegExp(r'(?<!\d)\.|\.(?!\d)'), ' ');
  return _replaceWordSeparators(normalized).trim();
}

String _titleKey(String value) => _words(
  value
      .replaceAll('_', ' ')
      .replaceAll(RegExp(_editionPattern, caseSensitive: false), ''),
).replaceAll(' ', '');

String _authorKey(PublicationMetadata publication) {
  final names =
      publication.contributors
          .map((name) {
            final parts = name.split(',').map(_words).toList();
            // Normalize a surname-first person, not an unordered bag of name tokens:
            // "Ann Lee, Bo Tan" must not equal "Ann Tan, Bo Lee".
            if (parts.length == 2 &&
                (parts.first.split(' ').length == 1 ||
                    parts.last.split(' ').length == 1)) {
              return '${parts.last} ${parts.first}';
            }
            // Coauthor separators may be missing; name order must still agree.
            return parts.join(' ');
          })
          .where((name) => name.isNotEmpty)
          .toList()
        ..sort();
  return names.join('\u0000');
}

String _filenameKey(EditionFile file) {
  var name = file.name
      .replaceFirst(RegExp(r'\.[^.]+$'), '')
      .replaceAll('_', ' ');
  final suffix = RegExp(
    r'\s*(?:\(\d+\)|\[from [^\]]+\])\s*$',
    caseSensitive: false,
  );
  while (suffix.hasMatch(name)) {
    name = name.replaceFirst(suffix, '');
  }
  // A duplicate may arrive before its unsuffixed original. Treat the export
  // suffix as cosmetic, but retain "Copy" when it belongs to the book's title.
  if (_titleKey(name) != _titleKey(file.publication.title ?? file.title)) {
    name = name.replaceFirst(
      RegExp(r'\s+(?:-\s+)?(?:copy|\(copy\))$', caseSensitive: false),
      '',
    );
  }
  final separator = name.lastIndexOf(' - ');
  if (separator > 0 &&
      _authorKey(
            PublicationMetadata(contributors: [name.substring(separator + 3)]),
          ) ==
          _authorKey(file.publication)) {
    name = name.substring(0, separator);
  }
  return _titleKey(name);
}

bool _bookFilename(EditionFile file) {
  final title = _titleKey(file.publication.title ?? file.title);
  final name = _filenameKey(file);
  final revision = _revision(file);
  return name == title || (revision != null && name == '$title$revision');
}

bool _bookFolder(EditionFile file) =>
    file.folderName != null &&
    _titleKey(file.folderName!) ==
        _titleKey(file.publication.title ?? file.title);

String? _revision(EditionFile file) => _qualifier(
  '${file.title} ${file.name} ${file.folderName ?? ''}',
  r'\b(?:v\d+(?:\.\d+)*|p\d+\.\d+)\b',
);

List<String> _candidateKeys(EditionFile file) => [
  'name:${_titleKey(file.publication.title ?? file.title)}',
  'name:${_filenameKey(file)}',
  if (_bookFolder(file)) 'name:${_titleKey(file.folderName!)}',
  for (final id in file.publication.identifiers.map(publicationIsbn).nonNulls)
    'isbn:$id',
];

Set<EditionMatchEvidence> _matchEvidence(EditionFile a, EditionFile b) {
  final result = <EditionMatchEvidence>{};
  if (_titleKey(a.publication.title ?? a.title) ==
      _titleKey(b.publication.title ?? b.title)) {
    result.add(EditionMatchEvidence.title);
  }
  if (_filenameKey(a) == _filenameKey(b)) {
    result.add(EditionMatchEvidence.filename);
  }
  if (_bookFolder(a) &&
      _bookFolder(b) &&
      _titleKey(a.folderName!) == _titleKey(b.folderName!)) {
    result.add(EditionMatchEvidence.folder);
  }
  final isbns = a.publication.identifiers.map(publicationIsbn).nonNulls.toSet();
  if (b.publication.identifiers
      .map(publicationIsbn)
      .nonNulls
      .any(isbns.contains)) {
    result.add(EditionMatchEvidence.isbn);
  }
  if ((a.publication.title != null &&
          b.publication.title != null &&
          _titleKey(a.publication.title!) != _titleKey(b.publication.title!)) ||
      (_authorKey(a.publication).isNotEmpty &&
          _authorKey(b.publication).isNotEmpty &&
          _authorKey(a.publication) != _authorKey(b.publication))) {
    result.add(EditionMatchEvidence.metadataConflict);
  }
  return result;
}

/// Transfer a preview membership and selection only after verified admission.
/// A changed source revision has a different key, so never inherits old notes.
/// Returns false when verified facts require keeping the content separate.
bool admitEditionFile(
  Database db,
  String sourceKey,
  String hash, {
  bool inheritPreview = true,
}) {
  // Only a verified revision proves these are the bytes the reader judged.
  if (inheritPreview) _adoptSourceCorrections(db, sourceKey, hash);
  if (db.select('SELECT 1 FROM shelf_members WHERE file_key = ?', [
    sourceKey,
  ]).isEmpty) {
    return true;
  }
  final entries = _snapshot(db, null, includePossibleMatches: false);
  final key = contentEditionKey(hash);
  final source = db.select(
    'SELECT edition_id, manual FROM shelf_members WHERE file_key = ?',
    [sourceKey],
  ).single;
  final target = db.select(
    'SELECT edition_id, manual FROM shelf_members WHERE file_key = ?',
    [key],
  ).firstOrNull;
  final sourceId = source.columnAt(0) as String;
  final targetId = target?.columnAt(0) as String?;
  final destination = entries
      .where((entry) => entry.id == sourceId)
      .firstOrNull;
  final verified = entries
      .expand((entry) => entry.files)
      .singleWhere((file) => file.key == key);
  final known = {
    for (final file in destination?.files ?? <EditionFile>[]) file.key,
  };
  if (destination == null ||
      (!inheritPreview &&
          (source.columnAt(1) == 1 || destination.files.length > 1)) ||
      destination.files.any((file) => _conflicts(verified, file)) ||
      db
          .select('SELECT file_key FROM shelf_members WHERE edition_id = ?', [
            sourceId,
          ])
          .any((row) => !known.contains(row.columnAt(0)))) {
    // A preview decision cannot override newly verified publication facts.
    // Keep the admitted content's independent membership and discard only
    // the provisional file, not the other members or their annotations.
    db.execute(
      'UPDATE shelf_editions SET preferred_key = NULL WHERE preferred_key = ?',
      [sourceKey],
    );
    db.execute('DELETE FROM shelf_members WHERE file_key = ?', [sourceKey]);
    return false;
  }
  if (source.columnAt(1) == 1 &&
      target?.columnAt(1) == 1 &&
      targetId != sourceId) {
    throw const CoreException.invalidRequest(
      'This file already belongs to another confirmed group. Separate it there first.',
    );
  }
  // Verified identical bytes have one membership. An explicit preview choice
  // wins over an inferred existing membership, but never combines both groups.
  final id = source.columnAt(1) == 1 ? sourceId : targetId ?? sourceId;
  db.execute(
    'INSERT OR IGNORE INTO shelf_members(file_key, edition_id, manual) VALUES (?, ?, ?)',
    [key, id, source.columnAt(1)],
  );
  if (id == sourceId && targetId != null && targetId != id) {
    db.execute(
      'UPDATE shelf_members SET edition_id = ?, manual = 1 WHERE file_key = ?',
      [id, key],
    );
    db.execute(
      'UPDATE shelf_editions SET preferred_key = NULL WHERE id = ? AND preferred_key = ?',
      [targetId, key],
    );
  }
  db.execute(
    'UPDATE shelf_editions SET preferred_key = ? WHERE id = ? AND preferred_key = ?',
    [key, id, sourceKey],
  );
  db.execute('DELETE FROM shelf_members WHERE file_key = ?', [sourceKey]);
  checkAnnotationSnapshot(db, [hash]);
  return true;
}
