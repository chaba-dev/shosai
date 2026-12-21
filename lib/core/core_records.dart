/// The records over the Dart application core (`shosai_core`), and the
/// application bridge that serves them beside the documents it opens.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart' show EpubBook;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/catalog.dart';
import 'package:shosai_flutter/core/catalog_downloads.dart';
import 'package:shosai_flutter/core/connection_credentials.dart';
import 'package:shosai_flutter/core/documents.dart';
import 'package:shosai_flutter/core/document_access.dart';
import 'package:shosai_flutter/core/download_storage.dart';
import 'package:shosai_flutter/core/dropbox_connection.dart';
import 'package:shosai_flutter/core/google_drive_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/core/platform_folder_location.dart';
import 'package:shosai_flutter/core/reader_text.dart';
import 'package:shosai_flutter/core/records.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

/// The name of each format's text extraction, as library search saves book
/// text under it. Change a name when its extraction changes (a new
/// canonical text stream, a new PDFium release), and books are read again.
const libraryTextVersions = {
  BookFormat.epub: 'shosai-epub-canonical-1',
  BookFormat.pdf: 'pdfium-chromium-7811-1',
};

/// The application's records: one store, opened once per process and shared
/// by every bridge the shell creates. Its [CoreOwner] closes it.
final class ShosaiCore {
  ShosaiCore._(this.store, this.library, this.pdfEngine, String dataDirectory)
    : snapshots = DocumentSnapshots('$dataDirectory/snapshots'),
      _catalogDirectory = '$dataDirectory/catalog',
      fileCache = BookFileCache(store, '$dataDirectory/file-cache'),
      locations = LibraryLocations(store),
      readingState = ReadingState(store),
      bookmarks = Bookmarks(store),
      settings = ReaderSettingsStore(store),
      librarySettings = LibrarySettingsStore(store),
      openBooks = OpenBooksStore(store, library),
      annotations = Annotations(store),
      search = LibrarySearch(store, textVersions: libraryTextVersions);

  /// Open the store `library.sqlite3` and the managed directory `books`
  /// under [dataDirectory], reading PDF metadata through [pdfEngine], and
  /// retry deleting private copies and PDF snapshots (`snapshots`) an
  /// earlier run could not delete. With [genreAliases], imports map genre
  /// metadata through it and existing books are brought up to it in the
  /// background.
  static Future<ShosaiCore> open(
    String dataDirectory, {
    required PdfEngine pdfEngine,
    GenreAliasTable? genreAliases,
  }) async {
    final store = await Store.open('$dataDirectory/library.sqlite3');
    final library = Library(
      store,
      managedDirectory: '$dataDirectory/books',
      inspectors: {
        BookFormat.epub: const EpubInspector(),
        BookFormat.pdf: PdfEngineInspector(pdfEngine),
        BookFormat.cbz: const CbzInspector(),
        BookFormat.cbr: const CbzInspector(),
      },
      genreAliases: genreAliases,
    );
    final core = ShosaiCore._(store, library, pdfEngine, dataDirectory);
    // New books and previews are matched to the installed catalog.
    library.onCatalogMatchNeeded = () => unawaited(core.refreshCatalogWorks());
    try {
      await library.retryManagedFileDeletions();
    } on CoreException {
      // Deletion stays recorded and is retried on the next start.
    }
    await core.snapshots.sweep();
    await core.fileCache.sweep();
    core._genreRefresh = library
        .refreshGenres(cancellation: core._genreCancellation)
        // Previews' strings are mapped from what they keep; no file is read.
        .then(
          (_) => library.refreshPreviewGenres(
            cancellation: core._genreCancellation,
          ),
        )
        .then((changed) {
          if (changed) core._catalogGenresChanged.add(null);
        })
        // A failed pass leaves the remaining books for the next start.
        .catchError((Object _) {});
    core._seriesBackfill = core._genreRefresh.then(
      (_) => library
          .backfillSeries(core._genreCancellation, fileCache: core.fileCache)
          .catchError((Object _) => true),
    );
    // Catalog genres follow the installed catalog: at start, after each
    // refresh that installs one, and after a book is added from it.
    unawaited(
      core._genreRefresh.then((_) async {
        await core._readTaxonomy();
        await core.refreshCatalogWorks();
      }),
    );
    return core;
  }

  final _genreCancellation = CancellationToken();
  Future<void> _genreRefresh = Future.value();
  Future<bool> _seriesBackfill = Future.value(false);
  Future<void> _catalogGenres = Future.value();
  bool _catalogGenresAgain = false;

  /// Bring every book's catalog genres (RFD 25) up to the installed catalog,
  /// and its series (RFD 24), in the background. A request while a pass runs starts one more after
  /// it, so the last pass sees the newest catalog and books.
  Future<void> refreshCatalogWorks() {
    if (_genreCancellation.isCancelled) return _catalogGenres;
    if (_catalogRunning) {
      _catalogGenresAgain = true;
      return _catalogGenres;
    }
    _catalogRunning = true;
    return _catalogGenres = () async {
      try {
        do {
          _catalogGenresAgain = false;
          try {
            if (await library.refreshCatalogWorks(
              (books) =>
                  catalog.workFacts(books, cancellation: _genreCancellation),
              cancellation: _genreCancellation,
            )) {
              _catalogGenresChanged.add(null);
            }
          } on Object {
            // A failed pass leaves the remaining books for the next one.
          }
        } while (_catalogGenresAgain && !_genreCancellation.isCancelled);
      } finally {
        _catalogRunning = false;
      }
    }();
  }

  bool _catalogRunning = false;

  /// An event after each catalog genre pass, or startup remap of previews'
  /// genre strings, that changed a book's genres, so shelves and Search
  /// that loaded before it read again.
  Stream<void> get catalogGenresChanged => _catalogGenresChanged.stream;
  final _catalogGenresChanged = StreamController<void>.broadcast();

  /// The bundled taxonomy (RFD 25), then each value the installed catalog
  /// adds, so a newer catalog's values have labels, counts and chips. Read
  /// again whenever a catalog installs. Corrections are checked against the
  /// same values.
  List<GenreTaxonomyValue> get taxonomy => library.taxonomy;

  Future<void> _readTaxonomy() async {
    final bundled = library.genreAliases?.taxonomy ?? const [];
    final known = {for (final value in bundled) value.id};
    try {
      final installed = await catalog.taxonomy();
      library.taxonomy = [
        ...bundled,
        for (final value in installed)
          if (!known.contains(value.id) && genreKinds.contains(value.kind))
            value,
      ];
    } on Object {
      // The bundled values stand until the next install reads it again.
    }
  }

  final Store store;
  final Library library;
  final LibraryLocations locations;
  final BookFileCache fileCache;
  late final CatalogDownloads downloads = CatalogDownloads(
    catalog,
    folders,
    snapshots.newPath,
  );
  late final LibraryFolders folders = LibraryFolders(
    Preferences(store),
    library,
    locations,
    snapshots.newPath,
    fileCache,
    previewers: {
      BookFormat.epub: const EpubPreviewer(),
      BookFormat.pdf: PdfEnginePreviewer(pdfEngine),
      BookFormat.cbz: const CbzPreviewer(),
      BookFormat.cbr: const CbzPreviewer(),
    },
    providers: [
      const FolderConnectionProvider(),
      DropboxConnectionProvider(
        credentials: const PlatformConnectionCredentialStore(),
      ),
      GoogleDriveConnectionProvider(),
    ],
    // Phones and tablets read books only from files and storage accounts.
    folderSources: !(Platform.isAndroid || Platform.isIOS),
  );

  /// Reads PDF metadata on import, and PDF text for the bridge's
  /// handle-keyed annotation calls.
  final PdfEngine pdfEngine;
  final ReadingState readingState;
  final Bookmarks bookmarks;
  final ReaderSettingsStore settings;
  final LibrarySettingsStore librarySettings;
  final OpenBooksStore openBooks;
  final Annotations annotations;
  final LibrarySearch search;

  /// Replaceable public metadata; no requests until Search asks for a refresh.
  /// This is never written through the personal library store or sync.
  late final CatalogClient catalog = CatalogClient(
    _catalogDirectory,
    userAgent: catalogUserAgent,
    onInstalled: () =>
        unawaited(_readTaxonomy().then((_) => refreshCatalogWorks())),
  );
  final String _catalogDirectory;

  /// The private copies open PDFs are read from, shared by every bridge.
  final DocumentSnapshots snapshots;

  /// Close the store and delete the snapshot directory. Call it once no
  /// bridge uses the core: [CoreOwner.close] does, after its bridges drain.
  Future<void> close() async {
    _genreCancellation.cancel();
    await _seriesBackfill;
    await _catalogGenres;
    await _catalogGenresChanged.close();
    try {
      await catalog.close();
      await folders.close();
      await snapshots.close();
    } finally {
      await store.close();
    }
  }
}

/// The one owner of a [ShosaiCore]: it hands out the bridges that share the
/// core and, when the application or a test is done with it, closes the
/// core after every bridge has drained. A single bridge never closes it.
final class CoreOwner {
  CoreOwner(this.core);

  final ShosaiCore core;
  final Set<ApplicationBridge> _bridges = {};
  Future<void>? _closing;

  /// Whether [close] has started.
  bool get isClosed => _closing != null;

  /// A new bridge over the core.
  ApplicationBridge bridge() {
    if (_closing != null) {
      throw StateError('The application core is closed.');
    }
    final bridge = ApplicationBridge(core);
    _bridges.add(bridge);
    // A bridge its reader disposed is forgotten once it has drained.
    unawaited(
      bridge._disposedFuture.then((_) async {
        await bridge.drain();
        _bridges.remove(bridge);
      }),
    );
    return bridge;
  }

