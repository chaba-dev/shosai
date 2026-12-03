import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'catalog_source_archive.dart';

/// Offline projection of saved sources into classification evidence. This
/// deliberately has no fetch callback, mirror command, or full-book output.
/// Missing/uncertain excerpts are evidence gaps, not reasons to crawl a book.
Future<void> main(List<String> args) async {
  if (args.length != 4 ||
      !{'aozora', 'gutenberg', 'standardebooks'}.contains(args.first)) {
    stderr.writeln(
      'Usage: dart run tool/catalog_evidence.dart '
      '<aozora|gutenberg|standardebooks> <metadata-directory> '
      '<saved-text-directory> <new-evidence-directory>\n'
      'For Aozora both input directories are the saved extracted source.',
    );
    exitCode = 64;
    return;
  }
  try {
    stdout.writeln(
      await buildCatalogEvidence(
        args[0],
        Directory(args[1]),
        Directory(args[2]),
        Directory(args[3]),
      ),
    );
  } on Object catch (error) {
    stderr.writeln('Evidence export failed: $error');
    exitCode = 1;
  }
}

// A storage bound, not a claim that this much text guarantees classification.
// Unicode code points prevent truncation inside a supplementary character.
const _openingCharacters = 2000;
const _dc = 'http://purl.org/dc/terms/';
const _pg = 'http://www.gutenberg.org/2009/pgterms/';
const _rdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
const _opfDc = 'http://purl.org/dc/elements/1.1/';
const _epub = 'http://www.idpf.org/2007/ops';

