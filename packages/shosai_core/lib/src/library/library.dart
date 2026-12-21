/// The library: importing, listing, opening and removing books.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../cancellation.dart';
import '../catalog/catalog_database.dart' show CatalogIdentity;
import '../errors.dart';
import '../genres/genre_aliases.dart';
import '../genres/genre_search.dart' show BookGenres, genreKinds;
import '../store/store.dart';
import 'book.dart';
import 'editions.dart'
    show
        CatalogGenres,
        CatalogSeries,
        CatalogWork,
        FileGenres,
        GenreString,
        PublicationMetadata,
        publicationOf;
import 'file_cache.dart';
import 'files.dart';
import 'inspection.dart';
import 'records.dart';

/// Longest library search query, in UTF-8 bytes.
const maxLibraryQueryBytes = 4 * 1024;

/// Largest library page.
const maxLibraryPageSize = 500;

/// Longest stored title or author, in UTF-8 bytes.
const maxBookMetadataBytes = 4 * 1024;

/// Most paths one import request may select.
const maxSelectedImportPaths = 256;

/// Deletion retries handled per [Library.retryManagedFileDeletions] call.
const managedDeletionRetryBatch = 100;

/// The person's books and their private copies.
///
/// A book is identified by its content: importing bytes that are already in
/// the library returns that book (and repoints a referenced book whose file
/// went missing), so reading state and notes follow the content wherever the
/// file lives. Referenced books stay where the person keeps them; managed
/// books are copied into [managedDirectory] under their content hash.
final class Library {
  Library(
    Store store, {
    required this.managedDirectory,
    Map<BookFormat, BookInspector> inspectors = const {
      BookFormat.epub: EpubInspector(),
      BookFormat.fb2: Fb2Inspector(),
      BookFormat.txt: PlainTextInspector(),
      BookFormat.markdown: MarkdownInspector(),
      BookFormat.cbz: CbzInspector(),
      BookFormat.cbr: CbzInspector(),
    },
    this.genreAliases,
  }) : _records = LibraryRecords(store),
       _inspectors = inspectors;

  /// The bundled alias table that maps a file's genre strings to taxonomy
  /// values (RFD 25), or null to keep the strings unmapped.
  final GenreAliasTable? genreAliases;

  /// The values the reader chooses among (RFD 25): the bundled taxonomy,
  /// then those the installed catalog adds, once the app has read them.
  List<GenreTaxonomyValue> get taxonomy =>
      _taxonomy ?? genreAliases?.taxonomy ?? const [];
  set taxonomy(List<GenreTaxonomyValue> values) =>
      _taxonomy = List.unmodifiable(values);
  List<GenreTaxonomyValue>? _taxonomy;

  /// Called when new content the installed catalog may describe is saved:
  /// a book an import adds, or new source previews. The app answers with
  /// one coalesced catalog match (RFD 25), so a catalog audience is never
  /// left to the next start.
  void Function()? onCatalogMatchNeeded;

  final LibraryRecords _records;

  /// Where private copies live.
  final String managedDirectory;
  final Map<BookFormat, BookInspector> _inspectors;

  /// Run [section] while holding the managed directory's lock, which
  /// serializes publishing, claiming and deleting private copies with the
  /// database changes that own them, so a deletion never removes a copy that
  /// an import is about to claim.
  ///
  /// The lock is shared by every [Library] over the same directory in this
  /// isolate, whatever path names it (the directory is created, then keyed
  /// by its resolved path), and by other processes through an exclusive lock
  /// on `.shosai-lock` in the directory. The in-isolate lock is taken before
  /// the lock file is opened: POSIX file locks belong to the process, and
  /// closing any descriptor of the file releases them. (Use a library's
  /// directory from one isolate per process for the same reason.)
  ///
  /// [section] receives the validated root (see [_validatedRoot]), or null
  /// when the directory has been redirected and nothing in it may be
  /// published or deleted. Throws [CoreErrorKind.inaccessible] when the
  /// directory cannot be created or locked.
  Future<T> _withManagedFiles<T>(
    Future<T> Function(String? root) section,
  ) async {
    final key = await _resolveManagedDirectory();
    return _managedLocks.putIfAbsent(key, _Lock.new).run(() async {
      // Checked once the in-isolate lock is held, so a redirection while
      // waiting for it is caught: a redirected directory gets no lock file
      // either, since nothing will be published or deleted in it.
      if (await _validatedRoot(key) == null) return section(null);
      final RandomAccessFile lock;
      try {
        lock = await File(
          p.join(key, _lockFileName),
        ).open(mode: FileMode.append);
      } on FileSystemException catch (error) {
        throw _unusableDirectory(error);
      }
      try {
        await lock.lock(FileLock.blockingExclusive);
        return await section(await _validatedRoot(key));
      } finally {
        await lock.close();
      }
    });
  }

  /// Create the managed directory if needed and return its resolved path.
  Future<String> _resolveManagedDirectory() async {
    try {
      final directory = Directory(managedDirectory);
      await directory.create(recursive: true);
      return await directory.resolveSymbolicLinks();
    } on FileSystemException catch (error) {
      throw _unusableDirectory(error);
    }
  }

  /// [resolved], if the managed directory still resolves to it and it is the
  /// path recorded when this directory was first used; else null.
  ///
  /// A directory (or an ancestor) replaced by a symlink resolves somewhere
  /// else, perhaps into the person's own folder, where an import must not
  /// replace or a sweep delete what it finds.
  Future<String?> _validatedRoot(String resolved) async {
    final String current;
    try {
      current = await Directory(managedDirectory).resolveSymbolicLinks();
    } on FileSystemException {
      return null;
    }
    if (current != resolved) return null;
    final matches = await _records.claimManagedDirectory(
      p.normalize(p.absolute(managedDirectory)),
      resolved,
    );
    return matches ? resolved : null;
  }

  /// The book with [id], or null.
  Future<Book?> get(int id) => _records.book(id);

  /// The library file owning these verified bytes, if still admitted.
  Future<Book?> withContent(String hash) => _records.bookWithContent(hash);

