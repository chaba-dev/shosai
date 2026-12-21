import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart' show EpubSeriesSource;
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

void main() {
  test(
    'a catalog acquisition is kept by content, the latest standing',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(t.copyFixture('sample.epub', 'a.epub'));
      final hash = book.contentHash;
      expect(await t.library.catalogAcquisition(hash), isNull);
      await t.library.recordCatalogAcquisition(hash, (
        sourceId: 'gutenberg',
        editionId: '1342:epub.noimages',
        bookId: 'gutenberg:1342',
      ));
      await t.library.recordCatalogAcquisition(hash, (
        sourceId: 'standardebooks',
        editionId: 'jane-austen/pride-and-prejudice',
        bookId: 'gutenberg:1342',
      ));
      await t.library.remove(book.id);
      expect(await t.library.withContent(hash), isNull);
      expect(await t.library.catalogAcquisition(hash), (
        sourceId: 'standardebooks',
        editionId: 'jane-austen/pride-and-prejudice',
        bookId: 'gutenberg:1342',
      ));
      expect(await t.library.catalogAcquisition('b' * 64), isNull);
    },
  );

  test(
    'catalog genres follow the installed catalog under the reader\'s corrections',
    () async {
      final t = await TempLibrary.create();
      final library = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: GenreAliasTable.parse(
          File('../../assets/genres/aliases.json').readAsStringSync(),
          File('../../assets/genres/taxonomy.json').readAsStringSync(),
        ),
      );
      final acquired = await t.importBook(
        t.copyFixture('sample.epub', 'a.epub'),
      );
      final other = await t.importBook(t.copyFixture('sample.pdf', 'b.pdf'));
      await library.recordCatalogAcquisition(acquired.contentHash, (
        sourceId: 'gutenberg',
        editionId: '1:noimages',
        bookId: 'gutenberg:1',
      ));
      final asked = <List<CatalogIdentity>>[];
      const mystery = (
        bookId: 'gutenberg:1',
        ids: ['mystery', 'children', 'novel'],
        kinds: ['genre', 'audience', 'form'],
        primary: 'mystery',
      );
      Future<void> refresh(List<CatalogGenres?>? Function(int count) found) =>
          library.refreshCatalogWorks((books) async {
            asked.add(books);
            return found(books.length)
                ?.map((g) => g == null ? null : (genres: g, series: null))
                .toList();
          });
      Future<List<Object>?> stored(Book book) async {
        final catalog = (await library.bookGenres(book.contentHash)).catalog;
        return catalog == null
            ? null
            : [catalog.bookId, catalog.ids, catalog.kinds];
      }

      final storedMystery = [mystery.bookId, mystery.ids, mystery.kinds];
      await refresh((count) => [mystery, for (var i = 1; i < count; i++) null]);
      expect(asked.single.first.acquisition?.editionId, '1:noimages');
      expect(await stored(acquired), storedMystery);
      expect(await stored(other), isNull);
      // Reading the file's facts again, as after an unlock, keeps the
      // catalog's assertion about the same content.
      await library.refreshMetadata(acquired.id, acquired.path);
      expect(await stored(acquired), storedMystery);
      // A book an import adds asks for a catalog match; the same bytes again
      // add nothing and do not.
      var added = 0;
      library.onCatalogMatchNeeded = () => added++;
      final fresh = t.copyFixture('sample.pdf', 'd.pdf');
      File(fresh).writeAsStringSync('\n%other bytes\n', mode: FileMode.append);
      await library.importFile(fresh, managed: false);
      await library.importFile(
        t.copyFixture('sample.pdf', 'e.pdf'),
        managed: false,
      );
      expect(added, 1);
      // With no catalog installed nothing is known: the assertion stays.
      await refresh((_) => null);
      expect(await stored(acquired), storedMystery);
      // The reader's corrections stand above the catalog, per kind, and a
      // refresh never touches them.
      await library.setGenreCorrection(acquired.contentHash, 'genre', [
        'romance',
        'humor',
      ]);
      await library.setGenreCorrection(acquired.contentHash, 'audience', []);
      await refresh((count) => [mystery, for (var i = 1; i < count; i++) null]);
      final kindOf = {
        for (final value in library.genreAliases!.taxonomy)
          value.id: value.kind,
      };
      var genres = await library.bookGenres(acquired.contentHash);
      expect(genres.ids(kindOf), ['romance', 'humor', 'novel']);
      expect(genres.source('audience', kindOf), GenreSource.reader);
      expect(genres.source('form', kindOf), GenreSource.catalog);
      // A book the catalog no longer has loses the catalog's values; the
      // corrections outlive removing and adding the book again.
      await refresh((count) => List.filled(count, null));
      await t.library.remove(acquired.id);
      final again = await t.importBook(t.copyFixture('sample.epub', 'c.epub'));
      genres = await library.bookGenres(again.contentHash);
      expect(genres.catalog, isNull);
      expect(genres.ids(kindOf), ['romance', 'humor']);
      await library.setGenreCorrection(again.contentHash, 'audience', null);
      expect((await library.bookGenres(again.contentHash)).corrections.keys, [
        'genre',
      ]);

      // A value a newer catalog added is choosable for that book and the
      // kind the catalog gives it, though the bundled taxonomy lacks it.
      await library.refreshCatalogWorks(
        (books) async => [
          for (final book in books)
            book.acquisition == null
                ? null
                : (
                    genres: (
                      bookId: 'gutenberg:1',
                      ids: ['cozy', 'children'],
                      kinds: ['genre', 'audience'],
                      primary: null,
                    ),
                    series: null,
                  ),
        ],
      );
      await library.setGenreCorrection(again.contentHash, 'genre', [
        'humor',
        'cozy',
      ]);
      expect((await library.bookGenres(again.contentHash)).corrections, {
        'genre': ['humor', 'cozy'],
      });
      // A value the installed catalog adds is choosable for any book, and
      // a batch accepts a value one of its files' catalog gives.
      library.taxonomy = [
        ...library.genreAliases!.taxonomy,
        (id: 'tea_shop', kind: 'genre', labelEn: 'Tea shop', labelJa: '喫茶店'),
      ];
      await library.setGenreCorrections(
        [again.contentHash, other.contentHash],
        {
          'genre': ['tea_shop', 'cozy'],
        },
      );
      expect((await library.bookGenres(other.contentHash)).corrections, {
        'genre': ['tea_shop', 'cozy'],
      });
      await library.setGenreCorrection(again.contentHash, 'genre', [
        'humor',
        'cozy',
      ]);
      // A batch with one invalid kind writes nothing.
      await expectLater(
        library.setGenreCorrections(
          [again.contentHash],
          {
            'genre': null,
            'audience': ['cozy'],
          },
        ),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      expect((await library.bookGenres(again.contentHash)).corrections.keys, [
        'genre',
      ]);

      for (final (kind, ids) in [
        ('form', ['novel', 'comic']),
        ('genre', ['novel']),
        ('genre', ['mystery', 'mystery']),
        ('genre', ['not-a-genre']),
        ('series', <String>[]),
      ]) {
        await expectLater(
          library.setGenreCorrection(again.contentHash, kind, ids),
          throwsCoreError(CoreErrorKind.invalidRequest),
          reason: '$kind $ids',
        );
      }
    },
  );

  test('a file read again keeps the catalog audience when its own facts are '
      'too large to keep whole (RFD 25)', () async {
    final t = await TempLibrary.create();
    // A long title, many writers and many unmapped subjects: as read, more
    // than the library keeps, so the subjects are trimmed to fit.
    final archive = Archive();
    for (final file
        in ZipDecoder()
            .decodeBytes(
              File(t.copyFixture('sample.epub', 's.epub')).readAsBytesSync(),
            )
            .files) {
      archive.addFile(
        file.name.endsWith('.opf')
            ? ArchiveFile.string(
                file.name,
                utf8
                    .decode(file.content)
                    .replaceFirst('Sample Book', '題' * 1300)
                    .replaceFirst(
                      '<dc:creator>Test Author</dc:creator>',
                      [
                        for (var i = 0; i < 16; i++)
                          '<dc:creator>$i${'著' * 150}</dc:creator>',
                      ].join(),
                    )
                    .replaceFirst(
                      '<meta name="cover"',
                      '${[for (var i = 0; i < 32; i++) '<dc:subject>$i${'題' * 60}</dc:subject>'].join()}'
                          '<meta name="cover"',
                    ),
              )
            : file,
      );
    }
    final path = '${t.directory.path}/long.epub';
    File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final book = await t.importBook(path);
    await t.library.refreshCatalogWorks(
      (books) async => [
        for (final _ in books)
          (
            genres: (
              bookId: 'gutenberg:1',
              ids: ['adult'],
              kinds: ['audience'],
              primary: null,
            ),
            series: null,
          ),
      ],
    );
    Future<int> shown() async => (await LibraryEditions(
      t.store,
    ).page(sources: [], hideAdult: true)).bookCount;
    expect(await shown(), 0);
    await t.library.refreshMetadata(book.id, book.path);
    expect((await t.library.bookGenres(book.contentHash)).catalog?.ids, [
      'adult',
    ]);
    expect(await shown(), 0);
  });

  test('a file read again keeps the catalog\'s series when its own facts are '
      'fitted for storage (RFD 24)', () async {
    final t = await TempLibrary.create();
    // A long title, eight long series and many subjects of its own: together
    // too large to keep whole.
    final archive = Archive();
    for (final file
        in ZipDecoder()
            .decodeBytes(
              File(t.copyFixture('sample.epub', 's.epub')).readAsBytesSync(),
            )
            .files) {
      archive.addFile(
        file.name.endsWith('.opf')
            ? ArchiveFile.string(
                file.name,
                utf8
                    .decode(file.content)
                    .replaceFirst('Sample Book', '題' * 1300)
                    .replaceFirst(
                      '<meta name="cover"',
                      '${[for (var i = 0; i < 8; i++) '<meta property="belongs-to-collection" id="c$i">'
                            '$i${'巻' * 250}</meta>'
                            '<meta refines="#c$i" property="collection-type">'
                            'series</meta>', for (var i = 0; i < 32; i++) '<dc:subject>$i${'題' * 60}</dc:subject>'].join()}<meta name="cover"',
                    ),
              )
            : file,
      );
    }
    final path = '${t.directory.path}/long.epub';
    File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final book = await t.importBook(path);
    await t.library.refreshCatalogWorks(
      (books) async => [
        for (final _ in books)
          (
            genres: null,
            series: (
              bookId: 'gutenberg:1',
              series: [(name: 'Barset', position: 1)],
            ),
          ),
      ],
    );
    Future<PublicationMetadata> stored() async => PublicationMetadata.decode(
      (await t.select('SELECT publication_metadata FROM books WHERE id = ?', [
            book.id,
          ])).single['publication_metadata']
          as String?,
    );
    final before = await stored();
    // Seven of its own series fit beside the rest; the catalog's has room.
    expect(before.epubSeries, hasLength(7));
    expect(before.catalogSeries?.series, [(name: 'Barset', position: 1)]);
    await t.library.refreshMetadata(book.id, book.path);
    final after = await stored();
    expect(after.epubSeries, before.epubSeries);
    expect(after.catalogSeries?.series, [(name: 'Barset', position: 1)]);
  });

  test('a catalog work with more series than fit keeps them in order up to '
      'the first that does not (RFD 24)', () {
    final series = [
      for (var i = 0; i < 2000; i++) (name: 'Series $i', position: i + 1),
    ];
    final kept = const PublicationMetadata()
        .withCatalogSeries((bookId: 'w', series: series))!
        .catalogSeries!
        .series;
    expect(kept, series.sublist(0, kept.length));
    int bytes(List<CatalogSeriesEntry> s) => utf8
        .encode(
          jsonEncode({
            'book_id': 'w',
            'series': [
              for (final e in s) {'name': e.name, 'position': e.position},
            ],
          }),
        )
        .length;
    expect(bytes(kept), lessThanOrEqualTo(4096));
    expect(bytes(series.sublist(0, kept.length + 1)), greaterThan(4096));
  });

  test('imports EPUB without OPF metadata and leaves it pending', () async {
    final t = await TempLibrary.create();
    final archive = Archive()
      ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
      ..addFile(
        ArchiveFile.string(
          'META-INF/container.xml',
          '<container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'content.opf',
          '<package xmlns="http://www.idpf.org/2007/opf">'
              '<manifest><item id="ch" href="ch.xhtml" media-type="application/xhtml+xml"/></manifest>'
              '<spine><itemref idref="ch"/></spine></package>',
        ),
      )
      ..addFile(
        ArchiveFile.string('ch.xhtml', '<html><body>Text</body></html>'),
      );
    final file = File(t.path('No metadata.epub'))
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));

    final book = await t.importBook(file.path);
    expect(book.title, 'No metadata');
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);
    final row = (await t.select(
      'SELECT publication_metadata FROM books',
    )).single;
    final publication = PublicationMetadata.decode(
      row['publication_metadata'] as String?,
    );
    expect(publication.epubSeries, isNull);
    expect(publication.genreStrings, isNull);
  });

  test(
    'series backfill advances past empty windows and can cancel before the next',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'candidate.epub'),
      );
      await t.execute('UPDATE books SET id = 51, publication_metadata = NULL');
      await t.execute('''WITH RECURSIVE ids(id) AS (
        VALUES (1) UNION ALL SELECT id + 1 FROM ids WHERE id < 101
      ) INSERT INTO books (id, title, format, file_path, storage_kind,
          original_path, content_hash, file_size, publication_metadata)
        SELECT id, 'T', 'epub', '/' || id, 'referenced', '/' || id,
          printf('%064x', id), 1,
          CASE id WHEN 101 THEN 'not JSON'
            ELSE '{"epub_series":[],"epub_series_complete":true}' END
        FROM ids WHERE id != 51''');

      // The invalid row is a tripwire: SQLite must not evaluate its metadata
      // before the candidate in the preceding window can cancel the backfill.
      final cancellation = CancellationToken();
      final zone = Zone.current;
      await expectLater(
        IOOverrides.runZoned(
          () => t.library.backfillSeries(cancellation),
          createFile: (path) {
            if (path == book.path) cancellation.cancel();
            return zone.run(() => File(path));
          },
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      expect(
        (await t.select(
          'SELECT publication_metadata FROM books WHERE id = 51',
        )).single['publication_metadata'],
        isNull,
      );
      await t.execute('DELETE FROM books WHERE id = 101');
      expect(await t.library.backfillSeries(CancellationToken()), isTrue);
      expect(await t.library.backfillSeries(CancellationToken()), isFalse);
    },
  );

  test('series backfill keeps an EPUB pending when only a prefix fits', () async {
    final t = await TempLibrary.create();
    final archive = Archive()
      ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
      ..addFile(
        ArchiveFile.string(
          'META-INF/container.xml',
          '<container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'content.opf',
          '<package xmlns="http://www.idpf.org/2007/opf"><metadata>'
              '<meta property="belongs-to-collection" id="one">One</meta>'
              '<meta refines="#one" property="collection-type">series</meta>'
              '<meta name="calibre:series" content="${'S' * 256}"/>'
              '</metadata><manifest/><spine/></package>',
        ),
      );
    final file = File(t.path('limit.epub'))
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    await t.importBook(file.path);
    String legacy(String padding) =>
        PublicationMetadata(volume: padding).encode();
    final crowded = legacy('x' * (16284 - legacy('').length));
    Future<void> store(String metadata) =>
        t.execute('UPDATE books SET publication_metadata = ?', [metadata]);
    Future<String> stored() async =>
        (await t.select(
              'SELECT publication_metadata FROM books',
            )).single['publication_metadata']
            as String;

    final imported = PublicationMetadata.decode(await stored());
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);
    await store(crowded);
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);
    expect(await stored(), crowded);

    String legacyPrefix(String padding) => jsonEncode({
      ...jsonDecode(legacy(padding)) as Map<String, dynamic>,
      'epub_series': [
        {'source': 'epub3', 'name': 'One'},
      ],
    });
    final padding = 'x' * (16284 - legacy('').length);
    final partial = legacyPrefix(padding);
    expect(utf8.encode(partial).length, lessThanOrEqualTo(16384));
    expect(
      PublicationMetadata(
        volume: padding,
        epubSeries: imported.epubSeries,
      ).encode(),
      partial,
    );
    await store(partial);
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);
    expect(await stored(), partial);

    await store(legacyPrefix(''));
    expect(await t.library.backfillSeries(CancellationToken()), isTrue);
    final series = PublicationMetadata.decode(await stored()).epubSeries!;
    expect(series.map((s) => (s.source, s.name)), [
      (EpubSeriesSource.epub3, 'One'),
      (EpubSeriesSource.calibre, 'S' * 256),
    ]);
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);
  });

  test(
    'series backfill reads the verified comic after a same-stat swap',
    () async {
      final t = await TempLibrary.create(
        inspectors: const {BookFormat.cbz: CbzInspector(includeCover: false)},
      );
      Uint8List comic(String series) => ZipEncoder().encodeBytes(
        Archive()
          ..addFile(ArchiveFile.string('01.png', 'page'))
          ..addFile(
            ArchiveFile.string(
              'ComicInfo.xml',
              '<ComicInfo><Series>$series</Series></ComicInfo>',
            )..compression = CompressionType.none,
          ),
      );
      final path = t.path('swap.cbz');
      final file = File(path)..writeAsBytesSync(comic('Alpha'));
      final replacement = File(t.path('replacement.cbz'))
        ..writeAsBytesSync(comic('Bravo'))
        ..setLastModifiedSync(file.lastModifiedSync());
      expect(replacement.lengthSync(), file.lengthSync());
      expect(replacement.lastModifiedSync(), file.lastModifiedSync());
      final book = await t.importBook(path);
      await t.execute('UPDATE books SET publication_metadata = NULL');

      final zone = Zone.current;
      var swapped = false;
      final changed = await IOOverrides.runZoned(
        () => t.library.backfillSeries(CancellationToken()),
        createFile: (name) {
          final opened = zone.run(() => File(name));
          if (!swapped &&
              p.basename(name) == p.basename(path) &&
              opened.existsSync()) {
            zone.run(() => replacement.renameSync(path));
            swapped = true;
          }
          return opened;
        },
      );
      expect(swapped, isTrue);
      expect(changed, isTrue);
      final row = (await t.select(
        'SELECT content_hash, publication_metadata FROM books',
      )).single;
      expect(row['content_hash'], book.contentHash);
      expect(
        sha256.convert(file.readAsBytesSync()).toString(),
        isNot(book.contentHash),
      );
      expect(
        PublicationMetadata.decode(
          row['publication_metadata'] as String,
        ).comicSeries,
        'Alpha',
      );
    },
  );

  test('a connected comic learns its Manga field from the bytes it is opened '
      'from, and the backfill reads nothing for it', () async {
    final t = await TempLibrary.create(
      inspectors: const {BookFormat.cbz: CbzInspector(includeCover: false)},
    );
    String comic(String name, String info) {
      final archive = Archive()
        ..addFile(ArchiveFile.string('ComicInfo.xml', info))
        ..addFile(ArchiveFile.string('01.png', 'page'));
      final path = t.path(name);
      File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      return path;
    }

    final path = comic(
      'star.cbz',
      '<ComicInfo><Series>Star</Series><Volume>3</Volume><Writer>Ada</Writer>'
          '<Manga>Yes</Manga></ComicInfo>',
    );
    final book = await t.importBook(path);
    // A copy in connected storage, none kept on the device, saved before
    // its Manga field was.
    await t.execute(
      "INSERT INTO library_locations (id, label) VALUES ('drive', 'Drive')",
    );
    await t.execute(
      '''INSERT INTO book_locators (content_hash, location_id, locator_key)
      VALUES (?, 'drive', 'id:star')''',
      [book.contentHash],
    );
    await t.execute('''UPDATE books SET publication_metadata =
      json_remove(publication_metadata, '\$.comic_manga')''');
    // A chapter of the same series gives the volume a series without a run
    // to join once its Manga field says yes.
    final chapter = await t.importBook(
      comic(
        'star-1.cbz',
        '<ComicInfo><Series>Star</Series><Number>1</Number>'
            '<Writer>Ada</Writer><Manga>Yes</Manga></ComicInfo>',
      ),
    );
    final shelf = LibraryEditions(t.store);
    Future<String?> seriesOf(Book book) async => (await shelf.seriesOf(
      (await shelf.find(bookId: book.id, sourceLocations: const []))!.id,
    ))?.id;
    final runless = await seriesOf(chapter);
    expect(runless, isNotNull);
    final placed = await seriesOf(book);
    expect(placed, isNot(runless));
    Future<Map<String, dynamic>> stored() async =>
        jsonDecode(
              (await t.select(
                    'SELECT publication_metadata FROM books WHERE id = ?',
                    [book.id],
                  )).single['publication_metadata']
                  as String,
            )
            as Map<String, dynamic>;
    final before = await stored();
    expect(before['volume'], '3');
    expect(before, isNot(contains('comic_manga')));

    // The backfill has no bytes on the device to read for it.
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);
    expect(await stored(), before);
    expect(await seriesOf(book), placed);

    // Other bytes than the book's, and a cancelled read, learn nothing.
    final other = comic(
      'other.cbz',
      '<ComicInfo><Series>Star</Series><Manga>No</Manga></ComicInfo>',
    );
    expect(
      await t.library.learnSeriesFromOpened(
        book.id,
        other,
        CancellationToken(),
      ),
      isFalse,
    );
    final cancelled = CancellationToken()..cancel();
    await expectLater(
      t.library.learnSeriesFromOpened(book.id, path, cancelled),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
    expect(await stored(), before);
    expect(await seriesOf(book), placed);

    // The bytes the reader opened give it.
    expect(
      await t.library.learnSeriesFromOpened(book.id, path, CancellationToken()),
      isTrue,
    );
    expect(await stored(), {...before, 'comic_manga': true});
    expect(await seriesOf(book), runless);
    expect(
      await t.library.learnSeriesFromOpened(book.id, path, CancellationToken()),
      isFalse,
    );
  });

  test('a catalog write while an opened comic is read keeps both its facts '
      'and the Manga field the open learned', () async {
    final t = await TempLibrary.create(
      inspectors: const {BookFormat.cbz: CbzInspector(includeCover: false)},
    );
    String comic(String name, String info) {
      final archive = Archive()
        ..addFile(ArchiveFile.string('ComicInfo.xml', info))
        ..addFile(ArchiveFile.string('01.png', 'page'));
      final path = t.path(name);
      File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      return path;
    }

    final chapter = await t.importBook(
      comic(
        'star1.cbz',
        '<ComicInfo><Series>Star</Series><Number>1</Number><Writer>Ada</Writer>'
            '<Manga>Yes</Manga></ComicInfo>',
      ),
    );
    final path = comic(
      'star3.cbz',
      '<ComicInfo><Series>Star</Series><Volume>3</Volume><Writer>Ada</Writer>'
          '<Manga>Yes</Manga></ComicInfo>',
    );
    final volume = await t.importBook(path);
    await t.execute(
      '''UPDATE books SET publication_metadata =
        json_remove(publication_metadata, '\$.comic_manga') WHERE id = ?''',
      [volume.id],
    );
    final shelf = LibraryEditions(t.store);
    Future<String?> seriesOf(Book b) async {
      final page = await shelf.page(sources: []);
      final edition = page.editions.singleWhere(
        (e) => e.files.any((f) => f.book?.id == b.id),
      );
      return (await shelf.seriesOf(edition.id))?.id;
    }

    final run = await seriesOf(volume);
    final runless = await seriesOf(chapter);
    expect(run, isNot(runless));

    // A catalog pass writes the same book once the open's bytes are read
    // and before what they gave is kept.
    const catalog = '{"book_id":"work-1","series":[{"name":"Moon"}]}';
    Future<void>? write;
    final temporary = Directory.systemTemp;
    final learned = await IOOverrides.runZoned(
      () =>
          t.library.learnSeriesFromOpened(volume.id, path, CancellationToken()),
      getSystemTempDirectory: () {
        write ??= t.execute(
          '''UPDATE books SET publication_metadata = json_set(
            publication_metadata, '\$.catalog_series', json(?)) WHERE id = ?''',
          [catalog, volume.id],
        );
        return temporary;
      },
    );
    await write;
    expect(write, isNotNull);
    expect(learned, isTrue);
    final stored =
        jsonDecode(
              (await t.select(
                    'SELECT publication_metadata FROM books WHERE id = ?',
                    [volume.id],
                  )).single['publication_metadata']
                  as String,
            )
            as Map<String, dynamic>;
    expect(stored['comic_manga'], isTrue);
    expect(stored['catalog_series'], jsonDecode(catalog));
    expect(await seriesOf(volume), runless);
  });

  test('series backfill leaves oversized ComicInfo pending', () async {
    final t = await TempLibrary.create(
      inspectors: const {BookFormat.cbz: CbzInspector(includeCover: false)},
    );
    final legacy = <String, Object?>{
      'title': 'T',
      'contributors': ['Ada'],
      'identifiers': ['urn:uuid:01234567-89ab-cdef-0123-456789abcdef'],
      'language': null,
      'edition': null,
      'volume': '',
      'comic_series': 'Trail',
      'comic_number': '7',
      'comic_inspected': true,
    };
    final random = Random(7);
    final volume = String.fromCharCodes(
      List.generate(
        16383 - utf8.encode(jsonEncode(legacy)).length,
        (_) => 65 + random.nextInt(26),
      ),
    );
    legacy['volume'] = volume;
    final archive = Archive()
      ..addFile(ArchiveFile.string('01.png', 'page'))
      ..addFile(
        ArchiveFile.string(
          'ComicInfo.xml',
          '<ComicInfo><Title>T</Title><Writer>Ada, Bea</Writer><Volume>$volume</Volume>'
              '<Series>Trail</Series><Number>7</Number><Manga>Yes</Manga></ComicInfo>',
        ),
      );
    final file = File(t.path('limit.cbz'))
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final book = await t.importBook(file.path);
    Future<String> stored() async =>
        (await t.select('SELECT publication_metadata FROM books WHERE id = ?', [
              book.id,
            ])).single['publication_metadata']
            as String;
    expect(jsonDecode(await stored()), containsPair('comic_manga', true));

    Future<void> storeLegacy() => t.execute(
      'UPDATE books SET publication_metadata = ? WHERE id = ?',
      [jsonEncode(legacy), book.id],
    );
    await storeLegacy();
    expect(utf8.encode(await stored()), hasLength(16383));
    final changed = await t.library.backfillSeries(CancellationToken());
    expect(await stored(), jsonEncode(legacy));
    expect(changed, isFalse);

    // With space for Manga the same file is still eligible for backfill.
    legacy['identifiers'] = <String>[];
    // A pre-series record can have explicit contributors before ComicInfo
    // inspection was tracked. They take precedence over the file's writers.
    legacy.remove('comic_inspected');
    legacy['contributors'] = ['Ada', 'Cam'];
    await storeLegacy();
    expect(await t.library.backfillSeries(CancellationToken()), isTrue);
    expect(jsonDecode(await stored()), {
      ...legacy,
      'comic_inspected': true,
      'comic_manga': true,
    });
    expect(await t.library.backfillSeries(CancellationToken()), isFalse);

    // A row with no stored publication instead recovers separate writers
    // from the file rather than keeping the synthesized joined author.
    await t.execute(
      'UPDATE books SET publication_metadata = NULL WHERE id = ?',
      [book.id],
    );
    expect(book.author, 'Ada, Bea');
    expect(await t.library.backfillSeries(CancellationToken()), isTrue);
    expect(
      jsonDecode(await stored()),
      containsPair('contributors', ['Ada', 'Bea']),
    );
  });

  test(
    'series backfill keeps ComicInfo on a read failure and retries',
    () async {
      final t = await TempLibrary.create(
        inspectors: const {BookFormat.cbz: CbzInspector()},
      );
      final comic = ArchiveFile.string(
        'ComicInfo.xml',
        '<ComicInfo><Series>Trail</Series><Number>7</Number><Volume>3</Volume>'
            '<Writer>Ada</Writer><Manga>Yes</Manga></ComicInfo>',
      );
      // A chapter of the same series, which the volume joins once its
      // Manga field says yes.
      final chapterInfo = ArchiveFile.string(
        'ComicInfo.xml',
        '<ComicInfo><Series>Trail</Series><Number>1</Number><Writer>Ada</Writer>'
            '<Manga>Yes</Manga></ComicInfo>',
      );
      final path = t.path('series.cbz');
      final plainPath = t.path('plain.cbz');
      final chapterPath = t.path('chapter.cbz');
      for (final (file, info) in [
        (path, comic),
        (plainPath, null),
        (chapterPath, chapterInfo),
      ]) {
        final archive = Archive();
        if (info != null) archive.addFile(info); // First ZIP local entry.
        archive.addFile(ArchiveFile.string('01.png', 'page'));
        File(file).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      }
      final book = await t.importBook(path);
      final plain = await t.importBook(plainPath);
      final chapter = await t.importBook(chapterPath);
      await t.execute(
        '''UPDATE books SET publication_metadata =
      json_remove(publication_metadata, '\$.comic_manga') WHERE id != ?''',
        [chapter.id],
      );
      final shelf = LibraryEditions(t.store);
      Future<String?> seriesOf(Book book) async => (await shelf.seriesOf(
        (await shelf.find(bookId: book.id, sourceLocations: const []))!.id,
      ))?.id;
      final runless = await seriesOf(chapter);
      expect(runless, isNotNull);
      final placed = await seriesOf(book);
      expect(placed, isNot(runless));
      Future<Map<String, dynamic>> stored(Book book) async =>
          jsonDecode(
                (await t.select(
                      'SELECT publication_metadata FROM books WHERE id = ?',
                      [book.id],
                    )).single['publication_metadata']
                    as String,
              )
              as Map<String, dynamic>;
      final before = await stored(book);
      expect(before['comic_series'], 'Trail');
      expect(before['comic_number'], '7');
      expect(before['volume'], '3');
      expect(before['contributors'], ['Ada']);

      final zone = Zone.current;
      var failures = 0;
      Future<T> failComicInfoRead<T>(Future<T> Function() read) =>
          IOOverrides.runZoned(
            read,
            createFile: (name) {
              final file = zone.run(() => File(name));
              return p.basename(name) == p.basename(book.path) &&
                      file.existsSync()
                  ? _ComicInfoReadFailingFile(file, () => failures++)
                  : file;
            },
          );
      expect(
        await failComicInfoRead(
          () => t.library.backfillSeries(CancellationToken()),
        ),
        isTrue, // The later comic still finishes even though this one failed.
      );
      expect(failures, 1);
      expect(await stored(book), before);
      expect(await seriesOf(book), placed);
      expect(await stored(plain), containsPair('comic_manga', false));
      expect((await stored(plain))['comic_series'], isNull);

      // A missing file also leaves the volume where it was.
      final moved = File(book.path).renameSync(t.path('moved.cbz'));
      expect(await t.library.backfillSeries(CancellationToken()), isFalse);
      moved.renameSync(book.path);
      expect(await stored(book), before);
      expect(await seriesOf(book), placed);

      expect(await t.library.backfillSeries(CancellationToken()), isTrue);
      expect(await stored(book), {...before, 'comic_manga': true});
      expect(await seriesOf(book), runless);
      expect(await t.library.backfillSeries(CancellationToken()), isFalse);

      await failComicInfoRead(
        () => t.library.refreshMetadata(book.id, book.path),
      );
      expect(failures, 2);
      expect(await stored(book), {...before, 'comic_manga': true});
      expect(await t.library.get(book.id), book);
    },
  );

  test('a failed series backfill or refresh keeps the reader\'s collections, '
      'series corrections and sort', () async {
    final t = await TempLibrary.create(
      inspectors: const {BookFormat.cbz: CbzInspector()},
    );
    final shelf = LibraryEditions(t.store);
    Future<Book> comic(String name, String series, String number) {
      final path = t.path(name);
      File(path).writeAsBytesSync(
        ZipEncoder().encodeBytes(
          Archive()
            ..addFile(
              ArchiveFile.string(
                'ComicInfo.xml',
                '<ComicInfo><Series>$series</Series><Number>$number</Number>'
                    '<Writer>Ada</Writer><Manga>Yes</Manga></ComicInfo>',
              ),
            )
            ..addFile(ArchiveFile.string('01.png', name)),
        ),
      );
      return t.importBook(path);
    }

    final book = await comic('series.cbz', 'Trail', '7');
    // Two books ComicInfo puts in Road; the reader takes one out.
    final removed = await comic('removed.cbz', 'Road', '1');
    final stays = await comic('stays.cbz', 'Road', '2');
    // Pending again, so the backfill reads the files.
    await t.execute('''UPDATE books SET publication_metadata =
      json_remove(publication_metadata, '\$.comic_manga')''');
    final key = contentEditionKey(book.contentHash);
    final removedKey = contentEditionKey(removed.contentHash);
    final trail = (await shelf.seriesAssertions([key])).single;
    expect(trail.name, 'Trail');
    await shelf.rejectAssertion(trail);
    Future<String> cardOf(Book b) async => (await shelf.page(
      sourceLocations: [],
    )).editions.singleWhere((e) => e.files.single.book!.id == b.id).id;
    final road = (await shelf.seriesOf(await cardOf(removed)))!.id;
    expect((await shelf.seriesOf(await cardOf(stays)))!.id, road);
    await shelf.removeFromSeries(road, [removedKey]);
    Future<void> expectRemovedOut() async {
      expect(await shelf.seriesOf(await cardOf(removed)), isNull);
      expect(
        [
          for (final e in (await shelf.page(
            sourceLocations: [],
            seriesId: road,
          )).editions)
            e.files.single.book!.id,
        ],
        [stays.id],
      );
    }

    await expectRemovedOut();
    final series = await shelf.createSeries('Mine', [key]);
    await shelf.renameSeries(await shelf.seriesNaming(series), 'Given');
    final collection = await shelf.createCollection('Kept', files: [key]);
    const sort = CollectionSort(LibrarySort.recent, descending: true);
    await shelf.sortCollection(collection, sort);

    Future<List<Object?>> records() async => [
      for (final table in [
        'collections',
        'collection_members',
        'series_names',
        'series_given_names',
        'series_rejections',
        'series_file_corrections',
      ])
        await t.select('SELECT * FROM $table ORDER BY 1, 2'),
    ];
    Future<void> expectKept() async {
      expect((await shelf.seriesOf(await cardOf(book)))!.name, 'Given');
      final summary = await shelf.collection(collection, sourceLocations: []);
      expect(summary!.sort, sort);
      expect(
        [
          for (final e in (await shelf.collectionPage(
            collection,
            sourceLocations: [],
          )).editions)
            e.files.single.book!.id,
        ],
        [book.id],
      );
      expect((await shelf.seriesAssertions([key])).single.rejected, isTrue);
    }

    final before = await records();
    await expectKept();
    final zone = Zone.current;
    var failures = 0;
    Future<T> failComicInfoRead<T>(Future<T> Function() read) =>
        IOOverrides.runZoned(
          read,
          createFile: (name) {
            final file = zone.run(() => File(name));
            return [
                      book.path,
                      removed.path,
                    ].any((path) => p.basename(name) == p.basename(path)) &&
                    file.existsSync()
                ? _ComicInfoReadFailingFile(file, () => failures++)
                : file;
          },
        );
    await failComicInfoRead(
      () => t.library.backfillSeries(CancellationToken()),
    );
    for (final b in [book, removed]) {
      await failComicInfoRead(() => t.library.refreshMetadata(b.id, b.path));
    }
    expect(failures, 4);
    await expectRemovedOut();
    expect(await records(), before);
    await expectKept();
  });

  test(
    'the reader\'s edits while series backfill reads a file all stand',
    () async {
      final t = await TempLibrary.create(
        inspectors: const {BookFormat.cbz: CbzInspector()},
      );
      final shelf = LibraryEditions(t.store);
      Future<Book> comic(String name, String info) {
        final path = t.path(name);
        File(path).writeAsBytesSync(
          ZipEncoder().encodeBytes(
            Archive()
              ..addFile(ArchiveFile.string('ComicInfo.xml', info))
              ..addFile(ArchiveFile.string('01.png', name)),
          ),
        );
        return t.importBook(path);
      }

      final book = await comic(
        'series.cbz',
        '<ComicInfo><Series>Trail</Series><Number>7</Number>'
            '<Writer>Ada</Writer><Manga>Yes</Manga></ComicInfo>',
      );
      final other = await comic(
        'other.cbz',
        '<ComicInfo><Writer>Bea</Writer></ComicInfo>',
      );
      // Two books ComicInfo puts in Road: the reader takes one out and
      // names the series.
      Future<Book> road(String number) => comic(
        'road $number.cbz',
        '<ComicInfo><Series>Road</Series><Number>$number</Number>'
            '<Writer>Cy</Writer></ComicInfo>',
      );
      final removed = await road('1');
      final stays = await road('2');
      await t.execute('''UPDATE books SET publication_metadata =
      json_remove(publication_metadata, '\$.comic_manga')''');
      final key = contentEditionKey(book.contentHash);
      final otherKey = contentEditionKey(other.contentHash);
      final trail = (await shelf.seriesAssertions([key])).single;
      Future<String> cardOf(Book b) async => (await shelf.page(
        sourceLocations: [],
      )).editions.singleWhere((e) => e.files.single.book!.id == b.id).id;
      final roadSeries = (await shelf.seriesOf(await cardOf(stays)))!;
      expect(roadSeries.name, 'Road');
      expect((await shelf.seriesOf(await cardOf(removed)))!.id, roadSeries.id);
      const sort = CollectionSort(LibrarySort.author, descending: true);
      String? series;
      String? collection;
      Future<void> edit() async {
        await shelf.rejectAssertion(trail);
        series = await shelf.createSeries('Mine', [key]);
        await shelf.addToSeries(series!, [otherKey]);
        collection = await shelf.createCollection('Kept', files: [key]);
        await shelf.addToCollection(collection!, [otherKey]);
        await shelf.sortCollection(collection!, sort);
        await shelf.removeFromSeries(roadSeries.id, [
          contentEditionKey(removed.contentHash),
        ]);
        await shelf.renameSeries(
          await shelf.seriesNaming(roadSeries.id),
          'Given road',
        );
      }

      // The edits land after the backfill read the book's stored record
      // and before it writes what it read.
      final zone = Zone.current;
      var edited = false;
      final changed = await IOOverrides.runZoned(
        () => t.library.backfillSeries(CancellationToken()),
        createFile: (name) {
          final file = zone.run(() => File(name));
          return p.basename(name) == p.basename(book.path) && file.existsSync()
              ? _BeforeOpenFile(file, () async {
                  if (edited) return;
                  edited = true;
                  await zone.run(edit);
                })
              : file;
        },
      );
      expect(edited, isTrue);
      expect(changed, isTrue);
      // The reader's edits do not touch the book's record, so what the
      // backfill read is applied over them.
      for (final b in [book, other, removed, stays]) {
        final row = (await t.select(
          'SELECT publication_metadata FROM books WHERE id = ?',
          [b.id],
        )).single;
        expect(
          PublicationMetadata.decode(
            row['publication_metadata'] as String,
          ).comicManga,
          b == book ? isTrue : isFalse,
        );
      }
      expect((await shelf.seriesAssertions([key])).single.rejected, isTrue);
      for (final b in [book, other]) {
        expect((await shelf.seriesOf(await cardOf(b)))!.id, series);
      }
      // The removed book stays out of Road, which keeps its given name.
      expect(await shelf.seriesOf(await cardOf(removed)), isNull);
      final named = (await shelf.seriesOf(await cardOf(stays)))!;
      expect((named.id, named.name), (roadSeries.id, 'Given road'));
      expect(
        (await shelf.page(sourceLocations: [], seriesId: series)).editions,
        hasLength(2),
      );
      expect(
        (await shelf.collection(collection!, sourceLocations: []))!.sort,
        sort,
      );
      expect(
        [
          for (final e in (await shelf.collectionPage(
            collection!,
            sourceLocations: [],
          )).editions)
            e.files.single.book!.id,
        ],
        // By author, descending: Bea before Ada.
        [other.id, book.id],
      );
    },
  );

  group('import', () {
    test('reads the EPUB title, author and cover', () async {
      final t = await TempLibrary.create();
      final path = t.copyFixture('sample.epub', 'sample.epub');

      final book = await t.importBook(path);

      expect(book.format, BookFormat.epub);
      expect(book.title, 'Sample Book');
      expect(book.author, 'Test Author');
      expect(book.storageKind, StorageKind.referenced);
      expect(book.path, path);
      expect(book.originalPath, path);
      expect(
        book.contentHash,
        sha256.convert(File(path).readAsBytesSync()).toString(),
      );
      expect(book.fileSize, File(path).lengthSync());
      expect(book.progress, 0);
      expect(book.lastRead, isNull);
      expect(book.hasCover, isTrue);
      final cover = (await t.library.cover(book.id))!;
      expect(cover.sublist(0, 4), [0x89, 0x50, 0x4e, 0x47]);
      expect(await t.library.get(book.id), book);
    });

    test(
      'reads a comic\'s ComicInfo and first page, else its file name',
      () async {
        final t = await TempLibrary.create(
          inspectors: const {BookFormat.cbz: CbzInspector()},
        );
        String comic(String fixture, String name) {
          final target = File(t.path(name));
          File(
            p.join('..', '..', 'fixtures', 'cbz', fixture),
          ).copySync(target.path);
          return canonicalBookPath(target.path);
        }

        final manga = await t.importBook(comic('sample-manga.cbz', 'm.cbz'));
        expect(manga.format, BookFormat.cbz);
        expect(manga.title, 'Sample Manga');
        expect(manga.author, 'Test Author, Second Author');
        expect(manga.hasCover, isTrue);
        final cover = (await t.library.cover(manga.id))!;
        expect(cover.sublist(0, 4), [0x89, 0x50, 0x4e, 0x47]);

        final plain = await t.importBook(
          comic('sample-comic.cbz', 'Night Shift 03.CBZ'),
        );
        expect(plain.format, BookFormat.cbz);
        expect(plain.title, 'Night Shift 03');
        expect(plain.author, isNull);
        expect(plain.hasCover, isTrue);

        final broken = File(t.path('broken.cbz'))
          ..writeAsBytesSync([0x50, 0x4b, 0x03, 0x04, 1, 2, 3]);
        final item = await t.library.importFile(broken.path, managed: false);
        expect(item.book, isNull);
        expect(item.error, contains("cannot be read"));
      },
    );

    test(
      'RAR comics are detected without an extension and copied as CBR',
      () async {
        final t = await TempLibrary.create(
          inspectors: const {BookFormat.cbr: CbzInspector()},
        );
        for (final version in [4, 5]) {
          final path = File(
            '../../fixtures/cbr/sample-rar$version.cbr',
          ).copySync(t.path('download-$version')).path;
          expect(await detectBookFormat(path), BookFormat.cbr);
          expect(BookFormat.fromExtension('CBR'), BookFormat.cbr);
          final book = await t.importBook(path, managed: true);
          expect(book.format, BookFormat.cbr);
          expect(book.path, endsWith('.cbr'));
          expect(book.title, 'Sample Manga');
          expect(book.hasCover, isTrue);
          expect(
            await File(book.path).readAsBytes(),
            await File(path).readAsBytes(),
          );
        }
      },
    );

    test('keeps an EPUB\'s series as written, and older books unread', () async {
      final t = await TempLibrary.create();
      final source = ZipDecoder().decodeBytes(
        File(fixturePath('sample.epub')).readAsBytesSync(),
      );
      final archive = Archive();
      for (final file in source.files) {
        if (file.name != 'OEBPS/content.opf') {
          archive.addFile(file);
          continue;
        }
        archive.addFile(
          ArchiveFile.string(
            file.name,
            utf8
                .decode(file.content)
                .replaceFirst(
                  '<meta name="cover"',
                  '<meta property="belongs-to-collection" id="s">Saga</meta>'
                      '<meta refines="#s" property="collection-type">series'
                      '</meta><meta refines="#s" property="group-position">'
                      '1.10</meta><meta name="calibre:series" content="Saga"/>'
                      '<meta name="calibre:series_index" content="7"/>'
                      '<meta name="cover"',
                ),
          ),
        );
      }
      final path = t.path('saga.epub');
      File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      final book = await t.importBook(path);
      final stored = await t.store.read(
        (db) =>
            db
                    .select(
                      'SELECT publication_metadata FROM books WHERE id = ?',
                      [book.id],
                    )
                    .single
                    .columnAt(0)
                as String,
      );
      // The two sources stay apart, each position raw: 1.10 is not 1.1.
      expect(PublicationMetadata.decode(stored).epubSeries, [
        (
          source: EpubSeriesSource.epub3,
          name: 'Saga',
          position: '1.10',
          identifier: null,
        ),
        (
          source: EpubSeriesSource.calibre,
          name: 'Saga',
          position: '7',
          identifier: null,
        ),
      ]);
      // A plain EPUB is read as naming no series; a record from before
      // series were kept is not read yet.
      final plain = await t.importBook(t.copyFixture('sample.epub', 'p.epub'));
      final plainStored = await t.store.read(
        (db) =>
            db
                    .select(
                      'SELECT publication_metadata FROM books WHERE id = ?',
                      [plain.id],
                    )
                    .single
                    .columnAt(0)
                as String,
      );
      expect(PublicationMetadata.decode(plainStored).epubSeries, isEmpty);
      expect(
        PublicationMetadata.decode(
          jsonEncode({
            'title': 'T',
            'contributors': <String>[],
            'identifiers': <String>[],
          }),
        ).epubSeries,
        isNull,
      );
    });

    test(
      'takes PDF metadata from the host inspector, else the file name',
      () async {
        final withInspector = await TempLibrary.create();
        final pdf = withInspector.copyFixture('sample.pdf', 'Field Notes.pdf');
        expect((await withInspector.importBook(pdf)).title, 'Sample PDF');

        final without = await TempLibrary.create(
          inspectors: const {BookFormat.epub: EpubInspector()},
        );
        final book = await without.importBook(
          without.copyFixture('sample.pdf', 'Field Notes.pdf'),
        );
        expect(book.format, BookFormat.pdf);
        expect(book.title, 'Field Notes');
        expect(book.author, isNull);
        expect(book.hasCover, isFalse);
      },
    );

    test(
      'detects the format from content when there is no extension',
      () async {
        final t = await TempLibrary.create();
        final pdf = await t.importBook(t.copyFixture('sample.pdf', 'scan'));
        final epub = await t.importBook(t.copyFixture('sample.epub', 'novel'));

        expect(pdf.format, BookFormat.pdf);
        expect(epub.format, BookFormat.epub);
        final comic = File(t.path('Document 3'));
        File(
          p.join('..', '..', 'fixtures', 'cbz', 'sample-comic.cbz'),
        ).copySync(comic.path);
        expect(await detectBookFormat(comic.path), BookFormat.cbz);
        // A ZIP of anything but images is still no book.
        final notes = File(t.path('Document 4'))
          ..writeAsBytesSync(
            File(fixturePath('sample.epub')).readAsBytesSync().sublist(0, 4) +
                List.filled(64, 0),
          );
        expect(await detectBookFormat(notes.path), isNull);

        // Encryption marks a comic protected only when it lists pages.
        Uint8List encryptedZip(String name) {
          final data = [1, 2, 3];
          final local = ByteData(30)
            ..setUint32(0, 0x04034b50, Endian.little)
            ..setUint16(6, 1, Endian.little)
            ..setUint32(18, data.length, Endian.little)
            ..setUint32(22, data.length, Endian.little)
            ..setUint16(26, name.length, Endian.little);
          final central = ByteData(46)
            ..setUint32(0, 0x02014b50, Endian.little)
            ..setUint16(8, 1, Endian.little)
            ..setUint32(20, data.length, Endian.little)
            ..setUint32(24, data.length, Endian.little)
            ..setUint16(28, name.length, Endian.little);
          final directoryOffset = 30 + name.length + data.length;
          final end = ByteData(22)
            ..setUint32(0, 0x06054b50, Endian.little)
            ..setUint16(8, 1, Endian.little)
            ..setUint16(10, 1, Endian.little)
            ..setUint32(12, 46 + name.length, Endian.little)
            ..setUint32(16, directoryOffset, Endian.little);
          return Uint8List.fromList([
            ...local.buffer.asUint8List(),
            ...name.codeUnits,
            ...data,
            ...central.buffer.asUint8List(),
            ...name.codeUnits,
            ...end.buffer.asUint8List(),
          ]);
        }

        final lockedNotes = File(t.path('Document 5'))
          ..writeAsBytesSync(encryptedZip('notes.txt'));
        expect(await detectBookFormat(lockedNotes.path), isNull);
        final lockedComic = File(t.path('Document 6'))
          ..writeAsBytesSync(encryptedZip('page.jpg'));
        expect(await detectBookFormat(lockedComic.path), BookFormat.cbz);
      },
    );

    test('importing the same content returns the existing book', () async {
      final t = await TempLibrary.create();
      final first = t.copyFixture('sample.epub', 'first.epub');
      final second = t.copyFixture('sample.epub', 'second.epub');
      final book = await t.importBook(first);

      final again = await t.library.importFile(first, managed: false);
      final copy = await t.library.importFile(second, managed: false);

      expect(again.duplicate, isTrue);
      expect(again.book, book);
      expect(copy.duplicate, isTrue);
      expect(copy.book, book);
      expect(await t.count('books'), 1);
    });

    test('follows content that moved to a new path', () async {
      final t = await TempLibrary.create();
      final before = t.copyFixture('sample.epub', 'before.epub');
      final book = await t.importBook(before);
      await t.library.updateProgress(book.id, 0.4);
      final after = t.path('after.epub');
      File(before).renameSync(after);

      final moved = await t.library.importFile(after, managed: false);

      expect(moved.duplicate, isTrue);
      expect(moved.book!.id, book.id);
      expect(moved.book!.path, canonicalBookPath(after));
      expect(moved.book!.progress, 0.4);
      expect(await t.library.verifiedPath(book.id), canonicalBookPath(after));
    });

    test('rejects replaced content at an imported path', () async {
      final t = await TempLibrary.create();
      final path = t.copyFixture('sample.epub', 'book.epub');
      await t.importBook(path);
      File(
        path,
      ).writeAsBytesSync(withZipComment(File(path).readAsBytesSync(), 'x'));

      final item = await t.library.importFile(path, managed: false);

      expect(item.book, isNull);
      expect(item.error, contains('no longer match'));
    });

    test('opening checks that the file still holds the book', () async {
      final t = await TempLibrary.create();
      final path = t.copyFixture('sample.epub', 'book.epub');
      final book = await t.importBook(path);
      expect(await t.library.verifiedPath(book.id), path);

      File(
        path,
      ).writeAsBytesSync(withZipComment(File(path).readAsBytesSync(), 'x'));
      await expectLater(
        t.library.verifiedPath(book.id),
        throwsCoreError(CoreErrorKind.conflict, contains('no longer match')),
      );

      File(path).deleteSync();
      await expectLater(
        t.library.verifiedPath(book.id),
        throwsCoreError(CoreErrorKind.notFound, contains('missing')),
      );
      await expectLater(
        t.library.verifiedPath(book.id + 1),
        throwsCoreError(CoreErrorKind.notFound),
      );
    });

    test('reports unsupported and unreadable files', () async {
      final t = await TempLibrary.create();
      final text = t.path('notes.txt');
      File(text).writeAsStringSync('plain text');
      final broken = t.path('broken.epub');
      File(broken).writeAsStringSync('not a zip');

      final unsupported = await t.library.importFile(text, managed: false);
      final malformed = await t.library.importFile(broken, managed: false);
      final missing = await t.library.importFile(
        t.path('missing.pdf'),
        managed: false,
      );

      expect(unsupported.error, 'Unsupported format: .txt');
      expect(malformed.error, contains('cannot be read'));
      expect(missing.error, contains('does not exist'));
      expect(await t.count('books'), 0);
    });

    test('a batch continues after a failure and reports it', () async {
      final t = await TempLibrary.create();
      final missing = t.path('missing.epub');
      final good = t.copyFixture('sample.epub', 'good.epub');

      final report = await t.library.importPaths([
        missing,
        good,
      ], managed: false);

      expect(report.imported, 1);
      expect(report.failed, 1);
      expect(report.cancelled, isFalse);
      expect(report.items.map((item) => item.path), [missing, good]);
      expect(report.items.first.error, isNotNull);
      expect(report.items.last.book!.title, 'Sample Book');
    });

    test('a batch is bounded and rejects bad paths up front', () async {
      final t = await TempLibrary.create();

      await expectLater(
        t.library.importPaths(
          List.filled(maxSelectedImportPaths + 1, t.path('a.epub')),
          managed: false,
        ),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      await expectLater(
        t.library.importPaths([''], managed: false),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      await expectLater(
        t.library.importPaths(['x' * (maxBookPathBytes + 1)], managed: false),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
    });

    test('cancellation stops before the next file', () async {
      final t = await TempLibrary.create();
      final path = t.copyFixture('sample.epub', 'book.epub');
      final cancellation = CancellationToken()..cancel();

      final report = await t.library.importPaths(
        [path],
        managed: false,
        cancellation: cancellation,
      );

      expect(report.cancelled, isTrue);
      expect(report.imported, 0);
      expect(report.items, isEmpty);
      expect(await t.count('books'), 0);
    });

    test(
      'a managed import cancelled before its commit leaves nothing',
      () async {
        final cancellation = CancellationToken();
        final t = await TempLibrary.create(
          inspectors: {BookFormat.epub: _CancellingInspector(cancellation)},
        );
        final path = t.copyFixture('sample.epub', 'book.epub');

        final report = await t.library.importPaths(
          [path],
          managed: true,
          cancellation: cancellation,
        );

        expect(report.cancelled, isTrue);
        expect(await t.count('books'), 0);
        expect(t.managedEntries(), isEmpty);
      },
    );

    test('rejects oversized metadata', () async {
      final t = await TempLibrary.create(
        inspectors: {
          BookFormat.pdf: FakePdfInspector(
            title: 'x' * (maxBookMetadataBytes + 1),
          ),
        },
      );

      final item = await t.library.importFile(
        t.copyFixture('sample.pdf', 'book.pdf'),
        managed: false,
      );

      expect(item.error, contains('exceeds'));
    });
  });

  group('directory import', () {
    test('imports nested books and skips other files', () async {
      final t = await TempLibrary.create();
      t.copyFixture('sample.epub', 'shelf/novel.epub');
      t.copyFixture('sample.pdf', 'shelf/papers/paper.pdf');
      File(t.path('shelf/readme.txt')).writeAsStringSync('skip me');

      final report = await t.library.importDirectory(
        t.path('shelf'),
        managed: false,
      );

      expect(report.imported, 2);
      expect(report.failed, 0);
      expect(report.items.map((item) => p.basename(item.path)), [
        'novel.epub',
        'paper.pdf',
      ]);
    });

    test('does not follow directory cycles', () async {
      final t = await TempLibrary.create();
      t.copyFixture('sample.epub', 'shelf/a/book.epub');
      Link(t.path('shelf/a/loop')).createSync(t.path('shelf/a'));
      Link(t.path('shelf/a/root')).createSync(t.path('shelf'));

      final report = await t.library.importDirectory(
        t.path('shelf'),
        managed: false,
      );

      expect(report.imported, 1);
      expect(report.failed, 0);
    });

    test('follows symlinks only inside the selected folder', () async {
      final t = await TempLibrary.create();
      final outside = t.copyFixture('sample.pdf', 'outside/paper.pdf');
      t.copyFixture('sample.epub', 'shelf/book.epub');
      Link(t.path('shelf/outside.pdf')).createSync(outside);
      Link(t.path('shelf/outside-dir')).createSync(t.path('outside'));
      Link(t.path('shelf/alias.epub')).createSync(t.path('shelf/book.epub'));

      final report = await t.library.importDirectory(
        t.path('shelf'),
        managed: false,
      );

      expect(report.imported, 1);
      expect(
        report.items.single.path,
        canonicalBookPath(t.path('shelf/book.epub')),
      );
    });

    test('skips files that are not regular files', () async {
      final t = await TempLibrary.create();
      Directory(t.path('shelf')).createSync();
      final fifo = Process.runSync('mkfifo', [t.path('shelf/pipe.epub')]);
      if (fifo.exitCode != 0) markTestSkipped('mkfifo is unavailable');
      t.copyFixture('sample.pdf', 'shelf/paper.pdf');

      final report = await t.library.importDirectory(
        t.path('shelf'),
        managed: false,
      );

      expect(report.imported, 1);
      expect(report.failed, 0);
    });

    test('reports each failing book and keeps the rest', () async {
      final t = await TempLibrary.create();
      t.copyFixture('sample.epub', 'shelf/good.epub');
      File(t.path('shelf/bad.epub')).writeAsStringSync('not a zip');

      final report = await t.library.importDirectory(
        t.path('shelf'),
        managed: false,
      );

      expect(report.imported, 1);
      expect(report.failed, 1);
      expect(report.items.first.path, endsWith('bad.epub'));
      expect(report.items.first.error, isNotNull);
    });

    test('a missing folder or one cancelled before any book throws', () async {
      final t = await TempLibrary.create();
      t.copyFixture('sample.epub', 'shelf/good.epub');

      await expectLater(
        t.library.importDirectory(t.path('missing'), managed: false),
        throwsCoreError(CoreErrorKind.notFound),
      );
      await expectLater(
        t.library.importDirectory(
          t.path('shelf'),
          managed: false,
          cancellation: CancellationToken()..cancel(),
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      expect(await t.count('books'), 0);
    });
  });

  group('page', () {
    late TempLibrary t;
    late Book epub;
    late Book pdf;

    setUp(() async {
      t = await TempLibrary.create();
      epub = await t.importBook(t.copyFixture('sample.epub', 'a.epub'));
      pdf = await t.importBook(t.copyFixture('sample.pdf', 'b.pdf'));
    });

    Future<List<int>> ids({
      String? query,
      BookFormat? format,
      int limit = 100,
      int offset = 0,
    }) async => [
      for (final book in (await t.library.page(
        query: query,
        format: format,
        limit: limit,
        offset: offset,
      )).books)
        book.id,
    ];

    test('orders by last read, then most recently added', () async {
      expect(await ids(), [pdf.id, epub.id]);

      await t.library.updateProgress(epub.id, 0.5);

      expect(await ids(), [epub.id, pdf.id]);
    });

    test('hides books whose standing audience is adult, when asked', () async {
      Map<String, Object?> genres(String source, List<String> ids) => {
        'source': source,
        'taxonomy_version': 1,
        'aliases': 'h',
        'ids': ids,
      };
      String metadata(List<Map<String, Object?>> genres) => jsonEncode({
        'title': null,
        'contributors': [],
        'identifiers': [],
        'language': null,
        'edition': null,
        'volume': null,
        'genres': genres,
      });
      await t.executeMany(
        'UPDATE books SET publication_metadata = ? WHERE id = ?',
        [
          [
            metadata([
              genres('file', ['romance', 'adult']),
            ]),
            epub.id,
          ],
          // Another source's assertion does not count.
          [
            metadata([
              genres('other', ['adult']),
              genres('file', ['romance']),
            ]),
            pdf.id,
          ],
        ],
      );
      await t.library.updateProgress(epub.id, 0.5);
      expect(await ids(), [epub.id, pdf.id]);
      final hidden = await t.library.page(hideAdult: true);
      expect([for (final book in hidden.books) book.id], [pdf.id]);
      expect(hidden.continueReading, isNull);

      // The audience that stands decides (RFD 25): the reader's correction,
      // then the catalog's audiences, then the file's own.
      Future<List<int>> visible() async => [
        for (final book in (await t.library.page(hideAdult: true)).books)
          book.id,
      ];
      final corrected = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: GenreAliasTable.parse(
          File('../../assets/genres/aliases.json').readAsStringSync(),
          File('../../assets/genres/taxonomy.json').readAsStringSync(),
        ),
      );
      await t.execute(
        'UPDATE books SET publication_metadata = ? WHERE id = ?',
        [
          metadata([
            genres('file', ['romance', 'adult']),
            {
              'source': 'catalog',
              'taxonomy_version': 1,
              'book_id': 'gutenberg:1',
              'ids': ['romance', 'children'],
              'kinds': ['genre', 'audience'],
            },
          ]),
          epub.id,
        ],
      );
      expect(await visible(), [epub.id, pdf.id]);
      await corrected.setGenreCorrection(pdf.contentHash, 'audience', [
        'adult',
      ]);
      expect(await visible(), [epub.id]);
      // A correction to another kind leaves the catalog's audience standing.
      await corrected.setGenreCorrection(epub.contentHash, 'genre', ['humor']);
      expect(await visible(), [epub.id]);
      await corrected.setGenreCorrection(epub.contentHash, 'audience', [
        'adult',
      ]);
      expect(await visible(), isEmpty);
      // An empty correction says no audience at all, so nothing is adult;
      // dropping a correction lets the catalog's audience stand again.
      await corrected.setGenreCorrection(pdf.contentHash, 'audience', []);
      await corrected.setGenreCorrection(epub.contentHash, 'audience', null);
      expect(await visible(), [epub.id, pdf.id]);
    });

    test('sorts by title and by author, with authorless books last', () async {
      await t.executeMany(
        '''INSERT INTO books (title, author, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES (?, ?, 'pdf', ?, 'referenced', ?, ?, 1)''',
        [
          ['alpha', 'Zola', '/books/a.pdf', '/books/a.pdf', 'a' * 64],
          ['Omega', null, '/books/o.pdf', '/books/o.pdf', '0' * 64],
        ],
      );
      final books = {
        for (final book in (await t.library.page()).books) book.title: book.id,
      };

      final byTitle = await t.library.page(sort: LibrarySort.title);
      final byAuthor = await t.library.page(sort: LibrarySort.author);

      expect(
        [for (final book in byTitle.books) book.title],
        orderedEquals(
          [...books.keys]
            ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())),
        ),
      );
      expect(byAuthor.books.first.author, 'Test Author');
      expect(byAuthor.books[1].author, 'Zola');
      expect(
        byAuthor.books.skip(2).map((book) => book.author),
        everyElement(isNull),
      );
    });

    test('ignores the case of accented letters when sorting', () async {
      // SQLite's NOCASE folds only ASCII, which would put `École` before
      // `éclair` and `Éric` before `émile`.
      await t.executeMany(
        '''INSERT INTO books (title, author, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES (?, ?, 'pdf', ?, 'referenced', ?, ?, 1)''',
        [
          ['École', 'émile', '/books/e1.pdf', '/books/e1.pdf', '1' * 64],
          ['éclair', 'Éric', '/books/e2.pdf', '/books/e2.pdf', '2' * 64],
        ],
      );

      final byTitle = await t.library.page(sort: LibrarySort.title);
      final byAuthor = await t.library.page(sort: LibrarySort.author);

      expect([
        for (final book in byTitle.books) book.title,
      ], containsAllInOrder(['éclair', 'École']));
      expect([
        for (final book in byAuthor.books) book.author,
      ], containsAllInOrder(['émile', 'Éric']));
    });

    test('counts the whole library and finds the book to continue', () async {
      final unread = await t.library.page(format: BookFormat.pdf);
      expect(unread.bookCount, 2);
      expect(unread.continueReading, isNull);

      await t.library.updateProgress(epub.id, 0.5);
      await t.library.updateProgress(pdf.id, 1);
      final page = await t.library.page(
        format: BookFormat.pdf,
        sort: LibrarySort.title,
      );

      expect(page.bookCount, 2);
      // A finished book is not continued, even though it was read last; the
      // filter and the order do not hide the book either.
      expect(page.continueReading?.id, epub.id);
    });

    test('searches title and author, case-insensitively', () async {
      expect(await ids(query: 'sample book'), [epub.id]);
      expect(await ids(query: 'TEST AUTHOR'), [epub.id]);
      expect(await ids(query: 'sample'), [pdf.id, epub.id]);
      expect(await ids(query: '%'), isEmpty);
      expect(await ids(query: '_'), isEmpty);
      expect(await ids(query: ''), [pdf.id, epub.id]);
    });

    test('filters by format and combines filters', () async {
      expect(await ids(format: BookFormat.epub), [epub.id]);
      expect(await ids(format: BookFormat.pdf), [pdf.id]);
      expect(await ids(query: 'book', format: BookFormat.pdf), isEmpty);
    });

    test('pages are bounded', () async {
      final first = await t.library.page(limit: 1);
      final second = await t.library.page(limit: 1, offset: 1);

      expect(first.books.single.id, pdf.id);
      expect(first.hasMore, isTrue);
      expect(second.books.single.id, epub.id);
      expect(second.hasMore, isFalse);
    });

    test('caps the page size and rejects bad requests', () async {
      await t.executeMany(
        '''INSERT INTO books (title, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES (?, 'pdf', ?, 'referenced', ?, ?, 1)''',
        [
          for (var i = 0; i < maxLibraryPageSize + 5; i++)
            [
              'Book $i',
              '/books/$i.pdf',
              '/books/$i.pdf',
              '$i'.padLeft(64, '0'),
            ],
        ],
      );

      final page = await t.library.page(limit: maxLibraryPageSize * 2);

      expect(page.books, hasLength(maxLibraryPageSize));
      expect(page.hasMore, isTrue);
      await expectLater(
        t.library.page(query: 'x' * (maxLibraryQueryBytes + 1)),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      await expectLater(
        t.library.page(limit: 0),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      await expectLater(
        t.library.page(offset: -1),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
    });

    test('library order uses an index', () async {
      final plan = (await t.select(
        '''EXPLAIN QUERY PLAN SELECT id FROM books WHERE format = 'pdf'
           ORDER BY last_read DESC, date_added DESC, id DESC LIMIT 10''',
      )).map((row) => row['detail'] as String).join('\n');

      expect(plan, contains('books_format_library_order_idx'));
      expect(plan, isNot(contains('TEMP B-TREE')));
    });
  });

  group('progress', () {
    test('records clamped progress and the reading time', () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(t.copyFixture('sample.epub', 'a.epub'));

      await t.library.updateProgress(book.id, 0.25);
      final read = (await t.library.get(book.id))!;
      await t.library.updateProgress(book.id, 7);

      expect(read.progress, 0.25);
      expect(read.lastRead, isNotNull);
      expect((await t.library.get(book.id))!.progress, 1);
    });

    test('rejects non-finite values and unknown books', () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(t.copyFixture('sample.epub', 'a.epub'));

      for (final value in [double.nan, double.infinity, -double.infinity]) {
        await expectLater(
          t.library.updateProgress(book.id, value),
          throwsCoreError(CoreErrorKind.invalidRequest),
        );
      }
      await expectLater(
        t.library.updateProgress(book.id + 1, 0.5),
        throwsCoreError(CoreErrorKind.notFound),
      );
      expect((await t.library.get(book.id))!.progress, 0);
    });
  });

  group('managed copies', () {
    // The managed directory may not exist yet, so its existing parent is
    // resolved instead (macOS's /tmp is a symlink to /private/tmp).
    String managedPath(TempLibrary t, String source, String extension) =>
        p.join(
          canonicalBookPath(p.dirname(t.managedDirectory)),
          p.basename(t.managedDirectory),
          '${sha256.convert(File(source).readAsBytesSync())}.$extension',
        );

    test('survive the source being removed', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final expected = managedPath(t, source, 'epub');

      final book = await t.importBook(source, managed: true);
      File(source).deleteSync();

      expect(book.storageKind, StorageKind.managed);
      expect(book.path, expected);
      expect(book.originalPath, source);
      expect(book.title, 'Sample Book');
      expect(await t.library.verifiedPath(book.id), expected);
      expect(t.managedEntries().map((e) => canonicalBookPath(e.path)), [
        expected,
      ]);
    });

    test('use the source file name for fallback metadata', () async {
      final t = await TempLibrary.create(
        inspectors: const {BookFormat.pdf: FakePdfInspector()},
      );

      final book = await t.importBook(
        t.copyFixture('sample.pdf', 'Field Notes.pdf'),
        managed: true,
      );

      expect(book.title, 'Field Notes');
    });

    test('a managed import adopts a referenced book', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final referenced = await t.importBook(source);
      await t.library.updateProgress(referenced.id, 0.3);

      final item = await t.library.importFile(source, managed: true);

      expect(item.duplicate, isTrue);
      expect(item.book!.id, referenced.id);
      expect(item.book!.storageKind, StorageKind.managed);
      expect(item.book!.path, managedPath(t, source, 'epub'));
      expect(item.book!.progress, 0.3);
      expect(File(source).existsSync(), isTrue);
    });

    test('a corrupt existing copy is repaired', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final book = await t.importBook(source, managed: true);
      File(book.path).writeAsStringSync('corrupt');

      final again = await t.importBook(source, managed: true);

      expect(again.id, book.id);
      expect(
        File(again.path).readAsBytesSync(),
        File(source).readAsBytesSync(),
      );
      expect(t.managedEntries(), hasLength(1));
    });

    test(
      'a copy location owned by a referenced book is not replaced',
      () async {
        final t = await TempLibrary.create();
        final source = t.copyFixture('sample.epub', 'source.epub');
        final destination = managedPath(t, source, 'epub');
        Directory(t.managedDirectory).createSync();
        File(source).copySync(destination);
        // A referenced import of a private copy path is refused, so the owner
        // is written directly, as an older library could have left it.
        final refused = await t.library.importFile(destination, managed: false);
        expect(refused.error, contains("library's private copies"));
        final hash = sha256.convert(File(source).readAsBytesSync()).toString();
        final referencedId = await t.execute(
          '''INSERT INTO books (title, format, file_path, storage_kind,
               original_path, content_hash, file_size)
             VALUES ('Owner', 'epub', ?, 'referenced', ?, ?, ?)''',
          [destination, destination, hash, File(source).lengthSync()],
        );
        final referenced = (await t.library.get(referencedId))!;
        File(destination).writeAsStringSync('referenced owner bytes');

        final item = await t.library.importFile(source, managed: true);

        expect(item.error, contains('belongs to another library book'));
        expect(File(destination).readAsStringSync(), 'referenced owner bytes');
        expect(
          (await t.library.get(referenced.id))!.storageKind,
          StorageKind.referenced,
        );
        expect(t.managedEntries(), hasLength(1));
      },
    );

    test('concurrent identical imports return the same book', () async {
      final t = await TempLibrary.create();
      final sources = [
        for (final name in ['first', 'second', 'third', 'fourth'])
          t.copyFixture('sample.epub', '$name.epub'),
      ];

      final items = await Future.wait([
        for (final source in sources)
          t.library.importFile(source, managed: true),
      ]);

      expect(items.map((item) => item.book?.id).toSet(), hasLength(1));
      expect(items.where((item) => !item.duplicate), hasLength(1));
      expect(await t.count('books'), 1);
      expect(t.managedEntries(), hasLength(1));
    });

    test('removing a managed book deletes its copy', () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'source.epub'),
        managed: true,
      );

      final outcome = await t.library.remove(book.id);

      expect(outcome.removed, isTrue);
      expect(outcome.managedFileDeletionPending, isFalse);
      expect(await t.library.get(book.id), isNull);
      expect(t.managedEntries(), isEmpty);
      expect(await t.count('managed_file_deletion_debt'), 0);
      expect((await t.library.remove(book.id)).removed, isFalse);
    });

    test('removing a referenced book never deletes the original', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final book = await t.importBook(source);

      final outcome = await t.library.remove(book.id);

      expect(outcome.removed, isTrue);
      expect(File(source).existsSync(), isTrue);
      expect(await t.count('managed_file_deletion_debt'), 0);
    });

    test('a failed deletion is reported and retried durably', () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'source.epub'),
        managed: true,
      );
      _blockDeletion(book.path);

      final outcome = await t.library.remove(book.id);

      expect(outcome.removed, isTrue);
      expect(outcome.managedFileDeletionPending, isTrue);
      expect(await t.library.get(book.id), isNull);
      expect(await t.count('managed_file_deletion_debt'), 1);
      expect(await t.library.retryManagedFileDeletions(), (
        cleared: 0,
        pending: 1,
      ));

      // A new process picks up the debt.
      await t.store.close();
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final library = Library(reopened, managedDirectory: t.managedDirectory);
      Directory(book.path).deleteSync(recursive: true);
      File(t.path('source.epub')).copySync(book.path);

      expect(await library.retryManagedFileDeletions(), (
        cleared: 1,
        pending: 0,
      ));
      expect(t.managedEntries(), isEmpty);
      expect(await countRows(reopened, 'managed_file_deletion_debt'), 0);
    });

    test('a deletion never removes a path a book uses again', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final managed = await t.importBook(source, managed: true);
      _blockDeletion(managed.path);
      await t.library.remove(managed.id);
      Directory(managed.path).deleteSync(recursive: true);
      File(source).copySync(managed.path);
      final shared = await t.execute(
        '''INSERT INTO books (title, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES ('Shared', 'epub', ?, 'referenced', ?, ?, 1)''',
        [managed.path, managed.path, 'a' * 64],
      );

      expect(await t.library.retryManagedFileDeletions(), (
        cleared: 0,
        pending: 1,
      ));
      expect(File(managed.path).existsSync(), isTrue);

      await t.library.remove(shared);
      expect(await t.library.retryManagedFileDeletions(), (
        cleared: 1,
        pending: 0,
      ));
      expect(File(managed.path).existsSync(), isFalse);
    });

    test('reimporting a removed copy reclaims it', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final first = await t.importBook(source, managed: true);
      _blockDeletion(first.path);
      await t.library.remove(first.id);
      Directory(first.path).deleteSync(recursive: true);

      final again = await t.importBook(source, managed: true);

      expect(again.path, first.path);
      expect(await t.count('managed_file_deletion_debt'), 0);
      expect(await t.library.retryManagedFileDeletions(), (
        cleared: 0,
        pending: 0,
      ));
      expect(await t.library.verifiedPath(again.id), first.path);
    });

    test('deletion removes a symlink without following it', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final book = await t.importBook(source, managed: true);
      final target = t.copyFixture('sample.pdf', 'target.pdf');
      File(book.path).deleteSync();
      Link(book.path).createSync(target);

      final outcome = await t.library.remove(book.id);

      expect(outcome.managedFileDeletionPending, isFalse);
      expect(t.managedEntries(), isEmpty);
      expect(File(target).existsSync(), isTrue);
    });

    test(
      'deletion debt outside the managed directory is never acted on',
      () async {
        final t = await TempLibrary.create();
        final outside = t.copyFixture('sample.epub', 'outside.epub');
        Directory(t.managedDirectory).createSync();
        await t.execute(
          '''INSERT INTO managed_file_deletion_debt (file_path, managed_dir)
             VALUES (?, ?)''',
          [outside, canonicalBookPath(t.managedDirectory)],
        );

        expect(await t.library.retryManagedFileDeletions(), (
          cleared: 0,
          pending: 1,
        ));
        expect(File(outside).existsSync(), isTrue);
      },
    );

    test('a managed directory replaced by a symlink never redirects deletion '
        'or publication', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final book = await t.importBook(source, managed: true);
      final name = p.basename(book.path);
      // The person's folder holds a file with the copy's name; the managed
      // directory is moved away and replaced by a link to that folder.
      final documents = Directory(t.path('documents'))..createSync();
      final userFile = File(p.join(documents.path, name))
        ..writeAsStringSync('the person\'s own file');
      Directory(t.managedDirectory).renameSync(t.path('moved-books'));
      Link(t.managedDirectory).createSync(documents.path);

      // The book's copy now looks damaged; repairing it would replace the
      // person's file.
      final reimport = await t.library.importFile(source, managed: true);
      final outcome = await t.library.remove(book.id);
      await t.library.retryManagedFileDeletions();
      final fresh = await t.library.importFile(source, managed: true);

      for (final item in [reimport, fresh]) {
        expect(item.book, isNull);
        expect(item.error, contains('no longer resolves'));
      }
      expect(outcome.removed, isTrue);
      expect(outcome.managedFileDeletionPending, isTrue);
      expect(await t.library.get(book.id), isNull);
      expect(await t.count('managed_file_deletion_debt'), 1);
      expect(userFile.readAsStringSync(), 'the person\'s own file');
      expect(documents.listSync().map((e) => p.basename(e.path)), [name]);
      expect(File(p.join(t.path('moved-books'), name)).existsSync(), isTrue);
    });

    test('removal commits without a usable managed directory and never '
        'deletes', () async {
      final t = await TempLibrary.create();
      final referenced = await t.importBook(
        t.copyFixture('sample.pdf', 'referenced.pdf'),
      );
      final source = t.copyFixture('sample.epub', 'source.epub');
      final managed = await t.importBook(source, managed: true);
      final name = p.basename(managed.path);
      // The managed directory's path is taken by a regular file.
      Directory(t.managedDirectory).renameSync(t.path('moved-books'));
      File(t.managedDirectory).writeAsStringSync('not a folder');

      final referencedOutcome = await t.library.remove(referenced.id);
      final managedOutcome = await t.library.remove(managed.id);
      final item = await t.library.importFile(source, managed: true);

      expect(referencedOutcome.removed, isTrue);
      expect(referencedOutcome.managedFileDeletionPending, isFalse);
      expect(managedOutcome.removed, isTrue);
      expect(managedOutcome.managedFileDeletionPending, isTrue);
      expect(await t.library.get(managed.id), isNull);
      expect(await t.count('managed_file_deletion_debt'), 1);
      expect(item.error, contains('not usable'));
      await expectLater(
        t.library.retryManagedFileDeletions(),
        throwsCoreError(CoreErrorKind.inaccessible),
      );
      expect(File(p.join(t.path('moved-books'), name)).existsSync(), isTrue);
      expect(File(t.managedDirectory).readAsStringSync(), 'not a folder');
    });

    test('a managed directory redirected mid-import keeps what the new '
        'target holds', () async {
      final t = await TempLibrary.create(
        inspectors: const {BookFormat.pdf: _RedirectingInspector()},
      );
      final source = t.copyFixture('sample.pdf', 'source.pdf');

      final item = await t.library.importFile(source, managed: true);

      expect(item.book, isNull);
      expect(item.error, contains('no longer resolves'));
      final entries = Directory(t.path('documents')).listSync();
      expect(entries, hasLength(1));
      expect(
        File(entries.single.path).readAsStringSync(),
        'the person\'s own file',
      );
    });

    test('debt recorded in another directory stays pending', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final book = await t.importBook(source, managed: true);
      // The same database used with another managed directory.
      final elsewhere = Library(
        t.store,
        managedDirectory: t.path('other-books'),
      );

      final outcome = await elsewhere.remove(book.id);

      expect(outcome.managedFileDeletionPending, isTrue);
      expect(await elsewhere.retryManagedFileDeletions(), (
        cleared: 0,
        pending: 1,
      ));
      expect(File(book.path).existsSync(), isTrue);
      expect(await t.library.retryManagedFileDeletions(), (
        cleared: 1,
        pending: 0,
      ));
      expect(File(book.path).existsSync(), isFalse);
    });

    test('a crash before the commit leaves no lasting orphan', () async {
      final t = await TempLibrary.create();
      final kept = await t.importBook(
        t.copyFixture('sample.epub', 'kept.epub'),
        managed: true,
      );
      // What an import killed between publishing and committing, and a
      // publish killed while a damaged copy was set aside, leave behind.
      final orphan = File(p.join(t.managedDirectory, '${'b' * 64}.pdf'))
        ..writeAsStringSync('orphan');
      final damaged = File(
        p.join(t.managedDirectory, '.shosai-damaged-1-2-3.tmp'),
      )..writeAsStringSync('damaged');
      final activeStage = File(
        p.join(t.managedDirectory, '.shosai-import-1-2-3.tmp'),
      )..writeAsStringSync('an import still copying');

      await t.library.retryManagedFileDeletions();

      expect(orphan.existsSync(), isFalse);
      expect(damaged.existsSync(), isFalse);
      expect(activeStage.existsSync(), isTrue);
      expect(await t.library.verifiedPath(kept.id), kept.path);
    });

    test(
      'two libraries over one directory never delete a reclaimed copy',
      () async {
        final t = await TempLibrary.create();
        final other = Library(t.store, managedDirectory: t.managedDirectory);
        final source = t.copyFixture('sample.epub', 'source.epub');
        for (var round = 0; round < 20; round++) {
          final book = await t.importBook(source, managed: true);
          final results = await Future.wait([
            t.library.remove(book.id),
            other.importFile(source, managed: true),
          ]);
          final item = results[1] as ImportItem;
          final again = item.book;
          if (again == null) {
            // The import joined the book the removal took away: refused,
            // and nothing it published is left owned.
            expect(item.error, contains('library changed'));
          } else {
            // A committed import's copy is never deleted under it.
            expect(await t.library.verifiedPath(again.id), again.path);
            await t.library.remove(again.id);
          }
          await t.library.retryManagedFileDeletions();
          expect(t.managedEntries(), isEmpty);
        }
      },
    );

    test(
      'libraries over one directory through a symlink alias share its lock',
      () async {
        final t = await TempLibrary.create();
        Directory(t.managedDirectory).createSync();
        final root = canonicalBookPath(t.managedDirectory);
        final lockFile = p.join(root, '.shosai-lock');
        final alias = t.path('alias');
        Link(alias).createSync(t.managedDirectory);
        final aliased = Library(t.store, managedDirectory: alias);
        // Another process holds the directory's file lock, so the first
        // library to take the in-isolate lock waits on it with the lock file
        // open. The other, sharing that lock, must not open the file: in one
        // process its file lock would be granted at once.
        final holder = await _holdFileLock(t, lockFile);
        // Not following links: an fd (the listing's own, say) can close
        // mid-listing, and resolving its gone link would throw.
        int openLockFiles() => [
          for (final entry in Directory(
            '/proc/self/fd',
          ).listSync(followLinks: false))
            if (_linkTarget(entry.path) == lockFile) entry,
        ].length;

        final retries = [
          t.library.retryManagedFileDeletions(),
          aliased.retryManagedFileDeletions(),
        ];
        while (openLockFiles() == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final whileHeld = openLockFiles();
        await holder.stdin.close();
        await Future.wait(retries);

        expect(whileHeld, 1);
        expect(await holder.exitCode, 0);
      },
      skip: Platform.isLinux ? false : 'reads /proc/self/fd',
    );

    test('follow the data directory when it moves, as iOS moves an '
        "app's container on every install", () async {
      final t = await TempLibrary.create();
      final before = p.join(t.directory.path, 'before');
      final after = p.join(t.directory.path, 'after');
      var store = await Store.open(p.join(before, 'library.sqlite3'));
      var library = Library(
        store,
        managedDirectory: p.join(before, 'books'),
        inspectors: const {BookFormat.epub: EpubInspector()},
      );
      Future<Book> import(String path, {required bool managed}) async =>
          (await library.importFile(path, managed: managed)).book!;
      final epub = await import(
        t.copyFixture('sample.epub', 'sample.epub'),
        managed: true,
      );
      final pdf = await import(
        t.copyFixture('sample.pdf', 'sample.pdf'),
        managed: true,
      );
      final edition = t.copyFixture('sample.epub', 'edition.epub');
      File(edition).writeAsBytesSync(
        withZipComment(File(edition).readAsBytesSync(), 'edition'),
      );
      final referenced = await import(edition, managed: false);
      // A removed book's copy whose deletion has not finished, recorded in
      // the directory as it was.
      final removed = File(p.join(p.dirname(pdf.path), '${'d' * 64}.pdf'))
        ..writeAsStringSync('removed');
      await executeSql(
        store,
        '''INSERT INTO managed_file_deletion_debt (file_path, managed_dir)
           VALUES (?, ?)''',
        [
          [removed.path, p.dirname(removed.path)],
        ],
      );
      await store.close();

      // The new container holds the same files under another path, and the
      // old one is gone.
      Directory(before).renameSync(after);
      store = await Store.open(p.join(after, 'library.sqlite3'));
      addTearDown(store.close);
      library = Library(store, managedDirectory: p.join(after, 'books'));
      await library.retryManagedFileDeletions();

      final root = canonicalBookPath(p.join(after, 'books'));
      for (final book in [epub, pdf]) {
        final path = p.join(root, p.basename(book.path));
        expect(await library.verifiedPath(book.id), path);
        expect((await library.get(book.id))!.path, path);
      }
      expect(await library.verifiedPath(referenced.id), referenced.path);
      expect(
        [
          for (final entry in Directory(root).listSync())
            if (p.basename(entry.path) != '.shosai-lock')
              p.basename(entry.path),
        ]..sort(),
        [p.basename(epub.path), p.basename(pdf.path)]..sort(),
      );
      expect(await countRows(store, 'managed_file_deletion_debt'), 0);
    });

    test('the orphan sweep keeps a copy whose content a book holds, '
        'wherever the book is recorded', () async {
      final t = await TempLibrary.create();
      await t.library.retryManagedFileDeletions();
      final root = canonicalBookPath(t.managedDirectory);
      // The book is recorded in a directory that still exists, so it does
      // not follow its content; the copy named by that content stays.
      final elsewhere = Directory(t.path('elsewhere'))..createSync();
      final hash = 'c' * 64;
      final recorded = File(p.join(elsewhere.path, '$hash.pdf'))
        ..writeAsStringSync('book');
      final copy = File(p.join(root, '$hash.pdf'))..writeAsStringSync('book');
      final orphan = File(p.join(root, '${'e' * 64}.pdf'))
        ..writeAsStringSync('orphan');
      await t.execute(
        '''INSERT INTO books (title, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES ('Elsewhere', 'pdf', ?1, 'managed', ?1, ?2, 4)''',
        [recorded.path, hash],
      );

      await t.library.retryManagedFileDeletions();

      expect(copy.existsSync(), isTrue);
      expect(recorded.existsSync(), isTrue);
      expect(orphan.existsSync(), isFalse);
    });

    test('migrated deletion debts keep content owned at another path', () async {
      for (final (fixture, format) in [
        ('sample.pdf', 'pdf'),
        (
          p.join('..', '..', '..', '..', 'fixtures', 'cbz', 'sample-comic.cbz'),
          'cbz',
        ),
      ]) {
        for (final managed in [true, false]) {
          for (final damaged in [false, true]) {
            final t = await TempLibrary.create();
            await t.library.retryManagedFileDeletions();
            final source = t.copyFixture(fixture, 'source.$format');
            final bytes = File(source).readAsBytesSync();
            final elsewhere = Library(
              t.store,
              managedDirectory: t.path('elsewhere'),
            );
            final book = (await elsewhere.importFile(
              source,
              managed: managed,
            )).book!;
            final copy = File(
              p.join(t.managedDirectory, '${book.contentHash}.$format'),
            );
            File(book.path).copySync(copy.path);
            if (damaged) File(book.path).writeAsStringSync('damaged');
            final oldRoot = t.path('gone/books');
            await t.execute(
              '''INSERT INTO managed_file_deletion_debt (file_path, managed_dir)
               VALUES (?, ?)''',
              [p.join(oldRoot, p.basename(copy.path)), oldRoot],
            );

            for (var retry = 0; retry < 2; retry++) {
              await t.library.retryManagedFileDeletions();
              expect(
                copy.readAsBytesSync(),
                bytes,
                reason:
                    '$format, managed=$managed, damaged=$damaged, '
                    'retry=$retry',
              );
              expect((await t.library.get(book.id))!.path, book.path);
              expect(await t.count('managed_file_deletion_debt'), 1);
            }

            // Ownership, not the debt itself, protects the copy. Once the
            // book is removed, the migrated debt can finish normally.
            await elsewhere.remove(book.id);
            await t.library.retryManagedFileDeletions();
            expect(copy.existsSync(), isFalse);
            expect(await t.count('managed_file_deletion_debt'), 0);
          }
        }
      }
    });

    test(
      'migration rejects a root redirected after candidate inspection',
      () async {
        final t = await TempLibrary.create();
        final book = await t.importBook(
          t.copyFixture('sample.pdf', 'source.pdf'),
          managed: true,
        );
        final directory = Directory(t.path('new-books'))..createSync();
        final root = directory.resolveSymbolicLinksSync();
        final copy = p.join(root, p.basename(book.path));
        File(book.path).renameSync(copy);
        final library = Library(t.store, managedDirectory: root);
        final documents = Directory(t.path('documents'))..createSync();
        final sentinel = File(p.join(documents.path, 'keep.pdf'))
          ..writeAsStringSync('the person\'s own file');
        // A debt whose candidate is absent must not be cleared using the
        // redirected directory's listing either.
        final oldRoot = t.path('gone/books');
        final debt = p.join(oldRoot, '${'d' * 64}.pdf');
        await t.execute(
          '''INSERT INTO managed_file_deletion_debt (file_path, managed_dir)
           VALUES (?, ?)''',
          [debt, oldRoot],
        );
        final holding = t.path('holding');
        final parentZone = Zone.current;
        var redirects = 0;
        try {
          await IOOverrides.runZoned(
            library.retryManagedFileDeletions,
            fseGetType: (path, followLinks) => parentZone.run(
              () => FileSystemEntity.type(path, followLinks: followLinks),
            ),
            createFile: (path) {
              final file = parentZone.run(() => File(path));
              if (path != copy) return file;
              return _AfterLengthFile(file, () {
                redirects++;
                Directory(root).renameSync(holding);
                Link(root).createSync(documents.path);
              });
            },
          );

          expect(redirects, 1);
          expect((await library.get(book.id))!.path, book.path);
          expect(
            await t.select('SELECT file_path FROM managed_file_deletion_debt'),
            [
              {'file_path': debt},
            ],
          );
          expect(documents.listSync().map((entry) => entry.path), [
            sentinel.path,
          ]);
          expect(sentinel.readAsStringSync(), 'the person\'s own file');
        } finally {
          if (redirects > 0) {
            Link(root).deleteSync();
            Directory(holding).renameSync(root);
          }
        }

        for (var retry = 0; retry < 2; retry++) {
          await library.retryManagedFileDeletions();
          expect(await library.verifiedPath(book.id), copy);
          expect(await t.count('managed_file_deletion_debt'), 0);
        }
      },
    );

    test(
      'debt migration rejects a root redirected during inspection',
      () async {
        for (final present in [false, true]) {
          final t = await TempLibrary.create();
          await t.library.retryManagedFileDeletions();
          final root = canonicalBookPath(t.managedDirectory);
          final copy = p.join(root, '${'d' * 64}.pdf');
          if (present) File(copy).writeAsStringSync('removed');
          final oldRoot = t.path('gone/books');
          final debt = p.join(oldRoot, p.basename(copy));
          await t.execute(
            '''INSERT INTO managed_file_deletion_debt (file_path, managed_dir)
             VALUES (?, ?)''',
            [debt, oldRoot],
          );
          final documents = Directory(t.path('documents'))..createSync();
          final sentinel = File(p.join(documents.path, p.basename(copy)))
            ..writeAsStringSync('keep');
          final holding = t.path('holding');
          final parentZone = Zone.current;
          var redirected = false;
          try {
            await IOOverrides.runZoned(
              t.library.retryManagedFileDeletions,
              fseGetType: (path, followLinks) async {
                final type = await parentZone.run(
                  () => FileSystemEntity.type(path, followLinks: followLinks),
                );
                if (path == copy && !redirected) {
                  Directory(root).renameSync(holding);
                  Link(root).createSync(documents.path);
                  redirected = true;
                }
                return type;
              },
            );
            expect(redirected, isTrue);
            expect(
              await t.select(
                'SELECT file_path FROM managed_file_deletion_debt',
              ),
              [
                {'file_path': debt},
              ],
            );
            expect(sentinel.readAsStringSync(), 'keep');
          } finally {
            if (redirected) {
              Link(root).deleteSync();
              Directory(holding).renameSync(root);
            }
          }
          for (var retry = 0; retry < 2; retry++) {
            await t.library.retryManagedFileDeletions();
            expect(await t.count('managed_file_deletion_debt'), 0);
            expect(File(copy).existsSync(), isFalse);
            expect(sentinel.readAsStringSync(), 'keep');
          }
        }
      },
    );

    test('migration leaves missing and invalid candidates unclaimed', () async {
      for (final candidate in ['missing', 'wrong size', 'link']) {
        final t = await TempLibrary.create();
        final source = t.copyFixture('sample.pdf', 'source.pdf');
        final book = await t.importBook(source, managed: true);
        File(book.path).deleteSync();
        final directory = Directory(t.path('new-books'))..createSync();
        final root = directory.resolveSymbolicLinksSync();
        final copy = p.join(root, p.basename(book.path));
        if (candidate == 'wrong size') File(copy).writeAsStringSync('short');
        if (candidate == 'link') Link(copy).createSync(source);
        final library = Library(t.store, managedDirectory: root);

        for (var retry = 0; retry < 2; retry++) {
          await library.retryManagedFileDeletions();
          expect((await library.get(book.id))!.path, book.path);
          await expectLater(
            library.verifiedPath(book.id),
            throwsCoreError(CoreErrorKind.notFound),
          );
          expect(
            FileSystemEntity.typeSync(copy, followLinks: false),
            switch (candidate) {
              'missing' => FileSystemEntityType.notFound,
              'wrong size' => FileSystemEntityType.file,
              _ => FileSystemEntityType.link,
            },
          );
          expect(File(source).existsSync(), isTrue);
        }
      }
    });

    test('the orphan sweep is not starved by owned copies', () async {
      final t = await TempLibrary.create();
      await t.library.retryManagedFileDeletions();
      final root = canonicalBookPath(t.managedDirectory);
      String copy(int i) =>
          p.join(root, '${i.toRadixString(16).padLeft(64, '0')}.pdf');
      const owned = 400;
      for (var i = 0; i < owned; i++) {
        File(copy(i)).writeAsStringSync('owned $i');
      }
      await t.executeMany(
        '''INSERT INTO books (title, format, file_path, storage_kind,
             original_path, content_hash, file_size)
           VALUES ('Owned', 'pdf', ?1, 'managed', ?1, ?2, 1)''',
        [
          for (var i = 0; i < owned; i++)
            [copy(i), i.toRadixString(16).padLeft(64, '0')],
        ],
      );
      // One more orphan than a sweep deletes: whatever order the directory
      // lists in, a sweep that counted owned copies would stop short of 100.
      final orphans = [
        for (var i = owned; i < owned + managedDeletionRetryBatch + 1; i++)
          File(copy(i))..writeAsStringSync('orphan'),
      ];
      int remaining() => orphans.where((orphan) => orphan.existsSync()).length;

      await t.library.retryManagedFileDeletions();
      final afterOne = remaining();
      await t.library.retryManagedFileDeletions();

      expect(afterOne, 1);
      expect(remaining(), 0);
      expect(t.managedEntries(), hasLength(owned));
    });
  });

  group('file admission', () {
    test(
      'fingerprints preserve SHA-256 across hash and I/O boundaries',
      () async {
        final t = await TempLibrary.create();
        for (final length in [
          0,
          1,
          55,
          56,
          63,
          64,
          65,
          65535,
          65536,
          65537,
          131101,
          262143,
          262144,
          262145,
        ]) {
          final bytes = Uint8List.fromList([
            for (var i = 0; i < length; i++) (i * 19 + i ~/ 257) & 255,
          ]);
          // An independent implementation, not either file-hashing path.
          final expected = sha256.convert(bytes).toString();
          final source = File(t.path('source-$length'))
            ..writeAsBytesSync(bytes);
          final destination = t.path('copy-$length');
          final copied = await copyAndFingerprint(
            source.path,
            destination,
            maxBytes: length,
          );
          final original = await fingerprintFile(source.path, maxBytes: length);

          expect(copied.hash, expected, reason: 'copy of $length bytes');
          expect(
            original.hash,
            expected,
            reason: 'fingerprint of $length bytes',
          );
          expect((copied.size, original.size), (length, length));
          expect(copied.modified, source.statSync().modified);
          expect(File(destination).readAsBytesSync(), bytes);
          expect(await fileHasFingerprint(destination, original), isTrue);
          if (length > 0) {
            bytes[length - 1] ^= 1;
            File(destination).writeAsBytesSync(bytes);
            expect(await fileHasFingerprint(destination, original), isFalse);
          }
        }
      },
    );

    test('oversized and missing sources leave no partial snapshot', () async {
      final t = await TempLibrary.create();
      final source = File(t.path('source'))..writeAsBytesSync([1, 2, 3]);
      for (final path in [source.path, t.path('missing')]) {
        final kind = path == source.path
            ? CoreErrorKind.limitExceeded
            : CoreErrorKind.notFound;
        await expectLater(
          fingerprintFile(path, maxBytes: 2),
          throwsCoreError(kind),
        );
        await expectLater(
          copyAndFingerprint(path, t.path('snapshot'), maxBytes: 2),
          throwsCoreError(kind),
        );
        expect(File(t.path('snapshot')).existsSync(), isFalse);
      }
      expect(source.readAsBytesSync(), [1, 2, 3]);
    });

    test('a failed copy never deletes an existing destination', () async {
      final t = await TempLibrary.create();
      final source = t.copyFixture('sample.epub', 'source.epub');
      final existing = File(t.path('existing.epub'))
        ..writeAsStringSync('keep me');

      await expectLater(
        copyAndFingerprint(source, existing.path),
        throwsA(isA<CoreException>()),
      );
      await expectLater(
        copyAndFingerprint(source, source),
        throwsA(isA<CoreException>()),
      );

      expect(existing.readAsStringSync(), 'keep me');
      expect(
        File(source).readAsBytesSync(),
        File(fixturePath('sample.epub')).readAsBytesSync(),
      );
    });

    test('an extensionless FIFO is refused without blocking', () async {
      final t = await TempLibrary.create();
      final fifo = t.path('pipe');
      expect((await Process.run('mkfifo', [fifo])).exitCode, 0);

      final item = await t.library
          .importFile(fifo, managed: false)
          .timeout(const Duration(seconds: 5));

      expect(item.book, isNull);
      expect(item.error, contains('Not a regular file'));
    }, skip: Platform.isWindows ? 'needs mkfifo' : false);

    test(
      'a content probe that cannot close the file fails that file',
      () async {
        final t = await TempLibrary.create();
        final path = t.path('book');
        File(fixturePath('sample.pdf')).copySync(path);

        await expectLater(
          IOOverrides.runZoned(
            () => detectBookFormat(path),
            createFile: (path) =>
                _CloseFailingFile(Zone.root.run(() => File(path))),
          ),
          throwsCoreError(CoreErrorKind.inaccessible),
        );
        expect(await detectBookFormat(path), BookFormat.pdf);
      },
    );

    test('a cover that fails to decode is dropped, not fatal', () {
      final png = File(fixturePath('sample.epub')).readAsBytesSync();
      // A PNG signature and IHDR whose CRC is wrong, then garbage.
      final broken = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
        0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, //
        0, 0, 0, 4, 0, 0, 0, 4, 8, 6, 0, 0, 0, //
        0xDE, 0xAD, 0xBE, 0xEF, ...png.take(64),
      ]);

      expect(coverThumbnail(broken), isNull);
    });

    test('book bytes are read within the limit', () async {
      final t = await TempLibrary.create();
      final path = t.path('big.epub');
      File(path).writeAsBytesSync(List.filled(1025, 0));

      expect(await readBookBytes(path, maxBytes: 1025), hasLength(1025));
      await expectLater(
        readBookBytes(path, maxBytes: 1024),
        throwsCoreError(CoreErrorKind.limitExceeded),
      );
    });
  });

  group('schema', () {
    test('rejects malformed book rows', () async {
      final t = await TempLibrary.create();
      Future<void> insert(Map<String, Object?> overrides) {
        final values = {
          'title': 'Book',
          'format': 'pdf',
          'file_path': '/books/book.pdf',
          'storage_kind': 'referenced',
          'original_path': '/books/book.pdf',
          'content_hash': 'a' * 64,
          'file_size': 1,
          ...overrides,
        };
        return t.execute(
          'INSERT INTO books (${values.keys.join(', ')}) '
          'VALUES (${List.filled(values.length, '?').join(', ')})',
          values.values.toList(),
        );
      }

      for (final malformed in <Map<String, Object?>>[
        {'title': ''},
        {'format': 'cba'},
        {'storage_kind': 'cloud'},
        {'content_hash': 'A' * 64},
        {'content_hash': 'a' * 63},
        {'content_hash': 'g' * 64},
        {'file_size': -1},
        {'progress': 1.5},
        {'cover': List.filled(maxCoverBytes + 1, 0)},
      ]) {
        await expectLater(
          insert(malformed),
          throwsCoreError(CoreErrorKind.storage),
          reason: '$malformed',
        );
      }
      await insert({});
      await expectLater(
        insert({'file_path': '/books/other.pdf'}),
        throwsCoreError(CoreErrorKind.storage),
        reason: 'duplicate content',
      );
    });
  });
}

