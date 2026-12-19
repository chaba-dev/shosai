import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

GenreAliasTable _table() => GenreAliasTable.parse(
  File('../../assets/genres/aliases.json').readAsStringSync(),
  File('../../assets/genres/taxonomy.json').readAsStringSync(),
);

void main() {
  test(
    'genre refresh does not publish after cancellation during cleanup',
    () async {
      final t = await TempLibrary.create();
      final library = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: _table(),
        inspectors: const {BookFormat.epub: EpubInspector(includeCover: false)},
      );
      await t.importBook(t.copyFixture('sample.epub', 'pending.epub'));
      await t.execute('UPDATE books SET publication_metadata = NULL');
      final cancellation = CancellationToken();
      final systemTemp = Directory.systemTemp;
      await expectLater(
        IOOverrides.runZoned(
          () => library.refreshGenres(cancellation: cancellation),
          getSystemTempDirectory: () =>
              _CancelOnCleanup(systemTemp, cancellation),
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      expect(
        (await t.select(
          'SELECT publication_metadata FROM books',
        )).single['publication_metadata'],
        isNull,
      );
    },
  );

  test(
    'startup backfill recovers separate writers through genre refresh',
    () async {
      const inspectors = {BookFormat.cbz: CbzInspector(includeCover: false)};
      final t = await TempLibrary.create(inspectors: inspectors);
      final library = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        inspectors: inspectors,
        genreAliases: _table(),
      );
      final archive = Archive()
        ..addFile(ArchiveFile.string('01.png', 'page'))
        ..addFile(
          ArchiveFile.string(
            'ComicInfo.xml',
            '<ComicInfo><Genre>Sci-Fi</Genre><Writer>Ada, Bea</Writer>'
                '<Series>Trail</Series><Number>7</Number></ComicInfo>',
          ),
        );
      final file = File(t.path('startup.cbz'))
        ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      final book = await t.importBook(file.path);
      expect(book.author, 'Ada, Bea');
      await t.execute(
        'UPDATE books SET publication_metadata = NULL WHERE id = ?',
        [book.id],
      );

      await library.refreshGenres();
      expect(await library.backfillSeries(CancellationToken()), isTrue);
      final rows = await t.select(
        'SELECT publication_metadata FROM books WHERE id = ?',
        [book.id],
      );
      final facts = PublicationMetadata.decode(
        rows.single['publication_metadata'] as String,
      );
      expect(facts.genres?.ids, ['scifi', 'comic']);
      expect(facts.comicNumber, '7');
      expect(facts.contributors, ['Ada', 'Bea']);
    },
  );

  test(
    'startup genre refresh can cancel after crossing an empty window',
    () async {
      final t = await TempLibrary.create();
      final table = _table();
      final mapping = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: table,
        inspectors: const {BookFormat.epub: EpubInspector(includeCover: false)},
      );
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'pending.epub'),
      );
      await t.execute('UPDATE books SET id = 51, publication_metadata = NULL');
      await t.execute(
        '''WITH RECURSIVE ids(id) AS (
      VALUES (1) UNION ALL SELECT id + 1 FROM ids WHERE id < 101
    ) INSERT INTO books (id, title, format, file_path, storage_kind,
        original_path, content_hash, file_size, publication_metadata)
      SELECT id, 'T', 'epub', '/' || id, 'referenced', '/' || id,
        printf('%064x', id), 1,
        CASE id WHEN 101 THEN 'not JSON' ELSE ? END
      FROM ids WHERE id != 51''',
        [
          const PublicationMetadata()
              .withFileGenres(
                const [],
                (strings) => table.assign(strings, comic: false),
              )
              .encode(),
        ],
      );

      // The invalid row must not be evaluated before inspection in the preceding
      // window can cancel the pass.
      final cancellation = CancellationToken();
      final zone = Zone.current;
      await expectLater(
        IOOverrides.runZoned(
          () => mapping.refreshGenres(cancellation: cancellation),
          createFile: (path) {
            if (path == book.path) cancellation.cancel();
            return zone.run(() => File(path));
          },
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      Future<String?> stored() async =>
          (await t.select(
                'SELECT publication_metadata FROM books WHERE id = 51',
              )).single['publication_metadata']
              as String?;
      expect(await stored(), isNull);
      await t.execute('DELETE FROM books WHERE id = 101');
      await mapping.refreshGenres();
      expect(
        PublicationMetadata.decode(await stored()).genres?.aliases,
        table.hash,
      );
    },
  );

  test('reads ComicInfo genre fields in RFD 25 order', () {
    final info = parseComicInfo(
      Uint8List.fromList(
        utf8.encode(
          '''<?xml version="1.0"?>
<ComicInfo><Title>T</Title><Genre>Sci-Fi, Romance、恋愛</Genre>
<Tags>School Life,,Romance</Tags><AgeRating>Adults Only 18+</AgeRating></ComicInfo>''',
        ),
      ),
    );
    final strings = genreStrings(
      genre: info.genre,
      tags: info.tags,
      ageRating: info.ageRating,
    );
    expect(strings, [
      (field: GenreField.genre, value: 'Sci-Fi'),
      (field: GenreField.genre, value: 'Romance'),
      (field: GenreField.genre, value: '恋愛'),
      (field: GenreField.tags, value: 'School Life'),
      (field: GenreField.tags, value: 'Romance'),
      (field: GenreField.ageRating, value: 'Adults Only 18+'),
    ]);
  });

  test('reads each dc:subject whole', () {
    final package = inspectEpubPackage(
      utf8.encode(
        '''<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>T</dc:title>
<dc:subject>FICTION / Mystery &amp; Detective / General</dc:subject>
<dc:subject> Fantasy </dc:subject></metadata><manifest/></package>''',
      ),
      'OEBPS/content.opf',
    );
    expect(genreStrings(subjects: package.subjects), [
      (
        field: GenreField.subject,
        value: 'FICTION / Mystery & Detective / General',
      ),
      (field: GenreField.subject, value: 'Fantasy'),
    ]);
  });

  test('keeps at most 32 strings of at most 64 characters', () {
    final strings = genreStrings(
      tags: [
        'x' * 65,
        'y' * 64,
        for (var i = 0; i < 40; i++) 'tag $i',
      ].join(','),
    );
    expect(strings, hasLength(maxGenreStrings));
    expect(strings.first.value, 'y' * 64);
    expect(strings.last.value, 'tag 30');
  });

  test('round-trips genre strings and reads older metadata', () {
    final metadata = PublicationMetadata(
      title: 'T',
      genreStrings: genreStrings(genre: 'Horror', ageRating: 'R18+'),
    );
    expect(
      PublicationMetadata.decode(metadata.encode()).genreStrings,
      metadata.genreStrings,
    );
    final older = jsonEncode({
      'title': 'T',
      'contributors': <String>[],
      'identifiers': <String>[],
      'language': null,
      'edition': null,
      'volume': null,
    });
    expect(PublicationMetadata.decode(older).genreStrings, isNull);
    expect(const PublicationMetadata(title: 'T').encode(), older);
  });

  test('maps genres in reading order; a comic archive is a comic', () {
    final genres = _table().assign(
      genreStrings(
        genre: 'Unknown, 恋愛',
        tags: 'Novel, Sci-Fi, School Life, 少年, Romance',
        ageRating: 'Adults Only 18+',
      ),
      comic: true,
    );
    expect(genres.ids, [
      'romance',
      'scifi',
      'school',
      'shonen',
      'adult',
      'comic',
    ]);
    expect(
      _table()
          .assign(
            genreStrings(subjects: ['Novel', 'Short stories']),
            comic: false,
          )
          .ids,
      ['novel'],
    );
  });

  test('maps imports and backfills existing books', () async {
    final t = await TempLibrary.create(
      inspectors: const {BookFormat.cbz: CbzInspector()},
    );
    final pages = ZipDecoder().decodeBytes(
      File(
        p.join('..', '..', 'fixtures', 'cbz', 'sample-manga.cbz'),
      ).readAsBytesSync(),
    );
    final archive = Archive();
    for (final file in pages.files) {
      if (file.name != 'ComicInfo.xml') archive.addFile(file);
    }
    archive.addFile(
      ArchiveFile.string(
        'ComicInfo.xml',
        '<ComicInfo><Title>G</Title><Genre>Sci-Fi</Genre>'
            '<AgeRating>Adults Only 18+</AgeRating></ComicInfo>',
      ),
    );
    final path = t.path('g.cbz');
    File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final table = _table();
    final mapping = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      inspectors: const {BookFormat.cbz: CbzInspector()},
      genreAliases: table,
    );
    Future<PublicationMetadata> stored(int id) async =>
        PublicationMetadata.decode(
          await t.store.read(
            (db) =>
                db
                        .select(
                          'SELECT publication_metadata FROM books WHERE id = ?',
                          [id],
                        )
                        .first
                        .columnAt(0)
                    as String?,
          ),
        );
    const expected = ['scifi', 'adult', 'comic'];

    final imported = (await mapping.importFile(path, managed: false)).book!;
    expect((await stored(imported.id)).genres?.ids, expected);
    expect((await stored(imported.id)).genres?.aliases, table.hash);

    // Kept strings are mapped again without the file.
    await t.store.transaction(
      (db) => db.execute(
        "UPDATE books SET publication_metadata = json_remove(publication_metadata, '\$.genres')",
      ),
    );
    final moved = '$path.moved';
    File(path).renameSync(moved);
    await mapping.refreshGenres();
    expect((await stored(imported.id)).genres?.ids, expected);

    // A book read before strings were kept is read again from its file,
    // keeping its other publication facts.
    await t.store.transaction(
      (db) => db.execute(
        '''UPDATE books SET publication_metadata = json_remove(publication_metadata,
             '\$.genres', '\$.genre_strings', '\$.title')''',
      ),
    );
    await mapping.refreshGenres();
    expect((await stored(imported.id)).genres, isNull, reason: 'file missing');
    File(moved).renameSync(path);
    await mapping.refreshGenres();
    var backfilled = await stored(imported.id);
    expect(backfilled.genres?.ids, expected);

    // A record from before publication facts were kept is read again too.
    await t.store.transaction(
      (db) => db.execute('UPDATE books SET publication_metadata = NULL'),
    );
    await mapping.refreshGenres();
    expect((await stored(imported.id)).genres?.ids, expected);
    await t.store.transaction(
      (db) => db.execute(
        '''UPDATE books SET publication_metadata = json_remove(publication_metadata,
             '\$.genres', '\$.genre_strings')''',
      ),
    );
    await mapping.refreshGenres();
    backfilled = await stored(imported.id);
    expect(backfilled.genres?.ids, expected);
    expect(backfilled.genreStrings, hasLength(2));
    expect(backfilled.title, isNull);
  });
  test('fits genre metadata under the limit, mapping only what it keeps', () {
    final table = _table();
    FileGenres assign(List<GenreString> kept) =>
        table.assign(kept, comic: false);
    final strings = genreStrings(genre: 'Fantasy', tags: 'Horror');
    // Leaves room for the base facts and one string with its genre only.
    final room = PublicationMetadata(
      title: 'T',
    ).withFileGenres(strings.sublist(0, 1), assign).encode().length;
    final base = PublicationMetadata(title: 'T' * (16384 - room + 1));
    final fitted = base.withFileGenres(strings, assign);
    expect(fitted.genreStrings, strings.sublist(0, 1));
    expect(fitted.genres?.ids, ['fantasy']);

    // Facts that fit only without genre metadata are kept as they are.
    final full = PublicationMetadata(
      title:
          'T' * (16384 - const PublicationMetadata(title: '').encode().length),
    );
    expect(full.encode().length, 16384);
    expect(full.withFileGenres(strings, assign).encode(), full.encode());
  });

  test('genres fit before EPUB series, which give way whole', () {
    final table = _table();
    FileGenres assign(List<GenreString> kept) =>
        table.assign(kept, comic: false);
    final adult = genreStrings(ageRating: 'Adults Only 18+');
    EpubSeriesAssertion series(String name) => (
      source: EpubSeriesSource.epub3,
      name: name,
      position: '1',
      identifier: null,
    );
    final short = series('Saga');
    final long = series('S' * 256);
    // Room for the adult genre and the short series, not the long one too.
    final room = PublicationMetadata(
      title: 'T',
      epubSeries: [short],
    ).withFileGenres(adult, assign).encode().length;
    final title = 'T' * (16384 - room + 1);
    final fitted = PublicationMetadata(
      title: title,
      epubSeries: [short, long],
    ).withFileGenres(adult, assign);
    final kept = PublicationMetadata.decode(fitted.encode());
    expect(kept.genres?.ids, contains('adult'));
    expect(kept.epubSeries, [short]);

    // A completion marker must never consume space needed for an assertion.
    final unmarkedBytes = utf8
        .encode(
          PublicationMetadata(
            volume: '',
            epubSeries: [short],
            epubSeriesComplete: false,
          ).withFileGenres(adult, assign).encode(),
        )
        .length;
    final exactBudget = PublicationMetadata(
      volume: 'X' * (16384 - unmarkedBytes),
      epubSeries: [short],
    ).withFileGenres(adult, assign).encode();
    final exact = PublicationMetadata.decode(exactBudget);
    expect(utf8.encode(exactBudget), hasLength(16384));
    expect(exact.genres?.ids, contains('adult'));
    expect(exact.epubSeries, [short]);
    expect(exact.epubSeriesComplete, isFalse);

    // When no series fits, the book is not read as naming none.
    final crowded = PublicationMetadata(
      title: title,
      epubSeries: [long],
    ).withFileGenres(adult, assign);
    final none = PublicationMetadata.decode(crowded.encode());
    expect(none.genres?.ids, contains('adult'));
    expect(none.epubSeries, isNull);

    // Facts at the limit on their own keep importing, without the key.
    final full = PublicationMetadata(
      title:
          'T' * (16384 - const PublicationMetadata(title: '').encode().length),
    );
    expect(full.encode().length, 16384);
    final read = PublicationMetadata(title: full.title, epubSeries: const []);
    expect(read.encode(), full.encode());
  });

  test(
    'startup genre refresh leaves an overflowing series record pending',
    () async {
      final t = await TempLibrary.create();
      final book = await t.importBook(
        t.copyFixture('sample.epub', 'series.epub'),
      );
      final table = _table();
      final mapping = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: table,
      );
      final strings = genreStrings(subjects: ['Fantasy']);
      final version = table.assign(strings, comic: false).taxonomyVersion;
      final series = <EpubSeriesAssertion>[
        (
          source: EpubSeriesSource.epub3,
          name: 'Trail',
          position: null,
          identifier: null,
        ),
        (
          source: EpubSeriesSource.calibre,
          name: 'Valley',
          position: '7',
          identifier: null,
        ),
      ];
      String metadata(String padding) => PublicationMetadata(
        identifiers: [padding],
        epubSeries: series,
        genreStrings: strings,
        genres: (
          taxonomyVersion: version,
          aliases: '0' * table.hash.length,
          ids: [],
        ),
      ).encode();
      final crowded = metadata('x' * (16383 - metadata('').length));
      expect(crowded.length, 16383);
      expect(PublicationMetadata.decode(crowded).epubSeries, series);
      Future<void> store(String encoded) => t.execute(
        'UPDATE books SET publication_metadata = ? WHERE id = ?',
        [encoded, book.id],
      );
      Future<String> stored() async =>
          (await t.select(
                'SELECT publication_metadata FROM books WHERE id = ?',
                [book.id],
              )).single['publication_metadata']
              as String;

      await store(crowded);
      await mapping.refreshGenres();
      expect(await mapping.backfillSeries(CancellationToken()), isFalse);
      expect(await stored(), crowded);

      await store(metadata('x'));
      await mapping.refreshGenres();
      final remapped = PublicationMetadata.decode(await stored());
      expect(remapped.genres?.aliases, table.hash);
      expect(remapped.genres?.ids, ['fantasy']);
      expect(remapped.epubSeries, series);
    },
  );

  test(
    'startup genre remap keeps every stored string or stays pending',
    () async {
      final t = await TempLibrary.create();
      final table = _table();
      final mapping = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: table,
      );
      final strings = genreStrings(genre: 'Fantasy, Horror', tags: 'Sci-Fi');
      String metadata(String padding) =>
          PublicationMetadata(volume: padding, genreStrings: strings).encode();
      // The mapping fits only if some of the stored strings are dropped.
      final crowded = metadata('x' * (16274 - metadata('').length));
      expect(PublicationMetadata.decode(crowded).genreStrings, strings);
      await t.execute(
        '''INSERT INTO books (title, format, file_path, storage_kind,
           original_path, content_hash, file_size, publication_metadata)
         VALUES ('T', 'cbz', '/a.cbz', 'referenced', '/a.cbz', ?, 1, ?)''',
        ['a' * 64, crowded],
      );
      Future<String> stored() async =>
          (await t.select(
                'SELECT publication_metadata FROM books',
              )).single['publication_metadata']
              as String;

      await mapping.refreshGenres();
      expect(await stored(), crowded);

      await t.execute('UPDATE books SET publication_metadata = ?', [
        metadata(''),
      ]);
      await mapping.refreshGenres();
      final remapped = PublicationMetadata.decode(await stored());
      expect(remapped.genreStrings, strings);
      expect(remapped.genres?.ids, ['fantasy', 'horror', 'scifi', 'comic']);
      expect(remapped.genres?.aliases, table.hash);
    },
  );

  test('startup genre remap does not erase an unknown stored field', () async {
    final t = await TempLibrary.create();
    final mapping = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      genreAliases: _table(),
    );
    final metadata = <String, Object?>{
      ...jsonDecode(const PublicationMetadata().encode())
          as Map<String, dynamic>,
      'genre_strings': [
        {'field': 'genre', 'value': 'Fantasy'},
        {'field': 'category', 'value': 'Keep this string'},
      ],
    };
    await t.execute(
      '''INSERT INTO books (title, format, file_path, storage_kind,
           original_path, content_hash, file_size, publication_metadata)
         VALUES ('T', 'epub', '/a.epub', 'referenced', '/a.epub', ?, 1, ?)''',
      ['a' * 64, jsonEncode(metadata)],
    );
    await mapping.refreshGenres();
    final rows = await t.select('SELECT publication_metadata FROM books');
    expect(rows.single['publication_metadata'], jsonEncode(metadata));
  });

  test('a near-limit refresh does not unhide an adult book', () async {
    final t = await TempLibrary.create();
    final table = _table();
    final strings = genreStrings(
      genre: 'Action & Adventure',
      ageRating: 'Adults Only 18+',
    );
    final version = table.assign(strings, comic: false).taxonomyVersion;
    // Stored under an older table that knew only the rating, at the limit.
    FileGenres old(List<GenreString> kept) =>
        (taxonomyVersion: version, aliases: 'old', ids: ['adult']);
    final room = PublicationMetadata(
      title: '',
    ).withFileGenres(strings, old).encode().length;
    final stored = PublicationMetadata(
      title: 'T' * (16384 - room),
    ).withFileGenres(strings, old);
    expect(stored.encode().length, 16384);
    expect(stored.genres?.ids, ['adult']);
    await t.execute(
      '''INSERT INTO books (title, format, file_path, storage_kind,
           original_path, content_hash, file_size, publication_metadata)
         VALUES ('A', 'epub', '/a.epub', 'referenced', '/a.epub', ?, 1, ?)''',
      ['a' * 64, stored.encode()],
    );
    final mapping = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      genreAliases: table,
    );
    expect((await mapping.page(hideAdult: true)).bookCount, 0);

    await mapping.refreshGenres();
    expect((await mapping.page(hideAdult: true)).bookCount, 0);
    expect((await mapping.page()).bookCount, 1);
  });

  test('a near-limit import keeps the string that marks it adult', () async {
    final t = await TempLibrary.create();
    final pages = ZipDecoder().decodeBytes(
      File(
        p.join('..', '..', 'fixtures', 'cbz', 'sample-manga.cbz'),
      ).readAsBytesSync(),
    );
    String write(String name, String volume) {
      final archive = Archive();
      for (final file in pages.files) {
        if (file.name != 'ComicInfo.xml') archive.addFile(file);
      }
      archive.addFile(
        ArchiveFile.string(
          'ComicInfo.xml',
          '<ComicInfo><Title>G</Title><Volume>$volume</Volume>'
              '<Genre>Action &amp; Adventure</Genre>'
              '<AgeRating>Adults Only 18+</AgeRating></ComicInfo>',
        ),
      );
      final path = t.path(name);
      File(path).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      return path;
    }

    final mapping = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      inspectors: const {BookFormat.cbz: CbzInspector()},
      genreAliases: _table(),
    );
    Future<String> stored(int id) async =>
        (await t.select('SELECT publication_metadata FROM books WHERE id = ?', [
              id,
            ])).single['publication_metadata']
            as String;
    final probe = (await mapping.importFile(
      write('probe.cbz', 'V'),
      managed: false,
    )).book!;
    final room = utf8.encode(await stored(probe.id)).length;
    expect(PublicationMetadata.decode(await stored(probe.id)).genres?.ids, [
      'adventure',
      'adult',
      'comic',
    ]);

    // One byte past the limit with both strings.
    final near = (await mapping.importFile(
      write('near.cbz', 'V' * (16384 - room + 2)),
      managed: false,
    )).book!;
    final kept = PublicationMetadata.decode(await stored(near.id));
    expect(kept.genreStrings, [
      (field: GenreField.ageRating, value: 'Adults Only 18+'),
    ]);
    expect(kept.genres?.ids, ['adult', 'comic']);
    expect((await mapping.page(hideAdult: true)).bookCount, 0);
    expect((await mapping.page()).bookCount, 2);
  });

  test('a catalog assertion has its own room beside the file\'s facts, and '
      'an obsolete one is dropped when the new one is too large', () {
    const old = (
      bookId: 'gutenberg:1',
      ids: ['adult'],
      kinds: ['audience'],
      primary: null,
    );
    const adult = (
      bookId: 'gutenberg:2',
      ids: ['romance', 'adult'],
      kinds: ['genre', 'audience'],
      primary: 'romance',
    );
    final huge = (
      bookId: 'gutenberg:1',
      ids: [for (var i = 0; i < 400; i++) 'value_$i'],
      kinds: List.filled(400, 'genre'),
      primary: null,
    );
    // Facts that leave [room] bytes of the file's limit, with EPUB series.
    PublicationMetadata near(int room, {CatalogGenres? catalog}) {
      var title = '';
      PublicationMetadata facts() => PublicationMetadata(
        title: title,
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'S' * 1500,
            position: '1',
            identifier: null,
          ),
        ],
        epubSeriesComplete: true,
        catalogGenres: catalog,
      );
      title = 'x' * (16384 - utf8.encode(facts().encode()).length - room);
      return facts().withCatalogGenres(catalog)!;
    }

    // At the file's limit a new adult audience is still stored, and the
    // file's facts and series are kept whole.
    final full = near(8);
    final assessed = full.withCatalogGenres(adult)!;
    expect(assessed.catalogGenres, adult);
    expect(assessed.epubSeries, full.epubSeries);
    expect(assessed.title, full.title);
    final stored = PublicationMetadata.decode(assessed.encode());
    expect(stored.catalogGenres?.ids, adult.ids);
    expect(stored.catalogGenres?.kinds, adult.kinds);
    expect(stored.title, full.title);
    // Replacing an assertion that is already stored keeps everything else.
    final replaced = near(8, catalog: old).withCatalogGenres(adult)!;
    expect(replaced.catalogGenres, adult);
    expect(replaced.epubSeries, full.epubSeries);
    // An assertion too large for its room is not stored, and the old adult
    // audience is not kept as if current.
    final dropped = near(8, catalog: old).withCatalogGenres(huge)!;
    expect(dropped.catalogGenres, isNull);
    expect(dropped.epubSeries, full.epubSeries);
    expect(utf8.encode(dropped.encode()).length, lessThanOrEqualTo(16384));
  });

  test('keeps genre assertions from other sources', () {
    final stored = jsonEncode({
      'title': 'T',
      'contributors': <String>[],
      'identifiers': <String>[],
      'language': null,
      'edition': null,
      'volume': null,
      'genres': [
        {
          'source': 'catalog',
          'ids': ['mystery'],
        },
        {
          'source': 'file',
          'taxonomy_version': 1,
          'aliases': 'old',
          'ids': <String>[],
        },
      ],
    });
    final remapped = PublicationMetadata.decode(stored).withFileGenres(
      genreStrings(genre: 'Fantasy'),
      (kept) => _table().assign(kept, comic: false),
    );
    final genres = jsonDecode(remapped.encode())['genres'] as List;
    expect(genres, hasLength(2));
    expect(genres.first, {
      'source': 'catalog',
      'ids': ['mystery'],
    });
    expect(genres.last['ids'], ['fantasy']);
  });

  test('reads only Dublin Core subjects', () {
    final package = inspectEpubPackage(
      utf8.encode(
        '''<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:x="urn:x">
<dc:title>T</dc:title><x:subject>Horror</x:subject>
<dc:subject>Fantasy</dc:subject></metadata><manifest/></package>''',
      ),
      'OEBPS/content.opf',
    );
    expect(package.subjects, ['Fantasy']);
  });
  for (final (name, package, expected) in <(String, String?, List<String>?)>[
    ('locked.cbr', null, null),
    ('unreadable.epub', '<package', null),
    (
      'readable.epub',
      '<package xmlns="http://www.idpf.org/2007/opf">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:subject>Fantasy</dc:subject></metadata>'
          '<manifest/><spine/></package>',
      ['fantasy'],
    ),
  ]) {
    test('genres reflect metadata actually read from protected $name', () async {
      final t = await TempLibrary.create();
      final table = _table();
      final mapping = Library(
        t.store,
        managedDirectory: t.managedDirectory,
        genreAliases: table,
        inspectors: const {
          BookFormat.epub: EpubInspector(includeCover: false),
          BookFormat.cbr: CbzInspector(includeCover: false),
        },
      );
      final file = File(t.path(name));
      if (package == null) {
        File('../../fixtures/cbr/locked.cbr').copySync(file.path);
      } else {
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
              'META-INF/license.lcpl',
              '{"id":"synthetic-license","encryption":{"profile":"http://readium.org/lcp/basic-profile"}}',
            ),
          )
          ..addFile(ArchiveFile.string('content.opf', package));
        file.writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      }
      final book = (await mapping.importFile(file.path, managed: false)).book!;
      expect(book.protection, BookProtection.drm);
      Future<PublicationMetadata> stored() async => PublicationMetadata.decode(
        (await t.select(
              'SELECT publication_metadata FROM books',
            )).single['publication_metadata']
            as String?,
      );

      final imported = await stored();
      expect(imported.genres?.ids, expected);
      if (expected == null) expect(imported.genreStrings, isNull);
      await t.execute('''UPDATE books SET publication_metadata =
        json_remove(publication_metadata, '\$.genres', '\$.genre_strings')''');
      await mapping.refreshGenres();
      final refreshed = await stored();
      expect(refreshed.genreStrings, imported.genreStrings);
      expect(refreshed.genres?.ids, expected);
      expect(refreshed.genres?.aliases, expected == null ? null : table.hash);
    });
  }

  test('fits unmapped genre strings when stored', () {
    final empty = const PublicationMetadata(
      title: '',
      genreStrings: [],
    ).encode().length;
    // Room for an empty list but not for one subject.
    final preview = PublicationMetadata(
      title: 'T' * (16384 - empty),
      genreStrings: genreStrings(subjects: ['Fantasy']),
    );
    expect(PublicationMetadata.decode(preview.encode()).genreStrings, isEmpty);
    expect(
      () => PublicationMetadata(title: 'T' * 16384).encode(),
      throwsA(isA<CoreException>()),
    );
  });
}

final class _CancelOnCleanup implements Directory {
  _CancelOnCleanup(this.directory, this.cancellation);

  final Directory directory;
  final CancellationToken cancellation;

  @override
  String get path => directory.path;

  @override
  Future<Directory> createTemp([String? prefix]) async =>
      _CancelOnCleanup(await directory.createTemp(prefix), cancellation);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    cancellation.cancel();
    return directory.delete(recursive: recursive);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
