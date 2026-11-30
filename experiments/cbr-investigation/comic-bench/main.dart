import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_flutter/reader/cbz/engine.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final root = Platform.environment['COMIC_BENCH']!;
  final file = Platform.environment['COMIC_FILE']!;
  final path = '$root/$file';
  final snapshot = '$root/snapshot';
  final result = <String, Object?>{
    'file': file,
    'rssStart': ProcessInfo.currentRss,
  };
  final budget = Timer(const Duration(seconds: 180), () {
    result['budgetExceeded'] = true;
    result['rssPeak'] = ProcessInfo.maxRss;
    print('COMIC_RESULT ${jsonEncode(result)}');
    exit(2);
  });
  final total = Stopwatch()..start();
  final clock = Stopwatch()..start();
  double lap() {
    final ms = clock.elapsedMicroseconds / 1000;
    clock.reset();
    return ms;
  }

  try {
    await copyAndFingerprint(path, snapshot);
    result['snapshotMs'] = lap();
    final input = await File(snapshot).open();
    final archive = await CbzArchive.open(
      CbzFileSource(input, await input.length()),
    );
    await archive.comicInfo();
    await archive.close();
    await input.close();
    result['admissionMs'] = lap();
    print('OPENING $file');
    result['stage'] = 'engineOpen';
    final doc = await CbzPageDocument.open(snapshot);
    result['engineOpenMs'] = lap();
    result['pages'] = doc.pageCount;
    result['rssOpen'] = ProcessInfo.currentRss;
    for (var p = 0; p < doc.pageCount; p++) {
      final big = file.startsWith('big500');
      final w = big ? 2400.0 : 1600.0, h = big ? 3600.0 : 2400.0;
      final size = doc.pageSize(p);
      if (size.width != (p % 17 == 0 ? h : w) ||
          size.height != (p % 17 == 0 ? w : h)) {
        throw StateError('wrong geometry at page $p: $size');
      }
    }
    final first = await doc.render(0, .5);
    if (first.pixels.length != first.width * first.height * 4)
      throw StateError('bad raster');
    result['firstRenderMs'] = lap();
    result['firstPageMs'] = total.elapsedMicroseconds / 1000;
    final turns = <double>[];
    for (var p = 1; p <= 5; p++) {
      await doc.render(p, .5);
      turns.add(lap());
    }
    result['turnMs'] = turns;
    result['farPage'] = doc.pageCount * 9 ~/ 10 + 1;
    await doc.render(doc.pageCount * 9 ~/ 10, .5);
    result['farMs'] = lap();
    await doc.render(0, .5);
    result['backMs'] = lap();
    result['rssAfter'] = ProcessInfo.currentRss;
    result['rssPeak'] = ProcessInfo.maxRss;
    result['stage'] = 'complete';
    await doc.dispose();
  } catch (e, st) {
    result['error'] = '$e';
    result['stack'] = '$st';
  }
  if (await File(snapshot).exists()) await File(snapshot).delete();
  budget.cancel();
  print('COMIC_RESULT ${jsonEncode(result)}');
  exit(result.containsKey('error') ? 1 : 0);
}
