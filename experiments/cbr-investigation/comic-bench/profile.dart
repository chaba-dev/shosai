import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:shosai_cbz/shosai_cbz.dart';

class Counted implements CbzSource {
  Counted(this.source);
  final CbzSource source;
  int bytes = 0, reads = 0;
  @override
  int get size => source.size;
  @override
  Future<int> read(Uint8List b, int p, int n) async {
    final got = await source.read(b, p, n);
    bytes += got;
    reads++;
    return got;
  }
}

Future<void> main(List<String> args) async {
  final file = File(args[1]);
  final result = <String, Object?>{
    'mode': args[0],
    'file': file.uri.pathSegments.last,
  };
  final timer = Timer(const Duration(seconds: 180), () {
    result['budgetExceeded'] = true;
    result['rssPeak'] = ProcessInfo.maxRss;
    print('PROFILE_RESULT ${jsonEncode(result)}');
    exit(2);
  });
  final watch = Stopwatch()..start();
  double lap() {
    final ms = watch.elapsedMicroseconds / 1000;
    watch.reset();
    return ms;
  }

  try {
    if (args[0] == 'hash') {
      final copy = await file.copy('${file.path}.copy');
      result['fileCopyMs'] = lap();
      final input = file.openSync();
      final output = copy.openSync(mode: FileMode.writeOnly);
      while (true) {
        final chunk = input.readSync(64 * 1024);
        if (chunk.isEmpty) break;
        output.writeFromSync(chunk);
      }
      output.flushSync();
      output.closeSync();
      input.closeSync();
      result['copyNoHashMs'] = lap();
      final digest = await sha256.bind(file.openRead()).first;
      result['hashMs'] = lap();
      result['sha256'] = '$digest';
      await copy.delete();
    } else {
      final input = await file.open();
      final counted = Counted(CbzFileSource(input, await input.length()));
      final archive = await CbzArchive.open(
        file.path.endsWith('.cbr')
            ? CbzFileSource(input, await input.length())
            : counted,
      );
      result['indexMs'] = lap();
      await archive.pageBytes(0);
      result['firstBytesMs'] = lap();
      final turns = <double>[];
      for (var p = 1; p <= 5; p++) {
        await archive.pageBytes(p);
        turns.add(lap());
      }
      result['turnBytesMs'] = turns;
      result['stage'] = 'far';
      result['farPage'] = archive.pages.length * 9 ~/ 10 + 1;
      await archive.pageBytes(archive.pages.length * 9 ~/ 10);
      result['farBytesMs'] = lap();
      await archive.pageBytes(0);
      result['backBytesMs'] = lap();
      print('ACCESS ${jsonEncode(result)}');
      final probes = Stopwatch()..start();
      result['stage'] = 'probes';
      final before = counted.bytes;
      for (var p = 0; p < archive.pages.length; p++) {
        await archive.pageSize(p);
        result['probedPages'] = p + 1;
        result['probeMs'] = probes.elapsedMicroseconds / 1000;
        if (p % 50 == 0) print('PROGRESS ${p + 1} ${result['probeMs']}');
      }
      result['readBytes'] = counted.bytes;
      result['probeReadBytes'] = counted.bytes - before;
      result['reads'] = counted.reads;
      await archive.close();
      await input.close();
      result['stage'] = 'complete';
    }
  } catch (e) {
    result['error'] = '$e';
  }
  timer.cancel();
  result['rssPeak'] = ProcessInfo.maxRss;
  print('PROFILE_RESULT ${jsonEncode(result)}');
}
