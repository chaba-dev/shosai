import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/main.dart';
import 'package:shosai_flutter/reader/pdf/pdfrx_engine.dart';

// Real provider transports, SQLite worker, controller, previews and shelf.
// HTTP is confined to an on-device fixture; credentials and storage are fresh.
// Run each provider/count/trial in its own process, preferably release/profile.
// SHOSAI_SCALE_COUNT, SHOSAI_SCALE_PROVIDER and SHOSAI_SCALE_TRIAL are Dart
// defines. SHOSAI_SCALE_PAGED=true asserts the persistent-paging prototype's
// bounded source retention. No fixture setup or network account is needed.
final class _FixtureHttp extends HttpOverrides {
  _FixtureHttp(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _FixtureClient(super.createHttpClient(context), port);
}

final class _FixtureClient extends Fake implements HttpClient {
  _FixtureClient(this.client, this.port);
  final HttpClient client;
  final int port;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (!{
      'www.googleapis.com',
      'api.dropboxapi.com',
      'content.dropboxapi.com',
    }.contains(url.host)) {
      throw StateError('Synthetic benchmark blocked unexpected URL: $url');
    }
    return client.openUrl(
      method,
      Uri.http('127.0.0.1:$port', url.path, url.queryParameters),
    );
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) => client.close(force: force);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const count = int.fromEnvironment('SHOSAI_SCALE_COUNT', defaultValue: 10000);
  const provider = String.fromEnvironment(
    'SHOSAI_SCALE_PROVIDER',
    defaultValue: 'dropbox',
  );
  const trial = int.fromEnvironment('SHOSAI_SCALE_TRIAL', defaultValue: 1);
  const paged = bool.fromEnvironment('SHOSAI_SCALE_PAGED');
  const largeCover = bool.fromEnvironment(
    'SHOSAI_SCALE_LARGE_COVER',
    defaultValue: true,
  );
  const pauseMs = int.fromEnvironment('SHOSAI_SCALE_PAUSE_MS');

  testWidgets(
    'synthetic single-connection scale',
    (tester) async {
      expect(provider, anyOf('dropbox', 'google-drive'));
      expect(count, greaterThanOrEqualTo(100));
      final rows = <Map<String, Object?>>[];
      final frames = <ui.FrameTiming>[];
      binding.addTimingsCallback(frames.addAll);
      addTearDown(() => binding.removeTimingsCallback(frames.addAll));
      Future<T> measure<T>(String phase, Future<T> Function() run) async {
        final clock = Stopwatch()..start();
        var peakRss = ProcessInfo.currentRss;
        var previous = 0;
        var lag = 0;
        final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
          peakRss = max(peakRss, ProcessInfo.currentRss);
          final now = clock.elapsedMicroseconds;
          lag = max(lag, now - previous - 10000);
          previous = now;
        });
        final firstFrame = frames.length;
        try {
          return await run();
        } finally {
          final elapsed = clock.elapsedMicroseconds;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          timer.cancel();
          final observed = frames.skip(firstFrame).toList();
          final row = <String, Object?>{
            'provider': provider,
            'count': count,
            'trial': trial,
            'paged': paged,
            'phase': phase,
            'ms': elapsed / 1000,
            'peak_sampled_rss_bytes': peakRss,
            'process_peak_rss_bytes': ProcessInfo.maxRss,
            'caller_max_timer_lag_ms': lag / 1000,
            'frames': observed.length,
            'max_build_ms':
                observed.fold<int>(
                  0,
                  (p, f) => max(p, f.buildDuration.inMicroseconds),
                ) /
                1000,
            'max_raster_ms':
                observed.fold<int>(
                  0,
                  (p, f) => max(p, f.rasterDuration.inMicroseconds),
                ) /
                1000,
          };
          rows.add(row);
          // Kept in the native test log as well as integration-driver output.
          // ignore: avoid_print
          print('CONNECTION_SCALE ${jsonEncode(row)}');
        }
      }

