import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:shosai_rar/shosai_rar.dart';
import 'package:shosai_cbz/shosai_cbz.dart';

class Input implements RarByteSource {
  Input(this.file) : length = file.lengthSync();
  final RandomAccessFile file;
  @override
  final int length;
  @override
  Uint8List read(int offset, int count) {
    file.setPositionSync(offset);
    final bytes = file.readSync(count);
    if (bytes.length != count) throw StateError('short input');
    return bytes;
  }
}

// Only handles our immutable JPEG-only fixtures; not a production cache API.
Future<void> prepare((String, String, int, bool, SendPort) args) async {
  final (path, output, pauseMs, priority, replies) = args;
  void send(String kind, Map<String, Object?> data) =>
      replies.send({'kind': kind, 'us': Timeline.now, ...data});
  final permits = priority ? ReceivePort() : null;
  final iterator = permits == null ? null : StreamIterator(permits);
  final file = File(path).openSync();
  try {
    final archive = RarArchive.open(
      [Input(file)],
      limits: const RarLimits(
        maxEntryBytes: 128 * 1024 * 1024,
        maxTotalBytes: 2 * 1024 * 1024 * 1024,
      ),
    );
    final entries = archive.entries.where((e) => !e.isDirectory).toList();
    final reading = List.of(entries)
      ..sort((a, b) => compareNatural(a.name, b.name));
    final indexes = {for (final (i, e) in reading.indexed) e.name: i};
    var count = 0, total = 0;
    send('prep-start', {'pages': entries.length});
    for (final entry in entries) {
      if (iterator != null) {
        send('prep-ready', {'port': permits!.sendPort});
        if (!await iterator.moveNext()) throw StateError('permit port closed');
      }
      final page = indexes[entry.name]!;
      if (entry.name != 'page${page + 1}.jpg')
        throw StateError('unexpected fixture');
      send('prep-entry-start', {'page': page});
      final bytes = entry.read(); // Full CRC verification before publishing.
      if (imageSizeFromHeader(bytes) == null) throw StateError('bad image');
      final destination = File('$output/$page.part');
      destination.writeAsBytesSync(bytes);
      destination.renameSync('$output/$page.jpg');
      total += bytes.length;
      count++;
      send('prep-page', {'page': page, 'completed': count, 'bytes': total});
      if (pauseMs > 0)
        await Future<void>.delayed(Duration(milliseconds: pauseMs));
    }
    send('prep-complete', {'pages': count, 'bytes': total});
  } catch (e, st) {
    send('prep-error', {'error': '$e', 'stack': '$st'});
  } finally {
    await iterator?.cancel();
    permits?.close();
    file.closeSync();
  }
}
