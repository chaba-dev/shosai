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
  }) async {
    hash ??= (++sequence).toRadixString(16).padLeft(64, '0');
    final path = '/books/$hash.$format';
    final id = await t.execute(
      '''INSERT INTO books(title, author, format, file_path, storage_kind,
      original_path, content_hash, file_size, publication_metadata)
      VALUES (?, 'Ada Lee', ?, ?, 'referenced', ?, ?, 20, ?)''',
      [
        title,
        format,
        path,
        path,
        hash,
        PublicationMetadata(
          title: title,
          contributors: const ['Ada Lee'],
          edition: '2',
          language: 'en',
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

  Future<EditionPage> shown(String collection, {LibrarySort? sort}) =>
      shelf.collectionPage(collection, sourceLocations: [], sort: sort);

  Future<String> snap(String collection) async =>
      (await shown(collection)).snapshot!;

  /// Each card of [collection] as its title and member formats.
  Future<List<String>> cards(String collection, {LibrarySort? sort}) async => [
    for (final e in (await shown(collection, sort: sort)).editions)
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

  test(
    'adding appends in the given order, and a member keeps its place',
    () async {
      for (final title in ['A', 'B', 'C', 'D']) {
        await book(title);
      }
      final id = await shelf.createCollection(
        'Mine',
        files: await filesOf([await card('B'), await card('A')]),
      );
      await shelf.addToCollection(
        id,
        await filesOf([await card('C'), await card('B'), await card('D')]),
      );
      expect(await cards(id), ['B:epub', 'A:epub', 'C:epub', 'D:epub']);
      // A sort is a view; the saved order stays.
      expect(await cards(id, sort: LibrarySort.title), [
        'A:epub',
        'B:epub',
        'C:epub',
        'D:epub',
      ]);
      expect(await cards(id), ['B:epub', 'A:epub', 'C:epub', 'D:epub']);
      final page = await shown(id);
      expect(page.bookCount, 4);
      final summary = (await shelf.collections(sourceLocations: [])).single;
      expect(summary.bookCount, 4);
      expect(
        [for (final e in summary.covers) e.displayFile.title],
        ['B', 'A', 'C'],
      );
    },
  );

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

  test('moving a card after a collapsed card puts it after all of that '
      'card\'s members, as separating shows', () async {
    final aEpub = await book('Aaa');
    final bEpub = await book('Bbb');
    final bPdf = await book('Bbb', format: 'pdf');
    final aPdf = await book('Aaa', format: 'pdf');
    final id = await shelf.createCollection(
      'Mine',
      files: [
        for (final b in [aEpub, bEpub, bPdf, aPdf]) await keyOf(b),
      ],
    );
    expect(await cards(id), ['Aaa:epub+pdf', 'Bbb:epub+pdf']);
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      await card('Aaa'),
      after: await card('Bbb'),
      sourceLocations: [],
    );
    expect(await cards(id), ['Bbb:epub+pdf', 'Aaa:epub+pdf']);
    // The saved order: Bbb's members, then Aaa's, each in their order.
    await shelf.separate(await card('Aaa'), await keyOf(aPdf));
    await shelf.separate(await card('Bbb'), await keyOf(bPdf));
    expect(await cards(id), ['Bbb:epub', 'Bbb:pdf', 'Aaa:epub', 'Aaa:pdf']);
  });

  test('a collapsed card takes its earliest place, moves as a block and '
      'removes all its members', () async {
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
    expect(await cards(id), ['X:epub', 'Pair:epub', 'Y:epub', 'Pair:pdf']);
    // Collapsing alone changes no order: the card stands at its earliest
    // member, and separating gives each file its own place back.
    final pdfCard = (await all())
        .singleWhere((e) => e.files.single.format == BookFormat.pdf)
        .id;
    await shelf.group(pdfCard, epubCard, sources: []);
    final grouped = await card('Pair');
    expect(await cards(id), ['X:epub', 'Pair:epub+pdf', 'Y:epub']);
    // After a collapsed card: just after its earliest member, so the moved
    // card does not also pass the card between its members.
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      await card('X'),
      after: grouped,
      sourceLocations: [],
    );
    expect(await cards(id), ['Pair:epub+pdf', 'X:epub', 'Y:epub']);
    // Moving the card to the end moves both members, in their order.
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      grouped,
      sourceLocations: [],
    );
    expect(await cards(id), ['X:epub', 'Y:epub', 'Pair:epub+pdf']);
    await shelf.separate(grouped, await keyOf(pdf));
    expect(await cards(id), ['X:epub', 'Y:epub', 'Pair:epub', 'Pair:pdf']);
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
    // Before another card: the block goes in before that card's first
    // member.
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      await card('Pair'),
      before: await card('X'),
      sourceLocations: [],
    );
    expect(await cards(id), ['Pair:epub+pdf', 'X:epub', 'Y:epub']);
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      await card('Y'),
      before: await card('X'),
      sourceLocations: [],
    );
    expect(await cards(id), ['Pair:epub+pdf', 'Y:epub', 'X:epub']);
    // After a card: the block goes in just after that card's member.
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      await card('Pair'),
      after: await card('Y'),
      sourceLocations: [],
    );
    expect(await cards(id), ['Y:epub', 'Pair:epub+pdf', 'X:epub']);
    await shelf.moveInCollection(
      id,
      snapshot: await snap(id),
      await card('Pair'),
      before: await card('Y'),
      sourceLocations: [],
    );
    // Removing the card removes both memberships here, and none elsewhere.
    await shelf.removeFromCollection(id, snapshot: await snap(id), [
      await card('Pair'),
    ], sourceLocations: []);
    expect(await cards(id), ['Y:epub', 'X:epub']);
    expect(await cards(other), ['Pair:pdf']);
    await expectLater(
      shelf.moveInCollection(
        id,
        snapshot: await snap(id),
        await card('Pair'),
        sourceLocations: [],
      ),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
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
    // The same bytes come back under another path: the place is kept.
    await book('Gone again', hash: gone.contentHash);
    expect(await cards(id), ['Gone again:epub', 'Kept:epub']);
    // Changed bytes with the same title are a new book.
    await book('Kept');
    expect(await shown(id).then((p) => p.bookCount), 2);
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

  test('a collection lists every card past one page, in the reader\'s '
      'order and with only its member files, as its filter shows it', () async {
    final pair = await book('Pair');
    await book('Pair', format: 'pdf');
    final many = [
      for (var i = 0; i < 55; i++)
        await book('Book ${i.toString().padLeft(2, '0')}'),
    ];
    final id = await shelf.createCollection(
      'Many',
      files: [for (final b in many.reversed) await keyOf(b), await keyOf(pair)],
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
        for (var i = 54; i >= 0; i--) 'Book ${i.toString().padLeft(2, '0')}',
        'Pair',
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
      'names each change to membership and order', () async {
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
      shelf.moveInCollection(
        id,
        await card('Other'),
        before: await card('Pair'),
        snapshot: added,
        sourceLocations: [],
      ),
      conflict,
    );
    expect(await cards(id), ['Pair:epub+pdf', 'Other:epub']);
    // A move and a removal each name a new state too.
    final current = await snap(id);
    await shelf.moveInCollection(
      id,
      await card('Pair'),
      snapshot: current,
      sourceLocations: [],
    );
    expect(await snap(id), isNot(current));
    expect(await cards(id), ['Other:epub', 'Pair:epub+pdf']);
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
    expect(await t.count('collection_file_keys'), 0);
    Future<List<String>> titles({
      BookFormat? format,
      String query = '',
      LibrarySort? sort,
    }) async => [
      for (final e in (await shelf.collectionPage(
        id,
        sourceLocations: [],
        format: format,
        query: query,
        sort: sort,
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
    expect(await titles(sort: LibrarySort.title), ['Middle', 'Zebra']);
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
    await oldLocations.scan('drive', generation, [entry]);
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
          sort: LibrarySort.title,
        )).editions)
          e.displayFile.title,
      ],
      ['Kept'],
    );
  });

  test(
    'schema 33 to 34 keeps collections, per-file evidence and manual zoom',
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
      final kept = {
        for (final table in [
          'books',
          'collections',
          'collection_members',
          'reading_state',
        ])
          table: await selectSql(old, 'SELECT * FROM $table', []),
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
      expect(upgraded.schemaVersion, 34);
      final afterShelf = LibraryEditions(upgraded);
      await afterShelf.page(sourceLocations: [], groupSeries: true);
      expect(
        (await afterShelf.collectionPage(
          id,
          sourceLocations: [],
        )).editions.map((e) => e.displayFile.title),
        ['Book 2', 'Book 1'],
      );
      for (final table in kept.keys) {
        expect(
          await selectSql(upgraded, 'SELECT * FROM $table', []),
          kept[table],
        );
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
        ['Book 2', 'Book 1'],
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