String _clean(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();
String _opening(String text, {int limit = _openingCharacters}) {
  // Stop at the bound instead of normalizing the rest of a saved full book.
  final points = <int>[];
  var space = false;
  for (final point in text.runes) {
    if (String.fromCharCode(point).trim().isEmpty) {
      space = points.isNotEmpty;
      continue;
    }
    if (space) {
      points.add(32);
      if (points.length == limit) break;
    }
    points.add(point);
    if (points.length == limit) break;
    space = false;
  }
  return String.fromCharCodes(points);
}

Iterable<Map> _elements(Map node, String name, [String? namespace]) =>
    (node['children'] as List).whereType<Map>().where(
      (child) =>
          (child['name'] as String).split(':').last == name &&
          (namespace == null || child['namespace'] == namespace),
    );

String? _attribute(Map node, String name, String namespace) =>
    (node['attributes'] as List)
        .whereType<Map>()
        .where(
          (a) =>
              (a['name'] as String).split(':').last == name &&
              a['namespace'] == namespace,
        )
        .map((a) => a['value'] as String)
        .firstOrNull;

String _text(Map node) {
  final text = (node['children'] as List)
      .map((child) => child is Map ? _text(child) : child as String)
      .join();
  return const {
        'p',
        'div',
        'li',
        'br',
      }.contains((node['name'] as String).split(':').last)
      ? '$text\n'
      : text;
}

List<String> _values(Map node, String name, String namespace) => [
  for (final child in _elements(node, name, namespace))
    if (_clean(_text(child)).isNotEmpty) _clean(_text(child)),
];

/// Source payloads stay read-only, including interrupted tails. The empty lock
/// sidecar coordinates readers and collectors without truncating source data.
Future<
  ({
    int works,
    int written,
    int reused,
    int descriptions,
    int openings,
    int unverifiedStarts,
  })
>
buildCatalogEvidence(
  String source,
  Directory metadata,
  Directory savedTexts,
  Directory output,
) async {
  if (!{'aozora', 'gutenberg', 'standardebooks'}.contains(source)) {
    throw ArgumentError.value(source, 'source');
  }
  String canonical(Directory directory) => directory.existsSync()
      ? directory.resolveSymbolicLinksSync()
      : p.join(
          Directory(directory.parent.path).resolveSymbolicLinksSync(),
          p.basename(directory.path),
        );
  final target = canonical(output);
  final inputs = [
    metadata,
    savedTexts,
    if (source == 'gutenberg') ...[
      Directory(p.join(metadata.path, 'csv')),
      Directory(p.join(metadata.path, 'rdf')),
    ],
    if (source == 'standardebooks')
      Directory(p.join(metadata.path, 'metadata')),
  ];
  for (final input in inputs) {
    final path = canonical(input);
    if (target == path ||
        p.isWithin(path, target) ||
        p.isWithin(target, path)) {
      throw ArgumentError('Evidence and source directories must be separate');
    }
    if (!input.existsSync()) continue;
    for (final file in input.listSync().whereType<File>()) {
      final path = file.resolveSymbolicLinksSync();
      if (path == target || p.isWithin(target, path)) {
        throw ArgumentError('A source file resolves into the evidence output');
      }
    }
  }
  final collection = CatalogSourceArchive(metadata);
  return collection.withLock(() async {
    collection.requireComplete(source);
    if (source == 'gutenberg' &&
        CatalogSourceArchive(
              Directory(p.join(metadata.path, 'csv')),
            ).hasActiveIds !=
            CatalogSourceArchive(
              Directory(p.join(metadata.path, 'rdf')),
            ).hasActiveIds) {
      throw const FormatException(
        'Incomplete Gutenberg membership manifest pair',
      );
    }
    final archive = CatalogSourceArchive(output);
    return archive.withLock(() async {
      await archive.open();
      final ids = <String>{};
      var works = 0, written = 0, descriptions = 0, openings = 0, starts = 0;
      final records = switch (source) {
        'aozora' => _aozora(metadata),
        'gutenberg' => _gutenberg(metadata, savedTexts),
        _ => _standardEbooks(metadata, savedTexts),
      };
      await for (final record in records) {
        ids.add(record.id);
        works++;
        final data = record.data;
        final description = data['description'] as String?;
        if (description != null && description.isNotEmpty) descriptions++;
        if (data['opening_text'] != null) openings++;
        if (data['opening_candidate'] != null) starts++;
        if (archive.put(
          record.id,
          sourceHash({'policy': 1, 'data': data}),
          data,
        )) {
          written++;
        }
      }
      if (works == 0 &&
          !CatalogSourceArchive(
            Directory(
              p.join(metadata.path, source == 'gutenberg' ? 'csv' : 'metadata'),
            ),
          ).hasActiveIds) {
        throw const FormatException('No source metadata');
      }
      // Only a completed enumeration can remove records from previous exports.
      archive.retainIds(ids);
      await archive.compact();
      return (
        works: works,
        written: written,
        reused: works - written,
        descriptions: descriptions,
        openings: openings,
        unverifiedStarts: starts,
      );
    });
  });
}

typedef _Evidence = ({String id, Map<String, Object?> data});

Stream<_Evidence> _aozora(Directory directory) async* {
  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.jsonl'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    await for (final line in readCatalogLines(file)) {
      final row = jsonDecode(line) as Map;
      final card = row['card'] as String;
      final id = RegExp(r'/card([1-9][0-9]*)\.html$').firstMatch(card)?[1];
      if (id == null) throw FormatException('Invalid Aozora card: $card');
      final fields = <String, List<String>>{};
      for (final table in (row['fields'] as List).whereType<Map>()) {
        for (final cells in (table['rows'] as List).whereType<List>()) {
          if (cells.length < 2) continue;
          final key = (cells.first as String).replaceAll('：', '').trim();
          if (!const {
            '作品名',
            '副題',
            '著者名',
            '分類',
            '初出',
            '作品について',
            '備考',
            '翻訳者名',
            '編者名',
            '文字遣い種別',
          }.contains(key)) {
            continue;
          }
          final value = _clean(cells.skip(1).cast<String>().join(' '));
          if (value.isNotEmpty) (fields[key] ??= []).add(value);
        }
      }
      final opening = _opening(row['text'] as String);
      yield (
        id: id,
        data: {
          'source': 'aozora',
          'metadata': fields,
          'description': fields['作品について']?.join('\n\n'),
          'opening_status': opening.isEmpty ? 'missing_text' : 'main_text',
          if (opening.isNotEmpty) 'opening_text': opening,
          'provenance': {'card': card, 'xhtml': row['xhtml']},
        },
      );
    }
  }
}

