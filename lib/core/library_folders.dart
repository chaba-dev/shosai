/// Device source configuration, metadata discovery and lazy content admission.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/catalog.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/platform_folder_location.dart';

abstract interface class LibraryFoldersHost {
  LibraryFolders get folders;
  Future<FlutterLibraryBook> admitSourceFile(
    LibrarySourceFile file, {
    CancellationToken? cancellation,
  });
}

/// Admission cannot reuse an earlier decision when its evidence changed.
enum EditionAdmissionConflict implements Exception {
  sourceChanged,
  addedSeparately,
}

/// A chosen file with neither a digest nor a revision could not be read to
/// identify it, so no series decision names it. [name] is its file name.
final class SeriesFileUnreadable implements Exception {
  const SeriesFileUnreadable(this.name);
  final String name;
}

/// A discovered file is not yet an identified book. Only opening it reads its
/// bytes and associates its content identity with this device-local locator.
final class LibrarySourceFile {
  const LibrarySourceFile(
    this.locationId,
    this.source,
    this.entry, {
    this.failure,
    this.preview,
  });
  final String locationId;
  final String source;
  final LocationEntry entry;
  final LocationFailure? failure;

  /// What the file's own contents say about it, read before it is opened;
  /// null until [LibraryFolders.previewSourceFiles] has read it.
  final SourcePreview? preview;

  BookLocator get locator => (locationId: locationId, key: entry.key);

  /// The file's own title, or its name without the extension.
  String get title =>
      preview?.title ?? entry.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
  String? get author => preview?.author;
  BookProtection get protection => preview?.protection ?? BookProtection.none;

  BookFormat? get format =>
      BookFormat.fromExtension(entry.name.split('.').last);

  /// Whether a preview may still be read: a book, reachable, not yet read.
  bool get previewable =>
      failure == null &&
      format != null &&
      (preview == null || (_comic && preview!.comicPreview == 0));

  bool get _comic => format?.isComic ?? false;

  LibrarySourceFile _withSource(String source) => LibrarySourceFile(
    locationId,
    source,
    entry,
    failure: failure,
    preview: preview,
  );

  LibrarySourceFile _withPreview(SourcePreview? preview) => LibrarySourceFile(
    locationId,
    source,
    entry,
    failure: failure,
    preview: preview,
  );
}

/// How many unopened files are previewed at once.
const sourcePreviewConcurrency = 3;

// Save inventories and collision searches retain their own budget rather than
// growing with the connection discovery limit.
const _maxSaveEntries = 100000;

/// Scan activity, not an estimate of a provider's unknown total. Books are
/// unique EPUB/PDF candidates seen in the current source, not admitted content.
final class LibraryDiscoveryProgress {
  const LibraryDiscoveryProgress({
    required this.source,
    required this.sourceIndex,
    required this.sourceCount,
    required this.booksFound,
  });

  final String source;
  final int sourceIndex;
  final int sourceCount;
  final int booksFound;
}

/// Shared by the application's bridges, not owned by a dialog or widget.
/// Mutations and staged admissions are serialized, so removing a grant cannot
/// race a late import into publishing an unassociated, apparently local book.
final class LibraryFolders {
  LibraryFolders(
    this._preferences,
    this._library,
    this._locations,
    this._newPath,
    this._cache, {
    List<ConnectionProvider> providers = const [FolderConnectionProvider()],
    Map<BookFormat, BookPreviewer> previewers = const {
      BookFormat.epub: EpubPreviewer(),
    },
    this.folderSources = true,
  }) : _providers = List.unmodifiable(providers),
       _previewers = Map.unmodifiable(previewers);

  /// How an unopened file of each format is previewed; a format without
  /// one keeps its generated cover until it is opened.
  final Map<BookFormat, BookPreviewer> _previewers;

  /// Whether device folders may be read as book sources. Phones and tablets
  /// read books only from files they were given and from storage accounts
  /// (RFD 12 outcome 6): a folder connection kept from an earlier build is
  /// listed so it can be removed, but is never scanned or offered.
  final bool folderSources;

  bool _scans(LibraryConnection grant) =>
      folderSources || grant.provider != FolderConnectionProvider.providerId;

  List<LibraryConnection> get _scanned =>
      _grants.where(_scans).toList(growable: false);

  final Preferences _preferences;
  final Library _library;
  final LibraryLocations _locations;
  final Future<String> Function() _newPath;
  final BookFileCache _cache;
  final List<ConnectionProvider> _providers;
  final Map<String, int> _generations = {};
  List<LibraryConnection> _grants = const [];
  List<LibraryConnection> _releases = const [];
  Map<String, LocationFailure?> _scanFailures = const {};

  /// Where each connection's next bounded pass of files read to settle New
  /// starts (RFD 29).
  final _unverifiedAfter = <String, String?>{};
  Map<String, LocationFailure?> _refreshFailures = const {};

  /// At most one warning per configured connection, never raw provider errors.
  List<({String source, LocationFailure? failure})> get scanWarnings =>
      List.unmodifiable([
        for (final grant in _grants)
          if (_scanFailures.containsKey(grant.id) ||
              _refreshFailures.containsKey(grant.id))
            (
              source: grant.label,
              failure: _scanFailures.containsKey(grant.id)
                  ? _scanFailures[grant.id]
                  : _refreshFailures[grant.id],
            ),
      ]);

  /// Each current connection's last scan or refresh failure, by connection
  /// id. A connection that last read without one is absent.
  Map<String, LocationFailure?> get failures {
    final failures = {..._refreshFailures, ..._scanFailures};
    return Map.unmodifiable({
      for (final grant in _grants)
        if (failures.containsKey(grant.id)) grant.id: failures[grant.id],
    });
  }

  /// Disconnected sources whose sign-in could not be deleted from this device
  /// yet. Each is saved together with its removal, as the same opaque
  /// credential reference the connection kept, never a token, so deleting it
  /// can be tried again after Settings closes or the app restarts.
  List<LibraryConnection> get pendingReleases => _releases;

  bool _discovered = false;
  bool _loaded = false;
  Future<void> _tail = Future.value();
  bool _closed = false;

  /// The previews in flight from each connection, cancelled when it is
  /// removed or pointed at another directory.
  final Map<String, Set<CancellationToken>> _previewCancellations = {};

  void _cancelPreviews(String id) {
    for (final token in _previewCancellations.remove(id) ?? const {}) {
      token.cancel();
    }
  }

