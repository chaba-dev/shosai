import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' hide Row;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/download_storage.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/library/storage_controller.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

import '../support/production_shell_harness.dart';

class _Bridge extends HarnessBridge implements DownloadStorageHost {
  _Bridge(this.downloads)
    : super(books: harnessLibraryBooks(), covers: harnessCovers());

  final BookFileCache downloads;

  @override
  Future<DownloadStorage> downloadStorage() => downloads.storage();

  @override
  Future<void> setDownloadLimit(int limit) => downloads.setLimit(limit);

  @override
  Future<void> setRemoveUnreadDownloads(bool remove) =>
      downloads.setRemoveUnread(remove);
}

/// Saved settings behind a switch that can refuse writes, as a full
/// preference table does.
final class _Host implements DownloadStorageHost {
  DownloadStorage saved = (
    limit: downloadLimits.first,
    removeUnread: true,
    used: 0,
  );
  bool refuseWrites = false;

  /// Refuses only the switch, as when its row would be the one too many.
  bool refuseRemoveUnread = false;

  /// While set, writes wait for it, so other operations overlap them.
  Completer<void>? hold;
  int writes = 0;

  @override
  Future<DownloadStorage> downloadStorage() async => saved;

  @override
  Future<void> setDownloadLimit(int limit) async {
    writes++;
    await hold?.future;
    if (refuseWrites) throw StateError('full');
    saved = (limit: limit, removeUnread: saved.removeUnread, used: saved.used);
  }

  @override
  Future<void> setRemoveUnreadDownloads(bool remove) async {
    writes++;
    await hold?.future;
    if (refuseWrites || refuseRemoveUnread) throw StateError('full');
    saved = (limit: saved.limit, removeUnread: remove, used: saved.used);
  }
}

/// A source registered as Dropbox, read from a local folder.
final class _Provider implements ConnectionProvider {
  @override
  String get id => 'dropbox';
  @override
  Future<LibraryConnection?> setup(String connectionId) async => null;
  @override
  Future<LibraryConnection> refresh(LibraryConnection connection) async =>
      connection;
  @override
  Future<LibraryLocation> open(LibraryConnection connection) =>
      FolderLocation.open(connection.id, connection.configuration['root']!);
  @override
  bool sameAccess(LibraryConnection first, LibraryConnection second) =>
      first.id == second.id;
  @override
  Future<void> release(LibraryConnection connection) async {}
}

/// Its downloads take a megabyte per connected source, so disconnecting
/// one changes the space used.
class _SourcesBridge extends HarnessBridge
    implements LibraryFoldersHost, DownloadStorageHost {
  _SourcesBridge(this.folders)
    : super(books: harnessLibraryBooks(), covers: harnessCovers());
  @override
  final LibraryFolders folders;
  @override
  Future<FlutterLibraryBook> admitSourceFile(
    LibrarySourceFile file, {
    CancellationToken? cancellation,
  }) => throw StateError('No content reads');
  @override
  Future<DownloadStorage> downloadStorage() async => (
    limit: downloadLimits.first,
    removeUnread: true,
    used: (await folders.list()).length * 1024 * 1024,
  );
  @override
  Future<void> setDownloadLimit(int limit) async {}
  @override
  Future<void> setRemoveUnreadDownloads(bool remove) async {}
}

final class _UnusedPdf implements PdfEngine {
  @override
  Future<PdfEngineDocument> open(String path) => throw UnimplementedError();
}

