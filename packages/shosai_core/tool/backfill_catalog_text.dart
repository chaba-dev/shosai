import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'archive_catalog_sources.dart'
    show SourceFetch, sourceRequest, verifySourceBlob;
import 'catalog_source_archive.dart';

const _pg = 'http://www.gutenberg.org/2009/pgterms/';
const _dc = 'http://purl.org/dc/terms/';
const _rdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';

Future<void> main(List<String> args) async {
  try {
    if (args.length == 4 && args[0] == 'gutenberg') {
      final result = await backfillGutenbergText(
        Directory(args[1]),
        Directory(args[2]),
        Directory(args[3]),
        syncGutenbergFiles,
      );
      stdout.writeln('Gutenberg text: $result');
      if (result.missing + result.unsupported + result.failed > 0) exitCode = 2;
    } else if (args.length == 3 && args[0] == 'standardebooks') {
      final token = Platform.environment['GITHUB_TOKEN'] ?? '';
      if (token.isEmpty) {
        throw const FormatException('GITHUB_TOKEN is required');
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 30);
      try {
        final count = await backfillStandardEbooksText(
          Directory(args[1]),
          Directory(args[2]),
          (uri) => sourceRequest(client, uri, token: token),
        );
        stdout.writeln('Kept the text of $count Standard Ebooks repositories.');
      } finally {
        client.close(force: true);
      }
    } else {
      stderr.writeln(
        'Usage: dart run tool/backfill_catalog_text.dart\n'
        '  gutenberg <metadata-directory> <owned-mirror-work-directory> <text-directory>\n'
        '  standardebooks <metadata-directory> <text-directory>',
      );
      exitCode = 64;
    }
  } on Object catch (error) {
    stderr.writeln('Text backfill failed: $error');
    exitCode = 1;
  }
}

Iterable<Map<String, dynamic>> _elements(
  Map node,
  String name, [
  String? namespace,
]) => (node['children'] as List).whereType<Map<String, dynamic>>().where(
  (child) =>
      (child['name'] as String).split(':').last == name &&
      (namespace == null || child['namespace'] == namespace),
);

String? _attribute(Map node, String name, [String? namespace]) =>
    (node['attributes'] as List)
        .whereType<Map>()
        .where(
          (a) => namespace == null
              ? a['name'] == name
              : (a['name'] as String).split(':').last == name &&
                    a['namespace'] == namespace,
        )
        .map((a) => a['value'] as String)
        .firstOrNull;

String _text(Map node) => (node['children'] as List)
    .map((child) => child is Map ? _text(child) : child as String)
    .join();

typedef GutenbergTextFile = ({
  String id,
  String module,
  String path,
  String mime,
  String url,
  String input,
  int size,
});

/// Pick one full text per upstream ebook, preferring UTF-8 plain text. The
/// complete RDF remains archived, including alternatives and rights data.
GutenbergTextFile? gutenbergTextFile(String id, Map metadata) {
  final choices = <GutenbergTextFile>[];
  for (final format in _elements(metadata, 'hasFormat', _dc)) {
    for (final file in _elements(format, 'file', _pg)) {
      final url = Uri.tryParse(_attribute(file, 'about', _rdf) ?? '');
      final mime =
          _elements(
            file,
            'format',
            _dc,
          ).map(_text).map((s) => s.trim()).firstOrNull ??
          '';
      if (url == null ||
          url.host != 'www.gutenberg.org' ||
          url.userInfo.isNotEmpty ||
          url.hasQuery ||
          url.hasFragment ||
          url.hasPort ||
          url.scheme != 'https' ||
          !(mime.startsWith('text/plain') || mime.startsWith('text/html'))) {
        continue;
      }
      final String module;
      final String path;
      if (url.path.startsWith('/files/$id/')) {
        module = 'gutenberg';
        final prefix = id.length == 1
            ? '0'
            : id.substring(0, id.length - 1).split('').join('/');
        path = '$prefix/$id/${url.path.substring('/files/$id/'.length)}';
      } else if (url.path == '/ebooks/$id.txt.utf-8') {
        module = 'gutenberg-epub';
        path = '$id/pg$id.txt';
      } else if (url.path.startsWith('/cache/epub/$id/')) {
        module = 'gutenberg-epub';
        path = url.path.substring('/cache/epub/'.length);
      } else {
        continue;
      }
      if (path.split('/').any((part) => part == '..' || part.isEmpty) ||
          path.contains('\\') ||
          path.contains('\n') ||
          path.contains('\r') ||
          !['.txt', '.htm', '.html'].any(path.toLowerCase().endsWith)) {
        continue;
      }
      final charset = RegExp(
        r'charset\s*=\s*([^;\s]+)',
        caseSensitive: false,
      ).firstMatch(mime)?[1]?.toLowerCase();
      if (charset != null &&
          !['utf-8', 'us-ascii', 'iso-8859-1'].contains(charset)) {
        continue;
      }
      final size =
          int.tryParse(
            _elements(file, 'extent', _dc).map(_text).firstOrNull ?? '',
          ) ??
          0;
      final modified = _elements(file, 'modified', _dc).map(_text).firstOrNull;
      choices.add((
        id: id, module: module, path: path, mime: mime, url: '$url',
        // RDF blank-node identifiers change without the source file changing.
        input: sourceHash({
          'url': '$url',
          'mime': mime,
          'size': size,
          'modified': modified,
        }),
        size: size,
      ));
    }
  }
  int rank(GutenbergTextFile file) => file.mime.startsWith('text/html')
      ? 2
      : file.mime.toLowerCase().contains('utf-8')
      ? 0
      : 1;
  choices.sort((a, b) {
    final byType = rank(a).compareTo(rank(b));
    return byType != 0 ? byType : a.url.compareTo(b.url);
  });
  return choices.firstOrNull;
}

