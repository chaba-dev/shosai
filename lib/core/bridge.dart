/// The reader and library's bridge: the seam the controllers reach documents
/// and records through, and the request and result types they exchange.
///
/// The application implements it over the Dart application core and the
/// document engines (`core_records.dart`); tests implement it with
/// deterministic fakes. The types keep the shapes of the former Rust bridge
/// (RFD 12, M3.0), so ordinals and offsets are still [BigInt]s.
library;

import 'dart:typed_data';

import 'package:shosai_epub/shosai_epub.dart' show EpubBook;

abstract interface class FlutterBridge {
  /// A new cancellation id for one operation; [cancel] cancels it and
  /// [releaseCancellation] forgets it.
  BigInt createCancellation();

  bool cancel({required BigInt id});

  bool releaseCancellation({required BigInt id});

  // Documents.

  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  });

  /// Open library book [bookId] after checking that its file still holds
  /// the book.
  Future<FlutterDocumentSummary> openLibraryBook({
    required int bookId,
    required BigInt cancellationId,
  });

  /// The parsed book behind an open EPUB [document].
  Future<EpubBook> epubBook({
    required FlutterDocumentHandle document,
    required BigInt cancellationId,
  });

  bool releaseDocument({required FlutterDocumentHandle handle});

  // Library.

  Future<FlutterLibraryPage> libraryPage({
    String? query,
    FlutterBookFormat? format,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  });

  Future<Uint8List?> libraryCover({
    required int bookId,
    required BigInt cancellationId,
  });

  /// A page of the library's books that have notes, most recently read
  /// first, each with its notes in reading order.
  /// A page of the library's books with notes; [after] continues a listing
  /// and makes the page `changed` when those books are no longer the first.
  Future<FlutterLibraryNotesPage> libraryNotes({
    required int limit,
    required int offset,
    List<int>? after,
    required BigInt cancellationId,
  });

  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  });

  Future<FlutterImportReport> importDirectory({
    required String pathKey,
    required bool managed,
    required BigInt cancellationId,
  });

  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({required int bookId});

  Future<FlutterReaderSettings> loadReaderSettings({
    required BigInt cancellationId,
  });

  Future<void> saveReaderSettings({required FlutterReaderSettings value});

  // Reading.

  Future<FlutterReadingState?> loadReadingState({
    required int bookId,
    required BigInt cancellationId,
  });

  Future<void> saveReadingState({
    required int bookId,
    required FlutterReadingState value,
    required BigInt unitCount,
  });

  Future<List<FlutterBookmark>> listBookmarks({
    required int bookId,
    required BigInt cancellationId,
  });

  Future<FlutterBookmark?> toggleBookmark({
    required int bookId,
    required BigInt unit,
    BigInt? offset,
    String? title,
  });

  Future<void> deleteBookmark({required int id});

  Future<String> exportBookmarks({required int bookId});

  // Annotations and search over an open document.

  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  });

  Future<FlutterAnnotation> createAnnotation({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required BigInt start,
    required BigInt end,
    required double displayScale,
    required FlutterHighlightColor color,
    String? body,
    required BigInt cancellationId,
  });

  Future<bool> updateAnnotation({
    required FlutterDocumentHandle document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  });

  Future<bool> deleteAnnotation({
    required FlutterDocumentHandle document,
    required String id,
  });

  /// [document]'s page notes and book notes.
  Future<List<FlutterNote>> listNotes({
    required FlutterDocumentHandle document,
    required BigInt cancellationId,
  });

  /// Write [body] as a page note at [unit] and [offset], or as a book note
  /// when [unit] is null.
  Future<FlutterNote> createNote({
    required FlutterDocumentHandle document,
    BigInt? unit,
    BigInt? offset,
    required String body,
    required BigInt cancellationId,
  });

  Future<bool> updateNote({
    required FlutterDocumentHandle document,
    required String id,
    required String body,
  });

  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentHandle target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  });

  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentHandle target,
    required BigInt cancellationId,
  });

  Future<List<FlutterSearchMatch>> searchDocument({
    required FlutterDocumentHandle document,
    required String query,
    required BigInt cancellationId,
  });

  /// The notes of every library book, or of book [bookId], whose quote or
  /// body holds [query]; books most recently read first.
  Future<List<FlutterBookNoteHits>> searchLibraryNotes({
    required String query,
    int? bookId,
    required BigInt cancellationId,
  });

  /// The text matches of [query] in every library book, or in book
  /// [bookId], reported to [onBook] one book at a time, most recently read
  /// first; books without matches are left out. Completes when every book
  /// has been searched.
  Future<void> searchLibraryText({
    required String query,
    int? bookId,
    required void Function(FlutterBookTextHits hits) onBook,
    required BigInt cancellationId,
  });

  /// Release everything the bridge holds; [isDisposed] is then true.
  void dispose();

  bool get isDisposed;
}

