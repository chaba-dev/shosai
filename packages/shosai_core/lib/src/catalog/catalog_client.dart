/// Replaceable free-book metadata, independent of the personal library store.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show SqliteException, sqlite3;

import '../../catalog.dart';
import '../cancellation.dart';
import '../worker.dart';
import '../library/editions.dart' show CatalogWork;
import 'catalog_database.dart';

export 'catalog_database.dart'
    show
        CatalogBook,
        CatalogCategory,
        CatalogEdition,
        CatalogEditionRules,
        CatalogBookDetails,
        CatalogBookAuthor,
        CatalogGenre,
        CatalogFacet,
        CatalogFacets,
        CatalogTaxonomyValue,
        CatalogAuthor,
        CatalogKanaRow,
        catalogKanaRow,
        catalogMoreByAuthorLimit,
        catalogAdultAudience,
        CatalogFilters,
        CatalogIdentity;

enum CatalogRefresh { notDue, unchanged, installed }

/// One application-owned catalog. Nothing is fetched at construction or during
/// local queries. Search asks [refresh] when used; attempts (including failures)
/// are persisted before network access, so relaunches cannot bypass the daily
/// limit. The caller may continue querying the installed snapshot during an
/// update, and presents failures without discarding offline results.
final class CatalogClient {
  CatalogClient(
    this.directory, {
    required this.userAgent,
    Uri? snapshot,
    DateTime Function()? clock,
    this.onInstalled,
    this.profile,
  }) : snapshot =
           snapshot ?? Uri.parse('https://resources.shosai.dev/current/'),
       _clock = clock ?? DateTime.now;

  /// Called after [refresh] installs a new snapshot, so what derives from
  /// the catalog can follow it.
  final void Function()? onInstalled;

  final String directory;
  final String userAgent;
  final Uri snapshot;

  /// The address of an indexed catalog in the Shōsai catalog profile (RFD
  /// 30). When given, [refresh] installs that catalog in place of the
  /// merged [snapshot].
  final Uri? profile;
  final DateTime Function() _clock;
  Future<CatalogRefresh>? _refreshing;
  CancellationToken? _refreshCancellation;
  bool _closed = false;

  // POSIX locks are per-process. A second owner here must not acquire and
  // close a descriptor that releases the first owner's lock.
  static final Set<String> _updating = {};

  String get _database => '$directory/catalog.sqlite3';

  /// Coalesces concurrent requests. Cancellation belongs to the application
  /// owner, not an individual query; leaving Search need not abort an update.
  /// The update keeps a token of its own, so [close] stops this update
  /// without cancelling [cancellation] for anything else the caller shares
  /// it with.
  Future<CatalogRefresh> refresh({CancellationToken? cancellation}) {
    _checkOpen();
    if (_refreshing case final running?) return running;
    final own = _refreshCancellation = CancellationToken();
    if (cancellation?.isCancelled ?? false) own.cancel();
    final forwarded = cancellation?.cancellationEvents.listen(
      (_) => own.cancel(),
    );
    return _refreshing = _refresh(own).whenComplete(() {
      unawaited(forwarded?.cancel());
      _refreshing = null;
      _refreshCancellation = null;
    });
  }

  /// Stops this indexed catalog's update, then deletes [directory] and
  /// everything in it. Holds the same lease as [refresh], so it refuses
  /// with a [StateError] while another owner, in this isolate, another
  /// isolate or another process, updates the catalog. The client is closed
  /// after.
  Future<void> delete() async {
    if (profile == null) throw StateError('Only an indexed catalog is deleted');
    await close();
    final folder = Directory(directory);
    if (!await folder.exists()) return;
    await _leased(() => folder.delete(recursive: true));
  }

  /// Cancels and drains an update before the application owner exits. Local
  /// queries already started finish on their own read-only connections.
  Future<void> close() async {
    _closed = true;
    _refreshCancellation?.cancel();
    try {
      await _refreshing;
    } on Object {
      // The caller of refresh still receives its error.
    }
  }

  void _checkOpen() {
    if (_closed) throw StateError('The catalog is closed');
  }

