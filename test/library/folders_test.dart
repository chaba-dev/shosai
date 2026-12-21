import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/shosai_core.dart' hide Row;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/dropbox_connection.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/library/folders_controller.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/main.dart' show ShosaiShell;
import 'package:shosai_flutter/reader/pdf/pdfrx_engine.dart';
import 'package:shosai_flutter/shell/view.dart' show ShellGeneratedCover;

import '../support/production_shell_harness.dart';
import '../support/settings_sources_harness.dart';

/// A local test adapter whose configuration has no folder-grant fields. This
/// exercises the Settings/service contract, not a pretend cloud integration.
final class _FixtureProvider implements ConnectionProvider {
  _FixtureProvider(this.root, {this.id = 'fixture'});
  final String root;
  final released = <String>{};
  final releasedCredentials = <String>{};
  final releaseCalls = <String, int>{};
  final releaseFailures = <String, Object>{};
  final refreshFailures = <String, Object>{};
  final refreshedConfiguration = <String, Map<String, String>>{};
  final locations = <String, LibraryLocation>{};
  Future<void> Function()? beforeOpen;
  Future<void>? releaseGate;
  Future<void>? setupGate;

  @override
  final String id;

  @override
  Future<LibraryConnection?> setup(String connectionId) async {
    await setupGate;
    return LibraryConnection(connectionId, 'Books', id, {'root': root});
  }

  @override
  Future<LibraryConnection> refresh(LibraryConnection connection) async {
    final failure = refreshFailures[connection.id];
    if (failure != null) throw failure;
    return LibraryConnection(
      connection.id,
      connection.label,
      connection.provider,
      refreshedConfiguration[connection.id] ?? connection.configuration,
      directory: connection.directory,
      directoryLabel: connection.directoryLabel,
    );
  }

  @override
  Future<LibraryLocation> open(LibraryConnection connection) async {
    await beforeOpen?.call();
    final credential = connection.configuration['credential'];
    if (credential == null
        ? released.contains(connection.id)
        : releasedCredentials.contains(credential)) {
      throw const LocationException(LocationFailure.revoked);
    }
    if (locations[connection.id] case final location?) return location;
    return FolderLocation.open(
      connection.id,
      connection.configuration['root']!,
    );
  }

  @override
  bool sameAccess(LibraryConnection first, LibraryConnection second) =>
      first.configuration['root'] == second.configuration['root'] &&
      first.configuration['credential'] == second.configuration['credential'];

  @override
  Future<void> release(LibraryConnection connection) async {
    releaseCalls.update(connection.id, (count) => count + 1, ifAbsent: () => 1);
    await releaseGate;
    if (releaseFailures[connection.id] case final failure?) throw failure;
    released.add(connection.id);
    if (connection.configuration['credential'] case final credential?) {
      releasedCredentials.add(credential);
    }
  }
}

class _PagedLocation implements LibraryLocation {
  _PagedLocation(this.id);
  @override
  final String id;
  final pages = <String?, List<LocationPage>>{};
  Future<void> Function(String? directory)? beforeList;

  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) async {
    cancellation.throwIfCancelled();
    await beforeList?.call(directory);
    return pages[directory]![cursor == null ? 0 : int.parse(cursor)];
  }

  // Discovery must never use stat/read/write to identify a candidate.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Metadata listing only');
}

class _RecursiveLocation extends _PagedLocation
    implements RecursiveLibraryLocation {
  _RecursiveLocation(super.id);
  List<List<LocationTreeEntry>> tree = [];
  Object? failure;
  Future<void> Function()? afterPage;
  @override
  Stream<List<LocationTreeEntry>> listRecursive({
    String? directory,
    CancellationToken? cancellation,
  }) async* {
    for (final page in tree) {
      cancellation.throwIfCancelled();
      yield page;
      await afterPage?.call();
    }
    if (failure case final error?) throw error;
  }
}

class _SourceBridge extends HarnessBridge implements LibraryFoldersHost {
  _SourceBridge(this.folders, {super.books});
  Future<FlutterLibraryBook> Function(LibrarySourceFile)? onRead;
  @override
  final LibraryFolders folders;
  @override
  Future<FlutterLibraryBook> admitSourceFile(
    LibrarySourceFile file, {
    CancellationToken? cancellation,
  }) => onRead?.call(file) ?? (throw StateError('No content reads'));
}

final class _EditionInspector implements BookInspector {
  const _EditionInspector(this.edition);
  final String edition;

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async => BookMetadata(
    title: 'Agent workflows',
    author: 'Ada Lee',
    publication: PublicationMetadata(
      title: 'Agent workflows',
      contributors: const ['Ada Lee'],
      edition: edition,
    ),
  );
}

final class _FailedPreview implements BookPreviewer {
  @override
  Future<BookMetadata> preview(
    LibraryLocation location,
    LocationEntry entry, {
    CancellationToken? cancellation,
  }) => throw const CoreException.limitExceeded('Preview budget exceeded.');
}

final class _ReplacingLocation implements LibraryLocation {
  _ReplacingLocation(this.delegate, this.afterRead, {this.beforeRead});
  final LibraryLocation delegate;
  final void Function() afterRead;
  final void Function(String key)? beforeRead;
  @override
  String get id => delegate.id;
  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) => delegate.list(
    directory: directory,
    cursor: cursor,
    limit: limit,
    cancellation: cancellation,
  );
  @override
  Future<LocationEntry> stat(String key, {CancellationToken? cancellation}) =>
      delegate.stat(key, cancellation: cancellation);
  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) async* {
    beforeRead?.call(key);
    yield* delegate.read(
      key,
      start: start,
      end: end,
      cancellation: cancellation,
    );
    afterRead();
  }

  @override
  Future<LocationEntry> write(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  }) => delegate.write(
    name,
    bytes,
    directory: directory,
    cancellation: cancellation,
  );
}

