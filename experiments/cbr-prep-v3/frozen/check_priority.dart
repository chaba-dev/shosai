import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:shosai_cbz/shosai_cbz.dart';
import 'priority.dart';
import 'worker.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> tick([int ms = 5]) => Future.delayed(Duration(milliseconds: ms));

Future<void> controlCheck() async {
  var grants = 0;
  final port = ReceivePort()..listen((_) => grants++);
  final gate = PrepPriority((_, __) {}, idle: const Duration(milliseconds: 30));
  gate.ready(port.sendPort);
  await tick();
  check(grants == 1, 'first permit');
  var acquired = 0;
  final a = gate.beginRead(1).then((_) => acquired++);
  final b = gate.beginRead(4).then((_) => acquired++);
  await tick();
  check(acquired == 0, 'readers must wait for current entry');
  gate.ready(port.sendPort);
  await Future.wait([a, b]);
  check(
    acquired == 2 && grants == 1,
    'both readers acquire without next permit',
  );
  gate.endRead(1);
  await tick(45);
  check(grants == 1, 'remaining reader blocks prep past idle timeout');
  gate.pointerDown();
  gate.endRead(4);
  await tick(45);
  check(grants == 1, 'held gesture blocks prep');
  gate.pointerUp();
  await tick(5);
  check(grants == 1, 'grace period holds');
  await tick(45);
  check(grants == 2, 'prep resumes after gesture and grace');
  final c = gate.beginRead(8);
  gate.finish();
  await c;
  gate.endRead(8);
  await tick(45);
  check(grants == 2, 'terminal worker releases reader without another permit');
  port.close();
  print(
    'PASS: entry barrier, concurrent reads, gesture/grace, terminal release',
  );
}

Future<void> realCheck(String fixtureRoot, String label, String output) async {
  final cache = Directory(output);
  if (cache.existsSync()) cache.deleteSync(recursive: true);
  cache.createSync(recursive: true);
  final log = <Map<String, Object?>>[];
  void record(String kind, Map<String, Object?> fields) {
    log.add({'kind': kind, 'us': Timeline.now, ...fields});
  }

  final gate = PrepPriority(record, idle: const Duration(milliseconds: 15));
  final source = await File('$fixtureRoot/$label-solid.cbr').open();
  final archive = await CbzArchive.open(
    CbzFileSource(source, await source.length()),
  );
  final port = ReceivePort();
  final done = Completer<void>();
  final tasks = <Future<void>>[];
  var starts = 0, reads = 0;
  final targets = {1: 1, 10: 4, 40: 5, 80: 100, 120: 0};
  Future<void> foreground(int page) async {
    await gate.beginRead(page);
    try {
      final bytes = await archive.pageBytes(page);
      final expected = await File(
        '$fixtureRoot/$label/page${page + 1}.jpg',
      ).readAsBytes();
      check(
        sha256.convert(bytes) == sha256.convert(expected),
        'foreground bytes $page',
      );
      reads++;
    } finally {
      gate.endRead(page);
    }
  }

  port.listen((message) {
    if (message == null) {
      gate.finish();
      done.complete();
      return;
    }
    final e = (message as Map).cast<String, Object?>();
    if (e['kind'] == 'prep-ready') {
      gate.ready(e['port'] as SendPort);
      return;
    }
    log.add(e);
    if (e['kind'] == 'prep-entry-start') {
      starts++;
      if (targets[starts] case final page?) tasks.add(foreground(page));
    }
    if (e['kind'] == 'prep-complete' || e['kind'] == 'prep-error')
      gate.finish();
  });
  await Isolate.spawn(prepare, (
    '$fixtureRoot/$label-solid.cbr',
    cache.path,
    0,
    true,
    port.sendPort,
  ), onExit: port.sendPort);
  await done.future.timeout(const Duration(minutes: 3));
  await Future.wait(tasks);
  check(reads == 5, 'all foreground reads completed');
  check(!log.any((e) => e['kind'] == 'prep-error'), 'preparation failed');
  final manifest =
      (jsonDecode(
                File('$fixtureRoot/$label-page-hashes.json').readAsStringSync(),
              )
              as Map)
          .cast<String, String>();
  for (final (i, page) in archive.pages.indexed) {
    check(
      sha256
              .convert(File('${cache.path}/$i.jpg').readAsBytesSync())
              .toString() ==
          manifest[page.path],
      'cache bytes $i',
    );
  }
  log.sort((a, b) => (a['us'] as int).compareTo(b['us'] as int));
  var foregroundCount = 0, entryRunning = false;
  for (final e in log) {
    switch (e['kind']) {
      case 'foreground-acquired':
        check(!entryRunning, 'foreground acquired during entry');
        foregroundCount++;
      case 'foreground-release':
        foregroundCount--;
      case 'prep-entry-start':
        check(foregroundCount == 0, 'prep started during foreground read');
        entryRunning = true;
      case 'prep-page':
        entryRunning = false;
    }
  }
  check(foregroundCount == 0 && !entryRunning, 'unfinished intervals');
  File('$output-events.json').writeAsStringSync(jsonEncode(log));
  await archive.close();
  await source.close();
  port.close();
  gate.finish();
  cache.deleteSync(recursive: true);
  print(
    'PASS: $label, ${manifest.length} cache hashes, 5 foreground reads, no overlapping decoder intervals',
  );
}

Future<void> main(List<String> args) async {
  await controlCheck();
  if (args.isNotEmpty) await realCheck(args[0], args[1], args[2]);
}
