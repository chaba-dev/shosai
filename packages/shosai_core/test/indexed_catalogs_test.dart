import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:test/test.dart';

const _snapshots = 'test/fixtures/catalog_profile/snapshots';

void main() {
  late Directory served;
  late Directory device;
  late HttpServer server;
  late DateTime now;
  late IndexedCatalogs catalogs;

  Uri address(String name) =>
      Uri.parse('http://127.0.0.1:${server.port}/$name/');

  /// The bytes and modification time of [name]'s installed database.
  (String, DateTime) installed(String name) {
    final file = File(
      '${device.path}/${catalogProfileId(address(name))}/catalog.sqlite3',
    );
    return (
      sha256.convert(file.readAsBytesSync()).toString(),
      file.lastModifiedSync(),
    );
  }

  /// Publishes a new revision of [name] whose only publications file
  /// differs from what its manifest says when [broken].
  void revise(String name, {bool broken = false}) {
    final manifest = File('${served.path}/$name/revisions/1/manifest.json');
    manifest.writeAsStringSync(
      manifest.readAsStringSync().replaceFirst(
        '"revision": "1"',
        '"revision": "2"',
      ),
    );
    if (broken) {
      final file = File('${served.path}/$name/revisions/1/publications/0.json');
      file.writeAsStringSync('${file.readAsStringSync()} ');
    }
  }

  Future<Map<String, List<String>>> search(String query) async {
    final found = await catalogs.search(
      [address('gutenberg'), address('aozora')],
      query: query,
      adult: true,
    );
    return {
      for (final entry in found.entries)
        entry.key.pathSegments.first: [for (final b in entry.value) b.id],
    };
  }

  setUp(() async {
    served = Directory.systemTemp.createTempSync('indexed-served-');
    device = Directory.systemTemp.createTempSync('indexed-device-');
    addTearDown(() {
      served.deleteSync(recursive: true);
      device.deleteSync(recursive: true);
    });
    for (final file in Directory(
      _snapshots,
    ).listSync(recursive: true).whereType<File>()) {
      File(file.path.replaceFirst(_snapshots, served.path))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(file.readAsBytesSync());
    }
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final path = request.uri.path.endsWith('/')
          ? '${request.uri.path}descriptor.json'
          : request.uri.path;
      final file = File('${served.path}$path');
      if (file.existsSync()) {
        await request.response.addStream(file.openRead());
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    now = DateTime.utc(2026, 12, 20);
    catalogs = IndexedCatalogs(
      device.path,
      userAgent: 'Shosai-test',
      clock: () => now,
    );
    addTearDown(catalogs.close);
    for (final name in const ['gutenberg', 'aozora']) {
      expect(
        await catalogs.catalog(address(name)).refresh(),
        CatalogRefresh.installed,
      );
    }
  });

  test('each catalog is searched in its own section', () async {
    expect(await search('見本'), {
      'gutenberg': <String>[],
      'aozora': ['aozora:000015'],
    });
    expect(await search('Shared'), {
      'gutenberg': ['gutenberg:102'],
      'aozora': <String>[],
    });
  });

  test(
    'an update of one catalog leaves another\'s database untouched',
    () async {
      final before = installed('aozora');
      final gutenberg = installed('gutenberg');
      revise('gutenberg');
      now = now.add(const Duration(days: 1));
      expect(
        await catalogs.catalog(address('gutenberg')).refresh(),
        CatalogRefresh.installed,
      );
      expect(installed('gutenberg'), isNot(gutenberg));
      expect(installed('aozora'), before);
    },
  );

  test('a snapshot that fails leaves every catalog searchable', () async {
    revise('gutenberg', broken: true);
    now = now.add(const Duration(days: 1));
    await expectLater(
      catalogs.catalog(address('gutenberg')).refresh(),
      throwsFormatException,
    );
    // A catalog whose first install fails has nothing yet; the others
    // still answer.
    File(
      '${served.path}/standardebooks/descriptor.json',
    ).writeAsStringSync('{}');
    await expectLater(
      catalogs.catalog(address('standardebooks')).refresh(),
      throwsFormatException,
    );
    final found = await catalogs.search(
      [address('gutenberg'), address('aozora'), address('standardebooks')],
      query: 'の',
      adult: true,
    );
    expect(found[address('aozora')]!.map((b) => b.id), ['aozora:000015']);
    expect((await search('Shared'))['gutenberg'], ['gutenberg:102']);
    expect(found[address('standardebooks')], isEmpty);
  });

  test('a database that cannot be read leaves the others searchable', () async {
    File(
      '${device.path}/${catalogProfileId(address('gutenberg'))}/catalog.sqlite3',
    ).writeAsStringSync('not a database');
    expect(await search('見本'), {
      'aozora': ['aozora:000015'],
    });
  });

  test('removing a catalog deletes its files and nothing else', () async {
    final aozora = installed('aozora');
    final kept = Directory(
      '${device.path}/${catalogProfileId(address('gutenberg'))}',
    );
    expect(kept.existsSync(), isTrue);
    await catalogs.remove(address('gutenberg'));
    expect(kept.existsSync(), isFalse);
    expect(installed('aozora'), aozora);
    expect(await search('Shared'), {
      'gutenberg': <String>[],
      'aozora': <String>[],
    });
  });
}
