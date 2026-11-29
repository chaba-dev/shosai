import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_rar/shosai_rar.dart';

import 'case.dart';

class Failure {
  Failure(this.message, this.directory);

  final String message;
  final String directory;
}

final _fixedTime = DateTime(2020, 1, 2, 3, 4, 6);
const _mtimeToleranceMs = 3000;

class _ExpectedFile {
  _ExpectedFile(this.name, this.bytes, this.crc);

  final String name;
  final Uint8List bytes;
  final int crc;

  int get size => bytes.length;
}

Failure? runCase(
  CaseSpec spec, {
  required String rar,
  required String extractor,
  required bool keep,
}) {
  if (spec.files.isEmpty) return null;
  final directory = Directory.systemTemp.createTempSync('shosai-rar-prop-');
  try {
    final source = Directory('${directory.path}/source')..createSync();
    final expected = <String, _ExpectedFile>{};
    for (final file in spec.files) {
      final path = '${source.path}/${file.path}';
      File(path).parent.createSync(recursive: true);
      final bytes = file.bytes();
      final target = File(path)..writeAsBytesSync(bytes);
      target.setLastModifiedSync(_fixedTime);
      expected[file.path] = _ExpectedFile(file.path, bytes, _crc32(bytes));
    }

    final archivePath = '${directory.path}/archive.rar';
    final arguments = <String>[
      'a',
      if (spec.rar5) '-ma5' else '-ma4',
      '-m${spec.level}',
      if (spec.solid) '-s',
      if (spec.volumeSize != null) '-v${spec.volumeSize! ~/ 1024}k',
      if (spec.encryptHeaders)
        '-hp${spec.password}'
      else if (spec.password != null)
        '-p${spec.password}',
      ...spec.extraArgs,
      archivePath,
      for (final file in spec.files) file.path,
    ];
    final created = Process.runSync(
      rar,
      arguments,
      workingDirectory: source.path,
      stdoutEncoding: null,
      stderrEncoding: null,
    );
    if (created.exitCode != 0) {
      return Failure(
        'rar failed: ${_tail(created.stdout, created.stderr)}',
        directory.path,
      );
    }

    final volumes = _volumes(directory.path);
    if (volumes.isEmpty) {
      return Failure('rar produced no archive', directory.path);
    }

    if (spec.expectUnsupported) {
      final problem = _expectUnsupported(volumes, spec);
      if (problem != null) return Failure(problem, directory.path);
      _delete(directory.path);
      return null;
    }

    final extracted = Directory('${directory.path}/oracle')..createSync();
    final oracle = Process.runSync(
      extractor,
      [
        'x',
        '-inul',
        '-o+',
        if (spec.password != null) '-p${spec.password}',
        volumes.first.path,
        '${extracted.path}/',
      ],
      stdoutEncoding: null,
      stderrEncoding: null,
    );
    if (oracle.exitCode != 0) {
      return Failure(
        'extractor failed: ${_tail(oracle.stdout, oracle.stderr)}',
        directory.path,
      );
    }
    final oracleFiles = _walk(extracted.path);

    final RarArchive archive;
    try {
      archive = RarArchive.open([
        for (final volume in volumes) RarBytes(volume.readAsBytesSync()),
      ], password: spec.password);
    } on RarException catch (error) {
      return Failure('open failed: $error', directory.path);
    }

    final metadataProblem = _checkMetadata(
      archive,
      spec,
      expected,
      oracleFiles,
    );
    if (metadataProblem != null) {
      return Failure(metadataProblem, directory.path);
    }

    final passwordProblem = _checkPasswords(volumes, spec);
    if (passwordProblem != null) {
      return Failure(passwordProblem, directory.path);
    }

    final limitProblem = _checkLimits(volumes, spec);
    if (limitProblem != null) return Failure(limitProblem, directory.path);

    if (!spec.encryptHeaders &&
        spec.password == null &&
        !spec.extraArgs.contains('-htb')) {
      final truncationProblem = _checkTruncation(
        directory,
        volumes,
        extractor,
        spec,
      );
      if (truncationProblem != null) {
        return Failure(truncationProblem, directory.path);
      }
      final corruptionProblem = _checkCorruption(
        directory,
        volumes,
        extractor,
        spec,
      );
      if (corruptionProblem != null) {
        return Failure(corruptionProblem, directory.path);
      }
    }

    if (volumes.length > 1) {
      final volumeProblem = _checkVolumes(volumes, spec);
      if (volumeProblem != null) return Failure(volumeProblem, directory.path);
    }

    _delete(directory.path);
    return null;
  } catch (error, stack) {
    return Failure('$error\n$stack', directory.path);
  }
}