  /// Records that the bytes [hash] were downloaded from a catalog edition
  /// (RFD 25). Kept by content, so it outlives removing the book.
  Future<void> recordCatalogAcquisition(
    String hash,
    CatalogAcquisition acquisition,
  ) => _records.recordCatalogAcquisition(hash, acquisition);

  /// The catalog edition the bytes [hash] were downloaded from, or null.
  Future<CatalogAcquisition?> catalogAcquisition(String hash) =>
      _records.catalogAcquisition(hash);

  /// Book [hash]'s genres, audiences and form as the file, the catalog and
  /// the reader give them (RFD 25).
  Future<BookGenres> bookGenres(String hash) => _records.bookGenres(hash);

  /// Sets what the reader says the content [hash] is for [kind] (RFD 25),
  /// as [setGenreCorrections] does for one content and kind.
  Future<void> setGenreCorrection(
    String hash,
    String kind,
    List<String>? ids,
  ) => setGenreCorrections([hash], {kind: ids});

  /// Sets what the reader says each content in [hashes] is (RFD 25), for
  /// each kind in [corrections], in one transaction: genres with the
  /// primary first, audiences, or at most one form; an empty list says it
  /// has none. Null drops that kind's correction, so the catalog's and the
  /// file's values stand again. A value must be of its kind in [taxonomy],
  /// or be one any target's catalog assertion or correction already gives
  /// that kind, so a value the catalog gave stays choosable and removable
  /// with no catalog installed. A correction is never overwritten by a
  /// rescan or a catalog refresh, and outlives removing the book.
  Future<void> setGenreCorrections(
    List<String> hashes,
    Map<String, List<String>?> corrections,
  ) async {
    if (hashes.isEmpty ||
        hashes.any((hash) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) ||
        corrections.keys.any((kind) => !genreKinds.contains(kind))) {
      throw const CoreException.invalidRequest('Invalid genre correction.');
    }
    final kinds = <String, String>{};
    for (final hash in hashes) {
      final stored = await _records.bookGenres(hash);
      if (stored.catalog case final catalog?) {
        for (final (i, id) in catalog.ids.indexed) {
          kinds.putIfAbsent(id, () => catalog.kinds[i]);
        }
      }
      for (final MapEntry(:key, :value) in stored.corrections.entries) {
        for (final id in value) {
          kinds.putIfAbsent(id, () => key);
        }
      }
    }
    for (final value in taxonomy) {
      kinds[value.id] = value.kind;
    }
    for (final MapEntry(key: kind, value: ids) in corrections.entries) {
      if (ids != null &&
          (ids.toSet().length != ids.length ||
              (kind == 'form' && ids.length > 1) ||
              ids.any((id) => kinds[id] != kind))) {
        throw const CoreException.invalidRequest('Invalid genre correction.');
      }
    }
    await _records.setGenreCorrections(hashes, corrections);
  }

  /// The stored cover thumbnail (PNG) of book [id], or null.
  Future<Uint8List?> cover(int id) => _records.cover(id);

  /// The book last opened and not finished; with [hideAdult], the last one
  /// whose standing audience (RFD 25) is not adult.
  Future<Book?> continueReading({bool hideAdult = false}) =>
      _records.continueReading(hideAdult: hideAdult);

  /// Backfill admitted EPUBs and comics without fetching provider files or covers.
  Future<bool> backfillSeries(
    CancellationToken cancellation, {
    BookFileCache? fileCache,
  }) async {
    var after = 0;
    var changed = false;
    while (true) {
      cancellation.throwIfCancelled();
      final window = await _records.booksMissingSeries(after);
      cancellation.throwIfCancelled();
      if (window == null) return changed;
      after = window.through;
      for (final entry in window.candidates) {
        cancellation.throwIfCancelled();
        final changedOne = await _learnSeries(
          entry,
          cancellation,
          (inspect) => entry.connected
              ? fileCache?.inspectCached<PublicationMetadata?>(
                      entry.book,
                      inspect,
                      cancellation: cancellation,
                    ) ??
                    Future.value()
              : inspect(entry.book.path),
        );
        changed = changed || changedOne;
      }
    }
  }

  /// Learn the series assertions of book [id] from [path], bytes the reader
  /// verified when it opened the book: a comic in connected storage learns
  /// its Manga field when it is opened (RFD 24), making no request of its
  /// own. Returns whether the book's metadata changed.
  Future<bool> learnSeriesFromOpened(
    int id,
    String path,
    CancellationToken cancellation,
  ) async {
    final window = await _records.booksMissingSeries(0, only: id);
    if (window == null || window.candidates.isEmpty) return false;
    return _learnSeries(
      window.candidates.single,
      cancellation,
      (inspect) => inspect(path),
    );
  }

  Future<bool> _learnSeries(
    ({Book book, String? encoded, bool connected}) entry,
    CancellationToken cancellation,
    Future<PublicationMetadata?> Function(
      Future<PublicationMetadata?> Function(String path) inspect,
    )
    readWith,
  ) async {
    final book = entry.book;
    try {
      final epub = book.format == BookFormat.epub;
      Future<PublicationMetadata?> inspect(String path) async {
        if (epub) {
          final metadata = await const EpubInspector(includeCover: false)
              .inspect(
                path,
                cancellation: cancellation,
                expectedHash: book.contentHash,
              );
          return metadata.publication;
        }
        final inspected = await _inspectStoredBook(
          book.id,
          path,
          cancellation,
          inspector: const CbzInspector(
            includeCover: false,
            fitPublication: false,
          ),
        );
        return inspected.book.contentHash == book.contentHash
            ? inspected.metadata.publication
            : null;
      }

      final read = await readWith(inspect);
      cancellation.throwIfCancelled();
      if (read == null) return false;
      if (!epub && !read.comicInspected) return false;
      // The facts were read from bytes verified as this content. A record
      // another writer changed meanwhile, such as a catalog pass, is read
      // again and the facts merged into it; changed content takes none.
      var current = entry;
      for (var attempt = 0; attempt < 3; attempt++) {
        final existing = publicationOf(current.encoded, book);
        final candidate = epub
            ? switch (read.epubSeries) {
                final series? => existing.withWholeEpubSeries(series),
                null => null,
              }
            : existing.withComicInfo(
                read,
                hasStoredPublication: current.encoded != null,
              );
        if (candidate == null) return false;
        if (await _records.updatePublication(
          book.id,
          book.contentHash,
          current.encoded,
          candidate,
        )) {
          return true;
        }
        cancellation.throwIfCancelled();
        final again = await _records.booksMissingSeries(0, only: book.id);
        final next = again?.candidates.singleOrNull;
        if (next == null ||
            next.book.contentHash != book.contentHash ||
            next.encoded == current.encoded) {
          return false;
        }
        current = next;
      }
      return false;
    } on CoreException catch (error) {
      if (error.kind == CoreErrorKind.cancelled) rethrow;
      // Keep the existing metadata when the archive cannot be verified.
      return false;
    } on FileSystemException {
      // A missing copy does not stop the rest of the batch.
      return false;
    }
  }

