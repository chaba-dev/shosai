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
  final _owned = <String>{};
  static final _locks = <String>{};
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
      if (_committedLength(source) != source.lengthSync()) {
        _touched.add(p.basename(file.path));
      }
      String? previous;
      await for (final line in readCatalogLines(source)) {
        final head = _head.firstMatch(line);
        if (head == null) throw FormatException('Invalid source: ${file.path}');
        // A matching fingerprint cannot make a damaged complete row reusable.
        jsonDecode(line);
        final id = jsonDecode(head[1]!) as String;
        if (_shard(id) != p.basename(file.path)) {
          throw FormatException('Source $id is in the wrong shard');
        }
        if (_inputs.containsKey(id) ||
            (previous != null && previous.compareTo(id) >= 0)) {
          _touched.add(p.basename(file.path));
        }
        _inputs[id] = jsonDecode(head[2]!) as String;
        previous = id;
      }
    }
  }

  bool contains(String id, String input) => _inputs[id] == input;
  int get length => _inputs.length;
  bool get hasActiveIds =>
      File(p.join(directory.path, 'active.json')).existsSync();

  /// Collectors and projections refuse competing access to the same root.
  /// Never delete/replace the lock file: its inode is the cross-process lock.
  /// Callers must use one isolate per process: POSIX locks are process-owned
  /// and the in-process guard below is isolate-local. It runs before opening
  /// any handle that could release an existing process lock.
  Future<T> withLock<T>(Future<T> Function() action) async {
    directory.createSync(recursive: true);
    final root = directory.resolveSymbolicLinksSync();
    if (!_locks.add(root)) throw StateError('Source archive is busy: $root');
    RandomAccessFile? lock;
    try {
      final path = p.join(root, '.catalog.lock');
      if (FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw FileSystemException('Source lock must not be a symlink', path);
      }
      lock = await File(path).open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      return await action();
    } finally {
      try {
        await lock?.close();
      } finally {
        _locks.remove(root);
      }
    }
  }

  /// Call while locked, before updating cached values. Each source
  /// owns its failure marker even when several sources share an archive root.
  void beginCollection(String source) {
    final legacy = File(p.join(directory.path, 'in-progress'));
    // An old unowned marker cannot prove which collection failed. Preserve
    // both failures until each source has completed its own explicit retry.
    for (final name in {
      source,
      if (legacy.existsSync()) ...['gutenberg', 'standardebooks'],
    }) {
      _replace(
        File(p.join(directory.path, '$name.in-progress')),
        (next) => next.writeAsStringSync('metadata\n', flush: true),
      );
    }
    if (legacy.existsSync()) legacy.deleteSync();
  }

  void finishCollection(String source) =>
      File(p.join(directory.path, '$source.in-progress')).deleteSync();

  void requireComplete(String source) {
    for (final name in ['in-progress', '$source.in-progress']) {
      if (FileSystemEntity.typeSync(
            p.join(directory.path, name),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        throw StateError(
          'Incomplete $source collection: ${directory.path}; rerun collection',
        );
      }
    }
  }

  /// Publish membership only after a complete successful upstream listing.
  /// Old source records remain cached, but no longer participate in projections.
  void setActiveIds(Set<String> ids) {
    final sorted = ids.toList()..sort();
    final file = File(p.join(directory.path, 'active.json'));
    final contents = '${jsonEncode(sorted)}\n';
    if (file.existsSync() && file.readAsStringSync() == contents) return;
    _replace(file, (next) => next.writeAsStringSync(contents, flush: true));
  }

  /// Derived evidence is an exact projection, not a historical source cache.
  void retainIds(Set<String> ids) {
    for (final id in _inputs.keys.where((id) => !ids.contains(id)).toList()) {
      _inputs.remove(id);
      _touched.add(_shard(id));
    }
  }

  Future<Map<String, dynamic>?> read(String id) async {
    final file = File(p.join(directory.path, _shard(id)));
    if (!file.existsSync()) return null;
    Map<String, dynamic>? found;
    await for (final line in readCatalogLines(file)) {
      final match = _head.firstMatch(line);
      if (match != null && jsonDecode(match[1]!) == id) {
        found = jsonDecode(line) as Map<String, dynamic>;
      }
    }
    return found;
  }

  Stream<Map<String, dynamic>> records({bool activeOnly = false}) async* {
    if (!directory.existsSync()) return;
    // Legacy one-pass caches predate membership manifests. Subsequent complete
    // collections publish a manifest rather than deleting historical bytes.
    final active = activeOnly && hasActiveIds
        ? (jsonDecode(
                    File(
                      p.join(directory.path, 'active.json'),
                    ).readAsStringSync(),
                  )
                  as List)
              .cast<String>()
              .toSet()
        : null;
    if (active != null && active.isEmpty) return;
    final missing = active?.toSet();
    final files =
        directory
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final latest = <String, Map<String, dynamic>>{};
      await for (final line in readCatalogLines(file)) {
        final record = jsonDecode(line) as Map<String, dynamic>;
        final id = record['id'] as String;
        if (active == null || active.contains(id)) {
          latest[id] = record;
          missing?.remove(id);
        }
      }
      yield* Stream.fromIterable(latest.values);
    }
    if (missing != null && missing.isNotEmpty) {
      throw FormatException(
        'Missing ${missing.length} active source records in ${directory.path}',
      );
    }
  }

  bool put(String id, String input, Map<String, Object?> data) {
    if (contains(id, input)) return false;
    directory.createSync(recursive: true);
    final shard = _shard(id);
    if (!_owned.contains(shard)) {
      final file = File(p.join(directory.path, shard));
      // Detach pre-existing hardlinks/symlinks before any append or tail repair.
      _replace(file, (next) {
        if (!file.existsSync()) return;
        final input = file.openSync();
        final output = next.openSync(mode: FileMode.write);
        try {
          var remaining = _committedLength(file);
          while (remaining > 0) {
            final bytes = input.readSync(remaining > 65536 ? 65536 : remaining);
            if (bytes.isEmpty) {
              throw const FileSystemException('Source changed during copy');
            }
            output.writeFromSync(bytes);
            remaining -= bytes.length;
          }
          output.flushSync();
        } finally {
          input.closeSync();
          output.closeSync();
        }
      });
      _owned.add(shard);
    }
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
      await for (final line in readCatalogLines(file)) {
        final head = _head.firstMatch(line);
        if (head == null) throw FormatException('Invalid source: ${file.path}');
        // Validate complete JSON before replacing an existing shard.
        jsonDecode(line);
        final id = jsonDecode(head[1]!) as String;
        if (_inputs.containsKey(id)) latest[id] = line;
      }
      final keys = latest.keys.toList()..sort();
      if (keys.isEmpty) {
        file.deleteSync();
        _owned.remove(shard);
        continue;
      }
      _replace(file, (next) {
        final handle = next.openSync(mode: FileMode.write);
        try {
          for (final id in keys) {
            handle.writeStringSync('${latest[id]}\n');
          }
          handle.flushSync();
        } finally {
          handle.closeSync();
        }
      });
      _owned.add(shard);
    }
    _touched.clear();
  }

  void _replace(File file, void Function(File) write) {
    directory.createSync(recursive: true);
    final temporary = directory.createTempSync('.write-');
    try {
      final next = File(p.join(temporary.path, 'record'))
        ..createSync(exclusive: true);
      write(next);
      next.renameSync(file.path);
    } finally {
      temporary.deleteSync(recursive: true);
    }
  }
}

/// Writers commit a record with LF. Ignore an interrupted tail, including a
/// partial UTF-8 character, without modifying input or tolerating bad full rows.
Stream<String> readCatalogLines(File file) => file
    .openRead(0, _committedLength(file))
    .transform(utf8.decoder)
    .transform(const LineSplitter());

int _committedLength(File file) {
  final handle = file.openSync();
  try {
    var end = handle.lengthSync();
    while (end > 0) {
      final start = end > 65536 ? end - 65536 : 0;
      handle.setPositionSync(start);
      final newline = handle.readSync(end - start).lastIndexOf(10);
      if (newline >= 0) return start + newline + 1;
      end = start;
    }
    return 0;
  } finally {
    handle.closeSync();
  }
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
  Iterable<XmlNode> children = element.children;
  if (description &&
      !element.children.any((node) => node is XmlElement) &&
      element.innerText.contains('<')) {
    try {
      children = XmlDocumentFragment.parse(
        element.innerText,
        entityMapping: const XmlDefaultEntityMapping.html5(),
      ).children;
    } on XmlException {
      // A valid text description such as "2 < 3" is not escaped XHTML.
      children = element.children;
    }
  }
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
        else if (child is XmlText || child is XmlCDATA)
          child.value,
    ],
  };
}