      final root = await Directory.systemTemp.createTemp('synthetic-scale-');
      final previousHttp = HttpOverrides.current;
      final previousStorage = FlutterSecureStoragePlatform.instance;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final image = largeCover
          ? (await rootBundle.load(
              'fixtures/connection-scale/cover.png',
            )).buffer.asUint8List()
          : base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
            );
      final cbz = ZipEncoder().encode(
        Archive()..addFile(ArchiveFile('001.png', image.length, image)),
      );
      var listRequests = 0;
      var downloads = 0;
      String name(int i) => 'Synthetic ${i.toString().padLeft(6, '0')}.cbz';
      Map<String, Object?> metadata(int i) => provider == 'dropbox'
          ? {
              '.tag': 'file',
              'id': 'id:$i',
              'name': name(i),
              'path_lower': '/${name(i).toLowerCase()}',
              'path_display': '/${name(i)}',
              'size': cbz.length,
              'rev': 'r$i',
            }
          : {
              'id': '$i',
              'name': name(i),
              'mimeType': 'application/zip',
              'size': '${cbz.length}',
              'version': '1',
              'ownedByMe': true,
              'trashed': false,
            };
      server.listen((request) async {
        try {
          final path = request.uri.path;
          final text = await utf8.decoder.bind(request).join();
          final body = text.startsWith('{')
              ? jsonDecode(text) as Map<String, dynamic>
              : <String, dynamic>{};
          request.response.headers.contentType = ContentType.json;
          if (path == '/oauth2/token') {
            request.response.write(
              jsonEncode({
                'access_token': 'synthetic-only',
                'expires_in': 3600,
              }),
            );
          } else if (path.contains('/list_folder') ||
              path == '/drive/v3/files') {
            listRequests++;
            final start = int.parse(
              (body['cursor'] ??
                      request.uri.queryParameters['pageToken'] ??
                      '0')
                  as String,
            );
            final end = min(count, start + 1000);
            final entries = [for (var i = start; i < end; i++) metadata(i)];
            request.response.write(
              jsonEncode(
                provider == 'dropbox'
                    ? {
                        'entries': entries,
                        'cursor': '$end',
                        'has_more': end < count,
                      }
                    : {
                        'files': entries,
                        if (end < count) 'nextPageToken': '$end',
                      },
              ),
            );
          } else if (path.endsWith('/download') ||
              request.uri.queryParameters['alt'] == 'media') {
            downloads++;
            request.response.headers.contentType = ContentType.binary;
            final range = request.headers.value('range');
            final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range ?? '');
            final start = match == null ? 0 : int.parse(match[1]!);
            final end = match == null || match[2]!.isEmpty
                ? cbz.length
                : min(cbz.length, int.parse(match[2]!) + 1);
            if (start >= cbz.length) {
              request.response.statusCode = 416;
              request.response.headers.set(
                'content-range',
                'bytes */${cbz.length}',
              );
            } else {
              if (match != null) {
                request.response.statusCode = 206;
                request.response.headers.set(
                  'content-range',
                  'bytes $start-${end - 1}/${cbz.length}',
                );
              }
              request.response.add(cbz.sublist(start, end));
            }
          } else if (path.endsWith('/get_metadata') ||
              path.startsWith('/drive/v3/files/')) {
            final key = (body['path'] ?? path.split('/').last) as String;
            request.response.write(
              jsonEncode(metadata(int.parse(key.replaceFirst('id:', '')))),
            );
          } else {
            request.response.statusCode = 500;
            throw StateError('Unexpected synthetic request: $path');
          }
        } finally {
          await request.response.close();
        }
      });
      HttpOverrides.global = _FixtureHttp(server.port);
      const credential = 'shosai.google-drive.synthetic.fixture';
      FlutterSecureStorage.setMockInitialValues({
        credential: jsonEncode({
          'kind': 'android',
          'access_token': 'synthetic-only',
        }),
        'synthetic-dropbox': 'synthetic-only',
      });
      var data = await ShosaiCore.open(root.path, pdfEngine: PdfrxPdfEngine());
      var owner = CoreOwner(data);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await owner.close();
        HttpOverrides.global = previousHttp;
        FlutterSecureStoragePlatform.instance = previousStorage;
        await server.close(force: true);
        await root.delete(recursive: true);
      });
      await data.folders.add(
        LibraryConnection(
          'synthetic',
          'Synthetic $provider',
          provider,
          provider == 'dropbox'
              ? {'credential': 'synthetic-dropbox', 'clientId': 'synthetic'}
              : {'credential': credential},
        ),
      );
      final capture = GlobalKey();
      Future<void> mount() => tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: ShosaiApp(productBridgeFactory: () => owner.bridge()),
        ),
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      final firstVisibleClock = Stopwatch();
      final firstVisible = <String, Object?>{};
      var opening = 'initial';
      Future<void> ready(int visible) async {
        final deadline = DateTime.now().add(const Duration(minutes: 15));
        while (DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 16));
          if (find.byType(LibraryCollection).evaluate().isNotEmpty) {
            final current = model();
            if (firstVisibleClock.isRunning &&
                !firstVisible.containsKey(opening) &&
                (current.provisional.isNotEmpty || current.shelfLength > 0)) {
              firstVisible[opening] = {
                'ms': firstVisibleClock.elapsedMicroseconds / 1000,
                'provisional': current.provisional.length,
                'retained_sources': current.sourceFiles.length,
                'still_loading': current.loading,
              };
            }
            if (current.loaded && !current.loading && !current.busy) {
              expect(current.bookCount, count, reason: current.sourceWarning);
              if (current.editions?.length == visible &&
                  current.sourceFiles.every((f) => f.preview != null)) {
                expect(
                  current.sourceFiles.every((f) => f.preview!.hasCover),
                  true,
                  reason: 'Every loaded synthetic CBZ must decode a cover',
                );
                return;
              }
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Synthetic shelf did not settle');
      }

      Future<void> captureState(String state) async {
        if (pauseMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: pauseMs));
        }
        final path = Platform.environment['SHOSAI_SCALE_ARTIFACTS'];
        if (path == null) return;
        final boundary =
            capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final rendered = await boundary.toImage(pixelRatio: 2);
        final bytes = await rendered.toByteData(format: ui.ImageByteFormat.png);
        rendered.dispose();
        await Directory(path).create(recursive: true);
        await File(
          '$path/$provider-$count-$state.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      }

      await measure('initial_shelf_and_previews', () async {
        firstVisibleClock.start();
        await mount();
        await ready(50);
      });
      expect(data.folders.scanWarnings, isEmpty);
      expect((await data.folders.list()).length, 1);
      expect(model().sourceFiles.length, paged ? 50 : count);
      await captureState('first');
      final recordingPath = Platform.environment['SHOSAI_SCALE_RECORD'];
      if (recordingPath != null) {
        final recording = await Process.start('ffmpeg', [
          '-y',
          '-f',
          'x11grab',
          '-framerate',
          '12',
          '-video_size',
          '1280x1024',
          '-draw_mouse',
          '1',
          '-i',
          Platform.environment['DISPLAY']!,
          '-c:v',
          'libx264',
          '-preset',
          'ultrafast',
          '-pix_fmt',
          'yuv420p',
          '-t',
          '60',
          recordingPath,
        ]);
        unawaited(recording.stdout.drain<void>());
        unawaited(recording.stderr.drain<void>());
        addTearDown(() async {
          recording.stdin.writeln('q');
          await recording.stdin.flush();
          await recording.exitCode;
        });
      }
      Future<void> pointer(Offset from, Offset to) async {
        for (var step = 0; step <= 12; step++) {
          final point = Offset.lerp(from, to, step / 12)!;
          final result = await Process.run('xdotool', [
            'mousemove',
            '--sync',
            '${point.dx.round()}',
            '${point.dy.round()}',
          ]);
          expect(result.exitCode, 0);
          await tester.pump(const Duration(milliseconds: 30));
        }
      }

      final listings = listRequests;
      await measure('append_and_previews', () async {
        final scrolling = find.descendant(
          of: find.byType(LibraryCollection),
          matching: find.byType(Scrollable),
        );
        final position = tester
            .state<ScrollableState>(scrolling.first)
            .position;
        if (recordingPath != null) {
          final rect = tester.getRect(find.byType(LibraryCollection));
          await pointer(const Offset(50, 80), const Offset(550, 80));
          await pointer(const Offset(550, 80), rect.center);
          for (
            var step = 0;
            step < 100 &&
                !model().loadingMore &&
                model().editions!.length == 50;
            step++
          ) {
            expect((await Process.run('xdotool', ['click', '5'])).exitCode, 0);
            await tester.pump(const Duration(milliseconds: 30));
          }
        } else {
          position.jumpTo(position.maxScrollExtent);
        }
        final offset = position.pixels;
        expect(offset, greaterThan(0));
        await ready(100);
        if (paged) {
          expect(
            tester.state<ScrollableState>(scrolling.first).position.pixels,
            closeTo(offset, 0.1),
            reason: 'Preview regrouping must preserve the scrolled shelf',
          );
        }
      });
      expect(model().sourceFiles.length, paged ? 100 : count);
      expect(listRequests, listings, reason: 'Appending must not rescan');
      await captureState('appended');
      await measure('search', () async {
        if (recordingPath != null) {
          final input = find
              .descendant(
                of: find.byType(LibraryHeader),
                matching: find.byType(EditableText),
              )
              .first;
          final center = tester.getCenter(input);
          final collection = tester.getRect(find.byType(LibraryCollection));
          await pointer(collection.center, center);
          expect(
            (await Process.run('xdotool', [
              'click',
              '1',
              'type',
              '--delay',
              '60',
              'Synthetic 00009',
            ])).exitCode,
            0,
          );
        } else {
          tester
              .widget<LibraryHeader>(find.byType(LibraryHeader))
              .onQueryChanged('Synthetic 00009');
        }
        await ready(10);
      });
      expect(model().sourceFiles.length, 10);
      expect(model().editions!.map((e) => e.displayFile.title), [
        for (var i = 90; i < 100; i++)
          'Synthetic ${i.toString().padLeft(6, '0')}',
      ]);
      expect(listRequests, listings, reason: 'Paging/search must not rescan');
      expect(
        tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(LibraryCollection),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position
            .pixels,
        0,
        reason: 'A new search must start at the top',
      );
      await captureState('search');
      if (recordingPath != null) {
        await tester.pump(const Duration(seconds: 2));
      }
      await tester.pumpWidget(const SizedBox());
      await owner.close();
      await measure('reopen_shelf', () async {
        opening = 'reopen';
        firstVisibleClock.reset();
        data = await ShosaiCore.open(root.path, pdfEngine: PdfrxPdfEngine());
        owner = CoreOwner(data);
        await mount();
        await ready(50);
      });
      final disk = await data.store.read((db) {
        db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
        return db.select('PRAGMA user_version').single.columnAt(0);
      });
      rows.add({
        'phase': 'final',
        'provider': provider,
        'count': count,
        'trial': trial,
        'paged': paged,
        'schema': disk,
        'book_limit': core.maxDiscoveredBooks,
        'entry_limit': core.maxDiscoveryEntries,
        'large_cover': largeCover,
        'source_image_bytes': image.length,
        'cbz_bytes': cbz.length,
        'database_bytes': await File('${root.path}/library.sqlite3').length(),
        'list_requests': listRequests,
        'download_requests': downloads,
        'retained_sources': model().sourceFiles.length,
        'first_visible': firstVisible,
      });
      binding.reportData = {'connection_scale': rows};
      // ignore: avoid_print
      print('CONNECTION_SCALE ${jsonEncode(rows.last)}');
    },
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
