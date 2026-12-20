import 'dart:convert';
import 'dart:io';

import 'package:shosai_core/catalog.dart';
import 'package:test/test.dart';

List<int> _fixture(String name) =>
    File('test/fixtures/catalog_profile/$name.json').readAsBytesSync();

List<int> _json(Object value) => utf8.encode(jsonEncode(value));

Map<String, Object> _publication(List<Object> links) => {
  'metadata': {'title': 'A volume'},
  'links': links,
};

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

  test('each profile snapshot\'s descriptor opens as an indexed catalog', () {
    for (final name in const ['aozora', 'gutenberg', 'standardebooks']) {
      final catalog = Uri.parse('https://resources.shosai.dev/$name/');
      final document = readCatalogDocument(
        File(
          'test/fixtures/catalog_profile/snapshots/$name/descriptor.json',
        ).readAsBytesSync(),
        catalog,
      );
      expect(
        (document as CatalogDescriptor).manifest,
        catalog.resolve('revisions/1/manifest.json'),
        reason: name,
      );
    }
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

  test('a navigation feed with a localized title opens as live', () {
    final document = readCatalogDocument(
      _fixture('navigation_feed'),
      Uri.parse('https://books.example/opds/'),
    );
    expect(document, isA<CatalogFeed>());
    expect(document!.title, 'Shelf');
  });

  test('a feed the OPDS feed schema refuses does not open', () {
    // A plain title, so each case is refused for its own reason alone.
    final feed = {
      ...jsonDecode(utf8.decode(_fixture('navigation_feed')))
          as Map<String, Object?>,
      'metadata': {'title': 'Shelf'},
    };
    expect(readCatalogDocument(_json(feed), address), isA<CatalogFeed>());
    final self = (feed['links'] as List).first;
    for (final (reason, change) in <(String, Map<String, Object?>)>[
      (
        'no link to itself',
        {'links': (feed['links'] as List).skip(1).toList()},
      ),
      ('no links', {'links': <Object>[]}),
      (
        'a link without an address',
        {
          'links': [
            self,
            <String, Object>{'rel': 'search'},
          ],
        },
      ),
      (
        'an untitled navigation link',
        {
          'navigation': [<String, Object>{}],
        },
      ),
      ('an empty collection beside a valid one', {'publications': <Object>[]}),
      (
        'only an empty collection',
        {'navigation': null, 'publications': <Object>[]},
      ),
      (
        'a group without metadata',
        {
          'groups': [
            {'navigation': feed['navigation']},
          ],
        },
      ),
      (
        'no title',
        {
          'metadata': {
            'title': {'en': ' '},
          },
        },
      ),
      (
        'a navigation link titled by a language map',
        {
          'navigation': [
            {
              'href': 'https://books.example/opds/new',
              'title': {'en': 'New'},
            },
          ],
        },
      ),
      (
        'a navigation link with a blank address',
        {
          'navigation': [
            {'href': ' ', 'title': 'New'},
          ],
        },
      ),
      (
        'a publication with no links',
        {
          'publications': [_publication(<Object>[])],
        },
      ),
      (
        'a publication linking only to itself',
        {
          'publications': [
            _publication([
              {'rel': 'self', 'href': 'https://books.example/opds/1'},
            ]),
          ],
        },
      ),
      (
        'a Readium reading order without a media type',
        {
          'publications': [
            {
              ..._publication([
                {'rel': 'self', 'href': '/1/manifest.json'},
              ]),
              'readingOrder': [
                {'href': '/1/chapter1.html'},
              ],
            },
          ],
        },
      ),
      (
        'a Readium publication whose links are null',
        {
          'publications': [
            {
              'metadata': {'title': 'A volume'},
              'links': null,
              'readingOrder': [
                {'href': '/1/chapter1.html', 'type': 'text/html'},
              ],
            },
          ],
        },
      ),
      // A title is read from a language map, not from deeper structure.
      (
        'a title nested past a language map',
        {
          'metadata': {
            'title': [
              {
                'en': {'text': 'Shelf'},
              },
            ],
          },
        },
      ),
    ]) {
      final changed = {...feed, ...change}..removeWhere((_, v) => v == null);
      expect(
        readCatalogDocument(_json(changed), address),
        isNull,
        reason: reason,
      );
    }
  });

  test('a feed the schema allows opens, whatever Shōsai can download', () {
    final feed = {
      ...jsonDecode(utf8.decode(_fixture('navigation_feed')))
          as Map<String, Object?>,
      'metadata': {'title': 'Shelf'},
    };
    for (final (reason, change) in <(String, Map<String, Object?>)>[
      ('empty groups', {'groups': <Object>[]}),
      (
        'a publication for sale only',
        {
          'publications': [
            _publication([
              {'rel': 'http://opds-spec.org/acquisition/buy', 'href': '/buy/1'},
            ]),
          ],
        },
      ),
      (
        'an acquisition among a link\'s relations',
        {
          'publications': [
            _publication([
              {
                'rel': [
                  'alternate',
                  'http://opds-spec.org/acquisition/open-access',
                ],
                'href': '/1.epub',
              },
            ]),
          ],
        },
      ),
      (
        'a Readium web publication with a reading order',
        {
          'publications': [
            {
              ..._publication([
                {'rel': 'self', 'href': '/1/manifest.json'},
              ]),
              'readingOrder': [
                {'href': '/1/chapter1.html', 'type': 'text/html'},
              ],
            },
          ],
        },
      ),
      (
        'a Readium web publication without links of its own',
        {
          'publications': [
            {
              'metadata': {'title': 'A volume'},
              'readingOrder': [
                {'href': '/1/chapter1.html', 'type': 'text/html'},
              ],
            },
          ],
        },
      ),
    ]) {
      expect(
        readCatalogDocument(_json({...feed, ...change}), address),
        isA<CatalogFeed>(),
        reason: reason,
      );
    }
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
      // A blank address names the descriptor itself, not a manifest.
      _json({
        'metadata': {'title': 'Blank manifest', 'conformsTo': catalogProfile},
        'links': [
          {'rel': CatalogProfileField.manifest, 'href': ' '},
        ],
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