  /// A page of books in [sort] order.
  ///
  /// [query] matches title or author as a case-insensitive substring;
  /// [limit] is capped at [maxLibraryPageSize]. With [hideAdult], books
  /// whose file maps to the adult audience are left out.
  Future<LibraryPage> page({
    String? query,
    BookFormat? format,
    LibrarySort sort = LibrarySort.recent,
    int limit = 100,
    int offset = 0,
    bool hideAdult = false,
    Set<int>? bookIds,
  }) async {
    if (query != null && utf8.encode(query).length > maxLibraryQueryBytes) {
      throw const CoreException.invalidRequest(
        'The library query exceeds $maxLibraryQueryBytes bytes.',
      );
    }
    if (limit < 1 || offset < 0) {
      throw const CoreException.invalidRequest(
        'The page limit must be positive and the offset non-negative.',
      );
    }
    final pageSize = limit > maxLibraryPageSize ? maxLibraryPageSize : limit;
    return _records.page(
      query,
      format,
      sort,
      pageSize,
      offset,
      hideAdult,
      bookIds,
    );
  }

  /// Import each of [paths], continuing past failures.
  ///
  /// Cancellation stops before the next file; files already imported stay
  /// imported and the report says it was cancelled.
  Future<ImportReport> importPaths(
    List<String> paths, {
    required bool managed,
    CancellationToken? cancellation,
  }) async {
    if (paths.length > maxSelectedImportPaths) {
      throw const CoreException.invalidRequest(
        'At most $maxSelectedImportPaths paths may be imported at once.',
      );
    }
    for (final path in paths) {
      checkBookPath(path);
    }
    final report = _ReportBuilder();
    for (final path in paths) {
      if (cancellation?.isCancelled ?? false) {
        report.cancelled = true;
        break;
      }
      try {
        report.add(
          await importFile(path, managed: managed, cancellation: cancellation),
        );
      } on CoreException catch (error) {
        if (error.kind != CoreErrorKind.cancelled) rethrow;
        report.cancelled = true;
        break;
      }
    }
    return report.build();
  }

  /// Import every book under [directory] (see [discoverBooks]).
  ///
  /// Cancelled before anything finished, this throws
  /// [CoreErrorKind.cancelled]; cancelled later, it reports what finished.
  Future<ImportReport> importDirectory(
    String directory, {
    required bool managed,
    CancellationToken? cancellation,
  }) async {
    checkBookPath(directory);
    final root = canonicalBookPath(directory);
    final discovery = await discoverBooks(
      directory,
      cancellation: cancellation,
    );
    final report = _ReportBuilder();
    for (final failure in discovery.failures) {
      report.add(ImportItem.failed(failure.path, failure.error));
    }
    for (final book in discovery.books) {
      try {
        cancellation.throwIfCancelled();
        report.add(
          await _importFile(
            book.path,
            managed: managed,
            cancellation: cancellation,
            within: root,
          ),
        );
      } on CoreException catch (error) {
        if (error.kind != CoreErrorKind.cancelled) rethrow;
        if (report.isEmpty) rethrow;
        report.cancelled = true;
        break;
      }
    }
    return report.build();
  }

  /// Import one file. Failures are reported in the item; only cancellation
  /// before the commit throws.
  ///
  /// [replaceCopies], for a managed import, makes the private copy the one
  /// the book opens from: the book's recorded copies in other locations are
  /// dropped in the same commit. Use it only when those copies failed to
  /// read; the book's identity and its source admissions stay.
  ///
  /// With [acquisition], a private copy also records the catalog edition its
  /// bytes were downloaded from, in the same commit (RFD 25).
  Future<ImportItem> importFile(
    String selected, {
    required bool managed,
    bool replaceCopies = false,
    CatalogAcquisition? acquisition,
    CancellationToken? cancellation,
  }) => _importFile(
    selected,
    managed: managed,
    replaceCopies: replaceCopies,
    acquisition: acquisition,
    cancellation: cancellation,
  );

  /// [within], for a directory import, is the chosen folder: the file is
  /// resolved again here, and one that now resolves outside it (a folder
  /// replaced by a symlink since discovery) is refused.
  Future<ImportItem> _importFile(
    String selected, {
    required bool managed,
    bool replaceCopies = false,
    CatalogAcquisition? acquisition,
    CancellationToken? cancellation,
    String? within,
  }) async {
    try {
      checkBookPath(selected);
      cancellation.throwIfCancelled();
      final path = canonicalBookPath(selected);
      checkBookPath(path);
      if (within != null && !p.isWithin(within, path)) {
        throw CoreException.invalidRequest(
          'The file is no longer inside the chosen folder: $selected',
        );
      }
      if (!managed && _isPrivateCopyPath(path)) {
        throw CoreException.invalidRequest(
          'The file is one of the library\'s private copies: $selected',
        );
      }
      final format = await detectBookFormat(path);
      if (format == null) {
        final extension = p.extension(path);
        throw CoreException(
          CoreErrorKind.unsupported,
          extension.isEmpty
              ? 'Unsupported format: $selected'
              : 'Unsupported format: $extension',
        );
      }
      cancellation.throwIfCancelled();
      final (book, duplicate) = managed
          ? await _importManaged(
              path,
              format,
              cancellation,
              replaceCopies,
              acquisition,
            )
          : await _importReferenced(path, format, cancellation);
      if (!duplicate) onCatalogMatchNeeded?.call();
      return ImportItem.imported(selected, book, duplicate: duplicate);
    } on CoreException catch (error) {
      if (error.kind == CoreErrorKind.cancelled) rethrow;
      return ImportItem.failed(selected, error.message);
    } on FileSystemException catch (error) {
      return ImportItem.failed(
        selected,
        'Could not import: ${error.osError?.message ?? error.message}',
      );
    }
  }