class FlutterAnnotation {
  final String id;
  final BigInt unit;
  final FlutterAnnotationResolution resolution;

  /// Additional target pages/chapters of one logical cross-format highlight.
  final List<({int unit, int start, int end})> fragments;

  /// Content provenance survives removal of the optional original book.
  final bool fromOtherContent;
  final FlutterLibraryBook? originalBook;
  final FlutterAnnotationTextRange? textRange;
  final String? quote;
  final List<FlutterSelectionRect>? rectangles;
  final FlutterHighlightColor color;
  final String? body;

  const FlutterAnnotation({
    required this.id,
    required this.unit,
    required this.resolution,
    this.fragments = const [],
    this.fromOtherContent = false,
    this.originalBook,
    this.textRange,
    this.quote,
    this.rectangles,
    required this.color,
    this.body,
  });

  @override
  int get hashCode =>
      id.hashCode ^
      unit.hashCode ^
      resolution.hashCode ^
      Object.hashAll(fragments) ^
      fromOtherContent.hashCode ^
      originalBook.hashCode ^
      textRange.hashCode ^
      quote.hashCode ^
      rectangles.hashCode ^
      color.hashCode ^
      body.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterAnnotation &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          unit == other.unit &&
          resolution == other.resolution &&
          fragments.length == other.fragments.length &&
          fragments.indexed.every((f) => f.$2 == other.fragments[f.$1]) &&
          fromOtherContent == other.fromOtherContent &&
          originalBook == other.originalBook &&
          textRange == other.textRange &&
          quote == other.quote &&
          rectangles == other.rectangles &&
          color == other.color &&
          body == other.body;
}

/// A page note (at a place) or a book note (on the whole book).
enum FlutterNoteKind { page, book }

/// A page note or book note of the open document, resolved against it.
class FlutterNote {
  final String id;
  final FlutterNoteKind kind;
  final bool fromOtherContent;
  final FlutterLibraryBook? originalBook;

  /// The EPUB spine index or PDF page of a page note; null for a book note.
  final BigInt? unit;

  /// An EPUB page note's place in its spine item, in Unicode scalars.
  final BigInt? offset;
  final FlutterAnnotationResolution resolution;
  final String body;

  /// ISO 8601 UTC.
  final String modifiedAt;

  const FlutterNote({
    required this.id,
    required this.kind,
    this.fromOtherContent = false,
    this.originalBook,
    this.unit,
    this.offset,
    required this.resolution,
    required this.body,
    required this.modifiedAt,
  });

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    unit,
    offset,
    resolution,
    body,
    modifiedAt,
    fromOtherContent,
    originalBook,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterNote &&
          id == other.id &&
          kind == other.kind &&
          fromOtherContent == other.fromOtherContent &&
          originalBook == other.originalBook &&
          unit == other.unit &&
          offset == other.offset &&
          resolution == other.resolution &&
          body == other.body &&
          modifiedAt == other.modifiedAt;
}

enum FlutterAnnotationAssociationOutcome { associated, alreadyAssociated }

class FlutterAnnotationAssociationSource {
  final String versionId;
  final FlutterBookFormat format;
  final String localPath;
  final String fingerprintAlgorithm;
  final int fingerprintVersion;
  final Uint8List fingerprint;
  final BigInt liveAnnotations;

  const FlutterAnnotationAssociationSource({
    required this.versionId,
    required this.format,
    required this.localPath,
    required this.fingerprintAlgorithm,
    required this.fingerprintVersion,
    required this.fingerprint,
    required this.liveAnnotations,
  });

  @override
  int get hashCode =>
      versionId.hashCode ^
      format.hashCode ^
      localPath.hashCode ^
      fingerprintAlgorithm.hashCode ^
      fingerprintVersion.hashCode ^
      fingerprint.hashCode ^
      liveAnnotations.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterAnnotationAssociationSource &&
          runtimeType == other.runtimeType &&
          versionId == other.versionId &&
          format == other.format &&
          localPath == other.localPath &&
          fingerprintAlgorithm == other.fingerprintAlgorithm &&
          fingerprintVersion == other.fingerprintVersion &&
          fingerprint == other.fingerprint &&
          liveAnnotations == other.liveAnnotations;
}

