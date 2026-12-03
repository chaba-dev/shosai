import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../tool/archive_catalog_sources.dart';
import '../tool/catalog_evidence.dart';
import '../tool/catalog_source_archive.dart';
import 'support/temp_store.dart';

String _blob(List<int> bytes) => sha1.convert([
  ...utf8.encode('blob ${bytes.length}\u0000'),
  ...bytes,
]).toString();

void main() {
  test(
    'Gutenberg source retains unknown CSV and nested/repeated RDF fields',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync(
          'Text#,Type,Title,Extra\n1007,Text,Title,"A, B"\n7,Sound,Audio,音声\n',
        );
      final rdf = File('${root.path}/feed.rdf')
        ..writeAsStringSync('''
<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
 xmlns:p="http://www.gutenberg.org/2009/pgterms/" xmlns:x="urn:future">
 <p:ebook r:about="ebooks/1007"><x:new flag="yes">前 <x:part>中</x:part> 後</x:new>
 <x:new>Second</x:new></p:ebook>
 <p:ebook r:about="ebooks/7"><x:other>Audio metadata too</x:other></p:ebook>
</r:RDF>''');
      final output = Directory('${root.path}/sources');
      expect(await archiveGutenbergMetadata(csv, rdf, output), (
        csv: 2,
        rdf: 2,
      ));
      final archive = CatalogSourceArchive(Directory('${output.path}/rdf'));
      await archive.open();
      final first = (await archive.read('1007'))!['data']['metadata'];
      expect((first['children'] as List).whereType<Map>(), [
        {
          'name': 'x:new',
          'namespace': 'urn:future',
          'attributes': [
            {'name': 'flag', 'namespace': null, 'value': 'yes'},
          ],
          'children': [
            '前 ',
            {
              'name': 'x:part',
              'namespace': 'urn:future',
              'attributes': [],
              'children': ['中'],
            },
            ' 後',
          ],
        },
        {
          'name': 'x:new',
          'namespace': 'urn:future',
          'attributes': [],
          'children': ['Second'],
        },
      ]);
      final csvArchive = CatalogSourceArchive(Directory('${output.path}/csv'));
      await csvArchive.open();
      expect(
        (await csvArchive.read('1007'))!['data']['fields']['Extra'],
        'A, B',
      );
      expect((await csvArchive.read('7'))!['data']['fields']['Extra'], '音声');
      final files = output.listSync(recursive: true).whereType<File>().toList();
      final before = {for (final f in files) f.path: f.readAsStringSync()};
      await archiveGutenbergMetadata(csv, rdf, output);
      expect({for (final f in files) f.path: f.readAsStringSync()}, before);
    },
  );

  test(
    'Standard Ebooks metadata resumes without fetching unchanged OPFs',
    () async {
      final root = tempDataDirectory();
      final bytes = Uint8List.fromList(
        utf8.encode('''
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
 <metadata><dc:title>Title</dc:title><dc:description>&lt;p&gt;One &lt;i&gt;two&lt;/i&gt;.&lt;/p&gt;</dc:description>
 <meta property="future:field">Retained</meta>
 <dc:description>2 &lt; 3</dc:description>
 <dc:description>&lt;i&gt;First&lt;/i&gt;
&lt;i&gt;second&lt;/i&gt;</dc:description></metadata><manifest/><spine/>
</package>'''),
      );
      final repo = (
        name: 'author_title',
        commit: 'a' * 40,
        opf: _blob(bytes),
        cover: null as String?,
      );
      expect(
        await archiveStandardEbooksMetadata(root, [repo], (_) async => bytes),
        1,
      );
      final archive = CatalogSourceArchive(Directory('${root.path}/metadata'));
      await archive.open();
      final data = (await archive.read(repo.name))!['data'];
      final container = (data['metadata']['children'] as List)
          .whereType<Map>()
          .first;
      final metadata = (container['children'] as List)
          .whereType<Map>()
          .toList();
      expect(metadata[1]['children'][0]['name'], 'p');
      expect(metadata[1]['children'][0]['children'][0], 'One ');
      expect(metadata[2]['children'], ['Retained']);
      expect(metadata[3]['children'], ['2 < 3']);
      expect(metadata[4]['children'][1], '\n');
      expect(
        await archiveStandardEbooksMetadata(root, [
          repo,
        ], (_) async => throw StateError('offline')),
        1,
      );
      final next = (
        name: repo.name,
        commit: 'b' * 40,
        opf: repo.opf,
        cover: repo.cover,
      );
      await archiveStandardEbooksMetadata(root, [
        next,
      ], (_) async => throw StateError('same OPF'));
      expect((await archive.read(repo.name))!['data']['commit'], 'b' * 40);
      final changed = (
        name: repo.name,
        commit: 'c' * 40,
        opf: 'd' * 40,
        cover: repo.cover,
      );
      await expectLater(
        archiveStandardEbooksMetadata(root, [changed], (_) async => bytes),
        throwsFormatException,
      );
      expect((await archive.read(repo.name))!['data']['commit'], 'b' * 40);
    },
  );

  test(
    'a partial Standard Ebooks refresh blocks evidence until collection recovers',
    () async {
      final root = tempDataDirectory();
      final source = Directory('${root.path}/source');
      final saved = Directory('${root.path}/text')..createSync();
      final output = Directory('${root.path}/evidence');
      final bytes = Uint8List.fromList(
        utf8.encode('<package><metadata/><manifest/><spine/></package>'),
      );
      final repo = (
        name: 'author_title',
        commit: 'a' * 40,
        opf: _blob(bytes),
        cover: null as String?,
      );
      await archiveStandardEbooksMetadata(source, [repo], (_) async => bytes);
      await buildCatalogEvidence('standardebooks', source, saved, output);
      final next = (
        name: repo.name,
        commit: 'b' * 40,
        opf: repo.opf,
        cover: repo.cover,
      );
      await expectLater(
        archiveStandardEbooksMetadata(source, [
          next,
          (name: 'other_book', commit: 'c' * 40, opf: 'd' * 40, cover: null),
        ], (_) async => throw StateError('Unavailable')),
        throwsStateError,
      );
      await expectLater(
        buildCatalogEvidence('standardebooks', source, saved, output),
        throwsStateError,
      );
      expect(
        (await CatalogSourceArchive(
          output,
        ).read(repo.name))!['data']['provenance']['commit'],
        repo.commit,
      );
      await archiveStandardEbooksMetadata(source, [
        next,
      ], (_) async => throw StateError('Unchanged OPF'));
      await buildCatalogEvidence('standardebooks', source, saved, output);
      expect(
        (await CatalogSourceArchive(
          output,
        ).read(repo.name))!['data']['provenance']['commit'],
        next.commit,
      );
    },
  );

  test(
    'explicit metadata collection repairs legacy OPF descriptions even when the blob is unchanged',
    () async {
      final bytes = Uint8List.fromList(
        utf8.encode('''
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
<metadata><dc:description>&lt;i&gt;First&lt;/i&gt;
&lt;i&gt;second&lt;/i&gt;</dc:description></metadata><manifest/><spine/>
</package>'''),
      );
      for (final previousCommit in ['a', 'b']) {
        final root = tempDataDirectory();
        final source = Directory('${root.path}/source');
        final saved = Directory('${root.path}/text')..createSync();
        final output = Directory('${root.path}/evidence');
        final repo = (
          name: 'author_title',
          commit: 'b' * 40,
          opf: _blob(bytes),
          cover: null as String?,
        );
        final archive = CatalogSourceArchive(
          Directory('${source.path}/metadata'),
        );
        archive.put(repo.name, '${previousCommit * 40}:${repo.opf}', {
          'commit': previousCommit * 40,
          'opf_blob': repo.opf,
          'metadata': {
            'name': 'package',
            'namespace': 'http://www.idpf.org/2007/opf',
            'attributes': [],
            'children': [
              {
                'name': 'metadata',
                'namespace': 'http://www.idpf.org/2007/opf',
                'attributes': [],
                'children': [
                  {
                    'name': 'dc:description',
                    'namespace': 'http://purl.org/dc/elements/1.1/',
                    'attributes': [],
                    'children': ['Firstsecond'],
                  },
                ],
              },
            ],
          },
        });
        await buildCatalogEvidence('standardebooks', source, saved, output);
        expect(
          (await CatalogSourceArchive(
            output,
          ).read(repo.name))!['data']['description'],
          'Firstsecond',
        );
        await archiveStandardEbooksMetadata(source, [repo], (_) async => bytes);
        await buildCatalogEvidence('standardebooks', source, saved, output);
        expect(
          (await CatalogSourceArchive(
            output,
          ).read(repo.name))!['data']['description'],
          'First second',
        );
        await archiveStandardEbooksMetadata(
          source,
          [repo],
          (_) async =>
              throw StateError('Unchanged modern metadata should stay offline'),
        );
      }
    },
  );

  test(
    'resume preserves complete answers after a partial append and sorts replacements',
    () async {
      final root = tempDataDirectory();
      var archive = CatalogSourceArchive(root);
      await archive.open();
      archive.put('7', 'first', {'text': 'kept'});
      archive.put('1007', 'old', {'text': 'old'});
      final shard = File('${root.path}/007.jsonl');
      archive = CatalogSourceArchive(root);
      await archive.open();
      await archive.compact();
      expect((await archive.records().toList()).map((r) => r['id']), [
        '1007',
        '7',
      ]);
      shard.writeAsBytesSync([123, 34, 0xe3], mode: FileMode.append);
      archive = CatalogSourceArchive(root);
      await archive.open();
      expect((await archive.read('7'))!['data'], {'text': 'kept'});
      archive.put('1007', 'new', {'text': 'replacement'});
      await archive.compact();
      final records = await archive.records().toList();
      expect(records.map((r) => r['id']), ['1007', '7']);
      expect(records.map((r) => r['data']['text']), ['replacement', 'kept']);
      expect(archive.length, 2);
    },
  );

  test(
    'read-only cache reads ignore unfinished tails but reject bad commits',
    () async {
      final root = tempDataDirectory();
      final saved = CatalogSourceArchive(root);
      saved.put('7', 'revision', {'text': 'Complete'});
      final shard = File('${root.path}/007.jsonl');
      shard.writeAsBytesSync([123, 34, 0xe3], mode: FileMode.append);
      final original = shard.readAsBytesSync();
      final reader = CatalogSourceArchive(root);
      expect((await reader.records().toList()).single['id'], '7');
      expect((await reader.read('7'))!['data']['text'], 'Complete');
      expect(shard.readAsBytesSync(), original);
      shard.writeAsStringSync('not-json\n', mode: FileMode.write);
      await expectLater(reader.records().toList(), throwsFormatException);
    },
  );
}
