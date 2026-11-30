import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' hide Row;
import 'package:shosai_flutter/core/download_storage.dart';
import 'package:shosai_flutter/library/view.dart';

import '../support/production_shell_harness.dart';

class _Bridge extends HarnessBridge implements DownloadStorageHost {
  _Bridge(this.downloads)
    : super(books: harnessLibraryBooks(), covers: harnessCovers());

  @override
  final BookFileCache downloads;
}

void main() {
  setUpAll(loadHarnessFonts);

  for (final (name, size) in const [
    ('desktop', Size(1280, 900)),
    ('phone', Size(390, 2400)),
  ]) {
    testWidgets('Storage shows the space used and saves the download limit '
        'and unread removal on this device ($name)', (tester) async {
      final (directory, store) = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('storage');
        return (directory, await Store.open('${directory.path}/s.sqlite3'));
      }))!;
      final downloads = BookFileCache(store, '${directory.path}/cache');
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await store.close();
          await directory.delete(recursive: true);
        });
      });
      Future<void> settle() async {
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
      }

      HarnessView(size: size).apply(tester);
      final bridge = _Bridge(downloads);
      await tester.pumpWidget(
        productionShell(
          home: ProductShell(
            bridgeFactory: () => bridge,
            readerBuilder: (_, _, _, _, _, _, _, _, _, _) => const SizedBox(),
          ),
        ),
      );
      await settle();
      await tester.tap(find.text('Settings').last);
      await settle();
      if (name == 'desktop') {
        await tester.tap(find.byKey(const ValueKey('settings-tab-storage')));
        await settle();
      } else {
        expect(
          find.byKey(const ValueKey('settings-tab-storage')),
          findsNothing,
        );
      }
      final limit = find.byKey(const ValueKey('settings-storage-limit'));
      await tester.ensureVisible(limit);
      await settle();
      expect(
        find.descendant(of: limit, matching: find.text('256 MB')),
        findsOneWidget,
      );
      expect(find.textContaining('0 MB used.'), findsOneWidget);

      await tester.tap(limit);
      await settle();
      await tester.tap(find.text('1 GB').last);
      await settle();
      await tester.tap(find.text('Remove downloads unread for 30 days'));
      await settle();

      DownloadStorage? saved;
      downloads.storage().then((value) => saved = value);
      await settle();
      expect(saved, (limit: 1024 * 1024 * 1024, removeUnread: false, used: 0));
      expect(
        find.descendant(of: limit, matching: find.text('1 GB')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
