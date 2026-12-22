import 'dart:convert';
import 'dart:io';

import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../tool/export_catalog_profile.dart';
import '../tool/import_openstax.dart';
import 'support/temp_store.dart';

const _byNcSa = 'https://creativecommons.org/licenses/by-nc-sa/4.0/';

Map<String, Object?> _book(
  int id,
  String slug, {
  String state = 'live',
  String locale = 'en',
  String? pdf = 'https://assets.openstax.org/documents/book.pdf',
  String? license = _byNcSa,
  String licenseText = '',
  List<Object?>? authors,
  List<Object?>? subjects,
  String? published = '2020-03-11',
}) => {
  'id': id,
  'meta': {'slug': slug, 'type': 'books.Book', 'locale': locale},
  'title': 'Title $id',
  'book_state': state,
  'book_subjects':
      subjects ??
      [
        {'subject_name': 'Math'},
        {'subject_name': 'Science'},
        {'subject_name': 'Math'},
      ],
  'description':
      '<p data-block-key="a"><i>Title</i> covers it.</p><p>More.</p>',
  'high_resolution_pdf_url': pdf,
  'cover_url': 'https://assets.openstax.org/documents/card.svg',
  'license_name': license == null ? null : 'Some name',
  'license_url': license,
  'license_text': licenseText,
  'publish_date': published,
  'authors':
      authors ??
      [
        {
          'type': 'author',
          'value': {'name': 'Ann Lee', 'senior_author': true},
        },
      ],
};

Map<String, Object?> _author(String name, bool senior) => {
  'type': 'author',
  'value': {'name': name, 'senior_author': senior},
};

Map<String, Object?> _listing(List<Map<String, Object?>> items) => {
  'meta': {'total_count': items.length},
  'items': items,
};

