/// Device-owned capabilities for the places where books live.
library;

import '../cancellation.dart';

/// Expected failures from a location, independent of its transport.
enum LocationFailure { offline, revoked, missing }

final class LocationException implements Exception {
  const LocationException(this.failure);

  final LocationFailure failure;

  @override
  String toString() => 'LocationException(${failure.name})';
}

/// A device-local locator, not a book identity or a portable file path.
/// [key] is opaque to the core and meaningful only to [locationId]'s adapter.
typedef BookLocator = ({String locationId, String key});

/// Metadata returned without downloading a book's contents.
final class LocationEntry {
  const LocationEntry({
    required this.key,
    required this.name,
    required this.isDirectory,
    this.size,
    this.revision,
    this.folderName,
    this.sha256,
    this.dropboxContentHash,
    this.addedAt,
    this.readable = true,
  });

  final String key;
  final String name;
  final bool isDirectory;
  final int? size;

  /// Provider version/ETag, for detecting replacement, never content identity.
  final String? revision;

  /// Display name of the containing folder, supplied by discovery, not parsed
  /// from an opaque provider key. Supporting evidence, never book identity.
  final String? folderName;

  /// Provider-verified content digests, never a revision or an ETag.
  final String? sha256;
  final String? dropboxContentHash;

  /// The time the provider gives for this version's arrival: Dropbox's
  /// server_modified, Google Drive's createdTime. Null for a desktop folder,
  /// whose files take the time this device first listed them.
  final DateTime? addedAt;

  /// Unsupported provider objects still occupy names when saving new books.
  final bool readable;

  /// This entry with a negative [size], which no file has, as unknown.
  LocationEntry withKnownSize() => size == null || size! >= 0
      ? this
      : LocationEntry(
          key: key,
          name: name,
          isDirectory: isDirectory,
          revision: revision,
          folderName: folderName,
          sha256: sha256,
          dropboxContentHash: dropboxContentHash,
          addedAt: addedAt,
          readable: readable,
        );
}

/// One bounded, nonrecursive directory listing.
final class LocationPage {
  LocationPage(
    Iterable<LocationEntry> entries, {
    this.nextCursor,
    this.omittedEntries = 0,
  }) : entries = List.unmodifiable(entries);

  final List<LocationEntry> entries;
  final String? nextCursor;

  /// Provider rows filtered out of [entries], which still consume the source's
  /// discovery traversal budget without becoming picker or book candidates.
  final int omittedEntries;
}

/// Metadata in a recursive scan. Depth is the containing directory's depth
/// relative to the selected root: immediate children have depth zero.
typedef LocationTreeEntry = ({LocationEntry entry, int depth});

/// Optional server-side recursive metadata discovery. Directory pickers still
/// use [LibraryLocation.list], whose nonrecursive contract is unchanged.
/// Implementations own pagination, reject repeated cursors, and check
/// cancellation between pages. No file contents are read. Pages may be empty.
abstract interface class RecursiveLibraryLocation {
  Stream<List<LocationTreeEntry>> listRecursive({
    String? directory,
    CancellationToken? cancellation,
  });
}

/// A folder grant or direct provider connection owned by this device.
///
/// Implementations keep credentials outside records, in platform credential
/// storage. They throw [LocationException] for offline/revoked/missing, and
/// CoreException for cancellation, invalid input and resource limits. Listing
/// and stat never download files. Reads stream with backpressure; [end] is an
/// exclusive byte offset. A null end reads through EOF. A range past EOF ends
/// at EOF; an offset at or beyond EOF yields an empty stream. Negative offsets
/// and end < start are invalid. A provider without ranged reads must report
/// unsupported rather than silently download the whole file.
///
/// Write creates/replaces one file, and returns its provider-assigned key.
/// Adapters must not publish partial writes as successful results. Pickers,
/// grant lifetimes, OAuth and transport belong to adapters, not widgets.
abstract interface class LibraryLocation {
  String get id;

  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  });

  Future<LocationEntry> stat(String key, {CancellationToken? cancellation});

  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  });

  Future<LocationEntry> write(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  });
}

/// Saving new books requires create-only publication, not [LibraryLocation.write]
/// (which existing adapters also use for replacement). A name collision reports
/// [CoreErrorKind.conflict], or the provider returns its safely numbered name.
/// Once publication commits, finish and report it even if cancellation arrives.
abstract interface class LibrarySaveLocation implements LibraryLocation {
  Future<LocationEntry> createFile(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  });

  Future<LocationEntry> createDirectory(
    String name, {
    String? directory,
    CancellationToken? cancellation,
  });
}

/// Providers whose discovery omits unsupported objects expose a complete save
/// inventory separately. Unreadable entries reserve names but cannot be adopted.
abstract interface class LibrarySaveInventory {
  Future<LocationPage> listForSave({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  });
}
