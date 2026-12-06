import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

void main() {
  late TempLibrary t;
  late LibraryEditions shelf;
  var sequence = 0;
  setUp(() async {
    t = await TempLibrary.create();
    shelf = LibraryEditions(t.store);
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
      expect(await shelf.collectionsOf(pair, sourceLocations: []), {id});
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
      expect(await shelf.collectionsOf(pdfCard, sourceLocations: []), isEmpty);
      // Adding the whole card adds every file it holds then.
      await shelf.group(pdfCard, epubCard, sources: []);
      await shelf.addToCollection(id, await filesOf([await card('Pair')]));
      expect(await cards(id), ['Pair:epub+pdf']);
    },
  );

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
    // Moving the card to the end moves both members, in their order.
    await shelf.moveInCollection(id, grouped, sourceLocations: []);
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
      await card('Pair'),
      before: await card('X'),
      sourceLocations: [],
    );
    expect(await cards(id), ['Pair:epub+pdf', 'X:epub', 'Y:epub']);
    await shelf.moveInCollection(
      id,
      await card('Y'),
      before: await card('X'),
      sourceLocations: [],
    );
    expect(await cards(id), ['Pair:epub+pdf', 'Y:epub', 'X:epub']);
    // Removing the card removes both memberships here, and none elsewhere.
    await shelf.removeFromCollection(id, [
      await card('Pair'),
    ], sourceLocations: []);
    expect(await cards(id), ['Y:epub', 'X:epub']);
    expect(await cards(other), ['Pair:pdf']);
    await expectLater(
      shelf.moveInCollection(id, await card('Pair'), sourceLocations: []),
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

  test('an unopened source joins by its revision and stays a member once '
      'its bytes are known', () async {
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
    final id = await shelf.createCollection('Mine', files: keys);
    Future<List<String>> titles() async => [
      for (final e in (await shelf.collectionPage(
        id,
        sourceLocations: ['dropbox'],
      )).editions)
        e.displayFile.title,
    ];
    expect(await titles(), ['Far away']);
    // Opening the file names it by content; the membership follows.
    final opened = await book('Far away');
    await locations.admit('dropbox', generation, entry, opened.contentHash);
    expect(await titles(), ['Far away']);
    expect(await t.select('SELECT file_key FROM collection_members'), [
      {'file_key': 'hash:${opened.contentHash}'},
    ]);
  });
}