typedef GutenbergSync =
    Future<void> Function(
      String module,
      List<String> paths,
      Directory destination,
    );

Future<({int kept, int reused, int missing, int unsupported, int failed})>
backfillGutenbergText(
  Directory metadata,
  Directory work,
  Directory output,
  GutenbergSync sync,
) async {
  final csv = CatalogSourceArchive(Directory(p.join(metadata.path, 'csv')));
  final rdf = CatalogSourceArchive(Directory(p.join(metadata.path, 'rdf')));
  final texts = CatalogSourceArchive(output);
  await csv.open();
  await rdf.open();
  await texts.open();
  final ids = <String>{};
  await for (final record in csv.records()) {
    if (record['data']['fields']['Type'] == 'Text') {
      ids.add(record['id'] as String);
    }
  }
  if (ids.isEmpty) throw const FormatException('No Gutenberg text metadata');
  final pending = <GutenbergTextFile>[];
  var reused = 0, unsupported = 0;
  await for (final record in rdf.records()) {
    final id = record['id'] as String;
    if (!ids.remove(id)) continue;
    final file = gutenbergTextFile(id, record['data']['metadata'] as Map);
    if (file == null) {
      unsupported++;
      stderr.writeln('No supported text listed for Gutenberg $id');
    } else if (texts.contains(id, file.input)) {
      reused++;
    } else {
      pending.add(file);
    }
  }
  var missing = ids.length, kept = 0, failed = 0;
  stdout.writeln(
    'Gutenberg text: ${pending.length} pending, $reused reused, '
    '$unsupported unsupported, $missing missing RDF; '
    '${pending.fold<int>(0, (sum, f) => sum + f.size)} listed bytes pending.',
  );
  // Keep transfers short and checkpoint more often when a mirror disconnects.
  const batchSize = 100;
  for (var start = 0; start < pending.length; start += batchSize) {
    final batch = pending.skip(start).take(batchSize).toList();
    for (final module in batch.map((file) => file.module).toSet()) {
      final directory = Directory(p.join(work.path, module))
        ..createSync(recursive: true);
      await _checkSpace(
        directory,
        batch.fold<int>(0, (sum, f) => sum + f.size) * 2,
      );
      await sync(module, [
        for (final file in batch)
          if (file.module == module) file.path,
      ], directory);
    }
    for (final file in batch) {
      final local = File(p.join(work.path, file.module, file.path));
      if (!local.existsSync()) {
        missing++;
        stderr.writeln('Missing mirror file ${file.url}');
        continue;
      }
      try {
        if (local.lengthSync() > 64 * 1024 * 1024) {
          throw const FormatException('Text exceeds 64 MiB');
        }
        final bytes = local.readAsBytesSync();
        // No replacement characters: unknown encodings need an explicit fix.
        var text = file.mime.toLowerCase().contains('iso-8859-1')
            ? latin1.decode(bytes)
            : utf8.decode(bytes);
        if (file.mime.startsWith('text/html')) {
          try {
            text = _sourceText(
              XmlDocument.parse(
                text,
                entityMapping: const XmlDefaultEntityMapping.html5(),
              ).rootElement,
            );
          } on XmlException catch (error) {
            throw FormatException('Invalid HTML source: $error');
          }
        }
        if (text.trim().isEmpty) throw const FormatException('Empty text');
        texts.put(file.id, file.input, {
          'url': file.url,
          'mime': file.mime,
          'sha256': sha256.convert(bytes).toString(),
          'text': text.replaceAll('\r\n', '\n'),
        });
        kept++;
        local.deleteSync();
      } on FormatException catch (error) {
        failed++;
        stderr.writeln('Kept unprocessed ${file.url} on disk: $error');
      }
    }
    await texts.compact();
    stdout.writeln(
      'Gutenberg text checkpoint: $kept kept, '
      '${pending.length - start - batch.length} pending, $missing missing, $failed failed.',
    );
  }
  return (
    kept: kept,
    reused: reused,
    missing: missing,
    unsupported: unsupported,
    failed: failed,
  );
}

