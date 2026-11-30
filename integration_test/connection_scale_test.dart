/// Offline production collection rendering, isolated from discovery/SQLite.
/// Run with `flutter drive --driver integration_test/driver.dart
/// --target integration_test/connection_scale_test.dart -d linux --profile`.
/// The model holds N unopened sources and a 50-edition page, as production does.
/// Both first-page and late-page source lookups are exercised; no real library
/// or credentials are opened. These are renderer costs, not library-open times.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/main.dart';

import '../scripts/benchmark_connections.dart' as fixture;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [10000, 100000, 1000000]) {
    testWidgets('synthetic collection $count', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      await binding.setSurfaceSize(const Size(1280, 800));
      final sources = [
        for (var i = 0; i < count; i++)
          LibrarySourceFile('synthetic', 'Synthetic', fixture.entry(i)),
      ];
      final captureKey = GlobalKey();
      for (final layout in FlutterLibraryLayout.values) {
        for (final latePage in [false, true]) {
          final offset = latePage ? count - 50 : 0;
          final editions = [
            for (final source in sources.skip(offset).take(50))
              core.BookEdition(source.entry.key, [
                core.EditionFile(
                  key: source.entry.key,
                  title: source.title,
                  author: null,
                  format: core.BookFormat.cbz,
                  name: source.entry.name,
                  source: source.source,
                  size: source.entry.size,
                  hasCover: false,
                  publication: const core.PublicationMetadata(),
                  locator: source.locator,
                ),
              ]),
          ];
          final frames = <ui.FrameTiming>[];
          void timings(List<ui.FrameTiming> batch) => frames.addAll(batch);
          binding.addTimingsCallback(timings);
          final clock = Stopwatch()..start();
          await tester.pumpWidget(
            ShosaiShell(
              home: RepaintBoundary(
                key: captureKey,
                child: Scaffold(
                  body: LibraryCollection(
                    key: ValueKey('$count-${layout.name}-$latePage'),
                    model: LibraryModel(
                      sourceFiles: sources,
                      editions: editions,
                      loaded: true,
                      layout: layout,
                      bookCount: count,
                    ),
                    openBook: (_) {},
                    openNotes: () {},
                    removeBook: (_) {},
                    loadMore: () {},
                    retryPaging: () {},
                    loadCover: (_) => false,
                    retry: () {},
                    addFirstBooks: () {},
                    cancelImport: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          clock.stop();
          expect(find.text(editions.first.displayFile.title), findsWidgets);
          // Drain batched mount timings before measuring scrolling separately.
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 500)),
          );
          frames.clear();
          final scrollable = find
              .descendant(
                of: find.byType(LibraryCollection),
                matching: find.byType(Scrollable),
              )
              .first;
          for (var i = 0; i < 12; i++) {
            await tester.drag(scrollable, Offset(0, i < 6 ? -200 : 200));
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pumpAndSettle();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 500)),
          );
          binding.removeTimingsCallback(timings);
          List<double> percentiles(List<int> values) {
            values.sort();
            if (values.isEmpty) return [];
            return [
              for (final p in [.5, .95, .99, 1.0])
                values[math.min(
                      values.length - 1,
                      (p * values.length).floor(),
                    )] /
                    1000,
            ];
          }

          final result = {
            'count': count,
            'layout': layout.name,
            'late_page': latePage,
            'mount_ms': clock.elapsedMicroseconds / 1000,
            'frames': frames.length,
            'build_ms_p50_p95_p99_max': percentiles([
              for (final f in frames) f.buildDuration.inMicroseconds,
            ]),
            'raster_ms_p50_p95_p99_max': percentiles([
              for (final f in frames) f.rasterDuration.inMicroseconds,
            ]),
            'rss_bytes': ProcessInfo.currentRss,
            'peak_rss_bytes': ProcessInfo.maxRss,
          };
          // ignore: avoid_print
          print('CONNECTION_RENDER ${jsonEncode(result)}');
          final artifacts = Platform.environment['SHOSAI_SCALE_ARTIFACTS'];
          if (artifacts != null && count == 10000 && !latePage) {
            await Directory(artifacts).create(recursive: true);
            final boundary =
                captureKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 2);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            image.dispose();
            await File(
              '$artifacts/${layout.name}.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
          }
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox());
      tester.view.reset();
    }, timeout: const Timeout(Duration(minutes: 15)));
  }
}