  Future<CatalogRefresh> _refresh(CancellationToken? cancellation) async {
    cancellation.throwIfCancelled();
    await Directory(directory).create(recursive: true);
    return _leased(() => _install(cancellation));
  }

  /// Runs [work] holding the catalog's lease.
  Future<T> _leased<T>(Future<T> Function() work) async {
    final root = await Directory(directory).resolveSymbolicLinks();
    if (!_updating.add(root)) {
      throw StateError('The catalog is already updating');
    }
    try {
      if (profile == null) {
        final lock = await File(
          '$root/refresh.lock',
        ).open(mode: FileMode.append);
        try {
          // Another application instance may use this support directory.
          // Refuse a competing refresh rather than deleting its staging
          // files or blocking application shutdown waiting for its network
          // request.
          await lock.lock(FileLock.exclusive);
          return await work();
        } finally {
          await lock.close();
        }
      }
      // An indexed catalog can be deleted, so its lease sits beside
      // [directory] and stays valid while the directory goes. A write
      // transaction refuses at once while another connection holds one, and
      // SQLite coordinates its connections across isolates as well as
      // processes, which POSIX locks and [_updating] do not.
      final lease = sqlite3.open('$root.lease');
      try {
        try {
          lease.execute('BEGIN IMMEDIATE');
        } on SqliteException catch (error) {
          // SQLITE_BUSY or SQLITE_LOCKED: another owner holds the lease.
          // Anything else is a storage fault the caller should see.
          if (error.resultCode != 5 && error.resultCode != 6) rethrow;
          throw StateError('The catalog is already updating');
        }
        return await work();
      } finally {
        lease.close();
      }
    } finally {
      _updating.remove(root);
    }
  }

  Future<CatalogRefresh> _install(CancellationToken? cancellation) async {
    cancellation.throwIfCancelled();
    // The exclusive lease proves these belong to interrupted prior runs.
    await for (final entry in Directory(directory).list(followLinks: false)) {
      if (entry is Directory &&
          p.basename(entry.path).startsWith('.staging-')) {
        await entry.delete(recursive: true);
      }
    }
    // Each catalog database version throttles separately, so a catalog an
    // earlier app version installed, which this one cannot read, is replaced
    // at once rather than leaving Search unusable until the next daily attempt.
    final attempt = File('$directory/checked-at-v$catalogDatabaseVersion');
    final now = _clock().toUtc();
    if (await attempt.exists()) {
      final previous = DateTime.parse(await attempt.readAsString());
      if (now.difference(previous) < const Duration(days: 1)) {
        return CatalogRefresh.notDue;
      }
    }
    final pending = File('${attempt.path}.new');
    await pending.writeAsString(now.toIso8601String(), flush: true);
    await pending.rename(attempt.path);
    final stage = await Directory(directory).createTemp('.staging-');
    final database = _database;
    final root = snapshot.toString();
    final agent = userAgent;
    final staging = stage.path;
    final profile = this.profile;
    try {
      final changed = await runCancellable(
        () => profile == null
            ? _download(root, agent, database, staging)
            : _downloadProfile(profile, agent, database, staging),
        cancellation: cancellation,
      );
      cancellation.throwIfCancelled();
      if (!changed) return CatalogRefresh.unchanged;
      // The worker has closed SQLite after integrity/index validation. Rename
      // on the same filesystem is the sole publication point. Readers already
      // holding the old inode finish against it; later readers see the new one.
      await File('$staging/catalog.sqlite3').rename(database);
      onInstalled?.call();
      return CatalogRefresh.installed;
    } finally {
      await stage.delete(recursive: true);
    }
  }

  Future<bool> get isInstalled async => File(_database).exists();

