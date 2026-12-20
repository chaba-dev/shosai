import 'dart:convert';
import 'dart:io';

import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';

import 'export_catalog_profile.dart';

/// Exports a catalog database to the Shōsai catalog profile, imports the
/// export into a new database and compares every table row by row:
///
///     dart run tool/catalog_profile_round_trip.dart <catalog.sqlite3> <work-directory>
///
/// Author keys come back as their encoded profile identifiers, and edition
/// keys as their whole identifiers, `source:` and the encoded key, which the
/// profile accepts (RFD 30). The comparison maps both back to the keys
/// they were exported from and counts how many differ before that. Prints
/// the export's sizes and exits 1 when any row differs.
void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln(
      'Usage: dart run tool/catalog_profile_round_trip.dart '
      '<catalog.sqlite3> <new-work-directory>',
    );
    exitCode = 64;
    return;
  }
  final watch = Stopwatch()..start();
  final result = catalogProfileRoundTrip(args[0], args[1]);
  stdout.writeln(
    const JsonEncoder.withIndent(
      '  ',
    ).convert({...result.sizes, 'seconds': watch.elapsed.inSeconds}),
  );
  for (final difference in result.differences) {
    stderr.writeln(difference);
  }
  if (result.differences.isNotEmpty) exitCode = 1;
}

typedef CatalogRoundTrip = ({
  Map<String, Object> sizes,
  List<String> differences,
});

const _address = 'https://resources.shosai.dev/round-trip/';

CatalogRoundTrip catalogProfileRoundTrip(String database, String work) {
  final export = '$work/export';
  final exportWatch = Stopwatch()..start();
  exportCatalogProfile(database, export, Uri.parse(_address));
  exportWatch.stop();
  final descriptor = readCatalogDocument(
    File('$export/descriptor.json').readAsBytesSync(),
    Uri.parse(_address),
  );
  if (descriptor is! CatalogDescriptor) {
    throw const FormatException('The export has no descriptor');
  }
  final revision =
      '$export/${descriptor.manifest.path.replaceFirst('/round-trip/', '')}';
  final revisionDirectory = File(revision).parent.absolute.path;
  final stage = Directory('$work/stage')..createSync(recursive: true);
  Link('${stage.path}/files').createSync(revisionDirectory);
  final manifestText = File(revision).readAsStringSync();
  final importWatch = Stopwatch()..start();
  importCatalogProfile(
    stage.path,
    manifestText,
    descriptor.manifest,
    title: 'Shōsai catalog',
    address: Uri.parse(_address),
  );
  importWatch.stop();

  final manifest = CatalogProfileManifest.parse(manifestText);
  final files = manifest.files.map((file) => file.sizeBytes).toList();
  final gzipBytes = manifest.files.fold<int>(
    0,
    (total, file) =>
        total +
        gzip
            .encode(File('$revisionDirectory/${file.href}').readAsBytesSync())
            .length,
  );
  final mirrors = RegExp(RegExp.escape(CatalogProfileField.alternate))
      .allMatches(
        [
          for (final file in manifest.files)
            File('$revisionDirectory/${file.href}').readAsStringSync(),
        ].join(),
      )
      .length;
  final compared = _compare(database, '${stage.path}/catalog.sqlite3');
  return (
    sizes: {
      'editionsWithOtherAddresses': mirrors,
      'authorKeysEncoded': compared.authorsChanged,
      'editionKeysChanged': compared.editionsChanged,
      'files': files.length,
      'bytes': files.fold<int>(0, (a, b) => a + b),
      'largestFileBytes': files.reduce((a, b) => a > b ? a : b),
      'gzipBytes': gzipBytes,
      'databaseBytes': File('${stage.path}/catalog.sqlite3').lengthSync(),
      'sourceDatabaseBytes': File(database).lengthSync(),
      'exportSeconds': exportWatch.elapsed.inSeconds,
      'importSeconds': importWatch.elapsed.inSeconds,
    },
    differences: compared.differences,
  );
}

/// The columns that hold author keys, which come back encoded.
const _authorColumns = {
  'authors': 'id',
  'book_authors': 'author_id',
  'author_details': 'author_id',
};

/// The legacy key an edition identifier was exported from.
String _editionKey(String source, String identifier) {
  if (!identifier.startsWith('$source:')) {
    throw FormatException('Edition $identifier is not of $source');
  }
  return Uri.decodeComponent(identifier.substring(source.length + 1));
}

({List<String> differences, int authorsChanged, int editionsChanged}) _compare(
  String before,
  String after,
) {
  final differences = <String>[];
  var authorsChanged = 0;
  var editionsChanged = 0;
  final old = sqlite3.open(before, mode: OpenMode.readOnly);
  final fresh = sqlite3.open(after, mode: OpenMode.readOnly);
  try {
    for (final table in [
      ...catalogTables.keys,
      ...optionalCatalogTables.keys,
    ]) {
      Map<String, int> rows(Database db, {bool decode = false}) {
        final counts = <String, int>{};
        for (final row in db.select('SELECT * FROM $table')) {
          final values = Map.of(row);
          if (_authorColumns[table] case final column? when decode) {
            final key = Uri.decodeComponent(values[column] as String);
            if (table == 'authors' && key != values[column]) authorsChanged++;
            values[column] = key;
          }
          if (table == 'editions' && decode) {
            final key = _editionKey(
              values['source_id'] as String,
              values['source_edition_id'] as String,
            );
            if (key != values['source_edition_id']) editionsChanged++;
            values['source_edition_id'] = key;
          }
          final key = jsonEncode(values);
          counts[key] = (counts[key] ?? 0) + 1;
        }
        return counts;
      }

      final expected = rows(old);
      final actual = rows(fresh, decode: true);
      final missing = expected.keys.where(
        (key) => actual[key] != expected[key],
      );
      final extra = actual.keys.where((key) => expected[key] != actual[key]);
      if (missing.isNotEmpty || extra.isNotEmpty) {
        differences.add(
          '$table: ${missing.length} rows lost or changed, '
          '${extra.length} rows new or changed; first lost: '
          '${missing.take(2).join(' | ')}; first new: ${extra.take(2).join(' | ')}',
        );
      }
    }
  } finally {
    old.close();
    fresh.close();
  }
  return (
    differences: differences,
    authorsChanged: authorsChanged,
    editionsChanged: editionsChanged,
  );
}
