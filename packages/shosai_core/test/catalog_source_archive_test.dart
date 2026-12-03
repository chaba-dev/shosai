import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../tool/archive_catalog_sources.dart';
import '../tool/backfill_catalog_text.dart';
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
      expect(first['children'], [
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
 <meta property="future:field">Retained</meta></metadata><manifest/><spine/>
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
      final metadata = data['metadata']['children'][0]['children'] as List;
      expect(metadata[1]['children'][0]['name'], 'p');
      expect(metadata[1]['children'][0]['children'][0], 'One ');
      expect(metadata[2]['children'], ['Retained']);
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
    'resume preserves complete answers after a partial append and sorts replacements',
    () async {
      final root = tempDataDirectory();
      var archive = CatalogSourceArchive(root);
      await archive.open();
      archive.put('1007', 'old', {'text': 'old'});
      archive.put('7', 'first', {'text': 'kept'});
      final shard = File('${root.path}/007.jsonl');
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
    'Gutenberg text keeps complete text and resumes despite RDF blank-node changes',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync('Text#,Type\n7,Text\n1007,Text\n8,Sound\n');
      final rdf = File('${root.path}/feed.rdf');
      String feed(String node) =>
          '''
<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
 xmlns:p="http://www.gutenberg.org/2009/pgterms/" xmlns:d="http://purl.org/dc/terms/">
 <p:ebook r:about="ebooks/7">
 <d:hasFormat><p:file r:about="https://www.gutenberg.org/files/7/7-h.htm">
  <d:format><r:Description><r:value>text/html</r:value></r:Description></d:format>
 </p:file></d:hasFormat>
 <d:hasFormat><p:file r:about="https://www.gutenberg.org/ebooks/7.txt.utf-8">
  <d:extent>30</d:extent><d:modified>2026-01-01</d:modified>
  <d:format><r:Description r:nodeID="$node"><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
 </p:file></d:hasFormat></p:ebook>
 <p:ebook r:about="ebooks/1007">
 <d:hasFormat><p:file r:about="https://www.gutenberg.org/files/1007/1007.txt">
  <d:format><r:Description><r:value>text/plain; charset=iso-8859-1</r:value></r:Description></d:format>
 </p:file></d:hasFormat></p:ebook>
</r:RDF>''';
      rdf.writeAsStringSync(feed('before'));
      final metadata = Directory('${root.path}/metadata');
      await archiveGutenbergMetadata(csv, rdf, metadata);
      final output = Directory('${root.path}/text');
      final work = Directory('${root.path}/work');
      final result = await backfillGutenbergText(metadata, work, output, (
        module,
        paths,
        destination,
      ) async {
        for (final path in paths) {
          final file = File('${destination.path}/$path')
            ..parent.createSync(recursive: true);
          if (module == 'gutenberg-epub') {
            expect(path, '7/pg7.txt');
            file.writeAsStringSync('Header\r\n\r\n日本語\r\n\r\nLicense footer');
          } else {
            expect(path, '1/0/0/1007/1007.txt');
            file.writeAsBytesSync(latin1.encode('Café'));
          }
        }
      });
      expect(result, (
        kept: 2,
        reused: 0,
        missing: 0,
        unsupported: 0,
        failed: 0,
      ));
      final archive = CatalogSourceArchive(output);
      await archive.open();
      expect(
        (await archive.read('7'))!['data']['text'],
        'Header\n\n日本語\n\nLicense footer',
      );
      expect((await archive.read('1007'))!['data']['text'], 'Café');
      expect(work.listSync(recursive: true).whereType<File>(), isEmpty);
      rdf.writeAsStringSync(feed('changed-node-id'));
      await archiveGutenbergMetadata(csv, rdf, metadata);
      expect(
        await backfillGutenbergText(
          metadata,
          work,
          output,
          (_, _, _) async => throw StateError('Must work offline'),
        ),
        (kept: 0, reused: 2, missing: 0, unsupported: 0, failed: 0),
      );
    },
  );

  test(
    'Gutenberg text reports missing, unsupported, and corrupt texts without caching them',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync('Text#,Type\n1,Text\n2,Text\n3,Text\n4,Text\n');
      final rdf = File('${root.path}/feed.rdf')
        ..writeAsStringSync('''
<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
 xmlns:p="http://www.gutenberg.org/2009/pgterms/" xmlns:d="http://purl.org/dc/terms/">
 <p:ebook r:about="ebooks/1"><d:hasFormat><p:file r:about="https://www.gutenberg.org/files/1/1.txt">
 <d:format><r:Description><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
 </p:file></d:hasFormat></p:ebook>
 <p:ebook r:about="ebooks/2"><d:hasFormat><p:file r:about="https://www.gutenberg.org/files/2/2.txt">
 <d:format><r:Description><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
 </p:file></d:hasFormat></p:ebook>
 <p:ebook r:about="ebooks/3"><d:hasFormat><p:file r:about="https://www.gutenberg.org/files/3/3.txt">
 <d:format><r:Description><r:value>text/plain; charset=unknown</r:value></r:Description></d:format>
 </p:file></d:hasFormat></p:ebook>
</r:RDF>''');
      final metadata = Directory('${root.path}/metadata');
      await archiveGutenbergMetadata(csv, rdf, metadata);
      final output = Directory('${root.path}/text');
      expect(
        await backfillGutenbergText(
          metadata,
          Directory('${root.path}/work'),
          output,
          (_, paths, destination) async {
            expect(paths, contains('0/1/1.txt'));
            final bad = File('${destination.path}/0/1/1.txt')
              ..parent.createSync(recursive: true);
            bad.writeAsBytesSync([0xff]);
          },
        ),
        (kept: 0, reused: 0, missing: 2, unsupported: 1, failed: 1),
      );
      final archive = CatalogSourceArchive(output);
      await archive.open();
      expect(archive.length, 0);
    },
  );

  test(
    'rsync retries transient failures serially and preserves partials',
    () async {
      final root = tempDataDirectory();
      final partial = File('${root.path}/.rsync-partial/book.txt')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('retained prefix');
      final delays = <Duration>[];
      var attempts = 0;
      var running = false;
      await syncGutenbergFiles(
        'gutenberg-epub',
        ['7/pg7.txt'],
        root,
        startProcess: (executable, arguments) async {
          expect(running, isFalse, reason: 'Only one transfer may be active');
          expect(executable, 'rsync');
          expect(
            arguments,
            containsAll([
              '--partial',
              '--partial-dir=.rsync-partial',
              '--contimeout=30',
              '--timeout=120',
            ]),
          );
          expect(partial.readAsStringSync(), 'retained prefix');
          final code = [10, 12, 30, 35, 0][attempts++];
          running = true;
          final process = await Process.start('sh', ['-c', 'exit $code']);
          process.exitCode.then((_) => running = false);
          return process;
        },
        wait: (delay) async => delays.add(delay),
      );
      expect(attempts, 5);
      expect(delays.map((d) => d.inMinutes), [1, 2, 4, 8]);
      expect(partial.readAsStringSync(), 'retained prefix');
    },
  );

  test(
    'rsync bounds retries and does not retry missing files or refusals',
    () async {
      for (final code in [12, 5, 11, 23, 24]) {
        final root = tempDataDirectory();
        var attempts = 0;
        final delays = <Duration>[];
        final transfer = syncGutenbergFiles(
          'gutenberg-epub',
          ['7/pg7.txt'],
          root,
          startProcess: (_, _) async {
            attempts++;
            return Process.start('sh', ['-c', 'exit $code']);
          },
          wait: (delay) async => delays.add(delay),
        );
        if (code == 23 || code == 24) {
          await transfer;
        } else {
          await expectLater(
            transfer,
            throwsA(
              isA<ProcessException>().having((e) => e.errorCode, 'code', code),
            ),
          );
        }
        expect(attempts, code == 12 ? 5 : 1);
        expect(delays.length, code == 12 ? 4 : 0);
      }
    },
  );

  test(
    'Gutenberg text checkpoints serial batches of at most 100 works',
    () async {
      final root = tempDataDirectory();
      final csv = File('${root.path}/feed.csv')
        ..writeAsStringSync(
          'Text#,Type\n${[for (var i = 1; i <= 201; i++) '$i,Text'].join('\n')}\n',
        );
      final rdf = File('${root.path}/feed.rdf')
        ..writeAsStringSync('''
<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
 xmlns:p="http://www.gutenberg.org/2009/pgterms/" xmlns:d="http://purl.org/dc/terms/">
${[for (var i = 1; i <= 201; i++) '''
<p:ebook r:about="ebooks/$i"><d:hasFormat><p:file r:about="https://www.gutenberg.org/ebooks/$i.txt.utf-8">
<d:format><r:Description><r:value>text/plain; charset=utf-8</r:value></r:Description></d:format>
</p:file></d:hasFormat></p:ebook>'''].join()}
</r:RDF>''');
      final metadata = Directory('${root.path}/metadata');
      final output = Directory('${root.path}/text');
      await archiveGutenbergMetadata(csv, rdf, metadata);
      var active = false;
      final result = await backfillGutenbergText(
        metadata,
        Directory('${root.path}/work'),
        output,
        (_, paths, destination) async {
          expect(active, isFalse);
          expect(paths.length, lessThanOrEqualTo(100));
          active = true;
          await Future<void>.delayed(Duration.zero);
          for (final path in paths) {
            File('${destination.path}/$path')
              ..parent.createSync(recursive: true)
              ..writeAsStringSync('Full text for $path');
          }
          active = false;
        },
      );
      expect(result, (
        kept: 201,
        reused: 0,
        missing: 0,
        unsupported: 0,
        failed: 0,
      ));
      final archive = CatalogSourceArchive(output);
      await archive.open();
      expect(archive.length, 201);
      expect(
        (await archive.read('201'))!['data']['text'],
        'Full text for 201/pg201.txt',
      );
    },
  );

  test(
    'Standard Ebooks text preserves spine order, notes, and unchanged blobs',
    () async {
      final root = tempDataDirectory();
      final opf = Uint8List.fromList(
        utf8.encode(
          '''
<package xmlns="http://www.idpf.org/2007/opf"><manifest>
 <item id="first" href="text/z.xhtml" media-type="application/xhtml+xml"/>
 <item id="second" href="text/a.xhtml" media-type="application/xhtml+xml"/>
 <item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
</manifest><spine><itemref idref="first"/><itemref idref="second"/></spine></package>''',
        ),
      );
      final repo = (
        name: 'author_book',
        commit: 'a' * 40,
        opf: _blob(opf),
        cover: null as String?,
      );
      await archiveStandardEbooksMetadata(root, [repo], (_) async => opf);
      final files = <String, Uint8List>{
        for (final name in ['z', 'a', 'notes'])
          'src/epub/text/$name.xhtml': Uint8List.fromList(
            utf8.encode(
              '<html xmlns="http://www.w3.org/1999/xhtml"><body><section><h2 id="$name">$name</h2>'
              '<p>日本語 &amp; text.</p><p>First verse<br/>Second verse</p>'
              '<pre>One\n  Two</pre></section></body></html>',
            ),
          ),
      };
      Future<Uint8List> fetch(Uri uri) async {
        if (uri.host == 'api.github.com') {
          return Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'truncated': false,
                'tree': [
                  for (final entry in files.entries)
                    {
                      'type': 'blob',
                      'path': entry.key,
                      'sha': _blob(entry.value),
                    },
                ],
              }),
            ),
          );
        }
        return files[uri.path.split('/').skip(4).join('/')] ??
            (throw StateError('$uri'));
      }

      final output = Directory('${root.path}/text');
      expect(await backfillStandardEbooksText(root, output, fetch), 1);
      final archive = CatalogSourceArchive(output);
      await archive.open();
      final data = (await archive.read(repo.name))!['data'];
      expect(data['reading_order'], [
        'src/epub/text/z.xhtml',
        'src/epub/text/a.xhtml',
      ]);
      expect((data['files'] as List).map((f) => f['text']), [
        'a\n\n日本語 & text.\n\nFirst verse\nSecond verse\n\nOne\n  Two',
        'notes\n\n日本語 & text.\n\nFirst verse\nSecond verse\n\nOne\n  Two',
        'z\n\n日本語 & text.\n\nFirst verse\nSecond verse\n\nOne\n  Two',
      ]);
      expect(
        await backfillStandardEbooksText(
          root,
          output,
          (_) async => throw StateError('offline'),
        ),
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
      await backfillStandardEbooksText(
        root,
        output,
        (uri) => uri.host == 'api.github.com'
            ? fetch(uri)
            : throw StateError('unchanged blob fetched'),
      );
      expect((await archive.read(repo.name))!['data']['commit'], 'b' * 40);
      files['src/epub/text/z.xhtml'] = Uint8List.fromList(
        utf8.encode('<html><body>new text</body></html>'),
      );
      await archiveStandardEbooksMetadata(root, [
        (name: repo.name, commit: 'c' * 40, opf: repo.opf, cover: repo.cover),
      ], (_) async => throw StateError('same OPF'));
      await expectLater(
        backfillStandardEbooksText(
          root,
          output,
          (uri) => uri.host == 'api.github.com'
              ? fetch(uri)
              : Future.value(Uint8List.fromList([0])),
        ),
        throwsFormatException,
      );
      expect((await archive.read(repo.name))!['data']['commit'], 'b' * 40);
    },
  );
}
