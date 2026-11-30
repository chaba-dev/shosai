/// Offline range/cover accounting with a generated 1200×1800, 100-page CBZ.
/// No real book, account or filesystem library is accessed.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:shosai_core/shosai_core.dart';

Uint8List syntheticPng() {
  const width = 1200;
  const height = 1800;
  final raw = Uint8List(height * (1 + width * 3));
  var position = 0;
  // Deterministic geometric bands, not real artwork; compression and thumbnail
  // size are properties of this fixture, not estimates of anyone's manga.
  for (var y = 0; y < height; y++) {
    raw[position++] = 0;
    for (var x = 0; x < width; x++) {
      raw[position++] = (x ~/ 12 * 17) % 256;
      raw[position++] = (y ~/ 20 * 31) % 256;
      raw[position++] = ((x ~/ 80 + y ~/ 80) % 2) * 255;
    }
  }
  final result = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final body = [...ascii.encode(type), ...data];
    final length = ByteData(4)..setUint32(0, data.length);
    final crc = ByteData(4)..setUint32(0, getCrc32(body));
    result.add(length.buffer.asUint8List());
    result.add(body);
    result.add(crc.buffer.asUint8List());
  }

  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  chunk('IHDR', header.buffer.asUint8List());
  chunk('IDAT', zlib.encode(raw));
  chunk('IEND', []);
  return result.takeBytes();
}

final class SyntheticLocation implements LibraryLocation {
  SyntheticLocation(this.bytes);
  final Uint8List bytes;
  int requests = 0;
  int transferred = 0;
  @override
  String get id => 'synthetic';
  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();
  @override
  Future<LocationEntry> stat(
    String key, {
    CancellationToken? cancellation,
  }) async => LocationEntry(
    key: key,
    name: key,
    isDirectory: false,
    size: bytes.length,
  );
  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) async* {
    final stop = (end ?? bytes.length).clamp(start, bytes.length);
    requests++;
    transferred += stop - start;
    yield Uint8List.sublistView(bytes, start, stop);
  }

  @override
  Future<LocationEntry> write(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  }) => throw UnsupportedError('Synthetic read-only source');
}

Future<void> main() async {
  final png = syntheticPng();
  final zip = Archive();
  zip.add(
    ArchiveFile.bytes(
      'ComicInfo.xml',
      utf8.encode(
        '<ComicInfo><Title>Synthetic geometry</Title><Writer>Synthetic artist</Writer><Manga>YesAndRightToLeft</Manga></ComicInfo>',
      ),
    ),
  );
  for (var i = 0; i < 100; i++) {
    zip.add(
      ArchiveFile.noCompress(
        '${i.toString().padLeft(3, '0')}.png',
        png.length,
        png,
      ),
    );
  }
  final bytes = Uint8List.fromList(ZipEncoder().encode(zip));
  final location = SyntheticLocation(bytes);
  final watch = Stopwatch()..start();
  final preview = await const CbzPreviewer().preview(
    location,
    LocationEntry(
      key: 'synthetic.cbz',
      name: 'synthetic.cbz',
      isDirectory: false,
      size: bytes.length,
    ),
  );
  watch.stop();
  if (preview.title != 'Synthetic geometry' || preview.cover == null) {
    throw StateError('Synthetic preview failed');
  }
  stdout.writeln(
    jsonEncode({
      'fixture':
          'synthetic geometry, 1200x1800 RGB, 100 uncompressed PNG ZIP entries',
      'archive_bytes': bytes.length,
      'page_png_bytes': png.length,
      'range_requests': location.requests,
      'range_bytes': location.transferred,
      'thumbnail_png_bytes': preview.cover!.length,
      'preview_ms': watch.elapsedMicroseconds / 1000,
      'rss_bytes': ProcessInfo.currentRss,
      'peak_rss_bytes': ProcessInfo.maxRss,
    }),
  );
}
