import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// A durable source cache, not a published catalog or classifier input.
/// Numeric work IDs use ID mod 1000; repository names use a hash prefix.
/// Complete lines survive interruption. A later successful pass sorts and
/// deduplicates only touched shards, replacing each shard atomically.
final class CatalogSourceArchive {
  CatalogSourceArchive(this.directory);

  final Directory directory;
  final _inputs = <String, String>{};
  final _touched = <String>{};
  static const version = 1;
  static final _head = RegExp(
    r'^\{"id":("(?:[^"\\]|\\.)*"),"input":("(?:[^"\\]|\\.)*"),"version":1,',
  );

  String _shard(String id) {
    final number = int.tryParse(id);
    return number == null
        ? '${sha256.convert(utf8.encode(id)).toString().substring(0, 2)}.jsonl'
        : '${(number % 1000).toString().padLeft(3, '0')}.jsonl';
  }

  Future<void> open() async {
    if (!directory.existsSync()) return;
    await for (final file in directory.list().where((e) => e is File)) {
      if (!RegExp(
        r'^(?:[0-9]{3}|[0-9a-f]{2})\.jsonl$',
      ).hasMatch(p.basename(file.path))) {
        continue;
      }
      final source = file as File;
      // An interrupted append may leave a partial UTF-8 codepoint or JSON
      // record. Remove only that unfinished tail, never complete records.
      final handle = source.openSync(mode: FileMode.append);
      try {
        var end = handle.lengthSync();
        while (end > 0) {
          final start = end > 65536 ? end - 65536 : 0;
          handle.setPositionSync(start);
          final bytes = handle.readSync(end - start);
          final newline = bytes.lastIndexOf(10);
          if (newline >= 0) {
            handle.truncateSync(start + newline + 1);
            break;
          }
          end = start;
          if (end == 0) handle.truncateSync(0);
        }
      } finally {
        handle.closeSync();
      }
      await for (final line in _lines(source)) {
        final head = _head.firstMatch(line);
        if (head == null) throw FormatException('Invalid source: ${file.path}');
        final id = jsonDecode(head[1]!) as String;
        if (_shard(id) != p.basename(file.path)) {
          throw FormatException('Source $id is in the wrong shard');
        }
        if (_inputs.containsKey(id)) _touched.add(p.basename(file.path));
        _inputs[id] = jsonDecode(head[2]!) as String;
      }
    }
  }

  bool contains(String id, String input) => _inputs[id] == input;
  int get length => _inputs.length;

  Future<Map<String, dynamic>?> read(String id) async {
    final file = File(p.join(directory.path, _shard(id)));
    if (!file.existsSync()) return null;
    Map<String, dynamic>? found;
    await for (final line in _lines(file)) {
      final match = _head.firstMatch(line);
      if (match != null && jsonDecode(match[1]!) == id) {
        found = jsonDecode(line) as Map<String, dynamic>;
      }
    }
    return found;
  }

  Stream<Map<String, dynamic>> records() async* {
    if (!directory.existsSync()) return;
    final files =
        directory
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final latest = <String, Map<String, dynamic>>{};
      await for (final line in _lines(file)) {
        final record = jsonDecode(line) as Map<String, dynamic>;
        latest[record['id'] as String] = record;
      }
      yield* Stream.fromIterable(latest.values);
    }
  }

  bool put(String id, String input, Map<String, Object?> data) {
    if (contains(id, input)) return false;
    directory.createSync(recursive: true);
    final shard = _shard(id);
    File(p.join(directory.path, shard)).writeAsStringSync(
      '${jsonEncode({'id': id, 'input': input, 'version': version, 'data': data})}\n',
      mode: FileMode.append,
      flush: true,
    );
    _inputs[id] = input;
    _touched.add(shard);
    return true;
  }

  Future<void> compact() async {
    for (final shard in _touched) {
      final file = File(p.join(directory.path, shard));
      final latest = <String, String>{};
      await for (final line in _lines(file)) {
        final head = _head.firstMatch(line);
        if (head == null) throw FormatException('Invalid source: ${file.path}');
        // Validate complete JSON before replacing an existing shard.
        jsonDecode(line);
        latest[jsonDecode(head[1]!) as String] = line;
      }
      final keys = latest.keys.toList()..sort();
      final next = File('${file.path}.new').openWrite();
      try {
        for (final id in keys) {
          next.writeln(latest[id]);
        }
        await next.flush();
      } finally {
        await next.close();
      }
      File('${file.path}.new').renameSync(file.path);
    }
    _touched.clear();
  }

  Stream<String> _lines(File file) =>
      file.openRead().transform(utf8.decoder).transform(const LineSplitter());
}

String sourceHash(Object data) =>
    sha256.convert(utf8.encode(jsonEncode(data))).toString();

/// Preserve unknown fields, repeated values, namespaces, attributes, and
/// mixed-content order instead of projecting into today's catalog schema.
/// Escaped OPF descriptions become structured XHTML, not an HTML string.
Map<String, Object?> sourceXml(XmlElement element) {
  final description =
      element.localName == 'description' &&
      element.namespaceUri == 'http://purl.org/dc/elements/1.1/';
  final children = description && element.innerText.contains('<')
      ? XmlDocumentFragment.parse(
          element.innerText,
          entityMapping: const XmlDefaultEntityMapping.html5(),
        ).children
      : element.children;
  return {
    'name': element.name.qualified,
    'namespace': element.namespaceUri,
    'attributes': [
      for (final attribute in element.attributes)
        {
          'name': attribute.name.qualified,
          'namespace': attribute.namespaceUri,
          'value': attribute.value,
        },
    ],
    'children': [
      for (final child in children)
        if (child is XmlElement)
          sourceXml(child)
        else if ((child is XmlText || child is XmlCDATA) &&
            (child.value!.trim().isNotEmpty || child.value == ' '))
          child.value,
    ],
  };
}