  bool _isPrivateCopyPath(String path) {
    final directory = canonicalBookPath(managedDirectory);
    return path == directory || p.isWithin(directory, path);
  }

  Future<(Book, bool)> _importReferenced(
    String path,
    BookFormat format,
    CancellationToken? cancellation,
  ) async {
    final fingerprint = await fingerprintFile(path, cancellation: cancellation);
    BookMetadata? metadata;
    while (true) {
      final metadataToStore = metadata;
      final outcome = await _records.commitReferenced(
        path,
        format,
        fingerprint,
        metadataToStore,
      );
      if (outcome case Committed(:final book, :final duplicate)) {
        return (book, duplicate);
      }
      metadata = await inspectFile(path, format, cancellation);
      if (!await fingerprint.unchangedSince(path)) {
        throw CoreException.conflict('The file changed during import: $path');
      }
    }
  }

  Future<(Book, bool)> _importManaged(
    String source,
    BookFormat format,
    CancellationToken? cancellation, [
    bool replaceCopies = false,
    CatalogAcquisition? acquisition,
  ]) async {
    // Stage and publish only under the validated root: never under a fresh
    // resolution that a symlink may have pointed somewhere else.
    final root = await _validatedRoot(await _resolveManagedDirectory());
    if (root == null) throw _redirectedDirectory();
    final stage = uniqueTemporaryPath(root, 'import');
    // The stage is only cleaned up once this import created it: a failed
    // exclusive create must not delete a file it does not own.
    var staged = false;
    try {
      final fingerprint = await copyAndFingerprint(
        source,
        stage,
        cancellation: cancellation,
      );
      staged = true;
      final existing = await _records.bookWithContent(fingerprint.hash);
      final metadata = existing == null
          ? await inspectFile(stage, format, cancellation, titlePath: source)
          : null;
      final destination = p.join(root, '${fingerprint.hash}.${format.name}');
      checkBookPath(destination);
      cancellation.throwIfCancelled();
      // The commit point: from here the copy is published and recorded even
      // if cancellation arrives.
      return await _withManagedFiles((locked) async {
        // The directory may have been redirected since the stage was made.
        if (locked != root) throw _redirectedDirectory();
        // Decided under the lock: a removal may have claimed the copy since.
        final current = await _records.bookWithContent(fingerprint.hash);
        if (current != null &&
            current.managed &&
            await fileHasFingerprint(current.path, fingerprint)) {
          // Verified bytes already in the library came from this edition too.
          if (acquisition != null) {
            await _records.recordCatalogAcquisition(
              fingerprint.hash,
              acquisition,
            );
          }
          if (!replaceCopies || !current.located) return (current, true);
          // The intact private copy stays; only the copies that failed go.
          return (await _records.replaceCopies(fingerprint.hash), true);
        }
        await _records.checkDestinationOwner(destination, fingerprint.hash);
        if (!await _resolvesTo(root)) throw _redirectedDirectory();
        final destinationExisted = await File(destination).exists();
        await publishManagedFile(stage, destination, fingerprint);
        try {
          final outcome = await _records.commitManaged(
            source,
            destination,
            format,
            fingerprint,
            metadata,
            replaceCopies: replaceCopies,
            acquisition: acquisition,
          );
          switch (outcome) {
            case Committed(:final book, :final duplicate):
              return (book, duplicate);
            case NeedsMetadata():
              // The book this import was going to join was removed meanwhile.
              throw CoreException.conflict(
                'The library changed during import; import $source again.',
              );
          }
        } catch (_) {
          if (!destinationExisted && await _resolvesTo(root)) {
            await _deleteQuietly(destination);
          }
          rethrow;
        }
      });
    } finally {
      // A stage left behind in a redirected directory is swept later, if
      // the directory comes back.
      if (staged && await _resolvesTo(root)) await _deleteQuietly(stage);
    }
  }

  /// Read previously locked metadata after a successful unlock.
  Future<void> refreshMetadata(
    int id,
    String path, {
    CancellationToken? cancellation,
  }) async {
    final inspected = await _inspectStoredBook(id, path, cancellation);
    cancellation.throwIfCancelled();
    final publication = inspected.metadata.publication;
    if ((inspected.book.format.isComic && !publication.comicInspected) ||
        (inspected.book.format == BookFormat.epub &&
            publication.epubSeries == null)) {
      return;
    }
    await _records.updateMetadata(
      id,
      inspected.book.contentHash,
      inspected.metadata,
    );
  }

