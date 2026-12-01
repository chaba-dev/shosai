import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shosai_rar/shosai_rar.dart';

class Source implements RarByteSource {
  Source(this.file) : length = file.lengthSync();
  final RandomAccessFile file;
  @override
  final int length;
  int bytes = 0;
  @override
  Uint8List read(int offset, int length) {
    bytes += length;
    file.setPositionSync(offset);
    return file.readSync(length);
  }
}

void main(List<String> args) {
  final root = args[0];
  final fixture = args.length > 1 ? args[1] : 'big500';
  final repeats = args.length > 2 ? int.parse(args[2]) : 3;
  final expected = (jsonDecode(File('$root/$fixture-page-hashes.json').readAsStringSync()) as Map).cast<String, String>();
  for (var repeat = 0; repeat < repeats; repeat++) {
    final file = File('$root/$fixture-solid.cbr').openSync();
    try {
      final source = Source(file);
      final archive = RarArchive.open([source]);
      for (final page in [1, 2, 3, 1, 4]) {
        final index = archive.entries.indexWhere((e) => e.name == 'page$page.jpg');
        source.bytes = 0;
        final clock = Stopwatch()..start();
        final bytes = archive.entries[index].read();
        final elapsed = clock.elapsedMicroseconds;
        if (sha256.convert(bytes).toString() != expected['page$page.jpg']) throw StateError('page $page hash');
        print(jsonEncode({'repeat': repeat + 1, 'fixture': fixture, 'page': page,
          'physicalIndex': index, 'readUs': elapsed, 'sourceBytes': source.bytes,
          'outputBytes': bytes.length, 'peakRss': ProcessInfo.maxRss}));
      }
    } finally {
      file.closeSync();
    }
  }
}
