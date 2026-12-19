import 'dart:convert';
import 'dart:io';

import 'package:shosai_core/catalog.dart';
import 'package:test/test.dart';

List<int> _fixture(String name) =>
    File('test/fixtures/catalog_profile/$name.json').readAsBytesSync();

List<int> _json(Object value) => utf8.encode(jsonEncode(value));

void main() {
  final address = Uri.parse('https://resources.shosai.dev/aozora/');

  test('a descriptor opens as an indexed catalog, by conformsTo alone', () {
    // Static hosts serve it as application/json; nothing reads the type.
    final document = readCatalogDocument(_fixture('descriptor'), address);
    expect(document, isA<CatalogDescriptor>());
    expect(document!.title, 'Aozora Bunko');
    expect(
      (document as CatalogDescriptor).manifest,
      Uri.parse(
        'https://resources.shosai.dev/aozora/revisions/42/manifest.json',
      ),
    );
  });

  test('a descriptor that names another profile is refused', () {
    expect(
      readCatalogDocument(_fixture('descriptor_other_profile'), address),
      isNull,
    );
  });

  test('a feed with the profile\'s fields and no descriptor opens as live', () {
    final document = readCatalogDocument(
      _fixture('feed_with_profile_fields'),
      Uri.parse('https://books.example/opds/'),
    );
    expect(document, isA<CatalogFeed>());
    expect(document!.title, 'My books');
  });

  test('the profile may be one of several, and the manifest one of its '
      'link\'s relations', () {
    final document = readCatalogDocument(
      _json({
        'metadata': {
          'title': 'Mine',
          'conformsTo': ['https://example.org/other', catalogProfile],
        },
        'links': [
          {
            'rel': ['alternate', CatalogProfileField.manifest],
            'href': '/snapshot/manifest.json',
          },
        ],
        // A descriptor is recognized before the document is read as a feed.
        'publications': <Object>[],
      }),
      address,
    );
    expect(
      (document as CatalogDescriptor).manifest,
      Uri.parse('https://resources.shosai.dev/snapshot/manifest.json'),
    );
  });

  test('a descriptor without a manifest, or what is not a catalog, is '
      'refused', () {
    for (final bytes in [
      _json({
        'metadata': {'title': 'No manifest', 'conformsTo': catalogProfile},
        'links': <Object>[],
        'publications': <Object>[],
      }),
      // Valid JSON, but no publications, navigation or groups.
      _json({
        'metadata': {'title': 'Empty'},
        'links': <Object>[],
      }),
      _json({
        'metadata': {'title': ''},
        'links': <Object>[],
        'publications': <Object>[],
      }),
      utf8.encode('<!DOCTYPE html><html><body>Sign in</body></html>'),
      [0xff, 0xfe, 0x00],
      List.filled(maxCatalogDocumentBytes + 1, 0x20),
    ]) {
      expect(readCatalogDocument(bytes, address), isNull);
    }
  });
}