  /// Dispose every bridge, wait until each has drained, then close the
  /// core. Idempotent: a second call waits for the first.
  Future<void> close() => _closing ??= () async {
    final bridges = List.of(_bridges);
    for (final bridge in bridges) {
      bridge.dispose();
    }
    try {
      await Future.wait([for (final bridge in bridges) bridge.drain()]);
    } finally {
      _bridges.clear();
      await core.close();
    }
  }();
}

/// PDF title, author and first-page cover through the reader's PDF engine.
final class PdfEngineInspector implements BookInspector {
  const PdfEngineInspector(this._engine);

  final PdfEngine _engine;

  /// Every engine failure, including one from initialising PDFium, from
  /// reading metadata or from disposing, becomes a [CoreException], so a bad
  /// PDF fails only its own import item. A cover that fails to render is
  /// dropped.
  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    try {
      final document = await openPdfDocument(_engine, path);
      try {
        cancellation.throwIfCancelled();
        final info = await document.info();
        cancellation.throwIfCancelled();
        return BookMetadata(
          title: info.title,
          author: info.author,
          publication: _pdfPublication(info),
          cover: await _pdfCover(document),
        );
      } finally {
        try {
          await document.dispose();
        } on Exception {
          // The document is unusable either way; inspection's result stands.
        }
      }
    } on CoreException catch (error) {
      if (error.kind == CoreErrorKind.passwordRequired) {
        return const BookMetadata(protection: BookProtection.password);
      }
      if (error.kind == CoreErrorKind.protected) {
        return const BookMetadata(protection: BookProtection.drm);
      }
      rethrow;
    } on PdfEngineLimitException catch (error) {
      throw CoreException.limitExceeded(error.message);
    } on PdfEngineException catch (error) {
      throw CoreException.malformed(error.message);
    } on Exception catch (error) {
      throw CoreException(
        CoreErrorKind.inaccessible,
        'The PDF engine could not read the file: $error',
      );
    }
  }
}

/// The first page rendered into a cover thumbnail, or null when it cannot
/// be rendered.
Future<Uint8List?> _pdfCover(PdfEngineDocument document) async {
  try {
    final size = document.pageSize(0);
    if (size.width <= 0 || size.height <= 0) return null;
    final scale = [
      coverMaxWidth / size.width,
      coverMaxHeight / size.height,
    ].reduce((a, b) => a < b ? a : b);
    final page = await document.render(0, scale);
    return coverThumbnailFromRgba(page.width, page.height, page.pixels);
  } on Exception {
    return null;
  }
}

/// An unopened PDF's title, author and first-page cover, read through its
/// location's byte ranges by the reader's PDF engine.
///
/// The engine reads the file through [PreviewRanges], at most
/// [maxPreviewPdfReadBytes] of it. A file that needs more, one the engine
/// cannot read, or a password-protected one fails as a [CoreException], so
/// it is recorded as not previewable; a read the location failed, or a
/// cancelled one, fails with that error instead, so it is tried again later.
final class PdfEnginePreviewer implements BookPreviewer {
  const PdfEnginePreviewer(
    this._engine, {
    this.budget = maxPreviewPdfReadBytes,
  });

  final PdfEngine _engine;
  final int budget;

  static int _sources = 0;

  @override
  Future<BookMetadata> preview(
    LibraryLocation location,
    LocationEntry entry, {
    CancellationToken? cancellation,
  }) async {
    final engine = _engine;
    if (engine is! RangedPdfEngine) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'The PDF engine cannot read a file in parts.',
      );
    }
    cancellation.throwIfCancelled();
    final size =
        entry.size ??
        (await location.stat(entry.key, cancellation: cancellation)).size;
    if (size == null) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'The file has no known size.',
      );
    }
    final ranges = PreviewRanges(
      location,
      entry.key,
      size,
      budget: budget,
      cancellation: cancellation,
    );
    // The engine sees a failed read only as a document it cannot read.
    Never failed(Object error) {
      if (ranges.failure case final failure?) throw failure;
      if (ranges.exceeded) {
        throw CoreException.limitExceeded(
          'The PDF needs more than $budget bytes to preview.',
        );
      }
      throw switch (error) {
        CoreException() => error,
        PdfEnginePasswordException() => const CoreException(
          CoreErrorKind.passwordRequired,
          'The PDF needs a password.',
        ),
        PdfEngineLimitException(:final message) => CoreException.limitExceeded(
          message,
        ),
        PdfEngineException(:final message) => CoreException.malformed(message),
        _ => CoreException.malformed('The PDF cannot be read: $error'),
      };
    }

    final PdfEngineDocument document;
    try {
      document = await engine.openRanged(
        size,
        ranges.read,
        sourceName: 'shosai-preview:${++_sources}',
      );
    } on PdfEngineProtectedException catch (error) {
      if (ranges.failure != null || ranges.exceeded) failed(error);
      cancellation.throwIfCancelled();
      return const BookMetadata(protection: BookProtection.drm);
    } on PdfEnginePasswordException catch (error) {
      if (ranges.failure != null || ranges.exceeded) failed(error);
      cancellation.throwIfCancelled();
      return const BookMetadata(protection: BookProtection.password);
    } catch (error) {
      failed(error);
    }
    try {
      cancellation.throwIfCancelled();
      final PdfDocumentInfo info;
      try {
        info = await document.info();
      } catch (error) {
        failed(error);
      }
      cancellation.throwIfCancelled();
      final cover = await _pdfCover(document);
      // PDFium renders what it could read of a page whose bytes it was
      // refused, so a page that met a failed read is not trusted as a cover:
      // the file is the same as one the engine could not open.
      if (ranges.failure != null || ranges.exceeded) {
        failed(StateError('The first page could not be read.'));
      }
      return BookMetadata(
        title: info.title,
        author: info.author,
        cover: cover,
        publication: _pdfPublication(info),
      );
    } finally {
      try {
        await document.dispose();
      } on Exception {
        // The preview's result stands.
      }
    }
  }
}

/// [ShosaiRecords] over a [ShosaiCore]. Library books open into
/// [_documents].
final class CoreRecords implements ShosaiRecords {
  CoreRecords(this._core, this._documents);

  final ShosaiCore _core;
  final OpenDocuments _documents;

  ({String query, bool notesOnly, bool textOnly, bool hideAdult, int revision})?
  _facetQuery;
  Set<int> _facetMatches = const {};

  /// The core cancellation behind each bridge cancellation id the records
  /// were given, until the id is released.
  final Map<BigInt, CancellationToken> _tokens = {};

  /// The operations running, for [drain].
  final Set<Future<void>> _running = {};
  var _closed = false;

  CancellationToken _token(BigInt id) {
    if (_closed) return CancellationToken()..cancel();
    return _tokens.putIfAbsent(id, CancellationToken.new);
  }

  /// Cancel the records operation running under [id].
  void cancel(BigInt id) => _token(id).cancel();

  void release(BigInt id) => _tokens.remove(id);

  /// Cancel every operation and admit no more cancellable work: a later
  /// cancellation id is cancelled from the start.
  void _close() {
    _closed = true;
    for (final token in _tokens.values) {
      token.cancel();
    }
    _tokens.clear();
  }

  /// Completes when no operation these records started is running.
  Future<void> drain() async {
    while (_running.isNotEmpty) {
      await Future.wait(List.of(_running));
    }
  }

