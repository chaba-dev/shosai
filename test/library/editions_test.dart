import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shosai_core/shosai_core.dart' as core;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/core_records.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_editions.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:shosai_flutter/core/records.dart';
import 'package:shosai_flutter/l10n/app_localizations_en.dart';
import 'package:shosai_flutter/l10n/error_text.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';
import 'package:shosai_flutter/shell/view.dart' show ShellNewBadge;

import '../support/production_shell_harness.dart';

final class _UnusedPdf implements PdfEngine {
  @override
  Future<PdfEngineDocument> open(String path) => throw UnimplementedError();
}

Future<void> _recordOfflineLocator(core.Store store, String hash, String key) =>
    store.transaction(
      (db) => db.execute(
        "INSERT INTO book_locators (content_hash, location_id, locator_key) VALUES (?, 'offline', ?)",
        [hash, key],
      ),
    );

Future<void> _removeComicManga(core.Store store, int id) => store.transaction(
  (db) => db.execute(
    '''UPDATE books SET publication_metadata =
       json_remove(publication_metadata, '\$.comic_manga') WHERE id = ?''',
    [id],
  ),
);

Future<Object?> _comicManga(core.Store store, int id) async =>
    (await store.read(
      (db) => db.select(
        "SELECT publication_metadata ->> '\$.comic_manga' AS m FROM books "
        'WHERE id = ?',
        [id],
      ),
    )).single['m'];

Future<int> _seriesWithMembers(core.Store store) async => (await store.read(
  (db) => db.select('SELECT DISTINCT series_id FROM series_file_members'),
)).length;

Future<void> _removeEpubSeries(core.Store store, int id) => store.transaction(
  (db) => db.execute(
    '''UPDATE books SET publication_metadata = json_remove(publication_metadata, '\$.epub_series')
       WHERE id = ?''',
    [id],
  ),
);

Future<Map<String, dynamic>> _storedPublication(
  core.Store store,
  int id,
) async => jsonDecode(
  await store.read(
    (db) =>
        db
                .select('SELECT publication_metadata FROM books WHERE id = ?', [
                  id,
                ])
                .single
                .columnAt(0)
            as String,
  ),
) as Map<String, dynamic>;

Future<void> _importSeriesEpub(
  ShosaiCore data,
  Directory directory,
  String title,
  String series,
  String position, {
  bool components = false,
  String? calibrePosition,
  (String, String)? alsoIn,
}) async {
  var assertion = components
      ? '<meta property="belongs-to-collection" id="s">$series</meta>'
            '<meta refines="#s" property="collection-type">series</meta>'
            '<meta refines="#s" property="group-position">$position</meta>'
      : '<meta name="calibre:series" content="$series"/>'
            '<meta name="calibre:series_index" content="$position"/>';
  if (calibrePosition != null) {
    assertion +=
        '<meta name="calibre:series" content="$series"/>'
        '<meta name="calibre:series_index" content="$calibrePosition"/>';
  }
  if (alsoIn case (final name, final position)) {
    assertion +=
        '<meta property="belongs-to-collection" id="s2">$name</meta>'
        '<meta refines="#s2" property="collection-type">series</meta>'
        '<meta refines="#s2" property="group-position">$position</meta>';
  }
  final archive = Archive();
  for (final file
      in ZipDecoder()
          .decodeBytes(File('fixtures/sample.epub').readAsBytesSync())
          .files) {
    archive.addFile(
      file.name == 'OEBPS/content.opf'
          ? ArchiveFile.string(
              file.name,
              utf8
                  .decode(file.content)
                  .replaceFirst('Sample Book', title)
                  .replaceFirst('Test Author', 'Ada Lee')
                  .replaceFirst(
                    '<meta name="cover"',
                    '$assertion<meta name="cover"',
                  ),
            )
          : file,
    );
  }
  final epub = File('${directory.path}/$title.epub')
    ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
  expect(
    (await data.library.importFile(epub.path, managed: false)).error,
    isNull,
  );
}

/// Imports creator-less ComicInfo chapters of [series], one CBZ per number.
Future<void> _importChapters(
  ShosaiCore data,
  Directory directory,
  String series,
  List<String> numbers,
) async {
  final sample = ZipDecoder().decodeBytes(
    File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
  );
  final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
  for (final number in numbers) {
    final archive = Archive()
      ..addFile(ArchiveFile('01.png', image.size, image.content))
      ..addFile(
        ArchiveFile.string(
          'ComicInfo.xml',
          '<ComicInfo><Series>$series</Series>'
              '<Number>$number</Number></ComicInfo>',
        ),
      );
    final file = File('${directory.path}/$series-$number.cbz')
      ..writeAsBytesSync(ZipEncoder().encode(archive));
    expect(
      (await data.library.importFile(file.path, managed: false)).error,
      isNull,
    );
  }
}

/// Alpha 1 and an 18+ Alpha 2, grouped as one series, with Hide 18+ on:
/// All books holds one book and shows no card.
Future<void> _hiddenSeries(ShosaiCore data, core.LibraryEditions shelf) async {
  await data.store.transaction((db) {
    db.execute('DELETE FROM books');
    for (final (number, genres) in [
      ('1', <String>[]),
      ('2', ['adult']),
    ]) {
      db.execute(
        '''INSERT INTO books(title, format, file_path, storage_kind,
        original_path, content_hash, file_size, publication_metadata)
        VALUES (?, 'cbz', ?, 'referenced', ?, ?, 20, ?)''',
        [
          'Alpha $number',
          '/books/alpha-$number.cbz',
          '/books/alpha-$number.cbz',
          (300 + int.parse(number)).toRadixString(16).padLeft(64, '0'),
          core.PublicationMetadata(
            comicSeries: 'Alpha',
            comicNumber: number,
            genres: (taxonomyVersion: 1, aliases: 'h', ids: genres),
          ).encode(),
        ],
      );
    }
  });
  final page = await shelf.page(sources: [], groupSeries: true);
  await shelf.acceptSeries(page.seriesCandidates.single.id);
  await data.librarySettings.saveHideAdult(true);
}

/// Chapters 1 and 2 of [name], which name no creator, grouped by the reader
/// with _Group as series_.
Future<void> _namedSeries(
  ShosaiCore data,
  Directory directory,
  String name,
) async {
  await _importChapters(data, directory, name, ['1', '2']);
  final editions = core.LibraryEditions(data.store);
  await editions.acceptSeries(
    (await editions.page(
      sources: [],
      groupSeries: true,
    )).seriesCandidates.singleWhere((c) => c.name == name).id,
  );
}

/// Removes one imported chapter behind the controller, as a rescan would.
Future<void> _removeChapter(core.Store store, String name) => store.transaction(
  (db) => db.execute('DELETE FROM books WHERE file_path LIKE ?', ['%/$name']),
);

/// Writes a series acceptance behind the controller, as another device would.
Future<void> _setAccepted(core.Store store, String identity, bool present) =>
    store.transaction(
      (db) => db.execute(
        present
            ? "INSERT INTO series_accepted VALUES (?, 'then')"
            : 'DELETE FROM series_accepted WHERE identity = ?',
        [identity],
      ),
    );

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

Future<void> _waitForPicker(WidgetTester tester) async {
  // The selected edition's matches now arrive from the SQLite worker; pumping
  // fake frames alone cannot complete that real isolate request.
  for (
    var i = 0;
    i < 40 && find.byType(LibraryQuickPicker).evaluate().isEmpty;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await pumpHarnessFrames(tester, frames: 4);
  }
  expect(find.byType(LibraryQuickPicker), findsOneWidget);
}

/// A real controller bridge with a writer interposed after one page read.
/// A connection whose one file has neither a digest nor a revision.
final class _BareProvider implements ConnectionProvider {
  final location = _BareLocation();
  @override
  String get id => 'bare';
  @override
  Future<core.LibraryLocation> open(LibraryConnection connection) async =>
      location;
  @override
  Future<LibraryConnection?> setup(String connectionId) async => null;
  @override
  Future<LibraryConnection> refresh(LibraryConnection connection) async =>
      connection;
  @override
  bool sameAccess(LibraryConnection first, LibraryConnection second) =>
      first.id == second.id;
  @override
  Future<void> release(LibraryConnection connection) async {}
}

final class _BareLocation extends Fake implements core.LibraryLocation {
  String name = 'Selected.cbz';
  List<int> bytes = [1, 2];
  @override
  String get id => 'bare';
  core.LocationEntry get _entry => core.LocationEntry(
    key: 'id:Chosen',
    name: name,
    isDirectory: false,
    size: bytes.length,
  );
  @override
  Future<core.LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    core.CancellationToken? cancellation,
  }) async => core.LocationPage([_entry]);
  @override
  Future<core.LocationEntry> stat(
    String key, {
    core.CancellationToken? cancellation,
  }) async => _entry;
  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    core.CancellationToken? cancellation,
  }) => Stream.value(bytes.sublist(start, end));
}

