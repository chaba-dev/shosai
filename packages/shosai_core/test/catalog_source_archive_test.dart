import 'dart:async';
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
    'process death releases the lock but not the failed collection marker',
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
      final script = File('${root.path}/collect.dart')
        ..writeAsStringSync('''
import 'dart:io';
import 'dart:typed_data';
import '${Directory.current.uri.resolve('tool/archive_catalog_sources.dart')}';
Future<void> main(List<String> args) async {
  await archiveStandardEbooksMetadata(Directory(args.single), [
    (name: 'pending_book', commit: 'b' * 40, opf: 'c' * 40, cover: null),
  ], (_) async {
    stdout.writeln('collecting');
    await stdin.drain<void>();
    return Uint8List(0);
  });
}
''');
      final process = await Process.start(Platform.resolvedExecutable, [
        '--packages=${File('.dart_tool/package_config.json').absolute.path}',
        script.path,
        source.path,
      ]);
      final errors = process.stderr.transform(utf8.decoder).join();
      try {
        expect(
          await process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first,
          'collecting',
        );
        await expectLater(
          archiveStandardEbooksMetadata(source, [repo], (_) async => bytes),
          throwsA(isA<FileSystemException>()),
        );
        await expectLater(
          buildCatalogEvidence('standardebooks', source, saved, output),
          throwsA(isA<FileSystemException>()),
        );
        expect(process.kill(ProcessSignal.sigkill), isTrue);
        expect(await process.exitCode, isNot(0));
        await expectLater(
          buildCatalogEvidence('standardebooks', source, saved, output),
          throwsStateError,
        );
        await archiveStandardEbooksMetadata(source, [
          repo,
        ], (_) async => throw StateError('Unchanged metadata must not fetch'));
        expect(
          (await buildCatalogEvidence(
            'standardebooks',
            source,
            saved,
            output,
          )).works,
          1,
        );
      } finally {
        process.kill();
        await process.exitCode;
        expect(await errors, isEmpty);
      }
    },
    skip: Platform.isWindows,
  );

  test(
    'overlapping collectors and readers cannot expose an uncommitted revision',
    () async {
      final root = tempDataDirectory();
      final source = Directory('${root.path}/source');
      final saved = Directory('${root.path}/text')..createSync();
      final output = Directory('${root.path}/evidence');
      final a = Uint8List.fromList(
        utf8.encode('<package><metadata/><manifest/><spine/></package>'),
      );
      final b = Uint8List.fromList(
        utf8.encode(
          '<package><metadata>New</metadata><manifest/><spine/></package>',
        ),
      );
      final repo = (
        name: 'author_title',
        commit: 'a' * 40,
        opf: _blob(a),
        cover: null as String?,
      );
      await archiveStandardEbooksMetadata(source, [repo], (_) async => a);
      await buildCatalogEvidence('standardebooks', source, saved, output);
      final fetching = Completer<void>();
      final resume = Completer<void>();
      final pending = archiveStandardEbooksMetadata(
        source,
        [
          (name: repo.name, commit: 'b' * 40, opf: _blob(b), cover: null),
          (
            name: 'unavailable_book',
            commit: 'c' * 40,
            opf: 'd' * 40,
            cover: null,
          ),
        ],
        (uri) async {
          if (!uri.path.contains(repo.name)) throw StateError('Unavailable');
          fetching.complete();
          await resume.future;
          return b;
        },
      );
      final failed = expectLater(pending, throwsStateError);
      await fetching.future;
      try {
        await expectLater(
          archiveStandardEbooksMetadata(source, [repo], (_) async => a),
          throwsStateError,
        );
        await expectLater(
          buildCatalogEvidence('standardebooks', source, saved, output),
          throwsStateError,
        );
      } finally {
        resume.complete();
        await failed;
      }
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
      await archiveStandardEbooksMetadata(source, [repo], (_) async => a);
      await buildCatalogEvidence('standardebooks', source, saved, output);
      expect(
        (await CatalogSourceArchive(
          output,
        ).read(repo.name))!['data']['provenance']['commit'],
        repo.commit,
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
        // A pre-locking failure marker has no trustworthy source owner.
        File('${source.path}/in-progress').writeAsStringSync('metadata\n');
        await expectLater(
          buildCatalogEvidence('standardebooks', source, saved, output),
          throwsStateError,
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