  /// Run [body] as a tracked operation, reporting a core failure as the
  /// bridge error the controllers present.
  Future<T> _guard<T>(Future<T> Function() body) {
    final result = _bridgeErrors(body);
    late final Future<void> tracked;
    tracked = result.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      _running.remove(tracked);
    });
    _running.add(tracked);
    return result;
  }

  /// The content key of a document opened outside the library: the hash of
  /// the snapshot it reads, so its annotations follow its bytes.
  AnnotatedContent _content(FlutterDocumentSummary document) {
    final opened = _documents[document.handle];
    return AnnotatedContent(
      contentHash: opened.contentHash,
      format: _bookFormat(document.format),
      title: _contentTitle(document.title, opened.path),
    );
  }

  /// Reinspect only migrated records. Shelf pages read local files only;
  /// opening may resolve a granted source, through its normal admission path.
  Future<Book> _classifyBook(
    Book book,
    CancellationToken cancellation, {
    bool localOnly = false,
  }) async {
    if (book.protectionChecked || (localOnly && book.located)) return book;
    Future<Book> inspect(String path) async {
      await _core.library.refreshProtection(
        book.id,
        path,
        cancellation: cancellation,
      );
      return await _core.library.get(book.id) ??
          (throw const CoreException.notFound(
            'The book is not in the library.',
          ));
    }

    if (localOnly) {
      try {
        return await inspect(book.path);
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
        // A missing/changed file stays on the shelf and can be retried on open.
        return book;
      }
    }
    return _core.folders.withBookFile(
      book,
      inspect,
      cancellation: cancellation,
    );
  }

  @override
  List<GenreTaxonomyValue> get genreTaxonomy => _core.taxonomy;

  @override
  Future<Set<int>?> librarySearchBookIds({
    required List<String> genres,
    Map<String, String> genreKinds = const {},
    bool notesOnly = false,
    required BigInt cancellationId,
  }) => _guard(() async {
    final cancellation = _token(cancellationId);
    final hideAdult = await _core.librarySettings.loadHideAdult();
    cancellation.throwIfCancelled();
    if (genres.isEmpty && !notesOnly && !hideAdult) return null;
    final index = await _core.search.genreIndex(
      genreTaxonomy,
      hideAdult: hideAdult,
      notesOnly: notesOnly,
      cancellation: cancellation,
    );
    return index.matching(genres, genreKinds: genreKinds);
  });

  @override
  Future<GenreFacets> librarySearchFacets({
    required String query,
    required List<String> genres,
    Map<String, String> genreKinds = const {},
    int? libraryRevision,
    bool notesOnly = false,
    bool textOnly = false,
    required BigInt cancellationId,
  }) => _guard(() async {
    query = query.trim();
    final hideAdult = await _core.librarySettings.loadHideAdult();
    final index = await _core.search.genreIndex(
      genreTaxonomy,
      notesOnly: notesOnly && query.isEmpty,
      hideAdult: hideAdult,
      cancellation: _token(cancellationId),
    );
    if (query.isEmpty) return index.facets(genres, genreKinds: genreKinds);
    final key = (
      query: query,
      notesOnly: notesOnly,
      textOnly: textOnly,
      hideAdult: hideAdult,
      revision: libraryRevision ?? 0,
    );
    if (libraryRevision != null && key == _facetQuery) {
      return index.facets(
        genres,
        genreKinds: genreKinds,
        matchingBooks: _facetMatches,
      );
    }
    final cancellation = _token(cancellationId);
    final visible = index.books.keys.toSet();
    final matches = <int>{};
    if (!notesOnly) {
      matches.addAll(
        (await _core.search.matchingTitleBooks(query)).intersection(visible),
      );
      cancellation.throwIfCancelled();
      matches.addAll(
        await _core.search.matchingTextBooks(
          query,
          bookIds: visible,
          read: (book, read) => _readBookText(book, read, cancellation),
          cancellation: cancellation,
        ),
      );
    }
    if (!textOnly) {
      final notes = await _core.search.matchingNoteBooks(
        query,
        bookIds: visible,
        cancellation: cancellation,
      );
      matches.addAll(notes);
    }
    cancellation.throwIfCancelled();
    if (libraryRevision != null) {
      _facetQuery = key;
      _facetMatches = matches;
    }
    return index.facets(genres, genreKinds: genreKinds, matchingBooks: matches);
  });

  @override
  Future<FlutterLibraryPage> libraryPage({
    String? query,
    Set<int>? bookIds,
    FlutterBookFormat? format,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) => _guard(() async {
    final cancellation = _token(cancellationId);
    cancellation.throwIfCancelled();
    final page = await _core.library.page(
      query: query,
      bookIds: bookIds,
      format: format == null ? null : _bookFormat(format),
      sort: LibrarySort.values.byName(sort.name),
      limit: limit,
      offset: offset,
      hideAdult: await _core.librarySettings.loadHideAdult(),
    );
    final books = <Book>[];
    for (final book in page.books) {
      cancellation.throwIfCancelled();
      books.add(await _classifyBook(book, cancellation, localOnly: true));
    }
    final continuing = switch (page.continueReading) {
      final book? => await _classifyBook(book, cancellation, localOnly: true),
      null => null,
    };
    final notes = switch (continuing) {
      final book? => await _core.annotations.summary(book.id),
      null => null,
    };
    _token(cancellationId).throwIfCancelled();
    return FlutterLibraryPage(
      books: [for (final book in books) _libraryBook(book)],
      hasMore: page.hasMore,
      bookCount: page.bookCount,
      continueReading: switch (continuing) {
        final book? => _libraryBook(book),
        null => null,
      },
      continueReadingNotes: switch (notes) {
        final notes? => FlutterNotesSummary(
          count: notes.count,
          latest: notes.latest,
        ),
        null => null,
      },
    );
  });

  @override
  Future<Uint8List?> libraryCover({
    required int bookId,
    required BigInt cancellationId,
  }) => _guard(() async {
    _token(cancellationId).throwIfCancelled();
    return _core.library.cover(bookId);
  });

  @override
  Future<FlutterLibraryNotesPage> libraryNotes({
    required int limit,
    required int offset,
    List<int>? after,
    required BigInt cancellationId,
  }) => _guard(() async {
    final page = await _core.annotations.libraryNotes(
      offset: offset,
      limit: limit,
      after: after,
      cancellation: _token(cancellationId),
    );
    return FlutterLibraryNotesPage(
      books: [
        for (final book in page.books)
          FlutterBookNotes(
            book: _libraryBook(book.book),
            notes: [for (final note in book.notes) _noteEntry(note)],
          ),
      ],
      hasMore: page.hasMore,
      changed: page.changed,
    );
  });

  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) => _guard(() async {
    final report = await _core.library.importPaths(
      [for (final key in pathKeys) pdfPathFromKey(key)],
      managed: managed,
      cancellation: _token(cancellationId),
    );
    return _importReport(report, pathKeys);
  });

  @override
  Future<FlutterImportReport> saveHandedBooks({
    required List<String> pathKeys,
    List<String>? names,
    required BigInt cancellationId,
  }) => _guard(() async {
    final report = await _core.folders.saveHandedBooks(
      [for (final key in pathKeys) pdfPathFromKey(key)],
      names: names,
      cancellation: _token(cancellationId),
    );
    return _importReport(report, pathKeys);
  });

  @override
  Future<FlutterImportReport> importDirectory({
    required String pathKey,
    required bool managed,
    required BigInt cancellationId,
  }) => _guard(() async {
    final report = await _core.library.importDirectory(
      pdfPathFromKey(pathKey),
      managed: managed,
      cancellation: _token(cancellationId),
    );
    return _importReport(report, null);
  });

  @override
  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({
    required int bookId,
  }) => _guard(() async {
    final outcome = await _core.library.remove(bookId);
    return FlutterLibraryRemoveOutcome(
      removed: outcome.removed,
      managedFileDeletionPending: outcome.managedFileDeletionPending,
    );
  });

  @override
  Future<FlutterReaderSettings> loadReaderSettings({
    required BigInt cancellationId,
  }) => _guard(() async {
    _token(cancellationId).throwIfCancelled();
    final settings = await _core.settings.load();
    final sort = await _core.librarySettings.loadSort();
    final layout = await _core.librarySettings.loadLayout();
    final view = await _core.librarySettings.loadView();
    return FlutterReaderSettings(
      continuous: settings.continuous,
      theme: settings.theme.name,
      epubFontSize: settings.epubFontSize,
      epubLineSpacing: settings.epubLineSpacing,
      pdfZoom: settings.pdfZoom,
      pdfFit: settings.pdfFit == null
          ? null
          : FlutterPdfFit.values.byName(settings.pdfFit!.name),
      twoPages: settings.twoPages,
      comicsRightToLeft: settings.comicsRightToLeft,
      pageTurn: FlutterPageTurn.values.byName(settings.pageTurn.name),
      progress: FlutterReaderProgress.values.byName(settings.progress.name),
      zonesHintDismissed: settings.zonesHintDismissed,
      librarySort: FlutterLibrarySort.values.byName(sort.name),
      libraryLayout: FlutterLibraryLayout.values.byName(layout.name),
      libraryView: FlutterLibraryView.values.byName(view.name),
      groupSeries: await _core.librarySettings.loadGroupSeries(),
      showAdultBooks: await _core.librarySettings.loadShowAdult(),
      hideAdultBooks: await _core.librarySettings.loadHideAdult(),
    );
  });

  @override
  Future<void> saveReaderSettings({required FlutterReaderSettings value}) =>
      _guard(() async {
        final theme = ReaderTheme.values
            .where((theme) => theme.name == value.theme)
            .firstOrNull;
        if (theme == null) {
          throw CoreException.invalidRequest(
            'Unknown reader theme: ${value.theme}',
          );
        }
        await _core.settings.save(
          ReaderSettings(
            continuous: value.continuous,
            theme: theme,
            epubFontSize: value.epubFontSize,
            epubLineSpacing: value.epubLineSpacing,
            pdfZoom: value.pdfZoom,
            pdfFit: value.pdfFit == null
                ? null
                : PdfFit.values.byName(value.pdfFit!.name),
            twoPages: value.twoPages,
            comicsRightToLeft: value.comicsRightToLeft,
            pageTurn: ReaderPageTurn.values.byName(value.pageTurn.name),
            progress: ReaderProgress.values.byName(value.progress.name),
            zonesHintDismissed: value.zonesHintDismissed,
          ),
        );
        await _core.librarySettings.saveSort(
          LibrarySort.values.byName(value.librarySort.name),
        );
        await _core.librarySettings.saveLayout(
          LibraryLayout.values.byName(value.libraryLayout.name),
        );
        await _core.librarySettings.saveView(
          LibraryView.values.byName(value.libraryView.name),
        );
        await _core.librarySettings.saveGroupSeries(value.groupSeries);
        await _core.librarySettings.saveShowAdult(value.showAdultBooks);
        await _core.librarySettings.saveHideAdult(value.hideAdultBooks);
      });

  @override
  Future<FlutterOpenBooks?> loadOpenBooks() => _guard(() async {
    final loaded = await _core.openBooks.load();
    if (loaded == null) return null;
    return (
      books: [
        for (final open in loaded.books)
          (
            book: _libraryBook(open.book),
            path: open.path,
            bookId: open.openBookId,
          ),
      ],
      current: loaded.current,
      reading: loaded.reading,
    );
  });

  @override
  Future<void> saveOpenBooks(FlutterOpenBooks value) => _guard(
    () => _core.openBooks.save(
      OpenBooksSession(
        books: [
          for (final open in value.books)
            (
              bookId: open.book.bookId,
              path: open.path,
              openBookId: open.bookId,
            ),
        ],
        current: value.current,
        reading: value.reading,
      ),
    ),
  );

  @override
  Future<FlutterDocumentSummary> openLibraryBook({
    required int bookId,
    required BigInt cancellationId,
  }) => _guard(() async {
    if (_documents.isClosed) {
      throw const CoreException.invalidRequest('The bridge is disposed.');
    }
    final book = await _core.library.get(bookId);
    if (book == null) {
      throw const CoreException.notFound('The book is not in the library.');
    }
    // The document reads one snapshot of the file and checks it against the
    // book's content hash: what was verified is what is parsed, rendered,
    // searched and annotated.
    try {
      final opened = await _core.folders.withBookFile(
        book,
        (path) => _documents.open(
          path,
          format: book.format,
          expected: (
            bookId: bookId,
            title: book.title,
            contentHash: book.contentHash,
          ),
          cancellation: _token(cancellationId),
        ),
        cancellation: _token(cancellationId),
      );
      // A comic learns its series facts, its Manga field among them, from
      // the bytes just opened (RFD 24): a file in connected storage with no
      // copy on the device is read for it by nothing else. It finishes while
      // the open still owns its snapshot, before the reader can release it,
      // and before the shelf refreshes when the reader closes. Only a book
      // whose facts are missing reads anything, and a failure leaves it as
      // it was.
      if (opened.snapshotPath case final path?
          when book.format == BookFormat.cbz || book.format == BookFormat.cbr) {
        final cancellation = _token(cancellationId);
        try {
          await _core.library.learnSeriesFromOpened(bookId, path, cancellation);
        } on Object catch (_) {
          // A failed read leaves the book as it was, to be learned at the
          // next open or ordinary preview; a cancellation is reported below.
        }
        // An open cancelled, or a bridge disposed, while it learned admits no
        // document.
        if (cancellation.isCancelled || _documents.isClosed) {
          _documents.release(opened.summary.handle);
          throw const CoreException(
            CoreErrorKind.cancelled,
            'The open was cancelled.',
          );
        }
      }
      return opened.summary;
    } on CoreException catch (error) {
      if (error.kind == CoreErrorKind.notFound) {
        throw CoreException.notFound('The book file is missing: ${book.path}');
      }
      rethrow;
    }
  });

  @override
  Future<void> markBookOpened({required FlutterDocumentHandle document}) =>
      // The bytes the open verified, never a book ID a later book may reuse.
      _guard(() async {
        // Both digests of those bytes, so a listed copy known by either is
        // New no longer without reading any file. The folder file opened by
        // its own path is read alone; other copies are read at the next scan.
        final open = _documents[document];
        await _core.locations.markOpened(
          open.contentHash,
          size: open.size,
          dropboxHash: await open.dropboxHash(),
        );
        await _core.folders.settleOpened(open.path);
      });

  @override
  Future<FlutterReadingState?> loadReadingState({
    required int bookId,
    required BigInt cancellationId,
  }) => _guard(() async {
    _token(cancellationId).throwIfCancelled();
    final position = await _core.readingState.load(bookId);
    return position == null
        ? null
        : FlutterReadingState(
            unit: BigInt.from(position.unit),
            offset: position.offset == null
                ? null
                : BigInt.from(position.offset!),
            zoom: position.zoom,
            manualZoom: position.manualZoom,
            pdfY: position.pdfY,
            pdfX: position.pdfX,
            pdfFit: position.pdfFit == null
                ? null
                : FlutterPdfFit.values.byName(position.pdfFit!.name),
            rightToLeft: position.rightToLeft,
            twoPages: position.twoPages,
            continuous: position.continuous,
          );
  });

  @override
  Future<void> saveReadingState({
    required int bookId,
    required FlutterReadingState value,
    required BigInt unitCount,
  }) => _guard(
    () => _core.readingState.save(
      bookId,
      ReadingPosition(
        unit: value.unit.toInt(),
        offset: value.offset?.toInt(),
        zoom: value.zoom,
        manualZoom: value.manualZoom,
        pdfY: value.pdfY,
        pdfX: value.pdfX,
        pdfFit: value.pdfFit == null
            ? null
            : PdfFit.values.byName(value.pdfFit!.name),
        rightToLeft: value.rightToLeft,
        twoPages: value.twoPages,
        continuous: value.continuous,
      ),
      unitCount: unitCount.toInt(),
      lastUnit: value.lastUnit?.toInt(),
      progress: value.progress,
    ),
  );

  @override
  Future<List<FlutterBookmark>> listBookmarks({
    required int bookId,
    required BigInt cancellationId,
  }) => _guard(() async {
    _token(cancellationId).throwIfCancelled();
    return [
      for (final bookmark in await _core.bookmarks.list(bookId))
        _bookmark(bookmark, bookId),
    ];
  });

  @override
  Future<FlutterBookmark?> toggleBookmark({
    required int bookId,
    required BigInt unit,
    BigInt? offset,
    String? title,
  }) => _guard(() async {
    final bookmark = await _core.bookmarks.toggle(
      bookId,
      unit.toInt(),
      offset: offset?.toInt(),
      title: title,
    );
    return bookmark == null ? null : _bookmark(bookmark, bookId);
  });

  @override
  Future<void> deleteBookmark({required int id}) =>
      _guard(() => _core.bookmarks.delete(id));

  @override
  Future<String> exportBookmarks({required int bookId}) =>
      _guard(() => _core.bookmarks.exportMarkdown(bookId));

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentSummary document,
    required ReaderText text,
    required double scale,
    required BigInt cancellationId,
  }) => _guard(() async {
    // A comic's pages have no text, so it is never annotated.
    if (!document.format.hasText) return const <FlutterAnnotation>[];
    final bookId = document.bookId;
    final cancellation = _token(cancellationId);
    // A library book's annotations are its document's; a file opened
    // directly keeps those of the content it read.
    final resolved = bookId == null
        ? await _core.annotations.listInContent(
            _content(document),
            text,
            kinds: const {AnnotationKind.highlight},
            cancellation: cancellation,
            textVersion:
                libraryTextVersions[BookFormat.values.byName(
                  document.format.name,
                )]!,
          )
        : await _core.annotations.list(
            bookId,
            text,
            kinds: const {AnnotationKind.highlight},
            cancellation: cancellation,
            textVersion:
                libraryTextVersions[BookFormat.values.byName(
                  document.format.name,
                )]!,
          );
    final originals = <String, Book?>{};
    for (final hash in resolved.map((r) => r.annotation.contentHash).toSet()) {
      originals[hash] = await _core.library.withContent(hash);
      cancellation.throwIfCancelled();
    }
    return [
      for (final item in resolved)
        _annotation(
          item,
          scale,
          original: originals[item.annotation.contentHash],
          targetHash: _content(document).contentHash,
        ),
    ];
  });

  @override
  Future<FlutterAnnotation> createAnnotation({
    required FlutterDocumentSummary document,
    required FlutterSelectionSurface surface,
    required BigInt unit,
    required BigInt start,
    required BigInt end,
    required double displayScale,
    required FlutterHighlightColor color,
    String? body,
    required BigInt cancellationId,
  }) => _guard(() async {
    final bookId = document.bookId;
    final content = bookId == null ? _content(document) : null;
    if (!displayScale.isFinite || displayScale <= 0) {
      throw const CoreException.invalidRequest(
        'The annotation display scale must be finite and positive.',
      );
    }
    _token(cancellationId).throwIfCancelled();
    final selection = switch (document.format) {
      FlutterBookFormat.epub => EpubTextSelection(
        spineIndex: unit.toInt(),
        resourcePath:
            surface.resourcePath ??
            (throw const CoreException.invalidRequest(
              'The EPUB selection has no resource path.',
            )),
        text: surface.text,
        start: start.toInt(),
        end: end.toInt(),
      ),
      FlutterBookFormat.pdf => _pdfSelection(
        surface,
        unit.toInt(),
        start.toInt(),
        end.toInt(),
        displayScale,
      ),
      FlutterBookFormat.cbz ||
      FlutterBookFormat.cbr => throw const CoreException(
        CoreErrorKind.unsupported,
        'Comic pages have no text to highlight.',
      ),
    };
    final created = content != null
        ? await _core.annotations.createInContent(
            content,
            selection,
            color: _highlightColor(color),
            body: body,
          )
        : await _core.annotations.create(
            bookId!,
            selection,
            color: _highlightColor(color),
            body: body,
          );
    return _annotation(created, displayScale);
  });

  @override
  Future<bool> updateAnnotation({
    required FlutterDocumentSummary document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  }) => _guard(
    () => switch (document.bookId) {
      null => _core.annotations.updateInContent(
        _content(document),
        id,
        color: _highlightColor(color),
        body: body,
      ),
      final bookId => _core.annotations.update(
        bookId,
        id,
        color: _highlightColor(color),
        body: body,
      ),
    },
  );

  @override
  Future<bool> deleteAnnotation({
    required FlutterDocumentSummary document,
    required String id,
  }) => _guard(
    () => switch (document.bookId) {
      null => _core.annotations.deleteInContent(_content(document), id),
      final bookId => _core.annotations.delete(bookId, id),
    },
  );

  @override
  Future<List<FlutterNote>> listNotes({
    required FlutterDocumentSummary document,
    required ReaderText text,
    required BigInt cancellationId,
  }) => _guard(() async {
    if (!document.format.hasText) return const <FlutterNote>[];
    const kinds = {AnnotationKind.pageNote, AnnotationKind.bookNote};
    final cancellation = _token(cancellationId);
    final resolved = switch (document.bookId) {
      null => await _core.annotations.listInContent(
        _content(document),
        text,
        kinds: kinds,
        cancellation: cancellation,
        textVersion:
            libraryTextVersions[BookFormat.values.byName(
              document.format.name,
            )]!,
      ),
      final bookId => await _core.annotations.list(
        bookId,
        text,
        kinds: kinds,
        cancellation: cancellation,
        textVersion:
            libraryTextVersions[BookFormat.values.byName(
              document.format.name,
            )]!,
      ),
    };
    // Book notes first, then page notes in reading order; notes at one
    // place stay in the order they were written.
    final originals = <String, Book?>{};
    for (final hash in resolved.map((r) => r.annotation.contentHash).toSet()) {
      originals[hash] = await _core.library.withContent(hash);
      cancellation.throwIfCancelled();
    }
    final notes = [
      for (final item in resolved)
        _note(
          item,
          original: originals[item.annotation.contentHash],
          targetHash: _content(document).contentHash,
        ),
    ];
    int place(BigInt? value) => value?.toInt() ?? -1;
    final order = [for (var i = 0; i < notes.length; i++) i]
      ..sort((i, j) {
        final (a, b) = (notes[i], notes[j]);
        return switch (place(a.unit).compareTo(place(b.unit))) {
          0 => switch (place(a.offset).compareTo(place(b.offset))) {
            0 => i.compareTo(j),
            final byOffset => byOffset,
          },
          final byUnit => byUnit,
        };
      });
    return [for (final i in order) notes[i]];
  });

  @override
  Future<FlutterNote> createNote({
    required FlutterDocumentSummary document,
    required ReaderText text,
    BigInt? unit,
    BigInt? offset,
    required String body,
    required BigInt cancellationId,
  }) => _guard(() async {
    final cancellation = _token(cancellationId);
    final NoteAnchor anchor;
    if (unit == null) {
      anchor = const BookAnchor();
    } else if (document.format == FlutterBookFormat.pdf) {
      anchor = PdfPageAnchor(unit.toInt());
    } else {
      // A page note keeps its chapter's path, so a reordered spine does not
      // move it to another chapter.
      final chapter = await text.unitText(
        unit.toInt(),
        cancellation: cancellation,
      );
      anchor = EpubPlaceAnchor(
        spineIndex: unit.toInt(),
        resourcePath: chapter?.resourcePath,
        offset: offset?.toInt() ?? 0,
      );
    }
    cancellation.throwIfCancelled();
    final created = switch (document.bookId) {
      null => await _core.annotations.createNoteInContent(
        _content(document),
        anchor,
        body,
      ),
      final bookId => await _core.annotations.createNote(bookId, anchor, body),
    };
    return _note(created);
  });

  @override
  Future<bool> updateNote({
    required FlutterDocumentSummary document,
    required String id,
    required String body,
  }) => _guard(
    () => switch (document.bookId) {
      null => _core.annotations.updateNoteInContent(
        _content(document),
        id,
        body,
      ),
      final bookId => _core.annotations.updateNote(bookId, id, body),
    },
  );

  @override
  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentSummary target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  }) => _guard(() async {
    final bookId = target.bookId;
    if (bookId == null) {
      return const FlutterAnnotationAssociationSourcePage(sources: []);
    }
    final page = await _core.annotations.associationSources(
      bookId,
      cursor: cursor,
      limit: limit.toInt(),
      cancellation: _token(cancellationId),
    );
    return FlutterAnnotationAssociationSourcePage(
      sources: [
        for (final source in page.sources)
          FlutterAnnotationAssociationSource(
            versionId: source.versionId,
            format: target.format,
            // The title the book had when that content was annotated: what
            // the person recognizes, now that books are known by content.
            localPath: source.title,
            // Only versions with this fingerprint are offered as sources.
            fingerprintAlgorithm: fingerprintAlgorithm,
            fingerprintVersion: fingerprintVersion,
            fingerprint: _hexBytes(source.contentHash),
            liveAnnotations: BigInt.from(source.liveAnnotations),
          ),
      ],
      nextCursor: page.nextCursor,
      previousCursor: page.previousCursor,
    );
  });

  @override
  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentSummary target,
    required BigInt cancellationId,
  }) => _guard(() async {
    _token(cancellationId).throwIfCancelled();
    final outcome = await _core.annotations.associate(
      sourceVersionId,
      _annotatedBook(target),
    );
    return switch (outcome) {
      AssociationOutcome.associated =>
        FlutterAnnotationAssociationOutcome.associated,
      AssociationOutcome.alreadyAssociated =>
        FlutterAnnotationAssociationOutcome.alreadyAssociated,
    };
  });

  @override
  Future<List<FlutterBookNoteHits>> searchLibraryNotes({
    required String query,
    int? bookId,
    Set<int>? bookIds,
    required BigInt cancellationId,
  }) => _guard(() async {
    final books = await _core.search.notes(
      query,
      bookId: bookId,
      bookIds: bookIds,
      cancellation: _token(cancellationId),
    );
    return [
      for (final book in books)
        FlutterBookNoteHits(
          book: _libraryBook(book.book),
          hits: [
            for (final hit in book.hits)
              FlutterNoteHit(
                note: _noteEntry(hit.note),
                matches: [
                  for (final match in hit.matches)
                    FlutterNoteMatch(
                      field: FlutterNoteField.values.byName(match.field.name),
                      offset: match.offset,
                      length: match.length,
                    ),
                ],
              ),
          ],
        ),
    ];
  });

  @override
  Future<void> searchLibraryText({
    required String query,
    int? bookId,
    Set<int>? bookIds,
    required void Function(FlutterBookTextHits hits) onBook,
    required BigInt cancellationId,
  }) => _guard(() async {
    final cancellation = _token(cancellationId);
    await for (final hits in _core.search.text(
      query,
      bookId: bookId,
      bookIds: bookIds,
      read: (book, read) => _readBookText(book, read, cancellation),
      cancellation: cancellation,
    )) {
      onBook(
        FlutterBookTextHits(
          book: _libraryBook(hits.book),
          matches: [for (final match in hits.matches) _searchMatch(match)],
          more: hits.more,
          partial: hits.partial,
          error: hits.error?.message,
        ),
      );
    }
  });

  /// Open library [book] as the reader would, hand its text to [read], then
  /// release it.
  Future<void> _readBookText(
    Book book,
    Future<void> Function(UnitTextSource text) read,
    CancellationToken cancellation,
  ) async {
    final opened = await _locationErrors(
      () => _core.folders.withBookFile(
        book,
        (path) => _documents.open(
          path,
          format: book.format,
          expected: (
            bookId: book.id,
            title: book.title,
            contentHash: book.contentHash,
          ),
          cancellation: cancellation,
        ),
        cancellation: cancellation,
      ),
    );
    try {
      await read(_documentText(opened));
    } finally {
      _documents.release(opened.summary.handle);
    }
  }

  @override
  Future<List<FlutterSearchMatch>> searchDocument({
    required FlutterDocumentSummary document,
    required ReaderText text,
    required String query,
    required BigInt cancellationId,
  }) => _guard(() async {
    final matches = await searchBook(
      text,
      query,
      cancellation: _token(cancellationId),
    );
    return [for (final match in matches) _searchMatch(match)];
  });
}

