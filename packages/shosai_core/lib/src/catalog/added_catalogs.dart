/// The catalogs the reader added (RFD 30), kept as RFD 11 synchronizes a
/// table: each with its identity, a stamp and a tombstone, and its place in
/// the reader's order with a stamp of its own.
library;

import 'dart:math' show max;

import '../annotations/records.dart' show newUuid;
import '../errors.dart';
import '../store/store.dart';

/// A hybrid logical clock stamp (RFD 11): wall time in milliseconds, a
/// counter and the lowercase UUID of the device that gave it, compared in
/// that order.
typedef HybridStamp = ({int wallMs, int counter, String device});

/// A catalog in the reader's list.
final class AddedCatalog {
  const AddedCatalog({
    required this.id,
    required this.name,
    required this.address,
    required this.created,
    required this.stamp,
    required this.sortKey,
    required this.sortStamp,
  });

  /// A Shōsai catalog's source ID, or the UUID of a catalog added by address.
  final String id;

  /// The name the reader gave a catalog added by address; null for a Shōsai
  /// catalog, whose name comes from its catalog data.
  final String? name;

  /// Where a catalog added by address is fetched, as the reader gave it;
  /// null for a Shōsai catalog.
  final String? address;

  /// The stamp of the add that created a catalog added by address. It never
  /// changes, so devices that hold the same records agree which of two with
  /// the same address came first. Null for a Shōsai catalog.
  final HybridStamp? created;

  /// The newest add, rename or removal.
  final HybridStamp stamp;

  /// The catalog's place in the reader's order, compared as text.
  final String sortKey;

  /// The newest write of [sortKey].
  final HybridStamp sortStamp;

  bool get byAddress => address != null;
}

