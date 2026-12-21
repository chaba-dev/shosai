import 'dart:io';

import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart' show EpubSeriesSource;
import 'package:test/test.dart';

import 'support/library_fixtures.dart';
import 'support/temp_store.dart';

void main() {
  late TempLibrary t;
  late LibraryEditions shelf;
  var sequence = 0;
  setUp(() async {
    t = await TempLibrary.create();
    shelf = LibraryEditions(t.store);
  });

  test('the schema keeps only content digests as members', () async {
    final id = await shelf.createCollection('Mine');
    Future<int> insert(String key) =>
        t.execute('INSERT INTO collection_members VALUES (?, ?, 0)', [id, key]);
    for (final key in [
      'hash:',
      'hash:${'a' * 63}',
      'hash:${'g' * 64}',
      'hash:${'A' * 64}',
      'path:${'a' * 64}',
    ]) {
      await expectLater(insert(key), throwsA(isA<CoreException>()));
    }
    await insert('hash:${'a1' * 32}');
    expect(await t.count('collection_members'), 1);
  });

  /// An opened book. Books of one title and format pair into one edition
  /// when one is an EPUB and the other a PDF.
  Future<Book> book(
    String title, {
    String format = 'epub',
    String? hash,
    String? author = 'Ada Lee',
    List<EpubSeriesAssertion>? epubSeries,
  }) async {
    hash ??= (++sequence).toRadixString(16).padLeft(64, '0');
    final path = '/books/$hash.$format';
    final id = await t.execute(
      '''INSERT INTO books(title, author, format, file_path, storage_kind,
      original_path, content_hash, file_size, publication_metadata)
      VALUES (?, ?, ?, ?, 'referenced', ?, ?, 20, ?)''',
      [
        title,
        author,
        format,
        path,
        path,
        hash,
        PublicationMetadata(
          title: title,
          contributors: [?author],
          edition: '2',
          language: 'en',
          epubSeries: epubSeries,
        ).encode(),
      ],
    );
    return (await t.library.get(id))!;
  }

  Future<List<BookEdition>> all() async =>
      (await shelf.page(sourceLocations: [], sort: LibrarySort.title)).editions;

  Future<String> card(String title) async =>
      (await all()).singleWhere((e) => e.displayFile.title == title).id;

  Future<List<String>> filesOf(List<String> ids) async {
    final files = (await shelf.seriesFiles(ids, sourceLocations: [])).values;
    return [for (final f in files) ...f.keys];
  }

  Future<String> keyOf(Book book) async => 'hash:${book.contentHash}';

  Future<EditionPage> shown(String collection) =>
      shelf.collectionPage(collection, sourceLocations: []);

  Future<String> snap(String collection) async =>
      (await shown(collection)).snapshot!;

  /// Each card of [collection] as its title and member formats.
  Future<List<String>> cards(String collection) async => [
    for (final e in (await shown(collection)).editions)
      '${e.displayFile.title}:${e.files.map((f) => f.format.name).join('+')}',
  ];

  test('names are trimmed and unique under canonical caseless matching, '
      'keeping the reader\'s spelling', () async {
    final id = await shelf.createCollection('  Café reading ');
    expect(
      (await shelf.collections(sourceLocations: [])).single.name,
      'Café reading',
    );
    // A decomposed é and another case are the same name.
    for (final name in ['CAFE\u0301 READING', 'café reading']) {
      await expectLater(
        shelf.createCollection(name),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.conflict,
          ),
        ),
      );
    }
    for (final name in ['', '   ', 'x' * (collectionNameLimit + 1)]) {
      await expectLater(
        shelf.createCollection(name),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.invalidRequest,
          ),
        ),
      );
    }
    // A collection may change its own name's spelling, not take another's.
    await shelf.renameCollection(id, 'CAFÉ Reading');
    final other = await shelf.createCollection('Research');
    await expectLater(
      shelf.renameCollection(other, 'café READING'),
      throwsA(isA<CoreException>()),
    );
    // Names are not identities, and collections are listed by name.
    await shelf.renameCollection(id, 'Summer');
    expect(
      [for (final c in await shelf.collections(sourceLocations: [])) c.name],
      ['Research', 'Summer'],
    );
    expect(
      [
        for (final c in await shelf.collections(
          sourceLocations: [],
          query: 'summ',
        ))
          c.id,
      ],
      [id],
    );
  });

  test('adding a member again changes nothing, and a collection counts '
      'its cards', () async {
    for (final title in ['A', 'B', 'C', 'D']) {
      await book(title);
    }
    final id = await shelf.createCollection(
      'Mine',
      files: await filesOf([await card('B'), await card('A')]),
    );
    final before = await snap(id);
    await shelf.addToCollection(id, await filesOf([await card('B')]));
    expect(await snap(id), before);
    await shelf.addToCollection(
      id,
      await filesOf([await card('C'), await card('B'), await card('D')]),
    );
    expect(await cards(id), ['A:epub', 'B:epub', 'C:epub', 'D:epub']);
    expect((await shown(id)).bookCount, 4);
    final summary = (await shelf.collections(sourceLocations: [])).single;
    expect(summary.bookCount, 4);
    expect(summary.sort, CollectionSort.initial);
  });

  test('a collection sorts by title until the reader picks another sort, '
      'which it keeps, and its covers follow it', () async {
    // Added out of every order a sort could give.
    final zoe = await book('Zoe', author: 'Bryn');
    final anna = await book('anna', author: 'Cy');
    final mid = await book('Mid', author: null);
    final echo = await book('Echo', author: 'Bryn');
    final read = {
      zoe: '2026-03-01T00:00:00Z',
      anna: null,
      mid: '2026-01-01T00:00:00Z',
      echo: '2026-03-01T00:00:00Z',
    };
    for (final MapEntry(key: book, value: lastRead) in read.entries) {
      await t.execute(
        "UPDATE books SET date_added = '2026-02-01T00:00:00Z', last_read = ? "
        'WHERE id = ?',
        [lastRead, book.id],
      );
    }
    final id = await shelf.createCollection(
      'Mine',
      files: [
        for (final b in [mid, zoe, echo, anna]) await keyOf(b),
      ],
    );
    final other = await shelf.createCollection(
      'Other',
      files: [await keyOf(zoe), await keyOf(anna)],
    );
    final snapshot = await snap(id);
    Future<List<String>> titles([CollectionSort? sort]) async {
      if (sort != null) await shelf.sortCollection(id, sort);
      return [for (final e in (await shown(id)).editions) e.displayFile.title];
    }

    // Title ignores case.
    expect(await titles(), ['anna', 'Echo', 'Mid', 'Zoe']);
    expect(
      await titles(const CollectionSort(LibrarySort.title, descending: true)),
      ['Zoe', 'Mid', 'Echo', 'anna'],
    );
    // Ties on author go by title, ascending either way; no author is last
    // either way.
    expect(await titles(const CollectionSort(LibrarySort.author)), [
      'Echo',
      'Zoe',
      'anna',
      'Mid',
    ]);
    expect(
      await titles(const CollectionSort(LibrarySort.author, descending: true)),
      ['anna', 'Echo', 'Zoe', 'Mid'],
    );
    // Recent is when a book was last read, or added where it never was;
    // ties go by title, ascending either way.
    expect(
      await titles(const CollectionSort(LibrarySort.recent, descending: true)),
      ['Echo', 'Zoe', 'anna', 'Mid'],
    );
    expect(await titles(const CollectionSort(LibrarySort.recent)), [
      'Mid',
      'anna',
      'Echo',
      'Zoe',
    ]);
    // The sort is the collection's own: kept, named by its page and shown
    // by its summary and its covers, and no change to its membership.
    expect(await snap(id), snapshot);
    expect(
      (await shown(id)).collectionSort,
      const CollectionSort(LibrarySort.recent),
    );
    final summaries = {
      for (final c in await shelf.collections(sourceLocations: [])) c.id: c,
    };
    expect(summaries[id]!.sort, const CollectionSort(LibrarySort.recent));
    expect(
      [for (final e in summaries[id]!.covers) e.displayFile.title],
      ['Mid', 'anna', 'Echo'],
    );
    expect(summaries[other]!.sort, CollectionSort.initial);
    expect(
      [for (final e in summaries[other]!.covers) e.displayFile.title],
      ['anna', 'Zoe'],
    );
    expect(
      (await shelf.collection(id, sourceLocations: []))!.sort,
      const CollectionSort(LibrarySort.recent),
    );
    await expectLater(
      shelf.sortCollection('collection:gone', CollectionSort.initial),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.notFound,
        ),
      ),
    );
  });

  test('a collection keeps its sort and members through a restart', () async {
    final a = await book('Alpha');
    final b = await book('Bravo');
    await book('Outside');
    final id = await shelf.createCollection(
      'Mine',
      files: [await keyOf(a), await keyOf(b)],
    );
    const sort = CollectionSort(LibrarySort.title, descending: true);
    await shelf.sortCollection(id, sort);
    // A restart: the writer closes before the next start opens the file.
    // Closing again at teardown is a no-op.
    final path = t.store.path;
    await t.store.close();
    final reopened = await Store.open(path);
    addTearDown(reopened.close);
    final restarted = LibraryEditions(reopened);
    final summary = await restarted.collection(id, sourceLocations: []);
    expect(summary!.sort, sort);
    expect(summary.bookCount, 2);
    final page = await restarted.collectionPage(id, sourceLocations: []);
    expect(page.collectionSort, sort);
    expect(
      [for (final e in page.editions) e.displayFile.title],
      ['Bravo', 'Alpha'],
    );
  });

  test('a card read from its collection holds only its member files, and '
      'one collection is read by id for its page', () async {
    final epub = await book('Pair');
    final pdf = await book('Pair', format: 'pdf');
    final pair = await card('Pair');
    final id = await shelf.createCollection('Mine', files: [await keyOf(epub)]);
    // The reader prefers the PDF on the shelf; the collection never offers it.
    await shelf.prefer(pair, await keyOf(pdf));
    final member = (await shelf.collectionEdition(
      id,
      pair,
      sourceLocations: [],
    ))!;
    expect(member.files.map((f) => f.format), [BookFormat.epub]);
    expect(member.preferred, isNull);
    expect(member.readingFile.key, await keyOf(epub));
    final other = await shelf.createCollection('Other');
    expect(
      await shelf.collectionEdition(other, pair, sourceLocations: []),
      isNull,
    );
    final summary = (await shelf.collection(id, sourceLocations: []))!;
    expect((summary.name, summary.bookCount), ('Mine', 1));
    expect(summary.covers.single.files.map((f) => f.format), [BookFormat.epub]);
    await shelf.deleteCollection(id);
    expect(await shelf.collection(id, sourceLocations: []), isNull);
  });

  test(
    'membership follows files through edition grouping and separation',
    () async {
      final epub = await book('Pair');
      final pdf = await book('Pair', format: 'pdf');
      await book('Other');
      final pair = await card('Pair');
      expect(
        (await all()).singleWhere((e) => e.id == pair).files,
        hasLength(2),
      );
      // Only the EPUB is a member; the grouped PDF is not made one.
      final id = await shelf.createCollection(
        'Mine',
        files: [await keyOf(epub)],
      );
      expect(await cards(id), ['Pair:epub']);
      // Checked only where every file it would add is already a member.
      expect(await shelf.collectionsOf([await keyOf(epub)]), {id});
      expect(await shelf.collectionsOf(await filesOf([pair])), isEmpty);
      // Separating shows each file's own membership again.
      await shelf.separate(pair, await keyOf(pdf));
      final editions = await all();
      final pdfCard = editions
          .singleWhere((e) => e.files.single.format == BookFormat.pdf)
          .id;
      final epubCard = editions
          .singleWhere(
            (e) =>
                e.displayFile.title == 'Pair' &&
                e.files.single.format == BookFormat.epub,
          )
          .id;
      expect(await cards(id), ['Pair:epub']);
      expect(await shelf.collectionsOf([await keyOf(pdf)]), isEmpty);
      // Adding the whole card adds every file it holds then.
      await shelf.group(pdfCard, epubCard, sources: []);
      await shelf.addToCollection(id, await filesOf([await card('Pair')]));
      expect(await cards(id), ['Pair:epub+pdf']);
    },
  );

  test('membership survives repeated grouping, preferred-file changes and '
      'add/remove without admitting the edition\'s other file or sharing '
      'notes', () async {
    final epub = await book('Pair');
    final pdf = await book('Pair', format: 'pdf');
    final solo = await book('Solo');
    final annotations = Annotations(t.store);
    await annotations.createNote(pdf.id, const BookAnchor(), 'PDF note');
    await annotations.createNote(solo.id, const BookAnchor(), 'Solo note');
    final id = await shelf.createCollection(
      'Mine',
      files: [await keyOf(epub), await keyOf(solo)],
    );

    /// Every row of the tables named [prefix]%.
    Future<Map<String, List<Map<String, Object?>>>> rows(String prefix) async =>
        {
          for (final row in await t.select(
            '''SELECT name FROM sqlite_master WHERE type = 'table'
        AND substr(name, 1, ?1) = ?2 ORDER BY name''',
            [prefix.length, prefix],
          ))
            row['name'] as String: await t.select(
              'SELECT * FROM ${row['name']} ORDER BY rowid',
            ),
        };
    Future<List<int>> noteCounts() async => [
      for (final b in [epub, pdf, solo])
        (await annotations.summary(b.id)).count,
    ];
    // Read the shelf first: the pair groups then, and the EPUB shows the
    // PDF's note through their edition.
    await all();
    final notes = await noteCounts();
    expect(notes, [1, 1, 1]);
    expect(await t.count('annotations'), 2);
    final annotated = await rows('annotation');
    expect(
      annotated.keys,
      containsAll(['annotations', 'annotation_projections']),
    );
    Future<List<String>> sortedCards() async => (await cards(id))..sort();
    const members = ['Pair:epub', 'Solo:epub'];
    for (var cycle = 0; cycle < 3; cycle++) {
      final pair = await card('Pair');
      expect(
        (await all()).singleWhere((e) => e.id == pair).files,
        hasLength(2),
      );
      await shelf.prefer(pair, await keyOf(pdf));
      await all();
      // Taken after the shelf is read, since grouping happens on a read.
      final shelved = await rows('shelf_');
      expect(shelved.keys, containsAll(['shelf_editions', 'shelf_members']));
      expect(await sortedCards(), members, reason: 'cycle $cycle');
      expect(await shelf.collectionsOf([await keyOf(pdf)]), isEmpty);
      // Adding a member again changes nothing.
      final before = await snap(id);
      await shelf.addToCollection(id, [await keyOf(epub)]);
      expect(await snap(id), before);
      expect(await sortedCards(), members);
      await shelf.removeFromCollection(
        id,
        [pair],
        snapshot: before,
        sourceLocations: [],
      );
      expect(await cards(id), ['Solo:epub']);
      expect(await shelf.collectionsOf([await keyOf(epub)]), isEmpty);
      await shelf.addToCollection(id, [await keyOf(epub)]);
      expect(await sortedCards(), members);
      expect(await shelf.collectionsOf([await keyOf(pdf)]), isEmpty);
      // Notes and the shelf's grouping are untouched.
      await all();
      expect(await rows('shelf_'), shelved, reason: 'cycle $cycle');
      expect(await rows('annotation'), annotated, reason: 'cycle $cycle');
      expect(await noteCounts(), notes);
      await shelf.separate(pair, await keyOf(pdf));
      final editions = await all();
      final pdfCard = editions
          .singleWhere((e) => e.files.single.format == BookFormat.pdf)
          .id;
      final epubCard = editions
          .singleWhere(
            (e) =>
                e.displayFile.title == 'Pair' &&
                e.files.single.format == BookFormat.epub,
          )
          .id;
      expect(await sortedCards(), members);
      expect(await shelf.collectionsOf([await keyOf(pdf)]), isEmpty);
      await shelf.group(pdfCard, epubCard, sources: []);
    }
    expect(await sortedCards(), members);
    expect(await noteCounts(), notes);
  });

  test('a collapsed card shows its members as one and removes all of '
      'them', () async {
    final x = await book('X');
    final pair = await book('Pair');
    final y = await book('Y');
    final pdf = await book('Pair', format: 'pdf');
    final epubCard = await card('Pair');
    await shelf.separate(epubCard, await keyOf(pdf));
    final id = await shelf.createCollection(
      'Mine',
      files: [
        for (final b in [x, pair, y, pdf]) await keyOf(b),
      ],
    );
    final other = await shelf.createCollection(
      'Other',
      files: [await keyOf(pdf)],
    );
    // The two Pair cards tie on title.
    expect((await cards(id))..sort(), [
      'Pair:epub',
      'Pair:pdf',
      'X:epub',
      'Y:epub',
    ]);
    final pdfCard = (await all())
        .singleWhere((e) => e.files.single.format == BookFormat.pdf)
        .id;
    await shelf.group(pdfCard, epubCard, sources: []);
    final grouped = await card('Pair');
    expect(await cards(id), ['Pair:epub+pdf', 'X:epub', 'Y:epub']);
    await shelf.separate(grouped, await keyOf(pdf));
    expect((await cards(id))..sort(), [
      'Pair:epub',
      'Pair:pdf',
      'X:epub',
      'Y:epub',
    ]);
    await shelf.group(
      (await all())
          .singleWhere((e) => e.files.single.format == BookFormat.pdf)
          .id,
      (await all())
          .singleWhere(
            (e) =>
                e.displayFile.title == 'Pair' &&
                e.files.single.format == BookFormat.epub,
          )
          .id,
      sources: [],
    );
    // Removing the card removes both memberships here, and none elsewhere.
    await shelf.removeFromCollection(id, snapshot: await snap(id), [
      await card('Pair'),
    ], sourceLocations: []);
    expect(await cards(id), ['X:epub', 'Y:epub']);
    expect(await cards(other), ['Pair:pdf']);
  });

  test('removing a book hides its membership until identical bytes return; '
      'deleting a collection forgets it', () async {
    final kept = await book('Kept');
    final gone = await book('Gone');
    final id = await shelf.createCollection(
      'Mine',
      files: [await keyOf(gone), await keyOf(kept)],
    );
    final doomed = await shelf.createCollection(
      'Doomed',
      files: [await keyOf(kept)],
    );
    await t.library.remove(gone.id);
    expect(await cards(id), ['Kept:epub']);
    // The same bytes come back under another path: a member again.
    final back = await book('Gone again', hash: gone.contentHash);
    expect(await cards(id), ['Gone again:epub', 'Kept:epub']);
    // Changed bytes with the same title are a new book, not a member.
    final changed = await book('Kept');
    expect(await cards(id), ['Gone again:epub', 'Kept:epub']);
    expect(
      [for (final e in (await shown(id)).editions) e.files.single.book!.id],
      [back.id, kept.id],
    );
    expect(changed.id, isNot(kept.id));
    await shelf.deleteCollection(doomed);
    expect(
      [for (final c in await shelf.collections(sourceLocations: [])) c.id],
      [id],
    );
    await expectLater(
      shelf.collectionPage(doomed, sourceLocations: []),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.notFound,
        ),
      ),
    );
    // Organizing changed no book.
    expect(await t.library.get(kept.id), isNotNull);
    expect(await t.count('books'), 3);
  });

  test('organizing collections and series leaves source bytes, paths, '
      'offline copies and annotations unchanged', () async {
    final epub = await t.importBook(
      t.copyFixture('sample.epub', 'outside/sample.epub'),
    );
    final pdf = await t.importBook(
      t.copyFixture('sample.pdf', 'outside/sample.pdf'),
      managed: true,
    );
    expect(
      File(pdf.path).resolveSymbolicLinksSync(),
      startsWith(Directory(t.managedDirectory).resolveSymbolicLinksSync()),
    );
    final named = await book(
      'Named',
      epubSeries: [
        (
          source: EpubSeriesSource.calibre,
          name: 'Told',
          position: '1',
          identifier: null,
        ),
      ],
    );
    // A kept offline copy, made through the cache as reading makes it.
    final offline = await BookFileCache(t.store, t.path('cache')).withFile(
      epub,
      () => File(epub.path).openRead(),
      (path) async => path,
      keep: true,
    );
    expect(File(offline).readAsBytesSync(), File(epub.path).readAsBytesSync());
    await Annotations(
      t.store,
    ).createNote(epub.id, const BookAnchor(), 'Margin note');
    await all();
    final tables = [
      for (final row in await t.select(
        '''SELECT name FROM sqlite_master WHERE type = 'table' AND (
          name = 'books' OR name LIKE 'book\\_%' ESCAPE '\\'
          OR name LIKE 'annotation%' OR name LIKE 'bookmark%'
          OR name LIKE 'shelf\\_%' ESCAPE '\\') ORDER BY name''',
      ))
        row['name']! as String,
    ];
    expect(tables, containsAll(['books', 'book_file_cache', 'annotations']));
    Future<Map<String, Object>> state() async => {
      for (final file in [
        epub.path,
        pdf.path,
        pdf.originalPath,
        named.path,
        offline,
      ])
        file: File(file).existsSync() ? File(file).readAsBytesSync() : 'none',
      'managed': [for (final e in t.managedEntries()) e.path]..sort(),
      for (final table in tables)
        table: [
          for (final row in await t.select('SELECT * FROM $table')) '$row',
        ]..sort(),
    };
    final before = await state();
    expect((before['book_file_cache']! as List), hasLength(1));
    expect((before['annotations']! as List), hasLength(1));

    final epubKey = await keyOf(epub);
    final pdfKey = await keyOf(pdf);
    final id = await shelf.createCollection('Mine', files: [epubKey, pdfKey]);
    await shelf.renameCollection(id, 'Ours');
    await shelf.sortCollection(
      id,
      const CollectionSort(LibrarySort.title, descending: true),
    );
    final series = await shelf.createSeries('Run', [epubKey, pdfKey]);
    await shelf.renameSeries(await shelf.seriesNaming(series), 'Saga');
    await shelf.removeFromSeries(series, [pdfKey]);
    final told = await shelf.seriesAssertions([await keyOf(named)]);
    await shelf.rejectAssertion(told.single);
    await shelf.deleteCollection(id);
    await all();

    expect(await state(), before);
  });

  test(
    'a deleted collection stays deleted when its book is reimported',
    () async {
      final path = t.copyFixture('sample.epub', 'outside/sample.epub');
      final first = await t.importBook(path);
      final key = await keyOf(first);
      final kept = await shelf.createCollection('Kept', files: [key]);
      final doomed = await shelf.createCollection('Doomed', files: [key]);
      await shelf.deleteCollection(doomed);
      await t.library.remove(first.id);
      final again = await t.importBook(path);
      expect(again.contentHash, first.contentHash);
      expect(
        [for (final c in await shelf.collections(sourceLocations: [])) c.name],
        ['Kept'],
      );
      expect(await shelf.collectionsOf([key]), {kept});
    },
  );

  test('an unopened source joins only after verification and stays a member '
      'when its content moves', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const entry = LocationEntry(
      key: 'id:far',
      name: 'Far away.epub',
      isDirectory: false,
      size: 40,
      revision: 'r1',
    );
    await locations.scan('dropbox', generation, [entry]);
    final page = await shelf.page(sourceLocations: ['dropbox']);
    final source = page.editions.single;
    final files = await shelf.seriesFiles(
      [source.id],
      sourceLocations: ['dropbox'],
    );
    final keys = files.values.single.keys;
    expect(keys.single, startsWith('source:'));
    await expectLater(
      shelf.createCollection('Mine', files: keys),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
    expect(await shelf.collections(sourceLocations: ['dropbox']), isEmpty);
    const hash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    await locations.scan('dropbox', generation, [
      LocationEntry(
        key: entry.key,
        name: entry.name,
        isDirectory: false,
        revision: entry.revision,
        size: entry.size,
        sha256: hash,
      ),
    ]);
    final id = await shelf.createCollection('Mine', files: keys);
    Future<List<String>> titles() async => [
      for (final e in (await shelf.collectionPage(
        id,
        sourceLocations: ['dropbox'],
      )).editions)
        e.displayFile.title,
    ];
    expect(await titles(), ['Far away']);
    await locations.scan('dropbox', generation, [
      LocationEntry(
        key: 'id:moved',
        name: 'Near by.epub',
        isDirectory: false,
        revision: 'r2',
        size: 40,
        sha256: hash,
      ),
    ]);
    expect(await titles(), ['Near by']);
  });

  test('an opened source book keeps its collection and series while its '
      'connection is unavailable or removed, and is shown again on '
      'reconnection', () async {
    final opened = await t.importBook(t.copyFixture('sample.epub', 'b.epub'));
    final locations = LibraryLocations(t.store);
    const copy = LocationEntry(
      key: 'id:book',
      name: 'book.epub',
      isDirectory: false,
      size: 1234,
      revision: '3',
    );
    final generation = await locations.connect('drive', 'Google Drive');
    await locations.scan('drive', generation, [copy]);
    await locations.admit('drive', generation, copy, opened.contentHash);
    await locations.locate(opened.contentHash, (
      locationId: 'drive',
      key: copy.key,
    ), generation: generation);
    final key = await keyOf(opened);
    final id = await shelf.createCollection('Mine', files: [key]);
    final series = await shelf.createSeries('Kept', [key]);
    Future<List<Object?>> records() async => [
      await t.select('SELECT * FROM collection_members'),
      await t.select('SELECT * FROM series_file_corrections'),
    ];
    final before = await records();
    expect(before, everyElement(hasLength(1)));
    Future<void> expectShown(LocationFailure? failure) async {
      final card = (await shown(id)).editions.single;
      expect(card.files.single.book!.id, opened.id);
      expect(card.files.single.book!.locationFailure, failure);
      expect((await all()).single.id, card.id);
      expect((await shelf.seriesOf(card.id))!.id, series);
      expect(
        (await shelf.page(
          sourceLocations: [],
          seriesId: series,
        )).editions.single.id,
        card.id,
      );
    }

    await expectShown(null);
    // Offline, then disconnected: the book, its membership and its series
    // stay, shown as unavailable.
    await locations.unavailable('drive', generation, LocationFailure.offline);
    await expectShown(LocationFailure.offline);
    await locations.remove('drive');
    await locations.clearCatalog('drive');
    await expectShown(LocationFailure.revoked);
    expect(await records(), before);
    // The same file under a new grant is the same book again.
    final again = await locations.connect('drive2', 'Google Drive');
    expect(await locations.scan('drive2', again, [copy]), {copy.key});
    await expectShown(null);
    expect(await records(), before);
  });

  test('a chosen source known only by its revision joins once read, '
      'unless it changed while read', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const entry = LocationEntry(
      key: 'id:far',
      name: 'Far away.epub',
      isDirectory: false,
      size: 40,
      revision: 'r1',
    );
    await locations.scan('dropbox', generation, [entry]);
    final source = (await shelf.page(
      sourceLocations: ['dropbox'],
    )).editions.single;
    final chosen = (await shelf.seriesFiles(
      [source.id],
      sourceLocations: ['dropbox'],
    )).values.single;
    // Known by its revision, it is not among the files still to read.
    expect(chosen.unread, isEmpty);
    expect(chosen.keys.single, startsWith('source:'));
    final dropbox = _Revisioned('dropbox', List.filled(40, 7), revision: 'r2');
    await locations.readSeriesDigests(dropbox, generation, keys: [entry.key]);
    await expectLater(
      shelf.createCollection('Mine', files: chosen.keys),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
    dropbox.revision = 'r1';
    await locations.readSeriesDigests(dropbox, generation, keys: [entry.key]);
    final id = await shelf.createCollection('Mine', files: chosen.keys);
    Future<List<String>> titles() async => [
      for (final e in (await shelf.collectionPage(
        id,
        sourceLocations: ['dropbox'],
      )).editions)
        e.displayFile.title,
    ];
    expect(await titles(), ['Far away']);
    // Listed again at that revision, it keeps the digest read.
    await locations.scan('dropbox', generation, [entry]);
    expect(await titles(), ['Far away']);
  });

  test('Select all and a series card list books in the order their shelf '
      'shows', () async {
    for (final title in ['Bravo', 'Charlie', 'Alpha']) {
      await book(title);
    }
    Future<List<String>> titles(Map<String, SeriesFiles> books) async {
      final editions = await all();
      return [
        for (final id in books.keys)
          editions.singleWhere((e) => e.id == id).displayFile.title,
      ];
    }

    expect(
      await titles(
        await shelf.shelfBooks(sourceLocations: [], sort: LibrarySort.title),
      ),
      ['Alpha', 'Bravo', 'Charlie'],
    );
    // A manual series lists its books by title, not the order they joined.
    final series = await shelf.createSeries(
      'Run',
      await filesOf([await card('Charlie'), await card('Alpha')]),
    );
    expect(
      await titles(
        await shelf.shelfBooks(sourceLocations: [], seriesId: series),
      ),
      ['Alpha', 'Charlie'],
    );
  });

  test('a collection lists every card past one page, in its sort and with '
      'only its member files, as its filter shows it', () async {
    final pair = await book('Pair');
    await book('Pair', format: 'pdf');
    final many = [
      for (var i = 0; i < 55; i++)
        await book('Book ${i.toString().padLeft(2, '0')}'),
    ];
    final id = await shelf.createCollection(
      'Many',
      files: [await keyOf(pair), for (final b in many) await keyOf(b)],
    );
    await shelf.sortCollection(
      id,
      const CollectionSort(LibrarySort.title, descending: true),
    );
    final editions = (await shelf.page(
      sourceLocations: [],
      limit: 500,
    )).editions;
    String title(String id) =>
        editions.singleWhere((e) => e.id == id).displayFile.title;
    final listed = await shelf.collectionBooks(id, sourceLocations: []);
    expect(
      [for (final id in listed.books.keys) title(id)],
      [
        'Pair',
        for (var i = 54; i >= 0; i--) 'Book ${i.toString().padLeft(2, '0')}',
      ],
    );
    // The card stands for the EPUB and its PDF; only the EPUB is a member.
    final pairCard = editions.singleWhere((e) => e.displayFile.title == 'Pair');
    expect(pairCard.files, hasLength(2));
    expect(listed.books[pairCard.id]!.keys, [await keyOf(pair)]);
    expect(listed.snapshot, (await shown(id)).snapshot);
    final filtered = await shelf.collectionBooks(
      id,
      sourceLocations: [],
      query: 'Book 0',
    );
    expect(
      [for (final id in filtered.books.keys) title(id)],
      [for (var i = 9; i >= 0; i--) 'Book 0$i'],
    );
  });

  test('a change written against an older page is refused, and the page '
      'names each change to membership', () async {
    final epub = await book('Pair');
    final pdf = await book('Pair', format: 'pdf');
    await book('Other');
    await shelf.separate(await card('Pair'), await keyOf(pdf));
    final id = await shelf.createCollection(
      'Mine',
      files: [
        await keyOf(epub),
        await filesOf([await card('Other')]),
      ].expand((k) => k is List<String> ? k : [k as String]).toList(),
    );
    final before = await snap(id);
    final epubCard = (await all())
        .singleWhere(
          (e) =>
              e.files.single.format == BookFormat.epub &&
              e.displayFile.title == 'Pair',
        )
        .id;
    // A second member joins the card the reader saw with one file.
    await shelf.addToCollection(id, [await keyOf(pdf)]);
    final added = await snap(id);
    expect(added, isNot(before));
    final pdfCard = (await all())
        .singleWhere((e) => e.files.single.format == BookFormat.pdf)
        .id;
    await shelf.group(pdfCard, epubCard, sources: []);
    expect(await snap(id), isNot(added));
    final conflict = throwsA(
      isA<CoreException>().having(
        (e) => e.kind,
        'kind',
        CoreErrorKind.conflict,
      ),
    );
    await expectLater(
      shelf.removeFromCollection(
        id,
        [await card('Pair')],
        snapshot: before,
        sourceLocations: [],
      ),
      conflict,
    );
    await expectLater(
      shelf.removeFromCollection(
        id,
        [await card('Other')],
        snapshot: added,
        sourceLocations: [],
      ),
      conflict,
    );
    expect(await cards(id), ['Other:epub', 'Pair:epub+pdf']);
    // A removal names a new state too.
    final current = await snap(id);
    await shelf.removeFromCollection(
      id,
      [await card('Pair')],
      snapshot: current,
      sourceLocations: [],
    );
    expect(await snap(id), isNot(current));
    expect(await cards(id), ['Other:epub']);
  });

  test('filters and sorts read a card\'s member files alone', () async {
    final epub = await book('Zebra');
    final pdf = await book('Zebra', format: 'pdf');
    await t.execute("UPDATE books SET title = 'Aardvark' WHERE format = 'pdf'");
    final m = await book('Middle');
    final id = await shelf.createCollection(
      'Mine',
      files: [await keyOf(m), await keyOf(epub)],
    );
    final pair = (await all()).singleWhere((e) => e.files.length == 2);
    expect(pair.files, hasLength(2));
    await shelf.createSeries('PDF Only Series', [await keyOf(pdf)]);
    await shelf.createSeries('Member Series', [await keyOf(epub)]);
    final first = await shelf.collectionPage(id, sourceLocations: [], limit: 1);
    expect(first.editions.single.displayFile.title, 'Middle');
    expect(first.hasMore, isTrue);
    Future<List<String>> titles({
      BookFormat? format,
      String query = '',
    }) async => [
      for (final e in (await shelf.collectionPage(
        id,
        sourceLocations: [],
        format: format,
        query: query,
      )).editions)
        e.displayFile.title,
    ];
    // Only the EPUB is a member: a PDF filter and the PDF's title find
    // nothing, and the card sorts by the EPUB's title.
    expect(await titles(format: BookFormat.pdf), isEmpty);
    expect(await titles(query: 'aardvark'), isEmpty);
    expect(await titles(query: 'zebra'), ['Zebra']);
    expect(await titles(query: 'PDF Only Series'), isEmpty);
    expect(await titles(query: 'Member Series'), ['Zebra']);
    await shelf.sortCollection(
      id,
      const CollectionSort(LibrarySort.title, descending: true),
    );
    expect(await titles(), ['Zebra', 'Middle']);
    // The Collections list reads every collection's covers at once, each by
    // its own member files and in its own sort.
    final other = await shelf.createCollection(
      'Other',
      files: [await keyOf(pdf), await keyOf(m)],
    );
    final covers = {
      for (final c in await shelf.collections(sourceLocations: []))
        c.id: [for (final e in c.covers) e.displayFile.title],
    };
    expect(covers, {
      id: ['Zebra', 'Middle'],
      other: ['Aardvark', 'Middle'],
    });
  });

  test('a verified source hidden after removal keeps its membership '
      'for identical bytes added again', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    LocationEntry entry({String? sha}) => LocationEntry(
      key: 'id:dup',
      name: 'Dup.epub',
      isDirectory: false,
      size: 20,
      revision: 'r1',
      sha256: sha,
    );
    const hash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    await locations.scan('drive', generation, [entry(sha: hash)]);
    final source = (await shelf.page(
      sourceLocations: ['drive'],
    )).editions.single;
    final keys = (await shelf.seriesFiles(
      [source.id],
      sourceLocations: ['drive'],
    )).values.single.keys;
    expect(keys.single, 'hash:$hash');
    final id = await shelf.createCollection('Mine', files: keys);
    final gone = await book('Gone', hash: hash);
    await t.library.remove(gone.id);
    // A listing of the same removed content stays hidden.
    await locations.scan('drive', generation, [entry(sha: gone.contentHash)]);
    expect(await t.select('SELECT file_key FROM collection_members'), [
      {'file_key': 'hash:${gone.contentHash}'},
    ]);
    await book('Gone back', hash: gone.contentHash);
    expect(await cards(id), ['Gone back:epub']);
  });

  test('a store at schema 31 reads digests, and upgraded keeps its sources '
      'for collections', () async {
    final directory = tempDataDirectory();
    final path = '${directory.path}/library.sqlite3';
    final old = await Store.open(
      path,
      migrations: schemaMigrations.where((m) => m.version <= 31).toList(),
    );
    final oldLocations = LibraryLocations(old);
    final generation = await oldLocations.connect('drive', 'Drive');
    const entry = LocationEntry(
      key: 'id:kept',
      name: 'Kept.epub',
      isDirectory: false,
      size: 40,
      revision: 'r1',
      sha256:
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    );
    // As a scan at schema 31 lists the file.
    await old.transaction((db) {
      db.execute(
        '''INSERT INTO library_source_files
           (location_id, locator_key, name, size, revision, content_hash)
           VALUES ('drive', ?, ?, ?, ?, ?)''',
        [entry.key, entry.name, entry.size, entry.revision, entry.sha256],
      );
      db.execute("INSERT INTO series_listings VALUES ('drive', 1)");
    });
    await oldLocations.readSeriesDigests(const _Unread('drive'), generation);
    await LibraryEditions(old).page(sourceLocations: ['drive']);
    await old.close();
    final upgraded = await Store.open(path);
    addTearDown(upgraded.close);
    expect(upgraded.schemaVersion, schemaMigrations.last.version);
    final editions = LibraryEditions(upgraded);
    final source = (await editions.page(
      sourceLocations: ['drive'],
    )).editions.single;
    final id = await editions.createCollection(
      'Mine',
      files: (await editions.seriesFiles(
        [source.id],
        sourceLocations: ['drive'],
      )).values.single.keys,
    );
    expect(
      [
        for (final e in (await editions.collectionPage(
          id,
          sourceLocations: ['drive'],
        )).editions)
          e.displayFile.title,
      ],
      ['Kept'],
    );
  });

  test(
    'schema 33 upgrades keep collections, per-file evidence and zoom',
    () async {
      final directory = tempDataDirectory();
      final path = '${directory.path}/library.sqlite3';
      final old = await Store.open(
        path,
        migrations: schemaMigrations.where((m) => m.version <= 33).toList(),
      );
      expect(old.schemaVersion, 33);
      final bookIds = <int>[];
      const positions = [
        ReadingPosition(unit: 1, offset: 82, zoom: .8),
        ReadingPosition(
          unit: 7,
          zoom: 1.25,
          manualZoom: true,
          pdfX: 317.5,
          pdfY: 183.25,
          rightToLeft: true,
          twoPages: true,
          continuous: false,
        ),
      ];
      for (var i = 1; i <= 2; i++) {
        final hash = '$i'.padLeft(64, '0');
        final format = i == 2 ? 'cbz' : 'epub';
        final bookId = await executeSql(
          old,
          '''INSERT INTO books(title, format, file_path,
        storage_kind, original_path, content_hash, file_size, publication_metadata)
        VALUES (?, ?, ?, 'referenced', ?, ?, 20, ?)''',
          [
            [
              'Book $i',
              format,
              '/$i.$format',
              '/$i.$format',
              hash,
              PublicationMetadata(
                title: 'Book $i',
                contributors: const ['A'],
                epubSeries: i == 2
                    ? []
                    : [
                        (
                          source: EpubSeriesSource.epub3,
                          name: 'One',
                          position: '1.10',
                          identifier: null,
                        ),
                        (
                          source: EpubSeriesSource.calibre,
                          name: 'Two',
                          position: '3',
                          identifier: null,
                        ),
                      ],
              ).encode(),
            ],
          ],
        );
        bookIds.add(bookId);
        await ReadingState(old).save(bookId, positions[i - 1], unitCount: 12);
      }
      final beforeShelf = LibraryEditions(old);
      await beforeShelf.page(sourceLocations: []);
      final id = await beforeShelf.createCollection(
        'Kept',
        files: ['hash:${'2'.padLeft(64, '0')}', 'hash:${'1'.padLeft(64, '0')}'],
      );
      // Schema 35 adds each collection's sort beside what it had.
      const keptRows = {
        'books': 'SELECT * FROM books',
        'collections': '''SELECT id, name, name_key, search_name, created_at,
          revision FROM collections''',
        'collection_members': 'SELECT * FROM collection_members',
        'reading_state': 'SELECT * FROM reading_state',
      };
      final kept = {
        for (final MapEntry(key: table, value: sql) in keptRows.entries)
          table: await selectSql(old, sql, []),
      };
      final columns = await selectSql(
        old,
        'PRAGMA table_info(series_file_evidence)',
        [],
      );
      const evidenceKeys = '''SELECT edition_id, file_key, hash_key
        FROM series_file_evidence ORDER BY edition_id, file_key''';
      final evidence = await selectSql(old, evidenceKeys, []);
      expect(evidence, hasLength(2));
      final indexes = await selectSql(
        old,
        'PRAGMA index_list(series_file_evidence)',
        [],
      );
      await old.close();
      final upgraded = await Store.open(path);
      addTearDown(upgraded.close);
      expect(upgraded.schemaVersion, schemaMigrations.last.version);
      final afterShelf = LibraryEditions(upgraded);
      await afterShelf.page(sourceLocations: [], groupSeries: true);
      expect(
        (await afterShelf.collectionPage(
          id,
          sourceLocations: [],
        )).editions.map((e) => e.displayFile.title),
        ['Book 1', 'Book 2'],
      );
      expect(
        (await afterShelf.collection(id, sourceLocations: []))!.sort,
        CollectionSort.initial,
      );
      for (final MapEntry(key: table, value: sql) in keptRows.entries) {
        expect(await selectSql(upgraded, sql, []), kept[table]);
      }
      for (var i = 0; i < bookIds.length; i++) {
        expect(await ReadingState(upgraded).load(bookIds[i]), positions[i]);
      }
      expect(
        await selectSql(
          upgraded,
          'PRAGMA table_info(series_file_evidence)',
          [],
        ),
        columns,
      );
      expect(await selectSql(upgraded, evidenceKeys, []), evidence);
      expect(
        await selectSql(
          upgraded,
          'PRAGMA index_list(series_file_evidence)',
          [],
        ),
        indexes,
      );
      expect(await countRows(upgraded, 'series_file_evidence'), 2);
      expect((await afterShelf.seriesChoices()).map((c) => c.name).toSet(), {
        'One',
        'Two',
      });
      await afterShelf.page(sourceLocations: [], query: 'One');
      expect(
        (await afterShelf.collectionPage(
          id,
          sourceLocations: [],
        )).editions.map((e) => e.displayFile.title),
        ['Book 1', 'Book 2'],
      );
    },
  );
}

/// A connection nothing is read from.
final class _Unread implements LibraryLocation {
  const _Unread(this.id);

  @override
  final String id;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A connection holding one file's [bytes] at [revision], whatever its key.
final class _Revisioned implements LibraryLocation {
  _Revisioned(this.id, this.bytes, {required this.revision});

  @override
  final String id;
  final List<int> bytes;
  String revision;

  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) => Stream.value(bytes.sublist(start, end));

  @override
  Future<LocationEntry> stat(
    String key, {
    CancellationToken? cancellation,
  }) async => LocationEntry(
    key: key,
    name: key,
    isDirectory: false,
    size: bytes.length,
    revision: revision,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