FlutterSearchMatch _searchMatch(SearchMatch match) => FlutterSearchMatch(
  unit: BigInt.from(match.unit),
  offset: BigInt.from(match.offset),
  length: BigInt.from(match.length),
  context: match.context,
  contextOffset: BigInt.from(match.contextOffset),
);

PublicationMetadata _pdfPublication(PdfDocumentInfo info) =>
    PublicationMetadata(
      title: info.title,
      contributors: [?info.author],
      identifiers: [?info.isbn],
      language: info.language,
      edition: info.edition,
      volume: info.volume,
    );

/// The bridge the application hands its controllers: the documents it opens
/// through the Dart engines, and [records] over the Dart core.
///
/// Disposing it admits no more documents, cancels its operations and
/// releases its documents; [drain] completes when that work has finished.
/// The core outlives every bridge; its [CoreOwner] closes it.
final class ApplicationBridge
    implements
        FlutterBridge,
        RecordsHost,
        CatalogHost,
        CatalogAcquisitionHost,
        LibraryFoldersHost,
        LibraryEditionsHost,
        DocumentAccessHost,
        DownloadStorageHost {
  ApplicationBridge(ShosaiCore core)
    : this._(core, OpenDocuments(core.pdfEngine, core.snapshots));

  ApplicationBridge._(ShosaiCore core, this._documents)
    : records = CoreRecords(core, _documents);

  final OpenDocuments _documents;

  @override
  final CoreRecords records;

  Future<void> writeUserData(String path) => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    await writeUserDataExport(records._core.store, path);
  });

  @override
  CatalogClient get catalog => records._core.catalog;

  @override
  Future<DownloadStorage> downloadStorage() => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    return records._core.fileCache.storage();
  });

  @override
  Future<void> setDownloadLimit(int limit) => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    await records._core.fileCache.setLimit(limit);
  });

  @override
  Future<void> setRemoveUnreadDownloads(bool remove) =>
      records._guard(() async {
        if (records._closed) throw const CoreException.cancelled();
        await records._core.fileCache.setRemoveUnread(remove);
      });

  @override
  Future<List<String>> recentCatalogSearches() => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    final value = await Preferences(records._core.store)
        .get('search.catalog.recent');
    if (value == null) return const [];
    final decoded = jsonDecode(value) as List<dynamic>;
    return List<String>.unmodifiable(decoded.cast<String>());
  });

  @override
  Future<void> saveRecentCatalogSearches(List<String> queries) =>
      records._guard(() async {
        if (records._closed) throw const CoreException.cancelled();
        await Preferences(records._core.store)
            .set('search.catalog.recent', jsonEncode(queries));
      });

  @override
  Future<String?> catalogLayout() => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    return Preferences(records._core.store).get('search.catalog.layout');
  });

  @override
  Future<void> saveCatalogLayout(String layout) => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    await Preferences(records._core.store).set('search.catalog.layout', layout);
  });

  @override
  Future<CatalogSaveOptions> catalogSaveOptions() => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    final options = await folders.saveOptions();
    final labels = [
      for (final (connection: connection, generation: _) in options.locations)
        [
          connection.label,
          connection.directoryLabel,
        ].whereType<String>().where((label) => label.isNotEmpty).join(' — '),
    ];
    final reserved = labels.toSet();
    final uniqueLabels = <String>[];
    for (final label in labels) {
      if (labels.where((other) => other == label).length == 1) {
        uniqueLabels.add(label);
      } else {
        var number = 1;
        while (!reserved.add('$label ($number)')) {
          number++;
        }
        uniqueLabels.add('$label ($number)');
      }
    }
    return (
      locations: [
        for (var i = 0; i < options.locations.length; i++)
          (
            id: options.locations[i].connection.id,
            label: uniqueLabels[i],
            generation: options.locations[i].generation,
            directory: options.locations[i].connection.directory,
          ),
      ],
      selected: options.selected,
    );
  });

  @override
  Future<void> selectCatalogSaveLocation(String? id) =>
      records._guard(() async {
        if (records._closed) throw const CoreException.cancelled();
        await folders.selectSaveLocation(id);
      });

  @override
  Future<CatalogAddedBook> addCatalogBook({
    required String bookId,
    required String catalogId,
    required String editionId,
    required String? locationId,
    required ({int generation, String? directory})? destination,
    required BigInt cancellationId,
    void Function(int received, int? total)? progress,
  }) => records._guard(() async {
    final token = records._token(cancellationId);
    token.throwIfCancelled();
    final result = await records._core.downloads.add(
      bookId: bookId,
      catalogId: catalogId,
      editionId: editionId,
      locationId: locationId,
      destination: destination,
      cancellation: token,
      progress: progress,
    );
    unawaited(records._core.refreshCatalogWorks());
    return (book: _libraryBook(result.book), existing: result.existing);
  });

  @override
  Future<FlutterBookProtection> bookProtection({
    required int bookId,
    required BigInt cancellationId,
  }) => records._guard(() async {
    final cancellation = records._token(cancellationId);
    cancellation.throwIfCancelled();
    final book = await records._core.library.get(bookId);
    if (book == null) {
      throw const CoreException.notFound('The book is not in the library.');
    }
    final classified = await records._classifyBook(book, cancellation);
    cancellation.throwIfCancelled();
    return FlutterBookProtection.values.byName(classified.protection.name);
  });

  @override
  Future<bool> unlockPdf({
    int? bookId,
    required String pathKey,
    String? password,
    required BigInt cancellationId,
  }) => records._guard(() async {
    final cancellation = records._token(cancellationId);
    final book = bookId == null
        ? null
        : await records._core.library.get(bookId);
    if (bookId != null && book == null) {
      throw const CoreException.notFound('The book is not in the library.');
    }
    if (book != null && book.format != BookFormat.pdf) {
      throw const CoreException.invalidRequest('Only PDFs accept passwords.');
    }
    Future<bool> unlock(String path) async {
      final unlocked = await _documents.unlockPdf(
        path,
        password,
        expected: book == null
            ? null
            : (
                bookId: book.id,
                title: book.title,
                contentHash: book.contentHash,
              ),
        cancellation: cancellation,
      );
      if (unlocked && book != null) {
        await records._core.library.refreshMetadata(
          book.id,
          path,
          cancellation: cancellation,
        );
      }
      return unlocked;
    }

    return book == null
        ? unlock(pdfPathFromKey(pathKey))
        : records._core.folders.withBookFile(
            book,
            unlock,
            cancellation: cancellation,
          );
  });

  @override
  LibraryFolders get folders => records._core.folders;

  @override
  LibraryEditions get editions => LibraryEditions(records._core.store);

  @override
  Future<bool> hideAdultBooks() =>
      records._core.librarySettings.loadHideAdult();

  @override
  Future<BookGenres> bookGenres(String hash) => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    return records._core.library.bookGenres(hash);
  });

  @override
  Future<void> setGenreCorrections(
    List<String> hashes,
    Map<String, List<String>?> corrections,
  ) => records._guard(() async {
    if (records._closed) throw const CoreException.cancelled();
    await records._core.library.setGenreCorrections(hashes, corrections);
  });

  /// An event after a background catalog genre pass changed books' genres.
  Stream<void> get catalogGenresChanged => records._core.catalogGenresChanged;

  Future<bool> get seriesBackfill => records._core._seriesBackfill;

  Future<FlutterLibraryPage> editionHero(BigInt cancellationId) =>
      records._guard(() async {
        final cancellation = records._token(cancellationId);
        cancellation.throwIfCancelled();
        final selected = await records._core.library.continueReading(
          hideAdult: await records._core.librarySettings.loadHideAdult(),
        );
        if (selected == null) {
          return const FlutterLibraryPage(books: [], hasMore: false);
        }
        final book = await records._classifyBook(
          selected,
          cancellation,
          localOnly: true,
        );
        final notes = await records._core.annotations.summary(book.id);
        cancellation.throwIfCancelled();
        return FlutterLibraryPage(
          books: const [],
          hasMore: false,
          continueReading: _libraryBook(book),
          continueReadingNotes: FlutterNotesSummary(
            count: notes.count,
            latest: notes.latest,
          ),
        );
      });

  @override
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
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) => records._guard(() async {
    final hideAdult = await records._core.librarySettings.loadHideAdult();
    return _classified(
      () => editions.page(
        sources: sources,
        sourceLocations: sourceLocations,
        query: query,
        format: format,
        sort: sort,
        groupSeries: groupSeries,
        offerSeries: offerSeries,
        seriesId: seriesId,
        offeredSeries: offeredSeries,
        limit: limit,
        offset: offset,
        hideAdult: hideAdult,
        includePossibleMatches: false,
      ),
      limit,
      records._token(cancellationId),
    );
  });

  @override
  Future<EditionPage> collectionPage(
    String collectionId, {
    required List<String> sourceLocations,
    required String query,
    required BookFormat? format,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) => records._guard(() async {
    final hideAdult = await records._core.librarySettings.loadHideAdult();
    return _classified(
      () => editions.collectionPage(
        collectionId,
        sourceLocations: sourceLocations,
        query: query,
        format: format,
        limit: limit,
        offset: offset,
        hideAdult: hideAdult,
      ),
      limit,
      records._token(cancellationId),
    );
  });

  /// Reads a page with [snapshot], classifies its unchecked local books, and
  /// reads it again with what that found.
  Future<EditionPage> _classified(
    Future<EditionPage> Function() snapshot,
    int limit,
    CancellationToken cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final page = await snapshot();
    // Prioritize each visible card's reading file, then make bounded progress
    // through other members. Raw-book offsets do not match grouped shelves.
    final candidates = [
      for (final edition in page.editions) edition.readingFile,
    ].followedBy(page.editions.expand((edition) => edition.files));
    final seen = <int>{};
    var remaining = limit;
    for (final file in candidates) {
      cancellation.throwIfCancelled();
      final book = file.book;
      if (book == null ||
          book.protectionChecked ||
          book.located ||
          !seen.add(book.id)) {
        continue;
      }
      if (remaining-- == 0) break;
      await records._classifyBook(book, cancellation, localOnly: true);
    }
    cancellation.throwIfCancelled();
    // Classification changes no publication facts, so membership/order and
    // reading-file selection stay stable in this refreshed snapshot.
    final refreshed = await snapshot();
    cancellation.throwIfCancelled();
    return refreshed;
  }

  @override
  FlutterLibraryBook editionBook(Book book) => _libraryBook(book);

  @override
  Future<FlutterLibraryBook> admitSourceFile(
    LibrarySourceFile file, {
    CancellationToken? cancellation,
  }) async => _libraryBook(
    await folders.importEntry(
      file.locationId,
      file.entry,
      cancellation: cancellation,
    ),
  );

  var _lastCancellation = BigInt.zero;
  final Set<BigInt> _cancellations = {};
  var _disposed = false;
  final Completer<void> _disposal = Completer<void>();

  Future<void> get _disposedFuture => _disposal.future;

  @override
  BigInt createCancellation() {
    _lastCancellation += BigInt.one;
    _cancellations.add(_lastCancellation);
    return _lastCancellation;
  }

  @override
  bool cancel({required BigInt id}) {
    if (!_cancellations.contains(id)) return false;
    records.cancel(id);
    return true;
  }

  @override
  bool releaseCancellation({required BigInt id}) {
    records.release(id);
    return _cancellations.remove(id);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // Admission first: an open still running is rejected and released when
    // it finishes, instead of publishing a document nobody owns.
    records._close();
    _cancellations.clear();
    _documents.close();
    _disposal.complete();
  }

  @override
  bool get isDisposed => _disposed;

  /// Completes when the operations, opens and releases this bridge started
  /// have finished. Call it after [dispose] to know its resources are gone.
  Future<void> drain() async {
    await Future.wait([records.drain(), _documents.drain()]);
    // A release a finishing operation started.
    await _documents.drain();
  }

  /// How many documents this bridge holds open.
  int get openDocumentCount => _documents.length;

  // Documents.

  @override
  Future<FlutterDocumentSummary> openDocument({
    required FlutterOpenRequest request,
    required BigInt cancellationId,
  }) => records._guard(() async {
    if (_disposed) {
      throw const CoreException.invalidRequest('The bridge is disposed.');
    }
    final opened = await _documents.open(
      pdfPathFromKey(request.pathKey),
      format: switch (request.formatHint) {
        null => null,
        final format => _bookFormat(format),
      },
      cancellation: records._token(cancellationId),
    );
    return opened.summary;
  });

  @override
  Future<FlutterDocumentSummary> openLibraryBook({
    required int bookId,
    required BigInt cancellationId,
  }) => records.openLibraryBook(bookId: bookId, cancellationId: cancellationId);

  @override
  Future<EpubBook> epubBook({
    required FlutterDocumentHandle document,
    required BigInt cancellationId,
  }) => records._guard(() async {
    records._token(cancellationId).throwIfCancelled();
    return _documents[document].epub ??
        (throw const CoreException.invalidRequest(
          'The document is not an EPUB.',
        ));
  });

  @override
  bool releaseDocument({required FlutterDocumentHandle handle}) =>
      _documents.release(handle);

  // Records, served by the Dart core.

  @override
  Future<FlutterLibraryPage> libraryPage({
    String? query,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    FlutterBookFormat? format,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) => records.libraryPage(
    query: query,
    format: format,
    sort: sort,
    limit: limit,
    offset: offset,
    cancellationId: cancellationId,
  );

  @override
  Future<Uint8List?> libraryCover({
    required int bookId,
    required BigInt cancellationId,
  }) => records.libraryCover(bookId: bookId, cancellationId: cancellationId);

  @override
  Future<FlutterLibraryNotesPage> libraryNotes({
    required int limit,
    required int offset,
    List<int>? after,
    required BigInt cancellationId,
  }) => records.libraryNotes(
    limit: limit,
    offset: offset,
    after: after,
    cancellationId: cancellationId,
  );

  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) => records.importPaths(
    pathKeys: pathKeys,
    managed: managed,
    cancellationId: cancellationId,
  );

  @override
  Future<FlutterImportReport> importDirectory({
    required String pathKey,
    required bool managed,
    required BigInt cancellationId,
  }) => records.importDirectory(
    pathKey: pathKey,
    managed: managed,
    cancellationId: cancellationId,
  );

  @override
  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({
    required int bookId,
  }) => records.removeLibraryBook(bookId: bookId);

  @override
  Future<FlutterReaderSettings> loadReaderSettings({
    required BigInt cancellationId,
  }) => records.loadReaderSettings(cancellationId: cancellationId);

  @override
  Future<void> saveReaderSettings({required FlutterReaderSettings value}) =>
      records.saveReaderSettings(value: value);

  @override
  Future<FlutterReadingState?> loadReadingState({
    required int bookId,
    required BigInt cancellationId,
  }) =>
      records.loadReadingState(bookId: bookId, cancellationId: cancellationId);

  @override
  Future<void> saveReadingState({
    required int bookId,
    required FlutterReadingState value,
    required BigInt unitCount,
  }) => records.saveReadingState(
    bookId: bookId,
    value: value,
    unitCount: unitCount,
  );

  @override
  Future<List<FlutterBookmark>> listBookmarks({
    required int bookId,
    required BigInt cancellationId,
  }) => records.listBookmarks(bookId: bookId, cancellationId: cancellationId);

  @override
  Future<FlutterBookmark?> toggleBookmark({
    required int bookId,
    required BigInt unit,
    BigInt? offset,
    String? title,
  }) => records.toggleBookmark(
    bookId: bookId,
    unit: unit,
    offset: offset,
    title: title,
  );

  @override
  Future<void> deleteBookmark({required int id}) =>
      records.deleteBookmark(id: id);

  @override
  Future<String> exportBookmarks({required int bookId}) =>
      records.exportBookmarks(bookId: bookId);

  // Handle-keyed annotations and search, for callers that hold only a
  // document handle (tests and measurement tools). They read the document's
  // own text: PDF pages through an engine document, EPUB chapters from the
  // parsed book. The reader passes its own text to [records] instead.

  OpenDocument _document(FlutterDocumentHandle handle) {
    try {
      return _documents[handle];
    } on CoreException catch (error) {
      throw FlutterBridgeError(
        kind: FlutterBridgeErrorKind.invalidRequest,
        message: error.message,
      );
    }
  }

  ReaderText _text(OpenDocument opened) => _documentText(opened);

  @override
  Future<List<FlutterAnnotation>> listAnnotations({
    required FlutterDocumentHandle document,
    required double scale,
    required BigInt cancellationId,
  }) {
    final opened = _document(document);
    return records.listAnnotations(
      document: opened.summary,
      text: _text(opened),
      scale: scale,
      cancellationId: cancellationId,
    );
  }

  @override
  Future<FlutterAnnotation> createAnnotation({
    required FlutterDocumentHandle document,
    required BigInt unit,
    required BigInt start,
    required BigInt end,
    required double displayScale,
    required FlutterHighlightColor color,
    String? body,
    required BigInt cancellationId,
  }) async {
    final opened = _document(document);
    final FlutterSelectionSurface surface;
    if (opened.epub case final book?) {
      final chapter = unit < BigInt.from(book.chapters.length)
          ? book.chapters[unit.toInt()]
          : throw FlutterBridgeError(
              kind: FlutterBridgeErrorKind.invalidRequest,
              message: 'The EPUB has no chapter $unit.',
            );
      // The chapter's canonical stream, which every EPUB selection indexes.
      surface = FlutterSelectionSurface(
        text: chapter.canonicalText,
        resourcePath: chapter.resource,
        width: 0,
        height: 0,
        copyEligible: true,
        visualLines: const [],
        endpoints: const [],
        graphemeBoundaries: Uint32List(0),
        wordBoundaries: Uint32List(0),
      );
    } else {
      surface = await opened.withPdf(
        (pdf) => pdf.selectionSurface(unit.toInt(), displayScale),
      );
    }
    return records.createAnnotation(
      document: opened.summary,
      surface: surface,
      unit: unit,
      start: start,
      end: end,
      displayScale: displayScale,
      color: color,
      body: body,
      cancellationId: cancellationId,
    );
  }

  @override
  Future<bool> updateAnnotation({
    required FlutterDocumentHandle document,
    required String id,
    required FlutterHighlightColor color,
    String? body,
  }) async => records.updateAnnotation(
    document: _document(document).summary,
    id: id,
    color: color,
    body: body,
  );

  @override
  Future<bool> deleteAnnotation({
    required FlutterDocumentHandle document,
    required String id,
  }) async =>
      records.deleteAnnotation(document: _document(document).summary, id: id);

  @override
  Future<List<FlutterNote>> listNotes({
    required FlutterDocumentHandle document,
    required BigInt cancellationId,
  }) {
    final opened = _document(document);
    return records.listNotes(
      document: opened.summary,
      text: _text(opened),
      cancellationId: cancellationId,
    );
  }

  @override
  Future<FlutterNote> createNote({
    required FlutterDocumentHandle document,
    BigInt? unit,
    BigInt? offset,
    required String body,
    required BigInt cancellationId,
  }) {
    final opened = _document(document);
    return records.createNote(
      document: opened.summary,
      text: _text(opened),
      unit: unit,
      offset: offset,
      body: body,
      cancellationId: cancellationId,
    );
  }

  @override
  Future<bool> updateNote({
    required FlutterDocumentHandle document,
    required String id,
    required String body,
  }) async => records.updateNote(
    document: _document(document).summary,
    id: id,
    body: body,
  );

  @override
  Future<FlutterAnnotationAssociationSourcePage>
  listAnnotationAssociationSources({
    required FlutterDocumentHandle target,
    String? cursor,
    required BigInt limit,
    required BigInt cancellationId,
  }) async => records.listAnnotationAssociationSources(
    target: _document(target).summary,
    cursor: cursor,
    limit: limit,
    cancellationId: cancellationId,
  );

  @override
  Future<FlutterAnnotationAssociationOutcome> associateAnnotationVersion({
    required String sourceVersionId,
    required FlutterDocumentHandle target,
    required BigInt cancellationId,
  }) async => records.associateAnnotationVersion(
    sourceVersionId: sourceVersionId,
    target: _document(target).summary,
    cancellationId: cancellationId,
  );

  @override
  Future<List<FlutterBookNoteHits>> searchLibraryNotes({
    required String query,
    int? bookId,
    required BigInt cancellationId,
  }) => records.searchLibraryNotes(
    query: query,
    bookId: bookId,
    cancellationId: cancellationId,
  );

  @override
  Future<void> searchLibraryText({
    required String query,
    int? bookId,
    required void Function(FlutterBookTextHits hits) onBook,
    required BigInt cancellationId,
  }) => records.searchLibraryText(
    query: query,
    bookId: bookId,
    onBook: onBook,
    cancellationId: cancellationId,
  );

  @override
  Future<List<FlutterSearchMatch>> searchDocument({
    required FlutterDocumentHandle document,
    required String query,
    required BigInt cancellationId,
  }) async {
    final opened = _document(document);
    return records.searchDocument(
      document: opened.summary,
      text: _text(opened),
      query: query,
      cancellationId: cancellationId,
    );
  }
}

