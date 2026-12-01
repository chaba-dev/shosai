import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import '../../../../packages/shosai_rar/tool/property/content.dart';

void main(List<String> args) {
  final rar = File(args[0]).absolute.path;
  final root = Directory(args[1]).absolute..createSync(recursive: true);
  final source = Directory('${root.path}/source')..createSync();
  final entries = <Map<String, Object>>[];
  for (var i = 0; i < 40; i++) {
    final name = 'page${i.toString().padLeft(2, '0')}.txt';
    final bytes = generateContent(ContentKind.smallAlphabet, 4096, 200 + i);
    File('${source.path}/$name')
      ..writeAsBytesSync(bytes)
      ..setLastModifiedSync(DateTime.utc(2020, 1, 2, 3, 4, 6));
    entries.add({'name': name, 'sha256': sha256.convert(bytes).toString()});
  }
  final result = Process.runSync(rar, [
    'a', '-cfg-', '-ma5', '-m3', '-mmt1', '-md1m', '-s', '-ds', '-idq',
    '${root.path}/rar5-checkpoint-replay.rar',
    for (final entry in entries) entry['name'] as String,
  ], workingDirectory: source.path);
  if (result.exitCode != 0) throw StateError('${result.stdout} ${result.stderr}');
  File('${root.path}/rar5-checkpoint-replay.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(entries)}\n',
  );
}