Stream<_Evidence> _gutenberg(Directory directory, Directory saved) async* {
  final fields = <String, Map>{};
  await for (final record in CatalogSourceArchive(
    Directory(p.join(directory.path, 'csv')),
  ).records(activeOnly: true)) {
    final data = record['data']['fields'] as Map;
    final type = data['Type'];
    if (type is! String || type.trim().isEmpty) {
      throw FormatException('Missing Gutenberg Type: ${record['id']}');
    }
    if (data['Type'] == 'Text') {
      fields[record['id'] as String] = {
        for (final name in const [
          'Text#',
          'Type',
          'Issued',
          'Title',
          'Language',
          'Authors',
          'Subjects',
          'LoCC',
          'Bookshelves',
        ])
          if (data.containsKey(name)) name: data[name],
      };
    }
  }
  // Read large saved shards once, retaining only bounded candidates in memory.
  final starts = <String, ({String input, String text, Map provenance})>{};
  final marker = RegExp(
    r'\*{3}\s*START OF (?:(?:THE|THIS) )?PROJECT GUTENBERG[^\r\n]*?\*{3}',
    caseSensitive: false,
  );
  final endMarker = RegExp(
    r'\*{3}\s*END OF (?:(?:THE|THIS) )?PROJECT GUTENBERG\b',
    caseSensitive: false,
  );
  final nestedHeader = RegExp(
    r'^(?:The )?Project Gutenberg eBook\b',
    caseSensitive: false,
  );
  await for (final record in CatalogSourceArchive(saved).records()) {
    final data = record['data'] as Map;
    final text = data['text'] as String;
    final start = marker.firstMatch(text);
    if (start == null) continue;
    var offset = start.end;
    // Some new PG wrappers retain the previous edition's license header.
    // Skip only an immediately nested header, not later concatenated works.
    while (true) {
      final limit = offset + 65536 < text.length ? offset + 65536 : text.length;
      final prefix = text.substring(offset, limit);
      if (!nestedHeader.hasMatch(prefix.trimLeft())) break;
      final nested = marker.firstMatch(prefix);
      if (nested == null) {
        offset = text.length;
        break;
      }
      offset += nested.end;
    }
    // Normalize enough lookahead to recognize a footer whose first characters
    // fall within the retained opening, even if its marker crosses the bound.
    var opening = _opening(
      text.substring(offset),
      limit: _openingCharacters + 80,
    );
    final end = endMarker.firstMatch(opening);
    if (end != null) opening = opening.substring(0, end.start).trimRight();
    opening = _opening(opening);
    if (opening.isNotEmpty) {
      starts[record['id'] as String] = (
        input: record['input'] as String,
        text: opening,
        provenance: {'url': data['url'], 'sha256': data['sha256']},
      );
    }
  }
  await for (final record in CatalogSourceArchive(
    Directory(p.join(directory.path, 'rdf')),
  ).records(activeOnly: true)) {
    final id = record['id'] as String;
    final csv = fields.remove(id);
    if (csv == null) continue;
    final metadata = record['data']['metadata'] as Map;
    final start = starts[id];
    // Never pair an old opening with a newer upstream source revision.
    final current = <String>{
      for (final format in _elements(metadata, 'hasFormat', _dc))
        for (final file in _elements(format, 'file', _pg))
          // A URL and MIME type cannot distinguish a replacement at that URL.
          for (final modified in _values(file, 'modified', _dc).take(1))
            if (DateTime.tryParse(modified) != null)
              sourceHash({
                'url': _attribute(file, 'about', _rdf),
                'mime': _values(file, 'format', _dc).firstOrNull ?? '',
                'size':
                    int.tryParse(
                      _values(file, 'extent', _dc).firstOrNull ?? '',
                    ) ??
                    0,
                'modified': modified,
              }),
    };
    final candidate = start != null && current.contains(start.input)
        ? start
        : null;
    yield (
      id: id,
      data: {
        'source': 'gutenberg', 'metadata': csv,
        // marc520 is the synopsis. dcterms:description may just be a wiki URL.
        'description': _values(metadata, 'marc520', _pg).join('\n\n'),
        'opening_status': candidate == null
            ? 'missing_current_opening'
            : 'needs_body_check',
        if (candidate != null) 'opening_candidate': candidate.text,
        'provenance': {
          'url': record['data']['url'],
          'rdf_input': record['input'],
          if (candidate != null) 'text': candidate.provenance,
        },
      },
    );
  }
  // CSV entries without RDF still retain their metadata and explicit gaps.
  for (final entry in fields.entries) {
    yield (
      id: entry.key,
      data: {
        'source': 'gutenberg',
        'metadata': entry.value,
        'description': null,
        'opening_status': 'missing_rdf',
        'provenance': {'url': 'https://www.gutenberg.org/ebooks/${entry.key}'},
      },
    );
  }
}