/// PDF page text from an engine document opened on the document's snapshot
/// on first use.
/// [opened]'s text as annotations and search read it.
ReaderText _documentText(OpenDocument opened) => switch (opened.epub) {
  null => _LazyPdfText(opened),
  final book => EpubReaderText(
    unitCount: book.chapters.length,
    text: (unit) async => book.chapters[unit].canonicalText,
    resourcePath: (unit) async => book.chapters[unit].resource,
  ),
};

final class _LazyPdfText implements ReaderText {
  const _LazyPdfText(this._opened);

  final OpenDocument _opened;

  @override
  int get unitCount => _opened.summary.logicalUnitCount.toInt();

  @override
  Future<UnitText?> unitText(int unit, {CancellationToken? cancellation}) =>
      _opened.withPdf(
        (pdf) => PdfReaderText(pdf).unitText(unit, cancellation: cancellation),
      );
}

/// Run [body], reporting a location failure as the core error library search
/// records per book.
Future<T> _locationErrors<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on LocationException catch (error) {
    throw CoreException(
      error.failure == LocationFailure.offline
          ? CoreErrorKind.inaccessible
          : CoreErrorKind.notFound,
      _locationMessage(error.failure),
    );
  }
}

String _locationMessage(LocationFailure failure) => switch (failure) {
  LocationFailure.offline =>
    'The book’s location is offline. Try again when it is connected.',
  LocationFailure.revoked =>
    'The book’s location is unavailable. Reconnect the folder to read it.',
  LocationFailure.missing =>
    'The book is missing from its location. Your notes are still here.',
};