  /// Bring every EPUB and comic up to [genreAliases]: map the genre strings
  /// a book keeps when they came through another table or were never
  /// mapped, and re-read the file of a book imported before genre strings
  /// were kept, only when that file is on this device without a download.
  /// Works through the books in id order, one batch at a time. Does not
  /// change stored publication facts; a book changed meanwhile keeps its
  /// newer record.
  Future<void> refreshGenres({CancellationToken? cancellation}) async {
    final table = genreAliases;
    if (table == null) return;
    var after = 0;
    while (true) {
      cancellation.throwIfCancelled();
      final window = await _records.genrePending(table.hash, after);
      cancellation.throwIfCancelled();
      if (window == null) return;
      after = window.through;
      for (final pending in window.candidates) {
        cancellation.throwIfCancelled();
        final comic = pending.book.format.isComic;
        FileGenres assign(List<GenreString> kept) =>
            table.assign(kept, comic: comic);
        var publication = pending.publication;
        var strings = publication.genreStrings;
        if (strings == null) {
          // Stored facts with no room for even an empty assertion are not
          // read again.
          if (publication.withFileGenres(const [], assign).genres == null) {
            continue;
          }
          // Read only a file that is still this book's and still on this
          // device, as it is now, not as the batch found it.
          final current = await get(pending.book.id);
          if (current == null ||
              current.contentHash != pending.book.contentHash ||
              current.located) {
            continue;
          }
          try {
            final inspected = await _inspectStoredBook(
              current.id,
              current.path,
              cancellation,
              mapGenres: false,
            );
            final read = inspected.metadata.publication;
            strings = read.genreStrings;
            if (strings == null) continue;
            if (comic &&
                pending.encoded == null &&
                read.contributors.isNotEmpty) {
              // Do not persist the joined display author as one contributor
              // when this is the first publication record and we have writers.
              publication = PublicationMetadata(
                title: publication.title,
                contributors: read.contributors,
              );
            }
          } on CoreException catch (error) {
            if (error.kind == CoreErrorKind.cancelled) rethrow;
            // A missing or changed file is read again on a later start.
            continue;
          }
        }
        final mapped = pending.publication.genreStrings == null
            ? publication.withFileGenres(strings, assign)
            : publication.remapFileGenres(assign);
        // Keep the row pending if encoding would drop stored facts.
        if (mapped == null || mapped.genres == null || !mapped.fitsWhole) {
          continue;
        }
        // Fitting under the limit can drop the string that marked the book
        // adult; keep the stored record rather than show a hidden book.
        bool adult(FileGenres? genres) =>
            genres?.ids.contains('adult') ?? false;
        if (adult(pending.publication.genres) &&
            !adult(mapped.genres) &&
            adult(assign(strings))) {
          continue;
        }
        await _records.updatePublication(
          pending.book.id,
          pending.book.contentHash,
          pending.encoded,
          mapped,
        );
      }
    }
  }

  /// Bring every book's catalog assertions up to the installed catalog, as
  /// [works] finds each book's work and what the catalog says about it:
  /// opened books, then unopened source files by their stored previews,
  /// which need no download. The genre (RFD 25) and series (RFD 24)
  /// assertions follow the catalog: a book that is no catalog work, or
  /// whose work has none, loses them. When [works] answers null no catalog
  /// is installed, and every stored assertion stays. Works through one batch
  /// at a time. A record another writer changed meanwhile is read again and
  /// brought up to date, a few times at most; the reader's corrections are
  /// never touched. True when any assertion changed.
  Future<bool> refreshCatalogWorks(
    Future<List<CatalogWork?>?> Function(List<CatalogIdentity> books) works, {
    CancellationToken? cancellation,
  }) async {
    var changed = false;
    var after = 0;
    while (true) {
      cancellation.throwIfCancelled();
      final window = await _records.catalogGenreWindow(after);
      cancellation.throwIfCancelled();
      if (window == null) break;
      after = window.through;
      final found = await works([
        for (final entry in window.books)
          (
            acquisition: entry.acquisition,
            identifiers: entry.publication.identifiers,
          ),
      ]);
      cancellation.throwIfCancelled();
      if (found == null) return changed;
      for (final (index, start) in window.books.indexed) {
        var entry = start;
        for (var attempt = 0; attempt < 3; attempt++) {
          // A result that changes nothing stored is no change.
          final updated = _withCatalogWork(entry.publication, found[index]);
          if (updated == null || updated.encode() == entry.encoded) break;
          if (await _records.updatePublication(
            entry.book.id,
            entry.book.contentHash,
            entry.encoded,
            updated,
          )) {
            changed = true;
            break;
          }
          cancellation.throwIfCancelled();
          // Another writer won: read the book again, unless it is gone or
          // now holds other bytes.
          final again = (await _records.catalogGenreWindow(
            entry.book.id - 1,
            limit: 1,
          ))?.books.firstOrNull;
          if (again == null ||
              again.book.id != entry.book.id ||
              again.book.contentHash != entry.book.contentHash) {
            break;
          }
          entry = again;
        }
      }
    }
    after = 0;
    while (true) {
      cancellation.throwIfCancelled();
      final window = await _records.catalogPreviewWindow(after);
      cancellation.throwIfCancelled();
      if (window == null) return changed;
      after = window.through;
      final found = await works([
        for (final entry in window.previews)
          (
            acquisition: entry.acquisition,
            identifiers: entry.publication.identifiers,
          ),
      ]);
      cancellation.throwIfCancelled();
      if (found == null) return changed;
      for (final (index, entry) in window.previews.indexed) {
        final updated = _withCatalogWork(entry.publication, found[index]);
        if (updated == null || updated.encode() == entry.encoded) continue;
        // A preview a rescan rewrote describes newer bytes; the next
        // refresh reads it as it is then.
        if (await _records.updatePreviewPublication(
          entry.location,
          entry.locator,
          entry.size,
          entry.revision,
          entry.encoded,
          updated,
        )) {
          changed = true;
        }
      }
    }
  }

  /// Classify migrated books without changing publication facts or shelf order.
  Future<void> refreshProtection(
    int id,
    String path, {
    CancellationToken? cancellation,
  }) async {
    final inspected = await _inspectStoredBook(id, path, cancellation);
    cancellation.throwIfCancelled();
    await _records.updateProtection(
      id,
      inspected.book.contentHash,
      inspected.metadata.protection,
    );
  }