/// Replace the file at [path] with a non-empty directory, which deletion
/// refuses to remove.
void _blockDeletion(String path) {
  File(path).deleteSync();
  Directory(path).createSync();
  File(p.join(path, 'blocker')).writeAsStringSync('block deletion');
}

/// Start a process that holds an exclusive lock on [lockFile] until its
/// standard input closes.
Future<Process> _holdFileLock(TempLibrary t, String lockFile) async {
  final script = File(t.path('hold_lock.dart'))
    ..writeAsStringSync('''
import 'dart:io';

Future<void> main(List<String> arguments) async {
  final file = await File(arguments.single).open(mode: FileMode.append);
  await file.lock(FileLock.blockingExclusive);
  stdout.writeln('locked');
  await stdin.drain<void>();
  await file.close();
}
''');
  final holder = await Process.start(Platform.resolvedExecutable, [
    script.path,
    lockFile,
  ]);
  final lines = holder.stdout.transform(const SystemEncoding().decoder);
  await lines.firstWhere((line) => line.contains('locked'));
  return holder;
}

/// Where the link at [path] points, or null once it is gone.
String? _linkTarget(String path) {
  try {
    return Link(path).targetSync();
  } on FileSystemException {
    return null;
  }
}

/// While inspecting the staged copy, puts a file of the person's under the
/// stage's name in a `documents` folder beside the managed directory and
/// replaces the managed directory with a link to it, as if the directory were
/// redirected mid-import.
final class _RedirectingInspector implements BookInspector {
  const _RedirectingInspector();

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    final managed = p.dirname(path);
    final documents = Directory(p.join(p.dirname(managed), 'documents'))
      ..createSync();
    File(
      p.join(documents.path, p.basename(path)),
    ).writeAsStringSync('the person\'s own file');
    Directory(managed).renameSync(p.join(p.dirname(managed), 'moved-books'));
    Link(managed).createSync(documents.path);
    return const BookMetadata(title: 'Redirected');
  }
}