  Future<T> _serial<T>(Future<T> Function() effect) {
    if (_closed) return Future.error(const CoreException.cancelled());
    final result = _tail.then((_) => effect());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> drain() => _tail;

  Future<void> close() {
    _closed = true;
    for (final id in _previewCancellations.keys.toList()) {
      _cancelPreviews(id);
    }
    return drain();
  }

  // All callers run inside _serial. Publish successful initialization only;
  // configuration read/write failures must be retryable in this same service.
  Future<void> _load({CancellationToken? cancellation}) async {
    if (_loaded) return;
    final releases = await _preferences.get('device.library.releases');
    if (releases != null) {
      _releases = List.unmodifiable(
        (jsonDecode(releases) as List).map(
          (value) => LibraryConnection.fromJson(value as List),
        ),
      );
    }
    final raw = await _preferences.get('device.library.folders');
    if (raw == null) {
      _loaded = true;
      return;
    }
    final grants = _decodeGrants(raw);
    await _refresh(grants, cancellation: cancellation);
    for (final grant in _grants) {
      _generations[grant.id] = await _locations.connect(grant.id, grant.label);
    }
    _loaded = true;
  }

  List<LibraryConnection> _decodeGrants(String raw) => (jsonDecode(raw) as List)
      .map(
        (value) => value is Map
            ? FolderConnectionProvider.migrate(value.cast<String, dynamic>())
            : LibraryConnection.fromJson(value as List),
      )
      .toList();

  Future<List<LibrarySourceFile>> _storedFiles(
    List<LibraryConnection> grants, {
    List<BookLocator>? locators,
  }) async {
    final labels = {
      for (final grant in grants.where(_scans)) grant.id: grant.label,
    };
    final previews = await _locations.previews(locators: locators);
    return [
      for (final file in await _locations.catalog(locators: locators))
        if (labels[file.locationId] case final label?)
          LibrarySourceFile(
            file.locationId,
            label,
            file.entry,
            failure: _scanFailures[file.locationId],
            preview:
                previews[(locationId: file.locationId, key: file.entry.key)],
          ),
    ];
  }

  Future<void> _refresh(
    List<LibraryConnection> grants, {
    CancellationToken? cancellation,
  }) async {
    final next = <LibraryConnection>[];
    final failures = <String, LocationFailure?>{};
    for (final grant in grants) {
      cancellation.throwIfCancelled();
      try {
        next.add(await _provider(grant.provider).refresh(grant));
      } catch (error) {
        if (error is CoreException && error.kind == CoreErrorKind.cancelled) {
          rethrow;
        }
        // Isolate provider failures, including unexpected adapter errors, but
        // expose a warning instead of pretending refresh succeeded. The old
        // grant may still work; only an access attempt changes availability.
        next.add(grant);
        failures[grant.id] = error is LocationException ? error.failure : null;
      }
    }
    cancellation.throwIfCancelled();
    // Persistence is an application failure, not a provider failure. Do not
    // swallow it or publish configuration that was not saved successfully.
    await _save(next);
    _grants = List.unmodifiable(next);
    _refreshFailures = Map.unmodifiable(failures);
  }

  Future<List<LibraryConnection>> list() => _serial(() async {
    await _load();
    return _grants;
  });

  /// The first connected location is the default until the reader chooses.
  /// An explicit private-library choice is distinct from having no preference.
  Future<
    ({
      List<({LibraryConnection connection, int generation})> locations,
      String? selected,
    })
  >
  saveOptions() => _serial(() async {
    await _load();
    final locations = _scanned;
    return (
      locations:
          List<({LibraryConnection connection, int generation})>.unmodifiable([
            for (final connection in locations)
              (
                connection: connection,
                generation: _generations[connection.id]!,
              ),
          ]),
      selected: await _saveLocation(),
    );
  });

  Future<String?> _saveLocation() async {
    final saved = await _preferences.get('device.library.save-location');
    final locations = _scanned;
    return saved == 'private'
        ? null
        : locations.where((g) => g.id == saved).firstOrNull?.id ??
              locations.firstOrNull?.id;
  }

  Future<void> selectSaveLocation(String? id) => _serial(() async {
    await _load();
    if (id != null && !_scanned.any((g) => g.id == id)) {
      throw const LocationException(LocationFailure.revoked);
    }
    await _preferences.set('device.library.save-location', id ?? 'private');
  });

  /// The downloaded bytes are verified before any external publication. A
  /// duplicate is an idempotent Add, not an instruction to open the reader.
  /// Grant changes and other admissions cannot interleave with publication.
  Future<({Book book, bool existing})> saveDownloadedBook(
    String path, {
    required String? locationId,
    required String catalog,
    required String title,
    required String? author,
    required BookFormat format,
    required ({int generation, String? directory})? destination,
    required CatalogAcquisition acquisition,
    CancellationToken? cancellation,
  }) => _serial(() async {
    await _load(cancellation: cancellation);
    cancellation.throwIfCancelled();
    if (locationId != null &&
        (destination == null ||
            _generations[locationId] != destination.generation ||
            _grant(locationId).directory != destination.directory)) {
      throw const CatalogDestinationChanged();
    }
    return _saveNewBook(
      path,
      locationId: locationId,
      catalog: catalog,
      title: title,
      author: author,
      format: format,
      acquisition: acquisition,
      cancellation: cancellation,
    );
  });

  /// Books handed to Shōsai, by Choose files on a phone or tablet or by
  /// another app opening them in Shōsai, go where catalog downloads go: the
  /// _Save new books to_ location as it is now. There each keeps its own
  /// [names] entry (by default its path's file name) at the top of the
  /// location, cleaned and numbered like every name Shōsai writes (RFD 12,
  /// Layout of the save location). The private library still names its
  /// copies by content hash. Each file is reported on its own, continuing
  /// past failures, as [Library.importPaths] does.
  Future<ImportReport> saveHandedBooks(
    List<String> paths, {
    List<String>? names,
    CancellationToken? cancellation,
  }) async {
    if (paths.length > maxSelectedImportPaths ||
        (names != null && names.length != paths.length)) {
      throw const CoreException.invalidRequest('Invalid handed books.');
    }
    var imported = 0, failed = 0, cancelled = false;
    final items = <ImportItem>[];
    for (final (index, path) in paths.indexed) {
      if (cancellation?.isCancelled ?? false) {
        cancelled = true;
        break;
      }
      ImportItem item;
      try {
        item = await _serial(() async {
          await _load(cancellation: cancellation);
          checkBookPath(path);
          final name =
              names?[index] ?? path.substring(path.lastIndexOf('/') + 1);
          // A provider can hand us an extensionless copy. Keep known file
          // signatures first, and let the inspector validate hinted text.
          final hint = BookFormat.fromPath(name);
          final format =
              await detectBookFormat(path) ??
              (hint == BookFormat.fb2 ? hint : null);
          if (format == null) {
            throw const CoreException(
              CoreErrorKind.unsupported,
              'Unsupported format.',
            );
          }
          final dot = name.lastIndexOf('.');
          final title = dot < 0 ? name : name.substring(0, dot);
          // The record keeps the path it was saved from. A handed path can be
          // reused for another book (iOS Inbox/Notes.pdf), so save from a
          // fresh copy that is deleted afterwards, as catalog downloads do.
          final staging = await Directory(await _newPath()).create();
          try {
            final staged =
                '${staging.path}/${bookFileName(title, null, format.name)}';
            await copyAndFingerprint(path, staged, cancellation: cancellation);
            final saved = await _saveNewBook(
              staged,
              locationId: await _saveLocation(),
              catalog: null,
              title: title,
              author: null,
              format: format,
              cancellation: cancellation,
            );
            return ImportItem.imported(
              path,
              saved.book,
              duplicate: saved.existing,
            );
          } finally {
            await staging.delete(recursive: true);
          }
        });
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) {
          cancelled = true;
          break;
        }
        item = ImportItem.failed(path, error.message);
      } on LocationException catch (error) {
        item = ImportItem.failed(path, 'Location ${error.failure.name}.');
      } on FileSystemException catch (error) {
        item = ImportItem.failed(
          path,
          'Could not import: ${error.osError?.message ?? error.message}',
        );
      }
      item.book == null ? failed++ : imported++;
      if (items.length < maxImportReportItems) items.add(item);
    }
    return ImportReport(
      imported: imported,
      failed: failed,
      cancelled: cancelled,
      items: List.unmodifiable(items),
    );
  }