  Future<({Book book, BookMetadata metadata})> _inspectStoredBook(
    int id,
    String path,
    CancellationToken? cancellation, {
    bool mapGenres = true,
    BookInspector? inspector,
  }) async {
    final book = await get(id);
    if (book == null) {
      throw const CoreException.notFound('The book is not in the library.');
    }
    cancellation.throwIfCancelled();
    if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) {
      throw CoreException.notFound('The file does not exist: $path');
    }
    final Directory temporary;
    try {
      temporary = await Directory.systemTemp.createTemp('shosai-metadata-');
    } on FileSystemException {
      throw const CoreException(
        CoreErrorKind.inaccessible,
        'Could not create a temporary copy for book metadata.',
      );
    }
    final BookMetadata metadata;
    try {
      // Inspect the private copy whose bytes were hashed, not a second open
      // of the original path (which may now hold another book).
      final snapshot = p.join(temporary.path, p.basename(path));
      final fingerprint = await copyAndFingerprint(
        path,
        snapshot,
        cancellation: cancellation,
      );
      if (fingerprint.hash != book.contentHash) {
        throw const CoreException.conflict(
          'The book changed before its metadata was read.',
        );
      }
      metadata = inspector == null
          ? await inspectFile(
              snapshot,
              book.format,
              cancellation,
              titlePath: book.originalPath,
              mapGenres: mapGenres,
            )
          : await inspector.inspect(snapshot, cancellation: cancellation);
      if (!await fingerprint.unchangedSince(path)) {
        throw const CoreException.conflict(
          'The book changed while its metadata was read.',
        );
      }
    } finally {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException {
        // A cleanup failure does not invalidate the verified metadata.
      }
    }
    cancellation.throwIfCancelled();
    return (book: book, metadata: metadata);
  }

  /// [publication] with its genre strings mapped through [genreAliases] as
  /// the file's assertion (RFD 25), as an import and a source preview store
  /// them; unchanged without strings or a table.
  PublicationMetadata mapFileGenres(
    PublicationMetadata publication, {
    required bool comic,
  }) {
    final strings = publication.genreStrings;
    final table = genreAliases;
    return strings == null || table == null
        ? publication
        : publication.withFileGenres(
            strings,
            (kept) => table.assign(kept, comic: comic),
          );
  }

  /// The previewed unopened files of [location], or of its [keys], whose
  /// verified bytes were downloaded from the catalog (RFD 25); see
  /// [LibraryRecords.acquiredPreviews].
  Future<Set<String>> acquiredPreviews(String location, {List<String>? keys}) =>
      _records.acquiredPreviews(location, keys: keys);

  /// Map the genre strings source previews keep through [genreAliases]
  /// (RFD 25) where no file assertion of this table is stored, without
  /// reading the files again, 50 previews at a time. A preview a rescan
  /// rewrote meanwhile keeps its newer record. True when any changed.
  Future<bool> refreshPreviewGenres({CancellationToken? cancellation}) async {
    final table = genreAliases;
    if (table == null) return false;
    var changed = false;
    var after = 0;
    while (true) {
      cancellation.throwIfCancelled();
      final window = await _records.catalogPreviewWindow(after);
      if (window == null) return changed;
      after = window.through;
      for (final preview in window.previews) {
        final publication = preview.publication;
        if (publication.genreStrings == null ||
            publication.genres?.aliases == table.hash) {
          continue;
        }
        // Stored evidence is remapped whole or left pending, as for books.
        final mapped = publication.remapFileGenres(
          (kept) => table.assign(kept, comic: preview.comic),
        );
        if (mapped == null ||
            mapped.genres == null ||
            mapped.encode() == preview.encoded) {
          continue;
        }
        if (await _records.updatePreviewPublication(
          preview.location,
          preview.locator,
          preview.size,
          preview.revision,
          preview.encoded,
          mapped,
        )) {
          changed = true;
        }
      }
    }
  }

  /// Validate a staged book before publishing it to the reader's storage,
  /// without admitting a temporary path as a library book. Unless
  /// [mapGenres] is false, genre strings are mapped through [genreAliases].
  Future<BookMetadata> inspectFile(
    String path,
    BookFormat format,
    CancellationToken? cancellation, {
    String? titlePath,
    bool mapGenres = true,
  }) async {
    final inspector = _inspectors[format];
    final metadata = inspector == null
        ? const BookMetadata()
        : await inspector.inspect(path, cancellation: cancellation);
    cancellation.throwIfCancelled();
    final title =
        _metadataText(metadata.title) ??
        _metadataText(p.basenameWithoutExtension(titlePath ?? path)) ??
        'Untitled';
    final author = _metadataText(metadata.author);
    if (utf8.encode(title).length > maxBookMetadataBytes ||
        (author != null && utf8.encode(author).length > maxBookMetadataBytes)) {
      throw const CoreException.limitExceeded(
        'The book title or author exceeds $maxBookMetadataBytes bytes.',
      );
    }
    final cover = metadata.cover;
    final publication = metadata.publication;
    return BookMetadata(
      title: title,
      author: author,
      protection: metadata.protection,
      publication: mapGenres
          ? mapFileGenres(publication, comic: format.isComic)
          : publication,
      cover: cover == null || cover.isEmpty || cover.length > maxCoverBytes
          ? null
          : cover,
    );
  }

  /// The path to open for book [id], after checking that the file still
  /// holds the book's content.
  Future<String> verifiedPath(int id, {CancellationToken? cancellation}) async {
    final book = await get(id);
    if (book == null) {
      throw const CoreException.notFound('The book is not in the library.');
    }
    final FileFingerprint fingerprint;
    try {
      fingerprint = await fingerprintFile(
        book.path,
        cancellation: cancellation,
      );
    } on CoreException catch (error) {
      if (error.kind == CoreErrorKind.notFound) {
        throw CoreException.notFound('The book file is missing: ${book.path}');
      }
      rethrow;
    }
    if (fingerprint.hash != book.contentHash) {
      throw CoreException.conflict(
        'The file contents no longer match the library book: ${book.path}',
      );
    }
    return book.path;
  }

  /// Record reading progress (clamped to 0…1) and the reading time.
  Future<void> updateProgress(int id, double progress) async {
    if (!progress.isFinite) {
      throw const CoreException.invalidRequest('Progress must be finite.');
    }
    final clamped = progress.clamp(0.0, 1.0).toDouble();
    final updated = await _records.updateProgress(id, clamped);
    if (updated == 0) {
      throw const CoreException.notFound('The book is not in the library.');
    }
  }

  /// Remove book [id]. A referenced file is never touched; a private copy is
  /// deleted after the removal commits, or recorded for a later retry.
  ///
  /// The removal itself never needs the managed directory: it commits first,
  /// recording a private copy as deletion debt, and the copy is deleted only
  /// under the directory's lock. When the directory cannot be locked or has
  /// been redirected, the deletion is reported pending.
  Future<RemoveOutcome> remove(int id) async {
    final removed = await _records.remove(id);
    if (removed == null) {
      return const RemoveOutcome(
        removed: false,
        managedFileDeletionPending: false,
      );
    }
    if (!removed.managed) {
      return const RemoveOutcome(
        removed: true,
        managedFileDeletionPending: false,
      );
    }
    bool deleted;
    try {
      deleted = await _withManagedFiles(
        (root) async =>
            root != null && await _deleteManagedFile(removed.path, root),
      );
    } on CoreException {
      // The removal is committed; its debt stays for a later retry.
      deleted = false;
    } on FileSystemException {
      deleted = false;
    }
    return RemoveOutcome(removed: true, managedFileDeletionPending: !deleted);
  }

  /// Follow private copies that moved with the managed directory (see
  /// [_followMovedCopies]), retry deleting private copies of removed books,
  /// least-tried first, then delete what a crash left in the managed
  /// directory (see [_sweepOrphans]). Run at start-up, before the library is
  /// read.
  ///
  /// Only copies recorded in this library's managed directory, while it
  /// still resolves to the path recorded when it was first used, are
  /// deleted; any other debt stays pending.
  Future<({int cleared, int pending})> retryManagedFileDeletions() =>
      _withManagedFiles((root) async {
        if (root != null) await _followMovedCopies(root);
        final paths = await _records.claimDeletionRetries(
          managedDeletionRetryBatch,
        );
        if (root == null) return (cleared: 0, pending: paths.length);
        var cleared = 0;
        for (final path in paths) {
          if (await _deleteManagedFile(path, root)) cleared++;
        }
        await _sweepOrphans(root);
        return (cleared: cleared, pending: paths.length - cleared);
      });

  /// Record private copies at [root] that the database still places in a
  /// directory that is gone.
  ///
  /// The paths are absolute, and the directory they name can move with
  /// everything in it: iOS gives an app a new container path on every
  /// install, and the database and the copies move together. A managed book
  /// whose copy is missing from its recorded path follows its content's
  /// name (see [privateCopyName]) to [root] when a file of its size is
  /// there; opening it still checks the content. A deletion debt recorded
  /// in a directory that no longer exists moves to [root] the same way, or
  /// is dropped when nothing is left to delete. Runs under the lock with a
  /// validated root, before the debts are retried and the directory swept.
  Future<void> _followMovedCopies(String root) async {
    for (final book in await _records.managedOutside(root)) {
      if (await FileSystemEntity.type(book.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        continue;
      }
      final copy = p.join(root, '${book.contentHash}.${book.format.name}');
      if (!await _isFileOfSize(copy, book.fileSize)) continue;
      // The inspection awaited filesystem work: do not adopt a path in a
      // directory that was redirected while it ran.
      if (!await _resolvesTo(root)) return;
      await _records.moveManagedCopy(book.id, book.path, copy);
    }
    for (final debt in await _records.debtsOutside(root)) {
      if (await Directory(debt.directory).exists()) continue;
      final moved = p.join(root, p.basename(debt.path));
      final type = await FileSystemEntity.type(moved, followLinks: false);
      if (!await _resolvesTo(root)) return;
      if (type == FileSystemEntityType.notFound) {
        await _records.clearDeletionDebt(debt.path);
      } else {
        await _records.moveDeletionDebt(debt.path, moved, root);
      }
    }
  }

  /// Delete entries of the managed directory [root] that no book or deletion
  /// debt owns: a copy published by an import that died before its commit,
  /// and quarantined files from a publish or deletion that died midway.
  /// Staging files are written outside the lock by imports that may still be
  /// running, so only ones older than [_staleStageAge] go. Runs under the
  /// lock, where every published copy has a book or a debt, and only with a
  /// validated root (see [_validatedRoot]): a redirected directory's listing
  /// could be someone else's folder.
  ///
  /// At most [managedDeletionRetryBatch] unowned entries go per call; owned
  /// ones do not count, so a directory of many books never starves the sweep.
  Future<void> _sweepOrphans(String root) async {
    final now = DateTime.now();
    final orphans = <String>[];
    final pending = <String>[];
    Future<void> collect() async {
      orphans.addAll(await _records.unowned(pending));
      pending.clear();
    }

    if (!await _resolvesTo(root)) return;
    try {
      await for (final entry in Directory(root).list(followLinks: false)) {
        if (entry is! File) continue;
        final name = p.basename(entry.path);
        if (privateCopyName.hasMatch(name) ||
            name.startsWith('.shosai-damaged-') ||
            name.startsWith('.shosai-delete-')) {
          pending.add(entry.path);
        } else if (name.startsWith('.shosai-import-') &&
            now.difference((await entry.stat()).modified) > _staleStageAge) {
          pending.add(entry.path);
        }
        if (pending.length >= _sweepOwnershipBatch) {
          await collect();
          if (orphans.length >= managedDeletionRetryBatch) break;
        }
      }
      await collect();
    } on FileSystemException {
      return;
    }
    for (final path in orphans.take(managedDeletionRetryBatch)) {
      if (await _records.isOwned(path)) continue;
      // The listing is only trusted while root still resolves to itself.
      if (!await _resolvesTo(root)) return;
      await _deleteQuietly(path);
    }
  }

  /// Delete the recorded private copy at [path]. A path that a book uses
  /// again stays, and so does its debt until that book is gone (a managed
  /// import that reclaims the copy clears the debt itself). Debt recorded in
  /// a directory other than the locked [root] stays pending: its directory's
  /// lock is not held. Returns true once nothing remains to do. Runs under
  /// [_withManagedFiles].
  Future<bool> _deleteManagedFile(String path, String root) async {
    final debt = await _records.deletionDebt(path);
    final managedDirectory = debt.directory;
    if (managedDirectory == null) return true;
    if (debt.inUse || managedDirectory != root) return false;
    // Only delete a direct child of the directory recorded with the debt
    // (the copy's own canonical directory when it was imported). The parent
    // is resolved now and compared with that stored path, never with a fresh
    // resolution of it: if the directory or an ancestor has since been
    // replaced by a symlink, they differ and nothing is deleted.
    final String parent;
    try {
      parent = await Directory(p.dirname(path)).resolveSymbolicLinks();
    } on FileSystemException {
      return false;
    }
    if (parent != managedDirectory) return false;
    // Rename the entry itself (a symlink is never followed), then delete it.
    final FileSystemEntity entry;
    switch (await FileSystemEntity.type(path, followLinks: false)) {
      case FileSystemEntityType.notFound:
        await _records.clearDeletionDebt(path);
        return true;
      case FileSystemEntityType.file:
        entry = File(path);
      case FileSystemEntityType.link:
        entry = Link(path);
      default:
        return false;
    }
    // Record the quarantine path before the rename, so a crash between the
    // two leaves a debt for wherever the file is.
    final quarantine = uniqueTemporaryPath(parent, 'delete');
    await _records.recordDeletionDebt(quarantine, managedDirectory);
    final FileSystemEntity quarantined;
    try {
      quarantined = await entry.rename(quarantine);
    } on FileSystemException {
      await _records.clearDeletionDebt(quarantine);
      return false;
    }
    await _records.clearDeletionDebt(path);
    if (!await _resolvesTo(parent)) return false;
    try {
      await quarantined.delete();
    } on PathNotFoundException {
      // Already gone.
    } on FileSystemException {
      return false;
    }
    await _records.clearDeletionDebt(quarantine);
    return true;
  }
}