/// Redirects the directory after a real candidate-size inspection completes.
final class _AfterLengthFile implements File {
  _AfterLengthFile(this._file, this.afterLength);

  final File _file;
  final void Function() afterLength;

  @override
  Future<int> length() async {
    final size = await _file.length();
    afterLength();
    return size;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Runs [beforeOpen] to completion before the file is opened for reading.
final class _BeforeOpenFile implements File {
  _BeforeOpenFile(this._file, this.beforeOpen);

  final File _file;
  final Future<void> Function() beforeOpen;

  @override
  FileStat statSync() => _file.statSync();

  @override
  Future<FileStat> stat() => _file.stat();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _file.openSync(mode: mode);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    await beforeOpen();
    return _file.open(mode: mode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A file whose handles fail to close.
final class _CloseFailingFile implements File {
  _CloseFailingFile(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  Future<FileStat> stat() => _file.stat();

  @override
  FileStat statSync() => _file.statSync();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _CloseFailingHandle(await _file.open(mode: mode));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CloseFailingHandle implements RandomAccessFile {
  _CloseFailingHandle(this._handle);

  final RandomAccessFile _handle;

  @override
  String get path => _handle.path;

  @override
  Future<Uint8List> read(int count) => _handle.read(count);

  @override
  Future<void> close() async {
    await _handle.close();
    throw FileSystemException('Close failed', path, const OSError('EIO', 5));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fails an async read of the ComicInfo entry without changing the bytes read
/// by fingerprinting or by other archive reads.
final class _ComicInfoReadFailingFile implements File {
  _ComicInfoReadFailingFile(this.file, this.onFailure);

  final File file;
  final void Function() onFailure;

  @override
  FileStat statSync() => file.statSync();

  @override
  Future<FileStat> stat() => file.stat();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      file.openSync(mode: mode);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _ComicInfoReadFailingHandle(await file.open(mode: mode), onFailure);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _ComicInfoReadFailingHandle implements RandomAccessFile {
  _ComicInfoReadFailingHandle(this.handle, this.onFailure);

  final RandomAccessFile handle;
  final void Function() onFailure;
  int? _comicInfoOffset;

  @override
  Future<int> length() => handle.length();

  @override
  Future<void> close() => handle.close();

  @override
  Future<RandomAccessFile> setPosition(int position) async {
    await handle.setPosition(position);
    return this;
  }

  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) async {
    final at = await handle.position();
    if (at == _comicInfoOffset) {
      onFailure();
      throw const FileSystemException('Could not read ComicInfo payload');
    }
    final count = await handle.readInto(buffer, start, end);
    if (at == 0 && count == 30 + 'ComicInfo.xml'.length) {
      _comicInfoOffset =
          at + count + buffer[start + 28] + (buffer[start + 29] << 8);
    }
    return count;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Cancels [token] while inspecting, as if the person cancelled mid-import.
final class _CancellingInspector implements BookInspector {
  const _CancellingInspector(this.token);

  final CancellationToken token;

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    token.cancel();
    return const BookMetadata(title: 'Cancelled');
  }
}