class FlutterAnnotationAssociationSourcePage {
  final List<FlutterAnnotationAssociationSource> sources;
  final String? nextCursor;
  final String? previousCursor;

  const FlutterAnnotationAssociationSourcePage({
    required this.sources,
    this.nextCursor,
    this.previousCursor,
  });

  @override
  int get hashCode =>
      sources.hashCode ^ nextCursor.hashCode ^ previousCursor.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterAnnotationAssociationSourcePage &&
          runtimeType == other.runtimeType &&
          sources == other.sources &&
          nextCursor == other.nextCursor &&
          previousCursor == other.previousCursor;
}

enum FlutterAnnotationResolution {
  exact,
  recovered,
  ambiguous,
  orphaned,
  incomplete,
}

class FlutterAnnotationTextRange {
  final BigInt start;
  final BigInt end;

  const FlutterAnnotationTextRange({required this.start, required this.end});

  @override
  int get hashCode => start.hashCode ^ end.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterAnnotationTextRange &&
          runtimeType == other.runtimeType &&
          start == other.start &&
          end == other.end;
}

enum FlutterBookFormat {
  pdf,
  epub,
  cbz,
  cbr;

  /// Whether the book is a sequence of fixed pages (a PDF or a comic) the
  /// reader renders and zooms, rather than reflowable text.
  bool get fixedPages => this != epub;

  /// Whether the book has text to select, highlight, annotate and search.
  bool get hasText => !isComic;

  bool get isComic => this == cbz || this == cbr;
}

class FlutterBookmark {
  final int id;
  final int? bookId;
  final BigInt unit;
  final BigInt? offset;
  final String? title;
  final String color;
  final String createdAt;

  const FlutterBookmark({
    required this.id,
    this.bookId,
    required this.unit,
    this.offset,
    this.title,
    required this.color,
    required this.createdAt,
  });

  @override
  int get hashCode =>
      id.hashCode ^
      bookId.hashCode ^
      unit.hashCode ^
      offset.hashCode ^
      title.hashCode ^
      color.hashCode ^
      createdAt.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterBookmark &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          bookId == other.bookId &&
          unit == other.unit &&
          offset == other.offset &&
          title == other.title &&
          color == other.color &&
          createdAt == other.createdAt;
}

/// A failure the bridge reports, with the kind the reader presents.
class FlutterBridgeError implements Exception {
  final FlutterBridgeErrorKind kind;
  final String message;

  const FlutterBridgeError({required this.kind, required this.message});

  @override
  String toString() => 'FlutterBridgeError(${kind.name}): $message';

  @override
  int get hashCode => kind.hashCode ^ message.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterBridgeError &&
          runtimeType == other.runtimeType &&
          kind == other.kind &&
          message == other.message;
}

enum FlutterBridgeErrorKind {
  cancelled,
  notFound,
  inaccessible,
  unsupported,
  protected,
  passwordRequired,
  invalidRequest,
  malformed,
  limitExceeded,
  backendUnavailable,
  renderFailed,

  /// The book's connected location (a cloud or device folder) is offline.
  locationOffline,

  /// The folder the book lives in was disconnected or its access revoked.
  locationRevoked,

  /// The book is gone from its connected location.
  locationMissing,
}

class FlutterDocumentHandle {
  final BigInt registry;
  final BigInt id;

  const FlutterDocumentHandle({required this.registry, required this.id});

  @override
  int get hashCode => registry.hashCode ^ id.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterDocumentHandle &&
          runtimeType == other.runtimeType &&
          registry == other.registry &&
          id == other.id;
}

class FlutterDocumentSummary {
  final FlutterDocumentHandle handle;
  final int? bookId;
  final FlutterBookFormat format;
  final String? title;
  final BigInt logicalUnitCount;

  /// The file the document's engines read while it is open, when that is
  /// not the path it was opened from: the private, verified snapshot of a
  /// PDF, which stays until the document is released. Null when the
  /// document needs no file after opening (an EPUB) or its opener reads the
  /// opened path (test fakes).
  final String? contentPath;

  const FlutterDocumentSummary({
    required this.handle,
    this.bookId,
    required this.format,
    this.title,
    required this.logicalUnitCount,
    this.contentPath,
  });