/// The reader's list of catalogs. A removed catalog keeps its record, marked
/// removed, so an older change from another device cannot bring it back.
final class AddedCatalogs {
  /// [deviceId] is this device's lowercase UUID, which RFD 11 keeps in the
  /// credential store; every stamp this device gives names it.
  AddedCatalogs(
    this._store, {
    required this.deviceId,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (!_deviceId.hasMatch(deviceId)) {
      throw ArgumentError.value(deviceId, 'deviceId', 'not a lowercase UUID');
    }
  }

  final Store _store;
  final String deviceId;
  final DateTime Function() _clock;

  /// The catalogs in the list, in the reader's order: by sort key, and
  /// equal keys by ID.
  Future<List<AddedCatalog>> list() => _store.read(
    (db) => [
      for (final row in db.select(
        'SELECT * FROM added_catalogs WHERE removed = 0 ORDER BY sort_key, id',
      ))
        _catalog(row),
    ],
  );

  /// Add the Shōsai catalog [sourceId] at the end of the list. Adding it
  /// again after it was removed gives it a new stamp and a new place; adding
  /// one already listed changes nothing.
  Future<void> addShosai(String sourceId) async {
    if (!RegExp(r'^[a-z0-9-]{1,64}$').hasMatch(sourceId) ||
        _addressId.hasMatch(sourceId)) {
      throw ArgumentError.value(sourceId, 'sourceId', 'not a source ID');
    }
    return _store.transaction((db) {
      final listed = db.select(
        'SELECT removed FROM added_catalogs WHERE id = ?',
        [sourceId],
      );
      if (listed.isNotEmpty && listed.single['removed'] == 0) return;
      final key = _endKey(db);
      final stamp = _nextStamp(db);
      db.execute(
        '''INSERT INTO added_catalogs (id, kind, stamp_ms, stamp_counter,
             stamp_device, removed, sort_key, sort_ms, sort_counter,
             sort_device)
           VALUES (?1, 'shosai', ?2, ?3, ?4, 0, ?5, ?2, ?3, ?4)
           ON CONFLICT (id) DO UPDATE SET stamp_ms = ?2, stamp_counter = ?3,
             stamp_device = ?4, removed = 0, sort_key = ?5, sort_ms = ?2,
             sort_counter = ?3, sort_device = ?4''',
        [sourceId, stamp.wallMs, stamp.counter, deviceId, key],
      );
    });
  }

  /// Add the catalog at [address] under [name] at the end of the list, and
  /// return its ID. An address already listed, once both are normalized as
  /// RFD 30 says, returns that catalog unchanged. Otherwise the add is a new
  /// catalog with a creation stamp that never changes, and [address] is kept
  /// as given. The caller keeps an address with a key in it off this list.
  Future<String> addByAddress(String name, String address) async {
    final trimmed = _name(name);
    final normalized = normalizedCatalogAddress(address);
    if (normalized == null || address.length > 4096) {
      throw const CoreException.invalidRequest('Not a catalog address');
    }
    return _store.transaction((db) {
      for (final row in db.select('''SELECT id, address FROM added_catalogs
           WHERE kind = 'address' AND removed = 0 ORDER BY sort_key, id''')) {
        if (normalizedCatalogAddress(row['address'] as String) == normalized) {
          return row['id'] as String;
        }
      }
      final id = newUuid();
      final key = _endKey(db);
      final stamp = _nextStamp(db);
      db.execute(
        '''INSERT INTO added_catalogs (id, kind, name, address, created_ms,
             created_counter, created_device, stamp_ms, stamp_counter,
             stamp_device, removed, sort_key, sort_ms, sort_counter,
             sort_device)
           VALUES (?1, 'address', ?2, ?3, ?4, ?5, ?6, ?4, ?5, ?6, 0, ?7, ?4,
             ?5, ?6)''',
        [id, trimmed, address, stamp.wallMs, stamp.counter, deviceId, key],
      );
      return id;
    });
  }

  /// Rename the catalog [id], which was added by address.
  Future<void> rename(String id, String name) async {
    final trimmed = _name(name);
    return _store.transaction((db) {
      _check(db, id, byAddress: true);
      final stamp = _nextStamp(db);
      db.execute(
        '''UPDATE added_catalogs SET name = ?, stamp_ms = ?, stamp_counter = ?,
             stamp_device = ? WHERE id = ?''',
        [trimmed, stamp.wallMs, stamp.counter, deviceId, id],
      );
    });
  }

  /// Remove the catalog [id] from the list. Its record stays, removed.
  Future<void> remove(String id) => _store.transaction((db) {
    _check(db, id);
    final stamp = _nextStamp(db);
    db.execute(
      '''UPDATE added_catalogs SET removed = 1, stamp_ms = ?, stamp_counter = ?,
           stamp_device = ? WHERE id = ?''',
      [stamp.wallMs, stamp.counter, deviceId, id],
    );
  });

  void _check(Database db, String id, {bool byAddress = false}) {
    final rows = db.select(
      'SELECT kind FROM added_catalogs WHERE id = ? AND removed = 0',
      [id],
    );
    if (rows.isEmpty) throw CoreException.notFound('No such catalog');
    if (byAddress && rows.single['kind'] != 'address') {
      throw CoreException.invalidRequest('Only a catalog added by address');
    }
  }

  /// The next stamp of this device's hybrid clock: later than every stamp it
  /// gave before, even when the wall clock went back.
  HybridStamp _nextStamp(Database db) {
    final now = max(0, _clock().millisecondsSinceEpoch);
    final last = db.select('SELECT wall_ms, counter FROM hybrid_clock');
    final HybridStamp next =
        last.isEmpty || now > (last.single['wall_ms'] as int)
        ? (wallMs: now, counter: 0, device: deviceId)
        : (
            wallMs: last.single['wall_ms'] as int,
            counter: (last.single['counter'] as int) + 1,
            device: deviceId,
          );
    db.execute(
      '''INSERT INTO hybrid_clock (id, wall_ms, counter) VALUES (1, ?1, ?2)
         ON CONFLICT (id) DO UPDATE SET wall_ms = ?1, counter = ?2''',
      [next.wallMs, next.counter],
    );
    return next;
  }

  /// A key after every listed catalog's. When that key would pass 32
  /// characters, RFD 30 respaces the whole list once instead: every listed
  /// catalog gets an evenly spaced key with a new stamp, and the new one the
  /// key after them.
  String _endKey(Database db) {
    final listed = [
      for (final row in db.select(
        'SELECT id, sort_key FROM added_catalogs WHERE removed = 0 '
        'ORDER BY sort_key, id',
      ))
        (id: row['id'] as String, key: row['sort_key'] as String),
    ];
    final key = sortKeyBetween(listed.lastOrNull?.key, null);
    if (key.length <= 32) return key;
    final keys = evenlySpacedSortKeys(listed.length + 1);
    for (final (i, catalog) in listed.indexed) {
      final stamp = _nextStamp(db);
      db.execute(
        '''UPDATE added_catalogs SET sort_key = ?, sort_ms = ?, sort_counter = ?,
             sort_device = ? WHERE id = ?''',
        [keys[i], stamp.wallMs, stamp.counter, deviceId, catalog.id],
      );
    }
    return keys.last;
  }
}

final _deviceId = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
final _addressId = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
final _httpAddress = RegExp(
  r'^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$',
);

/// [address] as RFD 30 compares two catalog addresses: the scheme and the
/// host in lower case, the scheme's default port dropped and an empty path
/// as `/`, as RFC 3986 section 6.2.3 allows for HTTP. Nothing else changes.
/// Null unless [address] is an HTTP or HTTPS address with a host.
String? normalizedCatalogAddress(String address) {
  final match = _httpAddress.firstMatch(address);
  if (match == null || Uri.tryParse(address) == null) return null;
  final scheme = match[1]!.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  final authority = match[2]!;
  final at = authority.lastIndexOf('@');
  final userInfo = at < 0 ? '' : authority.substring(0, at + 1);
  var host = authority.substring(at + 1);
  var port = '';
  final colon = host.lastIndexOf(':');
  if (colon >= 0 && !host.substring(colon).contains(']')) {
    port = host.substring(colon + 1);
    host = host.substring(0, colon);
  }
  if (host.isEmpty || !RegExp(r'^[0-9]*$').hasMatch(port)) return null;
  // An empty port, or one that is the scheme's default by value, is no
  // port; any other port is kept as written.
  final number = port.isEmpty ? null : int.tryParse(port);
  if (port.isNotEmpty && (number == null || number > 65535)) return null;
  if (number == null || number == (scheme == 'http' ? 80 : 443)) port = '';
  final path = match[3]!.isEmpty ? '/' : match[3]!;
  return '$scheme://$userInfo${host.toLowerCase()}'
      '${port.isEmpty ? '' : ':$port'}$path${match[4] ?? ''}${match[5] ?? ''}';
}

/// [count] sort keys spaced evenly across the keys of the shortest length
/// that holds them all, in order.
List<String> evenlySpacedSortKeys(int count) {
  var length = 1;
  var span = _digits.length;
  while (span <= count) {
    length++;
    span *= _digits.length;
  }
  return [
    for (var i = 1; i <= count; i++)
      _base62(i * span ~/ (count + 1), length).replaceFirst(RegExp(r'0+$'), ''),
  ];
}

String _base62(int value, int length) {
  final digits = List.filled(length, _digits[0]);
  for (var i = length - 1; i >= 0; i--) {
    digits[i] = _digits[value % _digits.length];
    value ~/= _digits.length;
  }
  return digits.join();
}

String _name(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty || trimmed.length > 256) {
    throw CoreException.invalidRequest('A catalog name is 1 to 256 characters');
  }
  return trimmed;
}

