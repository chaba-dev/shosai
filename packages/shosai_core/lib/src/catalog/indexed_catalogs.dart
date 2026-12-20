/// The indexed catalogs on this device (RFD 30), each in a database of its
/// own, independent of the personal library store.
library;

import 'dart:async';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../cancellation.dart';
import 'catalog_client.dart';
import 'catalog_profile_import.dart' show catalogProfileId;

/// Each indexed catalog keeps its own directory under [directory], named by
/// its [catalogProfileId], with its own database, daily check and staging.
/// An update builds and swaps only that catalog's database, a snapshot that
/// fails leaves every other catalog as it was, and removing a catalog
/// deletes its directory. Every query runs on a worker isolate and opens a
/// database only while it reads it.
final class IndexedCatalogs {
  IndexedCatalogs(
    this.directory, {
    required this.userAgent,
    DateTime Function()? clock,
  }) : _clock = clock;

  final String directory;
  final String userAgent;
  final DateTime Function()? _clock;
  final _clients = <String, CatalogClient>{};
  Future<void>? _closing;
  bool get _closed => _closing != null;

  /// The catalog whose descriptor is at [address].
  CatalogClient catalog(Uri address) {
    if (_closed) throw StateError('The indexed catalogs are closed');
    return _clients[catalogProfileId(address)] ??= _client(address);
  }

  CatalogClient _client(Uri address) => CatalogClient(
    '$directory/${catalogProfileId(address)}',
    userAgent: userAgent,
    profile: address,
    clock: _clock,
  );

  /// Searches each catalog in [addresses] at once, each in its own worker,
  /// and returns each catalog's results by its address, in order. A catalog
  /// not installed yet has none; one whose search fails is left out, so the
  /// others still answer.
  Future<Map<Uri, List<CatalogBook>>> search(
    List<Uri> addresses, {
    String query = '',
    int limit = 30,
    bool adult = false,
    CancellationToken? cancellation,
  }) async {
    // The caller may change its list while the searches run.
    final searched = List.of(addresses);
    final results = await Future.wait([
      for (final address in searched)
        catalog(address)
            .search(
              query: query,
              limit: limit,
              adult: adult,
              cancellation: cancellation,
            )
            .then<List<CatalogBook>?>((books) => books)
            .catchError((Object error) {
              if (error is FileSystemException ||
                  error is FormatException ||
                  error is SqliteException) {
                return null;
              }
              throw error;
            }),
    ]);
    cancellation.throwIfCancelled();
    return {
      for (final (index, address) in searched.indexed) address: ?results[index],
    };
  }

  /// Stops [address]'s update, if one runs, and deletes its database and
  /// everything else it keeps. Other catalogs are not touched. Refuses, as
  /// [CatalogClient.delete] does, while another owner updates it.
  Future<void> remove(Uri address) async {
    if (_closed) throw StateError('The indexed catalogs are closed');
    final client =
        _clients.remove(catalogProfileId(address)) ?? _client(address);
    await client.delete();
  }

  /// Stops every update before the application exits. No catalog opens
  /// once this is called.
  /// Every call waits for the same shutdown.
  Future<void> close() => _closing ??= Future.wait([
    for (final client in _clients.values) client.close(),
  ]).then((_) => _clients.clear());
}