  @override
  int get hashCode =>
      Object.hash(handle, bookId, format, title, logicalUnitCount, contentPath);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterDocumentSummary &&
          runtimeType == other.runtimeType &&
          handle == other.handle &&
          bookId == other.bookId &&
          format == other.format &&
          title == other.title &&
          logicalUnitCount == other.logicalUnitCount &&
          contentPath == other.contentPath;
}

enum FlutterHighlightColor { yellow, green, blue, pink, purple }

class FlutterImportItem {
  final String pathKey;
  final FlutterLibraryBook? book;
  final String? error;
  final String? warning;

  const FlutterImportItem({
    required this.pathKey,
    this.book,
    this.error,
    this.warning,
  });

  @override
  int get hashCode =>
      pathKey.hashCode ^ book.hashCode ^ error.hashCode ^ warning.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterImportItem &&
          runtimeType == other.runtimeType &&
          pathKey == other.pathKey &&
          book == other.book &&
          error == other.error &&
          warning == other.warning;
}

class FlutterImportReport {
  final BigInt imported;
  final BigInt failed;
  final bool cancelled;
  final List<FlutterImportItem> items;

  const FlutterImportReport({
    required this.imported,
    required this.failed,
    required this.cancelled,
    required this.items,
  });

  @override
  int get hashCode =>
      imported.hashCode ^ failed.hashCode ^ cancelled.hashCode ^ items.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterImportReport &&
          runtimeType == other.runtimeType &&
          imported == other.imported &&
          failed == other.failed &&
          cancelled == other.cancelled &&
          items == other.items;
}

enum FlutterBookProtection { none, drm, password }

class FlutterLibraryBook {
  final int bookId;
  final String title;
  final String? author;
  final FlutterBookFormat format;
  final String pathKey;
  final bool managed;
  final Uint8List? cover;
  final double progress;
  final String dateAdded;
  final String? lastRead;
  final bool unavailable;
  final bool located;
  final bool keptOnDevice;
  final FlutterBookProtection protection;

  const FlutterLibraryBook({
    required this.bookId,
    required this.title,
    this.author,
    required this.format,
    required this.pathKey,
    required this.managed,
    this.cover,
    required this.progress,
    required this.dateAdded,
    this.lastRead,
    this.unavailable = false,
    this.located = false,
    this.keptOnDevice = false,
    this.protection = FlutterBookProtection.none,
  });

  @override
  int get hashCode =>
      bookId.hashCode ^
      title.hashCode ^
      author.hashCode ^
      format.hashCode ^
      pathKey.hashCode ^
      managed.hashCode ^
      cover.hashCode ^
      progress.hashCode ^
      dateAdded.hashCode ^
      lastRead.hashCode ^
      unavailable.hashCode ^
      located.hashCode ^
      keptOnDevice.hashCode ^
      protection.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterLibraryBook &&
          runtimeType == other.runtimeType &&
          bookId == other.bookId &&
          title == other.title &&
          author == other.author &&
          format == other.format &&
          pathKey == other.pathKey &&
          managed == other.managed &&
          cover == other.cover &&
          progress == other.progress &&
          dateAdded == other.dateAdded &&
          lastRead == other.lastRead &&
          unavailable == other.unavailable &&
          located == other.located &&
          keptOnDevice == other.keptOnDevice &&
          protection == other.protection;
}

/// The order a library page lists books in.
enum FlutterLibrarySort { recent, title, author }

/// How the library shows its books: a shelf of covers, or rows.
enum FlutterLibraryLayout { grid, list }

/// Which view the Library shows under its header (RFD 24): every book, or the
/// reader's collections.
enum FlutterLibraryView { books, collections }

/// A book's notes at a glance: how many there are, and the words of the
/// latest one (its quote, or its note when it quotes nothing).
class FlutterNotesSummary {
  final int count;
  final String? latest;

  const FlutterNotesSummary({required this.count, this.latest});

  @override
  int get hashCode => count.hashCode ^ latest.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterNotesSummary &&
          count == other.count &&
          latest == other.latest;
}

/// What a note in the library's notes list is.
enum FlutterNoteEntryKind { highlight, page, book }

/// One highlight, page note or book note as the library's notes list it:
/// read from the store alone, so its book need not be open, and placed as
/// it was made.
class FlutterNoteEntry {
  final String id;
  final FlutterNoteEntryKind kind;

  /// A highlight's colour; null for notes.
  final FlutterHighlightColor? color;

  /// A highlight's text as it was selected; null for notes and for PDF
  /// highlights of unmapped text.
  final String? quote;
  final String? body;

