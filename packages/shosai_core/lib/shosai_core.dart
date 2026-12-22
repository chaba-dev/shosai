/// Dart application core for the Shōsai reader.
///
/// Owns the SQLite store and the records kept in it. Replaced the Rust core
/// and its generated bridge in RFD 12 milestone M3.0; the package is independent
/// of Flutter widgets so its behaviour is tested with `dart test`.
library;

export 'src/annotations/annotation.dart';
export 'src/annotations/annotations.dart';
export 'src/annotations/quote.dart'
    hide
        NormalizationAllowance,
        forEachQuoteCluster,
        nfcCluster,
        normalizeQuoteText;
export 'src/annotations/resolution.dart'
    hide forEachBoundedGrapheme, resolveStoredAnchor;
export 'src/cancellation.dart';
export 'src/errors.dart';
export 'src/catalog/added_catalogs.dart';
export 'src/catalog/catalog_database.dart' show CatalogIdentity;
export 'src/genres/genre_aliases.dart';
export 'src/genres/genre_search.dart';
export 'src/library/book.dart';
export 'src/library/book_names.dart';
export 'src/library/editions.dart'
    hide
        admitEditionFile,
        adoptSeriesDigest,
        publicationOf,
        storedCatalogGenres,
        seriesListingScanned,
        seriesListingScans;
export 'src/library/fb2.dart';
export 'src/library/file_cache.dart';
export 'src/library/files.dart';
export 'src/library/folder_location.dart';
export 'src/library/inspection.dart';
export 'src/library/library.dart';
export 'src/library/library_settings.dart';
export 'src/library/location.dart';
export 'src/library/locations.dart';
export 'src/library/markdown_book.dart';
export 'src/library/mobi.dart';
export 'src/library/open_books.dart';
export 'src/library/plain_text.dart';
export 'src/preferences.dart';
export 'src/reading/bookmarks.dart';
export 'src/reading/reader_settings.dart';
export 'src/reading/reading_state.dart';
export 'src/search/case_fold.dart' show caseFold, caseFoldUnicodeVersion;
export 'src/search/library_search.dart' hide LibrarySearchRecords, SavedText;
export 'src/search/search.dart';
export 'src/store/schema.dart';
export 'src/store/store.dart';
export 'src/unit_text.dart';
export 'src/user_data_export.dart';
