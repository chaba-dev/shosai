import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'catalog_source_archive.dart';
import 'import_gutenberg.dart';
import 'import_standard_ebooks.dart' show listRepositories;

const _rdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
// Parsed OPFs before v2 omitted whitespace-only mixed-content nodes.
const _opfExtractionVersion = 2;

Future<void> main(List<String> args) async {
  try {
    if (args.length == 4 && args[0] == 'gutenberg-metadata') {
      final result = await archiveGutenbergMetadata(
        File(args[1]),
        File(args[2]),
        Directory(args[3]),
      );
      stdout.writeln('Kept ${result.csv} CSV and ${result.rdf} RDF records.');
    } else if (args.length == 2 && args[0] == 'standardebooks-metadata') {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 30);
      try {
        final token = Platform.environment['GITHUB_TOKEN'] ?? '';
        if (token.isEmpty) {
          throw const FormatException('GITHUB_TOKEN is required');
        }
        final count = await archiveStandardEbooksMetadata(
          Directory(args[1]),
          await listRepositories(client, token),
          (uri) => sourceRequest(client, uri),
        );
        stdout.writeln(
          'Kept metadata for $count Standard Ebooks repositories.',
        );
      } finally {
        client.close(force: true);
      }
    } else {
      stderr.writeln(
        'Usage: dart run tool/archive_catalog_sources.dart\n'
        '  gutenberg-metadata <CSV[.gz]> <RDF|tar.bz2> <archive-directory>\n'
        '  standardebooks-metadata <archive-directory>',
      );
      exitCode = 64;
    }
  } on Object catch (error) {
    stderr.writeln('Source archive failed: $error');
    exitCode = 1;
  }
}

Future<({int csv, int rdf})> archiveGutenbergMetadata(
  File csv,
  File rdf,
  Directory output,
) async {
  final csvArchive = CatalogSourceArchive(
    Directory(p.join(output.path, 'csv')),
  );
  final rdfArchive = CatalogSourceArchive(
    Directory(p.join(output.path, 'rdf')),
  );
  final collection = CatalogSourceArchive(output);
  return collection.withLock(() async {
    await csvArchive.open();
    await rdfArchive.open();
    List<String>? header;
    var rows = 0;
    final csvIds = <String>{};
    await for (final row in readGutenbergCsv(csv)) {
      if (header == null) {
        if (!row.contains('Text#') ||
            !row.contains('Type') ||
            row.toSet().length != row.length) {
          throw const FormatException('Invalid Gutenberg CSV header');
        }
        header = row;
        collection.beginCollection('gutenberg');
        continue;
      }
      if (row.length != header.length) {
        throw const FormatException('Invalid CSV row');
      }
      final data = {for (var i = 0; i < row.length; i++) header[i]: row[i]};
      final id = data['Text#']!;
      if (data['Type']!.trim().isEmpty) {
        throw FormatException('Missing Gutenberg Type: $id');
      }
      if (!RegExp(r'^[1-9][0-9]*$').hasMatch(id)) {
        throw FormatException('Invalid Gutenberg ID: $id');
      }
      csvArchive.put(id, sourceHash(data), {'fields': data});
      csvIds.add(id);
      rows++;
    }
    if (rows == 0) throw const FormatException('Empty Gutenberg CSV');
    await csvArchive.compact();
    csvArchive.setActiveIds(csvIds);
    var ebooks = 0;
    final rdfIds = <String>{};
    await for (final ebook in readGutenbergRdf(rdf)) {
      final about = ebook.getAttribute('about', namespaceUri: _rdf);
      final match = RegExp(r'^ebooks/([1-9][0-9]*)$').firstMatch(about ?? '');
      if (match == null) throw FormatException('Invalid RDF ebook ID: $about');
      final id = match[1]!;
      final data = <String, Object?>{
        'url': 'https://www.gutenberg.org/ebooks/$id',
        'metadata': sourceXml(ebook),
      };
      rdfArchive.put(id, sourceHash(data), data);
      rdfIds.add(id);
      ebooks++;
    }
    if (ebooks == 0) throw const FormatException('Empty Gutenberg RDF');
    await rdfArchive.compact();
    rdfArchive.setActiveIds(rdfIds);
    collection.finishCollection('gutenberg');
    return (csv: rows, rdf: ebooks);
  });
}

typedef SourceFetch = Future<Uint8List> Function(Uri uri);

Future<int> archiveStandardEbooksMetadata(
  Directory output,
  List<({String name, String commit, String opf, String? cover})> repositories,
  SourceFetch fetch,
) async {
  final archive = CatalogSourceArchive(
    Directory(p.join(output.path, 'metadata')),
  );
  final collection = CatalogSourceArchive(output);
  return collection.withLock(() async {
    collection.beginCollection('standardebooks');
    await archive.open();
    for (final repo in repositories) {
      final input = '${repo.commit}:${repo.opf}:$_opfExtractionVersion';
      if (archive.contains(repo.name, input)) continue;
      final old = await archive.read(repo.name);
      final previous = old?['data'] as Map<String, dynamic>?;
      final Map<String, Object?> metadata;
      if (previous?['opf_blob'] == repo.opf &&
          previous?['extraction_version'] == _opfExtractionVersion) {
        metadata = previous!['metadata'] as Map<String, dynamic>;
      } else {
        final bytes = await fetch(
          Uri.https(
            'raw.githubusercontent.com',
            '/standardebooks/${repo.name}/${repo.commit}/src/epub/content.opf',
          ),
        );
        verifySourceBlob(bytes, repo.opf);
        metadata = sourceXml(XmlDocument.parse(utf8.decode(bytes)).rootElement);
      }
      archive.put(repo.name, input, {
        'repository': 'https://github.com/standardebooks/${repo.name}',
        'commit': repo.commit,
        'opf_blob': repo.opf,
        'cover_blob': repo.cover,
        'extraction_version': _opfExtractionVersion,
        'metadata': metadata,
      });
    }
    await archive.compact();
    archive.setActiveIds({for (final repo in repositories) repo.name});
    collection.finishCollection('standardebooks');
    return repositories.length;
  });
}

void verifySourceBlob(List<int> bytes, String expected) {
  final actual = sha1.convert([
    ...utf8.encode('blob ${bytes.length}\u0000'),
    ...bytes,
  ]).toString();
  if (actual != expected) throw const FormatException('Git blob hash mismatch');
}

/// Public upstream files only. Never forward a token to a raw-file host or
/// a redirect; rate-limit responses fail the pass without replacing data.
Future<Uint8List> sourceRequest(
  HttpClient client,
  Uri uri, {
  String? token,
}) async {
  for (var attempt = 0; ; attempt++) {
    HttpClientRequest? request;
    try {
      request = await client.getUrl(uri).timeout(const Duration(seconds: 60));
      request.followRedirects = false;
      request.headers.set(
        'User-Agent',
        'Shosai-source-archive (+https://github.com/chaba-dev/shosai)',
      );
      if (token != null && uri.host == 'api.github.com') {
        request.headers.set('Authorization', 'Bearer $token');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}: $uri');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 60))) {
        bytes.add(chunk);
        if (bytes.length > 64 * 1024 * 1024) {
          throw FormatException('Source too large: $uri');
        }
      }
      return bytes.takeBytes();
    } on SocketException {
      if (attempt == 2) rethrow;
    } on TimeoutException {
      if (attempt == 2) rethrow;
    } finally {
      request?.abort();
    }
    await Future<void>.delayed(Duration(seconds: 5 * (attempt + 1)));
  }
}