  /// The EPUB spine index or PDF page it was made on; null for a book note.
  final int? unit;

  /// Where in [unit] it starts, in Unicode scalars of the unit's text; null
  /// when unknown.
  final int? offset;

  /// ISO 8601 UTC.
  final String modifiedAt;

  const FlutterNoteEntry({
    required this.id,
    required this.kind,
    this.color,
    this.quote,
    this.body,
    this.unit,
    this.offset,
    required this.modifiedAt,
  });

  @override
  int get hashCode =>
      Object.hash(id, kind, color, quote, body, unit, offset, modifiedAt);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterNoteEntry &&
          id == other.id &&
          kind == other.kind &&
          color == other.color &&
          quote == other.quote &&
          body == other.body &&
          unit == other.unit &&
          offset == other.offset &&
          modifiedAt == other.modifiedAt;
}

/// A library book and its notes in reading order: book notes first, then
/// each unit's notes by where they start.
class FlutterBookNotes {
  final FlutterLibraryBook book;
  final List<FlutterNoteEntry> notes;

  const FlutterBookNotes({required this.book, required this.notes});
}

/// A page of the library's books that have notes, most recently read first.
class FlutterLibraryNotesPage {
  final List<FlutterBookNotes> books;
  final bool hasMore;

  /// The books the page was asked to follow are no longer the library's
  /// first: it lists nothing, and the listing starts again.
  final bool changed;

  const FlutterLibraryNotesPage({
    required this.books,
    required this.hasMore,
    this.changed = false,
  });
}

class FlutterLibraryPage {
  final List<FlutterLibraryBook> books;
  final bool hasMore;

  /// How many books the whole library holds, or null when the source does
  /// not say.
  final int? bookCount;

  /// The book last opened for reading and not yet finished, whatever the
  /// page's query, format and order.
  final FlutterLibraryBook? continueReading;

  /// [continueReading]'s notes, for the Continue reading hero.
  final FlutterNotesSummary? continueReadingNotes;

  const FlutterLibraryPage({
    required this.books,
    required this.hasMore,
    this.bookCount,
    this.continueReading,
    this.continueReadingNotes,
  });

  @override
  int get hashCode =>
      books.hashCode ^
      hasMore.hashCode ^
      bookCount.hashCode ^
      continueReading.hashCode ^
      continueReadingNotes.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterLibraryPage &&
          runtimeType == other.runtimeType &&
          books == other.books &&
          hasMore == other.hasMore &&
          bookCount == other.bookCount &&
          continueReading == other.continueReading &&
          continueReadingNotes == other.continueReadingNotes;
}

class FlutterLibraryRemoveOutcome {
  final bool removed;
  final bool managedFileDeletionPending;

  const FlutterLibraryRemoveOutcome({
    required this.removed,
    required this.managedFileDeletionPending,
  });

  @override
  int get hashCode => removed.hashCode ^ managedFileDeletionPending.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterLibraryRemoveOutcome &&
          runtimeType == other.runtimeType &&
          removed == other.removed &&
          managedFileDeletionPending == other.managedFileDeletionPending;
}

class FlutterOpenRequest {
  final String localId;
  final String pathKey;
  final FlutterBookFormat? formatHint;

  const FlutterOpenRequest({
    required this.localId,
    required this.pathKey,
    this.formatHint,
  });

  @override
  int get hashCode => localId.hashCode ^ pathKey.hashCode ^ formatHint.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterOpenRequest &&
          runtimeType == other.runtimeType &&
          localId == other.localId &&
          pathKey == other.pathKey &&
          formatHint == other.formatHint;
}

/// The settings the library loads and saves: the reader's, and the order the
/// shelf lists books in.
enum FlutterReaderProgress { page, percent, off }

/// How a page turns: a curl, a horizontal slide, or at once.
enum FlutterPageTurn { flip, slide, none }

enum FlutterPdfFit { columns, fitWidth, fitPage }

class FlutterReaderSettings {
  final bool continuous;
  final String theme;
  final double epubFontSize;
  final double epubLineSpacing;
  final double pdfZoom;

  /// Global Settings default; a paper's saved Aa fit takes precedence.
  /// Null uses the legacy [pdfZoom] value and permits
  /// automatic phone fitting only at its untouched zero default.
  final FlutterPdfFit? pdfFit;

  /// The Pages setting: two pages side by side where there is room for them.
  final bool twoPages;