String? _expectUnsupported(List<File> volumes, CaseSpec spec) {
  final sources = [
    for (final volume in volumes) RarBytes(volume.readAsBytesSync()),
  ];
  try {
    final archive = RarArchive.open(sources, password: spec.password);
    for (final entry in archive.entries) {
      if (!entry.isDirectory) entry.read();
    }
    return 'expected an unsupported-compression error';
  } on RarUnsupportedException {
    return null;
  } on RarException catch (error) {
    return 'expected unsupported compression, got $error';
  }
}

String? _checkMetadata(
  RarArchive archive,
  CaseSpec spec,
  Map<String, _ExpectedFile> expected,
  Map<String, Uint8List> oracleFiles,
) {
  final expectedFormat = spec.rar5 ? RarFormat.rar5 : RarFormat.rar4;
  if (archive.format != expectedFormat) {
    return 'format is ${archive.format}, expected $expectedFormat';
  }
  final expectedEncrypted = spec.password != null;
  if (archive.isEncrypted != expectedEncrypted) {
    return 'archive encrypted=${archive.isEncrypted}, '
        'expected $expectedEncrypted';
  }

  final files = [
    for (final entry in archive.entries)
      if (!entry.isDirectory) entry,
  ];
  final names = {for (final entry in files) entry.name};
  for (final name in expected.keys) {
    if (!names.contains(name)) return 'missing entry "$name"';
  }
  for (final name in names) {
    if (!expected.containsKey(name)) return 'unexpected entry "$name"';
    if (!oracleFiles.containsKey(name)) return 'extractor missed "$name"';
  }

  var sawSolid = false;
  for (var index = 0; index < files.length; index++) {
    final entry = files[index];
    final wanted = expected[entry.name]!;
    if (entry.size != wanted.size) {
      return '"${entry.name}" size ${entry.size}, expected ${wanted.size}';
    }
    if (entry.isEncrypted != expectedEncrypted) {
      return '"${entry.name}" encrypted=${entry.isEncrypted}, '
          'expected $expectedEncrypted';
    }
    if (!spec.solid && entry.isSolid) {
      return '"${entry.name}" is solid in a non-solid archive';
    }
    if (spec.solid && index == 0 && entry.isSolid) {
      return '"${entry.name}" is solid but is the first solid entry';
    }
    if (entry.isSolid) sawSolid = true;
    if (!expectedEncrypted &&
        entry.crc32 != null &&
        entry.crc32 != wanted.crc) {
      return '"${entry.name}" crc=${entry.crc32?.toRadixString(16)}, '
          'expected ${wanted.crc.toRadixString(16)}';
    }
    final modified = entry.modified;
    if (modified == null) {
      return '"${entry.name}" has no modification time';
    }
    final drift =
        (modified.millisecondsSinceEpoch - _fixedTime.millisecondsSinceEpoch)
            .abs();
    if (drift > _mtimeToleranceMs) {
      return '"${entry.name}" mtime drift ${drift}ms';
    }
    final Uint8List bytes;
    try {
      bytes = entry.read();
    } on RarException catch (error) {
      return 'read "${entry.name}" failed: $error';
    }
    if (!_sameBytes(bytes, wanted.bytes)) {
      return '"${entry.name}" decoded wrong bytes';
    }
    if (!_sameBytes(oracleFiles[entry.name]!, wanted.bytes)) {
      return 'extractor wrote wrong bytes for "${entry.name}"';
    }
  }
  if (spec.solid && spec.level > 0 && files.length > 1 && !sawSolid) {
    return 'solid archive has no solid entries';
  }
  if (spec.solid && files.length > 1) {
    for (final entry in files.reversed) {
      final wanted = expected[entry.name]!;
      final bytes = entry.read();
      if (!_sameBytes(bytes, wanted.bytes)) {
        return 'solid reverse read of "${entry.name}" returned wrong bytes';
      }
    }
  }
  return null;
}

