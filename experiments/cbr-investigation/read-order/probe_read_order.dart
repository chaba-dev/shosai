import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:shosai_cbz/shosai_cbz.dart';

// Isolate the order of the two adjacent-page prefetch requests. No background
// preparation or UI is involved; use identical fresh decoder state per case.
Future<void> main(List<String> args) async {
  final root = args.single;
  final expected =
      (jsonDecode(File('$root/big500-page-hashes.json').readAsStringSync())
              as Map)
          .cast<String, String>();
  for (var repeat = 0; repeat < 2; repeat++) {
    for (final backwardsFirst in [false, true]) {
      final file = await File('$root/big500-solid.cbr').open();
      final archive = await CbzArchive.open(
        CbzFileSource(file, await file.length()),
      );
      final rows = <Map<String, Object>>[];
      final sequence = [
        0,
        1,
        if (backwardsFirst) ...[0, 2] else ...[2, 0],
      ];
      for (final page in sequence) {
        final clock = Stopwatch()..start();
        final bytes = await archive.pageBytes(page);
        final micros = clock.elapsedMicroseconds;
        if (sha256.convert(bytes).toString() !=
            expected['page${page + 1}.jpg']) {
          throw StateError('wrong page $page');
        }
        rows.add({'pageIndex': page, 'readUs': micros});
      }
      print(
        jsonEncode({
          'repeat': repeat + 1,
          'backwardsFirst': backwardsFirst,
          'reads': rows,
        }),
      );
      await archive.close();
      await file.close();
    }
  }
}