/// Locks of the managed directories open in this isolate, by path.
final _managedLocks = <String, _Lock>{};

const _lockFileName = '.shosai-lock';

/// A staging file this old is taken to belong to an import that is no longer
/// running. A heuristic: nothing records which imports are alive, and an
/// import that really ran this long would fail when its stage vanished.
const _staleStageAge = Duration(days: 1);

/// Sweep candidates checked for an owner per database read.
const _sweepOwnershipBatch = 200;

/// Whether the directory at [path] still resolves to [path] itself.
///
/// A best-effort check at selected boundaries of an operation in the managed
/// directory (before publishing, sweeping, and some clean-ups); it gives no
/// guarantee against the directory being replaced while an operation runs:
/// `dart:io` has no operations relative to an open directory handle
/// (`openat`, `renameat`, `unlinkat`), and helpers such as the staging copy
/// still change files after longer waits. The library assumes that nothing
/// replaces its private directory, or a parent of it, while it runs.
Future<bool> _resolvesTo(String path) async {
  try {
    return await Directory(path).resolveSymbolicLinks() == path;
  } on FileSystemException {
    return false;
  }
}

CoreException _unusableDirectory(FileSystemException error) => CoreException(
  CoreErrorKind.inaccessible,
  'The private copy folder is not usable: '
  '${error.osError?.message ?? error.message}',
);