void main() {
  setUpAll(loadHarnessFonts);
  for (final (providerId, locale) in [
    for (final id in ['google-drive', 'dropbox'])
      for (final locale in const [Locale('en'), Locale('ja')]) (id, locale),
  ]) {
    final providerLabel = providerId == 'dropbox' ? 'Dropbox' : 'Google Drive';
    testWidgets(
      '$providerLabel Reconnect retains its selected source in ${locale.languageCode}',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final data = (await tester.runAsync(() async {
          final directory = await Directory.systemTemp.createTemp(
            'reconnect-ui',
          );
          Directory('${directory.path}/Reading').createSync();
          File('packages/shosai_core/test/fixtures/sample.epub')
              .copySync('${directory.path}/Reading/book.epub');
          final store = await Store.open('${directory.path}/library.sqlite3');
          final provider = _FixtureProvider(directory.path, id: providerId);
          final locations = LibraryLocations(store);
          final folders = LibraryFolders(
            Preferences(store),
            Library(
              store,
              managedDirectory: '${directory.path}/books',
              inspectors: {BookFormat.epub: const EpubInspector()},
            ),
            locations,
            () async => '${directory.path}/stage',
            BookFileCache(store, '${directory.path}/cache'),
            providers: [provider],
          );
          await folders.add(
            LibraryConnection(
              'saved',
              providerLabel,
              provider.id,
              {
                'root': directory.path,
                'credential': 'old',
                if (providerId == 'dropbox') 'clientId': 'saved-app-key',
              },
              directory: 'Reading',
              directoryLabel: 'Reading',
            ),
          );
          await folders.importEntry(
            'saved',
            (await folders.discover()).single.entry,
          );
          await locations.remove('saved');
          return (directory, store, folders, provider);
        }))!;
        final (directory, store, folders, provider) = data;
        var offline = true;
        final appKeys = <String?>[];
        Completer<void>? authorizationGate;
        Future<LibraryConnection?> authorize(String id) async {
          await authorizationGate?.future;
          if (offline) throw const LocationException(LocationFailure.offline);
          return LibraryConnection(id, providerLabel, providerId, {
            'root': directory.path,
            'credential': 'new',
          });
        }

        final controller = FoldersController(
          folders: folders,
          setup: (_) async => null,
          setupGoogleDrive: providerId == 'google-drive' ? authorize : null,
          setupDropbox: providerId == 'dropbox'
              ? (id, {appKey}) {
                  appKeys.add(appKey);
                  return authorize(id);
                }
              : null,
          // Only the Dropbox app the source was connected with signs in here.
          dropboxSignsIn: (appKey) => appKey == 'saved-app-key',
          confirmRemoval: (_) async => false,
        )..dispatch(const FoldersStarted());
        addTearDown(() async {
          controller.dispose();
          await tester.runAsync(() async {
            await controller.drain();
            await store.close();
            await directory.delete(recursive: true);
          });
        });
        tester.view.physicalSize = locale.languageCode == 'en'
            ? const Size(390, 844)
            : const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue =
            locale.languageCode == 'en' ? Brightness.light : Brightness.dark;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.pumpWidget(
          ShosaiShell(
            locale: locale,
            home: RepaintBoundary(
              key: harnessBoundaryKey,
              child: SettingsSourcesHarness(controller: controller),
            ),
          ),
        );
        Future<void> settle() async {
          for (
            var attempt = 0;
            controller.model.busy && attempt < 500;
            attempt++
          ) {
            await tester.pump(const Duration(milliseconds: 16));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
          }
          expect(controller.model.busy, isFalse);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await settle();
        expect(find.text(l10n.locationReconnect), findsNothing);
        await tester.tap(find.byKey(const ValueKey('settings-source-saved')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.locationReconnectDescription), findsOneWidget);
        await captureHarnessArtifact(
          tester,
          '$providerId-reconnect-${locale.languageCode}-ready',
        );
        await tester.tap(find.text(l10n.locationReconnect));
        await settle();
        expect(find.text(l10n.locationOffline), findsOneWidget);
        expect(controller.model.selected, 'saved');
        expect(
          controller.model.grants.single.configuration['credential'],
          'old',
        );
        await captureHarnessArtifact(
          tester,
          '$providerId-reconnect-${locale.languageCode}-error',
        );
        offline = false;
        authorizationGate = Completer<void>();
        await tester.tap(find.text(l10n.locationReconnect));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        for (final label in [l10n.locationReconnect, l10n.locationCheckBooks]) {
          expect(
            tester.getSemantics(find.text(label)),
            isSemantics(
              isButton: true,
              hasEnabledState: true,
              isEnabled: false,
              hasTapAction: false,
            ),
          );
        }
        await captureHarnessArtifact(
          tester,
          '$providerId-reconnect-${locale.languageCode}-busy',
        );
        authorizationGate.complete();
        await settle();
        expect(find.text(l10n.locationOffline), findsNothing);
        expect(controller.model.pending, isNull);
        expect(controller.model.selected, 'saved');
        expect(controller.model.choosingDirectory, isFalse);
        expect(controller.model.grants.single.directory, 'Reading');
        expect(
          controller.model.grants.single.configuration['credential'],
          'new',
        );
        // Signing in to another Dropbox app would show another app folder.
        expect(
          appKeys,
          providerId == 'dropbox'
              ? ['saved-app-key', 'saved-app-key']
              : isEmpty,
        );
        await captureHarnessArtifact(
          tester,
          '$providerId-reconnect-${locale.languageCode}-complete',
        );
        Future<void> showCheck({bool busy = false}) async {
          await tester.scrollUntilVisible(
            find.text(l10n.locationCheckBooks),
            100,
            scrollable: SettingsSourcesHarness.detailsScrollable,
          );
          if (busy) {
            await tester.pump(const Duration(milliseconds: 200));
          } else {
            await tester.pumpAndSettle();
            expect(
              find.text(l10n.locationCheckBooks).hitTestable(),
              findsOneWidget,
            );
          }
        }

        await showCheck();
        await captureHarnessArtifact(
          tester,
          'check-books-${locale.languageCode}-ready',
        );
        var readOffline = true;
        Completer<void>? checkGate;
        addTearDown(() {
          if (checkGate?.isCompleted == false) checkGate!.complete();
        });
        provider.beforeOpen = () async {
          await checkGate?.future;
          if (readOffline) {
            throw const LocationException(LocationFailure.offline);
          }
        };
        await tester.tap(find.text(l10n.locationCheckBooks));
        await settle();
        expect(find.text(l10n.locationOffline), findsOneWidget);
        await showCheck();
        await captureHarnessArtifact(
          tester,
          'check-books-${locale.languageCode}-error',
        );
        readOffline = false;
        await tester.runAsync(() async {
          final remote = File('${directory.path}/Reading/book.epub');
          final changed = await remote.readAsBytes();
          changed[changed.length ~/ 2] ^= 1;
          await remote.writeAsBytes(changed);
        });
        await showCheck();
        await tester.tap(find.text(l10n.locationCheckBooks));
        await settle();
        expect(find.text(l10n.locationCheckBooksResult(0, 1)), findsOneWidget);
        await showCheck();
        await captureHarnessArtifact(
          tester,
          'check-books-${locale.languageCode}-unavailable',
        );
        await tester.runAsync(() async {
          await File('packages/shosai_core/test/fixtures/sample.epub')
              .copy('${directory.path}/Reading/book.epub');
        });
        checkGate = Completer<void>();
        await showCheck();
        await tester.tap(find.text(l10n.locationCheckBooks));
        await tester.pump();
        await showCheck(busy: true);
        expect(
          tester.getSemantics(find.text(l10n.locationCheckBooks)),
          isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            hasTapAction: false,
          ),
        );
        await captureHarnessArtifact(
          tester,
          'check-books-${locale.languageCode}-busy',
        );
        checkGate.complete();
        await settle();
        expect(find.text(l10n.locationCheckBooksResult(1, 0)), findsOneWidget);
        expect(controller.model.selected, 'saved');
        expect(controller.model.grants.single.directory, 'Reading');
        expect(
          controller.model.grants.single.configuration['credential'],
          'new',
        );
        await showCheck();
        await captureHarnessArtifact(
          tester,
          'check-books-${locale.languageCode}-verified',
        );
        await showCheck();
        await tester.tap(find.text(l10n.locationCheckBooks));
        await settle();
        expect(find.text(l10n.locationCheckBooksEmpty), findsOneWidget);
        await showCheck();
        await captureHarnessArtifact(
          tester,
          'check-books-${locale.languageCode}-empty',
        );
        await folders.close();
        semantics.dispose();
      },
    );
  }

  for (final withBooks in [false, true]) {
    testWidgets(
      'source authorization recovery ${withBooks ? 'with books' : 'without books'}',
      (tester) async {
        final (directory, store, folders, provider) = (await tester.runAsync(
          () async {
            final directory = await Directory.systemTemp.createTemp(
              'source-recovery',
            );
            final store = await Store.open('${directory.path}/library.sqlite3');
            final source = Directory('${directory.path}/source')..createSync();
            final provider = _FixtureProvider(source.path, id: 'dropbox');
            final folders = LibraryFolders(
              Preferences(store),
              Library(store, managedDirectory: '${directory.path}/books'),
              LibraryLocations(store),
              () async => '${directory.path}/unused',
              BookFileCache(store, '${directory.path}/cache'),
              providers: [provider],
            );
            await folders.add(
              LibraryConnection('restored', 'Dropbox', 'dropbox', {
                'root': source.path,
                'credential': 'missing-device-key',
              }),
            );
            return (directory, store, folders, provider);
          },
        ))!;
        LocationFailure? failure = LocationFailure.revoked;
        provider.beforeOpen = () async {
          if (failure case final failure?) throw LocationException(failure);
        };
        var managed = 0;
        final locale = Locale(withBooks ? 'ja' : 'en');
        final l10n = await AppLocalizations.delegate.load(locale);
        final controller = LibraryController(
          bridge: _SourceBridge(
            folders,
            books: withBooks ? harnessLibraryBooks() : [],
          ),
          confirmRemoval: (_) async => false,
          pickImport: () async => null,
          openBook: (_) async {},
          drainReaderSaves: (_) async {},
          localizations: () => l10n,
          // The reconnect notice opens the connections in Settings.
          manageConnections: (_) => managed++,
        );
        tester.view.physicalSize = withBooks
            ? const Size(1024, 768)
            : const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        try {
          await tester.pumpWidget(
            productionShell(
              locale: locale,
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: controller,
                  builder: (context, _) => LibraryCollection(
                    model: controller.model,
                    openBook: (_) {},
                    openNotes: () {},
                    removeBook: (_) {},
                    loadMore: () {},
                    retryPaging: () {},
                    loadCover: (_) => false,
                    retry: () =>
                        controller.dispatch(const LibraryRetryRequested()),
                    addFirstBooks: () {},
                    cancelImport: () {},
                  ),
                ),
              ),
            ),
          );
          Future<void> settle() async {
            for (
              var i = 0;
              (controller.model.loading || controller.model.busy) && i < 200;
              i++
            ) {
              await tester.pump(const Duration(milliseconds: 16));
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 5)),
              );
            }
            expect(controller.model.loading || controller.model.busy, isFalse);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }

          controller.dispatch(const LibraryStarted());
          await settle();
          expect(
            find.text(l10n.locationReconnectWarning('Dropbox')),
            findsOneWidget,
          );
          expect(find.text(l10n.libraryRetry), findsNothing);
          await captureHarnessArtifact(
            tester,
            'restore-${withBooks ? 'shelf' : 'empty'}-reconnect',
          );
          await tester.tap(find.text(l10n.libraryLocations));
          await settle();
          expect(managed, 1);
          // Settings reconnects the source and, once left, refreshes the
          // library.
          failure = null;
          await tester.runAsync(() async {
            final previous = (await folders.list()).single;
            await folders.reconnect(
              previous,
              LibraryConnection(
                previous.id,
                previous.label,
                previous.provider,
                {'root': provider.root, 'credential': 'new-device-key'},
              ),
            );
          });
          controller.dispatch(const LibraryRefreshed());
          await settle();
          expect(controller.model.displayError, isNull);
          expect(
            controller.model.books.length,
            withBooks ? harnessLibraryBooks().length : 0,
          );

          failure = LocationFailure.offline;
          controller.dispatch(const LibraryRefreshed());
          await settle();
          expect(
            find.text(l10n.locationScanWarning('Dropbox')),
            findsOneWidget,
          );
          expect(find.text(l10n.libraryLocations), findsNothing);
          failure = null;
          await tester.tap(find.text(l10n.libraryRetry));
          await settle();
          expect(
            managed,
            1,
            reason: 'offline recovery rescans rather than signing in',
          );
          expect(controller.model.displayError, isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          controller.dispose();
          await folders.close();
          await tester.runAsync(() async {
            await store.close();
            await directory.delete(recursive: true);
          });
        }
      },
    );
  }

  testWidgets('a Dropbox source connected to an app this device cannot sign '
      'in to says to sign in from the version that connected it instead of '
      'offering Reconnect', (tester) async {
    final (directory, store, folders) = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('other-app');
      final store = await Store.open('${directory.path}/library.sqlite3');
      final folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [
          _FixtureProvider(directory.path, id: 'dropbox')
            ..refreshFailures['saved'] = const LocationException(
              LocationFailure.revoked,
            ),
        ],
      );
      await folders.add(
        LibraryConnection('saved', 'Dropbox', 'dropbox', {
          'root': directory.path,
          'credential': 'old',
          'clientId': 'earlier-app-key',
        }),
      );
      // The source stopped allowing access, so it needs signing in again.
      await folders.discover(refresh: true);
      return (directory, store, folders);
    }))!;
    var signIns = 0;
    final controller = FoldersController(
      folders: folders,
      setup: (_) async => null,
      setupDropbox: (_, {appKey}) async {
        signIns++;
        return null;
      },
      dropboxSignsIn: (appKey) => appKey == 'this-build-key',
      confirmRemoval: (_) async => false,
    )..dispatch(const FoldersStarted());
    addTearDown(() async {
      controller.dispose();
      await tester.runAsync(() async {
        await controller.drain();
        await store.close();
        await directory.delete(recursive: true);
      });
    });
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      ShosaiShell(
        locale: const Locale('en'),
        home: RepaintBoundary(
          key: harnessBoundaryKey,
          child: SettingsSourcesHarness(controller: controller),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; controller.model.busy && i < 500; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      await tester.pumpAndSettle();
    }

    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-source-saved')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.sourceReconnectDropboxHint), findsOneWidget);
    expect(find.text(l10n.locationReconnect), findsNothing);
    await captureHarnessArtifact(tester, 'dropbox-other-app-en');
    controller.dispatch(const FoldersReconnectRequested());
    await settle();
    expect(signIns, 0);
    expect(tester.takeException(), isNull);
  });

  test('opening a folder file by its path settles it at once, and the next '
      'scan settles other copies (RFD 29)', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-new');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final source = Directory('${directory.path}/source')..createSync();
    final locations = LibraryLocations(store);
    final folders = LibraryFolders(
      Preferences(store),
      Library(store, managedDirectory: '${directory.path}/books'),
      locations,
      () async => '${directory.path}/stage',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [_FixtureProvider(source.path)],
    );
    addTearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    await folders.add(
      LibraryConnection('src', 'Books', 'fixture', {'root': source.path}),
    );
    await folders.discover();
    final bytes = File('packages/shosai_core/test/fixtures/sample.epub')
        .readAsBytesSync();
    File('${source.path}/arrived.epub').writeAsBytesSync(bytes);
    File('${source.path}/copy.epub').writeAsBytesSync(bytes);
    File('${source.path}/other.epub').writeAsBytesSync([...bytes]..[0] ^= 1);
    await folders.discover(refresh: true);
    Future<Map<String, bool>> marks() async => {
      for (final f in await locations.catalog()) f.entry.key: f.isNew,
    };
    expect(await marks(), {
      'arrived.epub': true,
      'copy.epub': true,
      'other.epub': true,
    });
    // What the bridge does once the reader shows the document it opened
    // from the folder file's own path.
    await locations.markOpened(
      sha256.convert(bytes).toString(),
      size: bytes.length,
    );
    await folders.settleOpened('${source.path}/arrived.epub');
    expect(await marks(), {
      'arrived.epub': false,
      'copy.epub': true,
      'other.epub': true,
    });
    await folders.discover(refresh: true);
    expect(await marks(), {
      'arrived.epub': false,
      'copy.epub': false,
      'other.epub': true,
    });
  });

  test('a New folder book opens from the shelf with a cancellation token, '
      'and the next scan reads every same-size candidate (RFD 29)', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-new');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final source = Directory('${directory.path}/source')..createSync();
    final locations = LibraryLocations(store);
    final folders = LibraryFolders(
      Preferences(store),
      Library(
        store,
        managedDirectory: '${directory.path}/books',
        inspectors: {BookFormat.epub: const EpubInspector()},
      ),
      locations,
      () async => '${directory.path}/stage',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [_FixtureProvider(source.path)],
    );
    addTearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    await folders.add(
      LibraryConnection('src', 'Books', 'fixture', {'root': source.path}),
    );
    await folders.discover();
    final bytes = File('packages/shosai_core/test/fixtures/sample.epub')
        .readAsBytesSync();
    // Sixty other files of the same length sort before the copy.
    for (var i = 0; i < 60; i++) {
      File('${source.path}/a${'$i'.padLeft(2, '0')}.epub')
          .writeAsBytesSync([...bytes]..[0] = i);
    }
    File('${source.path}/z.epub').writeAsBytesSync(bytes);
    File('${source.path}/open.epub').writeAsBytesSync([...bytes, 1]);
    await folders.discover(refresh: true);
    Future<Map<String, bool>> marks() async => {
      for (final f in await locations.catalog()) f.entry.key: f.isNew,
    };
    expect((await marks())['z.epub'], isTrue);
    // Opening from the shelf passes a token; it must still admit the book.
    final opened = (await locations.catalog()).singleWhere(
      (f) => f.entry.key == 'open.epub',
    );
    final book = await folders.importEntry(
      'src',
      opened.entry,
      cancellation: CancellationToken(),
    );
    expect(book.contentHash, sha256.convert([...bytes, 1]).toString());
    await locations.markOpened(
      sha256.convert(bytes).toString(),
      size: bytes.length,
    );
    await folders.discover(refresh: true);
    final after = await marks();
    expect(after['z.epub'], isFalse);
    expect(after.entries.where((e) => e.value), hasLength(60));
  });

  test(
    'admission keeps newly conflicting metadata separate with safe ownership',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'shosai-admission',
      );
      final store = await Store.open('${directory.path}/library.sqlite3');
      final source = Directory('${directory.path}/source')..createSync();
      final file = File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${source.path}/Agent_workflows.epub');
      final firstFile = File('packages/shosai_core/test/fixtures/sample.pdf')
          .copySync('${directory.path}/first.pdf');
      final library = Library(
        store,
        managedDirectory: '${directory.path}/books',
        inspectors: {
          BookFormat.pdf: const _EditionInspector('1'),
          BookFormat.epub: const _EditionInspector('2'),
        },
      );
      final locations = LibraryLocations(store);
      final cache = BookFileCache(store, '${directory.path}/cache');
      final staging = '${directory.path}/staged';
      final folders = LibraryFolders(
        Preferences(store),
        library,
        locations,
        () async => staging,
        cache,
        providers: [_FixtureProvider(source.path)],
        previewers: {BookFormat.epub: _FailedPreview()},
      );
      addTearDown(() async {
        await folders.close();
        await store.close();
        await directory.delete(recursive: true);
      });
      final first = (await library.importFile(
        firstFile.path,
        managed: false,
      )).book!;
      await folders.add(
        LibraryConnection('src', 'Books', 'fixture', {'root': source.path}),
      );
      final offered = await folders.discover();
      await folders.previewSourceFiles(offered, onPreviewed: (_) {});
      final failedPreview = (await folders.discover()).single.preview;
      expect(failedPreview, isNotNull);
      expect(failedPreview!.title, isNull);
      final shelf = LibraryEditions(store);
      final sources = [offered.single.locator];
      final entries = (await shelf.page(sources: sources)).editions;
      final original = entries.singleWhere((e) => e.files.single.book != null);
      final preview = entries.singleWhere(
        (e) => e.files.single.locator != null,
      );
      await shelf.group(preview.id, original.id, sources: sources);
      await expectLater(
        folders.importEntry('src', offered.single.entry),
        throwsA(EditionAdmissionConflict.addedSeparately),
      );
      expect(await folders.discover(), isEmpty);
      expect(await locations.catalog(), isEmpty);
      expect(Directory(staging).existsSync(), isFalse);
      final groups = (await shelf.page(sources: [])).editions;
      expect(groups, hasLength(2));
      expect(
        groups.singleWhere((e) => e.id == original.id).files.single.book?.id,
        first.id,
      );
      final admitted = groups
          .singleWhere((e) => e.id != original.id)
          .files
          .single
          .book!;
      expect(
        (await locations.copies(admitted.contentHash)).single.locator,
        offered.single.locator,
      );
      final expected = file.readAsBytesSync();
      file.deleteSync();
      expect(
        await folders.withBookFile(
          admitted,
          (path) => File(path).readAsBytes(),
        ),
        expected,
        reason: 'a rejected provisional group must not strand its imported bytes at a deleted staging path',
      );
    },
  );

  test('copies of a catalog download ask for a catalog match per folder, '
      'also when a digest read is cancelled part way (RFD 25)', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-acquired');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final fixture = File('packages/shosai_core/test/fixtures/sample.epub');
    final roots = <String, String>{};
    for (final id in ['one', 'two']) {
      final root = Directory('${directory.path}/$id')..createSync();
      fixture.copySync('${root.path}/a.epub');
      // Other bytes, read after a.epub.
      File('${root.path}/b.epub')
          .writeAsBytesSync([...fixture.readAsBytesSync(), 0]);
      roots[id] = root.path;
    }
    final library = Library(store, managedDirectory: '${directory.path}/books');
    final provider = _FixtureProvider(directory.path);
    final folders = LibraryFolders(
      Preferences(store),
      library,
      LibraryLocations(store),
      () async => '${directory.path}/staged',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [provider],
    );
    addTearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    await library.recordCatalogAcquisition(
      sha256.convert(fixture.readAsBytesSync()).toString(),
      (sourceId: 'gutenberg', editionId: '1:0', bookId: '1'),
    );
    var matches = 0;
    library.onCatalogMatchNeeded = () => matches++;
    for (final id in ['one', 'two']) {
      await folders.add(
        LibraryConnection(id, 'Books $id', 'fixture', {'root': roots[id]!}),
      );
    }
    final files = await folders.discover();
    await folders.previewSourceFiles(files, onPreviewed: (_) {});
    expect(matches, 0);
    List<BookLocator> of(String id) => [
      for (final file in files)
        if (file.locationId == id) file.locator,
    ];
    // In the first folder the read is cancelled before b.epub, after a.epub's
    // digest is stored.
    final cancellation = CancellationToken();
    provider.locations['one'] = _ReplacingLocation(
      await FolderLocation.open('one', roots['one']!),
      () {},
      beforeRead: (key) {
        if (key.endsWith('b.epub')) cancellation.cancel();
      },
    );
    await expectLater(
      folders.readSeriesFiles(of('one'), cancellation: cancellation),
      throwsA(anything),
    );
    expect(matches, 1);
    // The same bytes at the same name in the second folder ask again.
    await folders.readSeriesFiles(of('two'));
    expect(matches, 2);
  });

  for (final duringRead in [false, true]) {
    test(
      'changed source ${duringRead ? 'during reading' : 'after preview'} cannot inherit a group',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'shosai-stale-admission',
        );
        final store = await Store.open('${directory.path}/library.sqlite3');
        final source = Directory('${directory.path}/source')..createSync();
        final file = File('packages/shosai_core/test/fixtures/sample.epub')
            .copySync('${source.path}/book.epub');
        final firstFile = File('packages/shosai_core/test/fixtures/sample.pdf')
            .copySync('${directory.path}/first.pdf');
        final library = Library(
          store,
          managedDirectory: '${directory.path}/books',
          inspectors: {
            BookFormat.epub: const EpubInspector(),
            BookFormat.pdf: const _EditionInspector('1'),
          },
        );
        final locations = LibraryLocations(store);
        final provider = _FixtureProvider(source.path);
        final staging = '${directory.path}/staged';
        final folders = LibraryFolders(
          Preferences(store),
          library,
          locations,
          () async => staging,
          BookFileCache(store, '${directory.path}/cache'),
          providers: [provider],
        );
        addTearDown(() async {
          await folders.close();
          await store.close();
          await directory.delete(recursive: true);
        });
        await folders.add(
          LibraryConnection('src', 'Books', 'fixture', {'root': source.path}),
        );
        final first = (await library.importFile(
          firstFile.path,
          managed: false,
        )).book!;
        final offered = await folders.discover();
        await folders.previewSourceFiles(offered, onPreviewed: (_) {});
        final shelf = LibraryEditions(store);
        final entries = (await shelf.page(sources: [offered.single.locator]))
            .editions;
        final before = entries.singleWhere(
          (e) => e.files.single.locator != null,
        );
        final original = entries.singleWhere(
          (e) => e.files.single.book != null,
        );
        await shelf.group(
          original.id,
          before.id,
          sources: [offered.single.locator],
        );
        await shelf.prefer(before.id, before.files.single.key);
        void replace() => file.writeAsBytesSync([...file.readAsBytesSync(), 0]);
        if (duringRead) {
          provider.locations['src'] = _ReplacingLocation(
            await FolderLocation.open('src', source.path),
            replace,
          );
        } else {
          replace();
        }
        await expectLater(
          folders.importEntry('src', offered.single.entry),
          throwsA(EditionAdmissionConflict.sourceChanged),
        );
        expect((await library.page()).books.single.id, first.id);
        expect(Directory(staging).existsSync(), isFalse);
        provider.locations.clear();
        final refreshed = await folders.discover(refresh: true);
        expect(
          refreshed.single.entry.revision,
          isNot(offered.single.entry.revision),
        );
        final current = (await shelf.page(sources: [refreshed.single.locator]))
            .editions
            .singleWhere((e) => e.files.single.locator != null);
        expect(current.id, isNot(before.id));
        expect(current.preferred, isNull);
        expect(
          (await folders.importEntry('src', refreshed.single.entry)).id,
          isPositive,
        );
        expect((await shelf.page(sources: [])).bookCount, 2);
      },
    );
  }

  testWidgets('the first discovered book opens before the next listing page', (
    tester,
  ) async {
    const HarnessView(size: Size(960, 720)).apply(tester);
    final gate = Completer<void>();
    final location = _RecursiveLocation('shelf')..afterPage = () => gate.future;
    final provider = _FixtureProvider('shelf')..locations['shelf'] = location;
    final (directory, store, folders) = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('progressive');
      const name = 'The Secret Garden.epub';
      File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${directory.path}/$name');
      final disk = await FolderLocation.open('shelf', directory.path);
      location.tree = [
        [(entry: await disk.stat(name), depth: 0)],
      ];
      final store = await Store.open('${directory.path}/library.sqlite3');
      final folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider],
      );
      await folders.add(
        LibraryConnection('shelf', 'Classics', 'fixture', {
          'root': directory.path,
        }),
      );
      return (directory, store, folders);
    }))!;
    final bridge = _SourceBridge(folders, books: [])
      ..onRead = (f) async {
        // Let the cancelled listing unwind and use the real folder for bytes.
        provider.locations.clear();
        gate.complete();
        final admitted = await folders.importEntry(f.locationId, f.entry);
        return FlutterLibraryBook(
          bookId: admitted.id,
          title: f.title,
          format: FlutterBookFormat.epub,
          pathKey: f.entry.key,
          managed: false,
          progress: 0,
          dateAdded: '2026-01-01',
        );
      };
    addTearDown(() async {
      if (!gate.isCompleted) gate.complete();
      await tester.pumpWidget(const SizedBox());
      var drained = false;
      unawaited(folders.close().then((_) => drained = true));
      for (var i = 0; !drained && i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(drained, true);
      await tester.runAsync(() async {
        await store.close();
        await directory.delete(recursive: true);
      });
    });
    await tester.pumpWidget(
      productionShell(
        home: ProductShell(
          bridgeFactory: () => bridge,
          readerBuilder: (_, book, _, _, _, _, _, _, _, _) =>
              Text('Reading ${book.title}'),
        ),
      ),
    );
    for (
      var i = 0;
      i < 100 && find.text('The Secret Garden').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(find.textContaining('1 book found'), findsOneWidget);
    expect((await tester.runAsync(LibraryLocations(store).catalog))!, isEmpty);
    await captureHarnessArtifact(tester, 'progressive-first-book');
    await tester.tap(find.text('The Secret Garden').last);
    for (
      var i = 0;
      i < 200 && find.text('Reading The Secret Garden').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(find.text('Reading The Secret Garden'), findsOneWidget);
  });

  test('replaced, cancelled and disposed discovery cannot restore stale activity', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-progress');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final provider = _FixtureProvider(directory.path);
    final location = _RecursiveLocation('one')
      ..tree = [
        [
          (
            entry: const LocationEntry(
              key: 'one',
              name: 'One.epub',
              isDirectory: false,
            ),
            depth: 0,
          ),
        ],
      ];
    final gates = <Completer<void>>[];
    location.afterPage = () {
      final gate = Completer<void>();
      gates.add(gate);
      return gate.future;
    };
    provider.locations['one'] = location;
    final folders = LibraryFolders(
      Preferences(store),
      Library(store, managedDirectory: '${directory.path}/books'),
      LibraryLocations(store),
      () async => '${directory.path}/unused',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [provider],
      previewers: const {},
    );
    await folders.add(LibraryConnection('one', 'Books', 'fixture', const {}));
    final bridge = _SourceBridge(folders, books: const []);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    Future<void> until(bool Function() ready) async {
      for (var i = 0; i < 100 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(ready(), true);
    }

    controller.dispatch(const LibraryStarted());
    await until(() => gates.length == 1);
    expect(controller.model.discoveryProgress?.booksFound, 1);
    expect(controller.model.provisional.single.title, 'One');
    expect(await LibraryLocations(store).catalog(), isEmpty);
    controller.dispatch(const LibraryRefreshed());
    expect(controller.model.discoveryProgress, null);
    gates.first.complete();
    await until(() => gates.length == 2);
    expect(controller.model.discoveryProgress?.booksFound, 1);
    expect(controller.model.loadError, null);
    final held = controller.model.provisional.single;
    controller.dispatch(const LibraryOperationCancelled());
    expect(controller.model.discoveryProgress, null);
    gates[1].complete();
    await until(() => !controller.model.loading);
    expect(controller.model.discoveryProgress, null);
    expect(controller.model.provisional, isEmpty);
    expect(controller.model.loadError, 'Library check cancelled.');
    var admissions = 0;
    bridge.onRead = (_) async {
      admissions++;
      return harnessLibraryBooks().first;
    };
    controller.dispatch(LibrarySourceFileOpened(held));
    expect(admissions, 0);
    location.tree = [
      for (var page = 0; page < 10; page++)
        [
          for (var i = 0; i < 100; i++)
            (
              entry: LocationEntry(
                key: '$page/$i',
                name: 'Book $page-$i.pdf',
                isDirectory: false,
              ),
              depth: 0,
            ),
        ],
    ];
    final firstPage = Completer<void>();
    gates.add(firstPage);
    location.afterPage = () => firstPage.future;
    final timer = Stopwatch()..start();
    controller.dispatch(const LibraryRefreshed());
    await until(() => controller.model.provisional.length == libraryPageSize);
    expect(controller.model.scanReadEnabled, isTrue);
    final provisionalTime = timer.elapsedMilliseconds;
    firstPage.complete();
    await until(() => !controller.model.loading);
    final fullTime = timer.elapsedMilliseconds;
    expect(controller.model.sourceFiles, hasLength(1000));
    timer.reset();
    final openGate = Completer<LibraryModel>();
    provider.beforeOpen = () async {
      openGate.complete(controller.model);
    };
    final lastGate = Completer<void>();
    gates.add(lastGate);
    location.afterPage = () => lastGate.future;
    controller.dispatch(const LibraryRefreshed());
    final cached = await openGate.future;
    final cachedTime = timer.elapsedMilliseconds;
    expect(cached.sourceFiles, hasLength(1000));
    expect(cached.scanReadEnabled, isTrue);
    // Useful for fixture measurements, without making timing a test contract.
    if (Platform.environment.containsKey('SHOSAI_MEASURE_SCAN')) {
      debugPrint(
        'First provisional: ${provisionalTime}ms; full: ${fullTime}ms; cached before provider open: ${cachedTime}ms',
      );
    }
    provider.beforeOpen = null;
    await until(() => controller.model.discoveryProgress?.booksFound == 100);
    controller.dispatch(LibrarySourceFileOpened(cached.sourceFiles.first));
    expect(admissions, 1);
    final afterClose = Completer<void>();
    gates.add(afterClose);
    location.afterPage = () => afterClose.future;
    lastGate.complete();
    await until(
      () => controller.model.scanReadEnabled && controller.model.savingReader,
    );
    controller.dispatch(
      LibrarySourceFileOpened(controller.model.sourceFiles.last),
    );
    expect(admissions, 2);
    controller.dispose();
    final disposed = controller.model;
    afterClose.complete();
    await until(() => bridge.isDisposed);
    expect(identical(controller.model, disposed), true);
  });

  test('one connection accepts 100000 books and preserves them after incomplete scans', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-100k-');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final provider = _FixtureProvider(directory.path);
    final location = _RecursiveLocation('single');
    provider.locations['single'] = location;
    final locations = LibraryLocations(store);
    final folders = LibraryFolders(
      Preferences(store),
      Library(store, managedDirectory: '${directory.path}/books'),
      locations,
      () async => '${directory.path}/unused',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [provider],
    );
    addTearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    await folders.add(
      LibraryConnection('single', 'Synthetic', 'fixture', {'root': 'single'}),
    );
    LocationEntry book(int i, {String? name}) => LocationEntry(
      key: 'book-$i',
      name: name ?? 'Book ${i.toString().padLeft(5, '0')}.cbz',
      isDirectory: false,
      size: i + 100,
      revision: 'revision-$i',
    );
    final complete = [
      for (var start = 0; start < 100000; start += 500)
        <LocationTreeEntry>[
          for (var i = start; i < start + 500; i++) ...[
            (
              entry: LocationEntry(
                key: 'directory-$i',
                name: 'Directory $i',
                isDirectory: true,
              ),
              depth: 0,
            ),
            (entry: book(i), depth: 1),
          ],
        ],
    ];
    // Exactly 100k books among 200k total entries, all in one connection.
    location.tree = complete;
    var files = await folders.discover();
    expect(folders.scanWarnings, isEmpty);
    expect(files.length, 100000);
    expect(files.map((f) => f.locationId).toSet(), {'single'});
    expect(files.map((f) => f.entry.key).toSet().length, 100000);
    expect(
      files.singleWhere((f) => f.entry.key == 'book-99999').entry.name,
      'Book 99999.cbz',
    );

    Future<void> retained() async {
      final catalog = await locations.catalog();
      expect(catalog.length, 100000);
      expect(
        catalog.singleWhere((f) => f.entry.key == 'book-99999').entry.revision,
        'revision-99999',
      );
      expect(
        catalog.singleWhere((f) => f.entry.key == 'book-0').entry.name,
        'Book 00000.cbz',
      );
    }

    // Exceed the book budget without exceeding the traversal budget.
    location.tree = [
      [
        for (var i = 0; i <= 100000; i++)
          (
            entry: book(i, name: i == 0 ? 'Overflow rename.cbz' : null),
            depth: 0,
          ),
      ],
    ];
    await folders.discover(refresh: true);
    expect(folders.scanWarnings, [(source: 'Synthetic', failure: null)]);
    await retained();
    location.tree = [
      for (final page in complete)
        [
          for (final item in page)
            if (item.entry.key == 'book-0')
              (entry: book(0, name: 'Overflow rename.cbz'), depth: item.depth)
            else
              item,
        ],
      [
        (
          entry: const LocationEntry(
            key: 'notes',
            name: 'Notes.log',
            isDirectory: false,
          ),
          depth: 0,
        ),
      ],
    ];
    await folders.discover(refresh: true);
    expect(folders.scanWarnings, [(source: 'Synthetic', failure: null)]);
    await retained();

    location.tree = [
      [
        (
          entry: const LocationEntry(
            key: 'book-0',
            name: 'Incomplete rename.cbz',
            isDirectory: false,
          ),
          depth: 0,
        ),
      ],
    ];
    location.failure = const LocationException(LocationFailure.offline);
    await folders.discover(refresh: true);
    expect(folders.scanWarnings, [
      (source: 'Synthetic', failure: LocationFailure.offline),
    ]);
    await retained();
    location.failure = null;
    final token = CancellationToken();
    location.afterPage = () async => token.cancel();
    await expectLater(
      folders.discover(refresh: true, cancellation: token),
      throwsA(
        isA<CoreException>().having(
          (error) => error.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
    await retained();

    // Recovery can publish a genuinely complete smaller catalog.
    location.afterPage = null;
    location.tree = [
      [(entry: book(99999), depth: 0)],
    ];
    files = await folders.discover(refresh: true);
    expect(folders.scanWarnings, isEmpty);
    expect(files.single.entry.key, 'book-99999');
    expect(files.single.entry.name, 'Book 99999.cbz');
  });

  test('recursive scan progress deduplicates books and incomplete scans retain catalog per source', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-discovery');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final provider = _FixtureProvider(directory.path);
    final recursive = _RecursiveLocation('recursive');
    final fallback = _PagedLocation('fallback');
    const book = LocationEntry(
      key: 'book',
      name: 'Book.epub',
      isDirectory: false,
    );
    const pdf = LocationEntry(
      key: 'pdf',
      name: 'Second.PDF',
      isDirectory: false,
    );
    const folder = LocationEntry(
      key: 'subfolder',
      name: 'Books',
      isDirectory: true,
    );
    const ignored = LocationEntry(
      key: 'text',
      name: 'Notes.log',
      isDirectory: false,
    );
    recursive.tree = [
      [(entry: book, depth: 32)],
      [],
      [
        (entry: book, depth: 32),
        (entry: pdf, depth: 0),
        (entry: ignored, depth: 0),
        (
          entry: const LocationEntry(
            key: 'bare',
            name: 'txt',
            isDirectory: false,
          ),
          depth: 0,
        ),
        (
          entry: const LocationEntry(
            key: 'hidden',
            name: '.txt',
            isDirectory: false,
          ),
          depth: 0,
        ),
      ],
    ];
    // Empty filtered pages with continuation and cyclic folder references are valid.
    fallback.pages[null] = [
      LocationPage([], nextCursor: '1'),
      LocationPage([folder]),
    ];
    fallback.pages['subfolder'] = [
      LocationPage([folder, pdf]),
    ];
    provider.locations.addAll({'recursive': recursive, 'fallback': fallback});
    final locations = LibraryLocations(store);
    final folders = LibraryFolders(
      Preferences(store),
      Library(store, managedDirectory: '${directory.path}/books'),
      locations,
      () async => '${directory.path}/unused',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [provider],
    );
    addTearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    for (final id in provider.locations.keys) {
      await folders.add(LibraryConnection(id, id, 'fixture', {'root': id}));
    }
    // The first source commits independently. Cancelling the next source
    // must leave the first available even if its retry cannot list it.
    final partial = CancellationToken();
    await expectLater(
      folders.discover(
        cancellation: partial,
        onProgress: (p) {
          if (p.sourceIndex == 2) partial.cancel();
        },
      ),
      throwsA(isA<CoreException>()),
    );
    recursive.failure = const LocationException(LocationFailure.offline);
    final retry = await folders.discover();
    expect(
      retry
          .where((f) => f.failure == LocationFailure.offline)
          .map((f) => f.entry.key),
      ['book', 'pdf'],
    );
    recursive.failure = null;
    final progress = <LibraryDiscoveryProgress>[];
    expect(
      (await folders.discover(
        refresh: true,
        onProgress: progress.add,
      )).map((f) => '${f.locationId}/${f.entry.key}'),
      ['recursive/book', 'recursive/pdf', 'fallback/pdf'],
    );
    expect(progress.where((p) => p.sourceIndex == 1).map((p) => p.booksFound), [
      0,
      1,
      1,
      2,
    ]);
    expect(progress.last.sourceCount, 2);
    expect(progress.last.booksFound, 1);
    expect(
      (await locations.catalog())
          .singleWhere((f) => f.locationId == 'fallback')
          .entry
          .folderName,
      'Books',
    );
    final original = (await locations.catalog())
        .map((f) => '${f.locationId}/${f.entry.key}')
        .toSet();
    // A partial failed source retains its unseen books while a healthy source updates.
    recursive.tree = [
      [(entry: pdf, depth: 0)],
    ];
    recursive.failure = const CoreException.malformed('Broken continuation');
    fallback.pages['subfolder'] = [
      LocationPage([book]),
    ];
    expect(
      (await folders.discover(refresh: true))
          .map((f) => '${f.locationId}/${f.entry.key}'),
      ['recursive/book', 'recursive/pdf', 'fallback/book'],
    );
    expect(folders.scanWarnings, [(source: 'recursive', failure: null)]);
    // Cancellation after a page never publishes that source's incomplete replacement.
    final token = CancellationToken();
    recursive.failure = null;
    await expectLater(
      folders.discover(
        refresh: true,
        cancellation: token,
        onProgress: (p) {
          if (p.booksFound == 1) token.cancel();
        },
      ),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
    expect(
      (await locations.catalog())
          .where((f) => f.locationId == 'recursive')
          .map((f) => '${f.locationId}/${f.entry.key}')
          .toSet(),
      original.where((key) => key.startsWith('recursive/')).toSet(),
    );
    // Both entry and candidate limits, and just past the depth boundary, retain catalog.
    for (final tree in <List<LocationTreeEntry>>[
      [(entry: pdf, depth: 33)],
      List.generate(maxDiscoveryEntries + 1, (_) => (entry: ignored, depth: 0)),
      List.generate(
        maxDiscoveredBooks + 1,
        (i) => (
          entry: LocationEntry(key: '$i', name: '$i.pdf', isDirectory: false),
          depth: 0,
        ),
      ),
    ]) {
      recursive.tree = [tree];
      await folders.discover(refresh: true);
      expect(folders.scanWarnings, [(source: 'recursive', failure: null)]);
      expect(
        (await locations.catalog()).where((f) => f.locationId == 'recursive'),
        hasLength(2),
      );
    }
    recursive.tree = [];
    await folders.discover(refresh: true);
    expect(
      (await locations.catalog()).where((f) => f.locationId == 'recursive'),
      isEmpty,
    );
    expect(folders.scanWarnings, isEmpty);
  });

  test('refresh isolates provider failures and retries without losing access', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-refresh');
    final store = await Store.open('${directory.path}/library.sqlite3');
    addTearDown(() async {
      await store.close();
      await directory.delete(recursive: true);
    });
    final source = Directory('${directory.path}/source')..createSync();
    File('packages/shosai_core/test/fixtures/sample.epub')
        .copySync('${source.path}/book.epub');
    final preferences = Preferences(store);
    final provider = _FixtureProvider(source.path);
    final connections = [
      for (final id in ['failing', 'healthy'])
        LibraryConnection(id, 'Books $id', 'fixture', {'root': source.path}),
    ];
    await preferences.set('device.library.folders', jsonEncode(connections));
    final folders = LibraryFolders(
      preferences,
      Library(store, managedDirectory: '${directory.path}/books'),
      LibraryLocations(store),
      () async => '${directory.path}/unused',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [provider],
    );
    for (final (failure, expectedFailure) in <(Object, LocationFailure?)>[
      (
        const LocationException(LocationFailure.offline),
        LocationFailure.offline,
      ),
      (
        const LocationException(LocationFailure.revoked),
        LocationFailure.revoked,
      ),
      (
        const CoreException(CoreErrorKind.unsupported, 'Unavailable provider.'),
        null,
      ),
      (StateError('Private adapter details must not reach the warning.'), null),
    ]) {
      provider.refreshFailures['failing'] = failure;
      final files = await folders.discover(refresh: true);
      expect(files.map((file) => file.locationId), ['failing', 'healthy']);
      expect(folders.scanWarnings, [
        (source: 'Books failing', failure: expectedFailure),
      ]);
      expect((await folders.list()).first.configuration, {'root': source.path});
      expect(folders.scanWarnings, [
        (source: 'Books failing', failure: expectedFailure),
      ]);
    }

    // Cancellation aborts the operation, rather than becoming a source warning.
    provider.refreshFailures['failing'] = const CoreException.cancelled();
    await expectLater(
      folders.discover(refresh: true),
      throwsA(
        isA<CoreException>().having(
          (error) => error.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
    provider.refreshFailures.clear();
    await folders.discover(refresh: true);
    expect(folders.scanWarnings, isEmpty);

    // A save error belongs to the application boundary, not to an adapter.
    final saved = await preferences.get('device.library.folders');
    provider.refreshedConfiguration['healthy'] = {
      'root': source.path,
      'oversized': 'x' * maxPreferenceValueBytes,
    };
    await expectLater(
      folders.discover(refresh: true),
      throwsA(
        isA<CoreException>().having(
          (error) => error.kind,
          'kind',
          CoreErrorKind.limitExceeded,
        ),
      ),
    );
    expect(await preferences.get('device.library.folders'), saved);
    expect((await folders.list()).last.configuration, {'root': source.path});
    expect(folders.scanWarnings, isEmpty);
    provider.refreshedConfiguration.clear();
    expect(await folders.discover(refresh: true), hasLength(2));
  });

  test('failed initialization retries and does not block kept books', () async {
    final directory = await Directory.systemTemp.createTemp(
      'shosai-load-retry',
    );
    final store = await Store.open('${directory.path}/library.sqlite3');
    addTearDown(() async {
      await store.close();
      await directory.delete(recursive: true);
    });
    final source = Directory('${directory.path}/source')..createSync();
    final original = File('packages/shosai_core/test/fixtures/sample.epub')
        .copySync('${source.path}/book.epub');
    final library = Library(
      store,
      managedDirectory: '${directory.path}/books',
      inspectors: {BookFormat.epub: const EpubInspector()},
    );
    final preferences = Preferences(store);
    final locations = LibraryLocations(store);
    final cache = BookFileCache(store, '${directory.path}/cache');
    final provider = _FixtureProvider(source.path);
    LibraryFolders open() => LibraryFolders(
      preferences,
      library,
      locations,
      () async => '${directory.path}/staged.epub',
      cache,
      providers: [provider],
    );
    var folders = open();
    await folders.add((await provider.setup('kept'))!);
    final book = await folders.importEntry(
      'kept',
      (await folders.browse('kept')).entries.single,
    );
    await folders.setKept(book.id, true);
    final saved = (await preferences.get('device.library.folders'))!;
    final bytes = original.readAsBytesSync();
    original.deleteSync();
    folders = open();
    await preferences.set('device.library.folders', 'not JSON');
    await expectLater(folders.list(), throwsFormatException);
    expect(
      await folders.withBookFile(book, (path) => File(path).readAsBytes()),
      bytes,
    );
    await preferences.set('device.library.folders', saved);
    // Even a failure after decoding must not memoize a failed initialization.
    provider.refreshedConfiguration['kept'] = {
      'root': source.path,
      'oversized': 'x' * maxPreferenceValueBytes,
    };
    await expectLater(folders.list(), throwsA(isA<CoreException>()));
    expect(await preferences.get('device.library.folders'), saved);
    provider.refreshedConfiguration.clear();
    expect((await folders.list()).single.id, 'kept');
    expect(
      await folders.withBookFile(book, (path) => File(path).readAsBytes()),
      bytes,
    );
    expect((await library.get(book.id))!.keptOnDevice, isTrue);
  });

  test(
    'a book removed from the library is not offered by the next scan',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'shosai-remove-source',
      );
      final store = await Store.open('${directory.path}/library.sqlite3');
      addTearDown(() async {
        await store.close();
        await directory.delete(recursive: true);
      });
      final source = Directory('${directory.path}/source')..createSync();
      final file = File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${source.path}/book.epub');
      final library = Library(
        store,
        managedDirectory: '${directory.path}/books',
        inspectors: {BookFormat.epub: const EpubInspector()},
      );
      final locations = LibraryLocations(store);
      final provider = _FixtureProvider(source.path);
      final folders = LibraryFolders(
        Preferences(store),
        library,
        locations,
        () async => '${directory.path}/staged.epub',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider],
      );
      addTearDown(folders.close);
      await folders.add(
        LibraryConnection('src', 'Books', 'fixture', {'root': source.path}),
      );
      final offered = await folders.discover();
      expect(offered.map((f) => f.entry.name), ['book.epub']);
      final book = await folders.importEntry('src', offered.single.entry);
      expect(await folders.discover(refresh: true), isEmpty);

      expect((await library.remove(book.id)).removed, true);
      expect((await library.page()).books, isEmpty);
      // The file is untouched, and the shelf does not offer it again.
      expect(file.existsSync(), isTrue);
      expect(await folders.discover(refresh: true), isEmpty);
      expect((await locations.hidden()).single.entry.name, 'book.epub');

      // The removal follows the content: rewritten in place under a new
      // modification time, or moved, the file still stays off the shelf.
      file.setLastModifiedSync(DateTime(2001));
      expect(await folders.discover(refresh: true), isEmpty);
      final moved = file.renameSync('${source.path}/moved.epub');
      final provisional = <LibrarySourceFile>[];
      expect(
        await folders.discover(
          refresh: true,
          onBatch: (_, _, files) => provisional.addAll(files),
        ),
        isEmpty,
      );
      expect(
        provisional,
        isEmpty,
        reason: 'Do not briefly offer a moved copy of removed content.',
      );
      expect((await locations.hidden()).single.entry.name, 'moved.epub');
      final safe = (
        entry: const LocationEntry(
          key: 'same',
          name: 'Safe.pdf',
          size: 7,
          isDirectory: false,
        ),
        depth: 0,
      );
      final hidden = (
        entry: LocationEntry(
          key: 'same',
          name: 'Hidden.pdf',
          size: moved.lengthSync(),
          sha256: book.contentHash,
          isDirectory: false,
        ),
        depth: 0,
      );
      final revisions = _RecursiveLocation('src')
        ..tree = [
          [safe, hidden],
          [safe],
          [hidden],
        ];
      provider.locations['src'] = revisions;
      final observations = <List<String>>[];
      await folders.discover(
        refresh: true,
        onBatch: (_, changed, files) {
          expect(changed, ['same']);
          observations.add([for (final f in files) f.entry.name]);
        },
      );
      expect(observations, [
        <String>[],
        ['Safe.pdf'],
        <String>[],
      ]);
      provider.locations.clear();
      moved.renameSync(file.path);
      expect(await folders.discover(refresh: true), isEmpty);
      expect((await locations.hidden()).single.entry.name, 'book.epub');

      // Unhiding offers it again, and opening it brings the book back.
      await locations.unhide((
        locationId: 'src',
        key: offered.single.entry.key,
      ));
      final again = await folders.discover(refresh: true);
      expect(again.map((f) => f.entry.name), ['book.epub']);
      final restored = await folders.importEntry('src', again.single.entry);
      expect(restored.contentHash, book.contentHash);
      expect(await locations.hidden(), isEmpty);
      expect(await folders.discover(refresh: true), isEmpty);

      // A file that changes after its book was removed is a new candidate.
      await library.remove(restored.id);
      file.writeAsBytesSync([...file.readAsBytesSync(), 0]);
      expect((await folders.discover(refresh: true)).map((f) => f.entry.name), [
        'book.epub',
      ]);
      expect(await locations.hidden(), isEmpty);
    },
  );

  test(
    'a removed book leaves a listed copy off the shelf without reading it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'shosai-remove-listed',
      );
      final store = await Store.open('${directory.path}/library.sqlite3');
      addTearDown(() async {
        await store.close();
        await directory.delete(recursive: true);
      });
      final library = Library(
        store,
        managedDirectory: '${directory.path}/books',
        inspectors: {BookFormat.epub: const EpubInspector()},
      );
      final book = (await library.importFile(
        File('packages/shosai_core/test/fixtures/sample.epub')
            .copySync('${directory.path}/book.epub')
            .path,
        managed: false,
      )).book!;
      final locations = LibraryLocations(store);
      final provider = _FixtureProvider(directory.path);
      // A listing-only provider that reports each file's SHA-256, as Google
      // Drive does: it fails any read.
      provider.locations['drive'] = _PagedLocation('drive')
        ..pages[null] = [
          LocationPage([
            LocationEntry(
              key: 'copy',
              name: 'copy.epub',
              isDirectory: false,
              size: book.fileSize,
              revision: '1',
              sha256: book.contentHash,
            ),
          ]),
        ];
      final folders = LibraryFolders(
        Preferences(store),
        library,
        locations,
        () async => '${directory.path}/staged.epub',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider],
      );
      addTearDown(folders.close);
      await folders.add(
        LibraryConnection('drive', 'Drive', 'fixture', {
          'root': directory.path,
        }),
      );
      expect((await folders.discover()).single.entry.key, 'copy');

      expect((await library.remove(book.id)).removed, true);
      // The listing from before the removal no longer offers the copy, and
      // a fresh one hides it by its reported digest.
      expect(await folders.discover(), isEmpty);
      expect(await folders.discover(refresh: true), isEmpty);
      expect((await locations.hidden()).single.entry.key, 'copy');
    },
  );

  testWidgets('settings manages multiple independent connections', (
    tester,
  ) async {
    Uri? authorization;
    const browserChannel = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      browserChannel,
      (call) async {
        if (call.method == 'launch') {
          authorization = Uri.parse((call.arguments as Map)['url'] as String);
        }
        return true;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        browserChannel,
        null,
      ),
    );
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final (directory, core) = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'shosai-connections',
      );
      final core = await ShosaiCore.open(
        directory.path,
        pdfEngine: PdfrxPdfEngine(),
      );
      for (final id in ['one', 'two']) {
        final source = Directory('${directory.path}/$id')..createSync();
        if (id == 'two') {
          File('packages/shosai_core/test/fixtures/sample.epub')
              .copySync('${source.path}/discovered.epub');
        }
        await core.folders.add(
          LibraryConnection(id, 'Books $id', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
      }
      return (directory, core);
    }))!;
    final bridge = ApplicationBridge(core);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      var closed = false;
      final closing = () async {
        bridge.dispose();
        await bridge.drain();
        await core.close();
        await directory.delete(recursive: true);
      }().whenComplete(() => closed = true);
      for (var frame = 0; frame < 500 && !closed; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(closed, isTrue);
      await closing;
    });
    await tester.pumpWidget(
      productionShell(
        home: ProductShell(
          bridgeFactory: () => bridge,
          readerBuilder: (_, book, _, _, _, _, _, _, _, _) => Text(
            'Reading ${book.title}',
            key: const ValueKey('source-reader'),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      // Allow the real filesystem and database effects to complete.
      for (var attempt = 0; attempt < 30; attempt++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
    }

    await settle();
    // A preview updates the generated cover before the edition card gets its
    // reconciled title. Wait for the card label, not the text on its cover.
    final sourceTitle = find.byElementPredicate(
      (element) =>
          element.widget is Text &&
          (element.widget as Text).data == 'Sample Book' &&
          element.findAncestorWidgetOfExactType<ShellGeneratedCover>() == null,
      description: 'Sample Book card title',
    );
    for (
      var attempt = 0;
      attempt < 20 && sourceTitle.evaluate().isEmpty;
      attempt++
    ) {
      await settle();
    }
    expect(sourceTitle, findsOneWidget);
    expect(find.text('discovered'), findsNothing);
    expect((await tester.runAsync(core.library.page))!.bookCount, 0);
    expect(find.text('Connections'), findsNothing);
    await tester.tap(find.text('Settings'));
    await settle();
    // Settings opens on its sources, listed in place.
    expect(find.text('Books one'), findsOneWidget);
    expect(find.text('Books two'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-index-reading')));
    await settle();
    // Settings is one page, so the switch is found by its row's label.
    final continuous = find.descendant(
      of: find
          .ancestor(
            of: find.text('Continuous reading'),
            matching: find.byType(InkWell),
          )
          .first,
      matching: find.byType(ShadSwitch),
    );
    await tester.ensureVisible(continuous);
    await settle();
    final before = tester.widget<ShadSwitch>(continuous).value;
    await tester.tap(continuous);
    await tester.tap(find.byKey(const ValueKey('settings-index-sources')));
    await settle();
    await captureHarnessArtifact(tester, 'dropbox-connections');
    await tester.tap(find.byKey(const ValueKey('settings-add-dropbox')));
    await settle();
    if (DropboxConnectionProvider.defaultClientId.isEmpty) {
      expect(authorization, null);
      expect(find.textContaining('Dropbox is not configured'), findsOneWidget);
      await captureHarnessArtifact(tester, 'dropbox-registration-required');
      await tester.tap(find.widgetWithText(ShadButton, 'Close').last);
    } else {
      expect(
        authorization!.queryParameters['client_id'],
        DropboxConnectionProvider.defaultClientId,
      );
      expect(authorization!.queryParameters['code_challenge_method'], 'S256');
      expect(find.textContaining('Dropbox is not configured'), findsNothing);
      expect(find.textContaining('Add your books to this app'), findsOneWidget);
      await captureHarnessArtifact(tester, 'dropbox-default-configured');
      await tester.tap(find.widgetWithText(ShadButton, 'Cancel').last);
    }
    await settle();
    expect((await tester.runAsync(core.folders.list))!.length, 2);
    expect(find.text('Books two'), findsOneWidget);
    // A source opened with the pointer closes with Escape.
    await tester.tap(find.byKey(const ValueKey('settings-source-one')));
    await settle();
    expect(find.byKey(const ValueKey('settings-source-panel')), findsOne);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(find.byKey(const ValueKey('settings-source-panel')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-source-one')));
    await settle();
    expect(find.byKey(const ValueKey('settings-source-panel')), findsOne);
    // The reader names the source; its kind still shows beside the name.
    final save = find.byKey(const ValueKey('settings-source-name-save'));
    expect(tester.widget<ShadButton>(save).enabled, isFalse);
    await tester.enterText(
      find.byKey(const ValueKey('settings-source-name')),
      'Old shelf',
    );
    await tester.pump();
    await tester.tap(save);
    await settle();
    // The folder keeps its own name; only the source is called otherwise.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-source-panel')),
        matching: find.text('Books one'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-source-one')),
        matching: find.text('Old shelf'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-source-one')),
        matching: find.text('Folder · Source folder: Books one'),
      ),
      findsOneWidget,
    );
    expect(
      (await tester.runAsync(core.folders.list))!.first.label,
      'Old shelf',
    );
    await tester.tap(find.byKey(const ValueKey('settings-source-disconnect')));
    await settle();
    expect(find.text('Disconnect Old shelf?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-disconnect-confirm')));
    await settle();
    expect(find.text('Old shelf'), findsNothing);
    expect(find.text('Books two'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-source-panel')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-index-reading')));
    await settle();
    expect(
      tester.widget<ShadSwitch>(continuous).value,
      !before,
      reason: 'connection management preserves reader settings',
    );
    // Check the disconnect before navigating back. The library refresh
    // takes the folder queue and can need more widget pumps to finish;
    // awaiting a list behind it in runAsync would stop those pumps.
    expect(
      (await tester.runAsync(core.folders.list))!.map((grant) => grant.id),
      ['two'],
    );
    await tester.tap(find.text('Library'));
    await settle();
    final sourceButton = find.ancestor(
      of: sourceTitle,
      matching: find.byWidgetPredicate(
        (w) => w is ShadButton && w.enabled && w.onPressed != null,
      ),
    );
    // Use the reader's existing wait budget for both the shelf refresh and
    // opening the book. Do not interact with the loading or disabled card.
    var remaining = 20;
    while (remaining > 0 && sourceButton.evaluate().length != 1) {
      remaining--;
      await settle();
    }
    expect(sourceButton, findsOneWidget);
    await tester.ensureVisible(sourceTitle);
    await tester.pump();
    await tester.tap(sourceTitle);
    final reader = find.byKey(const ValueKey('source-reader'));
    while (remaining > 0 && reader.evaluate().isEmpty) {
      remaining--;
      await settle();
    }
    expect(reader, findsOneWidget);
    final book = (await tester.runAsync(core.library.page))!.books.single;
    expect(find.text('Reading ${book.title}'), findsOneWidget);
    expect(book.located, isTrue);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Library'));
    await settle();
    await tester.pumpWidget(const SizedBox());
    await settle();
  });

  testWidgets('leaving Settings refreshes the shelf without waiting for an '
      'abandoned sign-in', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final signIn = Completer<void>();
    final (directory, store, folders) = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('leave-settings');
      final drive = Directory('${directory.path}/drive')..createSync();
      final dropbox = Directory('${directory.path}/dropbox')..createSync();
      File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${dropbox.path}/discovered.epub');
      final folder = Directory('${directory.path}/folder')..createSync();
      File('packages/shosai_core/test/fixtures/sample.pdf')
          .copySync('${folder.path}/Added Later.pdf');
      final store = await Store.open('${directory.path}/library.sqlite3');
      final driveProvider = _FixtureProvider(drive.path, id: 'google-drive')
        ..setupGate = signIn.future;
      final folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [
          driveProvider,
          _FixtureProvider(dropbox.path, id: 'dropbox'),
          _FixtureProvider(folder.path, id: 'folder'),
        ],
      );
      await folders.add(
        LibraryConnection('a', 'Drive A', 'google-drive', {
          'root': drive.path,
          'credential': 'a',
        }),
      );
      await folders.add(
        LibraryConnection('b', 'Dropbox B', 'dropbox', {
          'root': dropbox.path,
          'credential': 'b',
        }),
      );
      return (directory, store, folders);
    }))!;
    final bridge = _SourceBridge(folders, books: const []);
    addTearDown(() async {
      if (!signIn.isCompleted) signIn.complete();
      await tester.pumpWidget(const SizedBox());
      var closed = false;
      final closing = () async {
        await folders.close();
        await store.close();
        await directory.delete(recursive: true);
      }().whenComplete(() => closed = true);
      for (var frame = 0; frame < 500 && !closed; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(closed, isTrue);
      await closing;
    });
    await tester.pumpWidget(
      productionShell(
        home: ProductShell(
          bridgeFactory: () => bridge,
          readerBuilder: (_, _, _, _, _, _, _, _, _, _) => const SizedBox(),
        ),
      ),
    );
    Future<void> settle() async {
      for (var attempt = 0; attempt < 30; attempt++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
    }

    Future<void> settleUntil(bool Function() ready) async {
      for (var attempt = 0; attempt < 20 && !ready(); attempt++) {
        await settle();
      }
    }

    final book = find.text('Sample Book');
    final added = find.textContaining('Added Later');
    await settleUntil(() => book.evaluate().isNotEmpty);
    expect(book, findsWidgets);
    expect(added, findsNothing);

    await tester.tap(find.text('Settings'));
    await settle();
    // Drive A's sign-in is opened in the browser and abandoned there.
    await tester.tap(find.byKey(const ValueKey('settings-source-a')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-source-sign-in')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-source-close')));
    await settle();
    // Dropbox B is disconnected.
    await tester.tap(find.byKey(const ValueKey('settings-source-b')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-source-disconnect')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-disconnect-confirm')));
    await settle();
    expect(find.text('Dropbox B'), findsNothing);
    // And a folder is added.
    await tester.tap(find.byKey(const ValueKey('settings-add-folder')));
    await settle();

    await tester.tap(find.text('Library'));
    await settleUntil(() => added.evaluate().isNotEmpty);
    expect(signIn.isCompleted, isFalse);
    expect(book, findsNothing);
    expect(
      added,
      findsWidgets,
      reason: 'the library rescans its sources at once',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sign in again on a Dropbox source authorizes the app it was '
      'connected with, not this build\'s app', (tester) async {
    final (directory, store, folders) = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('saved-key');
      final store = await Store.open('${directory.path}/library.sqlite3');
      final folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [_FixtureProvider(directory.path, id: 'dropbox')],
      );
      await folders.add(
        LibraryConnection('saved', 'Dropbox', 'dropbox', {
          'root': directory.path,
          'credential': 'old',
          'clientId': 'saved-app-key',
        }),
      );
      return (directory, store, folders);
    }))!;
    expect(DropboxConnectionProvider.defaultClientId, isNot('saved-app-key'));
    final launched = <Uri>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        launched.add(Uri.parse((call.arguments as Map)['url'] as String));
        return true;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        null,
      ),
    );
    final bridge = _SourceBridge(folders, books: const []);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      var closed = false;
      final closing = () async {
        await folders.close();
        await store.close();
        await directory.delete(recursive: true);
      }().whenComplete(() => closed = true);
      for (var frame = 0; frame < 500 && !closed; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      await closing;
    });
    await tester.pumpWidget(
      productionShell(
        home: ProductShell(
          bridgeFactory: () => bridge,
          readerBuilder: (_, _, _, _, _, _, _, _, _, _) => const SizedBox(),
        ),
      ),
    );
    Future<void> settle() async {
      for (var attempt = 0; attempt < 30; attempt++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
    }

    await settle();
    await tester.tap(find.text('Settings'));
    await settle();
    await tester.tap(find.byKey(const ValueKey('settings-source-saved')));
    await settle();
    final signIn = find.byKey(const ValueKey('settings-source-sign-in'));
    await tester.ensureVisible(signIn);
    await settle();
    await tester.tap(signIn);
    await settle();
    expect(launched.single.queryParameters['client_id'], 'saved-app-key');
    // Abandoning the sign-in leaves the source as it was.
    await tester.tap(find.text('Cancel').last);
    await settle();
    expect((await tester.runAsync(folders.list))!.single.configuration, {
      'root': directory.path,
      'credential': 'old',
      'clientId': 'saved-app-key',
    });
    expect(tester.takeException(), isNull);
  });

  for (final (locale, action, useRoot) in [
    for (final locale in [const Locale('en'), const Locale('ja')])
      for (final action in ['folder', 'dropbox', 'google-drive'])
        for (final root in [false, if (action != 'folder') true])
          (locale, action, root),
  ]) {
    testWidgets(
      '$action confirms ${useRoot ? 'root' : 'subfolder'} without importing books (${locale.languageCode})',
      (tester) async {
        final setup = (await tester.runAsync(() async {
          final directory = await Directory.systemTemp.createTemp(
            'shosai-folders-ui',
          );
          final store = await Store.open('${directory.path}/library.sqlite3');
          final library = Library(
            store,
            managedDirectory: '${directory.path}/managed',
            inspectors: {BookFormat.epub: const EpubInspector()},
          );
          final source = Directory('${directory.path}/source')..createSync();
          Directory('${source.path}/Reading').createSync();
          File('packages/shosai_core/test/fixtures/sample.epub')
              .copySync('${source.path}/Reading/chosen.epub');
          File('packages/shosai_core/test/fixtures/sample.pdf')
              .copySync('${source.path}/unopened.pdf');
          final staging = Directory('${directory.path}/staging')..createSync();
          var stagingPath = staging.path;
          if (!Platform.isWindows) {
            // Reproduce macOS's /var versus /private/var staging paths on
            // every POSIX host, without mistaking one file for two copies.
            final alias = Link('${directory.path}/staging-alias')
              ..createSync(staging.path);
            stagingPath = alias.path;
          }
          var serial = 0;
          final provider = _FixtureProvider(source.path, id: action);
          final folders = LibraryFolders(
            Preferences(store),
            library,
            LibraryLocations(store),
            () async => '$stagingPath/stage-${serial++}',
            BookFileCache(store, '${directory.path}/cache'),
            providers: [provider],
          );
          return (directory, store, library, folders, source, provider);
        }))!;
        final (directory, store, library, folders, source, provider) = setup;
        addTearDown(() async {
          await tester.runAsync(() async {
            await store.close();
            await directory.delete(recursive: true);
          });
        });
        Future<LibraryConnection?> connect(String id, String selected) async =>
            LibraryConnection(id, 'Books', provider.id, {
              'root': source.path,
              'setup': selected,
            });
        final controller = FoldersController(
          folders: folders,
          // Local metadata fixtures exercise all three independent setup
          // intents together, not live cloud OAuth/device acceptance.
          setup: (id) => connect(id, 'folder'),
          setupDropbox: (id, {appKey}) => connect(id, 'dropbox'),
          setupGoogleDrive: (id) => connect(id, 'google-drive'),
          confirmRemoval: (_) async => true,
        )..dispatch(const FoldersStarted());
        addTearDown(controller.dispose);
        tester.view.physicalSize = locale.languageCode == 'ja'
            ? const Size(390, 844)
            : const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.platformDispatcher.platformBrightnessTestValue =
            locale.languageCode == 'ja' ? Brightness.dark : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.pumpWidget(
          ShosaiShell(
            locale: locale,
            home: RepaintBoundary(
              key: harnessBoundaryKey,
              child: SettingsSourcesHarness(controller: controller),
            ),
          ),
        );
        Future<void> settle() async {
          for (
            var attempt = 0;
            controller.model.busy && attempt < 500;
            attempt++
          ) {
            await tester.pump(const Duration(milliseconds: 16));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
          }
          expect(controller.model.busy, isFalse);
          await tester.pumpAndSettle();
          expect(controller.model.busy, isFalse);
          expect(tester.takeException(), isNull);
        }

        await settle();
        expect(find.byKey(const ValueKey('settings-add-dropbox')), findsOne);
        expect(
          find.byKey(const ValueKey('settings-add-google-drive')),
          findsOne,
        );
        await tester.tap(find.byKey(ValueKey('settings-add-$action')));
        await settle();
        if (action == 'folder') {
          await tester.tap(find.text('Books'));
          await settle();
          expect(find.text(l10n.locationSourceFolder), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('settings-source-change')),
          );
          await settle();
        } else {
          expect(find.text(l10n.locationConfirmSource), findsOneWidget);
          expect(
            find.text(
              action == 'google-drive'
                  ? l10n.locationMyDrive
                  : l10n.locationDropboxAppFolder,
            ),
            findsOneWidget,
          );
          expect(controller.model.pending, isNotNull);
          expect(await tester.runAsync(folders.list), isEmpty);
          expect(await tester.runAsync(folders.discover), isEmpty);
          expect(
            await tester.runAsync(() => LibraryLocations(store).catalog()),
            isEmpty,
          );
          await captureHarnessArtifact(
            tester,
            'onboarding-$action-${locale.languageCode}-pending',
          );
          // A cancelled attempt is never adopted, even if the dialog later closes.
          await tester.tap(find.text(l10n.locationCancel));
          await settle();
          expect(await tester.runAsync(folders.list), isEmpty);
          expect(provider.released, hasLength(1));
          expect(controller.model.selected, isNull);
          await captureHarnessArtifact(
            tester,
            'onboarding-$action-${locale.languageCode}-cancelled',
          );
          await tester.tap(find.byKey(ValueKey('settings-add-$action')));
          await settle();
        }
        expect(find.text('unopened.pdf'), findsNothing);
        if (!useRoot) {
          await tester.tap(find.text('Reading'));
          await settle();
        }
        expect(find.text('chosen.epub'), findsNothing);
        await tester.tap(find.text(l10n.locationUseFolder));
        await settle();
        expect(find.text(l10n.locationSourceFolder), findsOneWidget);
        expect(controller.model.pending, isNull);
        // The details name the folder chosen: the account's root by its
        // own name, never the source's.
        final root = switch (action) {
          'google-drive' => l10n.locationMyDrive,
          'dropbox' => l10n.locationDropboxAppFolder,
          _ => null,
        };
        if (root != null) {
          expect(find.text(root), useRoot ? findsOneWidget : findsNothing);
        }
        expect(
          controller.model.grants.single.directory,
          useRoot ? null : 'Reading',
        );
        if (!useRoot) expect(find.text('Reading'), findsOneWidget);
        await captureHarnessArtifact(
          tester,
          'onboarding-$action-${locale.languageCode}-${useRoot ? 'root' : 'subfolder'}-confirmed',
        );
        expect((await tester.runAsync(library.page))!.bookCount, 0);
        final files = (await tester.runAsync(folders.discover))!;
        expect(
          files.map((file) => file.entry.name),
          useRoot ? ['unopened.pdf', 'chosen.epub'] : ['chosen.epub'],
        );
        final connection = controller.model.grants.single;
        expect(connection.provider, action);
        expect(connection.configuration, {
          'root': source.path,
          'setup': action,
        });
        await tester.tap(
          find.byKey(const ValueKey('settings-source-disconnect')),
        );
        await settle();
        expect(find.text('Books'), findsNothing);
        expect((await tester.runAsync(library.page))!.bookCount, 0);
        expect(File('${source.path}/Reading/chosen.epub').existsSync(), isTrue);
        await expectLater(
          provider.open(connection),
          throwsA(isA<LocationException>()),
        );
      },
    );
  }

  group('Settings sources', () {
    late Directory directory;
    late Store store;
    late _FixtureProvider provider;
    late _FixtureProvider folderProvider;
    late LibraryFolders folders;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('settings-sources');
      store = await Store.open('${directory.path}/library.sqlite3');
      provider = _FixtureProvider(directory.path, id: 'dropbox');
      folderProvider = _FixtureProvider(directory.path, id: 'folder');
      folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider, folderProvider],
      );
    });

    tearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });

    FoldersController controllerFor(
      String credential, {
      Future<bool> Function(LibraryConnection)? confirmRemoval,
    }) => FoldersController(
      folders: folders,
      setup: (id) async => LibraryConnection(id, 'Books', 'folder', {
        'root': directory.path,
        'credential': credential,
      }),
      setupDropbox: (id, {appKey}) async => LibraryConnection(
        id,
        'Dropbox',
        'dropbox',
        {'root': directory.path, 'credential': credential},
      ),
      confirmRemoval: confirmRemoval ?? (_) async => false,
    );

    Future<void> addConnections(
      List<(String, String, String)> connections,
    ) async {
      for (final (id, kind, credential) in connections) {
        await folders.add(
          LibraryConnection(id, id, kind, {
            'root': directory.path,
            'credential': credential,
            if (kind == 'dropbox') 'clientId': 'fixture-app-key',
          }),
        );
      }
    }

    test('the reconnect notice opens the source that stopped allowing '
        'access, and reconnecting clears its status', () async {
      await addConnections([
        ('working', 'dropbox', 'ok'),
        ('revoked', 'dropbox', 'gone'),
      ]);
      provider.releasedCredentials.add('gone');
      await folders.discover();
      final controller = controllerFor('new');
      addTearDown(controller.dispose);

      // The notice's request arrives while the connections still load.
      controller.dispatch(const FoldersStarted());
      controller.dispatch(const FoldersQueued(FoldersAttentionRequested()));
      await controller.drain();
      expect(controller.model.selected, 'revoked');
      expect(controller.model.failures, {'revoked': LocationFailure.revoked});
      expect(controller.changed, isFalse);

      controller.dispatch(const FoldersReconnectRequested());
      await controller.drain();
      expect(controller.model.selected, 'revoked');
      expect(
        controller.model.failures,
        isEmpty,
        reason: 'the new authorization has read the source',
      );
      expect(
        controller.model.grants
            .firstWhere((grant) => grant.id == 'revoked')
            .configuration['credential'],
        'new',
      );
      expect(controller.changed, isTrue, reason: 'the library rescans');

      // A later scan by the library shows in the open Settings.
      provider.releasedCredentials.add('ok');
      await folders.discover(refresh: true);
      controller.dispatch(const FoldersStatusChanged());
      expect(controller.model.failures, {'working': LocationFailure.revoked});
      expect(controller.model.selected, 'revoked');
    });

    test('a desktop folder that stopped allowing access is never swapped '
        'for another folder chosen in its place', () async {
      await addConnections([('shelf', 'folder', 'old')]);
      folderProvider.releasedCredentials.add('old');
      await folders.discover();
      // A second folder with the same layout could be picked instead.
      final controller = controllerFor('another-folder');
      addTearDown(controller.dispose);
      controller.dispatch(
        const FoldersStarted(then: FoldersAttentionRequested()),
      );
      await controller.drain();
      expect(controller.model.selected, 'shelf');
      expect(controller.canReconnect(controller.model.grants.single), isFalse);

      controller.dispatch(const FoldersReconnectRequested());
      await controller.drain();
      expect(
        (await folders.list()).single.configuration['credential'],
        'old',
        reason: 'the folder is disconnected and added anew instead',
      );
      expect(controller.changed, isFalse);
    });

    test('closing the details while a sign-in is open abandons it at once '
        'and releases the late authorization', () async {
      await addConnections([
        ('working', 'dropbox', 'ok'),
        ('revoked', 'dropbox', 'gone'),
      ]);
      provider.releasedCredentials.add('gone');
      await folders.discover();
      final authorization = Completer<LibraryConnection?>();
      final controller = FoldersController(
        folders: folders,
        setup: (_) async => null,
        setupDropbox: (_, {appKey}) => authorization.future,
        confirmRemoval: (_) async => false,
      );
      addTearDown(controller.dispose);
      controller.dispatch(
        const FoldersStarted(then: FoldersAttentionRequested()),
      );
      await controller.drain();
      controller.dispatch(const FoldersReconnectRequested());
      await Future<void>.delayed(Duration.zero);
      expect(controller.model.busy, isTrue);

      controller.dispatch(const FoldersClosed());
      expect(controller.model.busy, isFalse);
      controller.dispatch(const FoldersSelected('working'));
      expect(controller.model.selected, 'working');

      authorization.complete(
        LibraryConnection('revoked', 'Dropbox', 'dropbox', {
          'root': directory.path,
          'credential': 'late',
        }),
      );
      await controller.drain();
      expect(controller.model.selected, 'working');
      expect(provider.releasedCredentials, contains('late'));
      expect(
        (await folders.list())
            .firstWhere((grant) => grant.id == 'revoked')
            .configuration['credential'],
        'gone',
      );
      expect(controller.changed, isFalse);
    });

    test('a new connection waiting for its folder is neither replaced nor '
        'abandoned, and closing releases it', () async {
      await addConnections([('saved', 'dropbox', 'ok')]);
      final controller = controllerFor('pending');
      addTearDown(controller.dispose);
      controller.dispatch(
        const FoldersStarted(then: FoldersAddDropboxRequested()),
      );
      await controller.drain();
      final pending = controller.model.pending;
      expect(pending, isNotNull);
      expect(controller.model.choosingDirectory, isTrue);

      controller.dispatch(const FoldersSelected('saved'));
      controller.dispatch(const FoldersAddDropboxRequested());
      controller.dispatch(const FoldersAddRequested());
      controller.dispatch(const FoldersAttentionRequested());
      await controller.drain();
      expect(controller.model.pending, same(pending));
      expect(controller.model.selected, pending!.id);

      controller.dispatch(const FoldersClosed());
      await controller.drain();
      expect(controller.model.selected, isNull);
      expect(controller.model.pending, isNull);
      expect((await folders.list()).map((grant) => grant.id), ['saved']);
      expect(provider.releasedCredentials, contains('pending'));
      expect(controller.changed, isFalse);
    });

    test('closing the details after a disconnect was saved still shows it '
        'and rescans', () async {
      await addConnections([
        ('keep', 'dropbox', 'ok'),
        ('drop', 'dropbox', 'old'),
      ]);
      final confirmed = Completer<bool>();
      final controller = controllerFor(
        'unused',
        confirmRemoval: (_) => confirmed.future,
      );
      addTearDown(controller.dispose);
      controller.dispatch(const FoldersStarted());
      await controller.drain();
      controller.dispatch(const FoldersSelected('drop'));
      // Releasing the credential, after the removal was saved, is held and
      // then fails.
      final release = Completer<void>();
      provider.releaseGate = release.future;
      provider.releaseFailures['drop'] = StateError('vault unavailable');
      controller.dispatch(const FoldersRemoveRequested('drop'));
      confirmed.complete(true);
      while (provider.releaseCalls['drop'] == null) {
        await Future<void>.delayed(Duration.zero);
      }
      controller.dispatch(const FoldersClosed());
      release.complete();
      await controller.drain();
      expect(controller.model.error, isNull);
      expect(provider.released, isNot(contains('drop')));
      expect(controller.cleanupPending.map((grant) => grant.id), ['drop']);
      expect(controller.model.selected, isNull);
      expect(controller.model.busy, isFalse);
      expect(controller.model.grants.map((grant) => grant.id), ['keep']);
      expect(
        controller.changed,
        isTrue,
        reason: 'a failed cleanup still leaves the connection removed',
      );

      // The sign-in left on the device is deleted when asked again.
      provider.releaseGate = null;
      provider.releaseFailures.remove('drop');
      controller.dispatch(const FoldersCleanupRetried());
      await controller.drain();
      expect(provider.released, contains('drop'));
      expect(controller.cleanupPending, isEmpty);
      expect(controller.model.error, isNull);
    });

    test('sign-ins a disconnect could not delete are kept until deleting '
        'them succeeds, across Settings and a restart', () async {
      await addConnections([
        ('keep', 'dropbox', 'ok'),
        ('first', 'dropbox', 'one'),
        ('second', 'dropbox', 'two'),
      ]);
      provider.releaseFailures['first'] = StateError('vault locked');
      provider.releaseFailures['second'] = StateError('vault locked');
      final controller = controllerFor(
        'unused',
        confirmRemoval: (_) async => true,
      );
      controller.dispatch(const FoldersStarted());
      await controller.drain();
      controller.dispatch(const FoldersRemoveRequested('first'));
      await controller.drain();
      controller.dispatch(const FoldersRemoveRequested('second'));
      await controller.drain();
      expect(controller.model.error, isNull);
      expect(controller.model.grants.map((grant) => grant.id), ['keep']);
      expect(controller.cleanupPending.map((grant) => grant.id), [
        'first',
        'second',
      ]);

      // Leaving Settings tries again, and the vault is still locked.
      controller.dispose();
      await controller.drain();
      expect(provider.releaseCalls, {'first': 2, 'second': 2});
      final saved = (await Preferences(store).get('device.library.releases'))!;
      expect(saved, isNot(contains('token')));

      // The app restarts with the vault unlocked: the next Settings shows
      // both and deletes both.
      await folders.close();
      provider.releaseFailures.clear();
      folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider, folderProvider],
      );
      final reopened = controllerFor('unused');
      addTearDown(reopened.dispose);
      reopened.dispatch(const FoldersStarted());
      await reopened.drain();
      expect(reopened.model.grants.map((grant) => grant.id), ['keep']);
      expect(reopened.cleanupPending.map((grant) => grant.id), [
        'first',
        'second',
      ]);
      expect(reopened.canRetryCleanup, isTrue);
      reopened.dispatch(const FoldersCleanupRetried());
      await reopened.drain();
      expect(reopened.cleanupPending, isEmpty);
      expect(provider.releasedCredentials, containsAll(['one', 'two']));
      expect(await Preferences(store).get('device.library.releases'), '[]');
      expect(
        (await folders.list()).single.configuration['credential'],
        'ok',
        reason: 'the remaining source keeps its sign-in',
      );
    });

    test('with no room to record a sign-in, disconnecting deletes it first '
        'and keeps the source if that fails', () async {
      await addConnections([
        ('keep', 'dropbox', 'ok'),
        ('drop', 'dropbox', 'old'),
      ]);
      final preferences = Preferences(store);
      final values = await preferences.getAll();
      for (var index = 0; values.length < maxPreferenceRows; index++) {
        values['padding-$index'] = '';
      }
      await preferences.setAll(values);
      provider.releaseFailures['drop'] = StateError('vault locked');
      final controller = controllerFor(
        'unused',
        confirmRemoval: (_) async => true,
      );
      controller.dispatch(const FoldersStarted());
      await controller.drain();
      controller.dispatch(const FoldersRemoveRequested('drop'));
      await controller.drain();
      expect(controller.model.error, isNotNull, reason: 'not disconnected');
      expect(controller.model.grants.map((grant) => grant.id), [
        'keep',
        'drop',
      ]);
      expect(controller.cleanupPending, isEmpty);
      expect(provider.releasedCredentials, isEmpty);
      controller.dispose();
      await controller.drain();

      // After a restart the source and its sign-in are both still there.
      await folders.close();
      folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider, folderProvider],
      );
      expect(
        (await folders.list())
            .firstWhere((grant) => grant.id == 'drop')
            .configuration['credential'],
        'old',
      );
      await folders.browse('drop');

      // With the vault unlocked, disconnecting again completes.
      provider.releaseFailures.clear();
      final again = controllerFor('unused', confirmRemoval: (_) async => true);
      addTearDown(again.dispose);
      again.dispatch(const FoldersStarted());
      await again.drain();
      again.dispatch(const FoldersRemoveRequested('drop'));
      await again.drain();
      expect(again.model.error, isNull);
      expect(again.model.grants.map((grant) => grant.id), ['keep']);
      expect(again.cleanupPending, isEmpty);
      expect(provider.releasedCredentials, ['old']);
      expect(await preferences.get('device.library.releases'), isNull);
    });

    test('a source keeps its kind, sign-in and books under the name the '
        'reader gives it, across a restart', () async {
      File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${directory.path}/book.epub');
      await addConnections([
        ('work', 'dropbox', 'one'),
        ('home', 'dropbox', 'two'),
      ]);
      final controller = controllerFor('unused');
      addTearDown(controller.dispose);
      controller.dispatch(const FoldersStarted());
      await controller.drain();
      Future<int> generation() async => (await folders.saveOptions()).locations
          .firstWhere((location) => location.connection.id == 'work')
          .generation;
      final before = await generation();
      await folders.previewSourceFiles(
        await folders.discover(),
        onPreviewed: (_) {},
      );
      controller.dispatch(const FoldersSelected('work'));
      controller.dispatch(const FoldersRenameRequested('  Work Dropbox  '));
      await controller.drain();
      final renamed = controller.model.grants.firstWhere(
        (grant) => grant.id == 'work',
      );
      expect(renamed.label, 'Work Dropbox');
      expect(renamed.provider, 'dropbox');
      expect(renamed.configuration['credential'], 'one');
      expect(controller.model.selected, 'work');
      expect(
        controller.model.grants.firstWhere((grant) => grant.id == 'home').label,
        'home',
      );
      expect(controller.changed, isTrue, reason: 'the library rescans');
      expect(
        await generation(),
        before,
        reason: 'a download already headed for the source still lands',
      );
      final listed = (await folders.discover()).where(
        (file) => file.locationId == 'work',
      );
      expect(listed.map((file) => file.source), everyElement('Work Dropbox'));
      expect(
        listed.map((file) => file.title),
        allOf(isNotEmpty, everyElement('Sample Book')),
        reason: 'what the file says about itself is kept',
      );

      // An empty name is refused and the source keeps its name.
      controller.dispatch(const FoldersRenameRequested('   '));
      await controller.drain();
      expect(controller.model.error, isNotNull);
      expect(
        (await folders.list()).firstWhere((grant) => grant.id == 'work').label,
        'Work Dropbox',
      );

      await folders.close();
      folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/stage',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider, folderProvider],
      );
      final reopened = (await folders.list()).firstWhere(
        (grant) => grant.id == 'work',
      );
      expect(reopened.label, 'Work Dropbox');
      expect(reopened.configuration['credential'], 'one');
      expect(
        (await folders.discover())
            .where((file) => file.locationId == 'work')
            .map((file) => file.source),
        allOf(isNotEmpty, everyElement('Work Dropbox')),
      );
    });

    test('retrying a sign-in cleanup waits while a new connection chooses '
        'its folder', () async {
      await addConnections([('drop', 'dropbox', 'old')]);
      provider.releaseFailures['drop'] = StateError('vault locked');
      final controller = controllerFor(
        'new-account',
        confirmRemoval: (_) async => true,
      );
      addTearDown(controller.dispose);
      controller.dispatch(const FoldersStarted());
      await controller.drain();
      controller.dispatch(const FoldersRemoveRequested('drop'));
      await controller.drain();
      expect(controller.cleanupPending, isNotEmpty);
      provider.releaseFailures.clear();

      controller.dispatch(const FoldersAddDropboxRequested());
      await controller.drain();
      final pending = controller.model.pending!;
      expect(controller.model.busy, isFalse, reason: 'its folders loaded');
      expect(controller.canRetryCleanup, isFalse);
      controller.dispatch(const FoldersCleanupRetried());
      await controller.drain();
      expect(controller.model.pending, same(pending));
      expect(controller.model.choosingDirectory, isTrue);
      expect(provider.releaseCalls['drop'], 1);

      controller.dispatch(const FoldersCancelRequested());
      await controller.drain();
      expect(controller.model.pending, isNull);
      expect(provider.releaseCalls[pending.id], 1);
      expect(controller.canRetryCleanup, isTrue);
      controller.dispatch(const FoldersCleanupRetried());
      await controller.drain();
      expect(controller.cleanupPending, isEmpty);
      expect(provider.releaseCalls[pending.id], 1);
      expect(provider.releasedCredentials, containsAll(['old', 'new-account']));
    });

    test('closing the details waits only for the disconnect being saved, '
        'through its refreshed list', () async {
      await addConnections([
        ('keep', 'dropbox', 'ok'),
        ('revoked', 'dropbox', 'gone'),
        ('drop', 'dropbox', 'old'),
      ]);
      final authorization = Completer<LibraryConnection?>();
      final controller = FoldersController(
        folders: folders,
        setup: (_) async => null,
        setupDropbox: (_, {appKey}) => authorization.future,
        confirmRemoval: (_) async => true,
      );
      addTearDown(() async {
        if (!authorization.isCompleted) authorization.complete(null);
        controller.dispose();
        await controller.drain();
      });
      // The abandoned sign-in never returns, so drain() cannot be awaited.
      // Wait for the model to leave busy instead: the store's writes run on
      // another isolate and take a varying number of event-loop turns.
      Future<void> settle() async {
        if (!controller.model.busy) return;
        final idle = Completer<void>();
        void check() {
          if (!controller.model.busy && !idle.isCompleted) idle.complete();
        }

        controller.addListener(check);
        try {
          await idle.future.timeout(const Duration(seconds: 10));
        } finally {
          controller.removeListener(check);
        }
      }

      controller.dispatch(const FoldersStarted());
      await controller.drain();
      // A sign-in that is abandoned and never returns.
      controller.dispatch(const FoldersSelected('revoked'));
      controller.dispatch(const FoldersReconnectRequested());
      controller.dispatch(const FoldersClosed());

      // Closed while deleting the sign-in.
      final release = Completer<void>();
      provider.releaseGate = release.future;
      controller.dispatch(const FoldersSelected('drop'));
      controller.dispatch(const FoldersRemoveRequested('drop'));
      while (provider.releaseCalls['drop'] == null) {
        await Future<void>.delayed(Duration.zero);
      }
      controller.dispatch(const FoldersClosed());
      release.complete();
      provider.releaseGate = null;
      await settle();
      expect(controller.model.busy, isFalse);
      expect(controller.model.grants.map((grant) => grant.id), [
        'keep',
        'revoked',
      ]);

      // Closed while the refreshed list waits behind other library work.
      await folders.add(
        LibraryConnection('again', 'again', 'dropbox', {
          'root': directory.path,
          'credential': 'again',
        }),
      );
      controller.dispatch(const FoldersStarted());
      await settle();
      final held = Completer<void>();
      final release2 = Completer<void>();
      provider.releaseGate = release2.future;
      controller.dispatch(const FoldersSelected('again'));
      controller.dispatch(const FoldersRemoveRequested('again'));
      while (provider.releaseCalls['again'] == null) {
        await Future<void>.delayed(Duration.zero);
      }
      final browseEntered = Completer<void>();
      provider.beforeOpen = () {
        if (!browseEntered.isCompleted) browseEntered.complete();
        return held.future;
      };
      final browse = folders.browse('keep');
      release2.complete();
      provider.releaseGate = null;
      // Close only once the other library work holds the refreshed list.
      await browseEntered.future.timeout(const Duration(seconds: 10));
      controller.dispatch(const FoldersClosed());
      provider.beforeOpen = null;
      held.complete();
      await browse;
      await settle();
      expect(controller.model.busy, isFalse);
      expect(controller.model.selected, isNull);
      expect(controller.model.grants.map((grant) => grant.id), [
        'keep',
        'revoked',
      ]);
      expect(authorization.isCompleted, isFalse);
    });
  });

  test(
    'pending cloud cancellation isolates saved roots and ignores late pages',
    () async {
      final directory = await Directory.systemTemp.createTemp('pending-cloud');
      final store = await Store.open('${directory.path}/library.sqlite3');
      final provider = _FixtureProvider(directory.path);
      final preferences = Preferences(store);
      final folders = LibraryFolders(
        preferences,
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/unused',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider],
      );
      addTearDown(() async {
        await folders.close();
        await store.close();
        await directory.delete(recursive: true);
      });
      const book = LocationEntry(
        key: 'book',
        name: 'Saved.pdf',
        isDirectory: false,
      );
      provider.locations['existing'] = _PagedLocation('existing')
        ..pages[null] = [
          LocationPage([book]),
        ];
      await folders.add(
        LibraryConnection('existing', 'Saved root', 'fixture', {
          'root': directory.path,
          'credential': 'existing',
        }),
      );
      expect((await folders.discover()).single.entry.key, 'book');
      final saved = await preferences.get('device.library.folders');
      for (final request in const [
        FoldersAddDropboxRequested(),
        FoldersAddGoogleDriveRequested(),
      ]) {
        for (final exit in [
          'cancel',
          'back',
          'dispose',
          'cancel-close',
          'back-close',
        ]) {
          final started = Completer<void>();
          final finish = Completer<void>();
          late LibraryConnection pending;
          Future<LibraryConnection?> authorize(String id) async {
            pending = LibraryConnection(id, 'Pending', 'fixture', {
              'root': directory.path,
              'credential': id,
            });
            provider.locations[id] = _PagedLocation(id)
              ..pages[null] = [
                LocationPage([book]),
              ]
              ..beforeList = (_) async {
                started.complete();
                await finish.future; // Deliberately ignores late cancellation.
              };
            return pending;
          }

          final controller = FoldersController(
            folders: folders,
            setup: (_) async => null,
            setupDropbox: (id, {appKey}) => authorize(id),
            setupGoogleDrive: authorize,
            confirmRemoval: (_) async => true,
          )..dispatch(const FoldersStarted());
          await controller.drain();
          controller.dispatch(request);
          await started.future;
          expect(controller.model.pending?.id, pending.id);
          switch (exit) {
            case 'cancel' || 'cancel-close':
              controller.dispatch(const FoldersCancelRequested());
            case 'back' || 'back-close':
              controller.dispatch(const FoldersBackRequested());
            case 'dispose':
              controller.dispose();
          }
          if (exit.endsWith('-close')) controller.dispose();
          final beforeCompletion = controller.model;
          finish.complete();
          await controller.drain();
          if (exit == 'dispose' || exit.endsWith('-close')) {
            expect(identical(controller.model, beforeCompletion), true);
          } else {
            expect(controller.model.pending, isNull);
            expect(controller.model.choosingDirectory, false);
            expect(controller.model.entries, isEmpty);
            controller.dispose();
            await controller.drain();
          }
          expect(provider.released, contains(pending.id));
          expect(provider.releaseCalls[pending.id], 1);
          expect(provider.released, isNot(contains('existing')));
          expect((await folders.list()).single.directory, isNull);
          expect(await preferences.get('device.library.folders'), saved);
          expect(
            (await folders.discover(refresh: true)).single.locationId,
            'existing',
          );
        }
      }
    },
  );

  test(
    'pending listing and cleanup retry; Back rejects a late child page',
    () async {
      final directory = await Directory.systemTemp.createTemp('pending-retry');
      final store = await Store.open('${directory.path}/library.sqlite3');
      final provider = _FixtureProvider(directory.path);
      final folders = LibraryFolders(
        Preferences(store),
        Library(store, managedDirectory: '${directory.path}/books'),
        LibraryLocations(store),
        () async => '${directory.path}/unused',
        BookFileCache(store, '${directory.path}/cache'),
        providers: [provider],
      );
      const sub = LocationEntry(key: 'sub', name: 'Books', isDirectory: true);
      final location = _PagedLocation('pending')
        ..pages[null] = [
          LocationPage([sub]),
        ]
        ..pages['sub'] = [LocationPage([])]
        ..beforeList = (_) async =>
            throw const LocationException(LocationFailure.offline);
      provider.locations['pending'] = location;
      final controller = FoldersController(
        folders: folders,
        setup: (_) async => null,
        setupGoogleDrive: (_) async => LibraryConnection(
          'pending',
          'Drive',
          'fixture',
          {'root': directory.path},
        ),
        confirmRemoval: (_) async => true,
      );
      addTearDown(() async {
        controller.dispose();
        await controller.drain();
        expect(provider.releaseCalls['pending'], 2);
        await folders.close();
        await store.close();
        await directory.delete(recursive: true);
      });
      controller.dispatch(const FoldersAddGoogleDriveRequested());
      await controller.drain();
      expect(controller.model.error, isA<LocationException>());
      controller.dispatch(const FoldersDirectorySaved());
      expect(await folders.list(), isEmpty);
      location.beforeList = null;
      controller.dispatch(const FoldersRetryRequested());
      await controller.drain();
      expect(controller.model.error, isNull);
      expect(controller.model.entries.single.key, 'sub');
      final started = Completer<void>();
      final finish = Completer<void>();
      location.beforeList = (directory) async {
        if (directory == 'sub') {
          started.complete();
          await finish.future;
        }
      };
      controller.dispatch(const FoldersEntryChosen(sub));
      await started.future;
      controller.dispatch(const FoldersBackRequested());
      finish.complete();
      await controller.drain();
      expect(controller.model.parents, isEmpty);
      expect(controller.model.entries.single.key, 'sub');
      expect(await folders.list(), isEmpty);
      provider.releaseFailures['pending'] = const LocationException(
        LocationFailure.offline,
      );
      controller.dispatch(const FoldersCancelRequested());
      await controller.drain();
      expect(controller.model.error, isA<LocationException>());
      expect(controller.model.pending?.id, 'pending');
      expect(provider.releaseCalls['pending'], 1);
      expect(await folders.list(), isEmpty);
      provider.releaseFailures.clear();
      controller.dispatch(const FoldersCancelRequested());
      await controller.drain();
      expect(controller.model.pending, isNull);
      expect(provider.releaseCalls['pending'], 2);
      expect(provider.released, contains('pending'));
      expect(await folders.list(), isEmpty);
    },
  );

  test('confirmed adoption survives disposal; rejected adoption releases pending access', () async {
    final directory = await Directory.systemTemp.createTemp('cloud-adoption');
    final store = await Store.open('${directory.path}/library.sqlite3');
    final provider = _FixtureProvider(directory.path);
    final folders = LibraryFolders(
      Preferences(store),
      Library(store, managedDirectory: '${directory.path}/books'),
      LibraryLocations(store),
      () async => '${directory.path}/unused',
      BookFileCache(store, '${directory.path}/cache'),
      providers: [provider],
    );
    addTearDown(() async {
      await folders.close();
      await store.close();
      await directory.delete(recursive: true);
    });
    LibraryConnection grant(String id) => LibraryConnection(id, id, 'fixture', {
      'root': directory.path,
      'credential': id,
    });
    final existing = _PagedLocation('existing')
      ..pages[null] = [LocationPage([])];
    provider.locations['existing'] = existing;
    await folders.add(grant('existing'));
    FoldersController controller(String id) {
      provider.locations[id] = _PagedLocation(id)
        ..pages[null] = [LocationPage([])];
      return FoldersController(
        folders: folders,
        setup: (_) async => null,
        setupGoogleDrive: (_) async => grant(id),
        confirmRemoval: (_) async => true,
      )..dispatch(const FoldersAddGoogleDriveRequested());
    }

    final confirmed = controller('confirmed');
    await confirmed.drain();
    final started = Completer<void>();
    final finish = Completer<void>();
    existing.beforeList = (_) async {
      started.complete();
      await finish.future;
    };
    final blocked = folders.browse('existing');
    await started.future;
    confirmed.dispatch(const FoldersDirectorySaved());
    confirmed.dispose();
    finish.complete();
    await blocked;
    await confirmed.drain();
    expect((await folders.list()).map((g) => g.id), ['existing', 'confirmed']);
    expect(provider.releaseCalls['confirmed'], isNull);
    // Rejection before the adoption boundary must retain pending ownership.
    for (var i = 2; i < 32; i++) {
      await folders.add(grant('saved-$i'));
    }
    final rejected = controller('rejected');
    await rejected.drain();
    rejected.dispatch(const FoldersDirectorySaved());
    await rejected.drain();
    expect(rejected.model.error, isA<CoreException>());
    expect(rejected.model.pending?.id, 'rejected');
    rejected.dispose();
    await rejected.drain();
    expect(await folders.list(), hasLength(32));
    expect(provider.releaseCalls['rejected'], 1);
    expect(provider.released, isNot(contains('confirmed')));
  });

  for (final request in const <FoldersMessage>[
    FoldersAddRequested(),
    FoldersAddDropboxRequested(),
    FoldersAddGoogleDriveRequested(),
  ]) {
    test(
      'closing during ${request.runtimeType} setup releases an unadopted connection',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'shosai-folder-dispose',
        );
        final store = await Store.open('${directory.path}/library.sqlite3');
        final library = Library(
          store,
          managedDirectory: '${directory.path}/books',
        );
        final provider = _FixtureProvider(directory.path);
        final folders = LibraryFolders(
          Preferences(store),
          library,
          LibraryLocations(store),
          () async => '${directory.path}/unused',
          BookFileCache(store, '${directory.path}/cache'),
          providers: [provider],
        );
        addTearDown(() async {
          await folders.drain();
          await store.close();
          await directory.delete(recursive: true);
        });
        final picker = Completer<LibraryConnection?>();
        final controller = FoldersController(
          folders: folders,
          setup: (_) => picker.future,
          setupDropbox: (_, {appKey}) => picker.future,
          setupGoogleDrive: (_) => picker.future,
          confirmRemoval: (_) async => true,
        );
        controller.dispatch(request);
        controller.dispose();
        final connection = (await provider.setup('late'))!;
        picker.complete(connection);
        await controller.drain();
        expect(await folders.list(), isEmpty);
        expect((await library.page()).bookCount, 0);
        await expectLater(
          provider.open(connection),
          throwsA(isA<LocationException>()),
        );
      },
    );
  }
}
