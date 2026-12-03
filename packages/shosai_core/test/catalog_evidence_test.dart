import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../tool/archive_catalog_sources.dart';
import '../tool/catalog_evidence.dart';
import '../tool/catalog_source_archive.dart';
import 'support/temp_store.dart';

void main() {
  test(
    'Aozora retains useful card fields and only a bounded Unicode opening',
    () async {
      final root = tempDataDirectory();
      final source = Directory('${root.path}/source')..createSync();
      final file = File('${source.path}/007.jsonl')
        ..writeAsStringSync(
          '${jsonEncode({
            'card': 'https://www.aozora.gr.jp/cards/000001/card7.html',
            'xhtml': 'https://www.aozora.gr.jp/cards/000001/files/7.html',
            'fields': [
              {
                'table': '作品データ',
                'rows': [
                  ['作品名：', '春'],
                  ['著者名：', '著者'],
                  ['分類：', 'NDC 913'],
                  ['作品について：', 'A description.'],
                  ['初出：', '1901'],
                ],
              },
            ],
            'text': '${'😀' * 1999}春終',
            'notes': 'Unneeded production notes',
            'notation_notes': 'Unneeded typography',
          })}\n',
        );
      final original = file.readAsBytesSync();
      file.writeAsBytesSync([123, 34, 0xe3], mode: FileMode.append);
      final interrupted = file.readAsBytesSync();
      final output = Directory('${root.path}/evidence');
      final result = await buildCatalogEvidence(
        'aozora',
        source,
        source,
        output,
      );
      expect(result, (
        works: 1,
        written: 1,
        reused: 0,
        descriptions: 1,
        openings: 1,
        unverifiedStarts: 0,
      ));
      final archive = CatalogSourceArchive(output);
      final data = (await archive.read('7'))!['data'];
      expect(data['metadata'], {
        '作品名': ['春'],
        '著者名': ['著者'],
        '分類': ['NDC 913'],
        '作品について': ['A description.'],
        '初出': ['1901'],
      });
      expect(data['opening_text'], '${'😀' * 1999}春');
      expect(data['description'], 'A description.');
      expect(data.keys, isNot(contains('text')));
      expect(data.keys, isNot(contains('notes')));
      expect(file.readAsBytesSync(), interrupted);
      file.writeAsBytesSync(original);
      final before = output
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.jsonl'))
          .single
          .readAsBytesSync();
      expect(
        (await buildCatalogEvidence('aozora', source, source, output)).reused,
        1,
      );
      expect(
        output
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.jsonl'))
            .single
            .readAsBytesSync(),
        before,
      );
      await expectLater(
        buildCatalogEvidence('aozora', source, source, source),
        throwsArgumentError,
      );
    },
  );

  test('concurrent exports cannot mix snapshots in a shared output', () async {
    final root = tempDataDirectory();
    final inputs = <String, Directory>{};
    for (final id in ['7', '8']) {
      final source = Directory('${root.path}/source-$id')..createSync();
      File('${source.path}/00$id.jsonl').writeAsStringSync(
        '${jsonEncode({'card': 'https://www.aozora.gr.jp/cards/000001/card$id.html', 'xhtml': 'https://www.aozora.gr.jp/cards/000001/files/$id.html', 'fields': [], 'text': 'Opening $id.'})}\n',
      );
      inputs[id] = source;
    }
    final output = Directory('${root.path}/evidence');
    final completed = <String>[];
    await Future.wait([
      for (final entry in inputs.entries)
        () async {
          try {
            final result = await buildCatalogEvidence(
              'aozora',
              entry.value,
              entry.value,
              output,
            );
            expect(result.works, 1);
            completed.add(entry.key);
          } on StateError catch (error) {
            expect(error.message, contains('busy'));
          }
        }(),
    ]);
    expect(completed, isNotEmpty);
    final records = await CatalogSourceArchive(output).records().toList();
    expect(records, hasLength(1));
    expect(completed, contains(records.single['id']));
    expect(
      records.single['data']['opening_text'],
      'Opening ${records.single['id']}.',
    );

    // Separate destinations and sources must still work concurrently.
    await Future.wait([
      for (final entry in inputs.entries)
        () async {
          final independent = Directory('${root.path}/evidence-${entry.key}');
          final result = await buildCatalogEvidence(
            'aozora',
            entry.value,
            entry.value,
            independent,
          );
          expect(result.works, 1);
          final records = await CatalogSourceArchive(
            independent,
          ).records().toList();
          expect(records.map((record) => record['id']), [entry.key]);
        }(),
    ]);
  });

  test(
    'Gutenberg uses real synopses, removes licenses, and flags uncertain or stale starts',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync(
          'Text#,Type,Title,Authors,Subjects,Unselected\n7,Text,Seven,Author,History,Opaque non-catalog payload\n'
          '8,Text,Eight,Other,Poetry,\n9,Text,Nine,Third,Travel,\n'
          '10,Sound,Audio,Fourth,Music,\n11,Text,Eleven,Fifth,Poetry,\n',
        );
      final rdf = File('${root.path}/feed.rdf');
      String feed(String modified) =>
          '''
<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
 xmlns:p="http://www.gutenberg.org/2009/pgterms/" xmlns:d="http://purl.org/dc/terms/">
 <p:ebook r:about="ebooks/7"><p:marc520>A real synopsis.</p:marc520>
 <d:description>https://en.wikipedia.org/wiki/Seven</d:description>
 <d:hasFormat><p:file r:about="https://www.gutenberg.org/ebooks/7.txt.utf-8">
 <d:format><r:Description><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
 <d:extent>9999</d:extent><d:modified>$modified</d:modified>
 </p:file></d:hasFormat></p:ebook>
 <p:ebook r:about="ebooks/8"><d:description>https://en.wikipedia.org/wiki/Eight</d:description>
 <d:hasFormat><p:file r:about="https://www.gutenberg.org/ebooks/8.txt.utf-8">
 <d:format><r:Description><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
 </p:file></d:hasFormat></p:ebook>
 <p:ebook r:about="ebooks/11"><d:hasFormat><p:file r:about="https://www.gutenberg.org/ebooks/11.txt.utf-8">
 <d:format><r:Description><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
 <d:extent>0</d:extent><d:modified>2026-01-01</d:modified>
 </p:file></d:hasFormat></p:ebook>
</r:RDF>''';
      rdf.writeAsStringSync(feed('2026-01-01'));
      final metadata = Directory('${root.path}/metadata');
      await archiveGutenbergMetadata(csv, rdf, metadata);
      final texts = Directory('${root.path}/text');
      final saved = CatalogSourceArchive(texts);
      saved.put(
        '7',
        sourceHash({
          'url': 'https://www.gutenberg.org/ebooks/7.txt.utf-8',
          'mime': 'text/plain; charset=utf-8',
          'size': 9999,
          'modified': '2026-01-01',
        }),
        {
          'url': 'https://www.gutenberg.org/ebooks/7.txt.utf-8',
          'sha256': 'source-hash',
          'text':
              'License header\r\n*** START OF THE PROJECT GUTENBERG EBOOK SEVEN ***\r\n'
              'Title page\n\n${'春' * 2100}\n*** END OF THE PROJECT GUTENBERG EBOOK SEVEN ***\nLicense footer',
        },
      );
      for (final id in ['8', '11']) {
        saved.put(
          id,
          sourceHash({
            'url': 'https://www.gutenberg.org/ebooks/$id.txt.utf-8',
            'mime': 'text/plain; charset=utf-8',
            'size': 0,
            'modified': id == '11' ? '2026-01-01' : null,
          }),
          {
            'text': id == '8'
                ? 'No reliable license boundary.'
                : 'Header\n*** START OF THIS PROJECT GUTENBERG EBOOK ELEVEN ***\n'
                      'The Project Gutenberg eBook of Eleven\nAn older license header.\n'
                      '*** START OF THE PROJECT GUTENBERG EBOOK ELEVEN ***\n'
                      'A short poem.\n*** END OF THIS PROJECT GUTENBERG EBOOK ELEVEN ***\nFooter',
          },
        );
      }
      final output = Directory('${root.path}/evidence');
      final result = await buildCatalogEvidence(
        'gutenberg',
        metadata,
        texts,
        output,
      );
      expect(result, (
        works: 4,
        written: 4,
        reused: 0,
        descriptions: 1,
        openings: 0,
        unverifiedStarts: 2,
      ));
      final archive = CatalogSourceArchive(output);
      final seven = (await archive.read('7'))!['data'];
      expect(seven['description'], 'A real synopsis.');
      expect(seven['metadata']['Subjects'], 'History');
      expect(seven['metadata'].containsKey('Unselected'), isFalse);
      expect(seven['opening_status'], 'needs_body_check');
      expect(seven['opening_text'], isNull);
      expect(seven['opening_candidate'], 'Title page ${'春' * 1989}');
      expect((await archive.read('8'))!['data']['description'], '');
      expect((await archive.read('8'))!['data']['opening_candidate'], isNull);
      expect(
        (await archive.read('11'))!['data']['opening_candidate'],
        'A short poem.',
      );
      expect(
        (await archive.read('9'))!['data']['opening_status'],
        'missing_rdf',
      );
      expect(await archive.read('10'), isNull);
      expect(
        (await buildCatalogEvidence(
          'gutenberg',
          metadata,
          texts,
          output,
        )).reused,
        4,
      );
      rdf.writeAsStringSync(feed('2026-02-01'));
      await archiveGutenbergMetadata(csv, rdf, metadata);
      await buildCatalogEvidence('gutenberg', metadata, texts, output);
      expect((await archive.read('7'))!['data']['opening_candidate'], isNull);

      // A matching URL/MIME without an upstream revision is not freshness.
      rdf.writeAsStringSync(feed(''));
      await archiveGutenbergMetadata(csv, rdf, metadata);
      saved.put(
        '7',
        sourceHash({
          'url': 'https://www.gutenberg.org/ebooks/7.txt.utf-8',
          'mime': 'text/plain; charset=utf-8',
          'size': 9999,
          'modified': '',
        }),
        {
          'text':
              '*** START OF THE PROJECT GUTENBERG EBOOK SEVEN ***\nOld body.',
        },
      );
      await buildCatalogEvidence('gutenberg', metadata, texts, output);
      expect((await archive.read('7'))!['data']['opening_candidate'], isNull);

      rdf.writeAsStringSync(feed('2026-01-01'));
      await archiveGutenbergMetadata(csv, rdf, metadata);
      saved.put(
        '7',
        sourceHash({
          'url': 'https://www.gutenberg.org/ebooks/7.txt.utf-8',
          'mime': 'text/plain; charset=utf-8',
          'size': 9999,
          'modified': '2026-01-01',
        }),
        {
          'text':
              '*** START OF THE PROJECT GUTENBERG EBOOK SEVEN ***\n'
              '${'x' * 1980}\n*** END OF THE PROJECT GUTENBERG EBOOK SEVEN ***\nLicense',
        },
      );
      await buildCatalogEvidence('gutenberg', metadata, texts, output);
      expect(
        (await archive.read('7'))!['data']['opening_candidate'],
        'x' * 1980,
      );
    },
  );

  test(
    'Standard Ebooks uses bodymatter in spine order, not front matter or alphabetical order',
    () async {
      final root = tempDataDirectory();
      final metadata = Directory('${root.path}/metadata');
      final opf = Uint8List.fromList(
        utf8.encode('''
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
 <metadata><dc:title>Title</dc:title><dc:creator>Author</dc:creator><dc:language>en</dc:language>
 <dc:description>&lt;p&gt;A &lt;i&gt;real&lt;/i&gt; synopsis.&lt;/p&gt;&lt;p&gt;More.&lt;/p&gt;</dc:description>
 </metadata><manifest/><spine/>
</package>'''),
      );
      final hash = sha1.convert([
        ...utf8.encode('blob ${opf.length}\u0000'),
        ...opf,
      ]).toString();
      await archiveStandardEbooksMetadata(metadata, [
        (name: 'author_title', commit: 'a' * 40, opf: hash, cover: null),
      ], (_) async => opf);
      final texts = Directory('${root.path}/text');
      final saved = CatalogSourceArchive(texts);
      Map<String, Object?> section(String path, String type, String text) => {
        'path': path,
        'blob': 'blob-$path',
        'text': text,
        'attributes': [
          {
            'name': 'epub:type',
            'namespace': 'http://www.idpf.org/2007/ops',
            'value': type,
          },
        ],
      };
      saved.put('author_title', 'a' * 40, {
        'commit': 'a' * 40,
        'reading_order': [
          'title.xhtml',
          'intro.xhtml',
          'z.xhtml',
          'a.xhtml',
          'notes.xhtml',
        ],
        'files': [
          section(
            'a.xhtml',
            'bodymatter',
            'Later chapter, alphabetically first.',
          ),
          section('title.xhtml', 'frontmatter titlepage', 'Wrong title page.'),
          section(
            'intro.xhtml',
            'bodymatter introduction',
            'Wrong introduction.',
          ),
          section('notes.xhtml', 'backmatter endnotes', 'Wrong endnotes.'),
          section(
            'z.xhtml',
            'bodymatter z3998:fiction',
            'First real chapter. ${'x' * 5000}',
          ),
        ],
      });
      final output = Directory('${root.path}/evidence');
      final result = await buildCatalogEvidence(
        'standardebooks',
        metadata,
        texts,
        output,
      );
      expect(result.openings, 1);
      final archive = CatalogSourceArchive(output);
      final data = (await archive.read('author_title'))!['data'];
      expect(data['description'], 'A real synopsis. More.');
      expect(data['metadata']['language'], ['en']);
      expect(data['opening_text'], 'First real chapter. ${'x' * 1980}');
      expect(data['provenance']['text']['path'], 'z.xhtml');
      expect(data['files'], isNull);
      expect(
        (await buildCatalogEvidence(
          'standardebooks',
          metadata,
          texts,
          output,
        )).reused,
        1,
      );
      await archiveStandardEbooksMetadata(metadata, [
        (name: 'author_title', commit: 'b' * 40, opf: hash, cover: null),
      ], (_) async => throw StateError('Unchanged OPF must be reused'));
      await buildCatalogEvidence('standardebooks', metadata, texts, output);
      expect(
        (await archive.read('author_title'))!['data']['opening_text'],
        isNull,
      );
      await archiveStandardEbooksMetadata(
        metadata,
        [],
        (_) async => throw StateError('Empty listing'),
      );
      expect(
        (await buildCatalogEvidence(
          'standardebooks',
          metadata,
          texts,
          output,
        )).works,
        0,
      );
      expect(await archive.read('author_title'), isNull);
    },
  );

  test('successful feeds replace membership and remove obsolete evidence', () async {
    final root = tempDataDirectory();
    final csv = File('${root.path}/feed.csv')
      ..writeAsStringSync(
        'Text#,Type,Title\n7,Text,Seven\n8,Text,Eight\n9,Text,Nine\n',
      );
    final rdf = File('${root.path}/feed.rdf');
    String feed(String body) =>
        '<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
        'xmlns:p="http://www.gutenberg.org/2009/pgterms/">$body</r:RDF>';
    rdf.writeAsStringSync(
      feed(
        '<p:ebook r:about="ebooks/7"><p:marc520>Seven synopsis</p:marc520></p:ebook>'
        '<p:ebook r:about="ebooks/8"><p:marc520>Old eight synopsis</p:marc520></p:ebook>',
      ),
    );
    final metadata = Directory('${root.path}/metadata');
    final texts = Directory('${root.path}/texts')..createSync();
    final output = Directory('${root.path}/evidence');
    await archiveGutenbergMetadata(csv, rdf, metadata);
    await buildCatalogEvidence('gutenberg', metadata, texts, output);
    csv.writeAsStringSync(
      'Text#,Type,Title\n8,Text,Eight\n9,Sound,Nine\n10,Text,Ten\n',
    );
    rdf.writeAsStringSync(
      feed(
        '<p:ebook r:about="ebooks/10"><p:marc520>Ten synopsis</p:marc520></p:ebook>',
      ),
    );
    await archiveGutenbergMetadata(csv, rdf, metadata);
    for (final destination in [output, Directory('${root.path}/fresh')]) {
      await buildCatalogEvidence('gutenberg', metadata, texts, destination);
      final records = await CatalogSourceArchive(
        destination,
      ).records().toList();
      expect(records.map((r) => r['id']).toSet(), {'8', '10'});
      expect(
        records.singleWhere((r) => r['id'] == '8')['data']['description'],
        isNull,
      );
    }
    // A failed refresh must not expose new values under old membership.
    final complete = {
      for (final file in output.listSync().whereType<File>())
        file.path: file.readAsBytesSync(),
    };
    csv.writeAsStringSync('Text#,Type,Title\n8,Sound,Changed\ninvalid\n');
    await expectLater(
      archiveGutenbergMetadata(csv, rdf, metadata),
      throwsFormatException,
    );
    await expectLater(
      buildCatalogEvidence('gutenberg', metadata, texts, output),
      throwsStateError,
    );
    // A successful collection for another source cannot clear this failure.
    await archiveStandardEbooksMetadata(
      metadata,
      [],
      (_) async => throw StateError('Empty listing must not fetch'),
    );
    await expectLater(
      buildCatalogEvidence('gutenberg', metadata, texts, output),
      throwsStateError,
    );
    expect({
      for (final file in output.listSync().whereType<File>())
        file.path: file.readAsBytesSync(),
    }, complete);
    csv.writeAsStringSync('Text#,Type,Title\n8,Text,Eight\n10,Text,Ten\n');
    await archiveGutenbergMetadata(csv, rdf, metadata);
    expect(
      (await buildCatalogEvidence('gutenberg', metadata, texts, output)).works,
      2,
    );
  });

  test('a copied Gutenberg cache must keep both membership manifests', () async {
    final root = tempDataDirectory();
    final csv = File('${root.path}/feed.csv')
      ..writeAsStringSync('Text#,Type,Title\n7,Text,Seven\n8,Text,Eight\n');
    final rdf = File('${root.path}/feed.rdf');
    String feed(String body) =>
        '<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
        'xmlns:p="http://www.gutenberg.org/2009/pgterms/">$body</r:RDF>';
    rdf.writeAsStringSync(
      feed(
        '<p:ebook r:about="ebooks/7"><p:marc520>Synopsis 7</p:marc520></p:ebook><p:ebook r:about="ebooks/8"/>',
      ),
    );
    final metadata = Directory('${root.path}/metadata');
    final texts = Directory('${root.path}/texts')..createSync();
    final output = Directory('${root.path}/evidence');
    await archiveGutenbergMetadata(csv, rdf, metadata);
    rdf.writeAsStringSync(feed('<p:ebook r:about="ebooks/8"/>'));
    await archiveGutenbergMetadata(csv, rdf, metadata);
    await buildCatalogEvidence('gutenberg', metadata, texts, output);
    expect(
      (await CatalogSourceArchive(output).read('7'))!['data']['description'],
      isNull,
    );
    final before = {
      for (final file in output.listSync().whereType<File>())
        file.path: file.readAsBytesSync(),
    };
    for (final part in ['rdf', 'csv']) {
      final manifest = File('${metadata.path}/$part/active.json');
      final contents = manifest.readAsStringSync();
      manifest.deleteSync();
      await expectLater(
        buildCatalogEvidence('gutenberg', metadata, texts, output),
        throwsFormatException,
      );
      expect({
        for (final file in output.listSync().whereType<File>())
          file.path: file.readAsBytesSync(),
      }, before);
      manifest.writeAsStringSync(contents);
    }
    // A genuine pre-manifest snapshot remains supported.
    for (final part in ['csv', 'rdf']) {
      File('${metadata.path}/$part/active.json').deleteSync();
    }
    await buildCatalogEvidence(
      'gutenberg',
      metadata,
      texts,
      Directory('${root.path}/legacy'),
    );
    expect(
      (await CatalogSourceArchive(
        Directory('${root.path}/legacy'),
      ).read('7'))!['data']['description'],
      'Synopsis 7',
    );
  });

  test('missing active CSV or RDF shards never count as delistings', () async {
    for (final missing in ['csv', 'rdf']) {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync('Text#,Type,Title\n7,Text,Seven\n8,Text,Eight\n');
      final rdf = File('${root.path}/feed.rdf')
        ..writeAsStringSync(
          '<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
          'xmlns:p="http://www.gutenberg.org/2009/pgterms/">'
          '<p:ebook r:about="ebooks/7"/><p:ebook r:about="ebooks/8"/></r:RDF>',
        );
      final metadata = Directory('${root.path}/metadata');
      final texts = Directory('${root.path}/texts')..createSync();
      final output = Directory('${root.path}/evidence');
      await archiveGutenbergMetadata(csv, rdf, metadata);
      await buildCatalogEvidence('gutenberg', metadata, texts, output);
      File('${metadata.path}/$missing/007.jsonl').deleteSync();
      await expectLater(
        buildCatalogEvidence('gutenberg', metadata, texts, output),
        throwsFormatException,
      );
      expect(
        (await CatalogSourceArchive(
          output,
        ).records().toList()).map((r) => r['id']).toSet(),
        {'7', '8'},
      );
    }
  });

  test('an incomplete first CSV collection is not a legacy snapshot', () async {
    final root = tempDataDirectory();
    final csv = File('${root.path}/feed.csv')
      ..writeAsStringSync('Text#,Type,Title\n7,Text,Seven\ninvalid\n');
    final rdf = File('${root.path}/feed.rdf')..writeAsStringSync('invalid');
    final metadata = Directory('${root.path}/metadata');
    final texts = Directory('${root.path}/texts')..createSync();
    final output = Directory('${root.path}/evidence');
    await expectLater(
      archiveGutenbergMetadata(csv, rdf, metadata),
      throwsFormatException,
    );
    await expectLater(
      buildCatalogEvidence('gutenberg', metadata, texts, output),
      throwsStateError,
    );
    expect(output.existsSync(), isFalse);
  });

  test(
    'missing Type cannot erase evidence but an all-Sound catalog can',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync('Text#,Type,Title\n7,Text,Seven\n');
      final rdf = File('${root.path}/feed.rdf');
      final metadata = Directory('${root.path}/metadata');
      final texts = Directory('${root.path}/texts')..createSync();
      final output = Directory('${root.path}/evidence');
      final validRdf =
          '<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
          'xmlns:p="http://www.gutenberg.org/2009/pgterms/">'
          '<p:ebook r:about="ebooks/7"/></r:RDF>';
      rdf.writeAsStringSync(validRdf);
      await archiveGutenbergMetadata(csv, rdf, metadata);
      await buildCatalogEvidence('gutenberg', metadata, texts, output);
      csv.writeAsStringSync('Text#,Title\n7,Changed\n');
      await expectLater(
        archiveGutenbergMetadata(csv, rdf, metadata),
        throwsFormatException,
      );
      expect(
        (await buildCatalogEvidence(
          'gutenberg',
          metadata,
          texts,
          output,
        )).works,
        1,
      );
      // Older caches also require Type; they cannot silently become all-Sound.
      final legacy = Directory('${root.path}/legacy');
      CatalogSourceArchive(Directory('${legacy.path}/csv')).put('7', 'old', {
        'fields': {'Text#': '7', 'Title': 'Seven'},
      });
      await expectLater(
        buildCatalogEvidence('gutenberg', legacy, texts, output),
        throwsFormatException,
      );
      expect(
        (await CatalogSourceArchive(
          output,
        ).read('7'))!['data']['metadata']['Title'],
        'Seven',
      );
      csv.writeAsStringSync('Text#,Type,Title\n7,Sound,Seven\n');
      await archiveGutenbergMetadata(csv, rdf, metadata);
      expect(
        (await buildCatalogEvidence(
          'gutenberg',
          metadata,
          texts,
          output,
        )).works,
        0,
      );
      expect(await CatalogSourceArchive(output).read('7'), isNull);
    },
  );

  test(
    'an RDF failure blocks projection until the whole collection recovers',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync('Text#,Type,Title\n7,Text,Seven\n');
      final rdf = File('${root.path}/feed.rdf')..writeAsStringSync('invalid');
      final metadata = Directory('${root.path}/metadata');
      final texts = Directory('${root.path}/texts')..createSync();
      await expectLater(
        archiveGutenbergMetadata(csv, rdf, metadata),
        throwsFormatException,
      );
      await expectLater(
        buildCatalogEvidence(
          'gutenberg',
          metadata,
          texts,
          Directory('${root.path}/evidence'),
        ),
        throwsStateError,
      );
    },
  );

  test(
    'physical source directories and input files cannot resolve into output',
    () async {
      final root = tempDataDirectory();
      final metadata = Directory('${root.path}/metadata')..createSync();
      final physical = Directory('${root.path}/physical');
      CatalogSourceArchive(physical).put('7', 'source', {
        'fields': {'Text#': '7', 'Type': 'Text', 'Title': 'Seven'},
      });
      Link('${metadata.path}/csv').createSync(physical.path);
      final input = File('${physical.path}/007.jsonl');
      final before = input.readAsBytesSync();
      final texts = Directory('${root.path}/texts')..createSync();
      await expectLater(
        buildCatalogEvidence('gutenberg', metadata, texts, physical),
        throwsArgumentError,
      );
      expect(input.readAsBytesSync(), before);
      // The same hazard can hide behind an individual source-file link.
      Link('${metadata.path}/csv').deleteSync();
      Directory('${metadata.path}/csv').createSync();
      Link('${metadata.path}/csv/007.jsonl').createSync(input.path);
      await expectLater(
        buildCatalogEvidence('gutenberg', metadata, texts, physical),
        throwsArgumentError,
      );
      expect(input.readAsBytesSync(), before);
    },
    skip: Platform.isWindows,
  );

  test('an identical export rejects corrupt complete output records', () async {
    final root = tempDataDirectory();
    final source = Directory('${root.path}/source')..createSync();
    File('${source.path}/007.jsonl').writeAsStringSync(
      '${jsonEncode({'card': 'https://www.aozora.gr.jp/cards/000001/card7.html', 'xhtml': 'https://www.aozora.gr.jp/cards/000001/files/7.html', 'fields': [], 'text': 'Opening.'})}\n',
    );
    final output = Directory('${root.path}/evidence');
    await buildCatalogEvidence('aozora', source, source, output);
    final shard = File('${output.path}/007.jsonl');
    shard.writeAsStringSync(
      '${shard.readAsStringSync().trimRight().replaceFirst(RegExp(r'"data":.*'), '"data":}')}\n',
    );
    await expectLater(
      buildCatalogEvidence('aozora', source, source, output),
      throwsFormatException,
    );
  });

  test(
    'output aliases never change saved inputs or predictable temporary targets',
    () async {
      final root = tempDataDirectory();
      final source = Directory('${root.path}/source')..createSync();
      File('${source.path}/007.jsonl').writeAsStringSync(
        '${jsonEncode({'card': 'https://www.aozora.gr.jp/cards/000001/card7.html', 'xhtml': 'https://www.aozora.gr.jp/cards/000001/files/7.html', 'fields': [], 'text': 'A useful opening.'})}\n',
      );
      final saved = Directory('${root.path}/saved');
      CatalogSourceArchive(
        saved,
      ).put('7', 'original', {'text': 'Preserve this.'});
      final input = File('${saved.path}/007.jsonl');
      input.writeAsBytesSync([123, 34, 0xe3], mode: FileMode.append);
      final before = input.readAsBytesSync();
      for (final alias in ['symlink', 'hardlink', 'temporary']) {
        final output = Directory('${root.path}/$alias')..createSync();
        final path =
            '${output.path}/007.jsonl${alias == 'temporary' ? '.new' : ''}';
        if (alias == 'hardlink') {
          expect(Process.runSync('ln', [input.path, path]).exitCode, 0);
        } else {
          Link(path).createSync(input.path);
        }
        await buildCatalogEvidence('aozora', source, saved, output);
        expect(input.readAsBytesSync(), before, reason: alias);
        expect(
          (await CatalogSourceArchive(
            output,
          ).read('7'))!['data']['opening_text'],
          'A useful opening.',
        );
      }
    },
    skip: Platform.isWindows,
  );
}
