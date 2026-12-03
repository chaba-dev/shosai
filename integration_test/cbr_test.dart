import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/reader/pdf/pdfrx_engine.dart';

import '../test/support/production_shell_harness.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final (name, size) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    testWidgets('CBR filter, page turn and saved progress on $name', (
      tester,
    ) async {
      const captureDir = String.fromEnvironment('CBR_ARTIFACTS');
      HarnessView(size: size).apply(tester);
      await binding.setSurfaceSize(size);
      addTearDown(() => binding.setSurfaceSize(null));
      late Directory directory;
      late ShosaiCore core;
      late CoreOwner owner;
      late ApplicationBridge records;
      late int bookId;
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp('cbr-reader-');
        core = await ShosaiCore.open(
          directory.path,
          pdfEngine: PdfrxPdfEngine(),
        );
        owner = CoreOwner(core);
        records = owner.bridge();
        final report = await records.importPaths(
          pathKeys: [
            File('fixtures/cbr/sample-rar5.cbr').absolute.path,
            File('fixtures/cbz/sample-manga.cbz').absolute.path,
          ],
          managed: true,
          cancellationId: records.createCancellation(),
        );
        expect(report.items.every((item) => item.error == null), isTrue);
        bookId = report.items.first.book!.bookId;
        await records.saveReaderSettings(
          value: const FlutterReaderSettings(
            continuous: false,
            theme: 'light',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 0,
            twoPages: false,
            zonesHintDismissed: true,
          ),
        );
        await loadHarnessFonts();
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await tester.pumpWidget(const SizedBox());
          await owner.close();
          await directory.delete(recursive: true);
        });
      });

      Future<void> until(bool Function() ready) async {
        for (var i = 0; i < 100 && !ready(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(
          ready(),
          isTrue,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((text) => text.data ?? text.textSpan?.toPlainText())
              .join(' | '),
        );
        await tester.pump(const Duration(milliseconds: 300));
      }

      LibraryCollection library() =>
          tester.widget<LibraryCollection>(find.byType(LibraryCollection));
      bool libraryReady() =>
          find.byType(LibraryCollection).evaluate().isNotEmpty &&
          !library().model.loading &&
          !library().model.busy;
      Future<void> capture(String state) async {
        if (captureDir.isEmpty) return;
        final bytes = await captureHarnessPng(tester, pixelRatio: 2);
        await tester.runAsync(() async {
          await Directory(captureDir).create(recursive: true);
          await File('$captureDir/$name-$state.png').writeAsBytes(bytes);
        });
      }

      await tester.pumpWidget(
        productionApp(bridgeFactory: owner.bridge, locale: const Locale('en')),
      );
      await until(libraryReady);
      await tester.tap(find.text('CBR').hitTestable().first);
      await until(
        () => libraryReady() && library().model.format == FlutterBookFormat.cbr,
      );
      expect(library().model.books.map((book) => book.format), [
        FlutterBookFormat.cbr,
      ]);
      await until(() => library().model.covers[bookId] != null);
      await capture('shelf');

      await tester.tap(find.text('Sample Manga').hitTestable().first);
      // The matching CBZ is a possible edition, so the existing chooser
      // asks which file to read. The active filter exposes only the CBR.
      await until(() => find.text('sample-rar5.cbr').evaluate().isNotEmpty);
      expect(find.text('sample-manga.cbz'), findsNothing);
      await tester.tap(find.text('sample-rar5.cbr'));
      await until(() => harnessReaderPageReady(tester));
      expect(find.byKey(const ValueKey('reader-header-search')), findsNothing);
      await revealReaderChrome(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await capture('reader');
      // ComicInfo marks this manga right-to-left: the left zone advances.
      final area = tester.getRect(
        find.byKey(const ValueKey('reader-page-tap-area')),
      );
      await tester.tapAt(Offset(area.left + area.width * .1, area.center.dy));
      await until(() => find.textContaining('2 of 10').evaluate().isNotEmpty);
      await revealReaderChrome(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(
        size.width >= 1200
            ? find.byTooltip('Library').hitTestable()
            : find.byKey(const ValueKey('reader-header-back')).hitTestable(),
      );
      await until(libraryReady);
      final state = await tester.runAsync(
        () => records.loadReadingState(
          bookId: bookId,
          cancellationId: records.createCancellation(),
        ),
      );
      expect(state?.unit, BigInt.one);
      // No explicit override: the direction still follows ComicInfo.
      expect(state?.rightToLeft, isNull);
      expect(tester.takeException(), isNull);
    });
  }
}