CoreException _redirectedDirectory() => const CoreException(
  CoreErrorKind.conflict,
  'The private copy folder no longer resolves to where it was first used '
  '(it or a parent folder was moved or replaced by a link); private copies '
  'are not stored there.',
);

String? _metadataText(String? value) {
  final collapsed = value?.trim().replaceAll(RegExp(r'\s+'), ' ');
  return collapsed == null || collapsed.isEmpty ? null : collapsed;
}

/// Whether [path] is a regular file (not a link) of [size] bytes.
Future<bool> _isFileOfSize(String path, int size) async {
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.file) {
    return false;
  }
  try {
    return await File(path).length() == size;
  } on FileSystemException {
    return false;
  }
}

Future<void> _deleteQuietly(String path) async {
  try {
    await File(path).delete();
  } on FileSystemException {
    // Already gone, or a later import replaces it.
  }
}

final class _ReportBuilder {
  var imported = 0;
  var failed = 0;
  var cancelled = false;
  final items = <ImportItem>[];

  bool get isEmpty => imported == 0 && failed == 0;

  void add(ImportItem item) {
    if (item.book != null) {
      imported++;
    } else {
      failed++;
    }
    if (items.length < maxImportReportItems) items.add(item);
  }

  ImportReport build() => ImportReport(
    imported: imported,
    failed: failed,
    cancelled: cancelled,
    items: List.unmodifiable(items),
  );
}

/// Runs one asynchronous section at a time, in call order.
final class _Lock {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() section) {
    final result = _tail.then((_) => section());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }
}

/// [publication] with what the catalog says about its [work] now: its
/// genres and its series. Null when nothing changes or the file's facts do
/// not fit.
PublicationMetadata? _withCatalogWork(
  PublicationMetadata publication,
  CatalogWork? work,
) {
  var result = publication;
  if (!_sameCatalogGenres(publication.catalogGenres, work?.genres)) {
    result = result.withCatalogGenres(work?.genres) ?? result;
  }
  if (!_sameCatalogSeries(publication.catalogSeries, work?.series)) {
    result = result.withCatalogSeries(work?.series) ?? result;
  }
  return identical(result, publication) ? null : result;
}

bool _sameCatalogSeries(CatalogSeries? a, CatalogSeries? b) =>
    a == null || b == null
    ? a == b
    : a.bookId == b.bookId &&
          a.series.length == b.series.length &&
          [for (var i = 0; i < a.series.length; i++) a.series[i] == b.series[i]]
              .every((same) => same);

bool _sameCatalogGenres(CatalogGenres? a, CatalogGenres? b) =>
    a == null || b == null
    ? a == b
    : a.bookId == b.bookId &&
          a.primary == b.primary &&
          a.ids.length == b.ids.length &&
          a.kinds.length == b.kinds.length &&
          [
            for (var i = 0; i < a.ids.length; i++) i,
          ].every((i) => a.ids[i] == b.ids[i] && a.kinds[i] == b.kinds[i]);