Future<T> _bridgeErrors<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on LocationException catch (error) {
    // The controllers present a location failure by its own kind, so the user
    // learns to reconnect the folder rather than to look for a lost file.
    throw FlutterBridgeError(
      kind: switch (error.failure) {
        LocationFailure.offline => FlutterBridgeErrorKind.locationOffline,
        LocationFailure.revoked => FlutterBridgeErrorKind.locationRevoked,
        LocationFailure.missing => FlutterBridgeErrorKind.locationMissing,
      },
      message: _locationMessage(error.failure),
    );
  } on CoreException catch (error) {
    throw FlutterBridgeError(
      kind: switch (error.kind) {
        CoreErrorKind.cancelled => FlutterBridgeErrorKind.cancelled,
        CoreErrorKind.notFound => FlutterBridgeErrorKind.notFound,
        CoreErrorKind.inaccessible => FlutterBridgeErrorKind.inaccessible,
        CoreErrorKind.unsupported => FlutterBridgeErrorKind.unsupported,
        CoreErrorKind.protected => FlutterBridgeErrorKind.protected,
        CoreErrorKind.passwordRequired =>
          FlutterBridgeErrorKind.passwordRequired,
        CoreErrorKind.invalidRequest ||
        CoreErrorKind.conflict => FlutterBridgeErrorKind.invalidRequest,
        CoreErrorKind.malformed => FlutterBridgeErrorKind.malformed,
        CoreErrorKind.limitExceeded => FlutterBridgeErrorKind.limitExceeded,
        CoreErrorKind.storage => FlutterBridgeErrorKind.backendUnavailable,
      },
      message: error.message,
    );
  }
}

