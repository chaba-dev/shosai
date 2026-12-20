import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shosai_core/catalog.dart';

/// RFD 30 measurement: how long one search over ten indexed catalogs takes
/// on a phone, against one catalog alone.
///
/// Reads the catalog this app already installed (Search must have run once)
/// and never changes it: ten copies go under the cache directory, one per
/// catalog address, and are deleted afterwards. Nothing is downloaded.
/// Run with `make test-packaged-android`-style `flutter drive --profile
/// --driver=integration_test/driver.dart
/// --target=integration_test/ten_catalog_search_test.dart`.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a search over ten catalogs, against one', (tester) async {
    final support = await getApplicationSupportDirectory();
    final installed = File('${support.path}/catalog/catalog.sqlite3');
    expect(
      installed.existsSync(),
      isTrue,
      reason: 'Open Search once so the app installs its catalog first',
    );
    final size = installed.lengthSync();
    final cache = await getApplicationCacheDirectory();
    final root = Directory('${cache.path}/ten-catalog-measure');
    if (root.existsSync()) root.deleteSync(recursive: true);
    final addresses = [
      for (var i = 0; i < 10; i++)
        Uri.parse('https://catalog-$i.example/descriptor.json'),
    ];
    final catalogs = IndexedCatalogs(root.path, userAgent: 'Shosai-measure');
    final report = <String, Object>{
      'catalogBytes': size,
      'platform': Platform.operatingSystemVersion,
      'processors': Platform.numberOfProcessors,
    };
    try {
      final copy = Stopwatch()..start();
      for (final address in addresses) {
        final directory = Directory('${root.path}/${catalogProfileId(address)}')
          ..createSync(recursive: true);
        await installed.copy('${directory.path}/catalog.sqlite3');
      }
      report['copyMs'] = copy.elapsedMilliseconds;

      // Each query runs once to warm, then [runs] times measured.
      const queries = ['', 'love', 'the', 'Dickens', '猫', 'zzzqqq'];
      const runs = 5;
      Future<int> time(List<Uri> over, String query) async {
        final watch = Stopwatch()..start();
        final found = await catalogs.search(over, query: query, adult: true);
        watch.stop();
        expect(found.length, over.length);
        return watch.elapsedMicroseconds;
      }

      final results = <String, Object>{};
      for (final query in queries) {
        final cold = await time(addresses, query);
        final one = <int>[];
        final ten = <int>[];
        for (var run = 0; run < runs; run++) {
          one.add(await time(addresses.take(1).toList(), query));
          ten.add(await time(addresses, query));
        }
        one.sort();
        ten.sort();
        results[query.isEmpty ? '(browse)' : query] = {
          'tenFirstMs': cold / 1000,
          'oneMedianMs': one[runs ~/ 2] / 1000,
          'tenMedianMs': ten[runs ~/ 2] / 1000,
          'tenMaxMs': ten.last / 1000,
        };
      }
      report['queries'] = results;
      // ignore: avoid_print
      print('TEN_CATALOG_SEARCH $report');
      binding.reportData = report;
    } finally {
      await catalogs.close();
      if (root.existsSync()) root.deleteSync(recursive: true);
    }
  }, timeout: Timeout.none);
}