String? _checkPasswords(List<File> volumes, CaseSpec spec) {
  if (spec.password == null) return null;
  final sources = [
    for (final volume in volumes) RarBytes(volume.readAsBytesSync()),
  ];

  final missing = _tryOpen(sources, null);
  if (spec.encryptHeaders) {
    if (missing is! RarPasswordException) {
      return 'encrypted headers without a password: expected password error, '
          'got ${missing ?? 'success'}';
    }
  } else {
    if (missing is! RarArchive) {
      return 'data-only encryption should open without a password, '
          'got ${missing ?? 'success'}';
    }
    final read = _checkEntriesReject(
      missing,
      'encrypted data without a password',
    );
    if (read != null) return read;
  }

  final wrong = _tryOpen(sources, 'definitely-wrong-password');
  if (spec.encryptHeaders) {
    if (wrong is! RarPasswordException) {
      return 'encrypted headers with a wrong password: expected password '
          'error, got ${wrong ?? 'success'}';
    }
  } else {
    if (wrong is! RarArchive) {
      return 'data-only encryption should open with a wrong password, '
          'got ${wrong ?? 'success'}';
    }
    final read = _checkEntriesReject(
      wrong,
      'wrong data password',
      allowUnverifiableEmpty: true,
    );
    if (read != null) return read;
  }
  return null;
}

String? _checkEntriesReject(
  RarArchive archive,
  String label, {
  bool allowUnverifiableEmpty = false,
}) {
  for (final entry in archive.entries) {
    if (entry.isDirectory) continue;
    // RAR 3 file data has no password verifier. An empty encrypted payload
    // with no packed bytes can only require a password, not check it. This
    // exception applies only when a password was supplied.
    if (entry.size == 0 && entry.packedSize == 0) {
      try {
        final bytes = entry.read();
        if (bytes.isNotEmpty) {
          return '$label: "${entry.name}" returned data for an empty entry';
        }
        if (!allowUnverifiableEmpty) {
          return '$label: "${entry.name}" decoded without a password';
        }
      } on RarPasswordException {
        // A missing password is still rejected before the empty payload.
      } on RarException catch (error) {
        return '$label: "${entry.name}" failed with ${error.runtimeType}, '
            'expected a password error or an empty result';
      }
      continue;
    }
    try {
      entry.read();
      return '$label: "${entry.name}" decoded successfully';
    } on RarPasswordException {
      continue;
    } on RarException catch (error) {
      return '$label: "${entry.name}" failed with ${error.runtimeType}, '
          'expected a password error';
    } catch (error) {
      return '$label: "${entry.name}" failed with a non-RAR error: $error';
    }
  }
  return null;
}

Object? _tryOpen(List<RarByteSource> sources, String? password) {
  try {
    return RarArchive.open(sources, password: password);
  } on RarException catch (error) {
    return error;
  } catch (error) {
    return 'non-RAR error: $error';
  }
}

Object? _tryReadAll(RarArchive archive) {
  try {
    for (final entry in archive.entries) {
      if (!entry.isDirectory) entry.read();
    }
    return null;
  } on RarException catch (error) {
    return error;
  } catch (error) {
    return 'non-RAR error: $error';
  }
}

String? _checkLimits(List<File> volumes, CaseSpec spec) {
  final sources = [
    for (final volume in volumes) RarBytes(volume.readAsBytesSync()),
  ];
  final sizes = [for (final file in spec.files) file.bytes().length];
  final largest = sizes.reduce((a, b) => a > b ? a : b);
  final total = sizes.fold<int>(0, (sum, size) => sum + size);
  final checks = <String, RarLimits>{};
  if (largest > 0) {
    checks['maxEntryBytes'] = RarLimits(maxEntryBytes: largest - 1);
  }
  if (total > 0) {
    checks['maxTotalBytes'] = RarLimits(maxTotalBytes: total - 1);
  }
  if (spec.files.length > 1) {
    checks['maxEntries'] = RarLimits(maxEntries: spec.files.length - 1);
  }
  checks['maxHeaderBytes'] = const RarLimits(maxHeaderBytes: 8);
  checks['maxDictionaryBytes'] = const RarLimits(maxDictionaryBytes: 1);
  if (spec.password != null) {
    checks['maxPasswordKdfPairs'] = const RarLimits(maxPasswordKdfPairs: 0);
  }

  for (final entry in checks.entries) {
    Object? result;
    try {
      final archive = RarArchive.open(
        sources,
        password: spec.password,
        limits: entry.value,
      );
      result = _tryReadAll(archive);
    } on RarException catch (error) {
      result = error;
    } catch (error) {
      result = 'non-RAR error: $error';
    }
    if (result is! RarLimitException) {
      return '${entry.key} limit: expected a limit error, '
          'got ${result ?? 'success'}';
    }
  }
  if (!spec.rar5 && spec.encryptHeaders) {
    // A single RAR 4 authoring session shares one salt across headers,
    // files and volumes. Repeated uses must fit a one-derivation budget.
    final archive = RarArchive.open(
      sources,
      password: spec.password,
      limits: const RarLimits(maxPasswordKdfPairs: 1),
    );
    final result = _tryReadAll(archive);
    if (result != null) {
      return 'repeated RAR4 salt: expected successful decoding, got $result';
    }
  }
  return null;
}