Future<void> syncGutenbergFiles(
  String module,
  List<String> paths,
  Directory destination, {
  Future<Process> Function(String, List<String>) startProcess = Process.start,
  Future<void> Function(Duration) wait = Future<void>.delayed,
}) async {
  final list = File(p.join(destination.path, 'files.txt'));
  list.writeAsStringSync('${paths.join('\n')}\n');
  for (var attempt = 0; ; attempt++) {
    // Await the complete process before another attempt or module: rsync may
    // fork locally, but only one mirror connection is active at a time.
    final process = await startProcess('rsync', [
      '-rt',
      '--partial',
      '--partial-dir=.rsync-partial',
      '--contimeout=30',
      '--timeout=120',
      '--files-from=${list.path}',
      'gutenberg.pglaf.org::$module/',
      '${destination.path}/',
    ]);
    final errors = process.stderr.transform(utf8.decoder).join();
    await stdout.addStream(process.stdout);
    final code = await process.exitCode;
    final detail = await errors;
    if (detail.isNotEmpty) stderr.write(detail);
    // Missing/vanished files are reported individually by the caller. Do not
    // reconnect repeatedly for them, authentication failures, or local IO errors.
    if (code == 0 || code == 23 || code == 24) return;
    if (!{10, 12, 30, 35}.contains(code) || attempt == 4) {
      throw ProcessException('rsync', [], 'Mirror sync failed', code);
    }
    final delay = Duration(minutes: 1 << attempt);
    stderr.writeln(
      'Gutenberg rsync exit $code; retry ${attempt + 2}/5 in '
      '${delay.inSeconds}s. Completed and partial files are retained.',
    );
    await wait(delay);
  }
}

Future<void> _checkSpace(Directory directory, int bytes) async {
  final result = await Process.run('df', ['-Pk', directory.path]);
  if (result.exitCode != 0) {
    throw const FileSystemException('Cannot check free space');
  }
  final available =
      int.parse(
        (result.stdout as String)
            .trim()
            .split('\n')
            .last
            .split(RegExp(r'\s+'))[3],
      ) *
      1024;
  if (available < bytes + 1024 * 1024 * 1024) {
    throw FileSystemException(
      'Not enough space for next text batch; saved data is intact',
      directory.path,
    );
  }
}

