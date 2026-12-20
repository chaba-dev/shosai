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

  /// The catalog whose descriptor is at [address].
  CatalogClient catalog(Uri address) {
    final id = catalogProfileId(address);
    return _clients[id] ??= CatalogClient(
      '$directory/$id',
      userAgent: userAgent,
      profile: address,
      clock: _clock,
    );
  }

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
    final results = await Future.wait([
      for (final address in addresses)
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
      for (final (index, address) in addresses.indexed)
        address: ?results[index],
    };
  }

  /// Stops [address]'s update, if one runs, and deletes its database and
  /// everything else it keeps. Other catalogs are not touched.
  Future<void> remove(Uri address) async {
    final id = catalogProfileId(address);
    await _clients.remove(id)?.close();
    final kept = Directory('$directory/$id');
    if (await kept.exists()) await kept.delete(recursive: true);
  }

  /// Stops every update before the application exits.
  Future<void> close() async {
    await Future.wait([for (final client in _clients.values) client.close()]);
    _clients.clear();
  }
}