  /// Title/author substring search. Empty queries browse locally; filters and
  /// paging never contact a source. Query syntax is literal, not FTS syntax.
  /// [genres] are taxonomy value IDs: a book matches any chosen value of a
  /// kind and every kind chosen (RFD 25). Each query leaves adult books out
  /// unless [adult] is true, as the reader's setting asks.
  Future<List<CatalogBook>> search({
    String query = '',
    String? category,
    String? language,
    String? source,
    String? author,
    List<String> genres = const [],
    Map<String, String> genreKinds = const {},
    int limit = 30,
    int offset = 0,
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    if (limit < 1 || limit > 100 || offset < 0) {
      throw ArgumentError('Invalid catalog page');
    }
    final database = _database;
    return runCancellable(
      () => searchCatalog(
        database,
        query,
        category,
        language,
        source,
        author,
        genres,
        limit,
        offset,
        adult: adult,
        genreKinds: genreKinds,
      ),
      cancellation: cancellation,
    );
  }

  /// The taxonomy values the installed catalog knows, in taxonomy order.
  Future<List<CatalogTaxonomyValue>> taxonomy({
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogTaxonomy(database),
      cancellation: cancellation,
    );
  }

  /// The number of books [search] finds with the same criteria, and the
  /// taxonomy values that would narrow them, each with its count.
  Future<CatalogFacets> facets({
    String query = '',
    String? category,
    String? language,
    String? source,
    String? author,
    List<String> genres = const [],
    Map<String, String> genreKinds = const {},
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogFacets(
        database,
        query,
        category,
        language,
        source,
        author,
        genres,
        adult: adult,
        genreKinds: genreKinds,
      ),
      cancellation: cancellation,
    );
  }

  Future<List<CatalogCategory>> categories({
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogCategories(database, adult: adult),
      cancellation: cancellation,
    );
  }

  Future<Map<String, List<CatalogBook>>> categoryPreviews({
    required List<String> categoryIds,
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    if (categoryIds.isEmpty) return Future.value(const {});
    final database = _database;
    return runCancellable(
      () => catalogCategoryPreviews(database, categoryIds, adult: adult),
      cancellation: cancellation,
    );
  }

  Future<List<CatalogAuthor>> authors({
    String query = '',
    int limit = 30,
    int offset = 0,
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    if (limit < 1 || limit > 100 || offset < 0) {
      throw ArgumentError('Invalid catalog page');
    }
    final database = _database;
    return runCancellable(
      () => catalogAuthors(database, query, limit, offset, adult: adult),
      cancellation: cancellation,
    );
  }

  /// The authors whose kana reading files under [row]: see
  /// [catalogKanaAuthors].
  Future<List<CatalogAuthor>> kanaAuthors(
    CatalogKanaRow row, {
    String? orthography,
    int limit = 30,
    int offset = 0,
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    if (limit < 1 || limit > 100 || offset < 0) {
      throw ArgumentError('Invalid catalog page');
    }
    final database = _database;
    return runCancellable(
      () => catalogKanaAuthors(
        database,
        row,
        orthography: orthography,
        limit: limit,
        offset: offset,
        adult: adult,
      ),
      cancellation: cancellation,
    );
  }

  /// The orthographies the kana author index offers: see
  /// [catalogKanaOrthographies].
  Future<List<String>> kanaOrthographies({CancellationToken? cancellation}) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogKanaOrthographies(database),
      cancellation: cancellation,
    );
  }

  Future<CatalogFilters> filters({CancellationToken? cancellation}) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogFilters(database),
      cancellation: cancellation,
    );
  }

  /// The catalog work each of [books] is, in order, or null when the
  /// installed catalog lists none (RFD 25): see [catalogWorks].
  Future<List<String?>> works(
    List<CatalogIdentity> books, {
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogWorks(database, books),
      cancellation: cancellation,
    );
  }

  /// The catalog work each of [books] is, with its genres and series, or
  /// null when no catalog is installed: see [catalogWorkFacts].
  Future<List<CatalogWork?>?> workFacts(
    List<CatalogIdentity> books, {
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogWorkFacts(database, books),
      cancellation: cancellation,
    );
  }

  Future<CatalogBookDetails?> book(
    String id, {
    bool adult = false,
    CancellationToken? cancellation,
  }) {
    _checkOpen();
    final database = _database;
    return runCancellable(
      () => catalogBook(database, id, adult: adult),
      cancellation: cancellation,
    );
  }
}

const _fileLimit = 24 * 1024 * 1024;
const _snapshotLimit = 512 * 1024 * 1024;