  /// Read comics without a manga mark right to left.
  final bool comicsRightToLeft;
  final FlutterPageTurn pageTurn;
  final FlutterReaderProgress progress;
  final bool zonesHintDismissed;
  final FlutterLibrarySort librarySort;
  final FlutterLibraryLayout libraryLayout;

  /// The Library's view, remembered on the device.
  final FlutterLibraryView libraryView;

  /// Whether All books folds each series into one card (RFD 24).
  final bool groupSeries;

  /// Show free books for adults only (RFD 25); set only after the reader
  /// confirms they are 18 or older.
  final bool showAdultBooks;

  /// Leave the reader's own books whose file marks them adult out of the
  /// library.
  final bool hideAdultBooks;

  const FlutterReaderSettings({
    required this.continuous,
    required this.theme,
    required this.epubFontSize,
    required this.epubLineSpacing,
    required this.pdfZoom,
    this.pdfFit,
    this.twoPages = true,
    this.comicsRightToLeft = false,
    this.pageTurn = FlutterPageTurn.flip,
    this.progress = FlutterReaderProgress.page,
    this.zonesHintDismissed = false,
    this.librarySort = FlutterLibrarySort.recent,
    this.libraryLayout = FlutterLibraryLayout.grid,
    this.libraryView = FlutterLibraryView.books,
    this.groupSeries = true,
    this.showAdultBooks = false,
    this.hideAdultBooks = false,
  });

  static const _samePdfFit = Object();

  /// Omit [pdfFit] to keep the choice; pass null when choosing a manual zoom.
  FlutterReaderSettings copyWith({
    bool? continuous,
    String? theme,
    double? epubFontSize,
    double? epubLineSpacing,
    double? pdfZoom,
    Object? pdfFit = _samePdfFit,
    bool? twoPages,
    bool? comicsRightToLeft,
    FlutterPageTurn? pageTurn,
    FlutterReaderProgress? progress,
    bool? zonesHintDismissed,
    FlutterLibrarySort? librarySort,
    FlutterLibraryLayout? libraryLayout,
    FlutterLibraryView? libraryView,
    bool? groupSeries,
    bool? showAdultBooks,
    bool? hideAdultBooks,
  }) => FlutterReaderSettings(
    continuous: continuous ?? this.continuous,
    theme: theme ?? this.theme,
    epubFontSize: epubFontSize ?? this.epubFontSize,
    epubLineSpacing: epubLineSpacing ?? this.epubLineSpacing,
    pdfZoom: pdfZoom ?? this.pdfZoom,
    pdfFit: identical(pdfFit, _samePdfFit)
        ? this.pdfFit
        : pdfFit as FlutterPdfFit?,
    twoPages: twoPages ?? this.twoPages,
    comicsRightToLeft: comicsRightToLeft ?? this.comicsRightToLeft,
    pageTurn: pageTurn ?? this.pageTurn,
    progress: progress ?? this.progress,
    zonesHintDismissed: zonesHintDismissed ?? this.zonesHintDismissed,
    librarySort: librarySort ?? this.librarySort,
    libraryLayout: libraryLayout ?? this.libraryLayout,
    libraryView: libraryView ?? this.libraryView,
    groupSeries: groupSeries ?? this.groupSeries,
    showAdultBooks: showAdultBooks ?? this.showAdultBooks,
    hideAdultBooks: hideAdultBooks ?? this.hideAdultBooks,
  );

  @override
  int get hashCode =>
      continuous.hashCode ^
      theme.hashCode ^
      epubFontSize.hashCode ^
      epubLineSpacing.hashCode ^
      pdfZoom.hashCode ^
      pdfFit.hashCode ^
      twoPages.hashCode ^
      comicsRightToLeft.hashCode ^
      pageTurn.hashCode ^
      progress.hashCode ^
      zonesHintDismissed.hashCode ^
      librarySort.hashCode ^
      libraryLayout.hashCode ^
      (libraryView.hashCode * 17) ^
      (groupSeries.hashCode * 13) ^
      showAdultBooks.hashCode ^
      (hideAdultBooks.hashCode * 31);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterReaderSettings &&
          runtimeType == other.runtimeType &&
          continuous == other.continuous &&
          theme == other.theme &&
          epubFontSize == other.epubFontSize &&
          epubLineSpacing == other.epubLineSpacing &&
          pdfZoom == other.pdfZoom &&
          pdfFit == other.pdfFit &&
          twoPages == other.twoPages &&
          comicsRightToLeft == other.comicsRightToLeft &&
          pageTurn == other.pageTurn &&
          progress == other.progress &&
          zonesHintDismissed == other.zonesHintDismissed &&
          librarySort == other.librarySort &&
          libraryLayout == other.libraryLayout &&
          libraryView == other.libraryView &&
          groupSeries == other.groupSeries &&
          showAdultBooks == other.showAdultBooks &&
          hideAdultBooks == other.hideAdultBooks;
}