Stream<_Evidence> _standardEbooks(Directory directory, Directory saved) async* {
  final openings = <String, ({String commit, String text, Map provenance})>{};
  await for (final record in CatalogSourceArchive(saved).records()) {
    final data = record['data'] as Map;
    final files = <String, Map>{
      for (final file in (data['files'] as List).whereType<Map>())
        file['path'] as String: file,
    };
    // Spine order, not filename order; title pages, dedication, endnotes,
    // and copyright text are not classification evidence.
    for (final path in data['reading_order'] as List) {
      final file = files[path];
      if (file == null) continue;
      final types = (_attribute(file, 'type', _epub) ?? '')
          .split(RegExp(r'\s+'))
          .toSet();
      if (!types.contains('bodymatter') ||
          types.any(
            const {
              'toc',
              'endnotes',
              'footnotes',
              'copyright-page',
              'colophon',
              'titlepage',
              'halftitlepage',
              'dedication',
              'preface',
              'introduction',
            }.contains,
          )) {
        continue;
      }
      final opening = _opening(file['text'] as String);
      if (opening.isEmpty) continue;
      openings[record['id'] as String] = (
        commit: data['commit'] as String,
        text: opening,
        provenance: {'path': path, 'blob': file['blob']},
      );
      break;
    }
  }
  await for (final record in CatalogSourceArchive(
    Directory(p.join(directory.path, 'metadata')),
  ).records(activeOnly: true)) {
    final id = record['id'] as String;
    final data = record['data'] as Map;
    final package = data['metadata'] as Map;
    final metadata = _elements(package, 'metadata').single;
    final values = <String, Object?>{
      for (final name in [
        'title',
        'creator',
        'contributor',
        'language',
        'subject',
        'identifier',
        'rights',
        'publisher',
        'date',
      ])
        if (_values(metadata, name, _opfDc).isNotEmpty)
          name: _values(metadata, name, _opfDc),
    };
    final kept = openings[id];
    final opening = kept != null && kept.commit == data['commit'] ? kept : null;
    yield (
      id: id,
      data: {
        'source': 'standardebooks',
        'metadata': values,
        'description': _values(metadata, 'description', _opfDc).join('\n\n'),
        'opening_status': opening == null
            ? 'missing_current_bodymatter'
            : 'bodymatter',
        if (opening != null) 'opening_text': opening.text,
        'provenance': {
          'repository': data['repository'],
          'commit': data['commit'],
          'opf_blob': data['opf_blob'],
          if (opening != null) 'text': opening.provenance,
        },
      },
    );
  }
}