AddedCatalog _catalog(Row row) {
  return AddedCatalog(
    id: row['id'] as String,
    name: row['name'] as String?,
    address: row['address'] as String?,
    created: row['created_ms'] == null
        ? null
        : (
            wallMs: row['created_ms'] as int,
            counter: row['created_counter'] as int,
            device: row['created_device'] as String,
          ),
    stamp: (
      wallMs: row['stamp_ms'] as int,
      counter: row['stamp_counter'] as int,
      device: row['stamp_device'] as String,
    ),
    sortKey: row['sort_key'] as String,
    sortStamp: (
      wallMs: row['sort_ms'] as int,
      counter: row['sort_counter'] as int,
      device: row['sort_device'] as String,
    ),
  );
}

const _digits =
    '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

/// The shortest sort key strictly between [low] and [high], compared
/// character by character; a null bound is open. Keys use the 62 ASCII
/// letters and digits, and none ends in `0`, so a key always fits after
/// one. Throws [ArgumentError] when nothing fits, as between equal keys:
/// RFD 30 then rewrites a neighbour's key as well.
String sortKeyBetween(String? low, String? high) {
  for (final key in [?low, ?high]) {
    if (key.isEmpty || key.split('').any((c) => !_digits.contains(c))) {
      throw ArgumentError.value(key, 'key', 'not a sort key');
    }
  }
  if (low != null && high != null && low.compareTo(high) >= 0) {
    throw ArgumentError('No key sorts between $low and $high');
  }
  final key = StringBuffer();
  // Whether the key built so far is already below high, so any later
  // character keeps it there.
  var belowHigh = high == null;
  for (var i = 0; ; i++) {
    final a = low != null && i < low.length ? _digits.indexOf(low[i]) : -1;
    final b = belowHigh
        ? _digits.length
        : i < high!.length
        ? _digits.indexOf(high[i])
        // high is a prefix of the key so far, so nothing longer is below it.
        : throw ArgumentError('No key sorts between $low and $high');
    // A last character above a and not 0, below b, or equal to it when
    // high goes on after it: the key is then a prefix of high.
    final end = !belowHigh && i + 1 < high!.length ? b + 1 : b;
    final last = (a + end + 1) ~/ 2;
    if (last > a && last < end && last > 0) {
      return (key..write(_digits[last])).toString();
    }
    if (a >= 0) {
      key.write(_digits[a]);
      if (a < b) belowHigh = true;
    } else {
      // low has ended: write 0, the least character, and keep looking.
      key.write(_digits[0]);
      if (b > 0) belowHigh = true;
    }
  }
}