/// Association moves annotations between library books' documents.
int _annotatedBook(FlutterDocumentSummary document) =>
    document.bookId ??
    (throw const CoreException.invalidRequest(
      'Only books in the library take annotations from other contents.',
    ));

/// What a directly opened content's annotations are listed under: its
/// title, else its file name.
String _contentTitle(String? title, String path) {
  final name = title?.trim();
  if (name != null && name.isNotEmpty && name.length <= 1024) return name;
  final file = path.split(RegExp(r'[/\\]')).last;
  return file.isEmpty ? 'Untitled' : file;
}

/// A PDF selection of [start]..[end] on [surface], built at [scale]: the
/// character boxes it covers in page points and, when the page text maps to
/// its characters, the text range.
PdfSelection _pdfSelection(
  FlutterSelectionSurface surface,
  int page,
  int start,
  int end,
  double scale,
) {
  final rectangles = <PageRect>[];
  for (final endpoint in surface.endpoints) {
    final character = endpoint.rangeStart.toInt();
    if (character < start || character >= end) continue;
    final rect = endpoint.rect;
    final value = PageRect(
      rect.left / scale,
      rect.top / scale,
      rect.right / scale,
      rect.bottom / scale,
    );
    if (value.isValid && (rectangles.isEmpty || rectangles.last != value)) {
      rectangles.add(value);
    }
  }
  return surface.copyEligible
      ? PdfSelection(
          page: page,
          rectangles: rectangles,
          text: surface.text,
          start: start,
          end: end,
        )
      : PdfSelection(page: page, rectangles: rectangles);
}