String? _checkTruncation(
  Directory directory,
  List<File> volumes,
  String extractor,
  CaseSpec spec,
) {
  final bytes = volumes.first.readAsBytesSync();
  for (final ratio in [0.25, 0.5, 0.75]) {
    final cut = (bytes.length * ratio).floor();
    if (cut <= 0 || cut >= bytes.length) continue;
    final truncated = File('${directory.path}/truncated-$ratio.rar')
      ..writeAsBytesSync(bytes.sublist(0, cut));
    final oracle = Process.runSync(
      extractor,
      ['t', '-inul', truncated.path],
      stdoutEncoding: null,
      stderrEncoding: null,
    );
    if (oracle.exitCode == 0) continue;
    Object? result;
    try {
      final archive = RarArchive.fromBytes(
        truncated.readAsBytesSync(),
        password: spec.password,
      );
      result = _tryReadAll(archive);
    } on RarException catch (error) {
      result = error;
    } catch (error) {
      result = 'non-RAR error: $error';
    }
    if (result == null) {
      return 'truncated at $ratio did not fail closed';
    }
    if (result is! RarException) return 'truncated at $ratio: $result';
  }
  return null;
}

String? _checkCorruption(
  Directory directory,
  List<File> volumes,
  String extractor,
  CaseSpec spec,
) {
  final bytes = volumes.first.readAsBytesSync();
  if (bytes.length < 32) return null;
  final corrupt = Uint8List.fromList(bytes);
  corrupt[(corrupt.length * 3) ~/ 4] ^= 0xFF;
  final file = File('${directory.path}/corrupt.rar')..writeAsBytesSync(corrupt);
  final oracle = Process.runSync(
    extractor,
    ['t', '-inul', file.path],
    stdoutEncoding: null,
    stderrEncoding: null,
  );
  if (oracle.exitCode == 0) return null;
  Object? result;
  try {
    final archive = RarArchive.fromBytes(corrupt, password: spec.password);
    result = _tryReadAll(archive);
  } on RarException catch (error) {
    result = error;
  } catch (error) {
    result = 'non-RAR error: $error';
  }
  if (result == null) return 'corrupted payload did not fail closed';
  if (result is! RarException) return 'corrupted payload: $result';
  return null;
}

String? _checkVolumes(List<File> volumes, CaseSpec spec) {
  final sources = [
    for (final volume in volumes) RarBytes(volume.readAsBytesSync()),
  ];
  final firstOnly = [sources.first];
  final missing = _tryOpenAndRead(firstOnly, spec.password);
  if (missing == null) return 'missing later volumes did not fail';
  if (missing is! RarException) return 'missing volumes: $missing';

  final reversed = sources.reversed.toList();
  final wrongOrder = _tryOpenAndRead(reversed, spec.password);
  if (wrongOrder == null) return 'reordered volumes did not fail';
  if (wrongOrder is! RarException) return 'reordered volumes: $wrongOrder';
  return null;
}

Object? _tryOpenAndRead(List<RarByteSource> sources, String? password) {
  try {
    final archive = RarArchive.open(sources, password: password);
    return _tryReadAll(archive);
  } on RarException catch (error) {
    return error;
  } catch (error) {
    return 'non-RAR error: $error';
  }
}

List<File> _volumes(String directory) {
  final files = Directory(directory)
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('.rar'))
      .toList();
  files.sort((a, b) => _volumeNumber(a.path).compareTo(_volumeNumber(b.path)));
  return files;
}

int _volumeNumber(String path) {
  final match = RegExp(r'\.part(\d+)\.rar$').firstMatch(path);
  return match == null ? 0 : int.parse(match.group(1)!);
}

Map<String, Uint8List> _walk(String root) {
  final result = <String, Uint8List>{};
  for (final entity in Directory(root).listSync(recursive: true)) {
    if (entity is! File) continue;
    final relative = entity.path
        .substring(root.length + 1)
        .replaceAll('\\', '/');
    result[relative] = entity.readAsBytesSync();
  }
  return result;
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

String _tail(List<int> stdoutBytes, List<int> stderrBytes) {
  final output = [...stdoutBytes, ...stderrBytes];
  final text = utf8.decode(output, allowMalformed: true).trim();
  return text.length <= 400 ? text : text.substring(text.length - 400);
}

void _delete(String path) {
  final directory = Directory(path);
  if (directory.existsSync()) directory.deleteSync(recursive: true);
}