class FlutterReadingState {
  final BigInt unit;
  final BigInt? offset;
  final double zoom;

  /// Restore [zoom] in manual mode instead of applying the comic's fit.
  final bool manualZoom;

  /// Height from the rotated PDF page's top in page points.
  final double? pdfY;

  /// Horizontal original-page anchor for textless pieces sharing a height.
  final double? pdfX;

  /// This paper's Aa choice; null inherits the global Settings default.
  final FlutterPdfFit? pdfFit;

  /// The last unit in view when it is past [unit], as on a PDF spread; the
  /// library progress counts it as read. Not part of the restored position.
  final BigInt? lastUnit;

  /// Book-wide progress from canonical EPUB offsets or a fixed PDF page range.
  /// Stored with the position, but never used as a restore address.
  final double? progress;

  /// A comic's own reading direction, spreads and scrolling; null follows
  /// the reader settings (and, for the direction, the manga mark).
  final bool? rightToLeft;
  final bool? twoPages;
  final bool? continuous;

  const FlutterReadingState({
    required this.unit,
    this.offset,
    required this.zoom,
    this.manualZoom = false,
    this.pdfY,
    this.pdfX,
    this.pdfFit,
    this.lastUnit,
    this.progress,
    this.rightToLeft,
    this.twoPages,
    this.continuous,
  });

  /// This state with a comic's own choices.
  FlutterReadingState withComicChoices({
    bool? rightToLeft,
    bool? twoPages,
    bool? continuous,
  }) => FlutterReadingState(
    unit: unit,
    offset: offset,
    zoom: zoom,
    manualZoom: manualZoom,
    pdfY: pdfY,
    pdfX: pdfX,
    pdfFit: pdfFit,
    lastUnit: lastUnit,
    progress: progress,
    rightToLeft: rightToLeft,
    twoPages: twoPages,
    continuous: continuous,
  );

  @override
  int get hashCode => Object.hash(
    unit,
    offset,
    zoom,
    manualZoom,
    pdfY,
    pdfX,
    pdfFit,
    lastUnit,
    progress,
    rightToLeft,
    twoPages,
    continuous,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterReadingState &&
          runtimeType == other.runtimeType &&
          unit == other.unit &&
          offset == other.offset &&
          zoom == other.zoom &&
          manualZoom == other.manualZoom &&
          pdfY == other.pdfY &&
          pdfX == other.pdfX &&
          pdfFit == other.pdfFit &&
          lastUnit == other.lastUnit &&
          progress == other.progress &&
          rightToLeft == other.rightToLeft &&
          twoPages == other.twoPages &&
          continuous == other.continuous;
}

/// Which words of a note matched a library search.
enum FlutterNoteField { quote, body }

/// One match in a note: [length] Unicode scalars of its [field] from
/// [offset].
class FlutterNoteMatch {
  final FlutterNoteField field;
  final int offset;
  final int length;

  const FlutterNoteMatch({
    required this.field,
    required this.offset,
    required this.length,
  });

  @override
  int get hashCode => Object.hash(field, offset, length);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterNoteMatch &&
          field == other.field &&
          offset == other.offset &&
          length == other.length;
}

/// A note whose quote or body holds the query, with its matches in field
/// order, then text order.
class FlutterNoteHit {
  final FlutterNoteEntry note;
  final List<FlutterNoteMatch> matches;

  const FlutterNoteHit({required this.note, required this.matches});
}

/// One book's notes that hold the query, in reading order.
class FlutterBookNoteHits {
  final FlutterLibraryBook book;
  final List<FlutterNoteHit> hits;

  const FlutterBookNoteHits({required this.book, required this.hits});
}

/// One book's text matches in reading order, or why it could not be
/// searched.
class FlutterBookTextHits {
  final FlutterLibraryBook book;
  final List<FlutterSearchMatch> matches;

  /// Whether the book holds matches beyond [matches].
  final bool more;

  /// Whether only the first part of a very long book was searched.
  final bool partial;

  /// Why the book could not be read; [matches] is then empty.
  final String? error;

