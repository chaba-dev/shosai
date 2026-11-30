import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';
import 'package:shosai_rar/shosai_rar.dart';
import 'package:shosai_cbz/shosai_cbz.dart';

class Source implements RarByteSource {
  Source(this.file) : length = file.lengthSync();
  final RandomAccessFile file;
  @override
  final int length;
  int bytes = 0, reads = 0;
  @override
  Uint8List read(int p, int n) {
    file.setPositionSync(p);
    bytes += n;
    reads++;
    return file.readSync(n);
  }
}

void main(List<String> args) {
  if (args.length > 1 && args[1] == 'scan') {
    for (final order in ['archive', 'natural']) {
      final source = Source(File(args[0]).openSync());
      final archive = RarArchive.open(
        [source],
        limits: const RarLimits(
          maxEntries: 10000,
          maxEntryBytes: 128 * 1024 * 1024,
          maxTotalBytes: 2 * 1024 * 1024 * 1024,
          maxHeaderBytes: 16 * 1024 * 1024,
        ),
      );
      final pages = archive.entries.toList();
      if (order == 'natural')
        pages.sort((a, b) => compareNatural(a.name, b.name));
      final before = source.bytes;
      final clock = Stopwatch()..start();
      for (final page in pages) {
        if (imageSizeFromHeader(page.read()) == null)
          throw StateError('bad image');
      }
      print(
        jsonEncode({
          'file': args[0],
          'order': order,
          'pages': pages.length,
          'readBytes': source.bytes - before,
          'ms': clock.elapsedMicroseconds / 1000,
        }),
      );
      source.file.closeSync();
    }
    return;
  }
  final source = Source(File(args[0]).openSync());
  final archive = RarArchive.open(
    [source],
    limits: const RarLimits(
      maxEntries: 10000,
      maxEntryBytes: 128 * 1024 * 1024,
      maxTotalBytes: 2 * 1024 * 1024 * 1024,
      maxHeaderBytes: 16 * 1024 * 1024,
    ),
  );
  final pages = archive.entries.toList()
    ..sort((a, b) => compareNatural(a.name, b.name));
  for (final p in [0, 1, 2, pages.length * 9 ~/ 10, 0]) {
    final before = source.bytes;
    final clock = Stopwatch()..start();
    final data = pages[p].read();
    print(
      jsonEncode({
        'file': args[0],
        'page': p + 1,
        'encodedBytes': data.length,
        'readBytes': source.bytes - before,
        'ms': clock.elapsedMicroseconds / 1000,
      }),
    );
  }
  source.file.closeSync();
}