final class _InterleavingBridge extends Fake
    implements
        FlutterBridge,
        RecordsHost,
        LibraryEditionsHost,
        LibraryFoldersHost {
  _InterleavingBridge(this.bridge, this.between, {this.folderOverride});
  final ApplicationBridge bridge;
  final Future<void> Function() between;
  final LibraryFolders? folderOverride;
  bool armed = true;
  bool disposed = false;

  @override
  LibraryFolders get folders => folderOverride ?? bridge.folders;
  @override
  ShosaiRecords get records => bridge.records;
  @override
  core.LibraryEditions get editions => bridge.editions;
  @override
  Future<bool> hideAdultBooks() => bridge.hideAdultBooks();
  @override
  FlutterLibraryBook editionBook(core.Book book) => bridge.editionBook(book);
  @override
  Future<FlutterLibraryBook> admitSourceFile(
    LibrarySourceFile file, {
    core.CancellationToken? cancellation,
  }) => bridge.admitSourceFile(file, cancellation: cancellation);
  @override
  BigInt createCancellation() => bridge.createCancellation();
  @override
  bool releaseCancellation({required BigInt id}) =>
      bridge.releaseCancellation(id: id);
  @override
  bool cancel({required BigInt id}) => bridge.cancel(id: id);
  @override
  void dispose() {
    disposed = true;
    bridge.dispose();
  }

  @override
  Future<core.EditionPage> editionPage({
    List<core.BookLocator>? sources,
    List<String>? sourceLocations,
    required String query,
    required core.BookFormat? format,
    required core.LibrarySort sort,
    bool groupSeries = false,
    bool? offerSeries,
    String? seriesId,
    List<String> offeredSeries = const [],
    bool newOnly = false,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) async {
    final page = await bridge.editionPage(
      sources: sources,
      sourceLocations: sourceLocations,
      query: query,
      format: format,
      sort: sort,
      groupSeries: groupSeries,
      offerSeries: offerSeries,
      seriesId: seriesId,
      offeredSeries: offeredSeries,
      newOnly: newOnly,
      limit: limit,
      offset: offset,
      cancellationId: cancellationId,
    );
    if (armed) {
      armed = false;
      await between();
    }
    return page;
  }
}

/// Runs [onFolders] once, when [armed], as the controller next reaches for
/// the folders, such as to read the shelf's sources.
final class _FoldersTripBridge extends _InterleavingBridge {
  _FoldersTripBridge(ApplicationBridge bridge) : super(bridge, () async {}) {
    armed = false;
  }
  bool tripped = false;
  void Function()? onFolders;

  @override
  LibraryFolders get folders {
    if (onFolders case final trip? when !tripped) {
      tripped = true;
      trip();
    }
    return super.folders;
  }
}

/// Fails its first _Mark all as seen_ and holds the next until [gate].
final class _HeldSeenBridge extends _InterleavingBridge {
  _HeldSeenBridge(ApplicationBridge bridge) : super(bridge, () async {}) {
    armed = false;
  }
  final gate = Completer<void>();
  int calls = 0;

  @override
  Future<void> markAllSeen() async {
    if (++calls == 1) throw const core.CoreException.cancelled();
    await gate.future;
    await bridge.markAllSeen();
  }
}

final class _GatedPreviewer implements core.BookPreviewer {
  final gate = Completer<void>();
  final calls = <String, int>{};
  bool offline = false;

  @override
  Future<core.BookMetadata> preview(
    core.LibraryLocation location,
    core.LocationEntry entry, {
    core.CancellationToken? cancellation,
  }) async {
    calls.update(entry.name, (n) => n + 1, ifAbsent: () => 1);
    await gate.future;
    cancellation.throwIfCancelled();
    if (offline && entry.name == 'Item 000.epub') {
      throw const core.LocationException(core.LocationFailure.offline);
    }
    return const core.BookMetadata();
  }
}

// Keep the worker callback separate from the controller test's async context.
Future<void> _addPrecedingEditions(core.Store store, int count) =>
    store.transaction((db) {
      for (var i = 0; i < count; i++) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind,
          original_path, content_hash, file_size, protection_checked)
          VALUES (?, 'pdf', ?, 'referenced', ?, ?, 20, 1)''',
          [
            'A $i',
            '/books/preceding-$i.pdf',
            '/books/preceding-$i.pdf',
            (100 + i).toRadixString(16).padLeft(64, '0'),
          ],
        );
      }
    });

void main() {
  late Directory directory;
  late ShosaiCore data;
  late core.LibraryEditions shelf;
  var dataClosed = false;
  setUpAll(loadHarnessFonts);
  setUp(() async {
    dataClosed = false;
    directory = Directory.systemTemp.createTempSync('edition_picker_');
    data = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
    shelf = core.LibraryEditions(data.store);
    await data.store.transaction((db) {
      for (var i = 1; i <= 4; i++) {
        final format = i == 1 || i == 4 ? 'epub' : 'pdf';
        final name =
            'AI_Agents_and_Applications${i == 3 ? '_print' : ''}.$format';
        db.execute(
          '''INSERT INTO books(title, author, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata, display_name,
          protection_checked)
          VALUES (?, 'Ada Lee', ?, ?, 'referenced', ?, ?, ?, ?, ?, 1)''',
          [
            i == 4
                ? 'AI Agents and Applications — Second Edition'
                : 'AI Agents and Applications',
            format,
            '/books/$i.$format',
            '/books/$name',
            '$i'.padLeft(64, '0'),
            i * 1024 * 1024,
            core.PublicationMetadata(
              title: 'AI Agents and Applications',
              contributors: ['Ada Lee'],
              language: 'en',
              edition: i == 4 ? '2' : '1',
            ).encode(),
            name,
          ],
        );
      }
    });
  });
  tearDown(() async {
    if (!dataClosed) await data.close();
    directory.deleteSync(recursive: true);
  });

  test('startup backfills admitted and kept offline comics with pre-series or pre-Manga metadata', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    final sample = ZipDecoder().decodeBytes(
      File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
    );
    final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
    await data.locations.connect('offline', 'Offline');
    for (final issue in [1, 2, 3, 4]) {
      final archive = Archive()
        ..addFile(ArchiveFile('01.png', image.size, image.content))
        ..addFile(
          ArchiveFile.string(
            'ComicInfo.xml',
            '<ComicInfo><Series>${issue <= 2 ? 'Legacy Trails' : 'Offline Trails'}</Series>'
                '<Number>$issue</Number><Writer>Ada Lee</Writer>'
                '<Manga>${issue.isOdd ? 'YesAndRightToLeft' : 'No'}</Manga></ComicInfo>',
          ),
        );
      final file = File('${directory.path}/$issue.cbz')
        ..writeAsBytesSync(ZipEncoder().encode(archive));
      final book = (await data.library.importFile(
        file.path,
        managed: false,
      )).book!;
      if (issue > 2) {
        await _recordOfflineLocator(data.store, book.contentHash, '$issue.cbz');
        await data.fileCache.withFile(
          book,
          file.openRead,
          (_) async {},
          keep: true,
        );
        await file.delete();
      }
    }
    await data.store.transaction(
      (db) => db.execute(
        // Legacy Trails was read before series were kept, Offline Trails
        // before Manga was.
        '''UPDATE books SET publication_metadata = CASE
          WHEN publication_metadata ->> '\$.comic_series' = 'Legacy Trails'
          THEN json_remove(publication_metadata, '\$.comic_series',
            '\$.comic_number', '\$.comic_inspected', '\$.comic_manga')
          ELSE json_remove(publication_metadata, '\$.comic_manga') END''',
      ),
    );
    Future<Map<String, Object?>> manga() async => {
      for (final row in await data.store.read(
        (db) => db.select('''SELECT file_path, publication_metadata ->> '\$.comic_manga' AS manga
          FROM books'''),
      ))
        (row['file_path'] as String).split('/').last: row['manga'],
    };
    expect((await manga()).values.toSet(), {null});
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.map((s) => s.name),
      ['Offline Trails'],
    );
    await data.close();
    dataClosed = true;
    data = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
    dataClosed = false;
    final bridge = ApplicationBridge(data);
    await bridge.seriesBackfill;
    final page = await bridge.editions.page(sources: [], groupSeries: true);
    expect(
      {
        for (final series in page.series.values)
          series.name: series.memberCount,
      },
      {'Legacy Trails': 2, 'Offline Trails': 2},
    );
    expect(await manga(), {'1.cbz': 1, '2.cbz': 0, '3.cbz': 1, '4.cbz': 0});
    bridge.dispose();
    await bridge.drain();
  });

  for (final interrupt in [null, 'cancelled', 'disposed']) {
    test(
      interrupt == null
          ? 'a connected comic with no copy kept learns its Manga field when '
                'it is opened, and goes where its assertions name'
          : 'an open $interrupt while it learns a comic\'s Manga field admits '
                'no document and leaves the comic where it was',
      () async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        await data.locations.connect('offline', 'Offline');
        final books = <String, core.Book>{};
        for (final (name, info) in [
          ('chapter', '<Number>1</Number>'),
          ('volume', '<Volume>3</Volume>'),
        ]) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string(
                'ComicInfo.xml',
                '<ComicInfo><Series>Star</Series>$info<Writer>Ada Lee</Writer>'
                    '<Manga>Yes</Manga></ComicInfo>',
              ),
            );
          final file = File('${directory.path}/$name.cbz')
            ..writeAsBytesSync(ZipEncoder().encode(archive));
          books[name] = (await data.library.importFile(
            file.path,
            managed: false,
          )).book!;
        }
        // The volume is in connected storage with no copy on the device, saved
        // before its Manga field was, so its Volume is still a run.
        final volume = books['volume']!;
        await _recordOfflineLocator(
          data.store,
          volume.contentHash,
          'volume.cbz',
        );
        final volumeFile = File(volume.path);
        final bytes = volumeFile.readAsBytesSync();
        volumeFile.deleteSync();
        await _removeComicManga(data.store, volume.id);
        await data.close();
        dataClosed = true;
        data = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
        dataClosed = false;
        final bridge = ApplicationBridge(data);
        Future<Object?> manga() => _comicManga(data.store, volume.id);
        Future<int> seriesCount() async {
          await bridge.editions.page(sources: [], groupSeries: true);
          return _seriesWithMembers(data.store);
        }

        try {
          // Nothing on the device to read at start: the volume stays a run.
          expect(await bridge.seriesBackfill, isFalse);
          expect(await manga(), isNull);
          expect(await seriesCount(), 2);
          // Opening fetches the bytes; the cache stands in for the provider.
          await data.fileCache.withFile(
            volume,
            () => Stream.value(bytes),
            (_) async {},
          );
          final cancellation = bridge.createCancellation();
          // The learn's metadata read starts by asking for a temporary folder.
          var interrupted = false;
          final temporary = Directory.systemTemp;
          Future<FlutterDocumentSummary> open() => IOOverrides.runZoned(
            () => bridge.openLibraryBook(
              bookId: volume.id,
              cancellationId: cancellation,
            ),
            getSystemTempDirectory: () {
              if (!interrupted && interrupt != null) {
                interrupted = true;
                if (interrupt == 'cancelled') {
                  bridge.cancel(id: cancellation);
                } else {
                  bridge.dispose();
                }
              }
              return temporary;
            },
          );
          if (interrupt == null) {
            final opened = await open();
            // The reader may release the document at once: what the open
            // learned is already kept.
            bridge.releaseDocument(handle: opened.handle);
            expect(await manga(), 1);
            expect(await seriesCount(), 1);
          } else {
            await expectLater(open(), throwsA(anything));
            expect(interrupted, isTrue);
            expect(bridge.openDocumentCount, 0);
            expect(await manga(), isNull);
            expect(await seriesCount(), 2);
          }
        } finally {
          bridge.dispose();
          await bridge.drain();
        }
      },
    );
  }

  test(
    'startup fills only missing EPUB series from verified offline bytes',
    () async {
      final source = File('fixtures/sample.epub').readAsBytesSync();
      await data.locations.connect('offline', 'Offline');
      final books = <String, core.Book>{};
      for (final name in [
        'local',
        'cached',
        'remote',
        'changed',
        'plain',
        'already-read',
      ]) {
        final series = name == 'plain'
            ? ''
            : '<meta name="calibre:series" content="Trail"/>'
                  '<meta name="calibre:series_index" content="1.10"/>';
        final archive = Archive();
        for (final file in ZipDecoder().decodeBytes(source).files) {
          archive.addFile(
            file.name == 'OEBPS/content.opf'
                ? ArchiveFile.string(
                    file.name,
                    utf8
                        .decode(file.content)
                        .replaceFirst(
                          '<meta name="cover"',
                          '<!-- $name -->$series<meta name="cover"',
                        ),
                  )
                : file,
          );
        }
        final file = File('${directory.path}/$name.epub')
          ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
        final book = (await data.library.importFile(
          file.path,
          managed: false,
        )).book!;
        books[name] = book;
        if (name != 'already-read') {
          await _removeEpubSeries(data.store, book.id);
        }
        if (name == 'cached' || name == 'remote') {
          await _recordOfflineLocator(
            data.store,
            book.contentHash,
            '$name.epub',
          );
        }
        if (name == 'cached') {
          await data.fileCache.withFile(
            book,
            file.openRead,
            (_) async {},
            keep: true,
          );
          await file.delete();
        }
        if (name == 'changed') await file.writeAsBytes(source);
      }

      final before = {
        for (final entry in books.entries)
          entry.key: await _storedPublication(data.store, entry.value.id),
      };
      final local = books['local']!;
      final cover = await data.library.cover(local.id);
      expect(cover, isNotNull);
      await data.close();
      dataClosed = true;
      data = await ShosaiCore.open(directory.path, pdfEngine: _UnusedPdf());
      dataClosed = false;
      final bridge = ApplicationBridge(data);
      try {
        expect(await bridge.seriesBackfill, isTrue);
        const evidence = [
          {'source': 'calibre', 'name': 'Trail', 'position': '1.10'},
        ];
        for (final entry in books.entries) {
          final expected = {...before[entry.key]!};
          switch (entry.key) {
            case 'local' || 'cached':
              expected['epub_series'] = evidence;
            case 'plain':
              expected['epub_series'] = [];
          }
          expect(
            await _storedPublication(data.store, entry.value.id),
            expected,
            reason: entry.key,
          );
        }
        expect(await data.library.get(local.id), local);
        expect(await data.library.cover(local.id), cover);
        expect(
          await data.library.backfillSeries(
            core.CancellationToken(),
            fileCache: data.fileCache,
          ),
          isFalse,
        );
      } finally {
        bridge.dispose();
        await bridge.drain();
      }
    },
  );

  test('oversized series evidence does not make a comic unreadable', () async {
    final sample = ZipDecoder().decodeBytes(
      File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
    );
    final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
    for (final title in ['', '<Title>Short title</Title>']) {
      final archive = Archive()
        ..addFile(ArchiveFile('01.png', image.size, image.content))
        ..addFile(
          ArchiveFile.string(
            'ComicInfo.xml',
            '<ComicInfo>$title<Series>${'A' * 16400}</Series>'
                '<Number>1.02</Number><Writer>Ada Lee</Writer></ComicInfo>',
          ),
        );
      final file = File(
        '${directory.path}/${title.isEmpty ? 'fallback' : 'titled'}.cbz',
      )..writeAsBytesSync(ZipEncoder().encode(archive));
      final result = await data.library.importFile(file.path, managed: false);
      expect(result.error, isNull);
      final book = result.book!;
      expect(book.title, title.isEmpty ? 'fallback' : 'Short title');
      expect(book.author, 'Ada Lee');
      final page = await shelf.page(sources: [], query: book.title);
      final facts = page.editions.single.files.single.publication;
      expect(facts.comicSeries, isNull);
      expect(facts.comicNumber, '1.02');
    }
  });

  for (final dark in [false, true]) {
    testWidgets('one tap groups a creator-less series (dark=$dark)', (
      tester,
    ) async {
      HarnessView(size: Size(dark ? 390 : 1024, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/creatorless')..createSync();
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        // As in the Dev Dropbox: Series and Number, Writer present but empty.
        // Two books of the name are another run, told apart by Volume.
        for (final (number, run) in [
          ('34.5', ''),
          ('2', ''),
          ('10', ''),
          ('1', ''),
          ('1', '2'),
          ('2', '2'),
        ]) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Title>第$number話</Title><Series>終末のハーレム</Series>
              <Number>$number</Number><Volume>$run</Volume><Writer></Writer>
              </ComicInfo>'''),
            );
          File('${source.path}/$run-$number.cbz')
              .writeAsBytesSync(ZipEncoder().encode(archive));
        }
        await data.folders.add(
          LibraryConnection('test', 'Test', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
      });
      final bridge = ApplicationBridge(data);
      final group = find.text('Group as series');
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => group.evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitForModel(bool Function() ready) async {
        for (var i = 0; i < 30 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      // Before the tap the chapters are separate books.
      expect(model().series, isEmpty);
      // The name is asserted under two runs, so Treat as one series is
      // offered above the grouping rows (RFD 24).
      expect(
        model().seriesCandidates.map((c) => (c.run, c.runCount, c.bookCount)),
        [(null, 2, 6), (null, 0, 4), ('2', 0, 2)],
      );
      expect(find.text('Volume 2 · 2 books'), findsOneWidget);
      expect(find.text('2 volumes · 6 books'), findsOneWidget);
      expect(find.text('Treat as one series'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(Row), matching: find.text('終末のハーレム')),
        findsWidgets,
      );
      expect(model().editions, hasLength(6));
      await captureHarnessArtifact(
        tester,
        'series-candidate-${dark ? 'dark' : 'light'}',
      );
      await tester.runAsync(() async {
        await tester.tap(group.first);
        await tester.pump();
      });
      await waitForModel(() => model().series.isNotEmpty && !model().busy);
      expect(model().seriesCandidates.map((c) => (c.run, c.runCount)), [
        (null, 2),
        ('2', 0),
      ]);
      expect(model().series.values.single.memberCount, 4);
      expect(group, findsOneWidget);
      expect(find.text('0 of 4 read'), findsOneWidget);
      expect(model().error, isNull);
      await captureHarnessArtifact(
        tester,
        'series-accepted-${dark ? 'dark' : 'light'}',
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('0 of 4 read'));
        await tester.pump();
      });
      await waitForModel(() => model().chapterPositions.length == 4);
      expect(model().chapterPositions.values, [
        ['1'],
        ['2'],
        ['10'],
        ['34.5'],
      ]);
      final ungroup = find.text('Ungroup');
      expect(ungroup, findsOneWidget);
      await captureHarnessArtifact(
        tester,
        'series-ungroup-${dark ? 'dark' : 'light'}',
      );

      // A failed Ungroup stays in the series with an alert whose Retry
      // repeats the Ungroup, not a shelf reload.
      final accepted = model().activeSeries!.id;
      Future<void> acceptance(bool present) =>
          tester.runAsync(() => _setAccepted(data.store, accepted, present));
      await acceptance(false);
      await tester.runAsync(() async {
        await tester.tap(ungroup);
        await tester.pump();
      });
      await waitForModel(() => model().error != null && !model().busy);
      expect(model().failure, LibraryFailure.series);
      expect(model().activeSeries?.id, accepted);
      final retry = find.text('Retry');
      expect(retry, findsOneWidget);
      await captureHarnessArtifact(
        tester,
        'series-ungroup-failed-${dark ? 'dark' : 'light'}',
      );

      // Once Ungroup can succeed, Retry returns to All books with the
      // chapters as separate books and the series offered again.
      await acceptance(true);
      await tester.runAsync(() async {
        await tester.tap(retry);
        await tester.pump();
      });
      await waitForModel(
        () =>
            model().activeSeries == null &&
            model().editions?.length == 6 &&
            !model().busy,
      );
      expect(model().series, isEmpty);
      // The name is asserted under two runs, so Treat as one series is
      // offered above the grouping rows (RFD 24).
      expect(
        model().seriesCandidates.map((c) => (c.run, c.runCount, c.bookCount)),
        [(null, 2, 6), (null, 0, 4), ('2', 0, 2)],
      );
      expect(ungroup, findsNothing);
      expect(retry, findsNothing);
      expect(model().error, isNull);
      expect(model().failure, LibraryFailure.none);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  for (final (width, list) in [
    (1024.0, false),
    (390.0, false),
    (1024.0, true),
  ]) {
    testWidgets('a book alone in its series names it and opens it '
        '(width=$width, list=$list)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/line')..createSync();
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        for (final (title, series) in [
          ('Trail 2', '<Series>Mountain Trails</Series><Number>2</Number>'),
          ('Harbour', ''),
        ]) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Title>$title</Title>$series<Writer>Ada Lee</Writer>
              </ComicInfo>'''),
            );
          File('${source.path}/$title.cbz')
              .writeAsBytesSync(ZipEncoder().encode(archive));
        }
        await data.folders.add(
          LibraryConnection('test', 'Test', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        if (list) {
          await core.LibrarySettingsStore(data.store)
              .saveLayout(core.LibraryLayout.list);
        }
      });
      final line = find.text('Mountain Trails · Book\u00a02');
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => line.evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      // One book in the series: no series card, so the line is the way in.
      expect(model().series, isEmpty);
      expect(find.text('Trail 2'), findsWidgets);
      expect(find.text('Harbour'), findsWidgets);
      expect(model().seriesLines.values.map((l) => l.series.name), [
        'Mountain Trails',
      ]);
      // A Link, as the design system's Link is announced.
      expect(
        tester.getSemantics(line),
        isSemantics(label: 'Mountain Trails · Book\u00a02', isLink: true),
      );
      expect(
        tester
            .getSize(
              find.byKey(
                ValueKey(
                  'series-line-${model().seriesLines.values.single.series.id}',
                ),
              ),
            )
            .height,
        greaterThanOrEqualTo(44),
      );
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'series-line-${list ? 'list' : 'grid'}-${width.round()}',
      );
      await tester.runAsync(() async {
        await tester.tap(line);
        await tester.pump();
      });
      for (var i = 0; i < 30 && model().chapterPositions.isEmpty; i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
      }
      expect(model().activeSeries?.name, 'Mountain Trails');
      expect(model().chapterPositions.values, [
        ['2'],
      ]);
      // On its series page the book names no series.
      expect(line, findsNothing);
      expect(model().seriesLines, isEmpty);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
      });
    });
  }

  for (final (width, list, dark) in [
    (1024.0, false, false),
    (390.0, false, true),
    (1024.0, true, false),
  ]) {
    testWidgets('New cards carry the New badge, and a series counts its New '
        'books (RFD 29; width=$width, list=$list, dark=$dark)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/new')..createSync();
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        void write(String title, String series) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Title>$title</Title>$series<Writer>Ada Lee</Writer>
              </ComicInfo>'''),
            );
          File('${source.path}/$title.cbz')
              .writeAsBytesSync(ZipEncoder().encode(archive));
        }

        String issue(int n) => '<Series>Night Run</Series><Number>$n</Number>';
        // Known at the connection's first scan: not New.
        write('Harbour', '');
        write('Night Run 1', issue(1));
        await data.folders.add(
          LibraryConnection('test', 'Test', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        await data.folders.discover();
        write('Night Run 2', issue(2));
        write('Night Run 3', issue(3));
        write('Arrived', '');
        await data.folders.discover(refresh: true);
        if (list) {
          await core.LibrarySettingsStore(data.store)
              .saveLayout(core.LibraryLayout.list);
        }
      });
      final count = find.text('2 new');
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => count.evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      expect(model().series.values.map((s) => s.name), ['Night Run']);
      expect(count, findsOneWidget);
      // The one New book outside the series; Harbour was there before.
      expect(
        find.descendant(
          of: find.byType(ShellNewBadge),
          matching: find.text('New'),
        ),
        findsOneWidget,
      );
      expect(model().newCards.values.toList()..sort(), [1, 2]);
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'new-badge-${list ? 'list' : 'grid'}-${width.round()}'
        '${dark ? '-dark' : ''}',
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
      });
    });
  }

  for (final (width, dark) in [
    (1024.0, false),
    (1024.0, true),
    (390.0, false),
    (390.0, true),
  ]) {
    testWidgets('the New chip counts New cards and filters the shelf to '
        'them, and goes once nothing is New (RFD 29; width=$width, '
        'dark=$dark)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/chip')..createSync();
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        void write(String title, String series) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Title>$title</Title>$series<Writer>Ada Lee</Writer>
              </ComicInfo>'''),
            );
          File('${source.path}/$title.cbz')
              .writeAsBytesSync(ZipEncoder().encode(archive));
        }

        String issue(int n) => '<Series>Night Run</Series><Number>$n</Number>';
        write('Harbour', '');
        write('Night Run 1', issue(1));
        await data.folders.add(
          LibraryConnection('test', 'Test', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        await data.folders.discover();
        write('Night Run 2', issue(2));
        write('Night Run 3', issue(3));
        write('Arrived', '');
        await data.folders.discover(refresh: true);
      });
      final chip = find.byKey(const ValueKey('library-new-chip'));
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () =>
            chip.evaluate().isNotEmpty &&
            model().series.isNotEmpty &&
            !model().loading,
      );
      Future<void> settle(bool Function() done) async {
        for (var i = 0; i < 50 && !done(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        await tester.pump();
      }

      List<String> shelf() => [
        for (final e in model().editions!)
          model().series[e.id]?.name ?? e.displayFile.title,
      ]..sort();

      // Three New cards before the series folds two of them.
      expect(model().newCount, 3);
      expect(
        find.descendant(of: chip, matching: find.text('3')),
        findsOneWidget,
      );
      expect(shelf(), ['Arrived', 'Harbour', 'Night Run']);
      expect(
        tester.getSemantics(chip),
        isSemantics(
          label: 'New\n3',
          isButton: true,
          hasToggledState: true,
          isToggled: false,
        ),
      );
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'new-chip-off-${width.round()}${dark ? '-dark' : ''}',
      );

      // Effects start on the real clock, as the reader's taps do.
      await tester.runAsync(() async {
        await tester.tap(chip);
        await tester.pump();
      });
      await settle(() => model().newOnly && !model().loading);
      // Under Group series the series keeps its card, with its New count.
      expect(shelf(), ['Arrived', 'Night Run']);
      expect(find.text('2 new'), findsOneWidget);
      expect(
        tester.getSemantics(chip),
        isSemantics(hasToggledState: true, isToggled: true),
      );
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'new-chip-on-${width.round()}${dark ? '-dark' : ''}',
      );

      // Once nothing is New, the next read turns the filter off and the chip
      // goes, keeping the format chosen with it.
      await tester.runAsync(
        () => core.LibraryLocations(data.store).markAllSeen(),
      );
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(LibraryNavigationButton, 'CBZ'));
        await tester.pump();
      });
      await settle(
        () => !model().newOnly && model().newCount == 0 && !model().loading,
      );
      expect(chip, findsNothing);
      expect(model().format, FlutterBookFormat.cbz);
      expect(shelf(), [
        'Arrived',
        'Harbour',
        'Night Run 1',
        'Night Run 2',
        'Night Run 3',
      ]);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
      });
    });
  }

  for (final (width, height, dark, scale) in [
    (1024.0, 900.0, false, 1.0),
    (1024.0, 900.0, true, 1.0),
    (390.0, 900.0, false, 1.0),
    (390.0, 900.0, true, 1.0),
    (360.0, 640.0, false, 2.0),
  ]) {
    testWidgets('under New one line above the shelf says what is New, and '
        'Mark all as seen clears it all and returns the shelf (RFD 29; '
        'width=$width, height=$height, dark=$dark, scale=$scale)', (
      tester,
    ) async {
      HarnessView(size: Size(width, height)).apply(tester);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/line')..createSync();
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        void write(String title) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string(
                'ComicInfo.xml',
                '<ComicInfo><Title>$title</Title></ComicInfo>',
              ),
            );
          File('${source.path}/$title.cbz')
              .writeAsBytesSync(ZipEncoder().encode(archive));
        }

        write('Harbour');
        await data.folders.add(
          LibraryConnection('test', 'Comics', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        await data.folders.discover();
        write('Arrived');
        write('Later');
        File('fixtures/sample.epub').copySync('${source.path}/Sample.epub');
        await data.folders.discover(refresh: true);
      });
      final chip = find.byKey(const ValueKey('library-new-chip'));
      final line = find.byKey(const ValueKey('library-new-summary'));
      final markAll = find.byKey(const ValueKey('library-mark-all-seen'));
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => chip.evaluate().isNotEmpty && !model().loading,
      );
      Future<void> settle(bool Function() done) async {
        for (var i = 0; i < 50 && !done(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        await tester.pump();
      }

      Future<void> tap(Finder target) => tester.runAsync(() async {
        await tester.tap(target);
        await tester.pump();
      });
      String said() => tester.widget<Text>(line).data!;
      // A folder is named as the reader named it; its files' added times
      // are when this device first saw them, today.
      const time = r'\d{1,2}:\d{2}( [AP]M)?';

      // Off, the shelf has no line.
      expect(line, findsNothing);
      await tap(chip);
      await settle(
        () => model().newOnly && model().newLine != null && !model().loading,
      );
      expect(
        said(),
        matches(RegExp('^3 new · From Comics today, at $time( and $time)?\$')),
      );
      expect(find.text('Mark all as seen'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final name =
          '${width.round()}${dark ? '-dark' : ''}'
          '${scale == 1 ? '' : '-200pct'}';
      await captureHarnessArtifact(tester, 'new-line-$name');
      // The line scrolls with the shelf, so however tall it grows the shelf
      // can still be reached.
      if (scale != 1) {
        final top = tester.getTopLeft(line).dy;
        await tester.dragFrom(
          Offset(width / 2, height - 160),
          const Offset(0, -240),
        );
        await tester.pump();
        expect(
          line.evaluate().isEmpty || tester.getTopLeft(line).dy < top,
          isTrue,
        );
        await tester.dragFrom(
          Offset(width / 2, height - 320),
          const Offset(0, 600),
        );
        // The fling back settles at the top.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(tester.getTopLeft(line).dy, top);
      }

      // With a format too, the line leads with what matches it and keeps
      // the library's count.
      final cbz = find.widgetWithText(LibraryNavigationButton, 'CBZ');
      await tester.ensureVisible(cbz);
      await tester.pump();
      await tap(cbz);
      await settle(
        () =>
            model().format == FlutterBookFormat.cbz &&
            model().newLine?.matching != null &&
            !model().loading,
      );
      expect(said(), startsWith('2 matching · 3 new in the library · From '));
      expect(model().editions, hasLength(2));
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(tester, 'new-line-matching-$name');

      // Mark all as seen clears the New book the format hides too: the chip
      // and the line go, and the filter turns off.
      await tester.ensureVisible(markAll);
      await tester.pump();
      await tap(markAll);
      await settle(
        () => !model().newOnly && model().newCount == 0 && !model().loading,
      );
      expect(chip, findsNothing);
      expect(line, findsNothing);
      expect(model().format, FlutterBookFormat.cbz);
      expect(model().editions, hasLength(3));
      expect(
        await tester.runAsync(
          () => data.store.read(
            (db) => db
                .select(
                  'SELECT count(*) FROM library_source_files '
                  'WHERE is_new = 1',
                )
                .single
                .columnAt(0),
          ),
        ),
        0,
      );
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
      });
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('a narrow New card keeps New and two formats inside its '
        'meta line (RFD 29; scale=$scale)', (tester) async {
      HarnessView(size: const Size(360, 900)).apply(tester);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(
        () => data.store.transaction((db) {
          db.execute('DELETE FROM books');
          for (final (i, format) in [(1, 'epub'), (2, 'pdf')]) {
            final hash = '$i'.padLeft(64, '0');
            db.execute(
              '''INSERT INTO books(title, author, format, file_path, storage_kind,
              original_path, content_hash, file_size, publication_metadata)
              VALUES ('Arrived', 'Ada Lee', ?, ?, 'referenced', ?, ?, 1024, ?)''',
              [
                format,
                '/books/$i.$format',
                '/books/$i.$format',
                hash,
                const core.PublicationMetadata(
                  title: 'Arrived',
                  contributors: ['Ada Lee'],
                  edition: '1',
                  identifiers: ['urn:isbn:9780000000002'],
                ).encode(),
              ],
            );
            db.execute("INSERT INTO library_new_digests VALUES ('sha256', ?)", [
              hash,
            ]);
          }
        }),
      );
      final badge = find.descendant(
        of: find.byType(ShellNewBadge),
        matching: find.text('New'),
      );
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => badge.evaluate().isNotEmpty,
      );
      final card = find.ancestor(of: badge, matching: find.byType(ShadButton));
      final bounds = tester.getRect(card.first);
      for (final text in ['New', 'EPUB', 'PDF']) {
        final label = find.descendant(
          of: card.first,
          matching: find.text(text),
        );
        expect(label, findsOneWidget, reason: text);
        expect(
          bounds.contains(tester.getRect(label).bottomRight),
          isTrue,
          reason: '$text inside the card',
        );
      }
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(tester, 'new-badge-narrow-$scale');
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
      });
    });
  }

  for (final dark in [false, true]) {
    testWidgets('ComicInfo series opens a separate shelf (dark=$dark)', (
      tester,
    ) async {
      HarnessView(size: Size(dark ? 390 : 1024, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/series')..createSync();
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        for (final number in ['2', '1.10', '1.02', 'Annual', '3', '4']) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Title>Trail $number</Title><Series>Mountain Trails</Series>
              <Number>$number</Number><Volume>1</Volume><Writer>Ada Lee</Writer>
              </ComicInfo>'''),
            );
          File('${source.path}/$number.cbz')
              .writeAsBytesSync(ZipEncoder().encode(archive));
        }
        await data.folders.add(
          LibraryConnection('test', 'Test', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        expect(await data.locations.previews(), isEmpty);
      });
      final name = find.text('Mountain Trails');
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => name.evaluate().isNotEmpty,
      );
      expect(find.text('0 of 6 read'), findsOneWidget);
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitForModel(bool Function() ready) async {
        for (var i = 0; i < 30 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      expect(model().sourceFiles, hasLength(1));
      await waitForModel(
        () => model().sourceCovers.values.any((cover) => cover.isNotEmpty),
      );
      await tester.runAsync(() async {
        final previews = await data.locations.previews();
        expect(previews.values.where((p) => p.hasCover), hasLength(1));
      });
      await captureHarnessArtifact(
        tester,
        'series-all-books-${dark ? 'dark' : 'light'}',
      );
      await tester.runAsync(() async {
        await tester.tap(name);
        await tester.pump();
      });
      await waitForModel(() => model().chapterPositions.length == 6);
      expect(find.text('Book 1.02 · Trail 1.02'), findsOneWidget);
      expect(model().chapterPositions.values, [
        ['1.02'],
        ['1.10'],
        ['2'],
        ['3'],
        ['4'],
        ['Annual'],
      ]);
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'series-chapters-${dark ? 'dark' : 'light'}',
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  for (final (dark, scale, japanese) in [
    (false, 1.0, false),
    (true, 1.0, false),
    (false, 2.0, true),
  ]) {
    testWidgets(
      'a manga series shelves volumes, chapters and books (dark=$dark, scale=$scale, ja=$japanese)',
      (tester) async {
        HarnessView(
          size: Size(dark || japanese ? 390 : 1024, 900),
          textScale: scale,
        ).apply(tester);
        tester.platformDispatcher.platformBrightnessTestValue = dark
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await tester.runAsync(() async {
          await data.store.transaction((db) => db.execute('DELETE FROM books'));
          final sample = ZipDecoder().decodeBytes(
            File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
          );
          final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
          // Chapters, one unnumbered extra, and a collected volume that says
          // Manga yes and gives Volume alone.
          for (final (name, fields) in [
            ('3', '<Number>3</Number>'),
            ('1', '<Number>1</Number>'),
            ('2', '<Number>2</Number>'),
            ('extra', '<Title>Harbor extra</Title>'),
            ('volume', '<Title>Harbor volume 1</Title><Volume>1</Volume>'),
          ]) {
            final archive = Archive()
              ..addFile(ArchiveFile('01.png', image.size, image.content))
              ..addFile(
                ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Series>Harbor Lights</Series>$fields<Writer>Ada Lee</Writer>
              <Manga>YesAndRightToLeft</Manga></ComicInfo>'''),
              );
            final file = File('${directory.path}/$name.cbz')
              ..writeAsBytesSync(ZipEncoder().encode(archive));
            await data.library.importFile(file.path, managed: false);
          }
          await _importSeriesEpub(
            data,
            directory,
            'Harbor novel',
            'Harbor Lights',
            '2',
          );
          await _importSeriesEpub(
            data,
            directory,
            'Harbor later',
            'Harbor Lights',
            '4',
          );
          await _importSeriesEpub(
            data,
            directory,
            'Harbor disputed',
            'Harbor Lights',
            '6',
            components: true,
            calibrePosition: '7',
          );
        });
        final bridge = ApplicationBridge(data);
        final card = find.text('Harbor Lights');
        final app = productionApp(
          bridgeFactory: () => bridge,
          locale: Locale(japanese ? 'ja' : 'en'),
        );
        addTearDown(
          () => tester.runAsync(() async {
            await tester.pumpWidget(const SizedBox());
            await bridge.drain();
          }),
        );
        // Japanese localization loads asynchronously. Start the library after
        // that frame on the real event loop, where its database effects run.
        await tester.runAsync(() async {
          await tester.pumpWidget(app);
          for (var i = 0; i < 40; i++) {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
            final collection = find.byType(LibraryCollection);
            if (collection.evaluate().isNotEmpty &&
                tester.widget<LibraryCollection>(collection).model.loaded) {
              break;
            }
          }
        });
        await renderHarnessState(
          tester,
          app,
          ready: () =>
              find.byType(LibraryCollection).evaluate().isNotEmpty &&
              tester
                  .widget<LibraryCollection>(find.byType(LibraryCollection))
                  .model
                  .series
                  .isNotEmpty,
        );
        LibraryModel model() => tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model;
        await tester.scrollUntilVisible(
          card,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.runAsync(() async {
          await tester.tap(card);
          await tester.pump();
        });
        for (var i = 0; i < 30 && model().chapterUnits.length < 8; i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(model().chapterUnits.values, [
          core.SeriesUnit.volume,
          core.SeriesUnit.chapter,
          core.SeriesUnit.chapter,
          core.SeriesUnit.chapter,
          core.SeriesUnit.book,
          core.SeriesUnit.book,
          core.SeriesUnit.other,
          core.SeriesUnit.other,
        ]);
        expect(find.text(japanese ? '単行本' : 'Volumes'), findsOneWidget);
        // Chapters stand on their own shelf, after Volumes.
        final chapters = find.text(japanese ? '各話' : 'Chapters');
        expect(chapters, findsOneWidget);
        expect(
          tester.getTopLeft(chapters).dy,
          greaterThan(
            tester.getTopLeft(find.text(japanese ? '単行本' : 'Volumes')).dy,
          ),
        );
        expect(tester.takeException(), isNull);
        await captureHarnessArtifact(
          tester,
          'series-manga-units-${japanese
              ? 'ja-200pct'
              : dark
              ? 'dark'
              : 'light'}',
        );
        await tester.scrollUntilVisible(
          find.text(japanese ? '書籍' : 'Books'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        expect(find.text(japanese ? '書籍' : 'Books'), findsOneWidget);
        expect(
          find.text(japanese ? '未所蔵の書籍：3' : 'Missing books: 3'),
          findsOneWidget,
        );
        expect(
          find.text(japanese ? '2冊目 · Harbor novel' : 'Book 2 · Harbor novel'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await captureHarnessArtifact(
          tester,
          'series-manga-books-${japanese
              ? 'ja-200pct'
              : dark
              ? 'dark'
              : 'light'}',
        );
        await tester.scrollUntilVisible(
          find.text(japanese ? 'その他' : 'Other'),
          300,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        expect(find.text(japanese ? 'その他' : 'Other'), findsOneWidget);
        // A card whose files differ names each value as an alternative.
        expect(
          find.text(
            japanese ? '6または7 · Harbor disputed' : '6 or 7 · Harbor disputed',
          ),
          findsOneWidget,
        );
        await captureHarnessArtifact(
          tester,
          'series-manga-other-${japanese
              ? 'ja-200pct'
              : dark
              ? 'dark'
              : 'light'}',
        );
        await tester.runAsync(() async {
          await tester.pumpWidget(const SizedBox());
          await bridge.drain();
          await data.close();
          dataClosed = true;
        });
      },
    );
  }

  testWidgets('incompatible EPUB positions explain title order', (
    tester,
  ) async {
    HarnessView(size: const Size(1024, 900)).apply(tester);
    await tester.runAsync(() async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importSeriesEpub(data, directory, 'A decimal', 'Numbering', '1.2');
      await _importSeriesEpub(
        data,
        directory,
        'Z component',
        'Numbering',
        '1.10',
        components: true,
      );
    });
    final bridge = ApplicationBridge(data);
    final card = find.text('Numbering');
    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => bridge),
      ready: () => card.evaluate().isNotEmpty,
    );
    await tester.runAsync(() async {
      await tester.tap(card);
      await tester.pump();
    });
    final message = find.text(
      'These books use different numbering systems. Numbered books are shown by title.',
    );
    for (var i = 0; i < 30 && message.evaluate().isEmpty; i++) {
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
    }
    expect(message, findsOneWidget);
    final model = tester
        .widget<LibraryCollection>(find.byType(LibraryCollection))
        .model;
    expect(model.editions!.map((e) => e.displayFile.title), [
      'A decimal',
      'Z component',
    ]);
    expect(tester.takeException(), isNull);
    await captureHarnessArtifact(tester, 'series-epub-mixed-numbering');
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await bridge.drain();
      await data.close();
      dataClosed = true;
    });
  });

  for (final dark in [false, true]) {
    testWidgets('a chapter series names its gaps (dark=$dark)', (tester) async {
      HarnessView(size: Size(dark ? 390 : 1024, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final sample = ZipDecoder().decodeBytes(
          File('fixtures/cbz/sample-comic.cbz').readAsBytesSync(),
        );
        final image = sample.files.firstWhere((f) => f.name.endsWith('.png'));
        // Chapters alone, one shelf without a heading, with two gaps.
        for (final number in ['1', '2', '5', '9']) {
          final archive = Archive()
            ..addFile(ArchiveFile('01.png', image.size, image.content))
            ..addFile(
              ArchiveFile.string('ComicInfo.xml', '''<ComicInfo>
              <Series>Harbor Lights</Series><Number>$number</Number>
              <Writer>Ada Lee</Writer><Manga>Yes</Manga></ComicInfo>'''),
            );
          final file = File('${directory.path}/$number.cbz')
            ..writeAsBytesSync(ZipEncoder().encode(archive));
          await data.library.importFile(file.path, managed: false);
        }
      });
      final bridge = ApplicationBridge(data);
      final card = find.text('0 of 4 read');
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => card.evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await tester.runAsync(() async {
        await tester.tap(card);
        await tester.pump();
      });
      for (var i = 0; i < 30 && model().chapterUnits.length < 4; i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
      }
      await tester.pump();
      expect(find.text('Chapters'), findsNothing);
      expect(find.text('Missing chapters: 3\u20134, 6\u20138'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'series-chapter-gaps-${dark ? 'dark' : 'light'}',
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  test(
    'source pages retain only loaded files and preview appended pages',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      final source = Directory('${directory.path}/source')..createSync();
      for (var i = 0; i < 121; i++) {
        File('${source.path}/Synthetic ${i.toString().padLeft(3, '0')}.cbz')
            .writeAsBytesSync(const []);
      }
      await data.folders.add(
        LibraryConnection('synthetic', 'Synthetic', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      Future<void> ready(int visible) async {
        for (var i = 0; i < 500; i++) {
          final model = controller.model;
          if (model.loaded &&
              !model.loading &&
              !model.busy &&
              model.editions?.length == visible &&
              model.sourceFiles.every((file) => file.preview != null)) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Page/previews did not settle: ${controller.model.error}');
      }

      controller.dispatch(const LibraryStarted());
      await ready(libraryPageSize);
      expect(controller.model.bookCount, 121);
      expect(controller.model.sourceFiles, hasLength(libraryPageSize));
      final first = controller.model.editions!.first.id;
      final appendStates = <LibraryCollectionState>[];
      void observeAppend() =>
          appendStates.add(controller.model.collectionState);
      controller.addListener(observeAppend);
      controller.dispatch(const LibraryMoreRequested());
      await ready(libraryPageSize * 2);
      controller.removeListener(observeAppend);
      expect(appendStates, isNotEmpty);
      expect(appendStates, everyElement(LibraryCollectionState.ready));
      expect(controller.model.editions!.first.id, first);
      expect(controller.model.sourceFiles, hasLength(libraryPageSize * 2));
      controller.dispatch(const LibraryQueryChanged('Synthetic 11'));
      await ready(10);
      expect(controller.model.sourceFiles, hasLength(10));
      expect(controller.model.editions!.map((e) => e.displayFile.title), [
        for (var i = 110; i < 120; i++) 'Synthetic $i',
      ]);
      expect(controller.model.hasMore, isFalse);
      final cachedCounts = <int>[];
      void observeCached() {
        if (controller.model.showingScanShelf) {
          cachedCounts.add(controller.model.sourceFiles.length);
        }
      }

      controller.addListener(observeCached);
      controller.dispatch(const LibraryRefreshed());
      await ready(10);
      controller.removeListener(observeCached);
      expect(cachedCounts, isNotEmpty);
      expect(cachedCounts, everyElement(10));
      expect(controller.model.sourceFiles, hasLength(10));
    },
  );

  test('a refresh cancelled after its cached page found nothing New keeps '
      'the New chip of the filter left on (RFD 29)', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    final source = Directory('${directory.path}/stuck')..createSync();
    File('${source.path}/Known.cbz').writeAsBytesSync(const [1]);
    await data.folders.add(
      LibraryConnection('test', 'Test', 'folder', {
        'kind': 'path',
        'grant': source.path,
      }),
    );
    await data.folders.discover();
    File('${source.path}/Arrived.cbz').writeAsBytesSync(const [2]);
    await data.folders.discover(refresh: true);
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(controller.model.newCount, 1);
    controller.dispatch(const LibraryNewOnlyChanged(true));
    await _until(
      () =>
          controller.model.newOnly &&
          !controller.model.busy &&
          (controller.model.editions?.isNotEmpty ?? false),
    );

    // The last New book is seen; the refresh's cached page counts zero, and
    // the reader cancels before the scan's authoritative page.
    await core.LibraryLocations(data.store).markAllSeen();
    var cancelled = false;
    controller.addListener(() {
      if (!cancelled &&
          controller.model.showingScanShelf &&
          controller.canCancel) {
        cancelled = true;
        scheduleMicrotask(
          () => controller.dispatch(const LibraryOperationCancelled()),
        );
      }
    });
    controller.dispatch(const LibraryRefreshed());
    await _until(() => cancelled && !controller.model.busy);

    // The filter is never left on without the chip that turns it off.
    expect(controller.model.newOnly, isTrue);
    expect(controller.model.newCount, greaterThan(0));
  });

  test('closed while a retried Mark all as seen is held, the controller '
      'still lets its bridge go (RFD 29)', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    final source = Directory('${directory.path}/held')..createSync();
    File('${source.path}/Known.cbz').writeAsBytesSync(const [1]);
    await data.folders.add(
      LibraryConnection('test', 'Test', 'folder', {
        'kind': 'path',
        'grant': source.path,
      }),
    );
    await data.folders.discover();
    File('${source.path}/Arrived.cbz').writeAsBytesSync(const [2]);
    await data.folders.discover(refresh: true);
    final inner = ApplicationBridge(data);
    final bridge = _HeldSeenBridge(inner);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    var closed = false;
    addTearDown(() async {
      if (!closed) controller.dispose();
      if (!bridge.gate.isCompleted) bridge.gate.complete();
      await inner.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.dispatch(const LibraryNewOnlyChanged(true));
    await _until(
      () => controller.model.newLine != null && !controller.model.busy,
    );

    // A failed clear offers Retry, which clears again.
    controller.dispatch(const LibraryMarkAllSeenRequested());
    await _until(
      () =>
          controller.model.failure == LibraryFailure.seen &&
          !controller.model.busy,
    );
    expect(controller.model.error, isNotNull);
    controller.dispatch(const LibraryRetryRequested());
    await _until(() => bridge.calls == 2);

    // Closed while it is held, the clear still settles when it finishes.
    controller.dispose();
    closed = true;
    bridge.gate.complete();
    await _until(() => bridge.disposed);
    expect(
      await core.LibraryEditions(data.store)
          .page(sourceLocations: ['test'])
          .then((page) => page.newCount),
      0,
    );
  });

  test('offered series keep their rows while their counts change', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    Future<void> chapters(String series, List<String> numbers) =>
        _importChapters(data, directory, series, numbers);

    await chapters('Alpha', ['1', '2', '3']);
    await chapters('Beta', ['1', '2']);
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    List<(String, int)> offered() => [
      for (final c in controller.model.seriesCandidates) (c.name, c.bookCount),
    ];
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(offered(), [('Alpha', 3), ('Beta', 2)]);

    // Beta now outnumbers Alpha, and Gamma is new. The core ranks Beta first,
    // but the rows on screen stay put and Gamma joins below them.
    await chapters('Beta', ['3', '4']);
    await chapters('Gamma', ['1', '2', '3', '4', '5']);
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.map((c) => c.name),
      ['Gamma', 'Beta', 'Alpha'],
    );
    controller.dispatch(const LibraryRefreshed());
    await _until(
      () =>
          !controller.model.busy &&
          controller.model.seriesCandidates.length == 3,
    );
    expect(offered(), [('Alpha', 3), ('Beta', 4), ('Gamma', 5)]);

    // Accepting Beta removes only its row; the others keep their order.
    controller.dispatch(
      LibrarySeriesAccepted(controller.model.seriesCandidates[1]),
    );
    await _until(
      () => !controller.model.busy && controller.model.series.isNotEmpty,
    );
    expect(offered(), [('Alpha', 3), ('Gamma', 5)]);
  });

  test('Group series off shows each book on its own card, and is kept for '
      'the next start', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _importChapters(data, directory, 'Alpha', ['1', '2', '3']);
    var bridge = ApplicationBridge(data);
    LibraryController start() => LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    var controller = start();
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.dispatch(
      LibrarySeriesAccepted(controller.model.seriesCandidates.single),
    );
    await _until(
      () => !controller.model.busy && controller.model.series.isNotEmpty,
    );
    expect(controller.model.groupSeries, isTrue);
    expect(controller.model.series.values.single.name, 'Alpha');
    expect(controller.model.editions, hasLength(1));

    controller.dispatch(const LibraryGroupSeriesChanged(false));
    await _until(
      () => !controller.model.busy && controller.model.series.isEmpty,
    );
    expect(controller.model.editions, hasLength(3));

    // A new start reads the saved choice: the shelf opens unfolded.
    controller.dispose();
    await bridge.drain();
    bridge = ApplicationBridge(data);
    controller = start();
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(controller.model.groupSeries, isFalse);
    expect(controller.model.series, isEmpty);
    expect(controller.model.editions, hasLength(3));

    controller.dispatch(const LibraryGroupSeriesChanged(true));
    await _until(
      () => !controller.model.busy && controller.model.series.isNotEmpty,
    );
    expect(controller.model.editions, hasLength(1));
  });

  test('Group series off still offers series to group', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _importChapters(data, directory, 'Alpha', ['1', '2', '3']);
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(controller.model.seriesCandidates.single.name, 'Alpha');

    controller.dispatch(const LibraryGroupSeriesChanged(false));
    await _until(
      () => !controller.model.busy && controller.model.editions?.length == 3,
    );
    expect(controller.model.seriesCandidates.single.name, 'Alpha');
  });

  test('the hidden-series notice waits for an unfiltered page', () async {
    await _hiddenSeries(data, shelf);
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    Future<void> searched() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await _until(() => !controller.model.busy && !controller.model.loading);
    }

    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(controller.model.seriesHidden, isTrue);

    controller.dispatch(const LibraryQueryChanged('zzz'));
    expect(controller.model.seriesHidden, isFalse);
    await searched();
    expect(controller.model.collectionState, LibraryCollectionState.noMatches);
    expect(controller.model.seriesHidden, isFalse);

    // Cleared, the search's empty page is still shown until All books is
    // read again: it says nothing about hidden series.
    controller.dispatch(const LibraryQueryChanged(''));
    expect(controller.model.bookCount, 1);
    expect(controller.model.seriesHidden, isFalse);
    await searched();
    expect(controller.model.seriesHidden, isTrue);

    controller.dispatch(const LibraryGroupSeriesChanged(false));
    expect(controller.model.seriesHidden, isFalse);
    await _until(
      () => !controller.model.busy && controller.model.editions?.length == 1,
    );
    expect(controller.model.seriesHidden, isFalse);
  });

  test(
    'Select all on a search with no matches empties the selection',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importChapters(data, directory, 'Alpha', ['1', '2']);
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      controller.dispatch(const LibrarySelectionStarted());
      controller.dispatch(
        LibrarySelectionToggled(controller.model.editions!.first.id),
      );
      expect(controller.model.selection, hasLength(1));

      controller.dispatch(const LibraryQueryChanged('zzz'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await _until(() => !controller.model.busy && !controller.model.loading);
      expect(
        controller.model.collectionState,
        LibraryCollectionState.noMatches,
      );
      controller.dispatch(const LibrarySelectAllRequested());
      await _until(() => !controller.model.busy);
      expect(controller.model.selection, isEmpty);
    },
  );

  test(
    'a cancelled Group series reload offers Retry, not the old cards',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importChapters(data, directory, 'Alpha', ['1', '2', '3']);
      await shelf.acceptSeries(
        (await shelf.page(
          sources: [],
          groupSeries: true,
        )).seriesCandidates.single.id,
      );
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      expect(controller.model.editions, hasLength(1));

      controller.dispatch(const LibraryGroupSeriesChanged(false));
      expect(controller.canCancel, isTrue);
      controller.dispatch(const LibraryOperationCancelled());
      await _until(() => !controller.model.busy);
      expect(controller.model.editions, isEmpty);
      expect(controller.model.series, isEmpty);
      expect(controller.model.displayError, isNotNull);
      expect(controller.model.collectionState, LibraryCollectionState.empty);

      // Nothing is on the shelf to choose from.
      controller.dispatch(const LibrarySelectionStarted());
      controller.dispatch(const LibrarySelectAllRequested());
      await _until(() => !controller.model.busy);
      expect(controller.model.selection, isEmpty);

      controller.dispatch(const LibrarySelectionCancelled());
      controller.dispatch(const LibraryRetryRequested());
      await _until(
        () => !controller.model.busy && controller.model.editions?.length == 3,
      );
      expect(controller.model.displayError, isNull);
    },
  );

  testWidgets('All books whose series are all hidden by Hide 18+ keeps the '
      'Group series toggle', (tester) async {
    HarnessView(size: const Size(1280, 900)).apply(tester);
    await tester.runAsync(() async {
      await _hiddenSeries(data, shelf);
    });
    final bridge = ApplicationBridge(data);
    final toggle = find.byKey(const ValueKey('library-group-series'));
    LibraryModel model() =>
        tester.widget<LibraryCollection>(find.byType(LibraryCollection)).model;
    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => bridge),
      ready: () => toggle.evaluate().isNotEmpty && !model().busy,
    );
    expect(model().bookCount, 1);
    expect(model().editions, isEmpty);
    expect(find.text('No books to show'), findsOneWidget);
    expect(find.text('Add your first books'), findsNothing);
    await captureHarnessArtifact(tester, 'group-series-hidden-1280-light');

    await tester.runAsync(() async {
      await tester.tap(toggle);
      await tester.pump();
    });
    for (
      var i = 0;
      i < 30 && (model().busy || model().editions!.isEmpty);
      i++
    ) {
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
    }
    await pumpHarnessFrames(tester, frames: 8);
    expect(model().editions, hasLength(1));
    expect(find.text('No books to show'), findsNothing);
    await tester.runAsync(bridge.drain);
  });

  testWidgets('a New shelf whose New book folds into a series hidden by '
      'Hide 18+ keeps the Group series toggle (RFD 29)', (tester) async {
    HarnessView(size: const Size(1280, 900)).apply(tester);
    await tester.runAsync(() async {
      await _hiddenSeries(data, shelf);
      // Alpha 1 is New; the adult Alpha 2 hides the series.
      await data.store.transaction(
        (db) => db.execute(
          "INSERT INTO library_new_digests VALUES ('sha256', ?)",
          [301.toRadixString(16).padLeft(64, '0')],
        ),
      );
    });
    final bridge = ApplicationBridge(data);
    final chip = find.byKey(const ValueKey('library-new-chip'));
    final toggle = find.byKey(const ValueKey('library-group-series'));
    LibraryModel model() =>
        tester.widget<LibraryCollection>(find.byType(LibraryCollection)).model;
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
      }
      await pumpHarnessFrames(tester, frames: 8);
    }

    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => bridge),
      ready: () => chip.evaluate().isNotEmpty && !model().busy,
    );
    await tester.runAsync(() async {
      await tester.tap(chip);
      await tester.pump();
    });
    await settle(() => model().newOnly && !model().busy && model().loaded);
    expect(model().editions, isEmpty);
    expect(model().newCount, 1);
    expect(find.text('No books to show'), findsOneWidget);
    expect(toggle, findsOneWidget);
    await captureHarnessArtifact(tester, 'new-hidden-series-1280');

    await tester.runAsync(() async {
      await tester.tap(toggle);
      await tester.pump();
    });
    await settle(
      () => !model().busy && (model().editions?.isNotEmpty ?? false),
    );
    expect(
      [for (final e in model().editions!) e.displayFile.title],
      ['Alpha 1'],
    );
    expect(model().newOnly, isTrue);
    await tester.runAsync(bridge.drain);
  });

  for (final (width, dark) in [(1280.0, false), (390.0, true)]) {
    testWidgets('the Group series toggle folds and unfolds All books '
        '(${width.toInt()} dark=$dark)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importChapters(data, directory, 'Alpha', ['1', '2', '3']);
        final page = await shelf.page(sources: [], groupSeries: true);
        await shelf.acceptSeries(page.seriesCandidates.single.id);
      });
      final bridge = ApplicationBridge(data);
      final toggle = find.byKey(const ValueKey('library-group-series'));
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => toggle.evaluate().isNotEmpty && !model().busy,
      );
      expect(model().series, hasLength(1));
      expect(
        tester.getSemantics(toggle),
        matchesSemantics(
          label: 'Group series',
          isButton: true,
          hasToggledState: true,
          isToggled: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      // Keyboard focus reaches the toggle's one node.
      Focus.of(
        tester.element(
          find.descendant(of: toggle, matching: find.byType(Icon)),
        ),
      ).requestFocus();
      await tester.pump();
      expect(
        tester.getSemantics(toggle),
        matchesSemantics(
          label: 'Group series',
          isButton: true,
          hasToggledState: true,
          isToggled: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          isFocused: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      final suffix = '${width.toInt()}-${dark ? 'dark' : 'light'}';
      await captureHarnessArtifact(tester, 'group-series-on-$suffix');
      await tester.runAsync(() async {
        await tester.tap(toggle);
        await tester.pump();
      });
      for (
        var i = 0;
        i < 30 && (model().busy || model().series.isNotEmpty);
        i++
      ) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
      }
      await pumpHarnessFrames(tester, frames: 8);
      expect(model().groupSeries, isFalse);
      expect(model().series, isEmpty);
      expect(model().editions, hasLength(3));
      expect(
        tester.getSemantics(toggle),
        matchesSemantics(
          label: 'Group series',
          isButton: true,
          hasToggledState: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      await captureHarnessArtifact(tester, 'group-series-off-$suffix');
      await tester.runAsync(bridge.drain);
    });
  }

  String twoDigits(int n) => 'S${n.toString().padLeft(2, '0')}';

  test('a load keeps the rows its cached publication showed', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    for (var n = 1; n <= 20; n++) {
      await _importChapters(data, directory, twoDigits(n), ['1', '2']);
    }
    await _importChapters(data, directory, 'S21', ['1', '2', '3']);
    // A connection makes the load publish its cached shelf before the scan.
    final empty = Directory('${directory.path}/empty')..createSync();
    await data.folders.add(
      LibraryConnection('test', 'Test', 'folder', {
        'kind': 'path',
        'grant': empty.path,
      }),
    );
    final real = ApplicationBridge(data);
    final cachedRows = <List<String>>[];
    // Between the cached and the final publication S21 loses a chapter. It
    // still qualifies but no longer outranks S20.
    final bridge = _InterleavingBridge(
      real,
      () => _removeChapter(data.store, 'S21-3.cbz'),
    );
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    void observe() {
      if (controller.model.showingScanShelf) {
        cachedRows.add([
          for (final c in controller.model.seriesCandidates) c.name,
        ]);
      }
    }

    controller.addListener(observe);
    addTearDown(() async {
      controller.dispose();
      await real.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.removeListener(observe);
    final shown = [for (var n = 1; n < 20; n++) twoDigits(n)];
    expect(cachedRows.last, ['S21', ...shown]);
    expect(
      [
        for (final c in controller.model.seriesCandidates)
          (c.name, c.bookCount),
      ],
      [('S21', 2), for (final name in shown) (name, 2)],
    );
  });

  test('a failed Ungroup stays with its series and an ungrouped one is '
      'offered again', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    // Both sort after the twenty others added later, so neither would be
    // offered again by rank alone.
    await _importChapters(data, directory, 'Yeti', ['1', '2']);
    await _importChapters(data, directory, 'Zeta', ['1', '2']);
    final ids = {
      for (final c in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates)
        c.name: c.id,
    };
    for (final id in ids.values) {
      await shelf.acceptSeries(id);
    }
    for (var n = 1; n <= 20; n++) {
      await _importChapters(data, directory, twoDigits(n), ['1', '2']);
    }
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    LibraryModel model() => controller.model;
    Future<void> open(String name) async {
      final series = model().series.values.singleWhere((s) => s.name == name);
      controller.dispatch(LibrarySeriesSelected(series));
      await _until(
        () => model().activeSeries?.id == series.id && !model().busy,
      );
    }

    controller.dispatch(const LibraryStarted());
    await _until(() => model().loaded && !model().busy);
    await open('Zeta');

    // Ungroup fails, then the reader leaves before Retry.
    await _setAccepted(data.store, ids['Zeta']!, false);
    controller.dispatch(LibrarySeriesUngrouped(model().activeSeries!));
    await _until(() => model().error != null && !model().busy);
    expect(model().failure, LibraryFailure.series);
    await _setAccepted(data.store, ids['Zeta']!, true);
    controller.dispatch(const LibrarySeriesSelected(null));
    await _until(
      () => model().activeSeries == null && model().loaded && !model().busy,
    );
    expect(model().error, isNull);
    expect(model().failure, LibraryFailure.none);

    // Retry in another series no longer repeats Zeta's Ungroup.
    await open('Yeti');
    controller.dispatch(const LibraryRetryRequested());
    await _until(() => !model().busy && !model().loading);
    expect(model().activeSeries?.name, 'Yeti');
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.map((s) => s.name),
      containsAll(['Yeti', 'Zeta']),
    );

    // A successful Ungroup returns to All books with Yeti offered again,
    // though twenty other offers outrank it.
    controller.dispatch(LibrarySeriesUngrouped(model().activeSeries!));
    await _until(
      () =>
          model().activeSeries == null &&
          !model().busy &&
          model().seriesCandidates.isNotEmpty,
    );
    expect(model().error, isNull);
    expect(model().seriesCandidates, hasLength(20));
    expect(model().seriesCandidates.map((c) => c.name), contains('Yeti'));
    expect(model().series.values.map((s) => s.name), ['Zeta']);
  });

  for (final (dark, width) in [
    (false, 390.0),
    (true, 390.0),
    (false, 1024.0),
    (true, 1024.0),
  ]) {
    testWidgets('select mode and the series picker render '
        '(dark=$dark, width=$width)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      // A phone's status bar and home indicator, as on the iPhone.
      if (width < 600) {
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      }
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importChapters(data, directory, 'Alpha', ['1', '2', '3', '4']);
        await _importChapters(data, directory, 'Beta', ['1', '2']);
        // An existing named series for the picker to list, with a card.
        final editions = core.LibraryEditions(data.store);
        final page = await editions.page(sources: [], groupSeries: true);
        await editions.createSeries('Mountain Trails', [
          for (final f in (await editions.seriesFiles([
            for (final e in page.editions.reversed.take(2)) e.id,
          ], sources: [])).values)
            ...f.keys,
        ]);
      });
      final bridge = ApplicationBridge(data);
      final select = find.byKey(const ValueKey('library-select'));
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => select.evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitForModel(bool Function() ready) async {
        for (var i = 0; i < 30 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      Future<void> tap(Finder finder, {bool long = false}) async {
        // The long-press deadline runs on the test's fake clock.
        if (long) await tester.longPress(finder);
        await tester.runAsync(() async {
          if (!long) await tester.tap(finder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        });
      }

      final books = [
        for (final e in model().editions!)
          if (!model().series.containsKey(e.id)) e.id,
      ];
      expect(books, hasLength(4));
      Finder card(String id) => find.byKey(ValueKey('edition-$id'));

      // A long press starts select mode on phones; Select does elsewhere.
      if (width < 600) {
        await tap(card(books[0]), long: true);
      } else {
        await tap(select);
        await tap(card(books[0]));
      }
      expect(model().selection, {books[0]});
      await tap(find.byKey(const ValueKey('library-select-through')));
      expect(find.text('Choose the last book'), findsOneWidget);
      await tap(card(books[2]));
      expect(model().selection, books.sublist(0, 3).toSet());
      expect(find.text('3 selected'), findsOneWidget);
      expect(find.text('Group as series'), findsNothing);
      final theme = dark ? 'dark' : 'light';
      final size = width.toInt();
      await captureHarnessArtifact(tester, 'series-select-$theme-$size');

      await tap(find.byKey(const ValueKey('library-selection-action')));
      await waitForModel(
        () => find
            .byKey(const ValueKey('series-picker-new'))
            .evaluate()
            .isNotEmpty,
      );
      await waitForModel(
        () => find.text('Mountain Trails').evaluate().length > 1,
      );
      expect(find.text('Add 3 books to a series'), findsOneWidget);
      // The first series sits right under its heading, whatever the insets.
      final heading = tester.getRect(find.text('YOUR SERIES'));
      final first = tester.getRect(
        find.byKey(
          ValueKey('series-picker-${model().series.values.single.id}'),
        ),
      );
      expect(first.top - heading.bottom, lessThan(16));
      await captureHarnessArtifact(tester, 'series-picker-$theme-$size');

      await tap(find.byKey(const ValueKey('series-picker-new')));
      await tester.runAsync(() async {
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey('series-picker-name')),
            matching: find.byType(EditableText),
          ),
          'Harbour Lights',
        );
        await tester.pump();
      });
      await captureHarnessArtifact(tester, 'series-picker-new-$theme-$size');
      await tap(find.byKey(const ValueKey('series-picker-create')));
      await waitForModel(
        () =>
            !model().busy &&
            model().selection == null &&
            model().series.values.any((s) => s.name == 'Harbour Lights'),
      );
      expect(
        model().series.values
            .singleWhere((s) => s.name == 'Harbour Lights')
            .memberCount,
        3,
      );
      // Books placed in a series are no longer offered under their own
      // names: five of the six chapters are placed, so no name keeps two.
      expect(model().seriesCandidates, isEmpty);
      await captureHarnessArtifact(tester, 'series-created-$theme-$size');

      await tap(find.text('Harbour Lights'));
      await waitForModel(
        () => model().activeSeries?.name == 'Harbour Lights' && !model().busy,
      );
      // Inside a series, Select in its header starts select mode, and
      // Select all chooses every chapter.
      await tap(find.byKey(const ValueKey('library-series-select')));
      expect(model().selection, isEmpty);
      await tap(find.byKey(const ValueKey('library-select-all')));
      await waitForModel(() => model().selection?.length == 3);
      expect(find.text('3 selected'), findsOneWidget);
      await captureHarnessArtifact(tester, 'series-inside-select-$theme-$size');
      await tap(find.byKey(const ValueKey('library-select-cancel')));
      expect(model().selection, isNull);
      await tap(find.byKey(const ValueKey('library-series-actions')));
      expect(find.text('Merge into…'), findsOneWidget);
      await captureHarnessArtifact(tester, 'series-menu-$theme-$size');
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  for (final (dark, width) in [(false, 390.0), (true, 1024.0)]) {
    testWidgets('a series is renamed from its menu and its name cleared '
        '(dark=$dark, width=$width)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _namedSeries(data, directory, 'Alpha');
      });
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => find.text('Alpha').evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitForModel(bool Function() ready) async {
        for (var i = 0; i < 30 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      Future<void> tap(Finder finder) => tester.runAsync(() async {
        await tester.tap(finder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      });

      await tap(find.text('Alpha'));
      await waitForModel(
        () => model().activeSeries?.name == 'Alpha' && !model().busy,
      );
      await tap(find.byKey(const ValueKey('library-series-actions')));
      await tap(find.byKey(const ValueKey('library-series-rename')));
      final field = find.descendant(
        of: find.byKey(const ValueKey('series-name')),
        matching: find.byType(EditableText),
      );
      await waitForModel(() => field.evaluate().isNotEmpty);
      await tester.runAsync(() async {
        await tester.enterText(field, 'North');
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      final theme = dark ? 'dark' : 'light';
      await captureHarnessArtifact(
        tester,
        'series-rename-$theme-${width.toInt()}',
      );
      await tap(find.byKey(const ValueKey('series-name-save')));
      await waitForModel(
        () => model().activeSeries?.name == 'North' && !model().busy,
      );
      expect(model().activeSeries?.named, isTrue);
      // Use original name clears only the name.
      await tap(find.byKey(const ValueKey('library-series-actions')));
      await tap(find.byKey(const ValueKey('library-series-clear-name')));
      await waitForModel(
        () => model().activeSeries?.name == 'Alpha' && !model().busy,
      );
      expect(model().activeSeries?.named, isFalse);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  for (final (dark, width) in [(false, 390.0), (true, 1024.0)]) {
    testWidgets('selected books split off into their own series and the '
        'split is undone (dark=$dark, width=$width)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      if (width < 600) {
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      }
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importChapters(data, directory, 'Alpha', ['1', '2', '3', '4']);
        final editions = core.LibraryEditions(data.store);
        await editions.acceptSeries(
          (await editions.page(
            sources: [],
            groupSeries: true,
          )).seriesCandidates.single.id,
        );
      });
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => find.text('Alpha').evaluate().isNotEmpty,
      );
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitForModel(bool Function() ready) async {
        for (var i = 0; i < 30 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      Future<void> tap(Finder finder, {bool long = false}) async {
        if (long) await tester.longPress(finder);
        await tester.runAsync(() async {
          if (!long) await tester.tap(finder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        });
      }

      await tap(find.text('Alpha'));
      await waitForModel(
        () =>
            model().activeSeries?.name == 'Alpha' &&
            model().editions?.length == 4 &&
            !model().busy,
      );
      final books = [for (final e in model().editions!) e.id];
      Finder card(String id) => find.byKey(ValueKey('edition-$id'));
      final split = find.byKey(const ValueKey('library-selection-split'));
      bool splitEnabled() => switch (tester.widget(split)) {
        ShadIconButton(:final onPressed) => onPressed != null,
        InkWell(:final onTap) => onTap != null,
        _ => throw StateError('Split off is not a button'),
      };
      if (width < 600) {
        await tap(card(books[0]), long: true);
      } else {
        await tap(find.byKey(const ValueKey('library-series-select')));
        await tap(card(books[0]));
      }
      await tap(card(books[2]));
      expect(model().selection, {books[0], books[2]});
      final theme = dark ? 'dark' : 'light';
      final size = width.toInt();
      await captureHarnessArtifact(tester, 'series-split-select-$theme-$size');

      // Every book chosen leaves none for the other series.
      await tap(find.byKey(const ValueKey('library-select-all')));
      await waitForModel(() => model().selection?.length == 4);
      expect(splitEnabled(), isFalse);
      for (final id in [books[1], books[3]]) {
        // The capsule floats over the middle of the last row on a phone.
        await tester.runAsync(() async {
          await tester.tapAt(
            tester.getTopLeft(card(id)) + const Offset(20, 20),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        });
      }
      expect(model().selection, {books[0], books[2]});
      expect(splitEnabled(), isTrue);
      final search = find.descendant(
        of: find.byType(LibraryHeader),
        matching: find.byType(EditableText),
      );
      Future<void> query(String text) async {
        await tester.runAsync(() async {
          await tester.enterText(search, text);
          await tester.pump();
        });
        await waitForModel(() => model().query == text && !model().busy);
      }

      // A search that hides the other books leaves them in the split.
      if (width >= 600) {
        await query('Alpha 3');
        await waitForModel(() => model().editions?.length == 1);
        expect(model().selection, {books[0], books[2]});
      }

      await tap(split);
      final chosen = find.descendant(
        of: find.byKey(const ValueKey('series-split-chosen')),
        matching: find.byType(EditableText),
      );
      await waitForModel(() => chosen.evaluate().isNotEmpty);
      expect(find.text('The 2 books you selected'), findsOneWidget);
      expect(find.text('The other 2 books'), findsOneWidget);
      // The other books keep the series' name until the reader changes it.
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const ValueKey('series-split-rest')),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        'Alpha',
      );
      await tester.runAsync(() async {
        await tester.enterText(chosen, 'Alpha Odd');
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      await captureHarnessArtifact(tester, 'series-split-names-$theme-$size');
      await tap(find.byKey(const ValueKey('series-split-save')));
      await waitForModel(
        () =>
            !model().busy &&
            model().activeSeries == null &&
            model().selection == null,
      );
      expect(model().error, isNull);
      if (width >= 600) await query('');
      await waitForModel(
        () => model().series.values.any((s) => s.name == 'Alpha Odd'),
      );
      final made = {
        for (final s in model().series.values) s.name: (s.memberCount, s.split),
      };
      expect(made, {'Alpha Odd': (2, true), 'Alpha': (2, true)});

      await tap(find.text('Alpha Odd'));
      await waitForModel(
        () =>
            model().activeSeries?.name == 'Alpha Odd' &&
            model().editions?.length == 2 &&
            !model().busy,
      );
      expect({for (final e in model().editions!) e.id}, {books[0], books[2]});
      await tap(find.byKey(const ValueKey('library-series-actions')));
      await captureHarnessArtifact(tester, 'series-split-menu-$theme-$size');
      await tap(find.byKey(const ValueKey('library-series-split-undo')));
      await waitForModel(
        () =>
            !model().busy &&
            model().activeSeries == null &&
            model().series.length == 1,
      );
      final restored = model().series.values.single;
      expect(
        (restored.name, restored.memberCount, restored.split),
        ('Alpha', 4, false),
      );
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  test('a split Retry names the files first split, so a book that joined '
      'since refuses it', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _namedSeries(data, directory, 'Alpha');
    final bridge = ApplicationBridge(data);
    final asked = <(int, int)>[];
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      nameSplit: ({required current, required chosen, required rest}) async {
        asked.add((chosen, rest));
        return (chosen: 'Odd', rest: 'Even');
      },
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.dispatch(
      LibrarySeriesSelected(controller.model.series.values.single),
    );
    await _until(
      () => controller.model.editions?.length == 2 && !controller.model.busy,
    );
    controller.dispatch(
      LibrarySelectionStarted(controller.model.editions!.first.id),
    );
    // The first write fails.
    await data.store.transaction(
      (db) => db.execute('''CREATE TRIGGER refuse BEFORE INSERT ON series_splits
        BEGIN SELECT RAISE(ABORT, 'refused'); END'''),
    );
    controller.dispatch(const LibrarySeriesSplitRequested());
    await _until(
      () => controller.model.error != null && !controller.model.busy,
    );
    await data.store.transaction((db) => db.execute('DROP TRIGGER refuse'));
    // A third chapter joins the series before Retry.
    await _importChapters(data, directory, 'Alpha', ['3']);
    controller.dispatch(const LibraryRetryRequested());
    await _until(
      () =>
          controller.model.error == 'This series changed. Look at it again.' &&
          !controller.model.busy,
    );
    expect(asked, [(1, 1)]);
    final series = await bridge.editions.seriesChoices();
    expect([for (final s in series) (s.name, s.memberCount)], [('Alpha', 3)]);
  });

  test('a split refuses a chosen book whose file another chosen book now '
      'copies', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await data.folders.add(
      LibraryConnection('cached', 'Cached', 'folder', {
        'kind': 'path',
        'grant': '${directory.path}/offline',
      }),
    );
    final generation = await data.store.read(
      (db) =>
          db
                  .select(
                    "SELECT generation FROM library_locations WHERE id = 'cached'",
                  )
                  .single
                  .columnAt(0)
              as int,
    );
    core.LocationEntry entry(int n, String digit) => core.LocationEntry(
      key: 'moon$n.cbz',
      name: 'moon$n.cbz',
      isDirectory: false,
      size: 30,
      sha256: digit * 64,
    );
    final listed = [entry(1, 'a'), entry(2, 'b'), entry(3, 'c')];
    await data.locations.scan('cached', generation, listed);
    for (final file in listed) {
      await data.locations.savePreview(
        'cached',
        generation,
        file,
        const core.BookMetadata(
          author: 'Ada',
          publication: core.PublicationMetadata(
            contributors: ['Ada'],
            comicSeries: 'Moon',
            comicInspected: true,
          ),
        ),
      );
    }
    final bridge = ApplicationBridge(data);
    final asked = <(int, int)>[];
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      nameSplit: ({required current, required chosen, required rest}) async {
        asked.add((chosen, rest));
        return (chosen: 'Chosen', rest: 'Rest');
      },
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.dispatch(
      LibrarySeriesSelected(
        controller.model.series.values.singleWhere((s) => s.name == 'Moon'),
      ),
    );
    await _until(
      () => controller.model.editions?.length == 3 && !controller.model.busy,
    );
    String idOf(int n) => controller.model.editions!
        .singleWhere((e) => e.displayFile.name == 'moon$n.cbz')
        .id;
    controller.dispatch(LibrarySelectionStarted(idOf(1)));
    controller.dispatch(LibrarySelectionToggled(idOf(2)));
    // The first file is overwritten with a copy of the second.
    await data.locations.scan('cached', generation, [
      entry(1, 'b'),
      listed[1],
      listed[2],
    ]);
    controller.dispatch(const LibrarySeriesSplitRequested());
    await _until(
      () =>
          controller.model.error == 'This series changed. Look at it again.' &&
          !controller.model.busy,
    );
    expect(asked, isEmpty);
    expect(
      await data.store.read(
        (db) => db.select('SELECT 1 FROM series_splits').isEmpty,
      ),
      isTrue,
    );
  });

  test('a rename typed for a series merged since asks again', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _namedSeries(data, directory, 'Alpha');
    await _namedSeries(data, directory, 'Beta');
    final bridge = ApplicationBridge(data);
    final asked = <String>[];
    late LibraryController controller;
    String idOf(String name) =>
        controller.model.series.values.singleWhere((s) => s.name == name).id;
    controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      nameSeries: (current) async {
        asked.add(current);
        // Alpha is merged into Beta while the first dialog is open.
        if (asked.length == 1) {
          await bridge.editions.aliasSeries(idOf('Alpha'), idOf('Beta'));
        }
        return 'North';
      },
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    final alpha = controller.model.series.values.singleWhere(
      (s) => s.name == 'Alpha',
    );
    final beta = idOf('Beta');
    controller.dispatch(LibrarySeriesRenameRequested(alpha));
    await _until(() => asked.length == 2 && !controller.model.busy);
    // Asked again with the series as it is now: Beta, which holds Alpha.
    expect(asked, ['Alpha', 'Beta']);
    expect(controller.model.error, isNull);
    final named = (await bridge.editions.seriesOf(
      (await bridge.editions.page(
        sources: [],
        seriesId: beta,
      )).editions.first.id,
    ))!;
    expect((named.id, named.name), (beta, 'North'));
  });

  test(
    'a name cleared on a series merged since returns to All books',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _namedSeries(data, directory, 'Alpha');
      await _namedSeries(data, directory, 'Beta');
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      String idOf(String name) =>
          controller.model.series.values.singleWhere((s) => s.name == name).id;
      final alpha = idOf('Alpha');
      final beta = idOf('Beta');
      await bridge.editions.renameSeries(
        await bridge.editions.seriesNaming(alpha),
        'North',
      );
      controller.dispatch(const LibraryRefreshed());
      await _until(
        () =>
            controller.model.series.values.any((s) => s.name == 'North') &&
            !controller.model.busy,
      );
      controller.dispatch(
        LibrarySeriesSelected(
          controller.model.series.values.singleWhere((s) => s.id == alpha),
        ),
      );
      await _until(
        () =>
            controller.model.activeSeries?.named == true &&
            !controller.model.busy,
      );
      final shown = controller.model.activeSeries!;
      // Alpha is merged into Beta behind the open page: the clear names a
      // series that is gone, so nothing is cleared and the page returns to
      // All books.
      await bridge.editions.aliasSeries(alpha, beta);
      controller.dispatch(LibrarySeriesNameCleared(shown));
      await _until(
        () => controller.model.activeSeries == null && !controller.model.busy,
      );
      expect(controller.model.error, isNull);
      final merged = (await bridge.editions.seriesOf(
        (await bridge.editions.page(
          sources: [],
          seriesId: beta,
        )).editions.first.id,
      ))!;
      expect((merged.id, merged.name, merged.named), (beta, 'Beta', false));
    },
  );

  final longName = List.filled(14, 'Collected Edition').join(' ');
  for (final (name, scale) in [('ナルト NARUTO Renamed', 1.0), (longName, 2.0)]) {
    testWidgets('a phone keeps a series name whole above its shelf '
        '(scale=$scale, ${name.length} characters)', (tester) async {
      // The Pixel 5a's width, where the name once broke inside a word.
      HarnessView(size: const Size(393, 851)).apply(tester);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importChapters(data, directory, 'Alpha', ['1', '2']);
        final editions = core.LibraryEditions(data.store);
        final page = await editions.page(sources: []);
        await editions.createSeries(name, [
          for (final f in (await editions.seriesFiles([
            for (final e in page.editions) e.id,
          ], sources: [])).values)
            ...f.keys,
        ]);
      });
      final bridge = ApplicationBridge(data);
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () => find.text(name).evaluate().isNotEmpty,
      );
      final actions = find.byKey(const ValueKey('library-series-actions'));
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      // The loading skeleton shows the actions too; measure only the
      // series' settled collection.
      Future<void> settle(LibraryCollectionState state) =>
          tester.runAsync(() async {
            for (var i = 0; i < 100; i++) {
              if (model().activeSeries != null &&
                  model().collectionState == state &&
                  !model().loading) {
                break;
              }
              await tester.pump(const Duration(milliseconds: 50));
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await tester.pump();
          });
      await tester.runAsync(() => tester.tap(find.text(name)));
      await settle(LibraryCollectionState.ready);
      expect(model().collectionState, LibraryCollectionState.ready);
      expect(actions, findsOneWidget);
      final title = find.text(name);
      expect(title, findsOneWidget);
      // The name opens the shelf's scroll view, below the back row, and
      // the shelf keeps its height however long the name is.
      final shelf = find.ancestor(
        of: title,
        matching: find.byType(CustomScrollView),
      );
      expect(shelf, findsOneWidget);
      expect(
        tester.getRect(title).top,
        greaterThanOrEqualTo(tester.getRect(find.text('All books')).bottom),
      );
      expect(tester.getRect(shelf).height, greaterThan(851 / 2));
      expect(tester.getRect(actions).right, lessThanOrEqualTo(393));
      if (scale == 1) {
        // Whole on one line (the style's line height is 26).
        expect(tester.getRect(title).height, lessThan(26 * 1.5));
        await captureHarnessArtifact(tester, 'series-header-phone-393');
        // Filtered to a format it has none of, the series keeps its name
        // above the notice.
        await tester.runAsync(() => tester.tap(find.text('PDF')));
        await settle(LibraryCollectionState.noMatches);
        expect(model().collectionState, LibraryCollectionState.noMatches);
        expect(actions, findsOneWidget);
        expect(title, findsOneWidget);
        expect(
          tester.getRect(title).top,
          greaterThanOrEqualTo(tester.getRect(find.text('All books')).bottom),
        );
        expect(
          tester.getSemantics(title),
          matchesSemantics(label: name, isHeader: true),
        );
        await captureHarnessArtifact(tester, 'series-header-phone-393-none');
      } else {
        await captureHarnessArtifact(tester, 'series-header-phone-393-200');
      }
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  test(
    'select mode groups, removes and merges books the reader chose',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importChapters(data, directory, 'Alpha', ['1', '2', '3', '4']);
      await _importChapters(data, directory, 'Beta', ['1']);
      final bridge = ApplicationBridge(data);
      final picks = <SeriesPick?>[];
      final requests = <SeriesPickerRequest>[];
      // A search the fake picker runs through the controller before it
      // picks, and the names the controller found for it.
      String? query;
      var found = <String>[];
      // The series the book menu offered to open, and whether to open it.
      core.SeriesSummary? offered;
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
        pickEdition: (edition, _, {series}) async {
          offered = series;
          return series == null
              ? null
              : const EditionChoice(EditionAction.openSeries);
        },
        pickSeries: (request) async {
          requests.add(request);
          if (query case final text?) {
            request.search(text);
            await _until(
              () =>
                  request.current()?.query == text &&
                  request.current()?.choices != null,
            );
            found = [for (final c in request.current()!.choices!) c.name];
            query = null;
          }
          return picks.removeAt(0);
        },
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      LibraryModel model() => controller.model;
      controller.dispatch(const LibraryStarted());
      await _until(() => model().loaded && !model().busy);
      final shelfIds = [for (final e in model().editions!) e.id];
      expect(shelfIds, hasLength(5));
      expect(model().series, isEmpty);

      // A long press chooses one book; Select through… then chooses every
      // book between it and the next one tapped, in shelf order, either way.
      controller.dispatch(LibrarySelectionStarted(shelfIds[3]));
      controller.dispatch(const LibrarySelectThroughRequested());
      controller.dispatch(LibrarySelectionToggled(shelfIds[1]));
      expect(model().selection, shelfIds.sublist(1, 4).toSet());
      expect(model().selectingThrough, isFalse);
      // A tap without Select through… toggles one book.
      controller.dispatch(LibrarySelectionToggled(shelfIds[1]));
      expect(model().selection, {shelfIds[2], shelfIds[3]});

      // A dismissed picker changes nothing and keeps the selection.
      picks.add(null);
      controller.dispatch(const LibrarySeriesAddRequested());
      await _until(() => !model().busy);
      expect(requests.single.books, 2);
      expect(model().selection, hasLength(2));

      // New series… names a series with the chosen books and ends select mode.
      picks.add((id: null, name: 'Mine'));
      controller.dispatch(const LibrarySeriesAddRequested());
      await _until(() => !model().busy && model().series.isNotEmpty);
      expect(model().selection, isNull);
      final mine = model().series.values.single;
      expect((mine.name, mine.memberCount, mine.accepted), ('Mine', 2, true));
      expect(model().seriesPicker, isNull);

      // In the series, Select all reaches every chapter, and Remove from series
      // returns one to All books.
      controller.dispatch(LibrarySeriesSelected(mine));
      await _until(() => model().activeSeries?.id == mine.id && !model().busy);
      controller.dispatch(const LibrarySelectionStarted());
      controller.dispatch(const LibrarySelectAllRequested());
      await _until(() => model().selection?.length == 2 && !model().busy);
      controller.dispatch(LibrarySeriesRemoveRequested([shelfIds[2]]));
      await _until(() => !model().busy && model().editions?.length == 1);
      expect(model().activeSeries?.id, mine.id);

      // The picker's search runs in the controller and finds Mine by name;
      // dismissing it closes the picker state.
      query = 'mi';
      picks.add(null);
      controller.dispatch(LibrarySeriesAddRequested([shelfIds[0]]));
      await _until(() => !model().busy && model().seriesPicker == null);
      expect(found, ['Mine']);

      // Merge into… folds Mine into another named series and returns to All
      // books, where the merged series no longer exists.
      controller.dispatch(const LibrarySeriesSelected(null));
      await _until(() => model().activeSeries == null && !model().busy);
      // A one-book series has no card: Mine gains a book back, and Other
      // starts with two.
      expect(model().series, isEmpty);
      picks.add((id: mine.id, name: null));
      controller.dispatch(LibrarySeriesAddRequested([shelfIds[4]]));
      await _until(() => !model().busy && model().series.length == 1);
      picks.add((id: null, name: 'Other'));
      controller.dispatch(
        LibrarySeriesAddRequested([shelfIds[0], shelfIds[1]]),
      );
      await _until(() => !model().busy && model().series.length == 2);
      final other = model().series.values.singleWhere((s) => s.name == 'Other');
      controller.dispatch(
        LibrarySeriesSelected(
          model().series.values.singleWhere((s) => s.name == 'Mine'),
        ),
      );
      await _until(() => model().activeSeries?.name == 'Mine' && !model().busy);
      query = '';
      picks.add((id: other.id, name: null));
      controller.dispatch(LibrarySeriesMergeRequested(model().activeSeries!));
      await _until(
        () =>
            model().activeSeries == null &&
            !model().busy &&
            model().series.length == 1,
      );
      expect(requests.last.merging, 'Mine');
      expect(found, isNot(contains('Mine')));
      final merged = model().series.values.single;
      expect((merged.name, merged.memberCount), ('Other', 4));
      expect(model().error, isNull);

      // Removing every chapter, chosen with Select all under a search that
      // matches the series' name, returns to All books.
      controller.dispatch(LibrarySeriesSelected(merged));
      await _until(
        () => model().activeSeries?.id == merged.id && !model().busy,
      );
      controller.dispatch(const LibraryQueryChanged('other'));
      await _until(() => !model().busy && model().editions?.length == 4);
      controller.dispatch(const LibrarySelectionStarted());
      controller.dispatch(const LibrarySelectAllRequested());
      await _until(() => model().selection?.length == 4 && !model().busy);
      controller.dispatch(const LibrarySeriesRemoveRequested());
      await _until(() => !model().busy && model().activeSeries == null);
      expect(model().series, isEmpty);
      expect(model().error, isNull);
      controller.dispatch(const LibraryQueryChanged(''));
      await _until(() => !model().busy && model().editions?.length == 5);

      // A book alone in a series has no card; its menu opens the series.
      picks.add((id: null, name: 'Lonely'));
      controller.dispatch(LibrarySeriesAddRequested([shelfIds[0]]));
      await _until(() => !model().busy && model().selection == null);
      expect(model().series, isEmpty);
      final lonely = model().editions!.singleWhere((e) => e.id == shelfIds[0]);
      controller.dispatch(LibraryEditionOpened(lonely, choose: true));
      await _until(() => !model().busy && model().activeSeries != null);
      expect(offered?.name, 'Lonely');
      expect(model().activeSeries?.name, 'Lonely');
      expect(model().editions?.map((e) => e.id), [shelfIds[0]]);
    },
  );

  test(
    'a picker open when the library closes still releases the bridge',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importChapters(data, directory, 'Alpha', ['1', '2']);
      final bridge = _InterleavingBridge(ApplicationBridge(data), () async {})
        ..armed = false;
      final picker = Completer<SeriesPick?>();
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
        pickSeries: (_) => picker.future,
      );
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final id = controller.model.editions!.first.id;
      // The picker's first search is still running when the library closes.
      controller.dispatch(LibrarySeriesAddRequested([id]));
      controller.dispose();
      picker.complete(null);
      await _until(() => bridge.disposed);
      await bridge.bridge.drain();
    },
  );

  test('books that change after they are chosen are refused', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _importChapters(data, directory, 'Alpha', ['1', '2']);
    final bridge = ApplicationBridge(data);
    var picked = 0;
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      pickSeries: (_) async {
        picked += 1;
        return (id: null, name: 'Mine');
      },
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    final edition = controller.model.editions!.first;
    // Cancelling while Add prepares opens no picker and changes nothing.
    controller.dispatch(LibrarySelectionStarted(edition.id));
    controller.dispatch(const LibrarySeriesAddRequested());
    controller.dispatch(const LibrarySelectionCancelled());
    await _until(() => !controller.model.busy);
    expect(picked, 0);
    expect(controller.model.error, isNull);
    // The chosen book leaves the library before the reader presses Add.
    controller.dispatch(LibrarySelectionStarted(edition.id));
    await data.library.remove(edition.files.single.book!.id);
    controller.dispatch(const LibrarySeriesAddRequested());
    await _until(() => !controller.model.busy);
    expect(
      controller.model.error,
      'These books changed while you were choosing. Select them again.',
    );
    expect(controller.model.series, isEmpty);
  });

  test(
    'operation cancel while the shelf\'s sources load stops an add',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importChapters(data, directory, 'Alpha', ['1']);
      await _importChapters(data, directory, 'Beta', ['1', '2']);
      final real = ApplicationBridge(data);
      final editions = real.editions;
      final beta = [
        for (final e in (await editions.page(sources: [])).editions)
          if (e.displayFile.name.startsWith('Beta')) e.id,
      ];
      await editions.createSeries('Mine', [
        for (final f in (await editions.seriesFiles(beta, sources: [])).values)
          ...f.keys,
      ]);
      final bridge = _FoldersTripBridge(real);
      late LibraryController controller;
      controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
        pickSeries: (_) async {
          // The reader cancels as the sources for the write are read.
          bridge.onFolders = () =>
              controller.dispatch(const LibraryOperationCancelled());
          return (id: controller.model.series.values.single.id, name: null);
        },
      );
      addTearDown(() async {
        controller.dispose();
        await real.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final alpha = controller.model.editions!.singleWhere(
        (e) => !controller.model.series.containsKey(e.id),
      );
      controller.dispatch(LibrarySeriesAddRequested([alpha.id]));
      await _until(() => bridge.tripped && !controller.model.busy);
      expect(controller.model.error, isNull);
      expect(await real.editions.seriesOf(alpha.id), isNull);
    },
  );

  test('operation cancel stops a series removal before it writes', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _importChapters(data, directory, 'Alpha', ['1', '2']);
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      pickSeries: (_) async => (id: null, name: 'Mine'),
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.dispatch(
      LibrarySeriesAddRequested([
        for (final e in controller.model.editions!) e.id,
      ]),
    );
    await _until(
      () => !controller.model.busy && controller.model.series.length == 1,
    );
    final mine = controller.model.series.values.single;
    controller.dispatch(LibrarySeriesSelected(mine));
    await _until(
      () => controller.model.activeSeries != null && !controller.model.busy,
    );
    final chapter = controller.model.editions!.first.id;
    controller.dispatch(LibrarySeriesRemoveRequested([chapter]));
    expect(controller.canCancel, isTrue);
    controller.dispatch(const LibraryOperationCancelled());
    await _until(() => !controller.model.busy);
    expect(controller.canCancel, isFalse);
    expect(controller.model.error, isNull);
    expect((await bridge.editions.seriesOf(chapter))?.memberCount, 2);
  });

  for (final (dark, width) in [(false, 1280.0), (true, 390.0)]) {
    testWidgets('Edit series shows each source and settles a conflict '
        '(dark=$dark, width=$width)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      if (width < 600) {
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      }
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importSeriesEpub(
          data,
          directory,
          'House',
          'Barset',
          '6',
          components: true,
          calibrePosition: '7',
          alsoIn: ('Classics', '12'),
        );
      });
      final bridge = ApplicationBridge(data);
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitFor(bool Function() ready) async {
        for (var i = 0; i < 40 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      Future<void> tap(Finder finder) async {
        await tester.runAsync(() async {
          await tester.tap(finder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        });
      }

      Future<void> settle() => tester.runAsync(() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            model().seriesLines.isNotEmpty,
      );
      final house = model().editions!.single;
      await tap(find.byKey(ValueKey('edition-read-as-${house.id}')));
      await _waitForPicker(tester);
      await tap(find.byKey(const ValueKey('edition-edit-series')));
      final barset = model().seriesLines[house.id]!.series.id;
      final card = find.byKey(ValueKey('series-edit-$barset'));
      await waitFor(() => card.evaluate().isNotEmpty);
      await settle();
      expect(find.text('Edit series'), findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text('Book 6 or 7')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('series-edit-conflict')),
        findsOneWidget,
      );
      expect(find.text('Book 12'), findsOneWidget);
      expect(find.text('Reject'), findsNWidgets(3));
      expect(find.text('Remove from series'), findsNWidgets(2));
      // Series names are headings; each action is an enabled button.
      expect(
        tester.getSemantics(
          find.descendant(of: card, matching: find.text('Barset')),
        ),
        isSemantics(label: 'Barset', isHeader: true),
      );
      final reject = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(
              'series-edit-reject-calibre-',
            ),
      );
      // A ShadButton's role sits on the node above its label's.
      var button = tester.getSemantics(
        find.descendant(of: reject, matching: find.text('Reject')),
      );
      while (!button.getSemanticsData().flagsCollection.isButton) {
        button = button.parent!;
      }
      expect(
        button.getSemanticsData().flagsCollection.isEnabled,
        ui.Tristate.isTrue,
      );
      expect(tester.takeException(), isNull);
      final theme = dark ? 'dark' : 'light';
      await captureHarnessArtifact(
        tester,
        'series-edit-$theme-${width.toInt()}',
      );
      await tap(reject);
      await waitFor(
        () => find
            .descendant(of: card, matching: find.text('Book 6'))
            .evaluate()
            .isNotEmpty,
      );
      expect(find.byKey(const ValueKey('series-edit-conflict')), findsNothing);
      // Rejecting Classics' one source takes the book out of it; its card
      // stays so the reader can restore it, with nothing left to remove.
      final classics = find.ancestor(
        of: find.text('Classics'),
        matching: find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('series-edit-'),
        ),
      );
      await tap(
        find.descendant(of: classics.first, matching: find.text('Reject')),
      );
      await waitFor(
        () => find
            .descendant(of: classics.first, matching: find.text('Restore'))
            .evaluate()
            .isNotEmpty,
      );
      await settle();
      expect(
        find.descendant(of: classics.first, matching: find.text('Book 12')),
        findsNothing,
      );
      expect(find.text('Restore'), findsNWidgets(2));
      expect(find.text('Remove from series'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'series-edit-rejected-$theme-${width.toInt()}',
      );
      await tap(find.byKey(const ValueKey('series-edit-done')));
      await waitFor(
        () =>
            find.byKey(const ValueKey('series-edit-done')).evaluate().isEmpty &&
            !model().busy &&
            model().seriesLines[house.id]?.position == '6',
      );
      expect(model().error, isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  for (final (dark, width) in [(false, 1280.0), (true, 390.0)]) {
    testWidgets('Edit series opens a series folded inside another '
        '(dark=$dark, width=$width)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      if (width < 600) {
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      }
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      // The phone reads at double text size: the card's actions stack.
      if (width < 600) {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      // Inner = {House, Towers} inside Barset = {House, Towers, Warden}: both
      // books fold into Barset, so Inner has no card of its own.
      await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importSeriesEpub(
          data,
          directory,
          'House',
          'Barset',
          '1',
          alsoIn: ('Inner', '1'),
        );
        await _importSeriesEpub(
          data,
          directory,
          'Towers',
          'Barset',
          '2',
          alsoIn: ('Inner', '2'),
        );
        await _importSeriesEpub(data, directory, 'Warden', 'Barset', '3');
      });
      final bridge = ApplicationBridge(data);
      LibraryCollection view() =>
          tester.widget<LibraryCollection>(find.byType(LibraryCollection));
      LibraryModel model() => view().model;
      Future<void> waitFor(bool Function() ready) async {
        for (var i = 0; i < 40 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      Future<void> tap(Finder finder) async {
        await tester.runAsync(() async {
          await tester.tap(finder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        });
      }

      Future<void> settle() => tester.runAsync(() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            model().loaded &&
            !model().busy &&
            model().series.isNotEmpty,
      );
      final folded = {for (final s in model().series.values) s.name};
      expect(folded, {'Barset'});
      await tester.runAsync(() async {
        view().openSeries!(model().series.values.first);
      });
      await waitFor(
        () =>
            model().activeSeries?.name == 'Barset' &&
            !model().busy &&
            model().editions?.length == 3,
      );
      final house = model().editions!.singleWhere(
        (e) => e.displayFile.title == 'House',
      );
      await tap(find.byKey(ValueKey('edition-read-as-${house.id}')));
      await _waitForPicker(tester);
      await tap(find.byKey(const ValueKey('edition-edit-series')));
      await waitFor(
        () => find
            .byKey(const ValueKey('series-edit-open'))
            .evaluate()
            .isNotEmpty,
      );
      await settle();
      // Barset's page is open, so only Inner offers to open.
      expect(find.byKey(const ValueKey('series-edit-here')), findsOneWidget);
      expect(find.byKey(const ValueKey('series-edit-open')), findsOneWidget);
      final inner = find.ancestor(
        of: find.text('Inner'),
        matching: find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('series-edit-'),
        ),
      );
      expect(
        find.descendant(
          of: inner.first,
          matching: find.byKey(const ValueKey('series-edit-open')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      final theme = dark ? 'dark' : 'light';
      await captureHarnessArtifact(
        tester,
        'series-edit-open-$theme-${width.toInt()}',
      );
      await tap(find.byKey(const ValueKey('series-edit-open')));
      await waitFor(
        () =>
            find.byKey(const ValueKey('series-edit-done')).evaluate().isEmpty &&
            model().activeSeries?.name == 'Inner' &&
            !model().busy &&
            model().editions?.length == 2,
      );
      expect(
        {for (final e in model().editions!) e.displayFile.title},
        {'House', 'Towers'},
      );
      expect(model().error, isNull);
      await settle();
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(
        tester,
        'series-edit-opened-$theme-${width.toInt()}',
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  for (final (dark, width) in [(false, 1280.0), (true, 390.0)]) {
    testWidgets('Edit series shows a source naming a series the book left '
        '(dark=$dark, width=$width)', (tester) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      if (width < 600) {
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      }
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final bridge = ApplicationBridge(data);
      final barset = (await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        await _importSeriesEpub(data, directory, 'House', 'Barset', '6');
        await _importSeriesEpub(data, directory, 'Towers', 'Barset', '2');
        await _importSeriesEpub(data, directory, 'Wall', 'Barset', '3');
        await core.LibrarySettingsStore(data.store).saveGroupSeries(false);
        final page = await bridge.editions.page(sources: []);
        final barset = (await bridge.editions.seriesChoices()).single.id;
        // The reader took House out; calibre still names Barset for it.
        await bridge.editions.removeFromSeries(
          barset,
          core
              .seriesFilesOf(
                page.editions.singleWhere(
                  (e) => e.displayFile.title == 'House',
                ),
                page.listings,
              )
              .keys,
        );
        return barset;
      }))!;
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            (model().editions?.length ?? 0) == 3,
      );
      final house = model().editions!.singleWhere(
        (e) => e.displayFile.title == 'House',
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(ValueKey('edition-read-as-${house.id}')));
        await tester.pump();
      });
      await _waitForPicker(tester);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('edition-edit-series')));
        await tester.pump();
      });
      // Loaded: a card, or the line that says the book is in none.
      final loaded = find.byWidgetPredicate(
        (w) =>
            (w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith(
                  'series-edit-[',
                )) ||
            (w is Text && w.data == "This book isn't in a series."),
      );
      for (var i = 0; i < 80 && loaded.evaluate().isEmpty; i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
      }
      await tester.runAsync(() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      final theme = dark ? 'dark' : 'light';
      await captureHarnessArtifact(
        tester,
        'series-edit-outside-$theme-${width.toInt()}',
      );
      final card = find.byKey(ValueKey('series-edit-$barset'));
      expect(card, findsOneWidget);
      expect(find.text("This book isn't in a series."), findsNothing);
      expect(
        find.descendant(
          of: card,
          matching: find.text("This book isn't in this series."),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining('calibre metadata'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Reject')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Remove from series')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  testWidgets('Edit series shows a position a split keeps, and rejects a '
      'source the split holds without changing it', (tester) async {
    HarnessView(size: const Size(1280, 900)).apply(tester);
    final bridge = ApplicationBridge(data);
    final one = (await tester.runAsync(() async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importSeriesEpub(
        data,
        directory,
        'House',
        'Barset',
        '6',
        components: true,
        calibrePosition: '7',
      );
      await _importSeriesEpub(data, directory, 'Towers', 'Barset', '2');
      await core.LibrarySettingsStore(data.store).saveGroupSeries(false);
      final page = await bridge.editions.page(sources: []);
      List<String> key(String title) => core
          .seriesFilesOf(
            page.editions.singleWhere((e) => e.displayFile.title == title),
            page.listings,
          )
          .keys;
      final barset = (await bridge.editions.seriesChoices()).single.id;
      final [one, _] = await bridge.editions.splitSeries(barset, [
        (name: 'One', files: key('House')),
        (name: 'Two', files: key('Towers')),
      ]);
      return one;
    }))!;
    LibraryModel model() =>
        tester.widget<LibraryCollection>(find.byType(LibraryCollection)).model;
    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => bridge),
      ready: () =>
          find.byType(LibraryCollection).evaluate().isNotEmpty &&
          (model().editions?.length ?? 0) == 2,
    );
    final house = model().editions!.singleWhere(
      (e) => e.displayFile.title == 'House',
    );
    await tester.runAsync(() async {
      await tester.tap(find.byKey(ValueKey('edition-read-as-${house.id}')));
      await tester.pump();
    });
    await _waitForPicker(tester);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('edition-edit-series')));
      await tester.pump();
    });
    final card = find.byKey(ValueKey('series-edit-$one'));
    for (var i = 0; i < 40 && card.evaluate().isEmpty; i++) {
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
    }
    await tester.runAsync(() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    });
    expect(
      find.descendant(of: card, matching: find.text('Book 6 or 7')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('series-edit-kept')), findsOneWidget);
    expect(find.byKey(const ValueKey('series-edit-conflict')), findsNothing);
    // Both sources show, and either can be rejected though the split holds
    // them.
    expect(
      find.descendant(
        of: card,
        matching: find.textContaining(RegExp('^(EPUB 3|calibre) metadata')),
      ),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: card, matching: find.text('Reject')),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: card, matching: find.text('Remove from series')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await captureHarnessArtifact(tester, 'series-edit-kept-light-1280');
    // Rejecting calibre's 7 leaves the split's 6 or 7 until it is cleared.
    final calibre = find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(
              'series-edit-reject-calibre-',
            ),
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(calibre);
      await tester.pump();
    });
    final restore = find.descendant(of: card, matching: find.text('Restore'));
    for (var i = 0; i < 80 && restore.evaluate().isEmpty; i++) {
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
    }
    await tester.runAsync(() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    });
    expect(restore, findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text('Book 6 or 7')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('series-edit-kept')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await captureHarnessArtifact(
      tester,
      'series-edit-kept-rejected-light-1280',
    );
    // Once the split is cleared, the rejection counts: House is Book 6.
    final cleared = await tester.runAsync(() async {
      await bridge.editions.clearSeriesSplit(one);
      final barset = (await bridge.editions.seriesChoices()).single.id;
      final page = await bridge.editions.page(sources: [], seriesId: barset);
      return {
        for (final e in page.editions)
          e.displayFile.title: page.chapterPositions[e.id],
      };
    });
    expect(cleared, {
      'Towers': ['2'],
      'House': ['6'],
    });
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await bridge.drain();
      await data.close();
      dataClosed = true;
    });
  });

  for (final dark in [false, true]) {
    testWidgets('Edit genres corrects a book over its sources, and Hide 18+ '
        'follows the correction (dark=$dark)', (tester) async {
      HarnessView(size: Size(dark ? 390 : 1280, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final suffix = dark ? 'dark-390' : 'light-1280';
      // Genres map through the bundled taxonomy, as the application opens
      // its core.
      await tester.runAsync(() async {
        await data.close();
        data = await ShosaiCore.open(
          directory.path,
          pdfEngine: _UnusedPdf(),
          genreAliases: core.GenreAliasTable.parse(
            File('assets/genres/aliases.json').readAsStringSync(),
            File('assets/genres/taxonomy.json').readAsStringSync(),
          ),
        );
      });
      final bridge = ApplicationBridge(data);
      final hash = (await tester.runAsync(() async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final archive = Archive();
        for (final file
            in ZipDecoder()
                .decodeBytes(File('fixtures/sample.epub').readAsBytesSync())
                .files) {
          archive.addFile(
            file.name == 'OEBPS/content.opf'
                ? ArchiveFile.string(
                    file.name,
                    utf8
                        .decode(file.content)
                        .replaceFirst('Sample Book', 'House')
                        .replaceFirst(
                          '<meta name="cover"',
                          '<dc:subject>Mystery</dc:subject>'
                              '<dc:subject>Young adult</dc:subject>'
                              '<meta name="cover"',
                        ),
                  )
                : file,
          );
        }
        final epub = File('${directory.path}/House.epub')
          ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
        final imported = await data.library.importFile(
          epub.path,
          managed: false,
        );
        expect(imported.error, isNull);
        // The catalog says only what form it is.
        await data.library.refreshCatalogWorks(
          (books) async => [
            for (final _ in books)
              (
                genres: (
                  bookId: 'gutenberg:1',
                  ids: ['novel'],
                  kinds: ['form'],
                  primary: null,
                ),
                series: null,
              ),
          ],
        );
        await core.LibrarySettingsStore(data.store).saveHideAdult(true);
        return imported.book!.contentHash;
      }))!;
      LibraryModel model() => tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      Future<void> waitFor(bool Function() ready) async {
        for (var i = 0; i < 60 && !ready(); i++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          });
        }
        expect(ready(), isTrue);
      }

      Future<void> tap(Finder finder) async {
        await tester.runAsync(() async {
          await tester.ensureVisible(finder);
          await tester.pump();
          await tester.tap(finder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        });
      }

      Future<void> settle() => tester.runAsync(() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => bridge),
        ready: () =>
            find.byType(LibraryCollection).evaluate().isNotEmpty &&
            (model().editions?.length ?? 0) == 1,
      );
      final house = model().editions!.single;
      await tap(find.byKey(ValueKey('edition-read-as-${house.id}')));
      await _waitForPicker(tester);
      await settle();
      expect(find.byKey(const ValueKey('edition-edit-genres')), findsOneWidget);
      await captureHarnessArtifact(tester, 'genre-edit-menu-$suffix');
      await tap(find.byKey(const ValueKey('edition-edit-genres')));
      await waitFor(
        () =>
            find.byKey(const ValueKey('genre-edit-save')).evaluate().isNotEmpty,
      );
      await settle();
      String source(String kind) => tester
          .widget<Text>(find.byKey(ValueKey('genre-edit-$kind-source')))
          .data!;
      bool chosen(String id) => tester
          .widget<FilterChip>(find.byKey(ValueKey('genre-edit-$id')))
          .selected;
      // Each kind shows the source that stands for it.
      expect(source('genre'), 'From the file');
      expect(source('audience'), 'From the file');
      expect(source('form'), 'From the catalog');
      expect(
        [chosen('mystery'), chosen('young_adult'), chosen('novel')],
        [true, true, true],
      );
      expect(find.text('Use source metadata'), findsNothing);
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(tester, 'genre-edit-sources-$suffix');

      await tap(find.byKey(const ValueKey('genre-edit-humor')));
      await tap(find.byKey(const ValueKey('genre-edit-young_adult')));
      await tap(find.byKey(const ValueKey('genre-edit-adult')));
      expect(source('genre'), 'Set by you');
      expect(source('audience'), 'Set by you');
      expect(source('form'), 'From the catalog');
      expect(find.text('Use source metadata'), findsNWidgets(2));
      // The first genre chosen stays the primary one.
      expect(
        find.bySemanticsLabel('Mystery & detective, Primary'),
        findsOneWidget,
      );
      await tester.runAsync(() async {
        await tester.ensureVisible(
          find.byKey(const ValueKey('genre-edit-genre')),
        );
        await tester.pump();
      });
      await settle();
      expect(tester.takeException(), isNull);
      await captureHarnessArtifact(tester, 'genre-edit-corrected-$suffix');
      await tester.runAsync(() async {
        await tester.ensureVisible(
          find.byKey(const ValueKey('genre-edit-form')),
        );
        await tester.pump();
      });
      await settle();
      await captureHarnessArtifact(
        tester,
        'genre-edit-corrected-audience-$suffix',
      );

      // Using the source metadata again leaves the form as it was.
      await tap(find.byKey(const ValueKey('genre-edit-form')));
      await tap(find.byKey(const ValueKey('genre-edit-comic')));
      expect(source('form'), 'Set by you');
      await tap(find.byKey(const ValueKey('genre-edit-form-use-source')));
      expect(source('form'), 'From the catalog');
      expect(chosen('novel'), isTrue);

      await tap(find.byKey(const ValueKey('genre-edit-save')));
      // The book is now 18+ by the reader's word, so Hide 18+ takes it off
      // the shelf.
      await waitFor(() => model().editions?.isEmpty ?? false);
      final genres = (await tester.runAsync(
        () => data.library.bookGenres(hash),
      ))!;
      expect(genres.corrections, {
        'genre': ['mystery', 'humor'],
        'audience': ['adult'],
      });
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await bridge.drain();
        await data.close();
        dataClosed = true;
      });
    });
  }

  testWidgets('Edit genres says where a book\'s files disagree, and saves a '
      'change to every file', (tester) async {
    HarnessView(size: const Size(1280, 900)).apply(tester);
    await tester.runAsync(() async {
      await data.close();
      data = await ShosaiCore.open(
        directory.path,
        pdfEngine: _UnusedPdf(),
        genreAliases: core.GenreAliasTable.parse(
          File('assets/genres/aliases.json').readAsStringSync(),
          File('assets/genres/taxonomy.json').readAsStringSync(),
        ),
      );
    });
    final bridge = ApplicationBridge(data);
    final hashes = (await tester.runAsync(() async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      final hashes = <String>[];
      for (final (name, subjects) in [
        (
          'House',
          '<dc:subject>Mystery</dc:subject>'
              '<dc:subject>Young adult</dc:subject>',
        ),
        ('House copy', '<dc:subject>Mystery</dc:subject>'),
      ]) {
        final archive = Archive();
        for (final file
            in ZipDecoder()
                .decodeBytes(File('fixtures/sample.epub').readAsBytesSync())
                .files) {
          archive.addFile(
            file.name == 'OEBPS/content.opf'
                ? ArchiveFile.string(
                    file.name,
                    utf8
                        .decode(file.content)
                        .replaceFirst('Sample Book', 'House')
                        .replaceFirst(
                          '<meta name="cover"',
                          '$subjects<meta name="cover"',
                        ),
                  )
                : file,
          );
        }
        final epub = File('${directory.path}/$name.epub')
          ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
        final imported = await data.library.importFile(
          epub.path,
          managed: false,
        );
        expect(imported.error, isNull);
        hashes.add(imported.book!.contentHash);
      }
      // One file's genre is corrected to the values the other's file
      // gives: the same values from different sources still disagree.
      await data.library.setGenreCorrection(hashes.first, 'genre', ['mystery']);
      return hashes;
    }))!;
    LibraryModel model() =>
        tester.widget<LibraryCollection>(find.byType(LibraryCollection)).model;
    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 60 && !ready(); i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
      }
      expect(ready(), isTrue);
    }

    Future<void> tap(Finder finder) async {
      await tester.runAsync(() async {
        await tester.ensureVisible(finder);
        await tester.pump();
        await tester.tap(finder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      });
    }

    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => bridge),
      ready: () =>
          find.byType(LibraryCollection).evaluate().isNotEmpty &&
          (model().editions?.length ?? 0) == 1,
    );
    final house = model().editions!.single;
    expect(house.files, hasLength(2));
    await tap(find.byKey(ValueKey('edition-read-as-${house.id}')));
    await _waitForPicker(tester);
    await tap(find.byKey(const ValueKey('edition-edit-genres')));
    await waitFor(
      () => find.byKey(const ValueKey('genre-edit-save')).evaluate().isNotEmpty,
    );
    String source(String kind) => tester
        .widget<Text>(find.byKey(ValueKey('genre-edit-$kind-source')))
        .data!;
    expect(source('genre'), 'Varies by file');
    expect(source('audience'), 'Varies by file');
    // Files that disagree name no primary.
    expect(find.bySemanticsLabel(RegExp('Primary')), findsNothing);
    await tester.runAsync(() async {
      await tester.ensureVisible(
        find.byKey(const ValueKey('genre-edit-audience')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    });
    await captureHarnessArtifact(tester, 'genre-edit-mixed-light-1280');
    await tap(find.byKey(const ValueKey('genre-edit-children')));
    expect(source('audience'), 'Set by you');
    await tap(find.byKey(const ValueKey('genre-edit-save')));
    await waitFor(
      () => find.byKey(const ValueKey('genre-edit-save')).evaluate().isEmpty,
    );
    Future<List<core.BookGenres>> stored() async => (await tester.runAsync(
      () => Future.wait([
        for (final hash in hashes) data.library.bookGenres(hash),
      ]),
    ))!;
    var genres = await stored();
    for (
      var i = 0;
      i < 40 && !genres.first.corrections.containsKey('audience');
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      genres = await stored();
    }
    // Both files take the same audience in one write; the genre the reader
    // left alone stays as each file had it.
    final [first, second] = genres;
    expect(first.corrections.keys, unorderedEquals(['genre', 'audience']));
    expect(first.corrections['genre'], ['mystery']);
    expect(first.corrections['audience'], contains('children'));
    expect(second.corrections, {'audience': first.corrections['audience']});
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await bridge.drain();
      await data.close();
      dataClosed = true;
    });
  });

  test('Edit series rejects, restores and removes, then reloads the shelf '
      'or goes on to Add to series', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _importSeriesEpub(
      data,
      directory,
      'House',
      'Barset',
      '6',
      components: true,
      calibrePosition: '7',
    );
    await _importSeriesEpub(data, directory, 'Towers', 'Barset', '2');
    final bridge = ApplicationBridge(data);
    late LibraryController controller;
    // What the reader does in the open dialog.
    late Future<SeriesEditOutcome> Function(SeriesEditRequest request) act;
    var picks = 0;
    controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      pickEdition: (_, _, {series}) async =>
          const EditionChoice(EditionAction.editSeries),
      pickSeries: (_) async {
        picks += 1;
        return (id: null, name: 'Mine');
      },
      seriesEditor: (request) => act(request),
      nameSeries: (_) async => 'Other name',
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    Future<SeriesEditState> settled(SeriesEditRequest request) async {
      await _until(() {
        final state = request.current();
        return state?.lines != null && !state!.working;
      });
      expect(request.current()!.error, isNull);
      return request.current()!;
    }

    String positions(SeriesEditState state) => [
      for (final line in state.lines!)
        '${line.series.name} ${line.positions.map((p) => p.value).join(' | ')}',
    ].join('; ');
    core.SeriesAssertion calibre(SeriesEditState state) => state.assertions
        .singleWhere((a) => a.source == core.SeriesSource.calibre);
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    // Each book on its own card, with the series line the dialog corrects.
    controller.dispatch(const LibraryGroupSeriesChanged(false));
    await _until(
      () => !controller.model.busy && controller.model.editions?.length == 2,
    );
    core.BookEdition house() => controller.model.editions!.singleWhere(
      (e) => e.displayFile.title == 'House',
    );
    Future<void> edit() async {
      controller.dispatch(LibraryEditionOpened(house(), choose: true));
      await _until(
        () =>
            !controller.model.busy &&
            controller.model.seriesEdit == null &&
            controller.model.seriesPicker == null &&
            !controller.model.loading,
      );
      expect(controller.model.error, isNull);
    }

    String? line() {
      final line = controller.model.seriesLines[house().id];
      return line == null ? null : '${line.series.name} ${line.position}';
    }

    expect(line(), 'Barset null');

    // Rejecting calibre settles the conflict on EPUB 3's position; restoring
    // it brings the conflict back.
    act = (request) async {
      expect(request.title, 'House');
      var state = await settled(request);
      expect(positions(state), 'Barset 6 | 7');
      expect(
        state.assertions.map((a) => (a.source, a.position, a.rejected)),
        unorderedEquals([
          (core.SeriesSource.epub3, '6', false),
          (core.SeriesSource.calibre, '7', false),
        ]),
      );
      request.toggle(calibre(state));
      state = await settled(request);
      expect(positions(state), 'Barset 6');
      expect(calibre(state).rejected, isTrue);
      request.toggle(calibre(state));
      state = await settled(request);
      expect(positions(state), 'Barset 6 | 7');
      return SeriesEditOutcome.done;
    };
    await edit();

    // A reject that fails after the dialog closed is reported on the shelf.
    await data.store.transaction(
      (db) => db.execute('''CREATE TRIGGER refuse_rejection
        BEFORE INSERT ON series_rejections
        BEGIN SELECT RAISE(ABORT, 'refused'); END'''),
    );
    act = (request) async {
      request.toggle(calibre(await settled(request)));
      return SeriesEditOutcome.done;
    };
    controller.dispatch(LibraryEditionOpened(house(), choose: true));
    await _until(
      () =>
          !controller.model.busy &&
          controller.model.seriesEdit == null &&
          controller.model.error != null,
    );
    expect(controller.model.failure, LibraryFailure.series);
    expect(line(), 'Barset null');
    await data.store.transaction(
      (db) => db.execute('DROP TRIGGER refuse_rejection'),
    );
    // The alert's Retry clears it, with nothing to repeat.
    controller.dispatch(const LibraryRetryRequested());
    await _until(
      () => !controller.model.busy && controller.model.error == null,
    );

    // Nor does it repeat an earlier failed decision, such as a rename.
    await data.store.transaction(
      (db) => db.execute('''CREATE TRIGGER refuse_name
        BEFORE INSERT ON series_given_names
        BEGIN SELECT RAISE(ABORT, 'refused'); END'''),
    );
    final barset = (await bridge.editions.seriesOf(house().id))!;
    controller.dispatch(LibrarySeriesRenameRequested(barset));
    await _until(
      () => !controller.model.busy && controller.model.error != null,
    );
    await data.store.transaction(
      (db) => db.execute('''CREATE TRIGGER refuse_rejection
        BEFORE INSERT ON series_rejections
        BEGIN SELECT RAISE(ABORT, 'refused'); END'''),
    );
    var closed = false;
    act = (request) async {
      request.toggle(calibre(await settled(request)));
      closed = true;
      return SeriesEditOutcome.done;
    };
    controller.dispatch(LibraryEditionOpened(house(), choose: true));
    await _until(
      () =>
          closed &&
          !controller.model.busy &&
          controller.model.seriesEdit == null,
    );
    await data.store.transaction((db) {
      db.execute('DROP TRIGGER refuse_name');
      db.execute('DROP TRIGGER refuse_rejection');
    });
    controller.dispatch(const LibraryRetryRequested());
    await _until(
      () => !controller.model.busy && controller.model.error == null,
    );
    expect((await bridge.editions.seriesOf(house().id))?.name, 'Barset');
    expect(line(), 'Barset null');

    // Closing at once after a reject still reloads the shelf with it.
    act = (request) async {
      request.toggle(calibre(await settled(request)));
      return SeriesEditOutcome.done;
    };
    await edit();
    await _until(() => line() == 'Barset 6');

    // A cancel after a correction landed still reloads the shelf, and turns
    // away corrections made after it.
    act = (request) async {
      request.toggle(calibre(await settled(request)));
      final state = await settled(request);
      controller.dispatch(const LibraryOperationCancelled());
      request.toggle(calibre(state));
      expect(request.current()!.working, isFalse);
      return SeriesEditOutcome.done;
    };
    await edit();
    // Accepted, the late reject would have settled the shelf on Book 6.
    await _until(() => line() == 'Barset null');

    // Removal leaves the book in no series.
    act = (request) async {
      request.remove((await settled(request)).lines!.single.series.id);
      expect(positions(await settled(request)), '');
      return SeriesEditOutcome.done;
    };
    await edit();
    await _until(() => line() == null);

    // After a correction, Add to another series still opens the picker.
    act = (request) async {
      final epub3 = (await settled(request)).assertions
          .firstWhere((a) => a.source == core.SeriesSource.epub3);
      request.toggle(epub3);
      await settled(request);
      // A refresh loading meanwhile holds the shelf; Add waits for it.
      controller.dispatch(const LibraryRefreshed());
      return SeriesEditOutcome.addToAnother;
    };
    await edit();
    expect(picks, 1);
    await _until(() => line() == 'Mine null');
  });

  for (final (remove, alone) in [(false, false), (true, false), (true, true)]) {
    test('Open series in Edit series survives a refresh as it closes '
        '(remove=$remove, alone=$alone)', () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await _importSeriesEpub(
        data,
        directory,
        'House',
        'Barset',
        '1',
        alsoIn: ('Inner', '1'),
      );
      // Alone, House is Barset's only book, which removing it empties.
      if (alone) {
        await _importSeriesEpub(data, directory, 'Towers', 'Inner', '2');
      } else {
        await _importSeriesEpub(
          data,
          directory,
          'Towers',
          'Barset',
          '2',
          alsoIn: ('Inner', '2'),
        );
        await _importSeriesEpub(data, directory, 'Warden', 'Barset', '3');
      }
      final bridge = ApplicationBridge(data);
      late LibraryController controller;
      controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
        pickEdition: (_, _, {series}) async =>
            const EditionChoice(EditionAction.editSeries),
        seriesEditor: (request) async {
          await _until(() {
            final state = request.current();
            return state?.lines != null && !state!.working;
          });
          core.SeriesSummary named(String name) => request
              .current()!
              .lines!
              .singleWhere((l) => l.series.name == name)
              .series;
          expect(request.here, named('Barset').id);
          if (remove) {
            request.remove(named('Barset').id);
            await _until(() {
              final state = request.current()!;
              return !state.working && state.lines!.length == 1;
            });
          }
          request.open(named('Inner'));
          // A refresh holds the shelf as the dialog closes.
          controller.dispatch(const LibraryRefreshed());
          return SeriesEditOutcome.openSeries;
        },
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final barset = (await bridge.editions.seriesChoices()).singleWhere(
        (s) => s.name == 'Barset',
      );
      controller.dispatch(
        LibrarySeriesSelected(
          core.SeriesSummary(barset.id, barset.name, 0, barset.memberCount, 0),
        ),
      );
      await _until(
        () =>
            controller.model.activeSeries?.name == 'Barset' &&
            !controller.model.busy &&
            controller.model.editions?.length == (alone ? 1 : 3),
      );
      final house = controller.model.editions!.singleWhere(
        (e) => e.displayFile.title == 'House',
      );
      controller.dispatch(LibraryEditionOpened(house, choose: true));
      await _until(
        () =>
            controller.model.activeSeries?.name == 'Inner' &&
            !controller.model.busy &&
            !controller.model.loading &&
            controller.model.seriesEdit == null,
      );
      await bridge.drain();
      expect(controller.model.activeSeries?.name, 'Inner');
      expect(
        {for (final e in controller.model.editions!) e.displayFile.title},
        {'House', 'Towers'},
      );
      expect(controller.model.error, isNull);
      if (remove) {
        final left = (await bridge.editions.seriesChoices()).where(
          (s) => s.name == 'Barset',
        );
        expect(left.map((s) => s.memberCount), alone ? isEmpty : [2]);
      }
    });
  }

  for (final grouped in [false, true]) {
    test('Edit series opens a series that has no card from All books '
        '(grouped=$grouped)', () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      // Inner = {House, Towers} inside Barset = {House, Towers, Warden}:
      // Inner never has a card of its own.
      await _importSeriesEpub(
        data,
        directory,
        'House',
        'Barset',
        '1',
        alsoIn: ('Inner', '1'),
      );
      await _importSeriesEpub(
        data,
        directory,
        'Towers',
        'Barset',
        '2',
        alsoIn: ('Inner', '2'),
      );
      await _importSeriesEpub(data, directory, 'Warden', 'Barset', '3');
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
        pickEdition: (_, _, {series}) async =>
            const EditionChoice(EditionAction.editSeries),
        seriesEditor: (request) async {
          await _until(() {
            final state = request.current();
            return state?.lines != null && !state!.working;
          });
          // All books is no series' page.
          expect(request.here, isNull);
          request.open(
            request
                .current()!
                .lines!
                .singleWhere((l) => l.series.name == 'Inner')
                .series,
          );
          return SeriesEditOutcome.openSeries;
        },
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      // Grouping off, or a filter with grouping on: each book on its own card.
      if (grouped) {
        controller.dispatch(const LibraryQueryChanged('House'));
      } else {
        controller.dispatch(const LibraryGroupSeriesChanged(false));
      }
      await _until(
        () =>
            !controller.model.busy &&
            !controller.model.loading &&
            controller.model.series.isEmpty &&
            controller.model.editions?.length == (grouped ? 1 : 3),
      );
      expect(controller.model.activeSeries, isNull);
      final house = controller.model.editions!.singleWhere(
        (e) => e.displayFile.title == 'House',
      );
      controller.dispatch(LibraryEditionOpened(house, choose: true));
      await _until(
        () =>
            controller.model.activeSeries?.name == 'Inner' &&
            !controller.model.busy &&
            !controller.model.loading &&
            controller.model.seriesEdit == null,
      );
      await bridge.drain();
      expect(controller.model.activeSeries?.name, 'Inner');
      // A filter carries onto the series page.
      expect({
        for (final e in controller.model.editions!) e.displayFile.title,
      }, grouped ? {'House'} : {'House', 'Towers'});
      if (grouped) expect(controller.model.query, 'House');
      expect(controller.model.error, isNull);
    });
  }

  test('a book menu choice is refused after a rescan replaces it', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    final provider = _BareProvider();
    final folders = LibraryFolders(
      core.Preferences(data.store),
      data.library,
      data.locations,
      data.snapshots.newPath,
      data.fileCache,
      providers: [provider],
    );
    await folders.add(LibraryConnection('bare', 'Bare', 'bare', const {}));
    final real = ApplicationBridge(data);
    final held = Completer<EditionChoice?>();
    var picked = false;
    final controller = LibraryController(
      bridge: _InterleavingBridge(real, () async {}, folderOverride: folders),
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      pickEdition: (_, _, {series}) {
        picked = true;
        return held.future;
      },
      pickSeries: (_) async => (id: null, name: 'Mine'),
    );
    addTearDown(() async {
      if (!held.isCompleted) held.complete(null);
      controller.dispose();
      await real.drain();
      await folders.close();
    });
    controller.dispatch(const LibraryStarted());
    await _until(
      () =>
          controller.model.loaded &&
          !controller.model.busy &&
          (controller.model.editions?.isNotEmpty ?? false),
    );
    final edition = controller.model.editions!.single;
    controller.dispatch(LibraryEditionOpened(edition, choose: true));
    await _until(() => picked);
    // Other bytes of the same size at its place, and a shelf reload that
    // shows them, while the book menu is open.
    provider.location
      ..name = 'Replacement.cbz'
      ..bytes = [7, 8];
    await folders.discoverLocations(refresh: true);
    controller.dispatch(const LibraryRefreshed());
    await _until(
      () =>
          !controller.model.loading &&
          controller.model.editions?.singleOrNull?.displayFile.title ==
              'Replacement',
    );
    held.complete(const EditionChoice(EditionAction.addToSeries));
    await _until(
      () => !controller.model.busy && controller.model.error != null,
    );
    expect(
      controller.model.error,
      'These books changed while you were choosing. Select them again.',
    );
    expect(await real.editions.seriesChoices(), isEmpty);
  });

  test('books that change while the picker is open are refused', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _importChapters(data, directory, 'Alpha', ['1', '2']);
    final bridge = ApplicationBridge(data);
    final picker = Completer<SeriesPick?>();
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
      pickSeries: (_) => picker.future,
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    final edition = controller.model.editions!.first;
    controller.dispatch(LibrarySeriesAddRequested([edition.id]));
    await _until(() => controller.model.seriesPicker != null);
    // The chosen book leaves the library before the reader picks.
    await data.library.remove(edition.files.single.book!.id);
    picker.complete((id: null, name: 'Mine'));
    await _until(() => !controller.model.busy);
    expect(
      controller.model.error,
      'These books changed while you were choosing. Select them again.',
    );
    expect(controller.model.series, isEmpty);
    // A file that could not be read is named, not a generic failure.
    expect(
      localizedErrorText(
        const SeriesFileUnreadable('Chapter 1.cbz'),
        AppLocalizationsEn(),
      ),
      contains('Chapter 1.cbz'),
    );
  });

  test('search discovers embedded titles beyond unvisited pages', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    final source = Directory('${directory.path}/source')..createSync();
    for (var i = 0; i < 120; i++) {
      File('${source.path}/A ${i.toString().padLeft(3, '0')}.cbz')
          .writeAsBytesSync([]);
    }
    File('packages/shosai_core/test/fixtures/sample.epub')
        .copySync('${source.path}/Z ISBN.epub');
    await data.folders.add(
      LibraryConnection('test', 'Test', 'folder', {
        'kind': 'path',
        'grant': source.path,
      }),
    );
    final bridge = ApplicationBridge(data);
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    controller.dispatch(const LibraryQueryChanged('Sample Book'));
    await _until(
      () =>
          !controller.model.busy &&
          controller.model.editions?.singleOrNull?.displayFile.title ==
              'Sample Book',
    );
    expect(controller.model.sourceFiles, hasLength(1));
    expect(controller.model.hasMore, isFalse);
  });

  for (final offline in [false, true]) {
    test(
      offline
          ? 'background batches retry a retained failure only after refresh or replacement'
          : 'dismissing Add resumes an interrupted preview sweep',
      () async {
        await data.store.transaction((db) => db.execute('DELETE FROM books'));
        final source = Directory('${directory.path}/source')..createSync();
        for (var i = 0; i < 201; i++) {
          File('${source.path}/Item ${i.toString().padLeft(3, '0')}.epub')
              .writeAsBytesSync([0]);
        }
        final previewer = _GatedPreviewer()..offline = offline;
        final folders = LibraryFolders(
          core.Preferences(data.store),
          data.library,
          data.locations,
          data.snapshots.newPath,
          data.fileCache,
          previewers: {core.BookFormat.epub: previewer},
        );
        await folders.add(
          LibraryConnection('test', 'Test', 'folder', {
            'kind': 'path',
            'grant': source.path,
          }),
        );
        final real = ApplicationBridge(data);
        final picked = Completer<void>();
        final controller = LibraryController(
          bridge: _InterleavingBridge(
            real,
            () async {},
            folderOverride: folders,
          ),
          confirmRemoval: (_) async => false,
          pickImport: () async {
            await picked.future;
            return null;
          },
          openBook: (_) async {},
          drainReaderSaves: (_) async {},
        );
        addTearDown(() async {
          if (!previewer.gate.isCompleted) previewer.gate.complete();
          if (!picked.isCompleted) picked.complete();
          controller.dispose();
          await real.drain();
          await folders.close();
        });
        Future<void> previews(int count) async {
          for (var i = 0; i < 300; i++) {
            if ((await data.locations.previews()).length == count) return;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(await data.locations.previews(), hasLength(count));
        }

        controller.dispatch(const LibraryStarted());
        await _until(
          () =>
              controller.model.loaded &&
              !controller.model.busy &&
              previewer.calls.isNotEmpty,
        );
        if (!offline) {
          controller.dispatch(const LibraryImportRequested());
          expect(controller.model.busy, isTrue);
        }
        previewer.gate.complete();
        if (!offline) {
          await _until(
            () => controller.model.sourceFiles.every((f) => f.preview != null),
          );
          // Let the finished preview effect encounter the still-open picker.
          await Future<void>.delayed(Duration.zero);
          picked.complete();
          await previews(201);
        } else {
          await previews(200);
          await _until(() => !controller.model.busy);
          expect(previewer.calls['Item 000.epub'], 1);
          controller.dispatch(const LibraryRefreshed());
          await _until(
            () =>
                !controller.model.busy && previewer.calls['Item 000.epub'] == 2,
          );
          expect(await data.locations.previews(), hasLength(200));
          // A changed file is eligible even without a controller rescan.
          previewer.offline = false;
          File('${source.path}/Item 000.epub').writeAsBytesSync([0, 1]);
          await folders.discoverLocations(refresh: true);
          controller.dispatch(const LibraryQueryChanged('Item 000'));
          await previews(201);
          expect(previewer.calls['Item 000.epub'], 3);
        }
      },
    );
  }

  test('preference writes between pages do not stop append', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    await _addPrecedingEditions(data.store, 51);
    final other = await core.Store.open(data.store.path);
    addTearDown(other.close);
    var writes = 0;
    final real = ApplicationBridge(data);
    late _InterleavingBridge bridge;
    bridge = _InterleavingBridge(real, () async {
      await core.Preferences(other).set('device.test.counter', '${++writes}');
      bridge.armed = true;
    });
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await real.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(controller.model.editions, hasLength(50));
    controller.dispatch(const LibraryMoreRequested());
    await _until(() => !controller.model.busy);
    expect(controller.model.editions, hasLength(51));
    expect(controller.model.pagingFailed, isFalse);
    expect(controller.model.loadError, isNull);
  });

  test('Read refuses a source replaced between paging and hydration', () async {
    await data.store.transaction((db) => db.execute('DELETE FROM books'));
    final source = Directory('${directory.path}/source')..createSync();
    final path = '${source.path}/reading.epub';
    File('packages/shosai_core/test/fixtures/sample.epub').copySync(path);
    await data.folders.add(
      LibraryConnection('test', 'Test', 'folder', {
        'kind': 'path',
        'grant': source.path,
      }),
    );
    final first = (await data.folders.discover()).single;
    await data.locations.savePreview(
      'test',
      1,
      first.entry,
      const core.BookMetadata(title: 'Sample Book'),
    );
    final real = ApplicationBridge(data);
    final bridge = _InterleavingBridge(real, () async {
      File('fixtures/epub-layout/rich-chapter.epub').copySync(path);
      final changed = (await data.folders.discover(refresh: true)).single;
      expect(changed.entry.size, isNot(first.entry.size));
      await data.locations.savePreview(
        'test',
        1,
        changed.entry,
        const core.BookMetadata(title: 'Replacement'),
      );
    });
    final opened = <int>[];
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (book) async => opened.add(book.bookId),
      drainReaderSaves: (_) async {},
    );
    addTearDown(() async {
      controller.dispose();
      await real.drain();
    });
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    final card = controller.model.editions!.single;
    expect(card.displayFile.title, 'Sample Book');
    controller.dispatch(LibraryEditionOpened(card));
    await _until(() => !controller.model.busy);
    expect(opened, isEmpty);
    expect(controller.model.error, isNotNull);
    expect((await data.library.page()).books, isEmpty);
    expect(
      (await shelf.page(sourceLocations: ['test']))
          .editions
          .single
          .preferredKey,
      isNull,
    );
  });

  test(
    'Read does not replace a vanished preferred member of a group',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      await data.library.importFile(
        'packages/shosai_core/test/fixtures/sample.epub',
        managed: false,
      );
      final source = Directory('${directory.path}/source')..createSync();
      final sourceFile = File('fixtures/cbz/sample-comic.cbz')
          .copySync('${source.path}/Print.cbz');
      await data.folders.add(
        LibraryConnection('test', 'Test', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final item = (await data.folders.discover()).single;
      await data.locations.savePreview(
        'test',
        1,
        item.entry,
        const core.BookMetadata(title: 'Print'),
        // A comic preview already read: a legacy one (0) is read again in the
        // background, which would hold the shelf busy when Read is sent.
        comicPreview: 1,
      );
      final entries = await shelf.all(sourceLocations: ['test']);
      final print = entries.singleWhere((e) => e.files.single.locator != null);
      final local = entries.singleWhere((e) => e.files.single.book != null);
      await shelf.group(print.id, local.id, sources: [item.locator]);
      await shelf.prefer(local.id, print.files.single.key);
      final bridge = ApplicationBridge(data);
      final opened = <FlutterBookFormat>[];
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        pickEdition: (edition, _, {series}) async =>
            EditionChoice(EditionAction.read, edition.files.single.key),
        openBook: (book) async => opened.add(book.format),
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final card = controller.model.editions!.single;
      expect(card.files, hasLength(2));
      expect(card.preferred!.format, core.BookFormat.cbz);
      sourceFile.deleteSync();
      await data.folders.discover(refresh: true);
      controller.dispatch(LibraryEditionOpened(card));
      await _until(() => !controller.model.busy);
      expect(opened, isEmpty);
      expect(controller.model.error, isNotNull);
      expect(
        (await shelf.find(
          id: card.id,
          sourceLocations: ['test'],
        ))!.preferredKey,
        card.preferredKey,
      );

      // Explicit Read as can select the surviving format after the refresh.
      controller.dispatch(
        LibraryEditionOpened(controller.model.editions!.single, choose: true),
      );
      await _until(() => !controller.model.busy);
      expect(opened, [FlutterBookFormat.epub]);
      expect(
        (await shelf.find(
          id: card.id,
          sourceLocations: ['test'],
        ))!.preferredKey,
        local.files.single.key,
      );
    },
  );

  for (final grouped in [false, true]) {
    test('Read reports a removed imported file: grouped=$grouped', () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      final epub = (await data.library.importFile(
        'packages/shosai_core/test/fixtures/sample.epub',
        managed: false,
      )).book!;
      final cbz = (await data.library.importFile(
        'fixtures/cbz/sample-comic.cbz',
        managed: false,
      )).book!;
      final a = (await shelf.find(bookId: epub.id, sourceLocations: []))!;
      final b = (await shelf.find(bookId: cbz.id, sourceLocations: []))!;
      if (grouped) await shelf.group(b.id, a.id, sources: []);
      final id = grouped ? a.id : b.id;
      await shelf.prefer(id, b.files.single.key);
      final bridge = ApplicationBridge(data);
      final opened = <int>[];
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (book) async => opened.add(book.bookId),
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final card = controller.model.editions!.singleWhere((e) => e.id == id);
      expect(card.preferred!.book!.id, cbz.id);
      final other = await core.Store.open(data.store.path);
      try {
        final library = core.Library(
          other,
          managedDirectory: '${directory.path}/books',
        );
        expect((await library.remove(cbz.id)).removed, isTrue);
      } finally {
        await other.close();
      }
      controller.dispatch(LibraryEditionOpened(card));
      await _until(() => !controller.model.busy);
      expect(opened, isEmpty);
      expect(controller.model.error, AppLocalizationsEn().errorNotFound);
      final after = await shelf.find(id: id, sourceLocations: []);
      if (grouped) {
        expect(after!.preferredKey, card.preferredKey);
      } else {
        expect(after, isNull);
      }
    });
  }

  test(
    'append reconciles preview reordering and finishes all loaded previews',
    () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      final source = Directory('${directory.path}/source')..createSync();
      for (var i = 0; i <= 100; i++) {
        final path = '${source.path}/Item ${i.toString().padLeft(3, '0')}';
        if (i >= 50 && i < 100) {
          File('packages/shosai_core/test/fixtures/sample.epub')
              .copySync('$path.epub');
        } else {
          File('$path.cbz').writeAsBytesSync([]);
        }
      }
      await data.folders.add(
        LibraryConnection('test', 'Test', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      for (final file in await data.folders.discover()) {
        if (file.entry.name.endsWith('.cbz')) {
          await data.locations.savePreview(
            'test',
            1,
            file.entry,
            const core.BookMetadata(),
          );
        }
      }
      final bridge = ApplicationBridge(data);
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.drain();
      });
      controller.dispatch(const LibraryStarted());
      await _until(
        () => !controller.model.busy && controller.model.editions?.length == 50,
      );
      var advanced = false;
      controller.addListener(() {
        final model = controller.model;
        if (!advanced &&
            !model.busy &&
            model.editions?.length == 100 &&
            model.sourceFiles.any(
              (file) => file.preview?.title == 'Sample Book',
            )) {
          advanced = true;
          scheduleMicrotask(
            () => controller.dispatch(const LibraryMoreRequested()),
          );
        }
      });
      controller.dispatch(const LibraryMoreRequested());
      await _until(
        () =>
            advanced &&
            !controller.model.loading &&
            !controller.model.hasMore &&
            controller.model.sourceFiles.every((file) => file.preview != null),
      );
      final shown = controller.model.editions!;
      final complete = await shelf.all(sourceLocations: ['test']);
      expect(
        shown.map((edition) => edition.id).toSet(),
        complete.map((edition) => edition.id).toSet(),
      );
      expect(shown, hasLength(101));
      expect(
        shown.map((edition) => edition.displayFile.name),
        contains('Item 100.cbz'),
      );
    },
  );

  for (final action in ['group', 'read']) {
    test('off-page sources remain available to $action after paging', () async {
      await data.store.transaction((db) => db.execute('DELETE FROM books'));
      final source = Directory('${directory.path}/source')..createSync();
      for (var i = 0; i < 58; i++) {
        File('${source.path}/Item $i.cbz').writeAsBytesSync([]);
      }
      File('fixtures/cbz/sample-comic.cbz')
          .copySync('${source.path}/ZZ offpage.cbz');
      await data.library.importFile(
        'packages/shosai_core/test/fixtures/sample.epub',
        managed: false,
      );
      await data.folders.add(
        LibraryConnection('test', 'Test', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      for (final file in await data.folders.discover()) {
        await data.locations.savePreview(
          'test',
          1,
          file.entry,
          const core.BookMetadata(),
        );
      }
      final bridge = ApplicationBridge(data);
      final dismissed = Completer<void>();
      final saved = Completer<void>();
      final choices = Completer<List<String>>();
      final opened = <String>[];
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (book) async {
          opened.add(book.title);
          if (opened.length == 1) await dismissed.future;
        },
        drainReaderSaves: (_) => saved.future,
        pickEdition: (edition, _, {series}) async => action == 'group'
            ? const EditionChoice(EditionAction.group)
            : EditionChoice(EditionAction.read, edition.files.first.key),
        groupEdition: (_, targets) async {
          choices.complete([
            for (final edition in targets) edition.displayFile.title,
          ]);
          return targets
              .singleWhere(
                (edition) => edition.displayFile.title == 'ZZ offpage',
              )
              .id;
        },
      );
      addTearDown(() async {
        if (!dismissed.isCompleted) dismissed.complete();
        if (!saved.isCompleted) saved.complete();
        controller.dispose();
        await bridge.drain();
      });
      bool ready(int length) =>
          controller.model.loaded &&
          !controller.model.loading &&
          !controller.model.busy &&
          controller.model.editions!.length == length;
      controller.dispatch(const LibraryStarted());
      await _until(() => ready(50));
      final local = controller.model.editions!.singleWhere(
        (edition) => edition.files.single.book != null,
      );
      if (action == 'group') {
        controller.dispatch(LibraryEditionOpened(local, choose: true));
        final targets = await choices.future.timeout(
          const Duration(seconds: 5),
        );
        expect(targets, hasLength(59));
        expect(targets, contains('ZZ offpage'));
        await _until(() => !controller.model.busy);
        expect(controller.model.error, isNull);
        final grouped = (await shelf.all(sourceLocations: ['test']))
            .singleWhere(
              (edition) =>
                  edition.files.any((file) => file.name == 'ZZ offpage.cbz'),
            );
        expect(grouped.files, hasLength(2));
        expect(grouped.files.any((file) => file.book != null), isTrue);
      } else {
        controller.dispatch(const LibraryMoreRequested());
        await _until(() => ready(60));
        final later = controller.model.editions!.singleWhere(
          (edition) => edition.displayFile.title == 'ZZ offpage',
        );
        controller.dispatch(LibraryEditionOpened(local));
        await _until(() => opened.length == 1);
        dismissed.complete();
        await _until(() => controller.model.savingReader);
        controller.dispatch(LibraryEditionOpened(later));
        saved.complete();
        await _until(() => opened.length == 2);
        expect(opened, ['Sample Book', 'ZZ offpage']);
      }
    });
  }

  test('controller resumes chosen file and removes only that copy without getting stuck', () async {
    final opened = <int>[];
    var choices = 0;
    var action = EditionAction.read;
    final controller = LibraryController(
      bridge: ApplicationBridge(data),
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (book) async {
        opened.add(book.bookId);
      },
      drainReaderSaves: (_) async {},
      pickEdition: (edition, _, {series}) async {
        choices++;
        return EditionChoice(action, edition.files[2].key);
      },
    );
    addTearDown(controller.dispose);
    Future<void> ready() async {
      for (var attempt = 0; attempt < 200; attempt++) {
        if (controller.model.loaded &&
            !controller.model.loading &&
            !controller.model.busy) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('Library did not become ready');
    }

    controller.dispatch(const LibraryStarted());
    await ready();
    expect(controller.model.bookCount, 2);
    var edition = controller.model.editions!.singleWhere(
      (e) => e.files.length == 3,
    );
    controller.dispatch(LibraryEditionOpened(edition));
    for (var i = 0; opened.isEmpty && i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await ready();
    expect(opened, [3]);
    expect(choices, 1);
    edition = (await shelf.page(sources: [])).editions
        .singleWhere((e) => e.files.length == 3);
    controller.dispatch(LibraryEditionOpened(edition));
    for (var i = 0; opened.length < 2 && i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(opened, [3, 3]);
    expect(choices, 1);
    await ready();
    action = EditionAction.remove;
    controller.dispatch(LibraryEditionOpened(edition, choose: true));
    for (var i = 0; i < 200 && await data.library.get(3) != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await ready();
    expect(await data.library.get(3), isNull, reason: controller.model.error);
    expect(await data.library.get(1), isNotNull);
    expect(await data.library.get(2), isNotNull);
    expect(controller.model.bookCount, 2);
    expect(
      controller.model.editions!
          .singleWhere((e) => e.files.length == 2)
          .files
          .length,
      2,
    );
  });

  for (final (layout, spanningRefresh) in [
    for (final layout in FlutterLibraryLayout.values)
      for (final spanningRefresh in [false, true]) (layout, spanningRefresh),
  ]) {
    testWidgets(
      'Read during close save: $layout spans refresh=$spanningRefresh',
      (tester) async {
        final dismissed = Completer<void>();
        final saved = Completer<void>();
        final reopened = Completer<void>();
        final opened = <int>[];
        var draining = false;
        final controller = LibraryController(
          bridge: ApplicationBridge(data),
          confirmRemoval: (_) async => true,
          pickImport: () async => null,
          openBook: (book) {
            opened.add(book.bookId);
            return opened.length == 1 ? dismissed.future : reopened.future;
          },
          drainReaderSaves: (_) {
            draining = true;
            return saved.future;
          },
        );
        addTearDown(
          () => tester.runAsync(() async {
            controller.dispose();
            if (!dismissed.isCompleted) dismissed.complete();
            if (!saved.isCompleted) saved.complete();
            if (!reopened.isCompleted) reopened.complete();
            await Future<void>.delayed(Duration.zero);
          }),
        );
        final widget = productionShell(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => LibraryCollection(
                model: controller.model,
                openBook: (book) =>
                    controller.dispatch(LibraryBookOpened(book)),
                openEdition: (edition, choose) => controller.dispatch(
                  LibraryEditionOpened(edition, choose: choose),
                ),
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
        );
        await tester.runAsync(() async {
          await data.store.transaction((db) {
            db.execute("UPDATE books SET last_read = '2026-11-09T11:00:00Z'");
            db.execute(
              "UPDATE books SET last_read = '2026-11-08T11:00:00Z' WHERE id = 4",
            );
          });
          controller.dispatch(const LibraryStarted());
          controller.dispatch(const LibraryQueryChanged('AI Agents'));
          // Complete the real query debounce before exercising close/reopen.
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await renderHarnessState(
          tester,
          widget,
          ready: () => controller.model.loaded && !controller.model.busy,
        );
        controller.dispatch(LibraryLayoutChanged(layout));
        await renderHarnessState(
          tester,
          widget,
          ready: () => !controller.model.busy,
        );
        expect(controller.model.layout, layout);
        final edition = controller.model.editions!.singleWhere(
          (edition) => edition.files.length == 1,
        );
        final card = find.byKey(ValueKey('edition-${edition.id}'));
        await tester.ensureVisible(card);
        await tester.runAsync(() => tester.tap(card));
        await renderHarnessState(
          tester,
          widget,
          ready: () => opened.length == 1,
        );
        await tester.runAsync(
          () => data.store.transaction((db) {
            db.execute(
              "UPDATE books SET last_read = '2026-11-10T11:00:00Z' WHERE id = 4",
            );
          }),
        );
        dismissed.complete();
        await renderHarnessState(tester, widget, ready: () => draining);
        // Saving only is held: no worker or reader operation is paused.
        if (spanningRefresh) {
          await captureHarnessArtifact(
            tester,
            'edition-${layout.name}-before-refresh',
          );
          final before = tester.getCenter(card);
          final touch = await tester.startGesture(before);
          saved.complete();
          await renderHarnessState(
            tester,
            widget,
            ready: () => !controller.model.busy,
          );
          expect(
            tester.getCenter(card),
            before,
            reason: 'refresh must not move a card under an active touch',
          );
          await touch.up();
          await renderHarnessState(
            tester,
            widget,
            ready: () => opened.length == 2,
          );
          expect(
            layout == FlutterLibraryLayout.grid
                ? tester.getCenter(card).dx
                : tester.getCenter(card).dy,
            isNot(layout == FlutterLibraryLayout.grid ? before.dx : before.dy),
            reason: 'Recent order must actually move the touched card or row',
          );
          await captureHarnessArtifact(
            tester,
            'edition-${layout.name}-after-refresh',
          );
        } else {
          await tester.tap(card);
          await tester.tap(card);
          await pumpHarnessFrames(tester, frames: 4);
          expect(opened, [
            4,
          ], reason: 'writes must finish before another reader');
          saved.complete();
        }
        await renderHarnessState(
          tester,
          widget,
          ready: () => opened.length == 2,
        );
        expect(opened, [
          4,
          4,
        ], reason: 'one pending Read survives the close save');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final layout in FlutterLibraryLayout.values) {
    for (final scroll in [false, true]) {
      testWidgets('scrolled close refresh with paging: $layout drag=$scroll', (
        tester,
      ) async {
        const HarnessView(size: Size(390, 844)).apply(tester);
        final rows = [
          for (var i = 0; i < 75; i++)
            core.BookEdition('$i', [
              core.EditionFile(
                key: '$i',
                title: 'Title $i',
                author: null,
                format: core.BookFormat.epub,
                name: '$i.epub',
                source: 'Shelf',
                size: 100,
                hasCover: false,
                publication: const core.PublicationMetadata(),
              ),
            ]),
        ];
        final model = ValueNotifier(
          LibraryModel(
            loaded: true,
            layout: layout,
            editions: rows,
            busy: true,
            savingReader: true,
          ),
        );
        addTearDown(model.dispose);
        final opened = <String>[];
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: ValueListenableBuilder(
                valueListenable: model,
                builder: (_, current, _) => LibraryCollection(
                  model: current,
                  openBook: (_) {},
                  openEdition: (edition, _) => opened.add(edition.id),
                  openNotes: () {},
                  removeBook: (_) {},
                  loadMore: () {
                    if (!model.value.hasMore || model.value.loading) return;
                    // A real append disables Read until the next page arrives.
                    // It must not start using the held page's scroll extent.
                    model.value = model.value.copyWith(
                      busy: true,
                      loading: true,
                      loadingMore: true,
                    );
                  },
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
        final target = find.byKey(const ValueKey('edition-74'));
        await tester.scrollUntilVisible(
          target,
          360,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        final touch = await tester.startGesture(tester.getCenter(target));
        final refreshed = [rows.last, ...rows.take(49)];
        model.value = model.value.copyWith(loading: true);
        await tester.pump();
        model.value = model.value.copyWith(
          editions: refreshed,
          busy: false,
          savingReader: false,
          loading: false,
          hasMore: true,
        );
        await tester.pumpAndSettle();
        expect(
          target,
          findsOneWidget,
          reason: 'the pressed item must survive a move outside the viewport',
        );
        if (scroll) await touch.moveBy(const Offset(0, -120));
        await touch.up();
        await tester.pumpAndSettle();
        expect(opened, scroll ? isEmpty : ['74']);
        expect(
          target,
          findsNothing,
          reason: 'after touch ends, the deferred move to index 0 applies',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  test(
    'a first source Read queued during close reopens its admitted book',
    () async {
      final source = Directory('${directory.path}/source')..createSync();
      File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${source.path}/first.epub');
      await data.folders.add(
        LibraryConnection('source', 'Books', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final dismissed = Completer<void>();
      final saved = Completer<void>();
      final reopened = Completer<void>();
      final opened = <int>[];
      final controller = LibraryController(
        bridge: ApplicationBridge(data),
        confirmRemoval: (_) async => false,
        pickImport: () async => null,
        openBook: (book) {
          opened.add(book.bookId);
          return opened.length == 1 ? dismissed.future : reopened.future;
        },
        drainReaderSaves: (_) => saved.future,
      );
      addTearDown(() async {
        controller.dispose();
        if (!dismissed.isCompleted) dismissed.complete();
        if (!saved.isCompleted) saved.complete();
        reopened.complete();
        await Future<void>.delayed(Duration.zero);
      });
      controller.dispatch(const LibraryStarted());
      await _until(() => controller.model.loaded && !controller.model.busy);
      final before = controller.model.editions!.singleWhere(
        (edition) =>
            edition.files.length == 1 && edition.files.single.book == null,
      );
      controller.dispatch(LibraryEditionOpened(before));
      await _until(() => opened.isNotEmpty);
      dismissed.complete();
      await _until(() => controller.model.savingReader);
      controller.dispatch(LibraryEditionOpened(before));
      saved.complete();
      await _until(() => !controller.model.busy || opened.length == 2);
      expect(opened, [opened.first, opened.first]);
      expect(controller.model.error, isNull);
      final after = controller.model.editions!.singleWhere(
        (edition) => edition.files.any((file) => file.book?.id == opened.first),
      );
      expect(after.id, isNot(before.id));
      expect(after.files.single.key, isNot(before.files.single.key));
    },
  );

  for (final (firstSource, preceding, cancelRefresh, editQuery) in [
    (false, 0, false, false),
    (false, 49, false, false),
    (false, 50, false, false),
    (true, 0, false, false),
    (false, 0, true, false),
    (false, 0, false, true),
  ]) {
    test(
      'grouped Read respects refreshed selection: source=$firstSource before=$preceding cancel=$cancelRefresh query=$editQuery',
      () async {
        await _addPrecedingEditions(data.store, preceding);
        if (firstSource) {
          final source = Directory('${directory.path}/source')..createSync();
          File('packages/shosai_core/test/fixtures/sample.epub')
              .copySync('${source.path}/first.epub');
          await data.folders.add(
            LibraryConnection('source', 'Books', 'folder', {
              'kind': 'path',
              'grant': source.path,
            }),
          );
        }
        final sources = [
          for (final file in await data.folders.discover()) file.locator,
        ];
        final editions = await shelf.all(sources: sources);
        final pdf = editions.singleWhere(
          (edition) => edition.files.any((file) => file.book?.id == 2),
        );
        final pdfFile = pdf.files.singleWhere((file) => file.book?.id == 2);
        if (firstSource) {
          final source = editions.singleWhere(
            (edition) => edition.files.any((file) => file.book == null),
          );
          await shelf.group(source.id, pdf.id, sources: sources);
        }
        await shelf.prefer(pdf.id, pdfFile.key);
        final dismissed = Completer<void>();
        final saved = Completer<void>();
        final reopened = Completer<void>();
        final opened = <FlutterBookFormat>[];
        final controller = LibraryController(
          bridge: ApplicationBridge(data),
          confirmRemoval: (_) async => false,
          pickImport: () async => null,
          pickEdition: (edition, filter, {series}) async => EditionChoice(
            EditionAction.read,
            edition.files
                .firstWhere(
                  (file) => filter == FlutterBookFormat.pdf
                      ? file.book?.id == 2
                      : firstSource
                      ? file.book == null
                      : file.format == core.BookFormat.epub,
                )
                .key,
          ),
          openBook: (book) {
            opened.add(book.format);
            return opened.length == 1 ? dismissed.future : reopened.future;
          },
          drainReaderSaves: (_) => saved.future,
        );
        addTearDown(() async {
          controller.dispose();
          if (!dismissed.isCompleted) dismissed.complete();
          if (!saved.isCompleted) saved.complete();
          reopened.complete();
          await Future<void>.delayed(Duration.zero);
        });
        controller.dispatch(const LibraryStarted());
        await _until(() => controller.model.loaded && !controller.model.busy);
        controller.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
        await _until(() => !controller.model.busy);
        if (controller.model.hasMore) {
          controller.dispatch(const LibraryMoreRequested());
          await _until(() => !controller.model.busy);
        }
        final before = controller.model.editions!.singleWhere(
          (edition) => edition.id == pdf.id,
        );
        expect(before.preferred?.format, core.BookFormat.pdf);
        controller.dispatch(LibraryEditionOpened(before, choose: true));
        await _until(() => opened.isNotEmpty);
        expect(opened, [FlutterBookFormat.epub]);
        dismissed.complete();
        await _until(() => controller.model.savingReader);
        if (!firstSource && !editQuery) {
          controller.dispatch(LibraryEditionOpened(before));
        }
        var cancelled = false;
        var editedQuery = false;
        controller.addListener(() {
          if (cancelRefresh &&
              !cancelled &&
              controller.model.loading &&
              controller.canCancel) {
            cancelled = true;
            scheduleMicrotask(
              () => controller.dispatch(const LibraryOperationCancelled()),
            );
          }
          if (editQuery &&
              !editedQuery &&
              controller.model.loading &&
              controller.model.savingReader) {
            editedQuery = true;
            scheduleMicrotask(() {
              controller.dispatch(const LibraryQueryChanged('AI Agents'));
              controller.dispatch(LibraryEditionOpened(before));
            });
          }
        });
        saved.complete();
        if (firstSource) {
          await _until(() => !controller.model.busy);
          controller.dispatch(
            const LibraryFormatChanged(FlutterBookFormat.pdf),
          );
          await _until(() => !controller.model.busy);
          final refreshed = controller.model.editions!.singleWhere(
            (edition) => edition.id == pdf.id,
          );
          controller.dispatch(LibraryEditionOpened(refreshed));
        }
        await _until(() => opened.length == 2);
        expect(cancelled, cancelRefresh);
        expect(editedQuery, editQuery);
        expect(opened, [
          FlutterBookFormat.epub,
          firstSource ? FlutterBookFormat.pdf : FlutterBookFormat.epub,
        ]);
        final stored = (await shelf.all(sources: sources))
            .singleWhere((edition) => edition.id == pdf.id);
        expect(
          stored.preferred?.format,
          firstSource ? core.BookFormat.pdf : core.BookFormat.epub,
        );
        expect(controller.model.error, isNull);
      },
    );
  }

  test('the Continue reading hero respects Hide 18+', () async {
    await data.store.transaction((db) {
      db.execute('DELETE FROM books');
      for (final (i, title, genres, read) in [
        (1, 'Safe', <String>[], '2026-11-01T00:00:00Z'),
        (2, 'Hidden', ['adult'], '2026-11-02T00:00:00Z'),
      ]) {
        db.execute(
          '''INSERT INTO books(title, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata,
          protection_checked, progress, last_read)
          VALUES (?, 'epub', ?, 'referenced', ?, ?, 20, ?, 1, 0.3, ?)''',
          [
            title,
            '/books/hero-$i.epub',
            '/books/hero-$i.epub',
            (200 + i).toRadixString(16).padLeft(64, '0'),
            core.PublicationMetadata(
              genres: (taxonomyVersion: 1, aliases: 'h', ids: genres),
            ).encode(),
            read,
          ],
        );
      }
    });
    await data.librarySettings.saveHideAdult(true);
    final controller = LibraryController(
      bridge: ApplicationBridge(data),
      confirmRemoval: (_) async => false,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    addTearDown(controller.dispose);
    controller.dispatch(const LibraryStarted());
    await _until(() => controller.model.loaded && !controller.model.busy);
    expect(controller.model.editions!.map((e) => e.displayFile.title), [
      'Safe',
    ]);
    expect(controller.model.continueReading?.title, 'Safe');
  });

  test(
    'cancelled edition opening reloads committed changes without navigation',
    () async {
      final picker = Completer<EditionChoice?>();
      final opened = <int>[];
      final controller = LibraryController(
        bridge: ApplicationBridge(data),
        confirmRemoval: (_) async => true,
        pickImport: () async => null,
        openBook: (book) async => opened.add(book.bookId),
        drainReaderSaves: (_) async {},
        pickEdition: (_, _, {series}) => picker.future,
      );
      addTearDown(controller.dispose);
      controller.dispatch(const LibraryStarted());
      for (var i = 0; i < 200 && !controller.model.loaded; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.model.bookCount, 2);
      final edition = controller.model.editions!.first;
      controller.dispatch(LibraryEditionOpened(edition, choose: true));
      expect(controller.model.busy, isTrue);
      // A cancelled operation may already have committed an admission. Its
      // completion must still refresh the shelf, but may never open the reader.
      final imported = await data.library.importFile(
        'packages/shosai_core/test/fixtures/sample.epub',
        managed: false,
      );
      expect(imported.error, isNull);
      controller.dispatch(const LibraryOperationCancelled());
      picker.complete(null);
      for (var i = 0; i < 200 && controller.model.bookCount != 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.model.bookCount, 3);
      expect(controller.model.busy, isFalse);
      expect(opened, isEmpty);
    },
  );

  testWidgets('an unavailable file can be retried after its source returns', (
    tester,
  ) async {
    HarnessView(size: const Size(1024, 900)).apply(tester);
    final bridge = ApplicationBridge(data);
    final result = (await tester.runAsync(() async {
      final source = Directory('${directory.path}/source')..createSync();
      final file = File('packages/shosai_core/test/fixtures/sample.epub')
          .copySync('${source.path}/chosen.epub');
      final bytes = file.readAsBytesSync();
      await data.folders.add(
        LibraryConnection('source', 'Books', 'folder', {
          'kind': 'path',
          'grant': source.path,
        }),
      );
      final entry = (await data.folders.browse('source')).entries.single;
      final book = await data.folders.importEntry('source', entry);
      await data.fileCache.discardUnkept(book.contentHash, book.format);
      file.deleteSync();
      await expectLater(
        bridge.openLibraryBook(
          bookId: book.id,
          cancellationId: bridge.createCancellation(),
        ),
        throwsA(anything),
      );
      file.writeAsBytesSync(bytes);
      final edition = (await shelf.page(sources: [])).editions
          .singleWhere((e) => e.files.any((f) => f.book?.id == book.id));
      expect(edition.files.single.unavailable, isTrue);
      return (edition, book.id);
    }))!;
    final (edition, bookId) = result;
    EditionChoice? choice;
    await tester.pumpWidget(
      productionShell(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                choice = await showShadDialog<EditionChoice>(
                  context: context,
                  builder: (_) => LibraryQuickPicker(edition: edition),
                );
              },
              child: const Text('Retry file'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Retry file'));
    await tester.pumpAndSettle();
    await captureHarnessArtifact(tester, 'editions-unavailable-retry');
    await tester.tap(find.text('chosen.epub'));
    await tester.pumpAndSettle();
    expect(choice?.action, EditionAction.read);
    expect(choice?.fileKey, edition.files.single.key);
    await tester.runAsync(() async {
      final opened = await bridge.openLibraryBook(
        bookId: bookId,
        cancellationId: bridge.createCancellation(),
      );
      expect(opened.bookId, bookId);
      bridge.releaseDocument(handle: opened.handle);
      expect((await data.library.get(bookId))!.locationFailure, isNull);
      bridge.dispose();
      await bridge.drain();
    });
  });

  testWidgets('a list row names its edition action and opens the picker', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    HarnessView(size: const Size(1440, 900)).apply(tester);
    await tester.runAsync(
      () =>
          core.LibrarySettingsStore(data.store)
              .saveLayout(core.LibraryLayout.list),
    );
    final actions = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('edition-read-as-'),
    );
    await renderHarnessState(
      tester,
      productionApp(bridgeFactory: () => ApplicationBridge(data)),
      ready: () => actions.evaluate().length == 2,
    );
    // The tooltip's popup is not an accessible name: the button carries it.
    final named = find.bySemanticsLabel('Read as…');
    expect(named, findsNWidgets(2));
    expect(
      tester.getSemantics(named.first),
      isSemantics(isButton: true, hasTapAction: true),
    );
    final grouped = tester
        .widget<LibraryCollection>(find.byType(LibraryCollection))
        .model
        .editions!
        .singleWhere((edition) => edition.files.length == 3);
    // An assistive tap on the named action opens the picker.
    final node = tester.getSemantics(
      find.byKey(ValueKey('edition-read-as-${grouped.id}')),
    );
    node.owner!.performAction(node.id, ui.SemanticsAction.tap);
    await _waitForPicker(tester);
    await pumpHarnessFrames(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LibraryQuickPicker), findsOneWidget);
    semantics.dispose();
  });

  for (final state in [
    (390.0, false, 1.0),
    (1024.0, false, 1.0),
    (1440.0, false, 1.0),
    (1024.0, true, 1.0),
    (390.0, false, 2.0),
  ]) {
    final (width, dark, textScale) = state;
    final suffix =
        '${width.toInt()}${dark ? '-dark' : ''}${textScale == 1 ? '' : '-200pct'}';
    testWidgets('production grouped shelf and Quick picker at $suffix', (
      tester,
    ) async {
      HarnessView(size: Size(width, 900), textScale: textScale).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(() async {
        await data.library.updateProgress(1, .23);
        await data.library.updateProgress(2, .68);
        final edition = (await shelf.page(sources: [])).editions
            .singleWhere((e) => e.files.length == 3);
        if (textScale == 1) {
          await shelf.prefer(
            edition.id,
            core.contentEditionKey('1'.padLeft(64, '0')),
          );
        } else {
          await data.store.transaction((db) {
            db.execute(
              "UPDATE books SET last_read = '2026-11-09T10:00:00Z' WHERE id = 1",
            );
            db.execute(
              "UPDATE books SET last_read = '2026-11-09T11:00:00Z' WHERE id = 2",
            );
          });
        }
      });
      final actions = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('edition-read-as-'),
      );
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => ApplicationBridge(data)),
        ready: () => actions.evaluate().length == 2,
      );
      await captureHarnessArtifact(tester, 'editions-shelf-$suffix');
      expect(actions, findsNWidgets(2));
      final grouped = tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model
          .editions!
          .singleWhere((edition) => edition.files.length == 3);
      final card = find.byKey(ValueKey('edition-${grouped.id}'));
      expect(
        find.descendant(
          of: card,
          matching: find.text(textScale == 1 ? '23%' : '68%'),
        ),
        findsOneWidget,
        reason: 'Show one file’s progress, never combine positions or reset it',
      );
      await tester.tap(find.byKey(ValueKey('edition-read-as-${grouped.id}')));
      // The library deliberately keeps its busy indicator while its owned
      // picker is open, so this state has no animation-free settle point.
      await _waitForPicker(tester);
      await pumpHarnessFrames(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LibraryQuickPicker), findsOneWidget);
      expect(find.text('AI_Agents_and_Applications.epub'), findsOneWidget);
      expect(find.text('AI_Agents_and_Applications.pdf'), findsOneWidget);
      expect(find.text('AI_Agents_and_Applications_print.pdf'), findsOneWidget);
      await captureHarnessArtifact(tester, 'editions-picker-$suffix');
      expect(tester.takeException(), isNull);
      if (width == 1024 && !dark) {
        // A legacy file without edition metadata needs explicit confirmation.
        // The known second edition must never be offered as a valid target.
        await tester.runAsync(
          () => data.store.transaction((db) {
            db.execute(
              '''INSERT INTO books(title, format, file_path, storage_kind,
              original_path, content_hash, file_size, display_name)
              VALUES ('AI Agents and Applications', 'pdf', '/books/5.pdf',
              'referenced', '/books/AI_Agents_and_Applications_ebook.pdf', ?, 1024,
              'AI_Agents_and_Applications_ebook.pdf')''',
              ['5'.padLeft(64, '0')],
            );
          }),
        );
        await tester.tap(find.text('Group with…'));
        final target = find.widgetWithText(
          ListTile,
          'AI Agents and Applications',
        );
        for (
          var attempt = 0;
          attempt < 8 && target.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)),
          );
          await pumpHarnessFrames(tester, frames: 4);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(target, findsOneWidget);
        expect(
          find.widgetWithText(
            ListTile,
            'AI Agents and Applications — Second Edition',
          ),
          findsNothing,
        );
        expect(find.byType(ShadInput), findsWidgets);
        await captureHarnessArtifact(tester, 'editions-group-dialog-1024');
        expect(tester.takeException(), isNull);
        await tester.tap(target);
        for (var attempt = 0; attempt < 20; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await pumpHarnessFrames(tester, frames: 4);
          final model = tester
              .widget<LibraryCollection>(find.byType(LibraryCollection))
              .model;
          if (!model.busy && model.editions!.any((e) => e.files.length == 4)) {
            break;
          }
        }
        final model = tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model;
        expect(model.error, isNull);
        expect(model.busy, isFalse);
        expect(
          model.editions!.map((e) => e.files.length),
          unorderedEquals([4, 1]),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      // Drain callbacks created in the fake clock before leaving it; teardown
      // alone cannot advance their microtasks after a grouping reload.
      var closed = false;
      unawaited(data.close().then((_) => closed = true));
      for (var attempt = 0; attempt < 30 && !closed; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(closed, isTrue);
      dataClosed = closed;
    });
  }

  testWidgets('Quick picker returns the distinct PDF and allows separation', (
    tester,
  ) async {
    HarnessView(size: const Size(1024, 900)).apply(tester);
    final edition = await tester.runAsync(() async {
      final locations = core.LibraryLocations(data.store);
      final generation = await locations.connect('dropbox', 'Dropbox');
      final entries = [
        for (final key in ['id:original', 'id:backup'])
          core.LocationEntry(
            key: key,
            name: 'AI_Agents_and_Applications.epub',
            isDirectory: false,
            size: 1024,
            revision: 'r1',
          ),
      ];
      await locations.scan('dropbox', generation, entries);
      for (final entry in entries) {
        await locations.admit(
          'dropbox',
          generation,
          entry,
          '1'.padLeft(64, '0'),
        );
        await locations.locate('1'.padLeft(64, '0'), (
          locationId: 'dropbox',
          key: entry.key,
        ), generation: generation);
      }
      return (await shelf.page(sources: [])).editions
          .singleWhere((e) => e.files.length == 3);
    });
    EditionChoice? choice;
    await tester.pumpWidget(
      productionShell(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                choice = await showShadDialog<EditionChoice>(
                  context: context,
                  builder: (_) => LibraryQuickPicker(edition: edition!),
                );
              },
              child: const Text('Choose file'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 locations'));
    await tester.pumpAndSettle();
    expect(find.text('id:original'), findsOneWidget);
    expect(find.text('id:backup'), findsOneWidget);
    await captureHarnessArtifact(tester, 'editions-locations-1024');
    await tester.tap(find.text('2 locations'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI_Agents_and_Applications_print.pdf'));
    await tester.pumpAndSettle();
    expect(choice?.action, EditionAction.read);
    expect(choice?.fileKey, core.contentEditionKey('3'.padLeft(64, '0')));
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File actions').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Separate from group'));
    await tester.pumpAndSettle();
    expect(choice?.action, EditionAction.separate);
    expect(choice?.fileKey, core.contentEditionKey('1'.padLeft(64, '0')));
  });

  for (final (width, dark) in [
    (390.0, false),
    (1024.0, false),
    (1440.0, false),
    (1024.0, true),
  ]) {
    testWidgets('uncertain matches require confirmation at $width dark=$dark', (
      tester,
    ) async {
      HarnessView(size: Size(width, 900)).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.runAsync(
        () => data.store.transaction((db) {
          db.execute('DELETE FROM books');
          for (var i = 1; i <= 3; i++) {
            final pdf = i == 2;
            final title = pdf
                ? 'Elixir.book'
                : i == 3
                ? 'Elixir in Action, Second Edition'
                : 'Elixir in Action';
            final name = i == 3
                ? 'Elixir_in_Action_Second_Edition.epub'
                : 'Elixir_in_Action.${pdf ? 'pdf' : 'epub'}';
            db.execute(
              '''INSERT INTO books(title, author, format, file_path, storage_kind,
            original_path, content_hash, file_size, publication_metadata, display_name, source_folder)
            VALUES (?, ?, ?, ?, 'referenced', ?, ?, 1024, ?, ?, ?)''',
              [
                title,
                pdf ? 'Dottie' : 'Saša Jurić',
                pdf ? 'pdf' : 'epub',
                '/books/$i',
                '/books/$name',
                '$i'.padLeft(64, '0'),
                core.PublicationMetadata(
                  title: title,
                  contributors: [pdf ? 'Dottie' : 'Saša Jurić'],
                  edition: pdf
                      ? null
                      : i == 3
                      ? '2'
                      : '1',
                ).encode(),
                name,
                i == 3
                    ? 'Elixir in Action, Second Edition'
                    : 'Elixir in Action, First Edition',
              ],
            );
          }
        }),
      );
      await renderHarnessState(
        tester,
        productionApp(bridgeFactory: () => ApplicationBridge(data)),
        ready: () =>
            find
                .byWidgetPredicate(
                  (w) =>
                      w.key is ValueKey<String> &&
                      (w.key as ValueKey<String>).value.startsWith(
                        'edition-read-as-',
                      ),
                )
                .evaluate()
                .length ==
            3,
      );
      final shelfModel = tester
          .widget<LibraryCollection>(find.byType(LibraryCollection))
          .model;
      expect(
        shelfModel.editions!.every((e) => e.possibleMatches.isEmpty),
        isTrue,
      );
      // A normal first open still surfaces uncertainty from lazy lookup.
      await tester.tap(find.text('Elixir in Action').last);
      await _waitForPicker(tester);
      await pumpHarnessFrames(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LibraryQuickPicker), findsOneWidget);
      expect(find.text('Review possible matches (1)'), findsOneWidget);
      final suffix = '${width.toInt()}${dark ? '-dark' : ''}';
      await captureHarnessArtifact(
        tester,
        'automatic-uncertain-picker-$suffix',
      );
      await tester.tap(find.text('Review possible matches (1)'));
      final target = find.widgetWithText(ListTile, 'Elixir.book');
      for (
        var attempt = 0;
        attempt < 12 && target.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await pumpHarnessFrames(tester, frames: 4);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Possible matches'), findsOneWidget);
      expect(target, findsOneWidget);
      expect(find.textContaining('Matching filename'), findsOneWidget);
      expect(find.textContaining('Title or author differs'), findsOneWidget);
      expect(
        find.widgetWithText(ListTile, 'Elixir in Action, Second Edition'),
        findsNothing,
      );
      expect(
        (await tester.runAsync(() => shelf.page(sources: [])))!.bookCount,
        3,
      );
      await captureHarnessArtifact(tester, 'automatic-review-$suffix');
      expect(tester.takeException(), isNull);
      await tester.tap(target);
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await pumpHarnessFrames(tester, frames: 4);
        final model = tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model;
        if (!model.busy && model.bookCount == 2) break;
      }
      expect(
        tester
            .widget<LibraryCollection>(find.byType(LibraryCollection))
            .model
            .bookCount,
        2,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      var closed = false;
      unawaited(data.close().then((_) => closed = true));
      for (var attempt = 0; attempt < 30 && !closed; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(closed, isTrue);
      dataClosed = closed;
    });
  }
}