FlutterAnnotation _annotation(
  ResolvedAnnotation resolved,
  double scale, {
  Book? original,
  String? targetHash,
}) {
  final stored = resolved.annotation;
  final (start, end) = (resolved.start, resolved.end);
  return FlutterAnnotation(
    id: stored.id,
    unit: BigInt.from(resolved.unit!),
    resolution: _resolution(resolved.resolution),
    fragments: resolved.fragments,
    fromOtherContent: targetHash != null && stored.contentHash != targetHash,
    originalBook: original == null ? null : _libraryBook(original),
    textRange: start == null || end == null
        ? null
        : FlutterAnnotationTextRange(
            start: BigInt.from(start),
            end: BigInt.from(end),
          ),
    quote: stored.quote?.original ?? stored.quote?.exact,
    rectangles: resolved.rectangles.isEmpty
        ? null
        : [
            for (final rectangle in resolved.rectangles)
              FlutterSelectionRect(
                left: rectangle.left * scale,
                top: rectangle.top * scale,
                right: rectangle.right * scale,
                bottom: rectangle.bottom * scale,
              ),
          ],
    color: _flutterColor(stored.color!),
    body: stored.body,
  );
}

FlutterNote _note(
  ResolvedAnnotation resolved, {
  Book? original,
  String? targetHash,
}) {
  final stored = resolved.annotation;
  final unit = resolved.unit;
  return FlutterNote(
    id: stored.id,
    fromOtherContent: targetHash != null && stored.contentHash != targetHash,
    originalBook: original == null ? null : _libraryBook(original),
    kind: stored.kind == AnnotationKind.bookNote
        ? FlutterNoteKind.book
        : FlutterNoteKind.page,
    unit: unit == null ? null : BigInt.from(unit),
    offset: resolved.start == null ? null : BigInt.from(resolved.start!),
    resolution: _resolution(resolved.resolution),
    body: stored.body ?? '',
    modifiedAt: stored.modifiedAt,
  );
}

FlutterAnnotationResolution _resolution(AnnotationResolution resolution) =>
    switch (resolution) {
      AnnotationResolution.exact => FlutterAnnotationResolution.exact,
      AnnotationResolution.recovered => FlutterAnnotationResolution.recovered,
      AnnotationResolution.ambiguous => FlutterAnnotationResolution.ambiguous,
      AnnotationResolution.orphaned => FlutterAnnotationResolution.orphaned,
      AnnotationResolution.incomplete => FlutterAnnotationResolution.incomplete,
    };

HighlightColor _highlightColor(FlutterHighlightColor color) =>
    HighlightColor.values.byName(color.name);

FlutterHighlightColor _flutterColor(HighlightColor color) =>
    FlutterHighlightColor.values.byName(color.name);

FlutterNoteEntry _noteEntry(NoteEntry note) => FlutterNoteEntry(
  id: note.id,
  kind: switch (note.kind) {
    AnnotationKind.highlight => FlutterNoteEntryKind.highlight,
    AnnotationKind.pageNote => FlutterNoteEntryKind.page,
    AnnotationKind.bookNote => FlutterNoteEntryKind.book,
  },
  color: switch (note.color) {
    final color? => _flutterColor(color),
    null => null,
  },
  quote: note.quote,
  body: note.body,
  unit: note.unit,
  offset: note.offset,
  modifiedAt: note.modifiedAt,
);

BookFormat _bookFormat(FlutterBookFormat format) => switch (format) {
  FlutterBookFormat.epub => BookFormat.epub,
  FlutterBookFormat.pdf => BookFormat.pdf,
  FlutterBookFormat.cbz => BookFormat.cbz,
  FlutterBookFormat.cbr => BookFormat.cbr,
};

FlutterBookFormat _flutterFormat(BookFormat format) => switch (format) {
  BookFormat.epub => FlutterBookFormat.epub,
  BookFormat.pdf => FlutterBookFormat.pdf,
  BookFormat.cbz => FlutterBookFormat.cbz,
  BookFormat.cbr => FlutterBookFormat.cbr,
};

FlutterLibraryBook _libraryBook(Book book) => FlutterLibraryBook(
  bookId: book.id,
  title: book.title,
  author: book.author,
  format: _flutterFormat(book.format),
  pathKey: book.path,
  managed: book.storageKind == StorageKind.managed,
  progress: book.progress,
  dateAdded: book.dateAdded,
  lastRead: book.lastRead,
  unavailable: book.locationFailure != null,
  located: book.located,
  keptOnDevice: book.keptOnDevice,
  protection: FlutterBookProtection.values.byName(book.protection.name),
);

FlutterBookmark _bookmark(Bookmark bookmark, int bookId) => FlutterBookmark(
  id: bookmark.id,
  bookId: bookId,
  unit: BigInt.from(bookmark.unit),
  offset: bookmark.offset == null ? null : BigInt.from(bookmark.offset!),
  title: bookmark.title,
  color: bookmark.color,
  createdAt: bookmark.createdAt,
);

/// [report] for the bridge. A selected path key the core decoded is
/// reported as the key the caller sent.
FlutterImportReport _importReport(ImportReport report, List<String>? keys) {
  final items = report.items;
  return FlutterImportReport(
    imported: BigInt.from(report.imported),
    failed: BigInt.from(report.failed),
    cancelled: report.cancelled,
    items: [
      for (final (index, item) in items.indexed)
        FlutterImportItem(
          pathKey: keys != null && index < keys.length
              ? keys[index]
              : item.path,
          book: item.book == null ? null : _libraryBook(item.book!),
          error: item.error,
        ),
    ],
  );
}

Uint8List _hexBytes(String hex) => Uint8List.fromList([
  for (var index = 0; index + 1 < hex.length; index += 2)
    int.parse(hex.substring(index, index + 2), radix: 16),
]);