  /// Save [path] to [locationId], or to the private library when it is null.
  /// A catalog download goes into a folder named for its [catalog]; a null
  /// [catalog] writes at the top of the location. The [acquisition] a
  /// catalog download records commits with the book. Runs inside [_serial].
  Future<({Book book, bool existing})> _saveNewBook(
    String path, {
    required String? locationId,
    required String? catalog,
    required String title,
    required String? author,
    required BookFormat format,
    CatalogAcquisition? acquisition,
    CancellationToken? cancellation,
  }) async {
    final fingerprint = await fingerprintFile(path, cancellation: cancellation);
    final known = await _library.withContent(fingerprint.hash);
    // Verified bytes the library already holds came from this edition too.
    Future<({Book book, bool existing})> reuse(Book book) async {
      if (acquisition != null) {
        await _library.recordCatalogAcquisition(book.contentHash, acquisition);
      }
      return (book: book, existing: true);
    }

    if (known != null) {
      if (known.located) {
        // Reuse a copy only when it still reads with these bytes; a missing
        // one is saved again below and joins the same book by its hash.
        try {
          await _withBookFile(known, (_) async {}, cancellation: cancellation);
          return await reuse(known);
        } on LocationException {
          cancellation.throwIfCancelled();
        }
      } else if (await fileHasFingerprint(known.path, fingerprint)) {
        return reuse(known);
      } else if (known.managed) {
        // A damaged private copy is repaired where it is, never moved.
        locationId = null;
      }
    }
    if (locationId == null) {
      // A located book here failed to read just now, so its private copy
      // becomes the one it opens from, in the same commit. Its source
      // admissions stay: a scan recognizes those files, and Private stays
      // the copy the book reads.
      final item = await _library.importFile(
        path,
        managed: true,
        replaceCopies: known != null && known.located,
        acquisition: acquisition,
        cancellation: cancellation,
      );
      if (item.book == null) {
        throw CoreException.malformed(
          item.error ?? 'The book could not be added.',
        );
      }
      return (book: item.book!, existing: item.duplicate);
    }
    final grant = _grant(locationId);
    if (!_scans(grant)) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'Folders are not book sources on this device.',
      );
    }
    final adapter = await _provider(grant.provider).open(grant);
    if (adapter is! LibrarySaveLocation) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'This location cannot safely save new books.',
      );
    }
    final metadata = await _library.inspectFile(path, format, cancellation);
    if (!await fingerprint.unchangedSince(path)) {
      throw const CoreException.conflict('The downloaded file changed.');
    }
    final directory = catalog == null
        ? grant.directory
        : (await _saveFolder(
            adapter,
            grant.directory,
            catalog,
            cancellation,
          )).key;
    final plain = bookFileName(title, author, format.name);
    final extension = '.${format.name}';
    final stem = bookNameKey(
      plain.substring(0, plain.length - extension.length),
    );
    // A failed local admission may have already published a numbered name.
    // Adopt identical bytes only in this generated series, not arbitrary files.
    final names = RegExp(
      '^${RegExp.escape(stem)}'
      r'(?: \((?:[2-9]|[1-9][0-9]+)\))?'
      '${RegExp.escape(extension)}'
      r'$',
    );
    List<LocationEntry> matches = [];
    LocationException? publicationFailure;
    for (
      var attempt = 0;
      attempt < 8 || publicationFailure != null;
      attempt++
    ) {
      final entries = await _saveEntries(adapter, directory, cancellation);
      matches = [];
      for (final entry in entries.where(
        (e) =>
            e.readable && !e.isDirectory && names.hasMatch(bookNameKey(e.name)),
      )) {
        final current = await adapter.stat(
          entry.key,
          cancellation: cancellation,
        );
        if (current.isDirectory || current.size != fingerprint.size) continue;
        bool same = current.sha256 == fingerprint.hash;
        if (!same && current.dropboxContentHash != null) {
          final parts = <int>[];
          final input = await File(path).open();
          try {
            while (true) {
              cancellation.throwIfCancelled();
              final block = await input.read(4 * 1024 * 1024);
              if (block.isEmpty) break;
              parts.addAll(sha256.convert(block).bytes);
            }
          } finally {
            await input.close();
          }
          same = sha256.convert(parts).toString() == current.dropboxContentHash;
        }
        if (!same && grant.provider == FolderConnectionProvider.providerId) {
          final digest = await sha256
              .bind(
                adapter.read(
                  current.key,
                  end: fingerprint.size + 1,
                  cancellation: cancellation,
                ),
              )
              .first;
          same = digest.toString() == fingerprint.hash;
        }
        if (!same) continue;
        final after = await adapter.stat(
          current.key,
          cancellation: cancellation,
        );
        if (after.size == current.size && after.revision == current.revision) {
          matches.add(after);
        }
      }
      if (matches.isNotEmpty) break;
      // A lost create response can mean the provider committed the file.
      // Reconcile verified bytes once, but never repeat an uncertain write.
      if (publicationFailure != null) throw publicationFailure;
      final taken = entries.map((e) => bookNameKey(e.name)).toSet();
      var number = 1;
      while (taken.contains(
        bookNameKey(bookFileName(title, author, format.name, number: number)),
      )) {
        if (++number > _maxSaveEntries + 1) {
          throw const CoreException.limitExceeded(
            'Too many destination names.',
          );
        }
      }
      cancellation.throwIfCancelled();
      try {
        matches = [
          await adapter.createFile(
            bookFileName(title, author, format.name, number: number),
            File(path).openRead(),
            directory: directory,
            cancellation: cancellation,
          ),
        ];
        break;
      } on CoreException catch (error) {
        if (error.kind != CoreErrorKind.conflict) rethrow;
        // Re-list and recheck identical bytes: a race must not blindly number
        // a file another device just saved with the same content.
      } on LocationException catch (error) {
        if (error.failure != LocationFailure.offline) rethrow;
        publicationFailure = error;
      }
    }
    if (matches.isEmpty) {
      throw const CoreException.conflict('The destination keeps changing.');
    }
    // Publication/adoption is the commit boundary. Do not cancel between
    // admitting these bytes and associating their durable provider locations.
    final item = await _locations.importPublished(
      path,
      format,
      fingerprint,
      metadata,
      locationId,
      _generations[locationId]!,
      matches,
      acquisition: acquisition,
    );
    // An existing book's new copy may change what the catalog matches.
    _library.onCatalogMatchNeeded?.call();
    final book = item.book;
    await _cache.withFile(book, () => File(path).openRead(), (_) async {});
    return (book: (await _library.get(book.id))!, existing: item.existing);
  }

  Future<List<LocationEntry>> _saveEntries(
    LibraryLocation location,
    String? directory,
    CancellationToken? cancellation,
  ) async {
    final entries = <LocationEntry>[];
    final cursors = <String?>{};
    String? cursor;
    do {
      cancellation.throwIfCancelled();
      if (!cursors.add(cursor)) {
        throw const CoreException.malformed('Repeated destination page.');
      }
      final page = location is LibrarySaveInventory
          ? await (location as LibrarySaveInventory).listForSave(
              directory: directory,
              cursor: cursor,
              limit: 500,
              cancellation: cancellation,
            )
          : await location.list(
              directory: directory,
              cursor: cursor,
              limit: 500,
              cancellation: cancellation,
            );
      entries.addAll(page.entries);
      if (entries.length > _maxSaveEntries) {
        throw const CoreException.limitExceeded(
          'Too many destination entries.',
        );
      }
      cursor = page.nextCursor;
    } while (cursor != null);
    return entries;
  }

  Future<LocationEntry> _saveFolder(
    LibrarySaveLocation location,
    String? parent,
    String source,
    CancellationToken? cancellation,
  ) async {
    final folder = bookFolderName(source);
    for (var attempt = 0; attempt < 8; attempt++) {
      final entries = await _saveEntries(location, parent, cancellation);
      for (var number = 1; number <= _maxSaveEntries + 1; number++) {
        final name = number == 1 ? folder : '$folder ($number)';
        final matches = entries
            .where((e) => bookNameKey(e.name) == bookNameKey(name))
            .toList();
        final folders =
            matches.where((e) => e.readable && e.isDirectory).toList()
              ..sort((a, b) {
                final left = utf8.encode(a.name), right = utf8.encode(b.name);
                for (var i = 0; i < min(left.length, right.length); i++) {
                  if (left[i] != right[i]) return left[i].compareTo(right[i]);
                }
                final order = left.length.compareTo(right.length);
                if (order != 0) return order;
                final created = (a.addedAt ?? DateTime.utc(1970)).compareTo(
                  b.addedAt ?? DateTime.utc(1970),
                );
                return created != 0 ? created : a.key.compareTo(b.key);
              });
        if (folders.isNotEmpty) return folders.first;
        if (matches.isNotEmpty) continue;
        try {
          return await location.createDirectory(
            name,
            directory: parent,
            cancellation: cancellation,
          );
        } on CoreException catch (error) {
          if (error.kind != CoreErrorKind.conflict) rethrow;
          break; // A concurrent creator won; prefer its folder on re-list.
        }
      }
    }
    throw const CoreException.conflict('The source folder keeps changing.');
  }

  ConnectionProvider _provider(String id) => _providers.firstWhere(
    (provider) => provider.id == id,
    orElse: () => throw const CoreException(
      CoreErrorKind.unsupported,
      'Unknown connection provider.',
    ),
  );

  Future<LibraryConnection?> setup(String provider, String id) {
    if (!folderSources && provider == FolderConnectionProvider.providerId) {
      return Future.error(
        const CoreException(
          CoreErrorKind.unsupported,
          'Folders are not book sources on this device.',
        ),
      );
    }
    return _provider(provider).setup(id);
  }

  bool _sameAccess(LibraryConnection first, LibraryConnection second) =>
      first.provider == second.provider &&
      _provider(first.provider).sameAccess(first, second);

  /// The picker is injected and awaited by the controller. Persist only grants,
  /// never access tokens, passwords, or the book bytes themselves.
  Future<void> add(LibraryConnection grant) => _serial(() async {
    await _load();
    // Picking the same SAF tree twice must not produce two independent owners
    // of one Android permission: removing either would revoke the other.
    final existing = _grants
        .where((entry) => _sameAccess(entry, grant))
        .firstOrNull;
    if (existing != null) {
      _generations[existing.id] = await _locations.connect(
        existing.id,
        existing.label,
      );
      _discovered = false;
      return;
    }
    final next = [..._grants.where((entry) => entry.id != grant.id), grant];
    if (next.length > 32) {
      throw const CoreException.limitExceeded(
        'At most 32 folders may be connected.',
      );
    }
    await _save(next);
    _generations[grant.id] = await _locations.connect(grant.id, grant.label);
    _grants = List.unmodifiable(next);
    _discovered = false;
  });

  /// Replace only authorization, never the source identity, directory or its
  /// catalog/cache. The caller owns the unused grant until persistence adopts
  /// it, and must discard it if validation, cancellation or saving fails.
  Future<void> reconnect(
    LibraryConnection previous,
    LibraryConnection authorization, {
    CancellationToken? cancellation,
  }) => _serial(() async {
    cancellation.throwIfCancelled();
    await _load(cancellation: cancellation);
    final current = _grant(previous.id);
    if (!_sameAccess(current, previous) ||
        current.directory != previous.directory ||
        authorization.id != current.id ||
        authorization.provider != current.provider) {
      throw const CoreException.cancelled();
    }
    final next = LibraryConnection(
      current.id,
      current.label,
      current.provider,
      authorization.configuration,
      directory: current.directory,
      directoryLabel: current.directoryLabel,
    );
    final provider = _provider(current.provider);
    final location = await provider.open(next);
    if (next.directory == null) {
      // Legacy root connections have no account identifier. Require ownership
      // of a known file when there is one, rather than adopting another
      // account's root and reconciling the old books against unrelated files.
      final keys = await _locations.connectionKeys(current.id);
      var matched = keys.isEmpty;
      for (final key in keys) {
        try {
          await location.stat(key, cancellation: cancellation);
          matched = true;
          break;
        } on LocationException catch (error) {
          if (error.failure == LocationFailure.offline) rethrow;
        }
      }
      if (!matched) throw const LocationException(LocationFailure.revoked);
    }
    await location.list(
      directory: next.directory,
      limit: 1,
      cancellation: cancellation,
    );
    cancellation.throwIfCancelled();
    final grants = [
      for (final grant in _grants) grant.id == next.id ? next : grant,
    ];
    // Adopt configuration and generation in one transaction. A close after
    // this commit must not discard the now-durable credential.
    final generation = await _locations.connect(
      current.id,
      current.label,
      preferences: {
        'device.library.folders': jsonEncode([
          for (final grant in grants) grant.toJson(),
        ]),
      },
    );
    _grants = List.unmodifiable(grants);
    _generations[current.id] = generation;
    _cancelPreviews(current.id);
    _discovered = false;
    // The new authorization just listed the source, so neither an earlier
    // refresh nor an earlier scan failure describes it any more.
    _refreshFailures = Map.unmodifiable(
      {..._refreshFailures}..remove(current.id),
    );
    _scanFailures = Map.unmodifiable({..._scanFailures}..remove(current.id));
    try {
      await provider.release(current);
    } catch (_) {
      // The replacement is already durable. Failure to delete the obsolete
      // local credential must not undo it or report a failed authorization.
    }
  });

  /// Explicitly verify failed book links online, bypassing cache reads without
  /// evicting or replacing any payload. No discovery or admission is performed.
  Future<({int verified, int unavailable})> revalidate(
    String id, {
    CancellationToken? cancellation,
  }) => _serial(() async {
    cancellation.throwIfCancelled();
    await _load(cancellation: cancellation);
    final grant = _grant(id);
    if (!_scans(grant)) {
      throw const CoreException.invalidRequest('This source cannot be read.');
    }
    final location = await _provider(grant.provider).open(grant);
    cancellation.throwIfCancelled();
    return _locations.revalidate(
      location,
      _generations[id]!,
      cancellation: cancellation,
    );
  });

  /// Read [files], whose content is still unidentified, so series decisions
  /// and collections can name their bytes. A file that cannot be read stays
  /// unread; [LibraryEditions.resolveUnread] reports which, and a
  /// collection refuses it.
  Future<void> readSeriesFiles(
    List<BookLocator> files, {
    CancellationToken? cancellation,
  }) => _serial(() async {
    await _load(cancellation: cancellation);
    final byLocation = <String, List<String>>{};
    for (final file in files) {
      (byLocation[file.locationId] ??= []).add(file.key);
    }
    for (final MapEntry(key: id, value: keys) in byLocation.entries) {
      final grant = _grants.where((grant) => grant.id == id).firstOrNull;
      final generation = _generations[id];
      if (grant == null || generation == null || !_scans(grant)) continue;
      try {
        final location = await _provider(grant.provider).open(grant);
        try {
          await _locations.readSeriesDigests(
            location,
            generation,
            keys: keys,
            cancellation: cancellation,
          );
        } finally {
          await _matchAcquired(id, keys);
        }
      } on LocationException {
        // The caller reports the file that could not be read.
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
      }
    }
  });

  /// The longest name a reader can give a connection, in characters.
  static const maxNameLength = 80;

  /// Names a connection as the reader chose; its kind, account, folder and
  /// books stay as they are.
  Future<void> rename(String id, String label) => _serial(() async {
    await _load();
    final name = label.trim();
    if (name.isEmpty || name.runes.length > maxNameLength) {
      throw const CoreException.invalidRequest(
        'A source name has 1 to $maxNameLength characters.',
      );
    }
    final grant = _grant(id);
    if (grant.label == name) return;
    final next = LibraryConnection(
      grant.id,
      name,
      grant.provider,
      // A folder was named after itself; keep that name for its root once
      // the reader names the source otherwise.
      grant.provider == FolderConnectionProvider.providerId &&
              !grant.configuration.containsKey('name')
          ? {...grant.configuration, 'name': grant.label}
          : grant.configuration,
      directory: grant.directory,
      directoryLabel: grant.directoryLabel,
    );
    final grants = [for (final item in _grants) item.id == id ? next : item];
    // The library's own record of the source carries its name too, saved in
    // the same transaction as the connection. Its generation stays, so work
    // already under way for the source, such as a download, still lands.
    await _locations.rename(
      id,
      name,
      preferences: {
        'device.library.folders': jsonEncode([
          for (final grant in grants) grant.toJson(),
        ]),
      },
    );
    _grants = List.unmodifiable(grants);
  });

  Future<void> configure(String id, {String? directory, String? label}) =>
      _serial(() async {
        await _load();
        final grant = _grant(id);
        final next = grant.withDirectory(directory, label);
        final grants = [
          for (final item in _grants) item.id == id ? next : item,
        ];
        _cancelPreviews(id);
        // The new folder and its cleared listing commit together, so its
        // first scan never inherits the old folder's baseline.
        await _locations.clearCatalog(
          id,
          preferences: {
            'device.library.folders': jsonEncode([
              for (final grant in grants) grant.toJson(),
            ]),
          },
        );
        _grants = List.unmodifiable(grants);
        _discovered = false;
      });

  /// Scan metadata. A bounded traversal follows provider directory keys, not
  /// file paths. It reads the bytes of only a file whose size matches
  /// content the reader removed, to keep that content hidden wherever it
  /// moves (see [LibraryLocations.hideRemovedCopies]). Publish only complete scans:
  /// an interrupted/offline listing must not mark its unseen files missing.
  /// Before a provider refresh, [onCached] can read the grouped shelf from
  /// the store. It runs inside the folder operation and must not await other
  /// serialized folder methods. [onBatch] replaces the offers for up to 50
  /// changed keys; no changed keys withdraws the entire failed source.
  Future<List<LibrarySourceFile>> discover({
    bool refresh = false,
    CancellationToken? cancellation,
    void Function(LibraryDiscoveryProgress progress)? onProgress,
    Future<void> Function(List<LibrarySourceFile>)? onCached,
    void Function(
      String sourceId,
      List<String> changed,
      List<LibrarySourceFile> files,
    )?
    onBatch,
  }) => _serial(() async {
    await _discover(
      refresh: refresh,
      cancellation: cancellation,
      onProgress: onProgress,
      onCached: onCached == null
          ? null
          : (_) async => onCached(await sourceFiles(null)),
      onBatch: onBatch,
    );
    return _storedFiles(_grants);
  });

  /// Scan into SQLite and return connection IDs, not the entire catalog.
  /// The cached callback may read [sourceFiles], which never joins this queue.
  Future<List<String>> discoverLocations({
    bool refresh = false,
    CancellationToken? cancellation,
    void Function(LibraryDiscoveryProgress progress)? onProgress,
    Future<void> Function(List<String>)? onCached,
    void Function(String, List<String>, List<LibrarySourceFile>)? onBatch,
  }) => _serial(() async {
    await _discover(
      refresh: refresh,
      cancellation: cancellation,
      onProgress: onProgress,
      onCached: onCached,
      onBatch: onBatch,
    );
    return List.unmodifiable(_scanned.map((grant) => grant.id));
  });

  /// The permitted source scope, without opening providers or joining a scan.
  Future<List<String>> sourceLocations() async => [
    for (final grant in await sourceConnections()) grant.id,
  ];

  /// The connections in [sourceLocations], with their names and kinds.
  Future<List<LibraryConnection>> sourceConnections() async {
    final raw = await _preferences.get('device.library.folders');
    return raw == null ? const [] : [..._decodeGrants(raw).where(_scans)];
  }

  /// Read only requested, currently permitted source records without opening
  /// providers or re-entering the serialized scan that requested a cached page.
  Future<List<LibrarySourceFile>> sourceFiles(
    List<BookLocator>? locators,
  ) async {
    final raw = await _preferences.get('device.library.folders');
    return _storedFiles(
      raw == null ? [] : _decodeGrants(raw),
      locators: locators,
    );
  }

  Future<void> _discover({
    required bool refresh,
    CancellationToken? cancellation,
    void Function(LibraryDiscoveryProgress progress)? onProgress,
    Future<void> Function(List<String>)? onCached,
    void Function(String, List<String>, List<LibrarySourceFile>)? onBatch,
  }) async {
    cancellation.throwIfCancelled();
    if (onCached != null && (!_discovered || refresh)) {
      final raw = await _preferences.get('device.library.folders');
      final grants = raw == null ? <LibraryConnection>[] : _decodeGrants(raw);
      if (grants.any(_scans)) {
        await onCached([for (final grant in grants.where(_scans)) grant.id]);
        cancellation.throwIfCancelled();
      }
    }
    final wasLoaded = _loaded;
    await _load(cancellation: cancellation);
    if (refresh && wasLoaded) {
      await _refresh(_grants, cancellation: cancellation);
    }
    if (_discovered && !refresh) return;
    _discovered = false;
    final baseline = await _locations.catalogLocations();
    final failures = <String, LocationFailure?>{};
    final scanned = _scanned;
    for (final grant in scanned) {
      cancellation.throwIfCancelled();
      final generation = _generations[grant.id]!;
      final entries = <String, LocationEntry>{};
      void report() => onProgress?.call(
        LibraryDiscoveryProgress(
          source: grant.directoryLabel ?? grant.label,
          sourceIndex: scanned.indexOf(grant) + 1,
          sourceCount: scanned.length,
          booksFound: entries.length,
        ),
      );
      report();
      try {
        final location = await _provider(grant.provider).open(grant);
        final provisional = onBatch != null && !baseline.contains(grant.id);
        var count = 0;
        await for (final page in _discoveryPages(
          location,
          grant.directory,
          cancellation,
          grant.directoryLabel,
        )) {
          cancellation.throwIfCancelled();
          final changed = <String>{};
          for (final item in page) {
            final entry = item.entry;
            if (++count > maxDiscoveryEntries ||
                item.depth < 0 ||
                item.depth > 32) {
              throw const CoreException.limitExceeded(
                'The source contains too many entries.',
              );
            }
            if (!entry.isDirectory &&
                BookFormat.fromExtension(entry.name.split('.').last) != null) {
              entries[entry.key] = entry.withKnownSize();
              if (provisional) changed.add(entry.key);
              if (entries.length > maxDiscoveredBooks) {
                throw const CoreException.limitExceeded(
                  'The source contains too many books.',
                );
              }
            } else if (entries.remove(entry.key) != null && provisional) {
              changed.add(entry.key);
            }
          }
          final batch = changed.toList();
          for (var start = 0; start < batch.length; start += 50) {
            final slice = batch.sublist(start, min(start + 50, batch.length));
            final candidates = [for (final key in slice) ?entries[key]];
            final keys = await _locations.provisionalKeys(grant.id, candidates);
            cancellation.throwIfCancelled();
            onBatch!(grant.id, slice, [
              for (final e in candidates)
                if (keys.contains(e.key))
                  LibrarySourceFile(
                    grant.id,
                    grant.label,
                    // Shown while a first scan runs, a file has no added
                    // time until the scan publishes (RFD 29).
                    LocationEntry(
                      key: e.key,
                      name: e.name,
                      isDirectory: e.isDirectory,
                      size: e.size,
                      revision: e.revision,
                      folderName: e.folderName,
                      sha256: e.sha256,
                      dropboxContentHash: e.dropboxContentHash,
                      readable: e.readable,
                    ),
                  ),
            ]);
          }
          report();
        }
        cancellation.throwIfCancelled();
        try {
          await _locations.scan(
            grant.id,
            generation,
            entries.values.toList(),
            stampFirstListed:
                grant.provider == FolderConnectionProvider.providerId,
          );
          await _locations.hideRemovedCopies(
            location,
            generation,
            cancellation: cancellation,
          );
          // Series decisions name such files by bytes this scan forgot.
          await _locations.readSeriesDigests(
            location,
            generation,
            cancellation: cancellation,
          );
          // A file with a new revision at the same size is New only if its
          // bytes changed, which only reading it tells (RFD 29).
          final unverified = await _locations.unverifiedKeys(
            grant.id,
            after: _unverifiedAfter[grant.id],
          );
          // A full batch continues after its last key next time; a shorter
          // one starts again from the first, to retry failed reads.
          _unverifiedAfter[grant.id] = unverified.length < 200
              ? null
              : unverified.last;
          if (unverified.isNotEmpty) {
            await _locations.readSeriesDigests(
              location,
              generation,
              keys: unverified,
              cancellation: cancellation,
            );
          }
        } finally {
          // A scan may learn digests anywhere in the location.
          await _matchAcquired(grant.id);
        }
      } on LocationException catch (error) {
        onBatch?.call(grant.id, const [], const []);
        failures[grant.id] = error.failure;
        await _locations.unavailable(grant.id, generation, error.failure);
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
        onBatch?.call(grant.id, const [], const []);
        failures[grant.id] = null;
        // An invalid or over-limit source must not hide other connections or
        // local books, nor reconcile unseen files as missing. SQLite retains
        // the last complete listing.
      }
    }
    cancellation.throwIfCancelled();
    _scanFailures = Map.unmodifiable(failures);
    _discovered = true;
  }

  /// The reader opened the file at [path] (RFD 29). An ordinary folder
  /// connection that lists it as New with no digest yet reads that one file,
  /// so it is New no longer at once; other copies are read at the next scan.
  Future<void> settleOpened(
    String path, {
    CancellationToken? cancellation,
  }) async {
    final grants = await _serial(() async {
      await _load(cancellation: cancellation);
      return [
        for (final grant in _scanned)
          if (_generations[grant.id] case final generation?)
            (grant, generation),
      ];
    });
    for (final (grant, generation) in grants) {
      try {
        // Opening a location reads nothing; only a folder maps a path.
        final location = await _provider(grant.provider).open(grant);
        if (location is! FolderLocation) continue;
        final key = await location.keyFor(path);
        if (key == null || !await _locations.newUnread(grant.id, key)) {
          continue;
        }
        // Read and checked against its listed revision, never assumed to
        // hold what the reader verified.
        await _locations.readSeriesDigests(
          location,
          generation,
          keys: [key],
          cancellation: cancellation,
        );
      } on LocationException {
        // Unreachable now: the next scan reads it.
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled) rethrow;
      }
    }
  }

  /// The preview cover of the unopened file at [locator], or null.
  Future<Uint8List?> sourceCover(
    BookLocator locator, {
    LibrarySourceFile? file,
  }) async {
    final stored = await _locations.previewCover(locator);
    if (stored != null || file == null || file.preview?.coverPending != true) {
      return stored;
    }
    SourcePreview? completed;
    await previewSourceFiles(
      [file],
      onPreviewed: (result) => completed = result.preview,
      coverOnly: true,
      concurrency: 1,
    );
    if (completed == null) {
      throw const CoreException(
        CoreErrorKind.inaccessible,
        'Cover preview did not finish.',
      );
    }
    return _locations.previewCover(locator);
  }

  /// Read the title, author and cover of each [LibrarySourceFile.previewable]
  /// file among [files] through its connection's byte ranges, without
  /// downloading it, [sourcePreviewConcurrency] at a time.
  ///
  /// Each stored preview is reported to [onPreviewed] as the file carrying
  /// it. This runs beside the serialized mutations, never queued behind or
  /// ahead of them: opening a book or scanning does not wait for previews.
  /// What keeps a preview from outliving its grant or its bytes is the store,
  /// which refuses one from an older connection generation or for a file no
  /// longer listed as it was read. Removing or redirecting a connection
  /// cancels its previews; [cancellation] stops the whole pass. A file that
  /// cannot be previewed (not a readable EPUB, over a limit) is recorded as
  /// read, so it is not fetched again while unchanged; one that cannot be
  /// reached now is left to the next pass.
  Future<void> previewSourceFiles(
    List<LibrarySourceFile> files, {
    required void Function(LibrarySourceFile file) onPreviewed,
    bool Function(LibrarySourceFile file)? shouldPreview,
    void Function(LibrarySourceFile file)? onAttempted,
    CancellationToken? cancellation,
    int concurrency = sourcePreviewConcurrency,
    bool coverOnly = false,
  }) async {
    final pending = [
      for (final file in files)
        if ((coverOnly
                ? file.preview?.coverPending == true
                : file.previewable) &&
            _previewers.containsKey(file.format))
          file,
    ];
    final locations = <String, Future<LibraryLocation>>{};
    // One token per connection in this pass, stopped by the pass or by the
    // connection's removal.
    final tokens = <String, CancellationToken>{};
    CancellationToken tokenFor(String id) => tokens.putIfAbsent(id, () {
      final token = CancellationToken();
      unawaited(cancellation?.whenCancelled.then((_) => token.cancel()));
      _previewCancellations.putIfAbsent(id, () => {}).add(token);
      return token;
    });

    var matchable = false;
    final savedKeys = <String, List<String>>{};
    Future<void> preview(LibrarySourceFile file) async {
      final id = file.locationId;
      final generation = _generations[id];
      final grant = _grants.where((grant) => grant.id == id).firstOrNull;
      if (generation == null || grant == null || !_scans(grant)) return;
      final token = tokenFor(id);
      if (token.isCancelled) return;
      if (!(shouldPreview?.call(file) ?? true)) return;
      BookMetadata metadata;
      try {
        final location = await locations.putIfAbsent(
          id,
          () => _provider(grant.provider).open(grant),
        );
        final previewer = _previewers[file.format]!;
        metadata =
            await (previewer is CbzPreviewer && !coverOnly
                    ? const CbzPreviewer(includeCover: false)
                    : previewer)
                .preview(location, file.entry, cancellation: token);
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.cancelled || token.isCancelled) return;
        if (coverOnly || file.preview != null) return;
        metadata = const BookMetadata();
      } catch (_) {
        // Unreachable now (offline, revoked) or failing in its adapter: left
        // for a later pass, and the other files still get theirs.
        if (!token.isCancelled) onAttempted?.call(file);
        return;
      }
      if (token.isCancelled) return;
      onAttempted?.call(file);
      // Genre strings are mapped as an import maps them (RFD 25), so the
      // filter and Edit genres see the file's assertion.
      final mapped = BookMetadata(
        title: metadata.title,
        author: metadata.author,
        cover: metadata.cover,
        protection: metadata.protection,
        publication: _library.mapFileGenres(
          metadata.publication,
          comic: file._comic,
        ),
      );
      final saved = await _locations.savePreview(
        id,
        generation,
        file.entry,
        mapped,
        comicPreview: file._comic ? (coverOnly ? 2 : 1) : 0,
      );
      if (saved == null) return;
      // A new or replaced preview has not met any bytes yet, even ones a
      // match was asked for before the file left and came back.
      _matchedAcquisitions.remove((id, file.entry.key));
      if (metadata.publication.identifiers.isNotEmpty) matchable = true;
      (savedKeys[id] ??= []).add(file.entry.key);
      final previewed = file._withSource(_grant(id).label)._withPreview(saved);
      if (!token.isCancelled) onPreviewed(previewed);
    }

    Future<void> worker() async {
      while (pending.isNotEmpty &&
          !_closed &&
          !(cancellation?.isCancelled ?? false)) {
        await preview(pending.removeAt(0));
      }
    }

    try {
      await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
    } finally {
      for (final MapEntry(key: id, value: token) in tokens.entries) {
        _previewCancellations[id]?.remove(token);
        if (_previewCancellations[id]?.isEmpty ?? false) {
          _previewCancellations.remove(id);
        }
      }
      // Previews naming a work by identifier, or of bytes downloaded from
      // the catalog, are matched once per batch.
      var due = matchable;
      for (final MapEntry(key: id, value: keys) in savedKeys.entries) {
        if (await _acquiredSinceMatch(id, keys)) due = true;
      }
      if (due) _library.onCatalogMatchNeeded?.call();
    }
  }

  /// Files a catalog match was asked for this session because their
  /// preview and verified bytes of a catalog download met, by location and
  /// locator, with the digest they met. A new session's start runs a full
  /// match anyway.
  final _matchedAcquisitions = <(String, String), String>{};

  /// Asks for a catalog match (RFD 25) when a file of [location], or of its
  /// [keys], has a preview and verified bytes of a catalog download that
  /// had not met before, whichever came second and whatever work the
  /// preview names. Runs after previews, scans and digest reads, also ones
  /// cancelled part way, since each file's write commits on its own.
  Future<void> _matchAcquired(String location, [Iterable<String>? keys]) async {
    if (await _acquiredSinceMatch(location, keys)) {
      _library.onCatalogMatchNeeded?.call();
    }
  }

  /// Whether a file of [location], or of its [keys], has had its preview
  /// and catalog-download bytes meet since a match was last asked for it.
  Future<bool> _acquiredSinceMatch(
    String location, [
    Iterable<String>? keys,
  ]) async {
    if (_library.onCatalogMatchNeeded == null) return false;
    try {
      final found = await _library.acquiredPreviews(
        location,
        keys: keys?.toList(),
      );
      var fresh = false;
      for (final file in found) {
        final [location, locator, digest] = (jsonDecode(file) as List)
            .cast<String>();
        if (_matchedAcquisitions[(location, locator)] != digest) {
          _matchedAcquisitions[(location, locator)] = digest;
          fresh = true;
        }
      }
      return fresh;
    } on Object {
      // The next start's full match covers a check that could not run.
      return false;
    }
  }

  /// Continue metadata discovery beyond displayed pages, retaining at most one
  /// keyset batch. A failed file is revisited on the next pass, not in a loop.
  Future<BookLocator?> previewCatalogBatch({
    BookLocator? after,
    required void Function(LibrarySourceFile file) onPreviewed,
    bool Function(LibrarySourceFile file)? shouldPreview,
    void Function(LibrarySourceFile file)? onAttempted,
    required CancellationToken cancellation,
  }) async {
    cancellation.throwIfCancelled();
    final keys = await _locations.unpreviewedFiles(
      await sourceLocations(),
      after: after,
    );
    cancellation.throwIfCancelled();
    if (keys.isEmpty) return null;
    final files = await sourceFiles(keys);
    cancellation.throwIfCancelled();
    await previewSourceFiles(
      files,
      onPreviewed: onPreviewed,
      shouldPreview: shouldPreview,
      onAttempted: onAttempted,
      cancellation: cancellation,
    );
    cancellation.throwIfCancelled();
    return keys.last;
  }

  /// Optimized providers own server pagination; others retain the bounded
  /// directory-key traversal, including empty pages with a continuation.
  Stream<List<LocationTreeEntry>> _discoveryPages(
    LibraryLocation location,
    String? root,
    CancellationToken? cancellation,
    String? rootName,
  ) async* {
    if (location is RecursiveLibraryLocation) {
      yield* (location as RecursiveLibraryLocation).listRecursive(
        directory: root,
        cancellation: cancellation,
      );
      return;
    }
    final pending = <({String? key, String? name, int depth})>[
      (key: root, name: rootName, depth: 0),
    ];
    final visited = <String?>{};
    var count = 0;
    while (pending.isNotEmpty) {
      final directory = pending.removeLast();
      if (!visited.add(directory.key)) continue;
      String? cursor;
      final cursors = <String?>{};
      do {
        cancellation.throwIfCancelled();
        if (!cursors.add(cursor)) {
          throw const CoreException.malformed('Repeated source page.');
        }
        if (cursors.length > maxDiscoveryEntries) {
          throw const CoreException.limitExceeded('Too many source pages.');
        }
        final page = await location.list(
          directory: directory.key,
          cursor: cursor,
          cancellation: cancellation,
        );
        count += page.entries.length + page.omittedEntries;
        if (count > maxDiscoveryEntries) {
          throw const CoreException.limitExceeded(
            'The source contains too many entries.',
          );
        }
        yield [
          for (final entry in page.entries)
            (
              entry: LocationEntry(
                key: entry.key,
                name: entry.name,
                isDirectory: entry.isDirectory,
                size: entry.size,
                revision: entry.revision,
                folderName: entry.folderName ?? directory.name,
                sha256: entry.sha256,
                dropboxContentHash: entry.dropboxContentHash,
                addedAt: entry.addedAt,
              ),
              depth: directory.depth,
            ),
        ];
        for (final entry in page.entries.where((e) => e.isDirectory)) {
          pending.add((
            key: entry.key,
            name: entry.name,
            depth: directory.depth + 1,
          ));
        }
        cursor = page.nextCursor;
      } while (cursor != null);
    }
  }

  Future<void> discard(LibraryConnection grant) {
    // A picker can finish while the application is closing. Cleanup of a
    // never-adopted grant needs no new access to the already-closed store.
    Future<void> releaseUnused() async {
      if (!_grants.any((entry) => _sameAccess(entry, grant))) {
        await _provider(grant.provider).release(grant);
      }
    }

    return _closed
        ? drain().then((_) => releaseUnused())
        : _serial(() async {
            await _load();
            await releaseUnused();
          });
  }

  static String newId() {
    final random = Random.secure();
    return 'connection-${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  }

  Future<void> remove(String id) => _serial(() async {
    await _load();
    final grant = _grant(id);
    _cancelPreviews(id);
    final grants = _grants.where((entry) => entry.id != id).toList();
    final releases = [..._releases, grant];
    String encode(List<LibraryConnection> list) =>
        jsonEncode([for (final grant in list) grant.toJson()]);
    var recorded = true;
    try {
      // Unavailable is durable in the same write that removes the connection
      // and records its sign-in until deleting it succeeds. A failed cleanup
      // never deletes a book or makes its annotations inaccessible.
      await _locations.remove(
        id,
        preferences: {
          'device.library.folders': encode(grants),
          'device.library.releases': encode(releases),
        },
      );
    } on CoreException catch (error) {
      if (error.kind != CoreErrorKind.limitExceeded) rethrow;
      // A store at its preference limits has no room for the record, so the
      // sign-in is deleted while the connection still holds the only
      // reference to it. If deleting fails, nothing is removed and
      // disconnecting can be tried again.
      recorded = false;
      await _provider(grant.provider).release(grant);
      await _locations.remove(
        id,
        preferences: {'device.library.folders': encode(grants)},
      );
    }
    _grants = List.unmodifiable(grants);
    if (recorded) _releases = List.unmodifiable(releases);
    _generations.remove(id);
    _discovered = false;
    await _locations.clearCatalog(id);
    await _cache.discardLocation(id);
    if (recorded) await _release([grant]);
  });

  /// Tries again to delete every sign-in in [pendingReleases]; those that
  /// still fail stay there.
  Future<void> releasePending() => _serial(() async {
    await _load();
    await _release(_releases);
  });

  // Runs inside _serial. A failed deletion is kept for the next attempt
  // rather than reported: the removal it belongs to is already saved.
  Future<void> _release(List<LibraryConnection> attempt) async {
    final done = <LibraryConnection>{};
    for (final grant in attempt) {
      try {
        // Access chosen again since then belongs to its new connection.
        if (!_grants.any((entry) => _sameAccess(entry, grant))) {
          await _provider(grant.provider).release(grant);
        }
        done.add(grant);
      } catch (_) {
        // Kept in [pendingReleases] for the next attempt.
      }
    }
    if (done.isEmpty) return;
    final releases = _releases.where((grant) => !done.contains(grant)).toList();
    // The list only shrinks, so it always fits where it was saved.
    await _preferences.set(
      'device.library.releases',
      jsonEncode([for (final grant in releases) grant.toJson()]),
    );
    _releases = List.unmodifiable(releases);
  }

  // Retain the historical key and replace its value atomically. Adding a row
  // would lock out a valid legacy store at the preference row/total-byte limit.
  Future<void> _save(List<LibraryConnection> grants) => _preferences.set(
    'device.library.folders',
    jsonEncode([for (final grant in grants) grant.toJson()]),
  );

  LibraryConnection _grant(String id) => _grants.firstWhere(
    (entry) => entry.id == id,
    orElse: () => throw const LocationException(LocationFailure.revoked),
  );

  Future<LocationPage> browse(
    String id, {
    String? directory,
    String? cursor,
    CancellationToken? cancellation,
  }) => _serial(() async {
    await _load();
    cancellation.throwIfCancelled();
    final generation = _generations[id];
    if (generation == null) {
      throw const LocationException(LocationFailure.revoked);
    }
    try {
      final grant = _grant(id);
      final location = await _provider(grant.provider).open(grant);
      return await location.list(
        directory: directory,
        cursor: cursor,
        cancellation: cancellation,
      );
    } on LocationException catch (error) {
      await _locations.unavailable(id, generation, error.failure);
      rethrow;
    }
  });

  /// Browse an authorized but unadopted cloud connection for explicit source
  /// confirmation. No saved grant, location generation or catalog is created.
  Future<LocationPage> browsePending(
    LibraryConnection grant, {
    String? directory,
    String? cursor,
    CancellationToken? cancellation,
  }) => _serial(() async {
    cancellation.throwIfCancelled();
    final location = await _provider(grant.provider).open(grant);
    cancellation.throwIfCancelled();
    return location.list(
      directory: directory,
      cursor: cursor,
      cancellation: cancellation,
    );
  });

  /// Only the selected book is read. Unopened folder entries are metadata,
  /// not fake book identities made from paths or provider IDs.
  Future<Book> importEntry(
    String id,
    LocationEntry entry, {
    CancellationToken? cancellation,
  }) => _serial(() async {
    await _load();
    cancellation.throwIfCancelled();
    final grant = _grant(id);
    final location = await _provider(grant.provider).open(grant);
    final generation = _generations[id]!;
    Future<void> verifySource() async {
      final current = (await location.stat(
        entry.key,
        cancellation: cancellation,
      )).withKnownSize();
      if (current.isDirectory ||
          current.name != entry.name ||
          current.size != entry.size ||
          current.revision != entry.revision ||
          (current.folderName != null &&
              current.folderName != entry.folderName)) {
        throw EditionAdmissionConflict.sourceChanged;
      }
    }

    await verifySource();
    var grouped = true;
    final book = await _stage(
      location.read(entry.key, cancellation: cancellation),
      (path) async {
        // Check again after streaming, before import commits an identity.
        await verifySource();
        // Whether these bytes are New is settled before the library holds
        // them, so an admission that fails later and is retried as a
        // duplicate still counts them (RFD 29).
        await _locations.readForOpening(
          id,
          generation,
          entry,
          path,
          cancellation: cancellation,
        );
        final item = await _library.importFile(
          path,
          managed: false,
          cancellation: cancellation,
        );
        final book = item.book;
        if (book == null) {
          throw CoreException.malformed(
            item.error ?? 'The book could not be imported.',
          );
        }
        // An explicit local import already owns this content. Adding the
        // same book from a folder is a duplicate, not permission to replace
        // its working local source with a dependency on that folder grant.
        final local =
            book.path != canonicalBookPath(path) &&
            (await _locations.copies(book.contentHash)).isEmpty &&
            await File(book.path).exists();
        if (!local) {
          // Import's commit is the cancellation boundary. Finish its
          // association even if cancellation arrives after that commit.
          await _locations.locate(book.contentHash, (
            locationId: id,
            key: entry.key,
          ), generation: generation);
          await _cache.withFile(
            book,
            () => File(path).openRead(),
            (_) async {},
          );
        }
        // Resolve any provisional grouping only after ownership is safe.
        // A rejected group or budget must not strand a committed book at
        // the staging path that _stage removes when this callback returns.
        grouped = await _locations.admit(
          id,
          generation,
          entry,
          book.contentHash,
          inheritPreview: entry.revision != null,
        );
        // The admitted book may hold catalog facts its preview matched
        // against an older catalog: match it again (RFD 24, RFD 25).
        _library.onCatalogMatchNeeded?.call();
        return (await _library.get(book.id))!;
      },
      name: entry.name,
      cancellation: cancellation,
    );
    if (!grouped) throw EditionAdmissionConflict.addedSeparately;
    return book;
  });

  /// Reader/search get the bytes from a recorded device locator. A path left
  /// by staging is never an alternate route around a revoked grant.
  Future<T> withBookFile<T>(
    Book book,
    Future<T> Function(String path) read, {
    bool keep = false,
    CancellationToken? cancellation,
  }) => _serial(
    () => _withBookFile(book, read, keep: keep, cancellation: cancellation),
  );

  Future<T> _withBookFile<T>(
    Book book,
    Future<T> Function(String path) read, {
    bool keep = false,
    CancellationToken? cancellation,
  }) async {
    final copies = await _locations.copies(book.contentHash);
    if (copies.isEmpty) {
      if (book.locationFailure != null) {
        throw const LocationException(LocationFailure.revoked);
      }
      return read(book.path); // legacy, explicitly imported local files
    }
    LocationException? lastFailure;
    for (final copy in copies) {
      cancellation.throwIfCancelled();
      final id = copy.locator.locationId;
      var generation = _generations[id];
      try {
        return await _cache.withFile(
          book,
          () async* {
            // A verified cached copy does not depend on provider refresh or
            // readable connection preferences. Initialize only on a cache miss.
            await _load();
            final currentGeneration = generation = _generations[id];
            if (currentGeneration == null) {
              throw const LocationException(LocationFailure.revoked);
            }
            final grant = _grant(id);
            final location = await _provider(grant.provider).open(grant);
            yield* _locations.read(
              location,
              currentGeneration,
              book.contentHash,
              copy.locator.key,
              cancellation: cancellation,
            );
          },
          read,
          keep: keep,
          cancellation: cancellation,
        );
      } on LocationException catch (error) {
        final failedGeneration = generation;
        if (failedGeneration != null) {
          await _locations.failed(
            book.contentHash,
            copy.locator,
            generation: failedGeneration,
            failure: error.failure,
          );
        }
        lastFailure = error;
      }
    }
    throw lastFailure ?? const LocationException(LocationFailure.revoked);
  }

  Future<void> setKept(
    int bookId,
    bool keep, {
    CancellationToken? cancellation,
  }) async {
    final book = await _library.get(bookId);
    if (book == null || !book.located) {
      throw const CoreException.notFound('The book has no library location.');
    }
    if (keep) {
      await withBookFile(
        book,
        (_) async {},
        keep: true,
        cancellation: cancellation,
      );
    } else {
      await _serial(() async {
        await _load();
        cancellation.throwIfCancelled();
        await _cache.release(book);
        final copies = await _locations.copies(book.contentHash);
        if (copies.every(
          (copy) => !_generations.containsKey(copy.locator.locationId),
        )) {
          await _cache.discardUnkept(book.contentHash, book.format);
        }
      });
    }
  }

  Future<T> _stage<T>(
    Stream<List<int>> input,
    Future<T> Function(String path) consume, {
    required String name,
    CancellationToken? cancellation,
  }) async {
    final extension = name.split('.').last.toLowerCase();
    if (BookFormat.fromExtension(extension) == null) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'Choose an EPUB or PDF.',
      );
    }
    if (name.contains('/') ||
        name.contains('\\') ||
        name.contains('\u0000') ||
        utf8.encode(name).length > 255) {
      throw const CoreException.invalidRequest('Invalid book name.');
    }
    final staging = Directory(await _newPath());
    cancellation.throwIfCancelled();
    await staging.create();
    final path = '${staging.path}/$name';
    final file = File(path);
    try {
      final output = await file.open(mode: FileMode.writeOnly);
      try {
        var length = 0;
        await for (final bytes in input) {
          cancellation.throwIfCancelled();
          length += bytes.length;
          if (length > maxBookInputBytes) {
            throw const CoreException.limitExceeded(
              'The book exceeds the file limit.',
            );
          }
          await output.writeFrom(bytes);
        }
      } finally {
        await output.close();
      }
      cancellation.throwIfCancelled();
      return await consume(path);
    } finally {
      await staging.delete(recursive: true);
    }
  }
}