void main() {
  setUpAll(loadHarnessFonts);

  test('a change that could not be saved shows what is saved, and Retry '
      'saves it again before reading back', () async {
    final host = _Host()..refuseWrites = true;
    final controller = StorageController(host);
    addTearDown(controller.dispose);
    Future<void> idle() => Future<void>.delayed(Duration.zero);
    controller.dispatch(const StorageRefreshed());
    await idle();
    controller.dispatch(const StorageRemoveUnreadChanged(false));
    expect(controller.model.storage?.removeUnread, isFalse);
    await idle();
    expect(controller.model.failed, isTrue);
    expect(controller.model.storage?.removeUnread, isTrue);

    // A refresh, such as after a disconnect, keeps the failure.
    controller.dispatch(const StorageRefreshed());
    await idle();
    expect(controller.model.failed, isTrue);

    host.refuseWrites = false;
    controller.dispatch(const StorageRetried());
    await idle();
    expect(host.saved.removeUnread, isFalse);
    expect(controller.model.failed, isFalse);
    expect(controller.model.storage?.removeUnread, isFalse);
  });

  test('a failed switch keeps its error and Retry through a refresh and a '
      'limit change made while it was saving', () async {
    final host = _Host()..refuseRemoveUnread = true;
    final controller = StorageController(host);
    addTearDown(controller.dispose);
    Future<void> idle() => Future<void>.delayed(Duration.zero);
    controller.dispatch(const StorageRefreshed());
    await idle();

    final hold = host.hold = Completer<void>();
    controller.dispatch(const StorageRemoveUnreadChanged(false));
    controller.dispatch(const StorageRefreshed());
    await idle();
    controller.dispatch(StorageLimitChanged(downloadLimits[1]));
    await idle();
    host.hold = null;
    hold.complete();
    await idle();
    await idle();
    expect(controller.model.failed, isTrue);
    expect(controller.model.storage, (
      limit: downloadLimits[1],
      removeUnread: true,
      used: 0,
    ));

    host.refuseRemoveUnread = false;
    controller.dispatch(const StorageRetried());
    await idle();
    await idle();
    expect(host.saved, (
      limit: downloadLimits[1],
      removeUnread: false,
      used: 0,
    ));
    expect(controller.model.failed, isFalse);
    expect(controller.model.storage, host.saved);
  });

  test(
    'closing the application waits for a storage change being saved',
    () async {
      final directory = await Directory.systemTemp.createTemp('storage-close');
      addTearDown(() => directory.delete(recursive: true));
      var core = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
      var owner = CoreOwner(core);
      final saving = owner.bridge().setRemoveUnreadDownloads(false);
      await owner.close();
      await saving;
      core = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
      owner = CoreOwner(core);
      expect((await owner.bridge().downloadStorage()).removeUnread, isFalse);
      await owner.close();
    },
  );

  testWidgets('disconnecting a source updates the space Storage shows on a '
      'phone', (tester) async {
    final (directory, store, folders) = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('storage-src');
      final store = await Store.open('${directory.path}/s.sqlite3');
      await Directory('${directory.path}/account').create();
      final folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/unused',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [_Provider()],
        folderSources: false,
      );
      await folders.add(
        LibraryConnection('account', 'Work Dropbox', 'dropbox', {
          'root': '${directory.path}/account',
        }),
      );
      return (directory, store, folders);
    }))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      // Closing waits on work the shell started under fake time, so time
      // keeps moving until it is done.
      var closed = false;
      final closing = () async {
        await folders.close();
        await store.close();
        await directory.delete(recursive: true);
      }().whenComplete(() => closed = true);
      for (var frame = 0; frame < 300 && !closed; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      await closing;
    });
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
    }

    HarnessView(size: const Size(390, 2400)).apply(tester);
    final bridge = _SourcesBridge(folders);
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
    expect(find.textContaining('1 MB used.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-source-account')));
    await settle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-source-disconnect')),
    );
    await tester.tap(find.byKey(const ValueKey('settings-source-disconnect')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-disconnect-confirm')));
    await settle();
    expect(find.textContaining('0 MB used.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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
        await tester.tap(find.byKey(const ValueKey('settings-index-storage')));
        await settle();
      } else {
        expect(
          find.byKey(const ValueKey('settings-index-storage')),
          findsNothing,
        );
      }
      final limit = find.byKey(const ValueKey('settings-storage-limit'));
      // SQLite reads finish on the real event loop, not after a fixed
      // number of frames. Wait for the control before trying to scroll it.
      for (var i = 0; i < 100 && limit.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(limit, findsOneWidget);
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