void main() {
  late Database db;
  late Directory directory;

  setUp(() {
    directory = tempDataDirectory();
    db = sqlite3.open('${directory.path}/catalog.sqlite')
      ..execute(catalogSchema);
    addTearDown(db.close);
  });

  List<Map<String, Object?>> rows(String sql) => [
    for (final row in db.select(sql)) {...row},
  ];

  test('adds live, licensed books as PDF works keyed by page ID', () {
    final result = importOpenStax(
      db,
      _listing([
        _book(
          20,
          'zeta-algebra',
          authors: [
            _author('Ann Lee', true),
            _author('Bo Chen', false),
            _author('Cy Diaz', true),
          ],
        ),
        _book(
          7,
          'física-volumen-1',
          locale: 'es',
          license: null,
          licenseText: 'CC BY NC SA',
          authors: [_author('Di Ruiz', false)],
        ),
        _book(
          8,
          'physics',
          license: 'https://creativecommons.org/licenses/by/4.0/',
          licenseText: 'by Agency X is licensed under CC BY v4.0',
        ),
        _book(
          9,
          'python',
          licenseText:
              '<p>Python by OpenStax is licensed under CC BY-NC-SA. '
              'The code runner is All Rights Reserved.</p>',
          published: '0000-01-01',
        ),
        _book(30, 'retired-book', state: 'retired'),
        _book(31, 'no-pdf', pdf: null),
        _book(32, 'no-license', license: null),
        _book(
          33,
          'bad-date',
          published: '2020-02-30',
          licenseText: 'CC BY-NC-SA 4.0',
        ),
        _book(
          10,
          'figures',
          license: 'https://creativecommons.org/licenses/by/4.0/',
          licenseText:
              '<p>Text is CC BY.<br>Figures are All Rights Reserved.</p>',
        ),
        _book(
          11,
          'stated-version',
          license: null,
          licenseText: 'CC BY-NC-SA 4.0',
        ),
        _book(
          12,
          'qualified',
          license: null,
          licenseText: 'CC BY-NC-SA. Figures are All Rights Reserved.',
        ),
        _book(
          14,
          'cover-only',
          license: null,
          licenseText:
              'CC BY 4.0 applies only to the cover. '
              'The textbook is All Rights Reserved.',
        ),
        _book(
          17,
          'cover-scope',
          license: null,
          licenseText:
              'CC BY 4.0: cover only. Textbook copyright retained; '
              'all rights reserved.',
        ),
        _book(
          18,
          'next-line-scope',
          license: null,
          licenseText:
              '<p>CC BY</p><p>Cover image only. All rights in the textbook '
              'are reserved.</p>',
        ),
        _book(
          15,
          'break',
          licenseText: '<p>CC BY-NC-SA<br>Figures are All Rights Reserved.</p>',
        ),
        _book(
          16,
          'self-closed-break',
          licenseText:
              '<p>CC BY-NC-SA<br/>Figures are All Rights Reserved.</p>',
        ),
        _book(
          13,
          'prose-only',
          license: null,
          licenseText: 'Shared under CC BY in some places.',
        ),
      ]),
    );
    expect(result, (books: 9, skipped: 8));
    expect(rows('SELECT * FROM sources'), [
      {
        'id': 'openstax',
        'name': 'OpenStax',
        'website': 'https://openstax.org/',
        'catalog_credit': null,
        'support_url': 'https://openstax.org/give',
      },
    ]);
    expect(
      rows(
        'SELECT source_edition_id, book_id, variant_label, language, '
        'source_url, rights_line, acquisition_format, cover_url '
        'FROM editions WHERE book_id IN (\'openstax:20\', \'openstax:7\', '
        '\'openstax:8\', \'openstax:9\', \'openstax:33\') ORDER BY book_id',
      ),
      [
        {
          'source_edition_id': '20',
          'book_id': 'openstax:20',
          'variant_label': 'PDF',
          'language': 'en',
          'source_url': 'https://openstax.org/details/books/zeta-algebra',
          'rights_line':
              'Creative Commons Attribution-NonCommercial-ShareAlike License '
              '4.0 ($_byNcSa).',
          'acquisition_format': 'pdf',
          'cover_url': null,
        },
        // An explicit license in words, with no version invented.
        {
          'source_edition_id': '7',
          'book_id': 'openstax:7',
          'variant_label': 'PDF',
          'language': 'es',
          'source_url':
              'https://openstax.org/details/books/f%C3%ADsica-volumen-1',
          'rights_line':
              'Creative Commons Attribution-NonCommercial-ShareAlike '
              'License.',
          'acquisition_format': 'pdf',
          'cover_url': null,
        },
        // The license text's credit and exceptions are kept.
        {
          'source_edition_id': '8',
          'book_id': 'openstax:8',
          'variant_label': 'PDF',
          'language': 'en',
          'source_url': 'https://openstax.org/details/books/physics',
          'rights_line':
              'Creative Commons Attribution License 4.0 '
              '(https://creativecommons.org/licenses/by/4.0/). '
              'Title 8 by Agency X is licensed under CC BY v4.0.',
          'acquisition_format': 'pdf',
          'cover_url': null,
        },
        {
          'source_edition_id': '9',
          'book_id': 'openstax:9',
          'variant_label': 'PDF',
          'language': 'en',
          'source_url': 'https://openstax.org/details/books/python',
          'rights_line':
              'Creative Commons Attribution-NonCommercial-ShareAlike License '
              '4.0 ($_byNcSa). Python by OpenStax is licensed under '
              'CC BY-NC-SA. The code runner is All Rights Reserved.',
          'acquisition_format': 'pdf',
          'cover_url': null,
        },
        {
          'source_edition_id': '33',
          'book_id': 'openstax:33',
          'variant_label': 'PDF',
          'language': 'en',
          'source_url': 'https://openstax.org/details/books/bad-date',
          'rights_line':
              'Creative Commons Attribution-NonCommercial-ShareAlike License '
              '4.0 ($_byNcSa).',
          'acquisition_format': 'pdf',
          'cover_url': null,
        },
      ].toList()..sort(
        (a, b) => (a['book_id'] as String).compareTo(b['book_id'] as String),
      ),
    );
    // Beside a link, the license text's notes survive, however a break is
    // written. Without a link only a bare label licenses the book, with its
    // stated version: a qualified label (12, 17, 18) or prose (13, 14) may
    // cover part of the book, so those are skipped.
    expect(
      {
        for (final row in rows(
          "SELECT book_id, rights_line FROM editions WHERE book_id IN "
          "('openstax:10', 'openstax:11', 'openstax:12', 'openstax:13', "
          "'openstax:14', 'openstax:15', 'openstax:16', 'openstax:17', "
          "'openstax:18')",
        ))
          row['book_id']: row['rights_line'],
      },
      {
        'openstax:10':
            'Creative Commons Attribution License 4.0 '
            '(https://creativecommons.org/licenses/by/4.0/). '
            'Text is CC BY. Figures are All Rights Reserved.',
        'openstax:11':
            'Creative Commons Attribution-NonCommercial-ShareAlike License '
            '4.0.',
        // A line break ends the label, however `<br>` is spelled.
        for (final id in [15, 16])
          'openstax:$id':
              'Creative Commons Attribution-NonCommercial-ShareAlike License '
              '4.0 ($_byNcSa). Figures are All Rights Reserved.',
      },
    );
    // Senior authors make the byline; a book marking none credits everyone.
    expect(
      rows(
        "SELECT author_id FROM book_authors WHERE book_id IN "
        "('openstax:20', 'openstax:7') ORDER BY book_id, position",
      ).map((r) => r['author_id']),
      ['openstax:Ann Lee', 'openstax:Cy Diaz', 'openstax:Di Ruiz'],
    );
    // Not a calendar date, or year zero, so no release date.
    expect(
      rows(
        'SELECT book_id, released, released_by FROM book_details WHERE '
        "book_id IN ('openstax:20', 'openstax:7', 'openstax:8', "
        "'openstax:9', 'openstax:33') "
        'ORDER BY book_id',
      ),
      [
        for (final (id, released) in [
          (20, '2020-03-11'),
          (33, null),
          (7, '2020-03-11'),
          (8, '2020-03-11'),
          (9, null),
        ])
          {
            'book_id': 'openstax:$id',
            'released': released,
            'released_by': released == null ? null : 'openstax',
          },
      ],
    );
    expect(
      rows(
        "SELECT description FROM book_details WHERE book_id='openstax:20'",
      ).single['description'],
      'Title covers it.\n\nMore.',
    );
    expect(
      rows(
        "SELECT category_id FROM book_categories "
        "WHERE book_id='openstax:20' ORDER BY category_id",
      ).map((r) => r['category_id']),
      ['openstax:Math', 'openstax:Science'],
    );
  });

  test('a renamed book keeps its work and edition', () {
    String edition(String slug) {
      final db = sqlite3.openInMemory()..execute(catalogSchema);
      addTearDown(db.close);
      importOpenStax(db, _listing([_book(5, slug)]));
      final row = db.select('SELECT * FROM editions').single;
      return '${row['book_id']} ${row['source_edition_id']} '
          '${row['source_url']}';
    }

    expect(
      edition('old-name'),
      'openstax:5 5 https://openstax.org/details/books/old-name',
    );
    expect(
      edition('new-name'),
      'openstax:5 5 https://openstax.org/details/books/new-name',
    );
  });

  test('an incomplete or malformed listing imports nothing', () {
    final missing = <String, Map<String, Object?>>{
      for (final key in [
        'book_state',
        'high_resolution_pdf_url',
        'license_url',
        'license_text',
        'publish_date',
        'authors',
        'book_subjects',
      ])
        key: _book(1, 'one')..remove(key),
    };
    for (final listing in [
      {
        'meta': {'total_count': 2},
        'items': [_book(1, 'one')],
      },
      _listing([_book(1, 'one'), _book(1, 'two')]),
      _listing([_book(1, 'a/b')]),
      _listing([_book(1, '..')]),
      _listing([
        _book(
          1,
          'one',
          license: 'https://creativecommons.org/licenses/by/4.0/',
          licenseText: 'CC BY NC SA',
        ),
      ]),
      _listing([_book(1, 'one', licenseText: 'CC BY-NC-SA 3.0')]),
      _listing([
        _book(1, 'one', authors: ['Ann Lee']),
      ]),
      _listing([
        _book(
          1,
          'one',
          authors: [
            {
              'value': {'name': 'Ann Lee'},
            },
          ],
        ),
      ]),
      _listing([
        _book(1, 'one', subjects: ['Math']),
      ]),
      _listing([_book(1, 'one', pdf: 'https://user@example.org/book.pdf')]),
      _listing([_book(1, 'one', pdf: 'http://example.org/book.pdf')]),
      _listing([
        _book(
          1,
          'one',
          license: 'https://creativecommons.org/licenses/not-a-license/4.0/',
        ),
      ]),
      for (final record in missing.values) _listing([record]),
      _listing([_book(1, 'retired', state: 'retired')]),
      {'message': 'unknown fields'},
    ]) {
      // A valid companion, so a skipped bad record cannot pass as an
      // empty listing.
      final items = listing['items'];
      final withCompanion =
          items is List &&
              items.isNotEmpty &&
              (items.first as Map)['book_state'] != 'retired'
          ? {
              'meta': {
                'total_count':
                    ((listing['meta'] as Map)['total_count'] as int) + 1,
              },
              'items': [...items, _book(99, 'companion')],
            }
          : listing;
      expect(
        () => importOpenStax(db, withCompanion),
        throwsFormatException,
        reason: jsonEncode(withCompanion),
      );
      expect(rows('SELECT * FROM editions'), isEmpty);
      expect(rows('SELECT * FROM sources'), isEmpty);
    }
  });

  Map<String, Object?> export(String source) {
    final output =
        '${directory.path}/$source-${DateTime.now().microsecondsSinceEpoch}';
    exportCatalogProfile(
      '${directory.path}/catalog.sqlite',
      output,
      Uri.parse('https://resources.shosai.dev/$source/'),
      source: source,
      title: source,
    );
    final revision = Directory('$output/revisions').listSync().single.path;
    return {
      'revision': revision,
      'manifest': jsonDecode(
        File('$revision/manifest.json').readAsStringSync(),
      ),
      'vocabulary': jsonDecode(
        File('$revision/vocabulary.json').readAsStringSync(),
      ),
    };
  }

  test('adding OpenStax leaves another source\'s catalog unchanged', () {
    db.execute(File('test/fixtures/gutenberg_catalog.sql').readAsStringSync());
    final before = export('gutenberg');
    importOpenStax(db, _listing([_book(20, 'zeta-algebra')]));
    final after = export('gutenberg');
    expect(
      (after['manifest'] as Map)['revision'],
      (before['manifest'] as Map)['revision'],
    );
    expect(
      [
        for (final c
            in (export('openstax')['vocabulary'] as Map)['categories'] as List)
          c['id'],
      ],
      ['openstax:Math', 'openstax:Science'],
    );
  });

  test('a PDF edition comes back from the OpenStax profile catalog', () {
    importOpenStax(db, _listing([_book(20, 'física-volumen-1')]));
    final revision = export('openstax')['revision'] as String;
    final stage = Directory('${directory.path}/stage');
    for (final file in Directory(
      revision,
    ).listSync(recursive: true).whereType<File>()) {
      File('${stage.path}/files/${file.path.substring(revision.length + 1)}')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(file.readAsBytesSync());
    }
    importCatalogProfile(
      stage.path,
      File('${stage.path}/files/manifest.json').readAsStringSync(),
      Uri.parse(
        'https://resources.shosai.dev/openstax/revisions/1/manifest.json',
      ),
      title: 'OpenStax',
      address: Uri.parse('https://resources.shosai.dev/openstax/'),
    );
    final imported = sqlite3.open(
      '${stage.path}/catalog.sqlite3',
      mode: OpenMode.readOnly,
    );
    addTearDown(imported.close);
    expect(
      [
        for (final row in imported.select(
          'SELECT book_id, source_edition_id, acquisition_format, '
          'acquisition_url, direct FROM editions '
          'JOIN profile_editions USING (source_id, source_edition_id)',
        ))
          {...row},
      ],
      [
        {
          'book_id': 'openstax:20',
          'source_edition_id': 'openstax:20',
          'acquisition_format': 'pdf',
          'acquisition_url': 'https://assets.openstax.org/documents/book.pdf',
          'direct': 1,
        },
      ],
    );
  });
}
