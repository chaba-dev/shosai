/// Library records.
library;

import 'package:path/path.dart' as p;

import '../errors.dart';
import 'location.dart';

/// The catalog edition a book's bytes were downloaded from (RFD 25), and
/// the catalog work it belonged to then.
typedef CatalogAcquisition = ({
  String sourceId,
  String editionId,
  String bookId,
});

/// A file's opening requirement, never its password.
enum BookProtection { none, drm, password }

enum BookMediaKind { rasterPages, reflowable, archiveImages }

/// Formats the library admits. The enum name is the stable database key.
enum BookFormat {
  pdf('PDF', ['pdf'], 'com.adobe.pdf', BookMediaKind.rasterPages),
  epub('EPUB', ['epub'], 'org.idpf.epub-container', BookMediaKind.reflowable),
  cbz('CBZ', ['cbz'], 'dev.shosai.cbz', BookMediaKind.archiveImages),
  cbr('CBR', ['cbr'], 'dev.shosai.cbr', BookMediaKind.archiveImages),
  fb2('FB2', ['fb2'], 'dev.shosai.fb2', BookMediaKind.reflowable),
  txt('TXT', ['txt'], 'public.plain-text', BookMediaKind.reflowable),
  markdown(
    'Markdown',
    ['md', 'markdown'],
    'dev.shosai.markdown',
    BookMediaKind.reflowable,
  );

  const BookFormat(
    this.displayName,
    this.extensions,
    this.iosTypeIdentifier,
    this.mediaKind,
  );

  final String displayName;
  final List<String> extensions;
  final String iosTypeIdentifier;
  final BookMediaKind mediaKind;

  bool get fixedPages => mediaKind != BookMediaKind.reflowable;
  bool get hasText => !isComic;
  bool get isComic => mediaKind == BookMediaKind.archiveImages;

  static final supportedExtensions = List<String>.unmodifiable(
    values.expand((format) => format.extensions),
  );

  static final iosTypeIdentifiers = List<String>.unmodifiable(
    values.map((format) => format.iosTypeIdentifier),
  );

  /// The shelf leads with EPUB, then shows other formats in registry order.
  static final shelfOrder = List<BookFormat>.unmodifiable([
    epub,
    ...values.where((format) => format != epub),
  ]);

  static final _byExtension = {
    for (final format in values)
      for (final extension in format.extensions) extension: format,
  };

  /// The format for a file extension (without the dot), ignoring case.
  static BookFormat? fromExtension(String extension) =>
      _byExtension[extension.toLowerCase()];

  /// Select by the filename only; this does not open or probe the file.
  static BookFormat? fromPath(String path) {
    final extension = p.extension(path);
    return extension.isEmpty ? null : fromExtension(extension.substring(1));
  }

  static BookFormat fromDatabase(String value) {
    for (final format in values) {
      if (format.name == value) return format;
    }
    throw CoreException.malformed('Unknown stored book format "$value".');
  }
}

/// Where the library expects a book's bytes to live.
enum StorageKind {
  /// The person's own file, left where it was.
  referenced,

  /// A private copy in the managed library directory, named by its content.
  managed;

  static StorageKind fromDatabase(String value) => switch (value) {
    'referenced' => StorageKind.referenced,
    'managed' => StorageKind.managed,
    _ => throw CoreException.malformed('Unknown stored storage kind "$value".'),
  };
}

/// One book in the library.
///
/// A book's identity is its content: the library holds at most one book per
/// SHA-256 [contentHash], and reading state, bookmarks and annotations follow
/// that identity rather than a path.
final class Book {
  const Book({
    required this.id,
    required this.title,
    required this.author,
    required this.format,
    required this.path,
    required this.storageKind,
    required this.originalPath,
    required this.contentHash,
    required this.fileSize,
    required this.hasCover,
    required this.progress,
    required this.dateAdded,
    required this.lastRead,
    this.locationFailure,
    this.located = false,
    this.keptOnDevice = false,
    this.protection = BookProtection.none,
    this.protectionChecked = true,
  });