  const FlutterBookTextHits({
    required this.book,
    required this.matches,
    this.more = false,
    this.partial = false,
    this.error,
  });
}

class FlutterSearchMatch {
  final BigInt unit;
  final BigInt offset;
  final BigInt length;
  final String context;

  /// Where the match starts in [context], in Unicode scalars, when known:
  /// the context may hold the query more than once.
  final BigInt? contextOffset;

  const FlutterSearchMatch({
    required this.unit,
    required this.offset,
    required this.length,
    required this.context,
    this.contextOffset,
  });

  @override
  int get hashCode =>
      unit.hashCode ^
      offset.hashCode ^
      length.hashCode ^
      context.hashCode ^
      contextOffset.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterSearchMatch &&
          runtimeType == other.runtimeType &&
          unit == other.unit &&
          offset == other.offset &&
          length == other.length &&
          context == other.context &&
          contextOffset == other.contextOffset;
}

class FlutterSelectionCaret {
  final BigInt offset;
  final double x;
  final double alongLine;
  final bool vertical;
  final double top;
  final double bottom;

  const FlutterSelectionCaret({
    required this.offset,
    required this.x,
    required this.alongLine,
    required this.vertical,
    required this.top,
    required this.bottom,
  });

  @override
  int get hashCode =>
      offset.hashCode ^
      x.hashCode ^
      alongLine.hashCode ^
      vertical.hashCode ^
      top.hashCode ^
      bottom.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterSelectionCaret &&
          runtimeType == other.runtimeType &&
          offset == other.offset &&
          x == other.x &&
          alongLine == other.alongLine &&
          vertical == other.vertical &&
          top == other.top &&
          bottom == other.bottom;
}

class FlutterSelectionEndpoint {
  final BigInt offset;
  final BigInt rangeStart;
  final BigInt rangeEnd;
  final FlutterSelectionRect rect;

  const FlutterSelectionEndpoint({
    required this.offset,
    required this.rangeStart,
    required this.rangeEnd,
    required this.rect,
  });

  @override
  int get hashCode =>
      offset.hashCode ^ rangeStart.hashCode ^ rangeEnd.hashCode ^ rect.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterSelectionEndpoint &&
          runtimeType == other.runtimeType &&
          offset == other.offset &&
          rangeStart == other.rangeStart &&
          rangeEnd == other.rangeEnd &&
          rect == other.rect;
}

class FlutterSelectionRect {
  final double left;
  final double top;
  final double right;
  final double bottom;

  const FlutterSelectionRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  @override
  int get hashCode =>
      left.hashCode ^ top.hashCode ^ right.hashCode ^ bottom.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterSelectionRect &&
          runtimeType == other.runtimeType &&
          left == other.left &&
          top == other.top &&
          right == other.right &&
          bottom == other.bottom;
}

class FlutterSelectionSurface {
  final double width;
  final double height;
  final String text;
  final bool copyEligible;
  final String? resourcePath;
  final List<FlutterSelectionEndpoint> endpoints;
  final Uint32List graphemeBoundaries;
  final Uint32List wordBoundaries;
  final List<FlutterSelectionVisualLine> visualLines;

  const FlutterSelectionSurface({
    required this.width,
    required this.height,
    required this.text,
    required this.copyEligible,
    this.resourcePath,
    required this.endpoints,
    required this.graphemeBoundaries,
    required this.wordBoundaries,
    required this.visualLines,
  });

  @override
  int get hashCode =>
      width.hashCode ^
      height.hashCode ^
      text.hashCode ^
      copyEligible.hashCode ^
      resourcePath.hashCode ^
      endpoints.hashCode ^
      graphemeBoundaries.hashCode ^
      wordBoundaries.hashCode ^
      visualLines.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterSelectionSurface &&
          runtimeType == other.runtimeType &&
          width == other.width &&
          height == other.height &&
          text == other.text &&
          copyEligible == other.copyEligible &&
          resourcePath == other.resourcePath &&
          endpoints == other.endpoints &&
          graphemeBoundaries == other.graphemeBoundaries &&
          wordBoundaries == other.wordBoundaries &&
          visualLines == other.visualLines;
}

class FlutterSelectionVisualLine {
  final List<FlutterSelectionCaret> carets;

  const FlutterSelectionVisualLine({required this.carets});

  @override
  int get hashCode => carets.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlutterSelectionVisualLine &&
          runtimeType == other.runtimeType &&
          carets == other.carets;
}