Future<int> backfillStandardEbooksText(
  Directory metadata,
  Directory output,
  SourceFetch fetch,
) async {
  final source = CatalogSourceArchive(
    Directory(p.join(metadata.path, 'metadata')),
  );
  final texts = CatalogSourceArchive(output);
  await source.open();
  await texts.open();
  output.createSync(recursive: true);
  var count = 0;
  await for (final record in source.records()) {
    final name = record['id'] as String;
    final data = record['data'] as Map<String, dynamic>;
    final commit = data['commit'] as String;
    count++;
    if (texts.contains(name, commit)) continue;
    await _checkSpace(output, 64 * 1024 * 1024);
    final old = await texts.read(name);
    final previous = <String, Map>{
      for (final file
          in (old?['data']['files'] as List? ?? []).whereType<Map>())
        file['path'] as String: file,
    };
    final tree =
        jsonDecode(
              utf8.decode(
                await fetch(
                  Uri.https(
                    'api.github.com',
                    '/repos/standardebooks/$name/git/trees/$commit',
                    {'recursive': '1'},
                  ),
                ),
              ),
            )
            as Map;
    if (tree['truncated'] != false || tree['tree'] is! List) {
      throw const FormatException('Incomplete Git tree');
    }
    final blobs = <String, String>{
      for (final file in (tree['tree'] as List).whereType<Map>())
        if (file['type'] == 'blob' &&
            (file['path'] as String).startsWith('src/epub/') &&
            (file['path'] as String).endsWith('.xhtml'))
          file['path'] as String: file['sha'] as String,
    };
    final package = data['metadata'] as Map;
    final manifest = _elements(package, 'manifest').single;
    final items = <String, String>{
      for (final item in _elements(manifest, 'item'))
        if (_attribute(item, 'media-type') == 'application/xhtml+xml')
          _attribute(item, 'id')!: p.posix.normalize(
            'src/epub/${_attribute(item, 'href')!}',
          ),
    };
    final order = [
      for (final item in _elements(
        _elements(package, 'spine').single,
        'itemref',
      ))
        items[_attribute(item, 'idref')] ??
            (throw FormatException('Missing spine item in $name')),
    ];
    if (order.isEmpty || items.values.any((path) => !blobs.containsKey(path))) {
      throw FormatException('Incomplete XHTML source for $name');
    }
    final files = <Map<String, Object?>>[];
    final paths = blobs.keys.toList()..sort();
    for (final path in paths) {
      final blob = blobs[path]!;
      if (previous[path]?['blob'] == blob) {
        files.add(Map<String, Object?>.from(previous[path]!));
        continue;
      }
      final bytes = await fetch(
        Uri.https(
          'raw.githubusercontent.com',
          '/standardebooks/$name/$commit/$path',
        ),
      );
      verifySourceBlob(bytes, blob);
      final document = XmlDocument.parse(
        utf8.decode(bytes),
        entityMapping: const XmlDefaultEntityMapping.html5(),
      );
      final body = document.rootElement.childElements
          .where((e) => e.localName == 'body')
          .single;
      files.add({
        'path': path,
        'blob': blob,
        'text': _sourceText(body),
        'headings': [
          for (final element in body.descendants.whereType<XmlElement>())
            if (RegExp(r'^h[1-6]$').hasMatch(element.localName))
              element.innerText.trim(),
        ],
        'attributes': sourceXml(body)['attributes'],
      });
    }
    texts.put(name, commit, {
      'repository': data['repository'],
      'commit': commit,
      'reading_order': order,
      'files': files,
    });
    await texts.compact();
    stdout.writeln(
      'Standard Ebooks text checkpoint: $count repositories, latest $name',
    );
  }
  if (count == 0) throw const FormatException('No Standard Ebooks metadata');
  return count;
}

/// Extract source text without applying reader layout or CSS visibility.
/// Keep explicit verse breaks and preformatted text, not just paragraphs.
String _sourceText(XmlElement root) {
  const blocks = {
    'p',
    'div',
    'section',
    'blockquote',
    'li',
    'ul',
    'ol',
    'dl',
    'dt',
    'dd',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'table',
    'tr',
    'td',
    'th',
    'figure',
    'figcaption',
    'hr',
  };
  final paragraphs = <String>[];
  final current = StringBuffer();
  void flush() {
    final text = current
        .toString()
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t\r]+'), ' ').trim())
        .join('\n')
        .trim();
    if (text.isNotEmpty) paragraphs.add(text);
    current.clear();
  }

  void walk(XmlNode node) {
    if (node is XmlText || node is XmlCDATA) {
      current.write(node.value!.replaceAll(RegExp(r'[ \t\r\n]+'), ' '));
    } else if (node is XmlElement) {
      final tag = node.localName.toLowerCase();
      if (const {'head', 'script', 'style'}.contains(tag)) return;
      if (tag == 'br') {
        current.write('\n');
      } else if (tag == 'pre') {
        flush();
        paragraphs.add(node.innerText.replaceAll('\r\n', '\n'));
      } else if (tag == 'img') {
        current.write(node.getAttribute('alt') ?? '');
      } else {
        if (blocks.contains(tag)) flush();
        node.children.forEach(walk);
        if (blocks.contains(tag)) flush();
      }
    }
  }

  walk(root);
  flush();
  return paragraphs.join('\n\n');
}