  final BookProtection protection;

  /// False for migrated records whose opening requirement is not known yet.
  final bool protectionChecked;
  final int id;
  final String title;
  final String? author;
  final BookFormat format;

  /// The file the reader opens: the person's file, or the managed copy.
  final String path;
  final StorageKind storageKind;

  /// The path the book was imported from.
  final String originalPath;

  /// Lowercase hexadecimal SHA-256 of the file's bytes.
  final String contentHash;
  final int fileSize;
  final bool hasCover;

  /// Reading progress from 0 to 1.
  final double progress;

  /// ISO 8601 UTC timestamps.
  final String dateAdded;
  final String? lastRead;

  /// Null if at least one recorded location is available, or this is a legacy
  /// path-only import whose availability has not been checked yet.
  final LocationFailure? locationFailure;

  /// A device locator exists; only these books offer offline-cache controls.
  final bool located;
  final bool keptOnDevice;

  bool get managed => storageKind == StorageKind.managed;

  @override
  bool operator ==(Object other) =>
      other is Book &&
      other.id == id &&
      other.title == title &&
      other.author == author &&
      other.format == format &&
      other.path == path &&
      other.storageKind == storageKind &&
      other.originalPath == originalPath &&
      other.contentHash == contentHash &&
      other.fileSize == fileSize &&
      other.hasCover == hasCover &&
      other.progress == progress &&
      other.dateAdded == dateAdded &&
      other.lastRead == lastRead &&
      other.locationFailure == locationFailure &&
      other.located == located &&
      other.keptOnDevice == keptOnDevice &&
      other.protection == protection &&
      other.protectionChecked == protectionChecked;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    author,
    format,
    path,
    storageKind,
    originalPath,
    contentHash,
    fileSize,
    hasCover,
    progress,
    dateAdded,
    lastRead,
    locationFailure,
    located,
    keptOnDevice,
    protection,
    protectionChecked,
  );

  @override
  String toString() => 'Book($id, $title, ${format.name}, ${storageKind.name})';
}

/// The order a library page lists books in.
enum LibrarySort {
  /// Most recently read first, then most recently added.
  recent,

  /// By title, ignoring case.
  title,

  /// By author, ignoring case, then by title; books without an author last.
  author,
}

/// One bounded page of library books, in a [LibrarySort] order.
final class LibraryPage {
  const LibraryPage(
    this.books, {
    required this.hasMore,
    required this.bookCount,
    this.continueReading,
  });

  final List<Book> books;
  final bool hasMore;

  /// How many books the whole library holds, whatever the page's query,
  /// format and order.
  final int bookCount;

  /// The book last opened for reading and not yet finished, or null; it
  /// ignores the page's query, format and order.
  final Book? continueReading;
}

/// The outcome of importing one selected file.
final class ImportItem {
  const ImportItem.imported(this.path, Book this.book, {this.duplicate = false})
    : error = null;

  const ImportItem.failed(this.path, String this.error)
    : book = null,
      duplicate = false;

  /// The path that was selected or discovered.
  final String path;
  final Book? book;

  /// True when the content was already in the library; [book] is that book.
  final bool duplicate;
  final String? error;
}

/// What an import did. Items are capped at [maxImportReportItems]; the
/// counts cover every file.
final class ImportReport {
  const ImportReport({
    required this.imported,
    required this.failed,
    required this.cancelled,
    required this.items,
  });

  final int imported;
  final int failed;

  /// True when cancellation stopped the import after some files finished.
  final bool cancelled;
  final List<ImportItem> items;
}

/// The outcome of removing a book.
final class RemoveOutcome {
  const RemoveOutcome({
    required this.removed,
    required this.managedFileDeletionPending,
  });

  /// False when no such book existed.
  final bool removed;

  /// True when the private copy could not be deleted yet; the deletion is
  /// recorded and retried on a later start.
  final bool managedFileDeletionPending;
}

const maxImportReportItems = 256;