Future<bool> _download(
  String root,
  String agent,
  String database,
  String stage,
) async {
  final client = HttpClient()
    ..userAgent = agent
    ..connectionTimeout = const Duration(seconds: 30)
    ..idleTimeout = const Duration(seconds: 30);
  final origin = Uri.parse(root);
  try {
    final manifestFile = File('$stage/manifest.json');
    await _fetch(
      client,
      origin.resolve('manifest.json'),
      manifestFile,
      1024 * 1024,
    );
    final text = await manifestFile.readAsString();
    final manifest = CatalogManifest.parse(text);
    var total = 0;
    for (final file in manifest.files.values) {
      total += file.sizeBytes;
      if (file.sizeBytes > _fileLimit || total > _snapshotLimit) {
        throw const FormatException('Catalog exceeds download limits');
      }
    }
    if (catalogMatches(database, manifest)) return false;
    for (final entry in manifest.files.entries) {
      final file = File('$stage/${entry.key}');
      await file.parent.create(recursive: true);
      await _fetch(
        client,
        origin.resolve(entry.key),
        file,
        entry.value.sizeBytes,
      );
    }
    // Every listed file is checked before importing. Thumbnails are not
    // listed here; covers load them when shown.
    importCatalog(stage, text, origin);
    return true;
  } finally {
    client.close(force: true);
  }
}

/// Fetches the profile catalog at [address] into [stage] and builds its
/// database there, or returns false when the installed one is current. The
/// descriptor and the manifest are each bounded like a file, and the
/// manifest's sizes are checked against both limits before any file is
/// fetched. Each address resolves against the one its document came from
/// after redirects.
Future<bool> _downloadProfile(
  Uri address,
  String agent,
  String database,
  String stage,
) async {
  final client = HttpClient()
    ..userAgent = agent
    ..connectionTimeout = const Duration(seconds: 30)
    ..idleTimeout = const Duration(seconds: 30);
  try {
    final descriptorFile = File('$stage/descriptor.json');
    final descriptorUrl = await _fetch(
      client,
      address,
      descriptorFile,
      maxCatalogDocumentBytes,
    );
    final descriptor = readCatalogDocument(
      await descriptorFile.readAsBytes(),
      descriptorUrl,
    );
    if (descriptor is! CatalogDescriptor ||
        !const {'https', 'http'}.contains(descriptor.manifest.scheme)) {
      throw const FormatException('Not a Shōsai catalog profile descriptor');
    }
    final manifestFile = File('$stage/files/manifest.json');
    await manifestFile.parent.create(recursive: true);
    final manifestUrl = await _fetch(
      client,
      descriptor.manifest,
      manifestFile,
      maxCatalogDocumentBytes,
    );
    final text = await manifestFile.readAsString();
    final manifest = CatalogProfileManifest.parse(text);
    if (catalogProfileMatches(
      database,
      manifest,
      manifest: manifestUrl,
      address: address,
      title: descriptor.title,
    )) {
      return false;
    }
    final fileUrls = <String, Uri>{};
    for (final entry in manifest.files) {
      final file = File('$stage/files/${entry.href}');
      await file.parent.create(recursive: true);
      fileUrls[entry.href] = await _fetch(
        client,
        manifestUrl.resolve(entry.href),
        file,
        entry.sizeBytes,
      );
    }
    importCatalogProfile(
      stage,
      text,
      manifestUrl,
      title: descriptor.title,
      address: address,
      fileUrls: fileUrls,
    );
    return true;
  } finally {
    client.close(force: true);
  }
}

/// Fetches [uri] into [file], at most [limit] bytes, and returns the address
/// the bytes came from after any redirect.
Future<Uri> _fetch(HttpClient client, Uri uri, File file, int limit) async {
  final request = await client.getUrl(uri).timeout(const Duration(seconds: 30));
  try {
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != HttpStatus.ok ||
        response.contentLength > limit) {
      throw const FormatException('Catalog download failed');
    }
    var size = 0;
    final handle = await file.open(mode: FileMode.write);
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        size += chunk.length;
        if (size > limit) throw const FormatException('Catalog file too large');
        await handle.writeFrom(chunk);
      }
      await handle.flush();
    } finally {
      await handle.close();
    }
    return response.redirects.fold<Uri>(
      uri,
      (from, redirect) => from.resolveUri(redirect.location),
    );
  } finally {
    request.abort();
  }
}
