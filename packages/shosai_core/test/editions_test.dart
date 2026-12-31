import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart' show EpubSeriesSource;
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

/// The files of [ids] as series decisions name them, all identified.
Future<List<String>> filesOf(
  LibraryEditions shelf,
  List<String> ids, {
  List<BookLocator> sources = const [],
}) async {
  final files = (await shelf.seriesFiles(ids, sources: sources)).values;
  expect(files.expand((f) => f.unread), isEmpty);
  return [for (final f in files) ...f.keys];
}

/// A card's position on its series page as these tests spell it: its one
/// value, or the list of values its files give where they differ.
Object? _position(List<String>? values) => switch (values) {
  [final value] => value,
  _ => values,
};

void main() {
  late TempLibrary t;
  late LibraryEditions shelf;
  var sequence = 0;
  setUp(() async {
    t = await TempLibrary.create();
    shelf = LibraryEditions(t.store);
  });

  Future<Book> book({
    String title = 'Agent workflows',
    String? author = 'Ada Lee',
    List<String>? creators,
    String format = 'epub',
    String? edition = '2',
    String? language = 'en',
    String? volume,
    String? comicSeries,
    String? comicNumber,
    bool? manga,
    List<EpubSeriesAssertion>? epubSeries,
    List<String> identifiers = const [],
    bool embedded = true,
    String? name,
    String? folder,
    List<String>? genres,
  }) async {
    final hash = (++sequence).toRadixString(16).padLeft(64, '0');
    final path = '/books/$hash.$format';
    final id = await t.execute(
      '''INSERT INTO books(title, author, format, file_path,
      storage_kind, original_path, content_hash, file_size, publication_metadata,
      display_name, source_folder)
      VALUES (?, ?, ?, ?, 'referenced', ?, ?, 20, ?, ?, ?)''',
      [
        title,
        author,
        format,
        path,
        path,
        hash,
        PublicationMetadata(
          title: embedded ? title : null,
          contributors:
              creators ?? (embedded && author != null ? [author] : []),
          identifiers: identifiers,
          edition: edition,
          language: language,
          volume: volume,
          comicSeries: comicSeries,
          comicNumber: comicNumber,
          comicManga: manga,
          epubSeries: epubSeries,
          genres: genres == null
              ? null
              : (taxonomyVersion: 1, aliases: 'h', ids: genres),
        ).encode(),
        name,
        folder,
      ],
    );
    return (await t.library.get(id))!;
  }

  test('hiding adult books drops a whole edition before paging', () async {
    // The adult PDF groups with an untagged EPUB; either file hides it.
    await book();
    final adultPdf = await book(format: 'pdf', genres: ['romance', 'adult']);
    final other = await book(title: 'Zoology', genres: ['romance']);
    final all = await shelf.page(sources: [], sort: LibrarySort.title);
    expect(all.bookCount, 2);
    final hidden = await shelf.page(
      sources: [],
      sort: LibrarySort.title,
      limit: 1,
      hideAdult: true,
    );
    expect(hidden.bookCount, 1);
    expect(hidden.hasMore, isFalse);
    expect(hidden.editions.single.files.single.book!.id, other.id);
    // The reader's audience correction stands over the file's tag, and a
    // correction can also make an untagged book adult (RFD 25).
    final corrected = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      genreAliases: GenreAliasTable.parse(
        File('../../assets/genres/aliases.json').readAsStringSync(),
        File('../../assets/genres/taxonomy.json').readAsStringSync(),
      ),
    );
    await corrected.setGenreCorrection(adultPdf.contentHash, 'audience', []);
    await corrected.setGenreCorrection(other.contentHash, 'audience', [
      'adult',
    ]);
    final swapped = await shelf.page(
      sources: [],
      sort: LibrarySort.title,
      hideAdult: true,
    );
    expect(swapped.bookCount, 1);
    expect(swapped.editions.single.files.map((f) => f.book!.format), {
      BookFormat.epub,
      BookFormat.pdf,
    });
    // Each connection remembers what Hide 18+ leaves out; a correction
    // written through another connection still reaches this shelf, as does
    // a book added through it.
    final second = await Store.open('${t.directory.path}/library.sqlite3');
    addTearDown(second.close);
    await Library(
      second,
      managedDirectory: t.managedDirectory,
      genreAliases: corrected.genreAliases,
    ).setGenreCorrection(other.contentHash, 'audience', null);
    expect((await shelf.page(sources: [], hideAdult: true)).bookCount, 2);
    await LibraryEditions(second).page(sources: [], hideAdult: true);
    await second.transaction(
      (db) => db.execute(
        '''UPDATE books SET publication_metadata = ? WHERE id = ?''',
        [
          PublicationMetadata(
            title: other.title,
            genres: (taxonomyVersion: 1, aliases: 'h', ids: ['adult']),
          ).encode(),
          other.id,
        ],
      ),
    );
    expect((await shelf.page(sources: [], hideAdult: true)).bookCount, 1);
    // Corrections written straight to the table, not through the Library,
    // reach the remembered set too.
    Future<void> correctDirectly(String sql) => second.transaction(
      (db) => db.execute(sql, ['hash:${adultPdf.contentHash}']),
    );
    await correctDirectly('''UPDATE genre_corrections SET ids = '["adult"]'
         WHERE kind = 'audience' AND file_key = ?''');
    expect((await shelf.page(sources: [], hideAdult: true)).bookCount, 0);
    await correctDirectly(
      '''DELETE FROM genre_corrections WHERE file_key = ?''',
    );
    await correctDirectly('''INSERT INTO genre_corrections (file_key, kind, ids)
         VALUES (?, 'audience', '[]')''');
    expect((await shelf.page(sources: [], hideAdult: true)).bookCount, 1);
  });

  test('a page counts the New books each card shows (RFD 29)', () async {
    Future<Book> issue(String run, String n, {List<String>? genres}) => book(
      title: '$run $n',
      format: 'cbz',
      comicSeries: run,
      comicNumber: n,
      genres: genres,
    );
    Future<void> markNew(Book b) => t.execute(
      "INSERT INTO library_new_digests (kind, digest) VALUES ('sha256', ?)",
      [b.contentHash],
    );
    await issue('Run', '1');
    final two = await issue('Run', '2');
    final three = await issue('Run', '3');
    final adult = await issue('Run', '4', genres: ['adult']);
    final lone = await book(title: 'Lone');
    await book(title: 'Seen');
    for (final b in [two, three, adult, lone]) {
      await markNew(b);
    }
    // A listed file that arrived after the location's first scan is New.
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('cloud', 'Cloud');
    await locations.scan('cloud', generation, []);
    await locations.scan('cloud', generation, [
      const LocationEntry(
        key: 'id:arrived',
        name: 'Arrived.epub',
        isDirectory: false,
        size: 10,
        revision: '1',
      ),
    ]);
    Future<Map<String, int>> counts({
      bool hideAdult = false,
      LibraryEditions? on,
    }) async {
      final page = await (on ?? shelf).page(
        sourceLocations: ['cloud'],
        groupSeries: true,
        hideAdult: hideAdult,
      );
      String name(String id) =>
          page.series[id]?.name ??
          page.editions.firstWhere((e) => e.id == id).displayFile.title;
      return {
        for (final MapEntry(:key, :value) in page.newCards.entries)
          name(key): value,
      };
    }

    expect(await counts(), {'Run': 3, 'Lone': 1, 'Arrived': 1});
    // Another connection reads the shelf this one folded.
    final other = await Store.open('${t.directory.path}/library.sqlite3');
    addTearDown(other.close);
    expect(await counts(on: LibraryEditions(other)), {
      'Run': 3,
      'Lone': 1,
      'Arrived': 1,
    });
    // Hiding adult books hides the series with its adult chapter.
    expect(await counts(hideAdult: true), {'Lone': 1, 'Arrived': 1});
    await locations.markOpened(three.contentHash);
    expect((await counts())['Run'], 2);
    await locations.markAllSeen();
    expect(await counts(), isEmpty);
  });

  test('the New filter keeps New books and the series that fold them, and '
      'the first page counts the library\'s New cards before any filter '
      '(RFD 29)', () async {
    Future<Book> issue(String n) => book(
      title: 'Run $n',
      format: 'cbz',
      comicSeries: 'Run',
      comicNumber: n,
    );
    Future<void> markNew(Book b) => t.execute(
      "INSERT INTO library_new_digests (kind, digest) VALUES ('sha256', ?)",
      [b.contentHash],
    );
    await issue('1');
    final two = await issue('2');
    final three = await issue('3');
    // Named otherwise, but in the series: a search for it finds it by name.
    final star = await book(
      title: 'Star',
      format: 'cbz',
      comicSeries: 'Run',
      comicNumber: '4',
    );
    // A series with nothing New.
    await book(
      title: 'Old 1',
      format: 'cbz',
      comicSeries: 'Old',
      comicNumber: '1',
    );
    await book(
      title: 'Old 2',
      format: 'cbz',
      comicSeries: 'Old',
      comicNumber: '2',
    );
    final lone = await book(title: 'Lone');
    final adult = await book(title: 'Hidden', genres: ['adult']);
    await book(title: 'Seen');
    for (final b in [two, three, star, lone, adult]) {
      await markNew(b);
    }
    List<String> titles(EditionPage page) =>
        [for (final e in page.editions) e.displayFile.title]..sort();

    final all = await shelf.page(sources: [], groupSeries: true);
    // Two New issues fold into one card, but the count is of New cards
    // before folding.
    expect(all.newCount, 5);
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
        hideAdult: true,
      )).newCount,
      4,
    );
    // A format or text filter does not narrow the count.
    expect(
      (await shelf.page(
        sources: [],
        format: BookFormat.epub,
        query: 'Lone',
      )).newCount,
      5,
    );
    expect(
      (await shelf.page(sources: [], groupSeries: true, offset: 1)).newCount,
      isNull,
    );
    final fresh = await shelf.page(
      sources: [],
      groupSeries: true,
      newOnly: true,
    );
    // Under Group series a series keeps its one card, with its New count;
    // one with nothing New is not listed.
    expect(fresh.series.values.map((s) => s.name), ['Run']);
    expect(fresh.editions, hasLength(3));
    expect(fresh.newCards[fresh.series.keys.single], 3);
    // Without it, every New book has its own card.
    expect(titles(await shelf.page(sources: [], newOnly: true)), [
      'Hidden',
      'Lone',
      'Run 2',
      'Run 3',
      'Star',
    ]);
    // With text too: New books the text finds, by title or series name.
    expect(titles(await shelf.page(sources: [], query: 'Run', newOnly: true)), [
      'Run 2',
      'Run 3',
      'Star',
    ]);
    expect(
      (await shelf.shelfBooks(
        sourceLocations: [],
        query: 'Run',
        newOnly: true,
      )).length,
      3,
    );
    final comics = await shelf.page(
      sources: [],
      format: BookFormat.cbz,
      newOnly: true,
      hideAdult: true,
      limit: 2,
    );
    expect(comics.editions, hasLength(2));
    // The line above names every matching card, not the page's, and the
    // library's count.
    expect(comics.newMatching, 3);
    expect(comics.newCount, 4);
    expect(
      (await shelf.page(sources: [], query: 'Lone', newOnly: true)).newMatching,
      1,
    );
    // Nothing narrows the New shelf, or New is off: no matching count.
    expect(fresh.newMatching, isNull);
    expect(
      (await shelf.page(sources: [], format: BookFormat.cbz)).newMatching,
      isNull,
    );
    // Select all under the filter chooses the same books.
    expect(
      (await shelf.shelfBooks(
        sourceLocations: [],
        newOnly: true,
        groupSeries: false,
      )).length,
      5,
    );
    // Opening a New book changes the New shelf's snapshot, so paging that
    // read its first page restarts rather than skipping one.
    final first = await shelf.page(sources: [], newOnly: true, limit: 1);
    await LibraryLocations(
      t.store,
    ).markOpened(first.editions.single.displayFile.book!.contentHash);
    expect(
      (await shelf.page(
        sources: [],
        newOnly: true,
        limit: 1,
        offset: 1,
      )).snapshot,
      isNot(first.snapshot),
    );
    await LibraryLocations(t.store).markAllSeen();
    final seen = await shelf.page(sources: [], newOnly: true);
    expect(seen.editions, isEmpty);
    expect(seen.newCount, 0);
  });

  test('the New shelf\'s first page says when each connection\'s New files '
      'arrived, latest connection first (RFD 29)', () async {
    final locations = LibraryLocations(t.store);
    LocationEntry file(String key, DateTime added) => LocationEntry(
      key: 'id:$key',
      name: '$key.epub',
      isDirectory: false,
      size: 10 + key.length,
      revision: '1',
      addedAt: added,
    );
    // Files from before the first complete scan are not New.
    final cloud = await locations.connect('cloud', 'Cloud');
    await locations.scan('cloud', cloud, [
      file('before', DateTime.utc(2026, 12, 1)),
    ]);
    final drive = await locations.connect('drive', 'Drive');
    await locations.scan('drive', drive, []);
    // Two Cloud files in one minute are one time; nine minutes in all is
    // more than the page lists.
    await locations.scan('cloud', cloud, [
      file('before', DateTime.utc(2026, 12, 1)),
      file('a', DateTime.utc(2026, 12, 20, 14, 10, 5)),
      file('b', DateTime.utc(2026, 12, 20, 14, 10, 55)),
      for (var m = 0; m < 8; m++)
        file('c$m', DateTime.utc(2026, 12, 19, 9, m, 30)),
    ]);
    await locations.scan('drive', drive, [
      file('d', DateTime.utc(2026, 12, 21, 8)),
      file('e', DateTime.utc(2026, 12, 21, 7, 59)),
    ]);
    Future<EditionPage> page({bool newOnly = true, int offset = 0}) =>
        shelf.page(
          sourceLocations: ['cloud', 'drive'],
          newOnly: newOnly,
          offset: offset,
          limit: 2,
        );
    final arrivals = (await page()).newArrivals;
    expect([for (final a in arrivals) a.location], ['drive', 'cloud']);
    expect(arrivals.first.times, [
      DateTime.utc(2026, 12, 21, 8),
      DateTime.utc(2026, 12, 21, 7, 59),
    ]);
    expect(arrivals.first.first, DateTime.utc(2026, 12, 21, 7, 59));
    expect(arrivals.first.complete, isTrue);
    expect(arrivals.last.times, hasLength(newArrivalTimes));
    expect(arrivals.last.times.first, DateTime.utc(2026, 12, 20, 14, 10));
    expect(arrivals.last.first, DateTime.utc(2026, 12, 19, 9));
    expect(arrivals.last.complete, isFalse);
    // Only the New shelf's first page carries them.
    expect((await page(newOnly: false)).newArrivals, isEmpty);
    expect((await page(offset: 2)).newArrivals, isEmpty);

    // A file added to the library before it is opened keeps its connection
    // and time while its book is New.
    final sample = await t.importBook(t.copyFixture('sample.epub', 'd.epub'));
    await locations.admit(
      'drive',
      drive,
      file('d', DateTime.utc(2026, 12, 21, 8)),
      sample.contentHash,
    );
    expect((await page()).newArrivals.first.times, [
      DateTime.utc(2026, 12, 21, 8),
      DateTime.utc(2026, 12, 21, 7, 59),
    ]);
    // A source that gives no added time still names its connection, last.
    final plain = await locations.connect('plain', 'Plain');
    await locations.scan('plain', plain, []);
    await locations.scan('plain', plain, [
      const LocationEntry(
        key: 'id:undated',
        name: 'Undated.epub',
        isDirectory: false,
        size: 99,
        revision: '1',
      ),
    ]);
    final undated = (await shelf.page(
      sourceLocations: ['cloud', 'drive', 'plain'],
      newOnly: true,
    )).newArrivals;
    expect([for (final a in undated) a.location], ['drive', 'cloud', 'plain']);
    expect(undated.last.times, isEmpty);
    expect(undated.last.first, isNull);
    await locations.markAllSeen();
    expect((await page()).newArrivals, isEmpty);
  });

  test('hiding adult books hides a series with an adult chapter', () async {
    for (final (run, issue, genres) in [
      ('Clear', '1', null),
      ('Clear', '2', null),
      ('Mixed', '1', null),
      ('Mixed', '2', ['adult']),
    ]) {
      await book(
        title: '$run $issue',
        format: 'cbz',
        comicSeries: run,
        comicNumber: issue,
        genres: genres,
      );
    }
    final all = await shelf.page(sources: [], groupSeries: true);
    expect(all.series.values.map((s) => s.name).toSet(), {'Clear', 'Mixed'});
    final hidden = await shelf.page(
      sources: [],
      groupSeries: true,
      hideAdult: true,
    );
    expect(hidden.series.values.single.name, 'Clear');
    expect(hidden.editions, hasLength(1));
    expect(hidden.bookCount, 3);
    final mixed = all.series.values.firstWhere((s) => s.name == 'Mixed').id;
    final chapters = await shelf.page(
      sources: [],
      seriesId: mixed,
      hideAdult: true,
    );
    expect(chapters.chapterPositions.values.map(_position), ['1']);
    expect(chapters.bookCount, 1);
    // The open series' summary is hidden with it.
    expect(chapters.activeSeries, isNull);
    expect(
      (await shelf.page(sources: [], seriesId: mixed)).activeSeries?.name,
      'Mixed',
    );
    // A creator-less candidate with an adult chapter is not offered either.
    late Book adultChapter;
    for (final (issue, genres) in [
      ('1', null),
      ('2', ['adult']),
    ]) {
      adultChapter = await book(
        title: 'Untitled $issue',
        author: 'Display only',
        embedded: false,
        format: 'cbz',
        comicSeries: 'Unsigned',
        comicNumber: issue,
        genres: genres,
      );
    }
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.map((c) => c.name),
      ['Unsigned'],
    );
    expect(
      (await shelf.page(
        sources: [],
        groupSeries: true,
        hideAdult: true,
      )).seriesCandidates,
      isEmpty,
    );
    // Once the reader says that chapter has no audience, the cached offer
    // is read again and the candidate is offered with both chapters.
    await Library(
      t.store,
      managedDirectory: t.managedDirectory,
    ).setGenreCorrection(adultChapter.contentHash, 'audience', []);
    expect(
      [
        for (final c in (await shelf.page(
          sources: [],
          groupSeries: true,
          hideAdult: true,
        )).seriesCandidates)
          (c.name, c.bookCount),
      ],
      [('Unsigned', 2)],
    );
  });

  test('a format filter lists a series\' books on their own cards', () async {
    for (final n in ['1', '2', '3']) {
      await book(
        title: 'Moon $n',
        format: 'cbz',
        comicSeries: 'Moon',
        comicNumber: n,
      );
    }
    await book(title: 'Lone', format: 'cbz');
    await book(title: 'Paper', format: 'pdf');
    Future<void> expectShelf(
      BookFormat? format,
      Set<String> cards,
      Set<String> series,
    ) async {
      final page = await shelf.page(
        sources: [],
        groupSeries: true,
        format: format,
      );
      expect({
        for (final e in page.editions)
          page.series[e.id]?.name ?? e.displayFile.title,
      }, cards);
      expect({for (final s in page.series.values) s.name}, series);
    }

    // Unfiltered, Moon folds into one card.
    await expectShelf(null, {'Moon', 'Lone', 'Paper'}, {'Moon'});
    // Filtered to CBZ, every matching book has its own card, Moon's too.
    await expectShelf(BookFormat.cbz, {
      'Moon 1',
      'Moon 2',
      'Moon 3',
      'Lone',
    }, {});
    // A filter its books do not match leaves no trace of the series.
    await expectShelf(BookFormat.pdf, {'Paper'}, {});
    // Clearing the filter folds it again.
    await expectShelf(null, {'Moon', 'Lone', 'Paper'}, {'Moon'});
  });

  test(
    'a series card sorts where its own rule puts it in each order',
    () async {
      EpubSeriesAssertion moon(String position) => (
        source: EpubSeriesSource.epub3,
        name: 'Moon',
        position: position,
        identifier: null,
      );
      // The card's books disagree with its name in every order: Zeta comes
      // first in the series but last by title and is read least recently;
      // Alpha comes second, by an author who sorts first, and is read last.
      final zeta = await book(
        title: 'Zeta',
        author: 'Yoko',
        creators: ['Kim'],
        epubSeries: [moon('1')],
      );
      final alpha = await book(
        title: 'Alpha',
        author: 'Ada',
        creators: ['Kim'],
        epubSeries: [moon('2')],
      );
      final middle = await book(title: 'Middle', author: 'Mia');
      final nadir = await book(title: 'Nadir', author: 'Bo');
      await t.execute("UPDATE books SET date_added = '2025-01-01T00:00:00Z'");
      for (final (b, day) in [(zeta, 1), (nadir, 3), (middle, 4), (alpha, 5)]) {
        await t.execute('UPDATE books SET last_read = ? WHERE id = ?', [
          '2026-01-0${day}T00:00:00Z',
          b.id,
        ]);
      }
      Future<List<String>> order(LibrarySort sort) async {
        final page = await shelf.page(
          sources: [],
          groupSeries: true,
          sort: sort,
        );
        return [
          for (final e in page.editions)
            page.series[e.id]?.name ?? e.displayFile.title,
        ];
      }

      // Recent: where its most recently read book, Alpha, would be.
      expect(await order(LibrarySort.recent), ['Moon', 'Middle', 'Nadir']);
      // Title: by the series' name, between Middle and Nadir.
      expect(await order(LibrarySort.title), ['Middle', 'Moon', 'Nadir']);
      // Author: by its first book's author, Yoko, after Bo and Mia.
      expect(await order(LibrarySort.author), ['Nadir', 'Middle', 'Moon']);

      // Dawn opens Moon and is read last, by an author who sorts first, but
      // it is also in Big, the series with more books, and folds there. Moon's
      // card sorts by its assigned books alone: Pivot stands between Dawn's
      // place and Moon's own in Recent order, and Middle and Pivot between
      // them in Author order.
      EpubSeriesAssertion big(String position) => (
        source: EpubSeriesSource.epub3,
        name: 'Big',
        position: position,
        identifier: null,
      );
      final dawn = await book(
        title: 'Dawn',
        author: 'Abe',
        creators: ['Kim'],
        epubSeries: [moon('0'), big('1')],
      );
      for (final (title, position) in [('Echo', '2'), ('Fable', '3')]) {
        await book(
          title: title,
          author: 'Zed',
          creators: ['Kim'],
          epubSeries: [big(position)],
        );
      }
      await book(
        title: 'Gale',
        author: 'Zed',
        creators: ['Kim'],
        epubSeries: [big('4')],
      );
      final pivot = await book(title: 'Pivot', author: 'Pia');
      await t.execute("UPDATE books SET date_added = '2025-01-01T00:00:00Z'");
      for (final (b, day) in [(pivot, 6), (dawn, 7)]) {
        await t.execute('UPDATE books SET last_read = ? WHERE id = ?', [
          '2026-01-0${day}T00:00:00Z',
          b.id,
        ]);
      }
      expect(await order(LibrarySort.recent), [
        'Big',
        'Pivot',
        'Moon',
        'Middle',
        'Nadir',
      ]);
      expect(await order(LibrarySort.author), [
        'Big',
        'Nadir',
        'Middle',
        'Pivot',
        'Moon',
      ]);
      expect(await order(LibrarySort.title), [
        'Big',
        'Middle',
        'Moon',
        'Nadir',
        'Pivot',
      ]);
    },
  );

  test(
    'groups all files before pagination, search, filters and counts',
    () async {
      final epub = await book();
      final pdf = await book(format: 'pdf');
      final other = await book(title: 'Zoology');
      final first = await shelf.page(
        sources: [],
        sort: LibrarySort.title,
        limit: 1,
      );
      expect(first.bookCount, 2);
      expect(first.hasMore, isTrue);
      expect(first.editions.single.files.map((f) => f.book!.id), [
        epub.id,
        pdf.id,
      ]);
      final second = await shelf.page(
        sources: [],
        sort: LibrarySort.title,
        limit: 1,
        offset: 1,
      );
      expect(second.editions.single.files.single.book!.id, other.id);
      expect(second.hasMore, isFalse);
      final filtered = await shelf.page(
        sources: [],
        format: BookFormat.pdf,
        query: 'Ada',
      );
      expect(filtered.editions.single.files.length, 2);
      await shelf.prefer(
        first.editions.single.id,
        contentEditionKey(pdf.contentHash),
      );
      expect(
        (await shelf.page(
          sources: [],
          query: 'Agent',
        )).editions.single.preferred!.book!.id,
        pdf.id,
      );
      await t.library.updateProgress(epub.id, .23);
      await t.library.updateProgress(pdf.id, .71);
      expect((await t.library.get(epub.id))!.progress, .23);
      expect((await t.library.get(pdf.id))!.progress, .71);
    },
  );

  test('an unopened file takes catalog genres from its preview, and a '
      'correction by its digest decides Hide 18+ (RFD 25)', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    // The digest the opened copy will have.
    final digest = (sequence + 1).toRadixString(16).padLeft(64, '0');
    final listed = LocationEntry(
      key: 'a',
      name: 'Tagged.epub',
      isDirectory: false,
      size: 42,
      revision: '1',
      sha256: digest,
    );
    await locations.scan('drive', generation, [listed]);
    await t.execute(
      '''INSERT INTO library_source_previews
        (location_id, locator_key, size, revision, title, publication_metadata)
        VALUES ('drive', 'a', 42, '1', 'Tagged', ?)''',
      [
        const PublicationMetadata(
          title: 'Tagged',
          identifiers: ['http://www.gutenberg.org/1'],
        ).encode(),
      ],
    );
    Future<int> shown() async => (await shelf.page(
      sourceLocations: ['drive'],
      hideAdult: true,
    )).bookCount;
    final file = (await shelf.page(
      sourceLocations: ['drive'],
    )).editions.single.files.single;
    expect([file.book, file.contentHash], [null, digest]);
    expect(await shown(), 1);
    // The catalog work its package names is for adults: no download needed.
    final asked = <CatalogIdentity>[];
    expect(
      await t.library.refreshCatalogWorks((books) async {
        asked.addAll(books);
        return [
          for (final book in books)
            book.identifiers.isEmpty
                ? null
                : (
                    genres: (
                      bookId: 'gutenberg:1',
                      ids: ['adult'],
                      kinds: ['audience'],
                      primary: null,
                    ),
                    series: (
                      bookId: 'gutenberg:1',
                      series: [(name: 'Barset', position: 2)],
                    ),
                  ),
        ];
      }),
      isTrue,
    );
    expect(asked.single.identifiers, ['http://www.gutenberg.org/1']);
    expect((await t.library.bookGenres(digest)).catalog?.ids, ['adult']);
    expect(await shown(), 0);
    // The work's series (RFD 24) are copied with them.
    Future<List<CatalogSeriesEntry>?> catalogSeries(String table) async =>
        PublicationMetadata.decode(
          (await t.select(
                'SELECT publication_metadata FROM $table',
              )).single['publication_metadata']
              as String?,
        ).catalogSeries?.series;
    const barset = [(name: 'Barset', position: 2)];
    expect(await catalogSeries('library_source_previews'), barset);
    // Reading the same revision again keeps the assertion about its bytes.
    await locations.savePreview(
      'drive',
      generation,
      listed,
      const BookMetadata(
        title: 'Tagged',
        publication: PublicationMetadata(
          title: 'Tagged',
          identifiers: ['http://www.gutenberg.org/1'],
        ),
      ),
    );
    expect(await shown(), 0);
    // Also when the file's facts as read are too large and are fitted for
    // storage: the assertion joins the fitted facts.
    await locations.savePreview(
      'drive',
      generation,
      listed,
      BookMetadata(
        title: 'Tagged',
        publication: PublicationMetadata(
          title: 'Tagged',
          contributors: ['Contributor ' * 300],
          identifiers: const ['http://www.gutenberg.org/1'],
          genreStrings: [
            for (var i = 0; i < 32; i++)
              (field: GenreField.subject, value: 'Subject $i ' * 40),
          ],
        ),
      ),
    );
    expect((await t.library.bookGenres(digest)).catalog?.ids, ['adult']);
    expect(await shown(), 0);
    expect(await catalogSeries('library_source_previews'), barset);
    // The reader says it has no audience; the file is known by its digest.
    await t.library.setGenreCorrection(digest, 'audience', []);
    expect(await shown(), 1);
    // Opened, the book keeps the assertion its preview of the same revision
    // matched until a catalog pass matches the book itself.
    await t.library.setGenreCorrection(digest, 'audience', null);
    final opened = await book(title: 'Tagged', embedded: false);
    expect(opened.contentHash, digest);
    await locations.admit(
      'drive',
      generation,
      listed,
      digest,
      inheritPreview: false,
    );
    expect((await t.library.bookGenres(digest)).catalog?.ids, ['adult']);
    expect(await shown(), 0);
    expect(await catalogSeries('books'), barset);
  });

  test('stored previews are remapped whole, or left pending', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    await locations.scan('drive', generation, [
      for (final key in ['small', 'full'])
        LocationEntry(
          key: key,
          name: '$key.epub',
          isDirectory: false,
          size: 42,
          revision: '1',
        ),
    ]);
    PublicationMetadata stored(String title) => PublicationMetadata(
      title: title,
      epubSeries: const [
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
      ],
      epubSeriesComplete: true,
      genreStrings: const [(field: GenreField.subject, value: 'Mystery')],
      genres: (taxonomyVersion: 1, aliases: 'older table', ids: const []),
    );
    var title = '';
    // A preview one byte under the limit, which a remap must not trim.
    title = 'x' * (16383 - utf8.encode(stored('').encode()).length);
    final full = stored(title).encode();
    expect(utf8.encode(full).length, 16383);
    final small = stored('Small').encode();
    await t.executeMany(
      '''INSERT INTO library_source_previews
        (location_id, locator_key, size, revision, title, publication_metadata)
        VALUES ('drive', ?, 42, '1', ?, ?)''',
      [
        ['small', 'Small', small],
        ['full', 'Full', full],
      ],
    );
    final library = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      genreAliases: GenreAliasTable.parse(
        File('../../assets/genres/aliases.json').readAsStringSync(),
        File('../../assets/genres/taxonomy.json').readAsStringSync(),
      ),
    );
    expect(await library.refreshPreviewGenres(), isTrue);
    Future<String> row(String key) async =>
        (await t.store.read(
              (db) => db.select(
                'SELECT publication_metadata FROM library_source_previews '
                'WHERE locator_key = ?',
                [key],
              ),
            )).single.columnAt(0)
            as String;
    final remapped = PublicationMetadata.decode(await row('small'));
    expect(remapped.genres?.aliases, library.genreAliases!.hash);
    expect(remapped.genres?.ids, ['mystery']);
    expect(remapped.epubSeries, hasLength(2));
    expect(await row('full'), full);
  });

  test('four large comic series transfer only the requested shelf members', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('series', 'Series');
    final sizes = [800, 800, 800, 4800];
    final entries = [
      for (var run = 0; run < sizes.length; run++)
        for (var chapter = 0; chapter < sizes[run]; chapter++)
          LocationEntry(
            key: '$run/$chapter',
            name: 'Work $run chapter $chapter.cbz',
            isDirectory: false,
            size: 42,
            revision: '1',
          ),
    ];
    await locations.scan('series', generation, entries);
    await t.executeMany(
      '''INSERT INTO library_source_previews
        (location_id, locator_key, size, revision, title, author, publication_metadata, comic_preview)
        VALUES ('series', ?, 42, '1', ?, 'Creator', ?, 1)''',
      [
        for (final entry in entries)
          [
            entry.key,
            entry.name,
            PublicationMetadata(
              title: entry.name,
              contributors: ['Creator'],
              comicSeries: 'Synthetic ${entry.key.split('/')[0]}',
              comicNumber: switch (entry.key.split('/')[1]) {
                '0' => '1.10',
                '1' => '1.02',
                '2' => 'Annual',
                final n => n,
              },
            ).encode(),
          ],
      ],
    );
    final watch = Stopwatch()..start();
    final first = await shelf.page(
      sourceLocations: ['series'],
      groupSeries: true,
      sort: LibrarySort.title,
    );
    final build = watch.elapsedMilliseconds;
    expect(first.series.values.map((s) => s.memberCount), sizes);
    expect(first.editions.expand((e) => e.files), hasLength(4));
    expect(first.bookCount, 7200);
    expect(first.hasMore, isFalse);
    final biggest = first.series.values.last.id;
    watch.reset();
    final chapterPage = await shelf.page(
      sourceLocations: ['series'],
      seriesId: biggest,
    );
    final chapterMs = watch.elapsedMilliseconds;
    expect(chapterPage.editions.expand((e) => e.files), hasLength(50));
    expect(chapterPage.bookCount, 4800);
    expect(chapterPage.chapterPositions.values.map(_position).take(3), [
      '1.02',
      '1.10',
      '3',
    ]);
    final visible = chapterPage.editions.first.displayFile.locator!;
    expect(await locations.previewCover(visible), isNull);
    // Persisting a demanded thumbnail must not make the next page reload
    // the prefix it already has.
    await t.execute(
      "UPDATE library_source_previews SET cover = x'01', comic_preview = 2 WHERE location_id = ? AND locator_key = ?",
      [visible.locationId, visible.key],
    );
    final next = await shelf.page(
      sourceLocations: ['series'],
      seriesId: biggest,
      offset: 50,
    );
    expect(next.snapshot, chapterPage.snapshot);
    expect(
      chapterPage.chapterPositions.keys.toSet().intersection(
        next.chapterPositions.keys.toSet(),
      ),
      isEmpty,
    );
    final tail = await shelf.page(
      sourceLocations: ['series'],
      seriesId: biggest,
      offset: 4750,
    );
    expect(tail.editions.expand((e) => e.files), hasLength(50));
    expect(tail.chapterPositions.values.map(_position).last, 'Annual');
    expect(tail.hasMore, isFalse);
    final filtered = await shelf.page(
      sourceLocations: ['series'],
      groupSeries: true,
      query: 'synthetic 1',
    );
    expect(filtered.series, isEmpty);
    expect(filtered.editions, hasLength(50));
    expect(
      (await t.select(
        'SELECT count(*) AS covers FROM library_source_previews WHERE cover IS NOT NULL',
      )).single['covers'],
      1,
    );
    print(
      '7,200 indexed chapters: cold shelf ${build}ms (4 files); warm chapters ${chapterMs}ms (50 files)',
    );
  });

  test(
    'comic runs and creators require evidence; explicit aliases survive restart',
    () async {
      for (final (writer, run) in [('Ada', '1'), ('Ada', '2'), ('', '1')]) {
        for (final issue in ['2.10', '2.02']) {
          await book(
            title: 'The same chapter title',
            author: writer.isEmpty ? 'Display only' : writer,
            embedded: writer.isNotEmpty,
            format: 'cbz',
            volume: run,
            comicSeries: run == '2' ? 'Voyage' : 'Field Notes',
            comicNumber: issue,
          );
        }
      }
      final initial = await shelf.page(sources: [], groupSeries: true);
      expect(initial.series.values.map((s) => s.memberCount), [2, 2]);
      expect(initial.editions.length, 4);
      final ids = initial.series.values.map((s) => s.id).toList();
      await shelf.aliasSeries(ids.last, ids.first);
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final other = LibraryEditions(reopened);
      final merged = await other.page(sources: [], groupSeries: true);
      expect(merged.series.values.single.id, ids.first);
      expect(merged.series.values.single.memberCount, 4);
      // Field Notes also finds the two chapters asserting it without a writer,
      // which stay outside the series.
      for (final (name, found) in [('Voyage', 4), ('Field Notes', 6)]) {
        expect(
          (await other.page(sources: [], query: name)).editions,
          hasLength(found),
        );
      }
      final chapters = await other.page(sources: [], seriesId: ids.first);
      expect(chapters.chapterPositions.values.map(_position), [
        '2.02',
        '2.02',
        '2.10',
        '2.10',
      ]);
      expect(
        chapters.editions.map((e) => e.files.single.book!.id).toSet(),
        hasLength(4),
      );
    },
  );

  test(
    'a creator-less series groups only after the reader accepts it',
    () async {
      Future<Book> chapter(String number, {String? writer, String run = ''}) =>
          book(
            title: 'Chapter $number',
            author: writer ?? 'Display only',
            embedded: writer != null,
            format: 'cbz',
            volume: run.isEmpty ? null : run,
            comicSeries: 'ナルト NARUTO',
            comicNumber: number,
          );
      for (final number in ['466.0', '2', '10']) {
        await chapter(number);
      }
      // Same name with a writer, or another run, is different evidence.
      await chapter('1', writer: 'Kishimoto');
      await chapter('2', writer: 'Kishimoto');
      await chapter('1', run: '2');
      await chapter('2', run: '2');
      final before = await shelf.page(sources: [], groupSeries: true);
      expect(before.series.values.map((s) => s.memberCount), [2]);
      expect(before.editions, hasLength(6));
      // Runs of one name are told apart before the durable choice.
      // Treat as one series is offered for these runs too; this test is about
      // grouping.
      expect(
        before.seriesCandidates
            .where((c) => !c.mergesRuns)
            .map((c) => (c.name, c.run, c.bookCount)),
        [('ナルト NARUTO', null, 3), ('ナルト NARUTO', '2', 2)],
      );
      final candidate = before.seriesCandidates
          .where((c) => !c.mergesRuns)
          .first;
      expect(
        (await shelf.page(
          sources: [],
          groupSeries: true,
          offset: 1,
        )).seriesCandidates.where((c) => !c.mergesRuns),
        isEmpty,
      );

      await shelf.acceptSeries(candidate.id);
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final other = LibraryEditions(reopened);
      // A rebuild of the derived tables keeps the decision.
      await t.execute('UPDATE edition_page_state SET dirty = 1');
      final after = await other.page(sources: [], groupSeries: true);
      expect(
        after.seriesCandidates.where((c) => !c.mergesRuns).map((c) => c.run),
        ['2'],
      );
      expect(
        {
          for (final s in after.series.values)
            s.id: (s.memberCount, s.accepted),
        },
        {candidate.id: (3, true), before.series.values.single.id: (2, false)},
      );
      expect(after.editions, hasLength(4));
      // An opened series lists its chapters, not the shelf's candidates.
      final chapters = await other.page(
        sources: [],
        groupSeries: true,
        seriesId: candidate.id,
      );
      expect(chapters.chapterPositions.values.map(_position), [
        '2',
        '10',
        '466.0',
      ]);
      expect(chapters.seriesCandidates.where((c) => !c.mergesRuns), isEmpty);
      // Accepting again, or accepting a creatored series, changes nothing.
      await other.acceptSeries(candidate.id);
      await other.acceptSeries(before.series.values.single.id);
      expect(
        (await other.page(sources: [], groupSeries: true)).snapshot,
        after.snapshot,
      );

      // A later creator-less chapter joins without another decision.
      await chapter('11');
      expect(
        (await other.page(
          sources: [],
          groupSeries: true,
        )).series.values.map((s) => s.memberCount).toSet(),
        {4, 2},
      );
      await expectLater(
        other.acceptSeries('["comicinfo","missing",[],""]'),
        throwsA(isA<CoreException>()),
      );

      // Ungrouping undoes only the reader's decision: the chapters, the late
      // one included, return as books and the series is offered again. A
      // series its creators form cannot be ungrouped.
      await other.ungroupSeries(candidate.id);
      final ungrouped = await other.page(sources: [], groupSeries: true);
      expect(ungrouped.series.values.map((s) => s.memberCount), [2]);
      expect(ungrouped.editions, hasLength(7));
      expect(
        ungrouped.seriesCandidates
            .where((c) => !c.mergesRuns)
            .map((c) => (c.id, c.bookCount)),
        [
          (candidate.id, 4),
          (before.seriesCandidates.where((c) => !c.mergesRuns).last.id, 2),
        ],
      );
      await expectLater(
        other.ungroupSeries(before.series.values.single.id),
        throwsA(isA<CoreException>()),
      );
      await other.acceptSeries(candidate.id);

      // Aliasing one unaccepted run into another groups both runs' books
      // under the target, which is then no longer offered.
      await chapter('1', run: '3');
      await chapter('2', run: '3');
      final runs = (await other.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.where((c) => !c.mergesRuns);
      expect(runs.map((c) => c.run), ['2', '3']);
      await other.aliasSeries(runs.last.id, runs.first.id);
      final aliased = await other.page(sources: [], groupSeries: true);
      expect(aliased.seriesCandidates.where((c) => !c.mergesRuns), isEmpty);
      expect(
        aliased.series.values
            .singleWhere((s) => s.id == runs.first.id)
            .memberCount,
        4,
      );

      // An alias into the accepted series keeps it grouped on its own, so
      // it no longer offers Ungroup and the core refuses without a change.
      await other.aliasSeries(runs.first.id, candidate.id);
      final joined = await other.page(sources: [], groupSeries: true);
      expect(
        joined.series.values.singleWhere((s) => s.id == candidate.id).accepted,
        isFalse,
      );
      for (final id in [candidate.id, runs.first.id]) {
        await expectLater(
          other.ungroupSeries(id),
          throwsA(isA<CoreException>()),
        );
      }
      expect(
        (await other.page(sources: [], groupSeries: true)).snapshot,
        joined.snapshot,
      );
    },
  );

  test(
    'reader series corrections survive rescans and opening their files',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('dropbox', 'Dropbox');
      // Metadata-less unopened chapters: nothing but the reader groups them.
      final entries = [
        for (final n in [3, 1, 2])
          LocationEntry(
            key: 'id:$n',
            name: 'Untitled chapter $n.cbz',
            isDirectory: false,
            size: 20 + n,
            revision: 'r1',
          ),
      ];
      await locations.scan('dropbox', generation, entries);
      final sources = [
        for (final e in entries) (locationId: 'dropbox', key: e.key),
      ];
      for (final n in ['1', '2']) {
        await book(
          title: 'Voyage $n',
          author: 'Ada',
          format: 'cbz',
          comicSeries: 'Voyage',
          comicNumber: n,
        );
      }
      // ComicInfo misnames this chapter's series.
      await book(
        title: 'Voyage 10',
        author: 'Ada',
        format: 'cbz',
        comicSeries: 'Voyag',
        comicNumber: '10',
      );
      var store = t.store;
      var editions = shelf;
      Future<EditionPage> folded() => editions.page(
        sources: sources,
        groupSeries: true,
        sort: LibrarySort.title,
      );
      Future<EditionPage> chapters(String id) =>
          editions.page(sources: sources, seriesId: id);
      Future<void> rescanAndReopen() async {
        await locations.scan('dropbox', generation, entries);
        await t.execute('UPDATE edition_page_state SET dirty = 1');
        if (!identical(store, t.store)) await store.close();
        store = await Store.open(t.store.path);
        editions = LibraryEditions(store);
      }

      addTearDown(() async {
        if (!identical(store, t.store)) await store.close();
      });
      final before = await folded();
      final voyage = before.series.values.single;
      String id(String title) =>
          before.editions.singleWhere((e) => e.displayFile.title == title).id;
      final untitled = [
        for (final n in [1, 2, 3]) id('Untitled chapter $n'),
      ];
      expect(before.editions, hasLength(5));

      // A placed chapter keeps its decimal Number, in numeric order.
      await editions.addToSeries(
        voyage.id,
        await filesOf(editions, [id('Voyage 10')], sources: sources),
      );
      final named = await editions.createSeries(
        '  Untitled  ',
        await filesOf(editions, untitled, sources: sources),
      );
      await rescanAndReopen();
      var shelfNow = await folded();
      expect(
        {
          for (final s in shelfNow.series.values)
            s.name: (s.memberCount, s.accepted),
        },
        {'Untitled': (3, true), 'Voyage': (3, false)},
      );
      expect(shelfNow.editions, hasLength(2));
      expect(
        (await chapters(voyage.id)).chapterPositions.values.map(_position),
        ['1', '2', '10'],
      );
      // Search finds a named series' chapters by its name.
      expect(
        (await editions.page(sources: sources, query: 'untitled')).editions,
        hasLength(3),
      );

      // Removing a chapter its metadata places keeps it out after rescans.
      await editions.removeFromSeries(
        voyage.id,
        await filesOf(editions, [id('Voyage 1')], sources: sources),
      );
      await rescanAndReopen();
      expect(
        (await chapters(voyage.id)).editions.map((e) => e.displayFile.title),
        ['Voyage 2', 'Voyage 10'],
      );
      expect(
        (await folded()).editions.map((e) => e.displayFile.title),
        containsAll(['Voyage 1']),
      );

      // Opening an unopened chapter keeps its place: the correction named
      // the Dropbox file, and now finds it through its content hash.
      final opened = await book(
        title: 'Untitled chapter 1',
        author: 'Someone',
        format: 'cbz',
        embedded: false,
      );
      await locations.admit(
        'dropbox',
        generation,
        entries[1],
        opened.contentHash,
      );
      shelfNow = await folded();
      expect(
        shelfNow.series.values.singleWhere((s) => s.id == named).memberCount,
        3,
      );
      expect(
        (await chapters(named)).editions
            .expand((e) => e.files)
            .where((f) => f.book?.id == opened.id),
        hasLength(1),
      );

      // The picker lists series by name, and leaves out the one merging.
      expect((await editions.seriesChoices(query: 'untit')).map((c) => c.id), [
        named,
      ]);
      expect(
        (await editions.seriesChoices(excluding: named)).map((c) => c.id),
        [voyage.id],
      );
      // Select all lists every chapter of an open series, past the first
      // page, and only the books of the folded shelf.
      expect(
        (await editions.shelfBooks(
          sourceLocations: ['dropbox'],
          seriesId: named,
        )).keys,
        unorderedEquals(
          (await chapters(named)).editions.map((e) => e.id).toList(),
        ),
      );
      expect((await editions.shelfBooks(sourceLocations: ['dropbox'])).keys, [
        id('Voyage 1'),
      ]);

      // Merging a named series into another moves its chapters, and the
      // name is forgotten.
      await editions.aliasSeries(named, voyage.id);
      shelfNow = await folded();
      expect(shelfNow.series.values.map((s) => (s.id, s.memberCount)), [
        (voyage.id, 5),
      ]);
      await expectLater(
        editions.ungroupSeries(named),
        throwsA(isA<CoreException>()),
      );
      expect(await editions.seriesChoices(query: 'untit'), isEmpty);

      // A one-book named series has no card but stays in the picker, and
      // Ungroup returns the book.
      final single = await editions.createSeries(
        'Solo',
        await filesOf(editions, [id('Voyage 1')], sources: sources),
      );
      expect((await folded()).series.values.map((s) => s.name), ['Voyage']);
      expect(
        (await editions.seriesChoices(
          query: 'solo',
        )).map((c) => (c.id, c.memberCount)),
        [(single, 1)],
      );
      await editions.ungroupSeries(single);
      shelfNow = await folded();
      expect(shelfNow.series.values.map((s) => s.name), ['Voyage']);
      expect(shelfNow.editions, hasLength(2));
      await expectLater(
        editions.createSeries(
          ' ',
          await filesOf(editions, [id('Voyage 1')], sources: sources),
        ),
        throwsA(isA<CoreException>()),
      );
    },
  );

  test(
    'a manga series shelves volumes, then chapters, then the rest',
    () async {
      Future<Book> comic(
        String title, {
        String series = 'Moon',
        String? number,
        String? volume,
        bool? manga = true,
      }) => book(
        title: title,
        format: 'cbz',
        edition: null,
        comicSeries: series,
        comicNumber: number,
        volume: volume,
        manga: manga,
      );
      // Chapters of one series, a chapter whose file does not say Manga yes,
      // an unnumbered one, and a chapter tagged with its volume too.
      await comic('Moon 10', number: '10', manga: null);
      await comic('Moon 2', number: '2');
      await comic('Moon 1.5', number: '1.5');
      await comic('Moon extra');
      await comic('Moon first', number: '1', volume: '1');
      // A volume that says Manga yes, and one that does not, whose Volume
      // stays a run and gives no position.
      await comic('Moon volume 3', volume: '3');
      await comic('Moon run 4', volume: '4', manga: null);
      await book(
        title: 'Moon novel',
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'Moon',
            position: '2',
            identifier: null,
          ),
        ],
      );
      // An ordinary series keeps Book positions and no shelves.
      await comic('Field 2', series: 'Field', number: '2', manga: null);
      await comic('Field 1', series: 'Field', number: '1', manga: false);
      // Imported last but first by title, so Other follows title order, not
      // the order its members arrived in.
      await comic('Moon aardvark');

      var page = await shelf.page(sources: [], groupSeries: true);
      final all = await shelf.page(sources: []);
      String edition(String title) =>
          all.editions.singleWhere((e) => e.displayFile.title == title).id;
      final moon = page.series.values.singleWhere((s) => s.name == 'Moon').id;
      final field = page.series.values.singleWhere((s) => s.name == 'Field').id;
      // A Volume that does not say Manga yes stays a run; the reader places it.
      await shelf.addToSeries(
        moon,
        await filesOf(shelf, [edition('Moon run 4')]),
      );

      Future<List<(String, SeriesUnit?, Object?)>> shelfOf(
        String series,
      ) async {
        page = await shelf.page(sources: [], seriesId: series);
        return [
          for (final e in page.editions)
            (
              e.displayFile.title,
              page.chapterUnits[e.id],
              _position(page.chapterPositions[e.id]),
            ),
        ];
      }

      expect(await shelfOf(moon), [
        ('Moon volume 3', SeriesUnit.volume, '3'),
        ('Moon first', SeriesUnit.chapter, '1'),
        ('Moon 1.5', SeriesUnit.chapter, '1.5'),
        ('Moon 2', SeriesUnit.chapter, '2'),
        ('Moon 10', SeriesUnit.chapter, '10'),
        ('Moon novel', SeriesUnit.book, '2'),
        ('Moon aardvark', SeriesUnit.other, null),
        ('Moon extra', SeriesUnit.other, null),
        ('Moon run 4', SeriesUnit.other, null),
      ]);
      expect(await shelfOf(field), [
        ('Field 1', null, '1'),
        ('Field 2', null, '2'),
      ]);
      // The card counts each member as one book, whatever its unit.
      page = await shelf.page(sources: [], groupSeries: true);
      expect(
        page.series.values.singleWhere((s) => s.name == 'Moon').memberCount,
        9,
      );
    },
  );

  test(
    'EPUB series keep each membership and conservative identities',
    () async {
      EpubSeriesAssertion series(String name, {String? id}) => (
        source: EpubSeriesSource.epub3,
        name: name,
        position: '2',
        identifier: id,
      );
      final a = await book(
        title: 'A',
        epubSeries: [
          series('Café'),
          series('Shared', id: 'urn:one'),
        ],
      );
      await book(
        title: 'B',
        epubSeries: [
          series('CAFE\u0301'),
          series('Shared', id: 'urn:two'),
        ],
      );
      await book(
        title: 'C',
        author: 'Another author',
        epubSeries: [series('Other name', id: 'urn:one')],
      );
      await book(
        title: 'D',
        author: 'Another author',
        epubSeries: [series('Café')],
      );
      await book(title: 'E', author: null, epubSeries: [series('Unknown')]);
      await book(title: 'F', author: null, epubSeries: [series('Unknown')]);
      final folded = await shelf.page(sources: [], groupSeries: true);
      final choices = await shelf.seriesChoices();
      expect(choices.map((c) => c.memberCount).toList()..sort(), [1, 1, 2, 2]);
      expect(folded.seriesCandidates.single.name, 'Unknown');
      final identified = choices.singleWhere(
        (c) => c.memberCount == 2 && c.id.contains('urn:one'),
      );
      expect(
        (await shelf.page(
          sources: [],
          seriesId: identified.id,
        )).editions.map((e) => e.displayFile.title).toSet(),
        {'A', 'C'},
      );
      final named = choices.singleWhere(
        (c) => c.memberCount == 2 && !c.id.contains('urn:one'),
      );
      expect(
        (await shelf.page(
          sources: [],
          seriesId: named.id,
        )).editions.map((e) => e.displayFile.title).toSet(),
        {'A', 'B'},
      );
      await shelf.removeFromSeries(named.id, ['hash:${a.contentHash}']);
      expect((await shelf.page(sources: [], seriesId: named.id)).bookCount, 1);
      expect(
        (await shelf.page(sources: [], seriesId: identified.id)).bookCount,
        2,
      );
    },
  );

  test('a series of several creators joins only the same creators, in any '
      'order', () async {
    final series = [
      (
        source: EpubSeriesSource.epub3,
        name: 'Pair',
        position: null,
        identifier: null,
      ),
    ];
    Future<Book> pair(String title, List<String> creators) =>
        book(title: title, creators: creators, epubSeries: series);
    await pair('Both', ['Ada Lee', 'Bo Kim']);
    await pair('Swapped', ['Bo Kim', 'Ada Lee']);
    await pair('Other partner', ['Ada Lee', 'Cy Park']);
    await pair('Alone', ['Ada Lee']);
    await shelf.page(sources: []);
    final members = <Set<String?>>{
      for (final choice in await shelf.seriesChoices())
        {
          for (final e in (await shelf.page(
            sources: [],
            seriesId: choice.id,
          )).editions)
            e.displayFile.title,
        },
    };
    expect(members, {
      {'Both', 'Swapped'},
      {'Other partner'},
      {'Alone'},
    });
  });

  test(
    'an edition keeps overlapping EPUB series positions per membership',
    () async {
      EpubSeriesAssertion series(String name, String position) => (
        source: EpubSeriesSource.epub3,
        name: name,
        position: position,
        identifier: null,
      );
      await book(
        title: 'Z bundle',
        epubSeries: [series('A', '2'), series('B', '7')],
      );
      await book(
        title: 'Z bundle',
        format: 'pdf',
        epubSeries: [series('A', '2')],
      );
      await book(title: 'A next', epubSeries: [series('A', '3')]);
      await book(title: 'B next', epubSeries: [series('B', '8')]);
      final all = await shelf.page(sources: [], groupSeries: true);
      final choices = await shelf.seriesChoices();
      expect(choices.map((c) => c.memberCount), [2, 2]);
      // Both files share A. The EPUB's additional B assertion is not a
      // disagreement, and the PDF gives no position in B.
      for (final (name, positions) in [
        ('A', ['2', '3']),
        ('B', ['7', '8']),
      ]) {
        final page = await shelf.page(
          sources: [],
          seriesId: choices.singleWhere((s) => s.name == name).id,
        );
        expect(page.editions.map((e) => e.displayFile.title), [
          'Z bundle',
          '$name next',
        ]);
        expect(page.editions.first.files, hasLength(2));
        expect(page.chapterPositions.values.map(_position), positions);
      }
      // One card per edition on All books, even when series overlap.
      expect(all.editions, hasLength(2));
      expect(all.series.values.single.assignedCount, 2);
      expect((await shelf.page(sources: [])).editions, hasLength(3));
    },
  );

  test(
    'EPUB component and decimal positions retain their own order and conflicts',
    () async {
      Future<void> entry(
        String title,
        String name,
        String raw,
        EpubSeriesSource source,
      ) => book(
        title: title,
        epubSeries: [
          (source: source, name: name, position: raw, identifier: null),
        ],
      );
      for (final raw in ['1.10', '2', '1', '1.2']) {
        await entry(
          'Components $raw',
          'Components',
          raw,
          EpubSeriesSource.epub3,
        );
        await entry('Decimals $raw', 'Decimals', raw, EpubSeriesSource.calibre);
      }
      await entry('Z component', 'Mixed', '1.10', EpubSeriesSource.epub3);
      await entry('A decimal', 'Mixed', '1.2', EpubSeriesSource.calibre);
      await book(
        title: 'Conflicting',
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'Conflict',
            position: '6',
            identifier: null,
          ),
          (
            source: EpubSeriesSource.calibre,
            name: 'Conflict',
            position: '7',
            identifier: null,
          ),
        ],
      );
      await shelf.page(sources: [], groupSeries: true);
      final choices = await shelf.seriesChoices();
      Future<EditionPage> page(String name) => shelf.page(
        sources: [],
        seriesId: choices.singleWhere((c) => c.name == name).id,
      );
      expect(
        (await page('Components')).chapterPositions.values.map(_position),
        ['1', '1.2', '1.10', '2'],
      );
      expect((await page('Decimals')).chapterPositions.values.map(_position), [
        '1',
        '1.10',
        '1.2',
        '2',
      ]);
      expect((await page('Mixed')).editions.map((e) => e.displayFile.title), [
        'A decimal',
        'Z component',
      ]);
      expect((await page('Mixed')).activeSeries!.orderUnresolved, isTrue);
      expect((await page('Components')).activeSeries!.orderUnresolved, isFalse);
      expect(
        (await page('Conflict')).chapterPositions.values.map(_position).single,
        ['6', '7'],
      );
    },
  );

  test('a card whose files differ keeps each position, and one position with '
      'a comma stays one', () async {
    EpubSeriesAssertion barset(String raw, EpubSeriesSource source) =>
        (source: source, name: 'Barset', position: raw, identifier: null);
    await book(
      title: 'Pair',
      epubSeries: [
        barset('4', EpubSeriesSource.epub3),
        barset('3', EpubSeriesSource.calibre),
      ],
    );
    await book(
      title: 'Annual',
      epubSeries: [barset('Annual, Part II', EpubSeriesSource.epub3)],
    );
    await book(
      title: 'Bracketed',
      epubSeries: [barset('["1","2"]', EpubSeriesSource.epub3)],
    );
    final all = await shelf.page(sources: []);
    final page = await shelf.page(
      sources: [],
      seriesId: (await shelf.seriesOf(all.editions.first.id))!.id,
    );
    expect(
      {
        for (final e in page.editions)
          e.displayFile.title: page.chapterPositions[e.id],
      },
      {
        'Pair': ['3', '4'],
        'Annual': ['Annual, Part II'],
        // A single position spelled like a stored list stays one value.
        'Bracketed': ['["1","2"]'],
      },
    );
  });

  test('a literal that spells the sort key of a number stays apart from it, '
      'while spellings of one number are one value', () async {
    EpubSeriesAssertion barset(String raw, EpubSeriesSource source) =>
        (source: source, name: 'Barset', position: raw, identifier: null);
    // 10000013. is no EPUB 3 position, so it is kept as written; it is
    // also how the sort key of 3 reads.
    await book(
      title: 'Literal',
      epubSeries: [
        barset('10000013.', EpubSeriesSource.epub3),
        barset('3', EpubSeriesSource.calibre),
      ],
    );
    // Two files of one card: 6 and 6.0 number alike, 7 does not.
    await book(
      title: 'Six',
      epubSeries: [
        barset('6', EpubSeriesSource.epub3),
        barset('7', EpubSeriesSource.calibre),
      ],
    );
    await book(
      title: 'Six',
      epubSeries: [barset('6.0', EpubSeriesSource.calibre)],
    );
    final all = await shelf.page(sources: []);
    final page = await shelf.page(
      sources: [],
      seriesId: (await shelf.seriesOf(all.editions.first.id))!.id,
    );
    expect(page.editions.singleWhere((e) => e.files.length == 2), isNotNull);
    expect(
      {
        for (final e in page.editions)
          e.displayFile.title: page.chapterPositions[e.id],
      },
      {
        'Literal': ['3', '10000013.'],
        'Six': ['6', '7'],
      },
    );
  });

  test('a card whose files count in different units keeps each value with '
      'its unit', () async {
    await book(
      title: 'Z pair',
      format: 'cbz',
      comicSeries: 'Moon',
      comicNumber: '2',
      manga: true,
    );
    await book(
      title: 'Z pair',
      epubSeries: [
        (
          source: EpubSeriesSource.epub3,
          name: 'Moon',
          position: '2',
          identifier: null,
        ),
      ],
    );
    await book(
      title: 'Moon 3',
      format: 'cbz',
      comicSeries: 'Moon',
      comicNumber: '3',
      manga: true,
    );
    final all = await shelf.page(sources: []);
    final page = await shelf.page(
      sources: [],
      seriesId: (await shelf.seriesOf(all.editions.first.id))!.id,
    );
    final pair = page.editions.singleWhere((e) => e.files.length == 2).id;
    expect(page.chapterUnits[pair], SeriesUnit.other);
    // Book 2 and Chapter 2 are two values, not one 2.
    expect(page.chapterPositions[pair], ['2', '2']);
    expect(page.chapterAlternatives[pair], [
      (unit: SeriesUnit.book, value: '2'),
      (unit: SeriesUnit.chapter, value: '2'),
    ]);
    // Edit series names the same alternatives.
    final edit = await shelf.seriesEdit(
      pair,
      shownFiles: page.editions
          .singleWhere((e) => e.id == pair)
          .files
          .map((f) => f.key),
      files: await filesOf(shelf, [pair]),
    );
    expect(
      edit.lines.single.positions.toSet(),
      page.chapterAlternatives[pair]!.toSet(),
    );
    // A card of one unit names none.
    final three = page.editions.singleWhere((e) => e.id != pair).id;
    expect(page.chapterAlternatives[three], isNull);
  });

  test('a file placed in a series keeps its calibre position as written, '
      'beside a ComicInfo Number of its own', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    // Literals no number reads: one spelled like a list, one like a list
    // of a number, one opening a bracket it does not close.
    const literals = ['["1","2"]', '[7]', '[Intro'];
    final entries = [
      for (var i = 0; i < literals.length; i++)
        LocationEntry(
          key: 'id:$i',
          name: 'Chapter $i.cbz',
          isDirectory: false,
          size: 30,
          sha256: '$i' * 64,
        ),
    ];
    await locations.scan('drive', generation, entries);
    for (var i = 0; i < literals.length; i++) {
      // The file's ComicInfo gives Number 7 but names no series.
      await locations.savePreview(
        'drive',
        generation,
        entries[i],
        BookMetadata(
          title: 'Chapter $i',
          author: 'Ada Lee',
          publication: PublicationMetadata(
            contributors: const ['Ada Lee'],
            comicNumber: '7',
            comicInspected: true,
            epubSeries: [
              (
                source: EpubSeriesSource.calibre,
                name: 'Moon',
                position: literals[i],
                identifier: null,
              ),
            ],
          ),
        ),
      );
    }
    for (final title in ['Moon 1', 'Moon 2']) {
      await book(
        title: title,
        epubSeries: [
          (
            source: EpubSeriesSource.calibre,
            name: 'Moon',
            position: title.substring(5),
            identifier: null,
          ),
        ],
      );
    }
    final all = await shelf.page(sourceLocations: ['drive']);
    final moon = (await shelf.seriesChoices())
        .singleWhere((c) => c.name == 'Moon')
        .id;
    final chapters = [
      for (final e in all.editions)
        if (e.displayFile.title.startsWith('Chapter')) e,
    ];
    expect(chapters, hasLength(literals.length));
    final files = (await shelf.resolveUnread([
      for (final e in chapters) ...seriesFilesOf(e, all.listings).unread,
    ])).keys;
    await shelf.addToSeries(moon, [
      ...files,
      for (final e in chapters) ...seriesFilesOf(e, all.listings).keys,
    ]);
    final page = await shelf.page(sourceLocations: ['drive'], seriesId: moon);
    expect(
      {
        for (final e in page.editions)
          e.displayFile.title: page.chapterPositions[e.id],
      },
      {
        'Moon 1': ['1'],
        'Moon 2': ['2'],
        for (var i = 0; i < literals.length; i++) 'Chapter $i': [literals[i]],
      },
    );
  });

  test(
    'manga cards with conflicting Book positions stand with Other',
    () async {
      EpubSeriesAssertion position(String? raw, EpubSeriesSource source) =>
          (source: source, name: 'Moon', position: raw, identifier: null);
      await book(
        title: 'Z mixed',
        format: 'cbz',
        comicSeries: 'Moon',
        comicNumber: '21',
        manga: true,
      );
      await book(
        title: 'Z mixed',
        epubSeries: [position('2', EpubSeriesSource.epub3)],
      );
      await book(
        title: 'Z books',
        epubSeries: [
          position('2', EpubSeriesSource.epub3),
          position('3', EpubSeriesSource.calibre),
        ],
      );
      await book(
        title: 'Agreeing',
        epubSeries: [
          position('4', EpubSeriesSource.epub3),
          position('4', EpubSeriesSource.calibre),
        ],
      );
      await book(
        title: 'A extra',
        epubSeries: [position(null, EpubSeriesSource.epub3)],
      );
      final id = (await shelf.seriesOf(
        (await shelf.page(sources: [])).editions.first.id,
      ))!.id;
      final page = await shelf.page(sources: [], seriesId: id);
      expect(page.editions.map((e) => e.displayFile.title), [
        'Agreeing',
        'A extra',
        'Z books',
        'Z mixed',
      ]);
      final cards = {for (final e in page.editions) e.displayFile.title: e.id};
      expect(page.editions.last.files, hasLength(2));
      expect(page.chapterUnits[cards['Agreeing']], SeriesUnit.book);
      for (final title in ['Z mixed', 'Z books']) {
        expect(page.chapterUnits[cards[title]], SeriesUnit.other);
      }
      expect(page.chapterPositions[cards['Z mixed']], ['2', '21']);
      expect(page.chapterPositions[cards['Z books']], ['2', '3']);
      expect(page.chapterAlternatives[cards['Z mixed']], [
        (unit: SeriesUnit.book, value: '2'),
        (unit: SeriesUnit.chapter, value: '21'),
      ]);
      // Book 2 or 3 shares one unit.
      expect(page.chapterAlternatives[cards['Z books']], isNull);
    },
  );

  test('placing an EPUB keeps only the destination series position', () async {
    EpubSeriesAssertion position(String name, String raw) => (
      source: EpubSeriesSource.epub3,
      name: name,
      position: raw,
      identifier: null,
    );
    final placed = await book(
      title: 'Z placed',
      epubSeries: [position('A', '2'), position('B', '7')],
    );
    final next = await book(title: 'A next', epubSeries: [position('A', '4')]);
    await shelf.page(sources: []);
    final destination = (await shelf.seriesChoices())
        .singleWhere((s) => s.name == 'A')
        .id;
    await shelf.addToSeries(destination, [
      contentEditionKey(placed.contentHash),
    ]);
    final page = await shelf.page(sources: [], seriesId: destination);
    expect(page.chapterPositions.values.map(_position), ['2', '4']);
    final other = await shelf.createSeries('C', [
      contentEditionKey(next.contentHash),
    ]);
    await shelf.addToSeries(other, [contentEditionKey(placed.contentHash)]);
    expect(
      (await shelf.page(sources: [], seriesId: other)).chapterPositions,
      isEmpty,
    );
  });

  test('rejecting one source leaves the others, through rebuilds', () async {
    EpubSeriesAssertion series(
      String name,
      String raw,
      EpubSeriesSource source,
    ) => (source: source, name: name, position: raw, identifier: null);
    final house = await book(
      title: 'House',
      epubSeries: [
        series('Barset', '6', EpubSeriesSource.epub3),
        series('Barset', '7', EpubSeriesSource.calibre),
        series('Classics', '12', EpubSeriesSource.calibre),
      ],
    );
    await book(
      title: 'Towers',
      epubSeries: [series('Barset', '2', EpubSeriesSource.epub3)],
    );
    await book(
      title: 'Other',
      epubSeries: [series('Classics', '3', EpubSeriesSource.calibre)],
    );
    final key = contentEditionKey(house.contentHash);
    await shelf.page(sources: []);
    final barset = (await shelf.seriesChoices())
        .singleWhere((s) => s.name == 'Barset')
        .id;
    final classics = (await shelf.seriesChoices())
        .singleWhere((s) => s.name == 'Classics')
        .id;
    Future<Map<String, Object>> positions(String id) async {
      final page = await shelf.page(sources: [], seriesId: id);
      return {
        for (final e in page.editions)
          e.displayFile.title: _position(page.chapterPositions[e.id]) ?? '',
      };
    }

    // EPUB 3 and calibre disagree: a conflict with both values.
    expect((await positions(barset))['House'], ['6', '7']);
    final assertions = await shelf.seriesAssertions([key]);
    expect(
      assertions.map((a) => (a.source, a.name, a.position, a.rejected)),
      unorderedEquals([
        (SeriesSource.epub3, 'Barset', '6', false),
        (SeriesSource.calibre, 'Barset', '7', false),
        (SeriesSource.calibre, 'Classics', '12', false),
      ]),
    );
    SeriesAssertion find(String name, SeriesSource source) =>
        assertions.singleWhere((a) => a.name == name && a.source == source);
    // Edit series lists every series the book is in, by name.
    final houseEdition = (await shelf.page(
      sources: [],
    )).editions.singleWhere((e) => e.displayFile.title == 'House');
    final houseId = houseEdition.id;
    // Each series by name, with every value of its position.
    Future<List<(String, String)>> bookSeries() async => [
      for (final line in (await shelf.seriesEdit(
        houseId,
        shownFiles: [for (final f in houseEdition.files) f.key],
        files: [key],
      )).lines)
        (line.series.name, line.positions.map((p) => p.value).join(' | ')),
    ];
    final [barsetLine, classicsLine] = await bookSeries();
    expect(barsetLine.$1, 'Barset');
    expect(barsetLine.$2, anyOf('6 | 7', '7 | 6'));
    expect(classicsLine, ('Classics', '12'));
    await shelf.rejectAssertion(find('Barset', SeriesSource.calibre));
    expect((await positions(barset))['House'], '6');
    expect(await bookSeries(), [('Barset', '6'), ('Classics', '12')]);
    // Only that assertion: calibre's other series still counts.
    expect((await positions(classics))['House'], '12');
    expect(
      (await shelf.seriesAssertions([
        key,
      ])).where((a) => a.rejected).map((a) => (a.source, a.name)),
      [(SeriesSource.calibre, 'Barset')],
    );

    // A rebuild of every derived table keeps it.
    await t.store.transaction(
      (db) => db.execute('UPDATE series_evidence_pending SET pending = 1'),
    );
    await t.store.transaction(
      (db) => db.execute('UPDATE edition_page_state SET dirty = 1'),
    );
    expect((await positions(barset))['House'], '6');

    // Rejecting the book's only assertion of a series takes it out.
    await shelf.rejectAssertion(find('Classics', SeriesSource.calibre));
    expect((await positions(classics)).keys, ['Other']);
    expect(await bookSeries(), [('Barset', '6')]);

    await shelf.restoreAssertion(find('Barset', SeriesSource.calibre));
    expect((await positions(barset))['House'], ['6', '7']);
    expect((await positions(classics)).keys, ['Other']);
  });

  test('Edit series reads the files a card shows, keeps hidden series out '
      'and spells each position whole', () async {
    EpubSeriesAssertion series(
      String name,
      String raw, [
      EpubSeriesSource source = EpubSeriesSource.epub3,
    ]) => (source: source, name: name, position: raw, identifier: null);
    final mixed = await book(
      title: 'Mixed one',
      epubSeries: [
        series('Mixed', '1'),
        series('Mixed', '2', EpubSeriesSource.calibre),
      ],
    );
    await book(
      title: 'Mixed two',
      genres: ['adult'],
      epubSeries: [series('Mixed', '3')],
    );
    final annual = await book(
      title: 'Annual',
      epubSeries: [series('Saga', 'Annual, Part II')],
    );
    // One edition of an EPUB in a series and a PDF in none.
    final paired = await book(title: 'Pair', epubSeries: [series('Only', '4')]);
    await book(title: 'Pair', format: 'pdf');
    final page = await shelf.page(sources: []);
    BookEdition edition(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title);
    Future<SeriesEditRead> read(
      String title,
      Book file, {
      bool hideAdult = false,
      Iterable<String>? shown,
    }) => shelf.seriesEdit(
      edition(title).id,
      shownFiles: shown ?? [for (final f in edition(title).files) f.key],
      files: [contentEditionKey(file.contentHash)],
      hideAdult: hideAdult,
    );

    // A rejected assertion of a series Hide 18+ hides is left out with it.
    final [_, calibre] = (await read('Mixed one', mixed)).assertions;
    await shelf.rejectAssertion(calibre);
    final shownMixed = await read('Mixed one', mixed);
    expect(shownMixed.lines.single.series.name, 'Mixed');
    expect(shownMixed.assertions.map((a) => a.rejected), [false, true]);
    final hidden = await read('Mixed one', mixed, hideAdult: true);
    expect(hidden.lines, isEmpty);
    expect(hidden.assertions, isEmpty);

    // A comma in one value is not a conflict.
    final saga = (await read('Annual', annual)).lines.single;
    expect(saga.positions.map((p) => p.value), ['Annual, Part II']);
    // A manga volume rejected out of its only series keeps its own unit.
    final volume = await book(
      title: 'Volume three',
      format: 'cbz',
      comicSeries: 'Lone',
      volume: '3',
      manga: true,
    );
    final volumeKey = contentEditionKey(volume.contentHash);
    final [listed] = await shelf.seriesAssertions([volumeKey]);
    expect((listed.unit, listed.position), (SeriesUnit.volume, '3'));
    await shelf.rejectAssertion(listed);
    final [restorable] = await shelf.seriesAssertions([volumeKey]);
    expect(
      (restorable.unit, restorable.position, restorable.rejected),
      (SeriesUnit.volume, '3', true),
    );

    // So does one rejected out of a series whose other books are not manga.
    final shared = await book(
      title: 'Shared three',
      format: 'cbz',
      comicSeries: 'Shared',
      volume: '3',
      manga: true,
    );
    await book(title: 'Shared four', epubSeries: [series('Shared', '4')]);
    final sharedKey = contentEditionKey(shared.contentHash);
    final [sharedVolume] = await shelf.seriesAssertions([sharedKey]);
    expect(
      (sharedVolume.unit, sharedVolume.position),
      (SeriesUnit.volume, '3'),
    );
    await shelf.rejectAssertion(sharedVolume);
    final [sharedRejected] = await shelf.seriesAssertions([sharedKey]);
    expect(
      (sharedRejected.unit, sharedRejected.position, sharedRejected.rejected),
      (SeriesUnit.volume, '3', true),
    );

    // An EPUB's Book 2 beside a manga file's Chapter 2 is a conflict of
    // units, each value labelled by its own.
    await book(title: 'Mixed units', epubSeries: [series('Units', '2')]);
    await book(
      title: 'Mixed units',
      format: 'cbz',
      comicSeries: 'Units',
      comicNumber: '2',
      manga: true,
    );
    final unitsPage = await shelf.page(sources: []);
    final units = unitsPage.editions.singleWhere(
      (e) => e.displayFile.title == 'Mixed units',
    );
    expect(units.files, hasLength(2));
    final unitsLine = (await shelf.seriesEdit(
      units.id,
      shownFiles: [for (final f in units.files) f.key],
      files: [],
    )).lines.single;
    expect(unitsLine.unit, SeriesUnit.other);
    expect(
      unitsLine.positions.map((p) => (p.unit, p.value)),
      unorderedEquals([(SeriesUnit.book, '2'), (SeriesUnit.chapter, '2')]),
    );

    // Two spellings of one number are one position.
    final same = await book(
      title: 'Same',
      epubSeries: [
        series('Same', '6'),
        series('Same', '6.0', EpubSeriesSource.calibre),
      ],
    );
    final samePage = await shelf.page(sources: []);
    final sameEdition = samePage.editions.singleWhere(
      (e) => e.displayFile.title == 'Same',
    );
    expect(
      (await shelf.seriesEdit(
        sameEdition.id,
        shownFiles: [for (final f in sameEdition.files) f.key],
        files: [contentEditionKey(same.contentHash)],
      )).lines.single.positions,
      hasLength(1),
    );

    // A card showing only the PDF shows none of the EPUB's series.
    final pdf = edition(
      'Pair',
    ).files.singleWhere((f) => f.book?.format == BookFormat.pdf);
    expect((await read('Pair', paired)).lines.single.series.name, 'Only');
    expect((await read('Pair', paired, shown: [pdf.key])).lines, isEmpty);
  });

  test(
    'a rejected ComicInfo assertion stays out after its runs merge',
    () async {
      for (final volume in ['1', '2']) {
        await book(
          title: 'Moon $volume',
          format: 'cbz',
          comicSeries: 'Moon',
          volume: volume,
        );
      }
      final page = await shelf.page(sources: []);
      final two = page.editions.singleWhere(
        (e) => e.displayFile.title == 'Moon 2',
      );
      final [assertion] = await shelf.seriesAssertions(
        await filesOf(shelf, [two.id]),
      );
      expect(assertion.source, SeriesSource.comicinfo);
      await shelf.rejectAssertion(assertion);
      expect(await shelf.seriesOf(two.id), isNull);
      // Only Moon 1's run is left, so no runs offer stands; merge through a
      // second book of run 2 that still counts.
      await book(
        title: 'Moon 2b',
        format: 'cbz',
        comicSeries: 'Moon',
        volume: '2',
      );
      final offer = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.singleWhere((c) => c.mergesRuns);
      await shelf.treatAsOneSeries(offer.id);
      final merged = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.single;
      expect(merged.memberCount, 2);
      expect(await shelf.seriesOf(two.id), isNull);
      expect(
        (await shelf.seriesAssertions(
          await filesOf(shelf, [two.id]),
        )).single.rejected,
        isTrue,
      );
    },
  );

  test('a rejection holds for a placed book, lists a volume\'s number and '
      'restores after Volume is read again', () async {
    final house = await book(
      title: 'House',
      epubSeries: [
        (
          source: EpubSeriesSource.epub3,
          name: 'Barset',
          position: '6',
          identifier: null,
        ),
        (
          source: EpubSeriesSource.calibre,
          name: 'Barset',
          position: '7',
          identifier: null,
        ),
      ],
    );
    final key = contentEditionKey(house.contentHash);
    await shelf.page(sources: []);
    final barset = (await shelf.seriesChoices()).single.id;
    // Placed by the reader, the book takes its positions from its own
    // assertions there, the rejected one not among them.
    await shelf.addToSeries(barset, [key]);
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions([
        key,
      ])).singleWhere((a) => a.source == SeriesSource.calibre),
    );
    final page = await shelf.page(sources: [], seriesId: barset);
    expect(page.chapterPositions.values.map(_position), ['6']);

    final moon = await book(
      title: 'Moon three',
      format: 'cbz',
      comicSeries: 'Moon',
      volume: '3',
    );
    final moonKey = contentEditionKey(moon.contentHash);
    await shelf.page(sources: []);
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions([moonKey])).single,
    );
    // The file now says Manga yes: Volume is its collected volume, and the
    // assertion names another identity, still rejected.
    await t.execute(
      '''UPDATE books SET publication_metadata =
        json_set(publication_metadata, '\$.comic_manga', json('true'))
      WHERE content_hash = ?''',
      [moon.contentHash],
    );
    await t.execute('UPDATE edition_page_state SET dirty = 1');
    await shelf.page(sources: []);
    final fresh = (await shelf.seriesAssertions([moonKey])).single;
    expect((fresh.position, fresh.rejected), ('3', true));
    await shelf.restoreAssertion(fresh);
    expect((await shelf.seriesAssertions([moonKey])).single.rejected, isFalse);
  });

  test('a rejected ComicInfo Number stays off a placed book, and a rejected '
      'spelling no longer names its series', () async {
    for (final number in ['1', '2']) {
      await book(
        title: 'Moon $number',
        format: 'cbz',
        comicSeries: 'Moon',
        comicNumber: number,
      );
    }
    var page = await shelf.page(sources: []);
    final two = page.editions.singleWhere(
      (e) => e.displayFile.title == 'Moon 2',
    );
    final moon = (await shelf.seriesChoices()).single.id;
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions(await filesOf(shelf, [two.id]))).single,
    );
    // Placed by the reader, it keeps no Number from the rejected assertion.
    await shelf.addToSeries(moon, await filesOf(shelf, [two.id]));
    page = await shelf.page(sources: [], seriesId: moon);
    expect(
      {
        for (final e in page.editions)
          e.displayFile.title: _position(page.chapterPositions[e.id]),
      },
      {'Moon 1': '1', 'Moon 2': null},
    );

    EpubSeriesAssertion series(String name, EpubSeriesSource source) =>
        (source: source, name: name, position: '1', identifier: null);
    final house = await book(
      title: 'House',
      epubSeries: [
        series('Barset', EpubSeriesSource.epub3),
        series('barset', EpubSeriesSource.calibre),
      ],
    );
    await book(
      title: 'Towers',
      epubSeries: [series('barset', EpubSeriesSource.calibre)],
    );
    await shelf.page(sources: []);
    final before = (await shelf.seriesChoices()).singleWhere(
      (s) => s.name.toLowerCase() == 'barset',
    );
    expect(before.name, 'Barset');
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions([
        contentEditionKey(house.contentHash),
      ])).singleWhere((a) => a.source == SeriesSource.epub3),
    );
    expect(
      (await shelf.seriesChoices()).singleWhere((s) => s.id == before.id).name,
      'barset',
    );
  });

  test('tied unopened books stand in the order of their content, not of '
      'their place in storage', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    // The place in storage sorts the other way from the content.
    LocationEntry entry(String key, String sha) => LocationEntry(
      key: key,
      name: 'Same title.cbz',
      isDirectory: false,
      size: 30,
      sha256: sha * 64,
    );
    final [first, second] = [entry('id:a', 'f'), entry('id:z', '1')];
    await locations.scan('drive', generation, [first, second]);
    for (final e in [first, second]) {
      await locations.savePreview(
        'drive',
        generation,
        e,
        const BookMetadata(
          title: 'Same title',
          author: 'Ada Lee',
          publication: PublicationMetadata(
            contributors: ['Ada Lee'],
            comicSeries: 'Tie',
            comicNumber: '2',
            comicInspected: true,
          ),
        ),
      );
    }
    await shelf.page(sourceLocations: ['drive']);
    final series = (await shelf.seriesChoices()).single.id;
    final page = await shelf.page(sourceLocations: ['drive'], seriesId: series);
    expect(
      [for (final e in page.editions) e.displayFile.locator?.key],
      ['id:z', 'id:a'],
    );
  });

  test('a Drive comic lists its assertion once its digest is read, and '
      'restores after the shelf leaves Drive', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    const entry = LocationEntry(
      key: 'id:Moon',
      name: 'Moon 3.cbz',
      isDirectory: false,
      size: 30,
    );
    Future<void> preview({required bool manga}) => locations.savePreview(
      'drive',
      generation,
      entry,
      BookMetadata(
        title: 'Moon 3',
        publication: PublicationMetadata(
          comicSeries: 'Moon',
          volume: '3',
          comicManga: manga,
          comicInspected: true,
        ),
      ),
    );
    await locations.scan('drive', generation, [entry]);
    await preview(manga: false);
    final page = await shelf.page(sourceLocations: ['drive']);
    final chosen = seriesFilesOf(page.editions.single, page.listings);
    expect(chosen.unread, hasLength(1));
    final drive = _Bytes('drive', {'id:Moon': List.filled(30, 1)});
    await locations.readSeriesDigests(drive, generation, keys: ['id:Moon']);
    final keys = (await shelf.resolveUnread(chosen.unread)).keys;
    // Listed straight after the digest is read, with no page between.
    final [assertion] = await shelf.seriesAssertions(
      keys,
      sourceLocations: ['drive'],
    );
    expect(assertion.name, 'Moon');
    await shelf.rejectAssertion(assertion);

    // The file now says Manga yes, and the shelf then leaves Drive: restore
    // needs nothing from the shelf's rows.
    await preview(manga: true);
    final fresh = (await shelf.seriesAssertions(
      keys,
      sourceLocations: ['drive'],
    )).single;
    expect(fresh.rejected, isTrue);
    await shelf.page(sourceLocations: []);
    await shelf.restoreAssertion(fresh);
    expect(
      (await shelf.seriesAssertions(
        keys,
        sourceLocations: ['drive'],
      )).single.rejected,
      isFalse,
    );
  });

  test('a series keeps a name its assertions still give', () async {
    EpubSeriesAssertion series(String name) => (
      source: EpubSeriesSource.epub3,
      name: name,
      position: '1',
      identifier: 'urn:series:shared',
    );
    final typo = await book(title: 'Typo', epubSeries: [series('A typo')]);
    final right = await book(
      title: 'Right',
      epubSeries: [series('Right Name')],
    );
    final placed = await book(title: 'Placed');
    await shelf.page(sources: []);
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions([
        contentEditionKey(typo.contentHash),
      ])).single,
    );
    final choice = (await shelf.seriesChoices()).single;
    expect(choice.name, 'Right Name');
    await shelf.addToSeries(choice.id, [contentEditionKey(placed.contentHash)]);
    await t.library.remove(right.id);
    await shelf.page(sources: []);
    expect((await shelf.seriesChoices()).single.name, 'Right Name');
    expect(
      (await shelf.page(
        sources: [],
        query: 'right name',
      )).editions.map((e) => e.displayFile.title),
      ['Placed'],
    );
  });

  test(
    'a book outside its series page names the series it folds into',
    () async {
      EpubSeriesAssertion series(
        String name,
        String raw, {
        EpubSeriesSource source = EpubSeriesSource.epub3,
      }) => (source: source, name: name, position: raw, identifier: null);
      // Alpha = {x, y} inside Zeta = {x, y, z}: x and y fold into Zeta, the
      // larger, though Alpha comes first by name.
      final x = await book(
        title: 'X',
        epubSeries: [series('Alpha', '1'), series('Zeta', '2')],
      );
      await book(
        title: 'Y',
        epubSeries: [series('Alpha', '9'), series('Zeta', '3')],
      );
      // EPUB 3 and calibre disagree: the line names the series alone.
      await book(
        title: 'Z',
        epubSeries: [
          series('Zeta', '5'),
          series('Zeta', '6', source: EpubSeriesSource.calibre),
        ],
      );
      await book(
        title: 'Moon three',
        format: 'cbz',
        comicSeries: 'Moon',
        volume: '3',
        manga: true,
      );
      await book(
        title: 'Moon four',
        format: 'cbz',
        comicSeries: 'Moon',
        volume: '4',
        manga: true,
      );
      await book(title: 'Alone');

      final unfolded = await shelf.page(sources: []);
      String id(String title) =>
          unfolded.editions.singleWhere((e) => e.displayFile.title == title).id;
      (String, String?, SeriesUnit?)? line(EditionPage page, String title) =>
          switch (page.seriesLines[id(title)]) {
            final l? => (l.series.name, l.position, l.unit),
            null => null,
          };
      expect(line(unfolded, 'X'), ('Zeta', '2', null));
      expect(line(unfolded, 'Y'), ('Zeta', '3', null));
      expect(line(unfolded, 'Z'), ('Zeta', null, null));
      expect(line(unfolded, 'Moon three'), ('Moon', '3', SeriesUnit.volume));
      expect(line(unfolded, 'Alone'), isNull);
      final zeta = unfolded.seriesLines[id('X')]!.series;
      expect(zeta.memberCount, 3);
      // The line opens the series the book picker offers.
      expect((await shelf.seriesOf(id('X')))!.id, zeta.id);

      // Folded, series cards carry no line, and nothing else on the shelf is
      // in a series.
      final folded = await shelf.page(sources: [], groupSeries: true);
      expect(folded.series, hasLength(2));
      expect(folded.seriesLines, isEmpty);
      // Filtering unfolds the series, and its books name it.
      final filtered = await shelf.page(
        sources: [],
        groupSeries: true,
        query: 'X',
      );
      expect(filtered.seriesLines[id('X')]?.series.id, zeta.id);

      // A series' own page names no series under its books.
      expect(
        (await shelf.page(sources: [], seriesId: zeta.id)).seriesLines,
        isEmpty,
      );

      final collection = await shelf.createCollection(
        'Mine',
        files: [contentEditionKey(x.contentHash)],
      );
      final members = await shelf.collectionPage(
        collection,
        sourceLocations: [],
      );
      expect(members.seriesLines[id('X')]?.position, '2');
      expect(members.seriesLines[id('X')]?.series.id, zeta.id);
    },
  );

  test(
    'a series line is ranked before Hide 18+ and keeps its series',
    () async {
      EpubSeriesAssertion series(String name, String raw) => (
        source: EpubSeriesSource.epub3,
        name: name,
        position: raw,
        identifier: null,
      );
      // X is in Largest (3 books, one adult) and Smaller (2 books).
      await book(
        title: 'X',
        epubSeries: [series('Largest', '1'), series('Smaller', '1')],
      );
      await book(title: 'L2', epubSeries: [series('Largest', '2')]);
      await book(
        title: 'L3',
        epubSeries: [series('Largest', '3')],
        genres: ['adult'],
      );
      await book(title: 'S2', epubSeries: [series('Smaller', '2')]);
      final shown = await shelf.page(sources: []);
      final x = shown.editions
          .singleWhere((e) => e.displayFile.title == 'X')
          .id;
      expect(shown.seriesLines[x]?.series.name, 'Largest');
      // Hiding Largest hides the line; it does not name another series.
      final hidden = await shelf.page(sources: [], hideAdult: true);
      expect(hidden.editions.map((e) => e.id), contains(x));
      expect(hidden.seriesLines[x], isNull);
      expect(
        hidden.seriesLines.values.map((l) => l.series.name),
        everyElement('Smaller'),
      );
    },
  );

  test('a collection card names only its member files\' series', () async {
    final epub = await book(
      title: 'Pair',
      epubSeries: [
        (
          source: EpubSeriesSource.epub3,
          name: 'Only EPUB',
          position: '4',
          identifier: null,
        ),
      ],
    );
    final pdf = await book(title: 'Pair', format: 'pdf');
    final shelfPage = await shelf.page(sources: []);
    final pair = shelfPage.editions.single;
    expect(pair.files, hasLength(2));
    expect(shelfPage.seriesLines[pair.id]?.position, '4');
    final id = await shelf.createCollection(
      'Mine',
      files: [contentEditionKey(pdf.contentHash)],
    );
    // The card holds the PDF alone, which is in no series.
    final pdfOnly = await shelf.collectionPage(id, sourceLocations: []);
    expect(pdfOnly.editions.single.files, hasLength(1));
    expect(pdfOnly.seriesLines, isEmpty);
    // With the EPUB too the card names its series again.
    await shelf.addToCollection(id, [contentEditionKey(epub.contentHash)]);
    final both = await shelf.collectionPage(id, sourceLocations: []);
    expect(both.seriesLines.values.map((l) => (l.series.name, l.position)), [
      ('Only EPUB', '4'),
    ]);
  });

  test('a partial collection card keeps the place its files give', () async {
    EpubSeriesAssertion series(String name, String raw) => (
      source: EpubSeriesSource.epub3,
      name: name,
      position: raw,
      identifier: null,
    );
    // Each card: files in its series, and a third in none, which the
    // collection leaves out. The card is the files' own title.
    Future<(String, List<Book>)> card(String title, List<Book> files) async {
      final extra = await book(title: title, format: 'cbz');
      // Group each file into the first one's edition, by hand where the
      // matcher left them apart.
      for (final file in [...files.skip(1), extra]) {
        final now = await shelf.page(sources: []);
        String current(Book b) => now.editions
            .singleWhere(
              (e) =>
                  e.files.any((f) => f.key == contentEditionKey(b.contentHash)),
            )
            .id;
        if (current(file) != current(files.first)) {
          await shelf.group(current(file), current(files.first), sources: []);
        }
      }
      final collection = await shelf.createCollection(
        title,
        files: [for (final f in files) contentEditionKey(f.contentHash)],
      );
      return (collection, files);
    }

    Future<(String, String?, SeriesUnit?)> line(String collection) async {
      final page = await shelf.collectionPage(collection, sourceLocations: []);
      expect(page.editions.single.files, hasLength(2));
      final l = page.seriesLines.values.single;
      return (l.series.name, l.position, l.unit);
    }

    // B is larger than A, so the card folds into B.
    for (final title in ['B one', 'B two']) {
      await book(title: title, epubSeries: [series('B', '1$title')]);
    }
    final (first, _) = await card('First', [
      await book(
        title: 'First',
        epubSeries: [series('A', '2'), series('B', '7')],
      ),
      await book(title: 'First', format: 'pdf', epubSeries: [series('A', '2')]),
    ]);
    expect(await line(first), ('B', '7', null));

    final (second, _) = await card('Second', [
      await book(title: 'Second', epubSeries: [series('B', '8')]),
      await book(
        title: 'Second',
        format: 'pdf',
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'B',
            position: null,
            identifier: null,
          ),
        ],
      ),
    ]);
    expect(await line(second), ('B', '8', null));

    final (third, _) = await card('Moon', [
      await book(
        title: 'Moon',
        format: 'cbz',
        comicSeries: 'Moon',
        volume: '3',
        manga: true,
      ),
      await book(
        title: 'Moon',
        format: 'cbz',
        comicSeries: 'Moon',
        comicNumber: '21',
        manga: true,
      ),
    ]);
    expect(await line(third), ('Moon', '3', SeriesUnit.volume));
  });

  test('a matched book has the series its catalog work names, which fill '
      'only the positions its file leaves and yield to corrections '
      '(RFD 24)', () async {
    final house = await book(title: 'House', identifiers: ['work:1']);
    final towers = await book(
      title: 'Towers',
      identifiers: ['work:2'],
      epubSeries: [
        (
          source: EpubSeriesSource.epub3,
          name: 'Barset',
          position: '5',
          identifier: null,
        ),
      ],
    );
    await book(title: 'Unmatched');
    Future<bool> catalogSays(Map<String, List<CatalogSeriesEntry>> works) =>
        t.library.refreshCatalogWorks(
          (books) async => [
            for (final book in books)
              switch (works[book.identifiers.firstOrNull]) {
                null => null,
                final series => (
                  genres: null,
                  series: (bookId: book.identifiers.first, series: series),
                ),
              },
          ],
        );
    Future<Map<String, Object>> barset() async {
      await shelf.page(sources: []);
      final id = (await shelf.seriesChoices())
          .where((s) => s.name == 'Barset')
          .singleOrNull
          ?.id;
      if (id == null) return {};
      final page = await shelf.page(sources: [], seriesId: id);
      return {
        for (final e in page.editions)
          e.displayFile.title: _position(page.chapterPositions[e.id]) ?? '',
      };
    }

    expect(await barset(), {'Towers': '5'});
    expect(
      await catalogSays({
        'work:1': [(name: 'Barset', position: 3)],
        'work:2': [(name: 'Barset', position: 7)],
      }),
      isTrue,
    );
    // The file's own 5 stands; the catalog's 7 is not shown as a conflict.
    expect(await barset(), {'House': '3', 'Towers': '5'});
    final [matched] = await shelf.seriesAssertions([
      contentEditionKey(house.contentHash),
    ]);
    expect(
      [matched.source, matched.name, matched.position],
      [SeriesSource.catalog, 'Barset', '3'],
    );
    // The series follow the catalog, as its genres do: the same catalog
    // changes nothing, a work it refiles moves, and one it drops leaves.
    final both = {
      'work:1': [(name: 'Barset', position: 3)],
      'work:2': [(name: 'Barset', position: 7)],
    };
    expect(await catalogSays(both), isFalse);
    expect(
      await catalogSays({
        'work:1': [(name: 'Chronicles', position: 1)],
      }),
      isTrue,
    );
    expect(await barset(), {'Towers': '5'});
    expect(await catalogSays(both), isTrue);
    expect(await barset(), {'House': '3', 'Towers': '5'});
    final [assertion] = await shelf.seriesAssertions([
      contentEditionKey(house.contentHash),
    ]);
    // The reader's rejection stands over the catalog's assertion.
    await shelf.rejectAssertion(assertion);
    expect(await barset(), {'Towers': '5'});
    // Once the file's own position no longer counts, the catalog's fills in.
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions([
        contentEditionKey(towers.contentHash),
      ])).singleWhere((a) => a.source == SeriesSource.epub3),
    );
    expect(await barset(), {'Towers': '7'});
  });

  test('a catalog series the reader merges with an identified one gives no '
      'second position (RFD 24)', () async {
    final castle = await book(
      title: 'Castle',
      epubSeries: [
        (
          source: EpubSeriesSource.epub3,
          name: 'Barset',
          position: '5',
          identifier: 'urn:barset',
        ),
      ],
    );
    await t.execute(
      '''UPDATE books SET publication_metadata = json_set(publication_metadata,
        '\$.catalog_series', json('{"book_id":"w","series":[{"name":"Barset",
        "position":7}]}')) WHERE id = ?''',
      [castle.id],
    );
    await shelf.page(sources: []);
    Future<Map<String, Object>> positions(String id) async {
      final page = await shelf.page(sources: [], seriesId: id);
      return {
        for (final e in page.editions)
          e.displayFile.title: _position(page.chapterPositions[e.id]) ?? '',
      };
    }

    // Identified and name-only series stay apart until the reader joins
    // them; in its own series the catalog fills the gap.
    final assertions = await shelf.seriesAssertions([
      contentEditionKey(castle.contentHash),
    ]);
    String seriesFrom(SeriesSource source) =>
        assertions.singleWhere((a) => a.source == source).seriesId;
    final identified = seriesFrom(SeriesSource.epub3);
    final named = seriesFrom(SeriesSource.catalog);
    expect(identified, isNot(named));
    expect(await positions(named), {'Castle': '7'});
    await shelf.aliasSeries(named, identified);
    expect(await positions(identified), {'Castle': '5'});
  });

  group('a series the reader splits', () {
    EpubSeriesAssertion series(
      String name,
      String? raw, {
      EpubSeriesSource source = EpubSeriesSource.epub3,
    }) => (source: source, name: name, position: raw, identifier: null);
    Future<String?> seriesNamed(String name) async {
      await shelf.page(sources: []);
      return (await shelf.seriesChoices())
          .where((s) => s.name == name)
          .singleOrNull
          ?.id;
    }

    Future<Map<String, Object>> positions(String id) async {
      final page = await shelf.page(sources: [], seriesId: id);
      return {
        for (final e in page.editions)
          e.displayFile.title: _position(page.chapterPositions[e.id]) ?? '',
      };
    }

    String keyOf(Book b) => contentEditionKey(b.contentHash);

    test('puts each book in its new series, keeps the identity out and '
        'clears', () async {
      final books = [
        for (final n in ['1', '2', '3'])
          await book(title: 'B$n', epubSeries: [series('Barset', n)]),
      ];
      final barset = (await seriesNamed('Barset'))!;
      final [early, late] = await shelf.splitSeries(barset, [
        (name: 'Early', files: [keyOf(books[0]), keyOf(books[1])]),
        (name: 'Late', files: [keyOf(books[2])]),
      ]);
      expect(await seriesNamed('Barset'), isNull);
      expect(await positions(early), {'B1': '1', 'B2': '2'});
      expect(await positions(late), {'B3': '3'});
      // A later book naming the split series stays unresolved, through a
      // rebuild.
      final b4 = await book(title: 'B4', epubSeries: [series('Barset', '4')]);
      await t.store.transaction(
        (db) => db.execute('UPDATE series_evidence_pending SET pending = 1'),
      );
      await t.store.transaction(
        (db) => db.execute('UPDATE edition_page_state SET dirty = 1'),
      );
      final page = await shelf.page(sources: []);
      String edition(String title) =>
          page.editions.singleWhere((e) => e.displayFile.title == title).id;
      expect(await shelf.seriesOf(edition('B4')), isNull);
      expect((await shelf.seriesOf(edition('B1')))!.id, early);
      await expectLater(
        shelf.addToSeries(barset, [keyOf(b4)]),
        throwsCoreError(CoreErrorKind.notFound),
      );

      await shelf.clearSeriesSplit(late);
      expect(await seriesNamed('Early'), isNull);
      expect(await seriesNamed('Late'), isNull);
      expect(await positions(barset), {
        'B1': '1',
        'B2': '2',
        'B3': '3',
        'B4': '4',
      });
    });

    test('names only the files in the series of a book with another '
        'format', () async {
      final epub = await book(title: 'Pair', epubSeries: [series('Only', '4')]);
      final pdf = await book(title: 'Pair', format: 'pdf');
      final other = await book(
        title: 'Solo',
        epubSeries: [series('Only', '5')],
      );
      final only = (await seriesNamed('Only'))!;
      final page = await shelf.page(sources: []);
      String edition(String title) =>
          page.editions.singleWhere((e) => e.displayFile.title == title).id;
      expect(
        page.editions.singleWhere((e) => e.displayFile.title == 'Pair').files,
        hasLength(2),
      );
      final files = await shelf.seriesSplitFiles(only);
      // In the series' order, the PDF left out.
      expect(files.keys, [edition('Pair'), edition('Solo')]);
      expect(
        [for (final f in files.values) f.keys],
        [
          [keyOf(epub)],
          [keyOf(other)],
        ],
      );
      expect(files.values.expand((f) => f.unread), isEmpty);
      // The PDF would refuse the split; the series' own files make it.
      await expectLater(
        shelf.splitSeries(only, [
          (name: 'A', files: [keyOf(epub), keyOf(pdf)]),
          (name: 'B', files: [keyOf(other)]),
        ]),
        throwsCoreError(CoreErrorKind.conflict),
      );
      final [a, b] = await shelf.splitSeries(only, [
        (name: 'A', files: files[edition('Pair')]!.keys),
        (name: 'B', files: files[edition('Solo')]!.keys),
      ]);
      expect(await positions(a), {'Pair': '4'});
      expect(await positions(b), {'Solo': '5'});
    });

    test('carries the positions shown, and keeps other series and '
        'removals', () async {
      final house = await book(
        title: 'House',
        epubSeries: [
          series('Barset', '6'),
          series('Barset', '7', source: EpubSeriesSource.calibre),
          series('Classics', '12', source: EpubSeriesSource.calibre),
        ],
      );
      final towers = await book(
        title: 'Towers',
        epubSeries: [series('Barset', '2')],
      );
      final placed = await book(title: 'Placed');
      final barset = (await seriesNamed('Barset'))!;
      final classics = (await seriesNamed('Classics'))!;
      await shelf.addToSeries(barset, [keyOf(placed)]);
      final [one, two] = await shelf.splitSeries(barset, [
        (name: 'One', files: [keyOf(house), keyOf(placed)]),
        (name: 'Two', files: [keyOf(towers)]),
      ]);
      expect((await positions(one))['House'], ['6', '7']);
      expect((await positions(one))['Placed'], '');
      // Edit series shows the position the split keeps, and the sources it
      // holds, in the series it assigned the book to.
      final houseEdition = (await shelf.page(
        sources: [],
      )).editions.singleWhere((e) => e.displayFile.title == 'House');
      final kept = await shelf.seriesEdit(
        houseEdition.id,
        shownFiles: [for (final f in houseEdition.files) f.key],
        files: [keyOf(house)],
      );
      final keptLine = kept.lines.singleWhere((l) => l.series.id == one);
      expect(keptLine.kept, isTrue);
      expect(
        keptLine.positions.map((p) => p.value),
        unorderedEquals(['6', '7']),
      );
      expect(
        kept.lines.singleWhere((l) => l.series.id == classics).kept,
        isFalse,
      );
      expect(
        kept.assertions.map((a) => (a.source, a.seriesId == one, a.kept)),
        unorderedEquals([
          (SeriesSource.epub3, true, true),
          (SeriesSource.calibre, true, true),
          (SeriesSource.calibre, false, false),
        ]),
      );
      // House's other series stands.
      expect((await positions(classics))['House'], '12');
      // A removal from a new series holds.
      await shelf.removeFromSeries(two, [keyOf(towers)]);
      expect(await positions(two), isEmpty);

      await shelf.clearSeriesSplit(one);
      expect(await positions(barset), {
        'House': ['6', '7'],
        'Towers': '2',
        'Placed': '',
      });
      expect(await seriesNamed('One'), isNull);
    });

    test('a source rejected while a split holds it keeps the split\'s '
        'position until the split is cleared', () async {
      final house = await book(
        title: 'House',
        epubSeries: [
          series('Barset', '2'),
          series('Barset', '7', source: EpubSeriesSource.calibre),
        ],
      );
      final towers = await book(
        title: 'Towers',
        epubSeries: [series('Barset', '3')],
      );
      final barset = (await seriesNamed('Barset'))!;
      final [one, _] = await shelf.splitSeries(barset, [
        (name: 'One', files: [keyOf(house)]),
        (name: 'Two', files: [keyOf(towers)]),
      ]);
      expect((await positions(one))['House'], ['2', '7']);
      await shelf.rejectAssertion(
        (await shelf.seriesAssertions([
          keyOf(house),
        ])).singleWhere((a) => a.source == SeriesSource.calibre),
      );
      expect((await positions(one))['House'], ['2', '7']);
      await shelf.clearSeriesSplit(one);
      expect(await positions(barset), {'House': '2', 'Towers': '3'});
    });

    test('is refused unless it assigns every book to one of two or more '
        'series', () async {
      final a = await book(title: 'A', epubSeries: [series('Pair', '1')]);
      final b = await book(title: 'B', epubSeries: [series('Pair', '2')]);
      final pair = (await seriesNamed('Pair'))!;
      await expectLater(
        () => shelf.splitSeries(pair, [
          (name: 'All', files: [keyOf(a), keyOf(b)]),
        ]),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      await expectLater(
        () => shelf.splitSeries(pair, [
          (name: 'X', files: [keyOf(a)]),
          (name: 'Y', files: [keyOf(a)]),
        ]),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      final c = await book(title: 'C', epubSeries: [series('Pair', '3')]);
      await shelf.page(sources: []);
      await expectLater(
        shelf.splitSeries(pair, [
          (name: 'X', files: [keyOf(a)]),
          (name: 'Y', files: [keyOf(b)]),
        ]),
        throwsCoreError(CoreErrorKind.conflict),
      );
      await expectLater(
        shelf.splitSeries(pair, [
          (name: 'X', files: [keyOf(a)]),
          (name: 'Y', files: [keyOf(b), keyOf(c)]),
        ]),
        completes,
      );
      await expectLater(
        shelf.clearSeriesSplit(pair),
        throwsCoreError(CoreErrorKind.notFound),
      );
    });

    test('a split result is no grouping to ungroup, and clears through '
        'the series its books were merged into', () async {
      final xs = [
        for (final n in ['1', '2'])
          await book(title: 'X$n', epubSeries: [series('Ex', n)]),
      ];
      final ys = [
        for (final n in ['1', '2', '3'])
          await book(title: 'Y$n', epubSeries: [series('Why', n)]),
      ];
      final [x1, _] = await shelf.splitSeries((await seriesNamed('Ex'))!, [
        (name: 'X one', files: [keyOf(xs[0])]),
        (name: 'X two', files: [keyOf(xs[1])]),
      ]);
      final why = (await seriesNamed('Why'))!;
      final [y1, _] = await shelf.splitSeries(why, [
        (name: 'Y one', files: [keyOf(ys[0]), keyOf(ys[2])]),
        (name: 'Y two', files: [keyOf(ys[1])]),
      ]);
      final page = await shelf.page(sources: []);
      String edition(String title) =>
          page.editions.singleWhere((e) => e.displayFile.title == title).id;
      final summary = (await shelf.seriesOf(edition('Y1')))!;
      expect((summary.split, summary.accepted), (true, false));
      final card = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.where((s) => s.id == y1).single;
      expect((card.split, card.accepted), (true, false));
      await expectLater(
        shelf.ungroupSeries(y1),
        throwsCoreError(CoreErrorKind.conflict),
      );
      await shelf.aliasSeries(x1, y1);
      expect((await shelf.seriesOf(edition('X1')))!.id, y1);
      await shelf.clearSeriesSplit(y1);
      expect(await positions(why), {'Y1': '1', 'Y2': '2', 'Y3': '3'});
      // The split of Ex stands, its book where the merge put it.
      expect((await shelf.seriesOf(edition('X1')))!.id, y1);
    });

    test('assignments follow merges of their series', () async {
      final [a, b] = [
        for (final n in ['1', '2'])
          await book(title: 'A$n', epubSeries: [series('Pair', n)]),
      ];
      await book(title: 'M', epubSeries: [series('Middle', '1')]);
      await book(title: 'E', epubSeries: [series('End', '1')]);
      final [left, _] = await shelf.splitSeries((await seriesNamed('Pair'))!, [
        (name: 'Left', files: [keyOf(a)]),
        (name: 'Right', files: [keyOf(b)]),
      ]);
      final middle = (await seriesNamed('Middle'))!;
      final end = (await seriesNamed('End'))!;
      await shelf.aliasSeries(left, middle);
      await shelf.aliasSeries(middle, end);
      expect((await positions(end)).keys, unorderedEquals(['A1', 'M', 'E']));
      // The split is found and cleared through where its book is now.
      final page = await shelf.page(sources: []);
      final a1 = page.editions.singleWhere((e) => e.displayFile.title == 'A1');
      expect((await shelf.seriesOf(a1.id))!.split, isTrue);
      await shelf.clearSeriesSplit(end);
      expect((await shelf.seriesOf(a1.id))!.name, 'Pair');
    });

    test('keeps a placed book\'s position when it is removed and placed '
        'back', () async {
      final [a, b] = [
        for (final n in ['7', '8'])
          await book(title: 'A$n', epubSeries: [series('Pair', n)]),
      ];
      final [left, _] = await shelf.splitSeries((await seriesNamed('Pair'))!, [
        (name: 'Left', files: [keyOf(a)]),
        (name: 'Right', files: [keyOf(b)]),
      ]);
      await shelf.removeFromSeries(left, [keyOf(a)]);
      await shelf.addToSeries(left, [keyOf(a)]);
      expect(await positions(left), {'A7': '7'});
    });

    test('keeps the units of a manga series on each side', () async {
      final volume = await book(
        title: 'Moon v1',
        format: 'cbz',
        comicSeries: 'Moon',
        volume: '1',
        manga: true,
      );
      final chapter = await book(
        title: 'Moon 12',
        format: 'cbz',
        comicSeries: 'Moon',
        comicNumber: '12',
      );
      final [_, chapters] = await shelf.splitSeries(
        (await seriesNamed('Moon'))!,
        [
          (name: 'Volumes', files: [keyOf(volume)]),
          (name: 'Chapters', files: [keyOf(chapter)]),
        ],
      );
      final page = await shelf.page(sources: [], seriesId: chapters);
      expect(page.chapterUnits[page.editions.single.id], SeriesUnit.chapter);
    });

    test('needs each book\'s content', () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      const entry = LocationEntry(
        key: 'id:Moon',
        name: 'Moon 2.cbz',
        isDirectory: false,
        size: 30,
        revision: 'r1',
      );
      await locations.scan('drive', generation, [entry]);
      await locations.savePreview(
        'drive',
        generation,
        entry,
        const BookMetadata(
          title: 'Moon 2',
          author: 'Ada Lee',
          publication: PublicationMetadata(
            contributors: ['Ada Lee'],
            comicSeries: 'Moon',
            comicNumber: '2',
            comicInspected: true,
          ),
        ),
      );
      final local = await book(
        title: 'Moon 1',
        format: 'cbz',
        comicSeries: 'Moon',
        comicNumber: '1',
      );
      final page = await shelf.page(sourceLocations: ['drive']);
      final drive = seriesFilesOf(
        page.editions.singleWhere((e) => e.displayFile.title == 'Moon 2'),
        page.listings,
      );
      expect(drive.keys.single, startsWith('source:'));
      final moon = (await shelf.seriesChoices()).single.id;
      expect(
        (await shelf.page(
          sourceLocations: ['drive'],
          seriesId: moon,
        )).editions.length,
        2,
      );
      await expectLater(
        shelf.splitSeries(
          moon,
          [
            (name: 'One', files: [keyOf(local)]),
            (name: 'Two', files: drive.keys),
          ],
          sourceLocations: ['drive'],
        ),
        throwsCoreError(CoreErrorKind.conflict),
      );
    });
  });

  test('each shelf of a manga series names its own gaps', () async {
    Future<void> comic(
      String series, {
      String? number,
      String? volume,
      bool? manga = true,
    }) => book(
      title: '$series ${volume ?? number}',
      format: 'cbz',
      edition: null,
      comicSeries: series,
      comicNumber: number,
      volume: volume,
      manga: manga,
    );
    // Chapters alone: 7.5 neither makes nor closes a gap, and nothing is
    // named before the first or after the last.
    for (final n in ['2', '3', '6', '7.5', '10', '11']) {
      await comic('Sun', number: n);
    }
    // Volumes and chapters: the volumes name their gaps, the chapters none.
    for (final v in ['1', '4']) {
      await comic('Moon', volume: v);
    }
    for (final n in ['1', '9']) {
      await comic('Moon', number: n);
    }
    for (final n in ['1', '3', '2.0']) {
      await book(
        title: 'Moon book $n',
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'Moon',
            position: n,
            identifier: null,
          ),
        ],
      );
    }
    // Every other chapter missing: eight ranges named, all ten counted.
    for (var n = 1; n <= 21; n += 2) {
      await comic('Star', number: '$n');
    }
    // An ordinary series names none.
    for (final n in ['1', '5']) {
      await comic('Field', number: n, manga: null);
    }
    final ids = {
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.name: s.id,
    };
    Future<Map<SeriesUnit, (String, int, bool)>> gaps(
      String name, {
      int offset = 0,
    }) async => {
      for (final MapEntry(:key, :value) in (await shelf.page(
        sources: [],
        seriesId: ids[name],
        offset: offset,
        limit: 3,
      )).seriesGaps.entries)
        key: (
          value.ranges.map((r) => '${r.$1}-${r.$2}').join(' '),
          value.missing.toInt(),
          value.truncated,
        ),
    };

    expect(await gaps('Sun'), {SeriesUnit.chapter: ('4-5 7-9', 5, false)});
    expect(await gaps('Moon'), {
      SeriesUnit.volume: ('2-3', 2, false),
      SeriesUnit.book: ('2-2', 1, false),
    });
    // Mixed conventions change sorting, not the known whole positions.
    for (final (source, raw) in [
      (EpubSeriesSource.epub3, '1.10'),
      (EpubSeriesSource.calibre, '1.5'),
    ]) {
      await book(
        title: 'Moon $source $raw',
        epubSeries: [
          (source: source, name: 'Moon', position: raw, identifier: null),
        ],
      );
    }
    expect(
      (await shelf.page(
        sources: [],
        seriesId: ids['Moon'],
      )).activeSeries!.orderUnresolved,
      isTrue,
    );
    expect(await gaps('Moon'), {
      SeriesUnit.volume: ('2-3', 2, false),
      SeriesUnit.book: ('2-2', 1, false),
    });
    expect(await gaps('Star'), {
      SeriesUnit.chapter: (
        [for (var n = 2; n <= 16; n += 2) '$n-$n'].join(' '),
        10,
        true,
      ),
    });
    expect(await gaps('Field'), isEmpty);
    // Named once, on the series' first page.
    expect(await gaps('Sun', offset: 3), isEmpty);

    // A volume without a whole number still keeps chapter gaps unnamed.
    await comic('Comet', volume: 'Annual');
    for (final n in ['1', '3']) {
      await comic('Comet', number: n);
    }
    // Positions are read exactly, at any size, and never rounded.
    for (final n in ['01', '2.0000000000000001', '3']) {
      await comic('Exact', number: n);
    }
    for (final n in ['999999999', '1000000001']) {
      await comic('Large', number: n);
    }
    final more = {
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.name: s.id,
    };
    ids.addAll(more);
    expect(await gaps('Comet'), isEmpty);
    expect(await gaps('Exact'), {SeriesUnit.chapter: ('2-2', 1, false)});
    expect(await gaps('Large'), {
      SeriesUnit.chapter: ('1000000000-1000000000', 1, false),
    });

    // Every spelling of zero is the same number.
    final zeros = ['0', '0.00', '.0', '+.00', '-0.0'];
    for (final (i, zero) in zeros.indexed) {
      for (final n in [zero, '2']) {
        await comic('Zero $i', number: n);
      }
    }
    // A search narrows what is shown, not what is in the library: chapters
    // 1 and 3 match, 2 does not, and no gap is named.
    for (final (n, word) in [('1', 'tide'), ('2', 'calm'), ('3', 'tide')]) {
      await book(
        title: 'Filter $word $n',
        format: 'cbz',
        edition: null,
        comicSeries: 'Filter',
        comicNumber: n,
        manga: true,
      );
    }
    ids.addAll({
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.name: s.id,
    });
    for (var i = 0; i < zeros.length; i++) {
      expect(await gaps('Zero $i'), {
        SeriesUnit.chapter: ('1-1', 1, false),
      }, reason: zeros[i]);
    }
    final searched = await shelf.page(
      sources: [],
      seriesId: ids['Filter'],
      query: 'tide',
    );
    expect(searched.editions, hasLength(2));
    expect(searched.seriesGaps, isEmpty);
  });

  group('ComicInfo series and their corrections', () {
    // Each Volume a run until a file says Manga yes, which sayManga marks.
    Future<Book> comic(
      String title, {
      String? number,
      String? volume,
      String author = 'Ada Lee',
      String series = 'Star',
    }) => book(
      title: title,
      author: author.isEmpty ? 'Display only' : author,
      embedded: author.isNotEmpty,
      format: 'cbz',
      edition: null,
      comicSeries: series,
      comicNumber: number,
      volume: volume,
    );

    Future<void> sayManga(List<Book> books) => t.execute(
      '''UPDATE books SET publication_metadata = json_set(publication_metadata,
          '\$.comic_manga', json('true'))
        WHERE id IN (SELECT value FROM json_each(?))''',
      [
        jsonEncode([for (final b in books) b.id]),
      ],
    );
    Future<Map<String, int>> cards() async => {
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.name: s.memberCount,
    };
    Future<List<int>> counts() async => [
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.memberCount,
    ]..sort((a, b) => b - a);
    Future<String> seriesId(String name) async => (await shelf.page(
      sources: [],
      groupSeries: true,
    )).series.values.singleWhere((s) => s.name == name).id;
    Future<String> editionOf(Book b) async =>
        (await shelf.find(bookId: b.id, sourceLocations: const []))!.id;

    test('an uncorrected series follows the new reading', () async {
      final volumes = [
        await comic('Star v1', volume: '1'),
        await comic('Star v2', volume: '2'),
      ];
      await comic('Star 1', number: '1');
      await comic('Star 2', number: '2');
      await comic('Star 3', number: '3', volume: '9');
      expect(await cards(), {'Star': 2});
      await sayManga(volumes);
      // Volume 9 without Manga stays a run of one book, so no card.
      expect(await cards(), {'Star': 4});
    });

    test('an Annual series stays apart from its base series', () async {
      for (final n in ['1', '2']) {
        await comic('Star $n', number: n);
        await comic('Star Annual $n', number: n, series: 'Star Annual');
      }
      expect(await cards(), {'Star': 2, 'Star Annual': 2});
    });

    test('a second split records only the sources the first left '
        'counting', () async {
      final b = await book(
        title: 'B',
        format: 'cbz',
        edition: null,
        comicSeries: 'Star',
        volume: '3',
        manga: false,
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'Star',
            position: '7',
            identifier: null,
          ),
        ],
      );
      final c = await comic('C', volume: '3');
      final d = await comic('D', volume: '4');
      String key(Book book) => contentEditionKey(book.contentHash);
      final run3 = (await shelf.seriesOf(await editionOf(c)))!.id;
      final [first, _] = await shelf.splitSeries(run3, [
        (name: 'Bee', files: [key(b)]),
        (name: 'See', files: [key(c)]),
      ]);
      final offer = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.singleWhere((o) => o.mergesRuns);
      await shelf.treatAsOneSeries(offer.id);
      final merged = (await shelf.seriesOf(await editionOf(d)))!.id;
      await shelf.splitSeries(merged, [
        (name: 'Seven', files: [key(b)]),
        (name: 'Four', files: [key(d)]),
      ]);
      final sources = await t.select(
        '''SELECT sources FROM series_split_members x
        JOIN series_split_results r ON r.series_id = x.series_id
        WHERE x.file_key = ? AND r.split_id != (
          SELECT split_id FROM series_split_results WHERE series_id = ?)''',
        [key(b), first],
      );
      expect([for (final r in sources) r['sources']], ['["epub3"]']);
      await shelf.clearSeriesSplit(first);
      await shelf.useSourceMetadata(merged);
      expect(
        (await shelf.page(
          sources: [],
          seriesId: run3,
        )).editions.map((e) => e.displayFile.title),
        unorderedEquals(['B', 'C']),
      );
    });

    test('a split keeps out only a source that still counted', () async {
      Future<Book> both(String title, String volume) =>
          book(
            title: title,
            format: 'cbz',
            edition: null,
            comicSeries: 'Star',
            volume: volume,
            epubSeries: [
              (
                source: EpubSeriesSource.epub3,
                name: 'Star',
                position: '7',
                identifier: null,
              ),
            ],
          );
      final three = await both('Star v3', '3');
      final four = await comic('Star v4', volume: '4');
      final four2 = await comic('Star v4 b', volume: '4');
      final three2 = await comic('Star v3 b', volume: '3');
      final other = await book(
        title: 'Other',
        epubSeries: [
          (
            source: EpubSeriesSource.epub3,
            name: 'Star',
            position: '8',
            identifier: null,
          ),
        ],
      );
      String key(Book b) => contentEditionKey(b.contentHash);
      final run3 = (await shelf.seriesOf(await editionOf(three2)))!.id;
      final offer = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.singleWhere((c) => c.mergesRuns);
      await shelf.treatAsOneSeries(offer.id);
      final merged = (await shelf.seriesOf(await editionOf(four)))!.id;
      final comicInfo = (await shelf.seriesAssertions([
        key(three),
      ])).singleWhere((a) => a.source == SeriesSource.comicinfo);
      await shelf.rejectAssertion(comicInfo);
      final runless = (await shelf.seriesOf(await editionOf(other)))!.id;
      final members = (await shelf.page(
        sources: [],
        seriesId: runless,
      )).editions.map((e) => e.displayFile.title).toSet();
      expect(members, containsAll(['Star v3', 'Other']));
      final rest = [
        for (final b in [four, four2, three2])
          if (members.contains(b.title)) key(b),
      ];
      await shelf.splitSeries(runless, [
        (name: 'Seven', files: [key(three)]),
        (name: 'Rest', files: [key(other), ...rest]),
      ]);
      await shelf.useSourceMetadata(merged);
      await shelf.restoreAssertion(comicInfo);
      expect(
        (await shelf.page(
          sources: [],
          seriesId: run3,
        )).editions.map((e) => e.displayFile.title),
        containsAll(['Star v3']),
      );
    });

    test(
      'a split keeps out only the source that made a book a member',
      () async {
        final both = await book(
          title: 'Both',
          format: 'cbz',
          edition: null,
          comicSeries: 'Star',
          volume: '3',
          manga: false,
          epubSeries: [
            (
              source: EpubSeriesSource.calibre,
              name: 'Star',
              position: '7',
              identifier: null,
            ),
          ],
        );
        final other = await book(
          title: 'Other',
          epubSeries: [
            (
              source: EpubSeriesSource.calibre,
              name: 'Star',
              position: '8',
              identifier: null,
            ),
          ],
        );
        final edition = (await shelf.page(
          sources: [],
        )).editions.singleWhere((e) => e.displayFile.title == 'Both').id;
        await shelf.seriesChoices();
        final before = await t.select(
          'SELECT DISTINCT series_id FROM series_chapters WHERE edition_id = ?',
          [edition],
        );
        expect(before, hasLength(2));
        final runless =
            (await t.select(
                  '''SELECT series_id FROM series_chapters WHERE edition_id = ?
        AND series_id IN (SELECT series_id FROM series_chapters c
          JOIN edition_pages p ON p.id = c.edition_id WHERE p.id != ?)''',
                  [edition, edition],
                )).single['series_id']
                as String;
        final run3 = [
          for (final r in before)
            if (r['series_id'] != runless) r['series_id'] as String,
        ].single;
        await shelf.splitSeries(runless, [
          (name: 'Seven', files: [contentEditionKey(both.contentHash)]),
          (name: 'Eight', files: [contentEditionKey(other.contentHash)]),
        ]);
        expect(
          (await shelf.page(
            sources: [],
            seriesId: run3,
          )).editions.map((e) => e.displayFile.title),
          ['Both'],
        );
      },
    );

    test('books a split set apart stay apart when Volume is read '
        'again', () async {
      final [a, b] = [
        await comic('Star v3', volume: '3'),
        await comic('Star v3 b', volume: '3'),
      ];
      String key(Book book) => contentEditionKey(book.contentHash);
      final run3 = (await shelf.seriesOf(await editionOf(a)))!.id;
      final [left, right] = await shelf.splitSeries(run3, [
        (name: 'Left', files: [key(a)]),
        (name: 'Right', files: [key(b)]),
      ]);
      await sayManga([a, b]);
      expect((await shelf.seriesOf(await editionOf(a)))?.id, left);
      expect((await shelf.seriesOf(await editionOf(b)))?.id, right);
    });

    test('a book the reader placed returns to its run', () async {
      final volume = await book(
        title: 'Star v3',
        format: 'cbz',
        edition: null,
        comicSeries: 'Star',
        volume: '3',
        manga: false,
      );
      final chapter = await comic('Star 1', number: '1');
      String key(Book book) => contentEditionKey(book.contentHash);
      final run3 = (await shelf.seriesOf(await editionOf(volume)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      await shelf.addToSeries(runless, [key(volume)]);
      await shelf.splitSeries(runless, [
        (name: 'Volumes', files: [key(volume)]),
        (name: 'Chapters', files: [key(chapter)]),
      ]);
      // The placement is set aside, so its ComicInfo places it again.
      final page = await shelf.page(sources: [], seriesId: run3);
      expect(page.editions.map((e) => e.displayFile.title), ['Star v3']);
    });

    test('Treat as one series merges the runs of one name, later files join, '
        'and Use source metadata separates them', () async {
      await comic('Star v1', volume: '1');
      await comic('Star v1 b', volume: '1');
      await comic('Star v2', volume: '2');
      await comic('Star v2 b', volume: '2');
      await comic('Star 1', number: '1');
      await comic('Star 2', number: '2');
      // Another creator's namesake is a separate offer.
      await comic('Other v1', volume: '1', author: 'Bo Tan');
      await comic('Other v2', volume: '2', author: 'Bo Tan');
      expect(await counts(), [2, 2, 2]);
      final offered = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.where((c) => c.mergesRuns).toList();
      expect(offered.map((c) => (c.name, c.runCount, c.bookCount)), [
        ('Star', 3, 6),
        ('Star', 2, 2),
      ]);
      await shelf.treatAsOneSeries(offered.first.id);
      // Only an offer as it stands is taken.
      await expectLater(
        shelf.treatAsOneSeries(offered.first.id),
        throwsA(isA<CoreException>()),
      );
      var page = await shelf.page(sources: [], groupSeries: true);
      expect(
        page.seriesCandidates.where((c) => c.mergesRuns).map((c) => c.id),
        [offered.last.id],
      );
      final merged = page.series.values.single;
      expect(
        (merged.name, merged.memberCount, merged.runsMerged),
        ('Star', 6, true),
      );
      // Volume is read as the collected volume in the merged series.
      page = await shelf.page(sources: [], seriesId: merged.id);
      expect(
        [for (final e in page.editions) page.chapterUnits[e.id]],
        [
          SeriesUnit.volume,
          SeriesUnit.volume,
          SeriesUnit.volume,
          SeriesUnit.volume,
          SeriesUnit.chapter,
          SeriesUnit.chapter,
        ],
      );
      // A later file of another Volume joins without asking.
      final later = await comic('Star v3', volume: '3');
      expect(await counts(), [7]);
      expect((await shelf.seriesOf(await editionOf(later)))?.id, merged.id);
      // A rescan derives every series table again and keeps the merge.
      await t.execute('UPDATE series_evidence_pending SET pending = 1');
      await t.execute('UPDATE series_generation SET value = -1');
      await t.execute('UPDATE edition_page_state SET dirty = 1');
      expect(await counts(), [7]);
      final rescanned = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.single;
      expect((rescanned.id, rescanned.runsMerged), (merged.id, true));
      await shelf.useSourceMetadata(merged.id);
      expect(await counts(), [2, 2, 2]);
      expect(
        (await shelf.page(
          sources: [],
          groupSeries: true,
        )).seriesCandidates.where((c) => c.mergesRuns).map((c) => c.runCount),
        [4, 2],
      );
    });

    test('a later file with a series identifier stays out of Treat as one '
        'series', () async {
      await comic('Star v1', volume: '1');
      await comic('Star v2', volume: '2');
      await shelf.treatAsOneSeries(
        (await shelf.page(
          sources: [],
          groupSeries: true,
        )).seriesCandidates.singleWhere((c) => c.mergesRuns).id,
      );
      final merged = await seriesId('Star');
      EpubSeriesAssertion star(String? identifier) => (
        source: EpubSeriesSource.epub3,
        name: 'Star',
        position: '3',
        identifier: identifier,
      );
      // The same name and creator: one without an identifier joins, which
      // shows the other stays out only because of its identifier.
      final plain = await book(title: 'Star 3', epubSeries: [star(null)]);
      final named = await book(
        title: 'Star 3 b',
        epubSeries: [star('urn:series:star')],
      );
      expect((await shelf.seriesOf(await editionOf(plain)))?.id, merged);
      expect((await shelf.seriesOf(await editionOf(named)))?.id, isNot(merged));
      expect(await cards(), {'Star': 3});
    });

    test('Treat as one series also groups a creator-less name', () async {
      await comic('Star v1', volume: '1', author: '');
      await comic('Star v2', volume: '2', author: '');
      await comic('Star 1', number: '1', author: '');
      final runs = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.singleWhere((c) => c.mergesRuns);
      expect(runs.runCount, 3);
      await shelf.treatAsOneSeries(runs.id);
      expect(await counts(), [3]);
      await shelf.useSourceMetadata(await seriesId('Star'));
      // Undoing it ungroups what the same tap grouped.
      expect(await counts(), isEmpty);
    });

    test('a removal outlasts Treat as one series and its undo', () async {
      final removed = await comic('Star v1', volume: '1');
      await comic('Star v1 b', volume: '1');
      await comic('Star v2', volume: '2');
      await comic('Star 1', number: '1');
      await shelf.treatAsOneSeries(
        (await shelf.page(
          sources: [],
          groupSeries: true,
        )).seriesCandidates.singleWhere((c) => c.mergesRuns).id,
      );
      final merged = await seriesId('Star');
      await shelf.removeFromSeries(
        merged,
        (await shelf.seriesFiles([
          await editionOf(removed),
        ], sources: [])).values.single.keys,
      );
      expect(await counts(), [3]);
      await shelf.useSourceMetadata(merged);
      // The assertion it suppressed names run 1 now, and stays suppressed.
      expect(await shelf.seriesOf(await editionOf(removed)), isNull);
    });

    test('a removal keeps out only the files it names, also on a fresh '
        'connection', () async {
      final a = await comic('Star 1', number: '1');
      final b = await comic('Star 1 copy', number: '1');
      await comic('Star 2', number: '2');
      if (await editionOf(a) != await editionOf(b)) {
        await shelf.group(await editionOf(b), await editionOf(a), sources: []);
      }
      final star = await seriesId('Star');
      // Another connection, whose shelf is already current, removes file A.
      final other = await Store.open(t.store.path);
      addTearDown(other.close);
      await LibraryEditions(
        other,
      ).removeFromSeries(star, [contentEditionKey(a.contentHash)]);
      // File B still places the card in the series.
      expect((await shelf.seriesOf(await editionOf(a)))?.id, star);
    });

    test('runs merged by hand keep their reading through a later merge, and '
        'Use source metadata undoes only the reading', () async {
      final first = [
        await comic('Star v1', volume: '1'),
        await comic('Star v1 b', volume: '1'),
      ];
      final second = [
        await comic('Star v2', volume: '2'),
        await comic('Star v2 b', volume: '2'),
      ];
      final run1 = (await shelf.seriesOf(await editionOf(first[0])))!.id;
      final run2 = (await shelf.seriesOf(await editionOf(second[0])))!.id;
      await shelf.aliasSeries(run2, run1);
      final named = await shelf.createSeries('Mine', [
        contentEditionKey((await book(title: 'Other')).contentHash),
      ]);
      await shelf.aliasSeries(run1, named);
      Future<Set<SeriesUnit?>> units() async {
        final page = await shelf.page(sources: [], seriesId: named);
        return {for (final e in page.editions) page.chapterUnits[e.id]};
      }

      expect(await units(), containsAll([SeriesUnit.volume]));
      final summary = (await shelf.seriesOf(await editionOf(first[0])))!;
      expect(summary.runsMerged, isTrue);
      await shelf.useSourceMetadata(named);
      expect(await units(), isNot(contains(SeriesUnit.volume)));
      // An unrelated merge into the series leaves the undone reading undone.
      await comic('Comet 1', series: 'Comet', number: '1');
      await comic('Comet 2', series: 'Comet', number: '2');
      await shelf.aliasSeries(await seriesId('Comet'), named);
      expect(await units(), isNot(contains(SeriesUnit.volume)));
      // The merges themselves stand.
      expect(
        (await shelf.page(sources: [], seriesId: named)).editions,
        hasLength(7),
      );
    });

    test('a placed file leaves the other files of its card on offer', () async {
      final bo = await comic('Bo v1', volume: '1', author: 'Bo Tan');
      await comic('Bo v2', volume: '2', author: 'Bo Tan');
      final loose = await book(title: 'Bo v1', format: 'cbz', edition: null);
      if (await editionOf(loose) != await editionOf(bo)) {
        await shelf.group(
          await editionOf(loose),
          await editionOf(bo),
          sources: [],
        );
      }
      final elsewhere = await shelf.createSeries('Elsewhere', [
        contentEditionKey((await book(title: 'Else')).contentHash),
      ]);
      await shelf.addToSeries(elsewhere, [
        contentEditionKey(loose.contentHash),
      ]);
      final offers = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).seriesCandidates.where((c) => c.mergesRuns);
      expect(offers.map((c) => c.runCount), [2]);
      // An offer whose books changed since the shelf was built waits.
      await t.execute('UPDATE edition_page_state SET dirty = 1');
      await expectLater(
        shelf.treatAsOneSeries(offers.single.id),
        throwsA(isA<CoreException>()),
      );
    });

    test('Treat as one series merged into another stays undoable', () async {
      await comic('Star v1', volume: '1');
      await comic('Star v1 b', volume: '1');
      await comic('Star v2', volume: '2');
      await comic('Star 1', number: '1');
      await shelf.treatAsOneSeries(
        (await shelf.page(
          sources: [],
          groupSeries: true,
        )).seriesCandidates.singleWhere((c) => c.mergesRuns).id,
      );
      final mine = await shelf.createSeries('Mine', [
        contentEditionKey((await book(title: 'Other')).contentHash),
      ]);
      await shelf.aliasSeries(await seriesId('Star'), mine);
      final merged = (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values.single;
      expect((merged.id, merged.runsMerged), (mine, true));
      await shelf.useSourceMetadata(mine);
      expect(await counts(), [2, 2]);
    });

    test('a removed file counts toward no offer', () async {
      final sole = await comic('Star v1', volume: '1');
      await comic('Star v2', volume: '2');
      await comic('Star v2 b', volume: '2');
      Future<List<int>> offers() async => [
        for (final c in (await shelf.page(
          sources: [],
          groupSeries: true,
        )).seriesCandidates)
          if (c.mergesRuns) c.runCount,
      ];
      expect(await offers(), [2]);
      await shelf.removeFromSeries(
        (await shelf.seriesOf(await editionOf(sole)))!.id,
        [contentEditionKey(sole.contentHash)],
      );
      expect(await offers(), isEmpty);
    });

    test('a run the reader renamed keeps its name and its other volume when '
        'one volume says Manga yes', () async {
      final [a, b] = [
        await comic('Star v1', volume: '1'),
        await comic('Star v1 b', volume: '1'),
      ];
      final chapter = await comic('Star 1', number: '1');
      await comic('Star 2', number: '2');
      final run = (await shelf.seriesOf(await editionOf(a)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      await shelf.renameSeries(await shelf.seriesNaming(run), 'North');
      await sayManga([a]);
      final moved = (await shelf.seriesOf(await editionOf(a)))!;
      final kept = (await shelf.seriesOf(await editionOf(b)))!;
      expect((moved.id, moved.name), (runless, 'Star'));
      expect((kept.id, kept.name, kept.named), (run, 'North', true));
    });

    test('a run merged by hand with its name\'s chapters keeps a volume '
        'that says Manga yes', () async {
      final volume = await comic('Star v1', volume: '1');
      await comic('Star v1 b', volume: '1');
      final chapter = await comic('Star 1', number: '1');
      final run = (await shelf.seriesOf(await editionOf(volume)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      expect(run, isNot(runless));
      // The chapters join the run, not the other way round, so the volume's
      // new reading names an identity the merged series holds by alias.
      await shelf.aliasSeries(runless, run);
      await sayManga([volume]);
      final key = contentEditionKey(volume.contentHash);
      expect((await shelf.seriesAssertions([key])).single.identity, runless);
      expect((await shelf.seriesOf(await editionOf(volume)))?.id, run);
      expect((await shelf.seriesOf(await editionOf(chapter)))?.id, run);
      expect(await cards(), {'Star': 3});
    });

    test('a later file naming a split run stays unresolved, and joins the '
        'runless series once it says Manga yes', () async {
      final [a, b] = [
        await comic('Star v3', volume: '3'),
        await comic('Star v3 b', volume: '3'),
      ];
      final chapter = await comic('Star 1', number: '1');
      String key(Book book) => contentEditionKey(book.contentHash);
      final run3 = (await shelf.seriesOf(await editionOf(a)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      await shelf.splitSeries(run3, [
        (name: 'Left', files: [key(a)]),
        (name: 'Right', files: [key(b)]),
      ]);
      final later = await comic('Star v3 c', volume: '3');
      expect(await shelf.seriesOf(await editionOf(later)), isNull);
      // Read as a collected volume it names the runless series, which the
      // split did not hold.
      await sayManga([later]);
      expect((await shelf.seriesOf(await editionOf(later)))?.id, runless);
    });

    test('a split book another assertion places elsewhere stays there '
        'through Manga yes and after the split is cleared', () async {
      String key(Book book) => contentEditionKey(book.contentHash);
      final both = await book(
        title: 'Star v3',
        format: 'cbz',
        edition: null,
        comicSeries: 'Star',
        volume: '3',
        epubSeries: [
          (
            source: EpubSeriesSource.calibre,
            name: 'Moon',
            position: '4',
            identifier: null,
          ),
        ],
      );
      final other = await comic('Star v3 b', volume: '3');
      await comic('Moon 1', series: 'Moon', number: '1');
      final run3 = (await shelf.seriesOf(await editionOf(other)))!.id;
      final moon = await seriesId('Moon');
      Future<List<String>> titles(String series) async => [
        for (final e in (await shelf.page(
          sources: [],
          seriesId: series,
        )).editions)
          e.displayFile.title,
      ];
      expect(await titles(moon), containsAll(['Star v3', 'Moon 1']));
      final [left, _] = await shelf.splitSeries(run3, [
        (name: 'Left', files: [key(both)]),
        (name: 'Right', files: [key(other)]),
      ]);
      expect(await titles(left), ['Star v3']);
      expect(await titles(moon), contains('Star v3'));
      await sayManga([both, other]);
      expect(await titles(moon), contains('Star v3'));
      await shelf.clearSeriesSplit(left);
      expect(await titles(moon), contains('Star v3'));
    });

    test('files of one series that come to name two identities form two '
        'series', () async {
      final [a, b] = [
        await comic('Star v3', volume: '3'),
        await comic('Star v3 b', volume: '3'),
      ];
      final chapter = await comic('Star 1', number: '1');
      final run3 = (await shelf.seriesOf(await editionOf(a)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      expect(run3, isNot(runless));
      expect((await shelf.seriesOf(await editionOf(b)))?.id, run3);
      await sayManga([a]);
      expect((await shelf.seriesOf(await editionOf(a)))?.id, runless);
      expect((await shelf.seriesOf(await editionOf(b)))?.id, run3);
      Future<Set<String>> titles(String series) async => {
        for (final e in (await shelf.page(
          sources: [],
          seriesId: series,
        )).editions)
          e.displayFile.title,
      };
      expect(await titles(run3), {'Star v3 b'});
      expect(await titles(runless), {'Star v3', 'Star 1'});
    });

    test('a book removed from its run and placed in the series its '
        'assertion names once it says Manga yes stays placed', () async {
      String key(Book book) => contentEditionKey(book.contentHash);
      final volume = await comic('Star v3', volume: '3');
      await comic('Star v3 b', volume: '3');
      final chapter = await comic('Star 1', number: '1');
      final run3 = (await shelf.seriesOf(await editionOf(volume)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      await shelf.removeFromSeries(run3, [key(volume)]);
      expect(await shelf.seriesOf(await editionOf(volume)), isNull);
      await shelf.addToSeries(runless, [key(volume)]);
      expect((await shelf.seriesOf(await editionOf(volume)))?.id, runless);
      await sayManga([volume]);
      expect((await shelf.seriesOf(await editionOf(volume)))?.id, runless);
      await t.execute('UPDATE edition_page_state SET dirty = 1');
      expect((await shelf.seriesOf(await editionOf(volume)))?.id, runless);
      // The placement, not the ComicInfo assertion, keeps it there.
      await shelf.rejectAssertion(
        (await shelf.seriesAssertions([key(volume)])).single,
      );
      expect((await shelf.seriesOf(await editionOf(volume)))?.id, runless);
      expect(
        (await shelf.page(
          sources: [],
          seriesId: run3,
        )).editions.map((e) => e.displayFile.title),
        ['Star v3 b'],
      );
    });

    test('a removal from the series one source names keeps ComicInfo\'s '
        'run, and removing again changes nothing', () async {
      String key(Book b) => contentEditionKey(b.contentHash);
      // ComicInfo names run 3 of Star, calibre runless Star.
      final both = await book(
        title: 'Star v3',
        format: 'cbz',
        edition: null,
        comicSeries: 'Star',
        volume: '3',
        manga: false,
        epubSeries: [
          (
            source: EpubSeriesSource.calibre,
            name: 'Star',
            position: '7',
            identifier: null,
          ),
        ],
      );
      final other = await comic('Star v3 b', volume: '3');
      final chapter = await comic('Star 1', number: '1');
      await comic('Star 2', number: '2');
      final run3 = (await shelf.seriesOf(await editionOf(other)))!.id;
      final runless = (await shelf.seriesOf(await editionOf(chapter)))!.id;
      Future<int> books(String series) async =>
          (await shelf.page(sources: [], seriesId: series)).editions.length;
      expect((await books(run3), await books(runless)), (2, 3));
      await shelf.removeFromSeries(runless, [key(both)]);
      expect((await books(run3), await books(runless)), (2, 2));
      // Removed from run 3 twice, the second time when it is no member:
      // once its Volume reads as collected it stays out of runless Star.
      final v = await comic('Star v3 c', volume: '3');
      await shelf.removeFromSeries(run3, [key(v)]);
      await shelf.removeFromSeries(run3, [key(v)]);
      await sayManga([v]);
      expect(await shelf.seriesOf(await editionOf(v)), isNull);
    });

    group('a removal on a book whose ComicInfo and calibre differ', () {
      String key(Book b) => contentEditionKey(b.contentHash);
      Future<Book> both(String other) =>
          book(
            title: 'Both',
            format: 'cbz',
            edition: null,
            comicSeries: 'Star',
            volume: '3',
            epubSeries: [
              (
                source: EpubSeriesSource.calibre,
                name: other,
                position: '7',
                identifier: null,
              ),
            ],
          );
      Future<List<String>> titles(String series) async => [
        for (final e in (await shelf.page(
          sources: [],
          seriesId: series,
        )).editions)
          e.displayFile.title,
      ]..sort();

      test('records no ComicInfo a split keeps out', () async {
        final b = await both('Star');
        final three = await comic('Three', volume: '3');
        await comic('Four', volume: '4');
        final run3 = (await shelf.seriesOf(await editionOf(three)))!.id;
        final [left, _] = await shelf.splitSeries(run3, [
          (name: 'Left', files: [key(b)]),
          (name: 'Right', files: [key(three)]),
        ]);
        await shelf.treatAsOneSeries(
          (await shelf.page(
            sources: [],
            groupSeries: true,
          )).seriesCandidates.singleWhere((c) => c.mergesRuns).id,
        );
        // Only calibre places Both in runless Star: the split keeps its
        // ComicInfo, which names runless Star now, out.
        final runless = await seriesId('Star');
        await shelf.removeFromSeries(runless, [key(b)]);
        await shelf.clearSeriesSplit(left);
        await shelf.useSourceMetadata(runless);
        expect(await titles(run3), ['Both', 'Three']);
      });

      test('a second removal extends the first', () async {
        final b = await both('Other');
        final three = await comic('Three', volume: '3');
        await book(
          title: 'Other 1',
          epubSeries: [
            (
              source: EpubSeriesSource.calibre,
              name: 'Other',
              position: '1',
              identifier: null,
            ),
          ],
        );
        final run3 = (await shelf.seriesOf(await editionOf(three)))!.id;
        final other = (await shelf.seriesChoices())
            .singleWhere((c) => c.name == 'Other')
            .id;
        await shelf.removeFromSeries(run3, [key(b)]);
        // Merged in, Other's calibre assertion places Both in run 3 again.
        await shelf.aliasSeries(other, run3);
        expect(await titles(run3), contains('Both'));
        await shelf.removeFromSeries(run3, [key(b)]);
        await sayManga([b]);
        // ComicInfo, suppressed by the first removal, names runless Star
        // now and stays out of it.
        expect(await shelf.seriesOf(await editionOf(b)), isNull);
      });
    });

    test('a name the reader gives a series shows until they clear it, and '
        'one given to a series merged since is refused', () async {
      final first = await comic('Star 1', number: '1');
      await comic('Star 2', number: '2');
      await comic('Comet 1', series: 'Comet', number: '1');
      await comic('Comet 2', series: 'Comet', number: '2');
      final star = (await shelf.seriesOf(await editionOf(first)))!.id;
      final naming = await shelf.seriesNaming(star);
      expect((naming.id, naming.name), (star, 'Star'));
      await shelf.renameSeries(naming, ' North ');
      final named = (await shelf.seriesOf(await editionOf(first)))!;
      expect((named.id, named.name, named.named), (star, 'North', true));
      expect(
        [for (final c in await shelf.seriesChoices(query: 'nort')) c.id],
        [star],
      );
      await shelf.clearSeriesName(star);
      final cleared = (await shelf.seriesOf(await editionOf(first)))!;
      expect((cleared.name, cleared.named), ('Star', false));
      // Merged into Comet since the reader saw it: neither is written.
      final stale = await shelf.seriesNaming(star);
      await shelf.renameSeries(stale, 'North');
      await shelf.aliasSeries(star, await seriesId('Comet'));
      await expectLater(
        shelf.renameSeries(stale, 'South'),
        throwsCoreError(CoreErrorKind.conflict),
      );
      await expectLater(
        shelf.clearSeriesName(star),
        throwsCoreError(CoreErrorKind.conflict),
      );
      expect((await shelf.seriesOf(await editionOf(first)))!.name, 'Comet');
    });

    group('with catalog series assertions (RFD 24)', () {
      // What a catalog match copies into the book: one series by name.
      Future<void> catalogSays(Book b, String series, {num? position}) =>
          t.execute(
            '''UPDATE books SET publication_metadata = json_set(
            publication_metadata, '\$.catalog_series', json(?)) WHERE id = ?''',
            [
              jsonEncode({
                'book_id': 'work-${b.id}',
                'series': [
                  {'name': series, 'position': ?position},
                ],
              }),
              b.id,
            ],
          );
      String key(Book b) => contentEditionKey(b.contentHash);
      Future<String> seriesOf(Book b) async =>
          (await shelf.seriesOf(await editionOf(b)))!.id;
      Future<Set<String>> titles(String series) async => {
        for (final e in (await shelf.page(
          sources: [],
          seriesId: series,
        )).editions)
          e.displayFile.title,
      };

      Future<Map<String, (SeriesUnit?, Object?)>> shelved(String series) async {
        final page = await shelf.page(sources: [], seriesId: series);
        return {
          for (final e in page.editions)
            e.displayFile.title: (
              page.chapterUnits[e.id],
              _position(page.chapterPositions[e.id]),
            ),
        };
      }

      test('a comic placed by hand keeps its own Number over the catalog '
          'position', () async {
        final moon = await comic('Moon 1', series: 'Moon', number: '1');
        final loose = await book(
          title: 'Loose',
          author: 'Ada Lee',
          embedded: true,
          format: 'cbz',
          edition: null,
          comicNumber: '5',
        );
        await sayManga([moon, loose]);
        final moonId = await seriesOf(moon);
        await shelf.addToSeries(moonId, [key(loose)]);
        await catalogSays(loose, 'Moon', position: 7);
        expect((await shelved(moonId))['Loose'], (SeriesUnit.chapter, '5'));
      });

      test('a catalog series counts a Manga yes file in Books beside its '
          'ComicInfo chapters', () async {
        final river = await comic('River 2', series: 'River', number: '2');
        final other = await comic('Other 1', series: 'Other', number: '1');
        await sayManga([other]);
        await catalogSays(other, 'River', position: 7);
        expect(await shelved(await seriesOf(river)), {
          'River 2': (SeriesUnit.chapter, '2'),
          'Other 1': (SeriesUnit.book, '7'),
        });
      });

      test('a collected volume keeps its Volume over the catalog position '
          'and shows no conflict', () async {
        final chapter = await comic('Star 1', number: '1');
        final volume = await comic('Star v3', volume: '3');
        await sayManga([chapter, volume]);
        await catalogSays(volume, 'Star', position: 7);
        expect(await shelved(await seriesOf(volume)), {
          'Star 1': (SeriesUnit.chapter, '1'),
          'Star v3': (SeriesUnit.volume, '3'),
        });
      });

      test('a book removed from its run stays in the series its catalog '
          'names, also once it says Manga yes', () async {
        final removed = await comic('Star v3', volume: '3');
        final other = await comic('Star v3 b', volume: '3');
        final chapter = await comic('Star 1', number: '1');
        final moon = await comic('Moon 1', series: 'Moon', number: '1');
        await catalogSays(removed, 'Moon');
        final run3 = await seriesOf(other);
        final runless = await seriesOf(chapter);
        final moonId = await seriesOf(moon);
        expect(await titles(run3), {'Star v3', 'Star v3 b'});
        expect(await titles(moonId), {'Star v3', 'Moon 1'});
        await shelf.removeFromSeries(run3, [key(removed)]);
        expect(await titles(run3), {'Star v3 b'});
        expect(await titles(moonId), {'Star v3', 'Moon 1'});
        // Its ComicInfo now names the runless series, which the removal
        // does not cover; the assertion it suppressed stays suppressed.
        await sayManga([removed]);
        expect(await titles(runless), {'Star 1'});
        expect(await titles(moonId), {'Star v3', 'Moon 1'});
      });

      test('a later file naming a split run stays unresolved while its '
          'catalog series places it', () async {
        final [a, b] = [
          await comic('Star v3', volume: '3'),
          await comic('Star v3 b', volume: '3'),
        ];
        final moon = await comic('Moon 1', series: 'Moon', number: '1');
        final run3 = await seriesOf(a);
        final moonId = await seriesOf(moon);
        final [left, right] = await shelf.splitSeries(run3, [
          (name: 'Left', files: [key(a)]),
          (name: 'Right', files: [key(b)]),
        ]);
        final later = await comic('Star v3 c', volume: '3');
        await catalogSays(later, 'Moon');
        expect(await titles(moonId), {'Star v3 c', 'Moon 1'});
        expect(await titles(left), {'Star v3'});
        expect(await titles(right), {'Star v3 b'});
        final assertions = await shelf.seriesAssertions([key(later)]);
        expect(assertions.map((a) => a.source).toSet(), {
          SeriesSource.comicinfo,
          SeriesSource.catalog,
        });
        // Only the catalog series has a membership line: the split
        // original's identity places it nowhere.
        Future<List<String>> lines() async {
          final edition = (await shelf.find(
            bookId: later.id,
            sourceLocations: const [],
          ))!;
          return [
            for (final line in (await shelf.seriesEdit(
              edition.id,
              shownFiles: [for (final f in edition.files) f.key],
              files: [key(later)],
            )).lines)
              line.series.id,
          ];
        }

        expect(await lines(), [moonId]);
        await t.execute('UPDATE edition_page_state SET dirty = 1');
        expect(await titles(moonId), {'Star v3 c', 'Moon 1'});
        expect(await titles(left), {'Star v3'});
        expect(await lines(), [moonId]);
      });

      test('a book removed from the series its catalog names follows its '
          'ComicInfo from one series to another', () async {
        final book = await comic('Star v3', volume: '3');
        final other = await comic('Star v3 b', volume: '3');
        final chapter = await comic('Star 1', number: '1');
        final moon = await comic('Moon 1', series: 'Moon', number: '1');
        await catalogSays(book, 'Moon');
        final run3 = await seriesOf(other);
        final runless = await seriesOf(chapter);
        final moonId = await seriesOf(moon);
        expect(await titles(moonId), {'Star v3', 'Moon 1'});
        await shelf.removeFromSeries(moonId, [key(book)]);
        expect(await titles(moonId), {'Moon 1'});
        expect(await titles(run3), {'Star v3', 'Star v3 b'});
        await sayManga([book]);
        expect(await titles(run3), {'Star v3 b'});
        expect(await titles(runless), {'Star v3', 'Star 1'});
        expect(await titles(moonId), {'Moon 1'});
      });

      test('a book removed from a series its catalog still names is in '
          'neither once its ComicInfo names another', () async {
        final book = await comic('Star v3', volume: '3');
        final other = await comic('Star v3 b', volume: '3');
        final chapter = await comic('Star 1', number: '1');
        final moon = await comic('Moon 1', series: 'Moon', number: '1');
        await catalogSays(book, 'Moon');
        final run3 = await seriesOf(other);
        final runless = await seriesOf(chapter);
        // The reader joins Moon into run 3: both sources place the book there.
        await shelf.aliasSeries(await seriesOf(moon), run3);
        expect(await titles(run3), {'Star v3', 'Star v3 b', 'Moon 1'});
        await shelf.removeFromSeries(run3, [key(book)]);
        expect(await titles(run3), {'Star v3 b', 'Moon 1'});
        // Its ComicInfo now names the runless series; the catalog still
        // names run 3, which the removal covers.
        await sayManga([book]);
        final assertions = await shelf.seriesAssertions([key(book)]);
        expect(
          assertions
              .singleWhere((a) => a.source == SeriesSource.catalog)
              .seriesId,
          run3,
        );
        expect(await titles(run3), {'Star v3 b', 'Moon 1'});
        expect(await titles(runless), {'Star 1'});
        expect(await shelf.seriesOf(await editionOf(book)), isNull);
      });
    });
  });

  test('a merge by hand of two runs reads their Volume as collected', () async {
    Future<Book> run(String title, String volume) => book(
      title: title,
      format: 'cbz',
      edition: null,
      comicSeries: 'Field',
      volume: volume,
    );
    final first = [await run('F1', '1'), await run('F1 b', '1')];
    final second = [await run('F2', '2'), await run('F2 b', '2')];
    Future<String> seriesFor(Book b) async => (await shelf.seriesOf(
      (await shelf.find(bookId: b.id, sourceLocations: const []))!.id,
    ))!.id;
    final target = await seriesFor(first[0]);
    await shelf.aliasSeries(await seriesFor(second[0]), target);
    final page = await shelf.page(sources: [], seriesId: target);
    expect(page.editions, hasLength(4));
    expect(
      {for (final e in page.editions) page.chapterUnits[e.id]},
      {SeriesUnit.volume},
    );
  });

  test('a card whose files are in different series stands with Other in '
      'each', () async {
    Future<Book> comic(
      String title,
      String? series, {
      String? number,
      String? volume,
    }) => book(
      title: title,
      format: 'cbz',
      comicSeries: series,
      comicNumber: number,
      volume: volume,
      manga: true,
    );
    final volume = await comic('Moon v3', 'Moon', volume: '3');
    await comic('Moon 1', 'Moon', number: '1');
    final loose = await comic('Moon v3', null);
    await comic('Sun 7', 'Sun', number: '7');
    await comic('Sun 8', 'Sun', number: '8');
    Future<String> editionOf(Book b) async =>
        (await shelf.find(bookId: b.id, sourceLocations: const []))!.id;
    if (await editionOf(loose) != await editionOf(volume)) {
      await shelf.group(
        await editionOf(loose),
        await editionOf(volume),
        sources: [],
      );
    }
    final ids = {
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.name: s.id,
    };
    // The reader places only the file without a series in another series.
    await shelf.addToSeries(ids['Sun']!, [
      contentEditionKey(loose.contentHash),
    ]);
    final card = await editionOf(volume);
    for (final MapEntry(key: name, value: id) in ids.entries) {
      final page = await shelf.page(sources: [], seriesId: id);
      expect(page.chapterUnits[card], SeriesUnit.other, reason: name);
    }
  });

  test('a card of several files stands in each series by the files that '
      'are members of it', () async {
    Future<Book> comic(
      String title,
      String? series, {
      String? number,
      String? volume,
      bool? manga = true,
      String? calibre,
    }) => book(
      title: title,
      format: 'cbz',
      edition: null,
      comicSeries: series,
      comicNumber: number,
      volume: volume,
      manga: manga,
      epubSeries: [
        if (calibre != null)
          (
            source: EpubSeriesSource.calibre,
            name: calibre,
            position: '7',
            identifier: null,
          ),
      ],
    );
    Future<String> editionOf(Book b) async =>
        (await shelf.find(bookId: b.id, sourceLocations: const []))!.id;
    // Groups [b] into [a]'s card where the matcher left them apart.
    Future<String> card(Book a, Book b) async {
      if (await editionOf(b) != await editionOf(a)) {
        await shelf.group(await editionOf(b), await editionOf(a), sources: []);
      }
      return editionOf(a);
    }

    // A Moon volume with chapter 7, which names no series: ComicInfo
    // naming two series would keep the files apart. The reader places the
    // chapter in Sun below, so no series is common to both files.
    final sun7 = await comic('Sun 7', null, number: '7');
    final moonSun = await card(
      await comic('Moon v3', 'Moon', volume: '3'),
      sun7,
    );
    await comic('Moon 1', 'Moon', number: '1');
    await comic('Sun 8', 'Sun', number: '8');
    await comic('Sun 9', 'Sun', number: '9');
    // Both files are chapter 2 of Agreed; one is also a member of Extra.
    final agreed = await card(
      await comic('Agreed 2', 'Agreed', number: '2'),
      await comic('Agreed 2 b', 'Agreed', number: '2', calibre: 'Extra'),
    );
    await comic('Agreed 3', 'Agreed', number: '3');
    final extra1 = await book(
      title: 'Extra 1',
      format: 'cbz',
      edition: null,
      epubSeries: [
        (
          source: EpubSeriesSource.calibre,
          name: 'Extra',
          position: '1',
          identifier: null,
        ),
      ],
    );
    // Two copies of chapter 5, only one of them marked Manga.
    final copies = await card(
      await comic('Copy 5', 'Copy', number: '5'),
      await comic('Copy 5 b', 'Copy', number: '5', manga: null),
    );
    await comic('Copy 6', 'Copy', number: '6');
    final ids = {
      for (final s in (await shelf.page(
        sources: [],
        groupSeries: true,
      )).series.values)
        s.name: s.id,
      // Extra stands under Agreed's card on the grouped shelf.
      'Extra': (await shelf.seriesOf(await editionOf(extra1)))!.id,
    };
    await shelf.addToSeries(ids['Sun']!, [contentEditionKey(sun7.contentHash)]);
    Future<(SeriesUnit?, List<String>?)> place(
      String series,
      String card,
    ) async {
      final page = await shelf.page(sources: [], seriesId: ids[series]!);
      final edition = page.editions.singleWhere((e) => e.id == card);
      expect(edition.files, hasLength(2), reason: series);
      return (page.chapterUnits[card], page.chapterPositions[card]);
    }

    for (final series in ['Moon', 'Sun']) {
      expect((await place(series, moonSun)).$1, SeriesUnit.other);
    }
    for (final (series, card, unit, positions) in [
      ('Agreed', agreed, SeriesUnit.chapter, ['2']),
      ('Extra', agreed, null, ['7']),
      ('Copy', copies, SeriesUnit.chapter, ['5']),
    ]) {
      final (shelfUnit, shelfPositions) = await place(series, card);
      expect(shelfUnit, unit, reason: series);
      expect(shelfPositions, positions, reason: series);
    }
  });

  test('a card of volumes and a chapter stands with the Volumes, under '
      'their number while they agree and as a conflict when not', () async {
    Future<Book> comic(String title, {String? volume, String? number}) => book(
      title: title,
      format: 'cbz',
      edition: null,
      comicSeries: 'Star',
      volume: volume,
      comicNumber: number,
      manga: true,
    );
    Future<String> editionOf(Book b) async =>
        (await shelf.find(bookId: b.id, sourceLocations: const []))!.id;
    final files = [
      await comic('Star v3', volume: '3'),
      await comic('Star v3 b', volume: '3'),
      await comic('Star 21', number: '21'),
    ];
    final card = await editionOf(files.first);
    for (final file in files.skip(1)) {
      if (await editionOf(file) != card) {
        await shelf.group(await editionOf(file), card, sources: []);
      }
    }
    final five = await editionOf(await comic('Star v5', volume: '5'));
    final series = (await shelf.seriesOf(card))!.id;
    Future<(SeriesUnit?, List<String>?, List<String>)> place() async {
      final page = await shelf.page(sources: [], seriesId: series);
      expect(
        page.editions.singleWhere((e) => e.id == card).files,
        hasLength(3),
      );
      return (
        page.chapterUnits[card],
        page.chapterPositions[card],
        [
          for (final e in page.editions)
            if (page.chapterUnits[e.id] == SeriesUnit.volume) e.id,
        ],
      );
    }

    // Volume 3 twice: the card is Volume 3, before Volume 5, whatever its
    // chapter says.
    final (agreedUnit, agreed, agreedVolumes) = await place();
    expect(agreedUnit, SeriesUnit.volume);
    expect(agreed, ['3']);
    expect(agreedVolumes, [card, five]);
    // One of the volumes now reads 4, which grouping would have refused.
    await t.execute(
      '''UPDATE books SET publication_metadata =
        json_set(publication_metadata, '\$.volume', '4')
      WHERE content_hash = ?''',
      [files[1].contentHash],
    );
    await t.execute('UPDATE edition_page_state SET dirty = 1');
    final (unit, position, volumes) = await place();
    expect(unit, SeriesUnit.volume);
    // Both volume numbers and not the chapter's; with no sort position the
    // card follows the numbered volumes.
    expect(position, ['3', '4']);
    expect(volumes, [five, card]);
  });

  test('later series decisions stand over earlier ones', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const loose = LocationEntry(
      key: 'id:loose',
      name: 'Loose.cbz',
      isDirectory: false,
      size: 30,
      revision: 'r1',
    );
    await locations.scan('dropbox', generation, [loose]);
    final sources = [(locationId: 'dropbox', key: loose.key)];
    Future<Book> chapter(String series, String n, {String author = 'Ada'}) =>
        book(
          title: '$series $n',
          author: author,
          format: 'cbz',
          comicSeries: series,
          comicNumber: n,
        );
    final zeta = [await chapter('Zeta', '1'), await chapter('Zeta', '2')];
    final alpha = [await chapter('Alpha', '1'), await chapter('Alpha', '2')];
    // No Series tag, only a decimal Number.
    await book(title: 'Extra', format: 'cbz', comicNumber: '1.5');
    await chapter('Lone', '1', author: 'Bo');
    Future<EditionPage> folded() =>
        shelf.page(sources: sources, groupSeries: true);
    var page = await folded();
    String id(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title).id;
    String series(String name) =>
        page.series.values.singleWhere((s) => s.name == name).id;
    final zetaId = series('Zeta');
    final alphaId = series('Alpha');
    Future<List<String?>> chapters(String series) async => [
      for (final e in (await shelf.page(
        sources: sources,
        seriesId: series,
      )).editions)
        e.displayFile.title,
    ];

    // A placed book with no Series tag sorts by its own Number, and one
    // placed book alone makes no card.
    await shelf.addToSeries(
      zetaId,
      await filesOf(shelf, [id('Extra')], sources: sources),
    );
    expect(await chapters(zetaId), ['Zeta 1', 'Extra', 'Zeta 2']);
    final solo = await shelf.createSeries(
      'Solo',
      await filesOf(shelf, [id('Loose')], sources: sources),
    );
    // A book alone in its series still reaches it.
    expect((await shelf.seriesOf(id('Loose')))?.name, 'Solo');
    expect(await shelf.seriesOf(id('Extra')), isNot(isNull));
    page = await folded();
    expect(
      page.series.values.map((s) => s.name),
      unorderedEquals(['Alpha', 'Zeta']),
    );
    // The picker finds one-book series: a named one and a metadata one,
    // told apart from namesakes by creator and run.
    final choices = await shelf.seriesChoices();
    expect(choices.map((c) => (c.name, c.memberCount)), [
      ('Alpha', 2),
      ('Lone', 1),
      ('Solo', 1),
      ('Zeta', 3),
    ]);
    expect(choices[1].author, 'Bo');
    expect(choices[1].run, isNull);
    // Moving a named series' last book elsewhere forgets it.
    await shelf.addToSeries(
      zetaId,
      await filesOf(shelf, [id('Loose')], sources: sources),
    );
    expect(await shelf.seriesChoices(query: 'solo'), isEmpty);
    expect(await shelf.seriesChoices(excluding: solo), hasLength(3));

    // Placed while unopened, then opened, then removed: it leaves.
    final opened = await book(title: 'Loose', format: 'cbz', embedded: false);
    await locations.admit('dropbox', generation, loose, opened.contentHash);
    page = await folded();
    expect(await chapters(zetaId), contains('Loose'));
    final placed = (await shelf.page(
      sources: sources,
      seriesId: zetaId,
    )).editions.singleWhere((e) => e.displayFile.title == 'Loose');
    await shelf.removeFromSeries(
      zetaId,
      await filesOf(shelf, [placed.id], sources: sources),
    );
    expect(await chapters(zetaId), isNot(contains('Loose')));

    // Alpha 1 is taken out of Alpha, then placed in Zeta. Merging Alpha
    // into Zeta keeps the later placement, and the card keeps Zeta's name.
    await shelf.removeFromSeries(
      alphaId,
      await filesOf(shelf, [id('Alpha 1')], sources: sources),
    );
    await shelf.addToSeries(
      zetaId,
      await filesOf(shelf, [id('Alpha 1')], sources: sources),
    );
    await shelf.aliasSeries(alphaId, zetaId);
    page = await folded();
    expect(page.series.values.map((s) => s.name), ['Zeta']);
    expect(await chapters(zetaId), [
      'Alpha 1',
      'Zeta 1',
      'Extra',
      'Alpha 2',
      'Zeta 2',
    ]);

    // Once Zeta's own books leave the library, the books placed and merged
    // there keep the series and its name.
    for (final b in zeta) {
      await t.library.remove(b.id);
    }
    page = await folded();
    expect(page.series.values.map((s) => (s.name, s.memberCount)), [
      ('Zeta', 3),
    ]);
    expect(await shelf.seriesChoices(query: 'zeta'), hasLength(1));
    expect(alpha, hasLength(2));
  });

  test('a removed copy does not stop decisions about its edition', () async {
    // Two copies of one edition; the shelf keeps the removed copy's member
    // record, as its notes still name the edition.
    final kept = await book();
    final removed = await book(format: 'pdf');
    await book(title: 'Zoology');
    var page = await shelf.page(sources: [], sort: LibrarySort.title);
    final edition = page.editions
        .singleWhere((e) => e.displayFile.title == 'Agent workflows')
        .id;
    final other = page.editions
        .singleWhere((e) => e.displayFile.title == 'Zoology')
        .id;
    final series = await shelf.createSeries(
      'Mine',
      await filesOf(shelf, [edition, other]),
    );
    await t.library.remove(removed.id);
    // Select all and a book chosen now both name only the copy shown.
    final all = await shelf.shelfBooks(sourceLocations: [], seriesId: series);
    expect(all[edition]?.keys, ['hash:${kept.contentHash}']);
    expect(
      (await shelf.seriesFiles([edition], sourceLocations: []))[edition]?.keys,
      ['hash:${kept.contentHash}'],
    );
    await shelf.removeFromSeries(series, [
      for (final f in all.values) ...f.keys,
    ]);
    page = await shelf.page(sources: [], seriesId: series);
    expect(page.editions, isEmpty);
  });

  test('a removed copy\'s placement does not outlive it', () async {
    await book();
    final removed = await book(format: 'pdf');
    final page = await shelf.page(sources: [], sort: LibrarySort.title);
    final edition = page.editions.single.id;
    await shelf.createSeries('A', await filesOf(shelf, [edition]));
    await t.library.remove(removed.id);
    // The copy left moves to B, then out of it: no series remains.
    final b = await shelf.createSeries('B', await filesOf(shelf, [edition]));
    await shelf.removeFromSeries(b, await filesOf(shelf, [edition]));
    expect(await shelf.seriesOf(edition), isNull);
  });

  test('a removed connection\'s copy decides nothing', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    await locations.scan('dropbox', generation, [
      const LocationEntry(
        key: 'id:copy',
        name: 'Copy.cbz',
        isDirectory: false,
        size: 30,
        revision: 'r1',
      ),
    ]);
    await book(title: 'Opened', format: 'cbz');
    final sources = [(locationId: 'dropbox', key: 'id:copy')];
    var page = await shelf.page(sources: sources);
    final opened = page.editions
        .singleWhere((e) => e.displayFile.title == 'Opened')
        .id;
    final copy = page.editions.singleWhere((e) => e.id != opened).id;
    await shelf.group(copy, opened, sources: sources);
    await shelf.createSeries(
      'A',
      await filesOf(shelf, [opened], sources: sources),
    );
    // A shelf paged with the connection elsewhere does not change what a
    // shelf without it names.
    await shelf.page(sourceLocations: ['dropbox']);
    expect(
      (await shelf.seriesFiles([opened], sourceLocations: []))[opened]!.keys,
      hasLength(1),
    );
    // The connection goes; its listing may stay behind.
    await locations.remove('dropbox');
    page = await shelf.page(sources: []);
    expect(page.editions.single.files, hasLength(1));
    final b = await shelf.createSeries('B', await filesOf(shelf, [opened]));
    await shelf.removeFromSeries(b, await filesOf(shelf, [opened]));
    expect(await shelf.seriesOf(opened), isNull);
  });

  test('a book replaced since it was shown is refused by id', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    LocationEntry file(String revision) => LocationEntry(
      key: 'id:one',
      name: 'One.cbz',
      isDirectory: false,
      size: 30,
      revision: revision,
    );
    final sources = [(locationId: 'dropbox', key: 'id:one')];
    await locations.scan('dropbox', generation, [file('r1')]);
    final shown = (await shelf.page(sources: sources)).editions.single.id;
    // Other bytes at its place before the shelf is paged again.
    await locations.scan('dropbox', generation, [file('r2')]);
    await expectLater(
      shelf.seriesFiles([shown], sources: sources),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
  });

  test('series decisions follow verified bytes, not a locator', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    LocationEntry entry(String name, String revision, int size) =>
        LocationEntry(
          key: 'id:one',
          name: name,
          isDirectory: false,
          size: size,
          revision: revision,
        );
    final first = entry('Earlier content.cbz', 'r1', 30);
    await locations.scan('dropbox', generation, [first]);
    final earlier = await book(
      title: 'Earlier content',
      format: 'cbz',
      embedded: false,
    );
    await locations.admit('dropbox', generation, first, earlier.contentHash);
    // The same Dropbox file now holds other bytes, not yet opened.
    final second = entry('After.cbz', 'r2', 31);
    await locations.scan('dropbox', generation, [second]);
    final sources = [(locationId: 'dropbox', key: 'id:one')];
    Future<EditionPage> folded() =>
        shelf.page(sources: sources, groupSeries: true);
    var page = await folded();
    String id(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title).id;
    // Two more unopened-by-nobody books make the series a card.
    await book(title: 'Other', format: 'cbz', embedded: false);
    page = await folded();
    final series = await shelf.createSeries(
      'Mine',
      await filesOf(shelf, [id('After'), id('Other')], sources: sources),
    );
    Future<List<String?>> chapters() async => [
      for (final e in (await shelf.page(
        sources: sources,
        seriesId: series,
      )).editions)
        e.displayFile.title,
    ];
    expect(await chapters(), unorderedEquals(['After', 'Other']));
    expect(await shelf.seriesOf(id('Earlier content')), isNull);
  });

  test('revisionless sources are decided about by their digest', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    LocationEntry entry(String key, {String? sha}) => LocationEntry(
      key: key,
      name: '${key.substring(3)}.cbz',
      isDirectory: false,
      size: 30,
      sha256: sha,
    );
    String next() => (sequence + 1).toRadixString(16).padLeft(64, '0');
    // The digest the opened copy will have, and other bytes at one place.
    final opened = next();
    final other = 'b' * 64;
    var listed = [
      entry('id:Loose', sha: 'a' * 64),
      entry('id:Kept', sha: opened),
      entry('id:Bare'),
    ];
    await locations.scan('drive', generation, listed);
    final sources = [for (final e in listed) (locationId: 'drive', key: e.key)];
    var page = await shelf.page(sources: sources, groupSeries: true);
    String id(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title).id;
    final series = await shelf.createSeries(
      'Mine',
      await filesOf(shelf, [id('Loose'), id('Kept')], sources: sources),
    );
    Future<List<String?>> chapters() async => [
      for (final e in (await shelf.page(
        sources: sources,
        seriesId: series,
      )).editions)
        e.displayFile.title,
    ];
    expect(await chapters(), unorderedEquals(['Loose', 'Kept']));
    // Neither a digest nor a revision: the file is read for its digest
    // before a decision names it, and read again after each scan.
    expect(
      (await shelf.seriesFiles([
        id('Bare'),
      ], sources: sources)).values.single.unread.map((f) => f.key),
      ['id:Bare'],
    );
    final drive = _Bytes('drive', {'id:Bare': List.filled(30, 1)});
    await locations.readSeriesDigests(drive, generation, keys: ['id:Bare']);
    await shelf.addToSeries(
      series,
      await filesOf(shelf, [id('Bare')], sources: sources),
    );
    expect(await chapters(), hasLength(3));
    await locations.scan('drive', generation, listed);
    expect(await chapters(), hasLength(2));
    await locations.readSeriesDigests(drive, generation);
    expect(await chapters(), hasLength(3));
    // Other bytes at its place, read after the scan: it leaves.
    drive.files['id:Bare'] = List.filled(30, 2);
    await locations.scan('drive', generation, listed);
    await locations.readSeriesDigests(drive, generation);
    expect(await chapters(), hasLength(2));

    // Same place and size, no revision, other bytes: the decision stays
    // with the bytes it was made about.
    listed = [entry('id:Loose', sha: other), listed[1], listed[2]];
    await locations.scan('drive', generation, listed);
    expect(await chapters(), unorderedEquals(['Kept']));

    // Opening the chosen file without a revision keeps its place.
    final book_ = await book(title: 'Opened', format: 'cbz', embedded: false);
    expect(book_.contentHash, opened);
    await locations.admit(
      'drive',
      generation,
      listed[1],
      opened,
      inheritPreview: false,
    );
    expect(await chapters(), ['Opened']);
  });

  test('an audience correction keeps a revisionless file hidden', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    final listed = [
      const LocationEntry(
        key: 'id:Bare',
        name: 'Bare.cbz',
        isDirectory: false,
        size: 30,
      ),
    ];
    await locations.scan('drive', generation, listed);
    final sources = [(locationId: 'drive', key: 'id:Bare')];
    final drive = _Bytes('drive', {'id:Bare': List.filled(30, 1)});
    await locations.readSeriesDigests(drive, generation, keys: ['id:Bare']);
    final digest = (await shelf.page(
      sources: sources,
    )).editions.single.displayFile.contentHash!;
    await Library(
      t.store,
      managedDirectory: t.managedDirectory,
      genreAliases: GenreAliasTable.parse(
        File('../../assets/genres/aliases.json').readAsStringSync(),
        File('../../assets/genres/taxonomy.json').readAsStringSync(),
      ),
    ).setGenreCorrection(digest, 'audience', ['adult']);
    Future<int> shown() async =>
        (await shelf.page(sources: sources, hideAdult: true)).bookCount;
    expect(await shown(), 0);
    // Each scan forgets the digest; the correction has the file read again.
    await locations.scan('drive', generation, listed);
    await locations.readSeriesDigests(drive, generation);
    expect(await shown(), 0);
    // Other bytes at its place are not the corrected content.
    drive.files['id:Bare'] = List.filled(30, 2);
    await locations.scan('drive', generation, listed);
    await locations.readSeriesDigests(drive, generation);
    expect(await shown(), 1);
  });

  test('a digest learned later carries earlier decisions', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    LocationEntry loose({String? sha}) => LocationEntry(
      key: 'id:Loose',
      name: 'Loose.cbz',
      isDirectory: false,
      size: 30,
      revision: 'r1',
      sha256: sha,
    );
    await locations.scan('dropbox', generation, [loose()]);
    final sources = [(locationId: 'dropbox', key: 'id:Loose')];
    await book(title: 'Other', format: 'cbz', embedded: false);
    var page = await shelf.page(sources: sources, groupSeries: true);
    String id(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title).id;
    final a = await shelf.createSeries(
      'A',
      await filesOf(shelf, [id('Loose')], sources: sources),
    );
    // The same revision is listed again with a verified digest.
    await locations.scan('dropbox', generation, [loose(sha: 'c' * 64)]);
    page = await shelf.page(sources: sources, groupSeries: true);
    final b = await shelf.createSeries(
      'B',
      await filesOf(shelf, [id('Loose')], sources: sources),
    );
    await shelf.removeFromSeries(
      b,
      await filesOf(shelf, [id('Loose')], sources: sources),
    );
    expect(await shelf.seriesOf(id('Loose')), isNull);
    expect((await shelf.page(sources: sources, seriesId: a)).editions, isEmpty);
  });

  test('files that change after they are chosen are refused', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    LocationEntry file(String sha) => LocationEntry(
      key: 'id:Chosen',
      name: 'Chosen.cbz',
      isDirectory: false,
      size: 30,
      sha256: sha,
    );
    await locations.scan('drive', generation, [file('a' * 64)]);
    final sources = [(locationId: 'drive', key: 'id:Chosen')];
    final page = await shelf.page(sources: sources, groupSeries: true);
    final chosen = await filesOf(shelf, [
      page.editions.single.id,
    ], sources: sources);
    // A replacement at the same place and size while the picker is open.
    await locations.scan('drive', generation, [file('b' * 64)]);
    await expectLater(
      shelf.createSeries('Mine', chosen),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
    expect(await shelf.seriesChoices(query: 'mine'), isEmpty);
  });

  test('a digest the scan learns carries decisions by revision', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    LocationEntry chapter(String revision, {String? sha}) => LocationEntry(
      key: 'id:Chapter',
      name: 'Chapter.cbz',
      isDirectory: false,
      size: 30,
      revision: revision,
      sha256: sha,
    );
    await locations.scan('dropbox', generation, [chapter('r1')]);
    final sources = [(locationId: 'dropbox', key: 'id:Chapter')];
    final page = await shelf.page(sources: sources, groupSeries: true);
    final series = await shelf.createSeries(
      'Mine',
      await filesOf(shelf, [page.editions.single.id], sources: sources),
    );
    Future<List<String?>> chapters() async => [
      for (final e in (await shelf.page(
        sources: sources,
        seriesId: series,
      )).editions)
        e.displayFile.title,
    ];
    await locations.scan('dropbox', generation, [chapter('r1', sha: 'a' * 64)]);
    await locations.scan('dropbox', generation, [chapter('r2', sha: 'a' * 64)]);
    expect(await chapters(), ['Chapter']);
  });

  test('a rejection by revision follows the digest a scan learns', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    LocationEntry chapter({String? sha}) => LocationEntry(
      key: 'id:Chapter',
      name: 'Chapter.cbz',
      isDirectory: false,
      size: 30,
      revision: 'r1',
      sha256: sha,
    );
    await locations.scan('dropbox', generation, [chapter()]);
    final source = sourceEditionKey(
      (locationId: 'dropbox', key: 'id:Chapter'),
      30,
      'r1',
    );
    await t.execute('INSERT INTO series_rejections VALUES (?, ?, ?, ?)', [
      source,
      'comicinfo',
      '["comicinfo","moon",[],""]',
      'now',
    ]);
    await locations.scan('dropbox', generation, [chapter(sha: 'a' * 64)]);
    final rows = await t.store.read(
      (db) => [
        for (final row in db.select(
          'SELECT file_key, source FROM series_rejections',
        ))
          (row.columnAt(0) as String, row.columnAt(1) as String),
      ],
    );
    expect(rows, [(contentEditionKey('a' * 64), 'comicinfo')]);
  });

  test(
    'a series decision survives hiding the source that reports its digest',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      LocationEntry entry({String? digest}) => LocationEntry(
        key: 'chapter',
        name: 'Chapter.epub',
        isDirectory: false,
        size: 30,
        revision: 'r1',
        sha256: digest,
      );
      await locations.scan('drive', generation, [entry()]);
      final shelfPage = await shelf.page(sourceLocations: ['drive']);
      final series = await shelf.createSeries(
        'Mine',
        seriesFilesOf(shelfPage.editions.single, shelfPage.listings).keys,
      );
      final original = await t.importBook(
        t.copyFixture('sample.epub', 'before.epub'),
      );
      await t.library.remove(original.id);
      await locations.scan('drive', generation, [
        entry(digest: original.contentHash),
      ]);
      expect(
        (await shelf.page(
          sourceLocations: ['drive'],
          seriesId: series,
        )).editions,
        isEmpty,
      );
      await t.importBook(t.copyFixture('sample.epub', 'after.epub'));
      final restored = await shelf.page(
        sourceLocations: ['drive'],
        seriesId: series,
      );
      expect(
        restored.editions.single.displayFile.book?.contentHash,
        original.contentHash,
      );
    },
  );

  test('identical bytes imported again after removal get back every '
      'series correction', () async {
    final library = Library(
      t.store,
      managedDirectory: t.managedDirectory,
      inspectors: const {BookFormat.cbz: CbzInspector()},
    );
    final paths = <String, String>{};
    for (final (name, series, number) in [
      ('A', 'Trail', '1'),
      ('B', 'Trail', '2'),
      ('C', 'Other', '1'),
    ]) {
      paths[name] = t.path('$name.cbz');
      File(paths[name]!).writeAsBytesSync(
        ZipEncoder().encodeBytes(
          Archive()
            ..addFile(
              ArchiveFile.string(
                'ComicInfo.xml',
                '<ComicInfo><Title>$name</Title><Series>$series</Series>'
                    '<Number>$number</Number><Writer>Ada</Writer></ComicInfo>',
              ),
            )
            ..addFile(ArchiveFile.string('01.png', name)),
        ),
      );
    }
    Future<Map<String, Book>> import() async => {
      for (final MapEntry(:key, :value) in paths.entries)
        key: (await library.importFile(value, managed: false)).book!,
    };
    final books = await import();
    String key(String name) => contentEditionKey(books[name]!.contentHash);
    Future<String> card(String name) async => (await shelf.page(
      sources: [],
    )).editions.singleWhere((e) => e.files.single.book!.title == name).id;
    final trail = (await shelf.seriesOf(await card('A')))!.id;
    // A rejection, a removal, a placement and a given name.
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions([key('C')])).single,
    );
    await shelf.removeFromSeries(trail, [key('B')]);
    final mine = await shelf.createSeries('Mine', [key('C')]);
    await shelf.renameSeries(await shelf.seriesNaming(trail), 'Given');
    // Each book's series, then each assertion it makes and whether it is
    // rejected.
    Future<Map<String, List<Object?>>> corrections() async => {
      for (final name in paths.keys)
        name: [
          (await shelf.seriesOf(await card(name)))?.name,
          for (final a in await shelf.seriesAssertions([key(name)]))
            (a.name, a.rejected),
        ],
    };
    final expected = {
      'A': ['Given', ('Trail', false)],
      'B': [null, ('Trail', false)],
      'C': ['Mine', ('Other', true)],
    };
    expect(await corrections(), expected);

    for (final book in books.values) {
      await library.remove(book.id);
    }
    expect((await shelf.page(sources: [])).editions, isEmpty);
    final again = await import();
    expect(
      {for (final b in again.values) b.contentHash},
      {for (final b in books.values) b.contentHash},
    );
    expect(await corrections(), expected);
    expect(
      [
        for (final e in (await shelf.page(
          sources: [],
          seriesId: mine,
        )).editions)
          e.files.single.book!.title,
      ],
      ['C'],
    );
  });

  test('a moved source keeps its series placement and rejection', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    LocationEntry entry(String key) => LocationEntry(
      key: key,
      name: '${key.substring(3)}.cbz',
      isDirectory: false,
      size: 30,
      revision: 'r1',
      sha256: 'a' * 64,
    );
    Future<void> preview(LocationEntry entry) => locations.savePreview(
      'drive',
      generation,
      entry,
      const BookMetadata(
        title: 'Moon 3',
        author: 'Ada',
        publication: PublicationMetadata(
          contributors: ['Ada'],
          comicSeries: 'Moon',
          comicNumber: '3',
          comicInspected: true,
        ),
      ),
    );
    final first = entry('id:Moon');
    await locations.scan('drive', generation, [first]);
    await preview(first);
    final page = await shelf.page(sourceLocations: ['drive']);
    final keys = seriesFilesOf(page.editions.single, page.listings).keys;
    expect(keys, [contentEditionKey('a' * 64)]);
    await shelf.rejectAssertion(
      (await shelf.seriesAssertions(keys, sourceLocations: ['drive'])).single,
    );
    final series = await shelf.createSeries('Mine', keys);

    // The same bytes listed at another place, with the same assertion.
    final moved = entry('id:Moved');
    await locations.scan('drive', generation, [moved]);
    await preview(moved);
    final card = (await shelf.page(sourceLocations: ['drive'])).editions.single;
    expect(card.displayFile.locator?.key, moved.key);
    expect((await shelf.seriesOf(card.id))?.id, series);
    expect(
      (await shelf.page(
        sourceLocations: ['drive'],
        seriesId: series,
      )).editions.single.id,
      card.id,
    );
    final assertion = (await shelf.seriesAssertions(
      keys,
      sourceLocations: ['drive'],
    )).single;
    expect(assertion.name, 'Moon');
    expect(assertion.rejected, isTrue);
  });

  test('a book chosen as shown is refused once its bytes change', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    LocationEntry file(String sha) => LocationEntry(
      key: 'id:Chosen',
      name: 'Chosen.cbz',
      isDirectory: false,
      size: 30,
      sha256: sha,
    );
    await locations.scan('drive', generation, [file('a' * 64)]);
    final sources = [(locationId: 'drive', key: 'id:Chosen')];
    final page = await shelf.page(sources: sources);
    // A replacement before the reader presses Add.
    await locations.scan('drive', generation, [file('b' * 64)]);
    await expectLater(
      shelf.createSeries(
        'Mine',
        seriesFilesOf(page.editions.single, page.listings).keys,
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

  test('a file known only by its listing is refused after a rescan', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    LocationEntry file(String name, {String? sha}) => LocationEntry(
      key: 'id:Chosen',
      name: '$name.cbz',
      isDirectory: false,
      size: 30,
      sha256: sha,
    );
    final drive = _Bytes('drive', {'id:Chosen': List.filled(30, 1)});
    final sources = [(locationId: 'drive', key: 'id:Chosen')];
    await locations.scan('drive', generation, [file('Selected')]);
    var page = await shelf.page(sources: sources);
    var chosen = seriesFilesOf(page.editions.single, page.listings);
    // Read while its listing stands: the decision names the bytes read.
    await locations.readSeriesDigests(drive, generation, keys: ['id:Chosen']);
    final read = await shelf.resolveUnread(chosen.unread);
    expect(read.unread, isEmpty);
    expect(read.keys, hasLength(1));

    // Chosen again, then another file listed at its place and size before
    // it is read: the decision is refused, not made about the replacement.
    await locations.scan('drive', generation, [file('Selected')]);
    page = await shelf.page(sources: sources);
    chosen = seriesFilesOf(page.editions.single, page.listings);
    expect(chosen.unread, hasLength(1));
    await locations.scan('drive', generation, [
      file('Replacement', sha: 'b' * 64),
    ]);
    await locations.readSeriesDigests(drive, generation, keys: ['id:Chosen']);
    await expectLater(
      shelf.resolveUnread(chosen.unread),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
    // As seriesFiles names it now, the replacement is identified by content.
    expect(
      (await shelf.seriesFiles([
        page.editions.single.id,
      ], sources: sources)).values.single.keys,
      ['hash:${'b' * 64}'],
    );
  });

  test('a rescan another connection commits is seen whole', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    await locations.scan('drive', generation, [
      const LocationEntry(
        key: 'id:Chosen',
        name: 'Selected.cbz',
        isDirectory: false,
        size: 30,
      ),
    ]);
    final page = await shelf.page(
      sources: [(locationId: 'drive', key: 'id:Chosen')],
    );
    final chosen = seriesFilesOf(page.editions.single, page.listings);
    // Another connection lists other bytes at its place, with their digest,
    // and commits while the chosen file is being identified.
    final other = sqlite3.open(t.store.path)
      ..execute('PRAGMA busy_timeout = 5000')
      ..execute('BEGIN IMMEDIATE')
      ..execute(
        """UPDATE library_source_files SET name = 'Replacement.cbz',
        content_hash = ? WHERE locator_key = 'id:Chosen'""",
        ['b' * 64],
      )
      ..execute('UPDATE series_listings SET scans = scans + 1');
    addTearDown(other.close);
    final resolved = shelf.resolveUnread(chosen.unread);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    other.execute('COMMIT');
    await expectLater(
      resolved,
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.conflict,
        ),
      ),
    );
  });

  test(
    'a digest read while the connection is listed again is dropped',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('drive', 'Drive');
      LocationEntry file(String name) => LocationEntry(
        key: 'id:Chosen',
        name: '$name.cbz',
        isDirectory: false,
        size: 2,
      );
      final drive = _Bytes('drive', {
        'id:Chosen': [1, 2],
      });
      final sources = [(locationId: 'drive', key: 'id:Chosen')];
      await locations.scan('drive', generation, [file('Selected')]);
      await locations.readSeriesDigests(drive, generation, keys: ['id:Chosen']);
      final page = await shelf.page(sources: sources);
      final selected = await filesOf(shelf, [
        page.editions.single.id,
      ], sources: sources);
      final series = await shelf.createSeries('Mine', selected);
      Future<List<String?>> chapters() async => [
        for (final e in (await shelf.page(
          sources: sources,
          seriesId: series,
        )).editions)
          e.displayFile.title,
      ];
      // The scan forgets the digest; while it is read again, other bytes of
      // the same size are listed at its place.
      await locations.scan('drive', generation, [file('Selected')]);
      drive.afterRead = () async {
        drive.afterRead = null;
        drive.files['id:Chosen'] = [7, 8];
        await locations.scan('drive', generation, [file('Replacement')]);
      };
      await locations.readSeriesDigests(drive, generation);
      expect(await chapters(), isEmpty);
      // The current listing is read as itself: other bytes, out of the series.
      await locations.readSeriesDigests(drive, generation);
      expect(await chapters(), isEmpty);
      final replacement = await filesOf(shelf, [
        (await shelf.page(sources: sources)).editions.single.id,
      ], sources: sources);
      expect(replacement.single, startsWith('hash:'));
      expect(replacement, isNot(selected));
    },
  );

  test('read digests are reread while a decision names them', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('drive', 'Drive');
    const bare = LocationEntry(
      key: 'id:Bare',
      name: 'Bare.cbz',
      isDirectory: false,
      size: 30,
    );
    await locations.scan('drive', generation, [bare]);
    final sources = [(locationId: 'drive', key: 'id:Bare')];
    final drive = _Bytes('drive', {'id:Bare': List.filled(30, 1)});
    await locations.readSeriesDigests(drive, generation, keys: ['id:Bare']);
    final page = await shelf.page(sources: sources);
    final series = await shelf.createSeries(
      'Mine',
      await filesOf(shelf, [page.editions.single.id], sources: sources),
    );
    Future<int> chapters() async =>
        (await shelf.page(sources: sources, seriesId: series)).editions.length;
    // Absent from one listing, then back with the same bytes.
    await locations.scan('drive', generation, []);
    await locations.readSeriesDigests(drive, generation);
    await locations.scan('drive', generation, [bare]);
    await locations.readSeriesDigests(drive, generation);
    expect(await chapters(), 1);
    // Once no decision names its digest, it is not read again.
    await shelf.ungroupSeries(series);
    await locations.scan('drive', generation, [bare]);
    drive.reads = 0;
    await locations.readSeriesDigests(drive, generation);
    expect(drive.reads, 0);
  });

  test('an admitted duplicate keeps only its latest placement', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const copy = LocationEntry(
      key: 'id:copy',
      name: 'Copy.cbz',
      isDirectory: false,
      size: 40,
      revision: 'r1',
    );
    await locations.scan('dropbox', generation, [copy]);
    final sources = [(locationId: 'dropbox', key: copy.key)];
    final opened = await book(title: 'Opened', format: 'cbz', embedded: false);
    var page = await shelf.page(sources: sources, groupSeries: true);
    String id(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title).id;
    final a = await shelf.createSeries(
      'A',
      await filesOf(shelf, [id('Opened')], sources: sources),
    );
    final b = await shelf.createSeries(
      'B',
      await filesOf(shelf, [id('Copy')], sources: sources),
    );
    // The unopened copy turns out to hold the opened book's bytes.
    await locations.admit('dropbox', generation, copy, opened.contentHash);
    page = await shelf.page(sources: sources, groupSeries: true);
    final edition = page.editions.single.id;
    expect((await shelf.seriesOf(edition))?.id, b);
    // A, displaced, is forgotten; removing from B leaves no series.
    expect(await shelf.seriesChoices(query: 'a'), isEmpty);
    await shelf.removeFromSeries(
      b,
      await filesOf(shelf, [edition], sources: sources),
    );
    expect(await shelf.seriesOf(edition), isNull);
    expect((await shelf.page(sources: sources, seriesId: a)).editions, isEmpty);
  });

  test('namesake series keep their creators after their books leave', () async {
    Future<Book> chapter(String author, String n) => book(
      title: '$author $n',
      author: author,
      format: 'cbz',
      comicSeries: 'Same',
      comicNumber: n,
    );
    final originals = [
      for (final author in ['Ada', 'Bea'])
        for (final n in ['1', '2']) await chapter(author, n),
    ];
    for (final title in ['Loose A', 'Loose B']) {
      await book(title: title, author: 'Other', format: 'cbz', embedded: false);
    }
    var page = await shelf.page(sources: [], groupSeries: true);
    String id(String title) =>
        page.editions.singleWhere((e) => e.displayFile.title == title).id;
    final ids = {
      for (final c in await shelf.seriesChoices(query: 'same')) c.author: c.id,
    };
    expect(ids.keys, unorderedEquals(['Ada', 'Bea']));
    await shelf.addToSeries(ids['Ada']!, await filesOf(shelf, [id('Loose A')]));
    await shelf.addToSeries(ids['Bea']!, await filesOf(shelf, [id('Loose B')]));
    for (final b in originals) {
      await t.library.remove(b.id);
    }
    page = await shelf.page(sources: [], groupSeries: true);
    expect(
      (await shelf.seriesChoices(
        query: 'same',
      )).map((c) => (c.name, c.author, c.memberCount)),
      unorderedEquals([('Same', 'Ada', 1), ('Same', 'Bea', 1)]),
    );
  });

  test('a book taken out of an accepted series stays out', () async {
    for (final n in ['1', '2', '3']) {
      await book(
        title: 'Nameless $n',
        format: 'cbz',
        embedded: false,
        comicSeries: 'Nameless',
        comicNumber: n,
      );
    }
    var page = await shelf.page(sources: [], groupSeries: true);
    final candidate = page.seriesCandidates.single;
    expect(candidate.bookCount, 3);
    await shelf.acceptSeries(candidate.id);
    final third = (await shelf.page(
      sources: [],
      seriesId: candidate.id,
    )).editions.last;
    await shelf.removeFromSeries(
      candidate.id,
      await filesOf(shelf, [third.id]),
    );
    await shelf.ungroupSeries(candidate.id);
    page = await shelf.page(sources: [], groupSeries: true);
    expect(page.seriesCandidates.single.bookCount, 2);
    await shelf.acceptSeries(candidate.id);
    expect(
      (await shelf.page(
        sources: [],
        seriesId: candidate.id,
      )).editions.map((e) => e.id),
      isNot(contains(third.id)),
    );
  });

  test('shown candidates keep their place in the bounded window', () async {
    Future<void> series(int n, int books) async {
      for (var i = 1; i <= books; i++) {
        await book(
          title: 'S$n-$i',
          author: 'Display only',
          embedded: false,
          format: 'cbz',
          comicSeries: 'S${n.toString().padLeft(2, '0')}',
          comicNumber: '$i',
        );
      }
    }

    for (var n = 1; n <= seriesCandidateLimit; n++) {
      await series(n, 2);
    }
    final shown = (await shelf.page(
      sources: [],
      groupSeries: true,
    )).seriesCandidates.map((c) => c.id).toList();
    expect(shown, hasLength(seriesCandidateLimit));

    // A larger newcomer outranks every shown row but displaces none of them.
    await series(21, 3);
    Future<List<String>> offered(List<String> shown) async => [
      for (final c in (await shelf.page(
        sources: [],
        groupSeries: true,
        offeredSeries: shown,
      )).seriesCandidates)
        c.name,
    ];
    expect((await offered(const [])).first, 'S21');
    expect((await offered(const [])), isNot(contains('S20')));
    expect(await offered(shown), isNot(contains('S21')));
    expect((await offered(shown)).toSet(), {
      for (var n = 1; n <= 20; n++) 'S${n.toString().padLeft(2, '0')}',
    });

    // Once a shown row is accepted, its vacancy goes to the newcomer.
    await shelf.acceptSeries(shown[4]);
    expect(await offered(shown), contains('S21'));
    expect(await offered(shown), hasLength(seriesCandidateLimit));

    // A Treat as one series offer shares the one bound with the others.
    for (final run in ['1', '2']) {
      await book(
        title: 'Runs $run',
        format: 'cbz',
        comicSeries: 'Runs',
        volume: run,
      );
    }
    final both = await shelf.page(sources: [], groupSeries: true);
    expect(both.seriesCandidates, hasLength(seriesCandidateLimit));
    expect(both.seriesCandidates.first.mergesRuns, isTrue);
    expect(
      () => shelf.page(sources: [], offeredSeries: [...shown, 'extra']),
      throwsA(isA<CoreException>()),
    );
  });

  test(
    'edition lookup reconciles permitted sources and admitted members',
    () async {
      final admitted = await book(title: 'Local');
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('test', 'Test');
      const entry = LocationEntry(
        key: 'one',
        name: 'Source.cbz',
        isDirectory: false,
        size: 20,
        revision: 'v1',
      );
      await locations.scan('test', generation, [entry]);
      final page = await shelf.page(sourceLocations: ['test']);
      final source = page.editions.singleWhere(
        (e) => e.displayFile.locator != null,
      );
      expect(
        (await shelf.find(id: source.id, sourceLocations: ['test']))!.files,
        hasLength(1),
      );
      expect(await shelf.find(id: source.id, sourceLocations: []), isNull);
      final writer = await Store.open(t.store.path);
      await LibraryLocations(writer).savePreview(
        'test',
        generation,
        entry,
        const BookMetadata(title: 'Changed'),
      );
      await writer.close();
      expect(
        (await shelf.find(
          id: source.id,
          sourceLocations: ['test'],
        ))!.displayFile.title,
        'Changed',
      );
      final local = await shelf.find(
        bookId: admitted.id,
        sourceLocations: ['test'],
      );
      expect(local!.files.single.book!.id, admitted.id);
      expect(await shelf.find(bookId: -1, sourceLocations: ['test']), isNull);
      expect(
        await shelf.find(id: 'missing', sourceLocations: ['test']),
        isNull,
      );
      await locations.scan('test', generation, []);
      expect(
        await shelf.find(id: source.id, sourceLocations: ['test']),
        isNull,
      );
    },
  );

  test(
    'known ComicInfo issue numbers prevent edition grouping without a series',
    () async {
      final first = await book(format: 'cbz', comicNumber: '1.10');
      final second = await book(format: 'cbz', comicNumber: '1.02');
      await book(format: 'pdf');
      final page = await shelf.page(sources: [], groupSeries: true);
      expect(page.series, isEmpty);
      expect(
        page.editions.where(
          (edition) => edition.files.any(
            (file) => file.book?.id == first.id || file.book?.id == second.id,
          ),
        ),
        hasLength(2),
      );
    },
  );

  test('unchanged scans preserve pages with an already missing book', () async {
    final missing = await book(title: 'Missing');
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('test', 'Test');
    await locations.locate(missing.contentHash, (
      locationId: 'test',
      key: 'gone',
    ), generation: generation);
    const entry = LocationEntry(
      key: 'here',
      name: 'Here.cbz',
      isDirectory: false,
      size: 20,
      revision: 'v1',
    );
    await locations.scan('test', generation, [entry]);
    final first = await shelf.page(sourceLocations: ['test']);
    expect(first.snapshot, isNotNull);
    await locations.scan('test', generation, [entry]);
    final second = await shelf.page(sourceLocations: ['test']);
    expect(second.snapshot, first.snapshot);
    expect(
      second.editions.map((edition) => edition.id),
      first.editions.map((edition) => edition.id),
    );
    await Preferences(t.store).set('device.test', 'local');
    final writer = await Store.open(t.store.path);
    await Preferences(writer).set('device.test', 'external');
    expect(
      (await shelf.page(sourceLocations: ['test'])).snapshot,
      first.snapshot,
    );
    await LibraryLocations(writer).savePreview(
      'test',
      generation,
      entry,
      const BookMetadata(title: 'Changed'),
    );
    await writer.close();
    final changed = await shelf.page(sourceLocations: ['test']);
    expect(changed.snapshot, isNot(first.snapshot));
    final reopened = await Store.open(t.store.path);
    addTearDown(reopened.close);
    expect(
      (await LibraryEditions(
        reopened,
      ).page(sourceLocations: ['test'])).snapshot,
      changed.snapshot,
    );
  });

  test(
    'connection scopes preserve visibility across reopen and external writes',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('a', 'First');
      await locations.connect('b', 'Second');
      const entry = LocationEntry(
        key: 'one',
        name: 'Alpha.cbz',
        isDirectory: false,
        size: 12,
        revision: '1',
      );
      await locations.scan('a', generation, [entry]);
      await locations.scan('b', 1, [
        const LocationEntry(
          key: 'two',
          name: 'Beta.cbz',
          isDirectory: false,
          size: 13,
          revision: '2',
        ),
      ]);
      final first = await shelf.page(
        sourceLocations: ['a'],
        sort: LibrarySort.title,
      );
      expect(first.editions.single.displayFile.title, 'Alpha');
      expect(
        (await shelf.page(
          sourceLocations: ['b'],
        )).editions.single.displayFile.title,
        'Beta',
      );
      final complete = await shelf.page(sourceLocations: ['b', 'a', 'a']);
      expect(complete.bookCount, 2);
      await t.store.close();
      // This writer never calls page: durable triggers must record its changes.
      final writer = await Store.open(t.store.path);
      await LibraryLocations(writer).savePreview(
        'a',
        generation,
        entry,
        const BookMetadata(title: 'Changed title'),
      );
      await writer.close();
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final pages = LibraryEditions(reopened);
      final updated = await pages.page(
        sourceLocations: ['a', 'b'],
        query: 'Changed',
      );
      expect(updated.bookCount, 2);
      expect(updated.editions.single.id, first.editions.single.id);
      expect(updated.editions.single.displayFile.title, 'Changed title');
      await expectLater(
        reopened.transaction((db) {
          db.execute("DELETE FROM library_source_files WHERE location_id='a'");
          throw const CoreException.invalidRequest('rollback');
        }),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      expect((await pages.page(sourceLocations: ['a', 'b'])).bookCount, 2);
      // A newly removed content makes this unread, same-sized file suspect.
      await reopened.transaction(
        (db) => db.execute(
          'INSERT INTO library_removed_contents(content_hash,size) VALUES(?,12)',
          ['f' * 64],
        ),
      );
      final hidden = await pages.page(sourceLocations: ['a', 'b']);
      expect(hidden.editions.single.displayFile.title, 'Beta');
      expect(hidden.bookCount, 1);
      await reopened.transaction(
        (db) => db.execute('DELETE FROM library_removed_contents'),
      );
      expect((await pages.page(sourceLocations: ['a', 'b'])).bookCount, 2);
      await LibraryLocations(reopened).scan('a', generation, []);
      expect((await pages.page(sourceLocations: ['a', 'b'])).bookCount, 1);
      expect((await pages.page(sourceLocations: [])).bookCount, 0);
      await expectLater(
        () => pages.page(),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
    },
  );

  test(
    'paged sources reflect deltas, rollback, visibility and another writer',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('synthetic', 'Synthetic');
      const a = LocationEntry(
        key: 'a',
        name: 'Alpha.cbz',
        isDirectory: false,
        size: 12,
        revision: 'a1',
      );
      const b = LocationEntry(
        key: 'b',
        name: 'Beta.cbz',
        isDirectory: false,
        size: 13,
        revision: 'b1',
      );
      const c = LocationEntry(
        key: 'c',
        name: 'Gamma.cbz',
        isDirectory: false,
        size: 14,
        revision: 'c1',
      );
      const la = (locationId: 'synthetic', key: 'a');
      const lb = (locationId: 'synthetic', key: 'b');
      const lc = (locationId: 'synthetic', key: 'c');
      await locations.scan('synthetic', generation, [a, b]);
      final original = await shelf.page(
        sources: [la, lb],
        sort: LibrarySort.title,
      );
      final alpha = original.editions.first.id;
      expect(original.editions.map((e) => e.displayFile.title), [
        'Alpha',
        'Beta',
      ]);
      await locations.savePreview(
        'synthetic',
        generation,
        a,
        const BookMetadata(title: 'Zulu', author: 'Writer'),
      );
      final changed = await shelf.page(
        sources: [la, lb],
        sort: LibrarySort.title,
        limit: 1,
      );
      expect(changed.editions.single.displayFile.title, 'Beta');
      expect(changed.hasMore, isTrue);
      final tail = await shelf.page(
        sources: [la, lb],
        sort: LibrarySort.title,
        limit: 1,
        offset: 1,
      );
      expect(tail.editions.single.id, alpha);
      expect(tail.editions.single.displayFile.title, 'Zulu');
      expect(tail.hasMore, isFalse);
      expect(
        (await shelf.page(
          sources: [la, lb],
          query: 'writer',
        )).editions.single.id,
        alpha,
      );
      await locations.savePreview(
        'synthetic',
        generation,
        a,
        const BookMetadata(title: 'Zulu updated', author: 'Writer'),
      );
      expect(
        (await shelf.page(
          sources: [la, lb],
          query: 'updated',
        )).editions.single.id,
        alpha,
      );
      await expectLater(
        t.store.transaction((db) {
          db.execute(
            "UPDATE library_source_previews SET title = 'Rolled back'",
          );
          throw const CoreException.invalidRequest('Synthetic rollback');
        }),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
      expect(
        (await shelf.page(sources: [la, lb], query: 'Zulu')).editions.single.id,
        alpha,
      );
      await locations.scan('synthetic', generation, [a, b, c]);
      expect((await shelf.page(sources: [la, lb, lc])).bookCount, 3);
      await locations.scan('synthetic', generation, [b, c]);
      expect((await shelf.page(sources: [lb, lc])).bookCount, 2);
      expect(
        (await shelf.page(sources: [lc])).editions.single.displayFile.title,
        'Gamma',
      );
      expect((await shelf.page(sources: [lb, lc])).bookCount, 2);
      final other = await Store.open(t.store.path);
      addTearDown(other.close);
      await LibraryLocations(other).savePreview(
        'synthetic',
        generation,
        b,
        const BookMetadata(title: 'External writer'),
      );
      expect(
        (await shelf.page(
          sources: [lb, lc],
          query: 'external',
        )).editions.single.displayFile.title,
        'External writer',
      );
      expect(
        (await LibraryEditions(other).page(sources: [lb, lc])).bookCount,
        2,
      );
    },
  );

  test(
    'warm paging preserves grouping when a delta introduces shared evidence',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('synthetic', 'Synthetic');
      const a = LocationEntry(
        key: 'a',
        name: 'Alpha.cbz',
        isDirectory: false,
        size: 12,
      );
      const b = LocationEntry(
        key: 'b',
        name: 'Beta.cbz',
        isDirectory: false,
        size: 13,
      );
      const sources = [
        (locationId: 'synthetic', key: 'a'),
        (locationId: 'synthetic', key: 'b'),
      ];
      await locations.scan('synthetic', generation, [a, b]);
      expect((await shelf.page(sources: sources)).bookCount, 2);
      const metadata = BookMetadata(
        title: 'Shared title',
        author: 'One author',
        publication: PublicationMetadata(
          title: 'Shared title',
          contributors: ['One author'],
          identifiers: ['9780306406157'],
        ),
      );
      await locations.savePreview('synthetic', generation, a, metadata);
      expect((await shelf.page(sources: sources)).bookCount, 2);
      await locations.savePreview('synthetic', generation, b, metadata);
      final grouped = await shelf.page(sources: sources);
      expect(grouped.bookCount, 1);
      expect(grouped.editions.single.files, hasLength(2));
      expect(
        (await shelf.page(sources: sources)).editions.single.files,
        hasLength(2),
      );
      await shelf.separate(
        grouped.editions.single.id,
        grouped.editions.single.files.first.key,
      );
      final separate = await shelf.page(sources: sources);
      expect(separate.bookCount, 2);
      expect(separate.editions.every((e) => e.possibleMatches.isEmpty), isTrue);
    },
  );

  test(
    'lazy matches retain hidden conflicts, deltas and missing members',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('synthetic', 'Synthetic');
      const a = LocationEntry(
        key: 'a/001',
        name: '001.cbz',
        isDirectory: false,
        size: 12,
      );
      const b = LocationEntry(
        key: 'b/001',
        name: '001.cbz',
        isDirectory: false,
        size: 13,
      );
      const c = LocationEntry(
        key: 'c/002',
        name: '002.cbz',
        isDirectory: false,
        size: 14,
      );
      const visible = [
        (locationId: 'synthetic', key: 'a/001'),
        (locationId: 'synthetic', key: 'b/001'),
      ];
      await locations.scan('synthetic', generation, [a, b, c]);
      await locations.savePreview(
        'synthetic',
        generation,
        b,
        const BookMetadata(publication: PublicationMetadata(volume: '2')),
      );
      await locations.savePreview(
        'synthetic',
        generation,
        c,
        const BookMetadata(publication: PublicationMetadata(volume: '1')),
      );
      final initial = await shelf.page(
        sourceLocations: ['synthetic'],
        includePossibleMatches: false,
      );
      BookEdition named(String key) => initial.editions.singleWhere(
        (e) => e.files.single.locator!.key == key,
      );
      final selected = named(a.key).id;
      final target = named(b.key).id;
      await shelf.group(named(c.key).id, selected, sources: visible);

      Future<void> compare({required bool suggested}) async {
        final reference = await shelf.all(sources: visible);
        final page = await shelf.page(
          sources: visible,
          includePossibleMatches: false,
        );
        expect(page.bookCount, 2);
        expect(page.editions.every((e) => e.possibleMatches.isEmpty), isTrue);
        final detailed = await shelf.page(sources: visible);
        for (final edition in detailed.editions) {
          expect(
            edition.possibleMatches,
            reference.singleWhere((e) => e.id == edition.id).possibleMatches,
          );
        }
        expect(
          detailed.editions
              .singleWhere((e) => e.id == selected)
              .possibleMatches
              .containsKey(target),
          suggested,
        );
        // find uses connection scope, including c; compare its directional
        // evidence against the complete legacy snapshot as well.
        final all = await shelf.all(sourceLocations: ['synthetic']);
        final found = (await shelf.find(
          id: selected,
          sourceLocations: ['synthetic'],
        ))!;
        expect(
          found.possibleMatches,
          all.singleWhere((e) => e.id == selected).possibleMatches,
        );
        expect(found.possibleMatches.containsKey(target), suggested);
      }

      // The hidden member's volume, not the visible filename, blocks the match.
      await compare(suggested: false);
      await locations.savePreview(
        'synthetic',
        generation,
        c,
        const BookMetadata(publication: PublicationMetadata(volume: '2')),
      );
      await compare(suggested: true);
      final other = await Store.open(t.store.path);
      addTearDown(other.close);
      final reopened = (await LibraryEditions(
        other,
      ).find(id: selected, sourceLocations: ['synthetic']))!;
      expect(reopened.possibleMatches, contains(target));
      await LibraryLocations(other).scan('synthetic', generation, [a, b]);
      await compare(suggested: false);
    },
  );

  test(
    'indexed orders retain Unicode, missing authors, recent and substring semantics',
    () async {
      final bmp = await book(
        title: '\uE000 sentinel',
        author: 'Zed',
        embedded: false,
      );
      final astral = await book(
        title: '😀 sentinel',
        author: 'Ada',
        embedded: false,
      );
      final cjk = await book(title: '物語 第七巻', author: 'Émile', embedded: false);
      await t.execute('UPDATE books SET author = NULL WHERE id = ?', [bmp.id]);
      await t.execute(
        "UPDATE books SET last_read = '2026-01-02T00:00:00Z' WHERE id = ?",
        [cjk.id],
      );
      await t.execute(
        "UPDATE books SET last_read = '2026-01-03T00:00:00Z' WHERE id = ?",
        [astral.id],
      );
      // Dates are explicit, so recently-added fixtures cannot outrank the cases.
      await t.execute("UPDATE books SET date_added = '2025-01-01T00:00:00Z'");
      for (var repeat = 0; repeat < 2; repeat++) {
        expect(
          (await shelf.page(
            sources: [],
            sort: LibrarySort.title,
          )).editions.map((e) => e.displayFile.book!.id),
          [cjk.id, astral.id, bmp.id],
        );
        expect(
          (await shelf.page(
            sources: [],
            sort: LibrarySort.author,
          )).editions.map((e) => e.displayFile.book!.id),
          [astral.id, cjk.id, bmp.id],
        );
        expect(
          (await shelf.page(
            sources: [],
          )).editions.map((e) => e.displayFile.book!.id),
          [astral.id, cjk.id, bmp.id],
        );
        final found = await shelf.page(sources: [], query: '語 第七');
        expect(found.bookCount, 3);
        expect(
          found.editions.single.displayFile.book,
          await t.library.get(cjk.id),
        );
        expect(
          (await shelf.page(
            sources: [],
            query: 'sentinel',
            format: BookFormat.pdf,
          )).editions,
          isEmpty,
        );
        expect((await shelf.page(sources: [], offset: 3)).editions, isEmpty);
      }
    },
  );

  test(
    'persistent pages retain genre metadata across reopen and updates',
    () async {
      final item = await book();
      const metadata = PublicationMetadata(
        title: 'Agent workflows',
        contributors: ['Ada Lee'],
        genreStrings: [(field: GenreField.genre, value: 'Science Fiction')],
        genres: (
          taxonomyVersion: 1,
          aliases: 'synthetic',
          ids: ['science-fiction'],
        ),
        otherGenres: [
          {
            'source': 'synthetic-editor',
            'ids': ['technology'],
          },
        ],
      );
      await t.execute(
        'UPDATE books SET publication_metadata = ? WHERE id = ?',
        [metadata.encode(), item.id],
      );
      expect(
        (await shelf.page(
          sources: [],
        )).editions.single.displayFile.publication.encode(),
        metadata.encode(),
      );
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final pages = LibraryEditions(reopened);
      expect(
        (await pages.page(
          sources: [],
        )).editions.single.displayFile.publication.encode(),
        metadata.encode(),
      );
      await t.execute(
        'UPDATE books SET publication_metadata = ? WHERE id = ?',
        [const PublicationMetadata(title: 'Changed').encode(), item.id],
      );
      expect(
        (await pages.page(
          sources: [],
        )).editions.single.displayFile.publication.title,
        'Changed',
      );
    },
  );

  test('legacy publication facts stay readable at record byte limits', () async {
    final legacy = await book();
    final title = '"' * 4096;
    final author = '\\' * 4096;
    await t.execute(
      'UPDATE books SET title = ?, author = ?, publication_metadata = NULL WHERE id = ?',
      [title, author, legacy.id],
    );
    for (var repeat = 0; repeat < 2; repeat++) {
      final file = (await shelf.page(sources: [])).editions.single.displayFile;
      expect(file.title, title);
      expect(file.publication.title, title);
      expect(file.publication.contributors, [author]);
    }
  });

  test(
    'unknown edition, authors, languages, volumes and named editions do not bridge',
    () async {
      final secondBook = await book();
      await book(format: 'pdf', edition: null);
      await book(format: 'pdf', edition: '1');
      await book(format: 'pdf', author: 'Other Author');
      await book(format: 'pdf', language: 'ja');
      await book(format: 'pdf', volume: '2');
      await book(
        format: 'pdf',
        title: 'Agent workflows Second Edition',
        edition: null,
      );
      final result = await shelf.page(sources: []);
      expect(result.bookCount, 6);
      final second = result.editions.singleWhere(
        (e) => e.files.any((f) => f.book?.id == secondBook.id),
      );
      final first = result.editions.singleWhere(
        (e) => e.files.any((f) => f.publication.edition == '1'),
      );
      final unspecified = result.editions.singleWhere(
        (e) => e.files.any(
          (f) => f.publication.edition == null && f.title == 'Agent workflows',
        ),
      );
      expect(unspecified.possibleMatches, contains(second.id));
      expect(unspecified.canGroupWith(second), isTrue);
      expect(second.canGroupWith(first), isFalse);
      await expectLater(
        shelf.group(second.id, first.id, sources: []),
        throwsA(isA<CoreException>()),
      );
      expect((await shelf.page(sources: [])).bookCount, 6);
    },
  );

  test(
    'publisher exports auto-group without ISBN, edition or language',
    () async {
      final epub = await book(
        title: 'AI Agents and Applications',
        author: 'Roberto Infante',
        edition: null,
        language: null,
        name: 'AI_Agents_and_Applications.epub',
      );
      final pdf = await book(
        title: 'AI Agents and Applications',
        author: 'Infante, Roberto',
        format: 'pdf',
        edition: null,
        language: null,
        name: 'AI_Agents_and_Applications (1) [from Manning Books].pdf',
      );
      await book(
        title: 'AI Agents and Applications',
        author: 'Roberto Infante',
        format: 'pdf',
        edition: null,
        language: null,
        name: 'AI Agents and Applications - Roberto Infante.pdf',
      );
      final grouped = (await shelf.page(sources: [])).editions.single;
      expect(grouped.files.length, 3);
      expect(grouped.possibleMatches, isEmpty);
      await shelf.prefer(grouped.id, contentEditionKey(pdf.contentHash));
      await shelf.separate(grouped.id, contentEditionKey(epub.contentHash));
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final separated = (await LibraryEditions(
        reopened,
      ).page(sources: [])).editions;
      expect(separated.length, 2);
      expect(separated.every((e) => e.possibleMatches.isEmpty), isTrue);
      expect(
        separated.singleWhere((e) => e.files.length == 2).preferred!.book!.id,
        pdf.id,
      );
    },
  );

  for (final title in ['Agent workflows', 'Working Copy']) {
    test(
      'copy-named imports corroborate $title without erasing its title',
      () async {
        await book(
          title: title,
          edition: null,
          language: null,
          name: '$title.epub',
        );
        await book(
          title: title,
          format: 'pdf',
          edition: null,
          language: null,
          name: '${title}_copy',
        );
        final grouped = (await shelf.page(sources: [])).editions.single;
        expect(grouped.files, hasLength(2));
        expect(grouped.possibleMatches, isEmpty);
      },
    );
  }

  test('coauthor punctuation does not split publisher exports', () async {
    final epub = await book(
      title: 'Amazon Web Services in Action',
      author: 'Michael Wittig Andreas Wittig',
      edition: null,
      language: 'en',
      name: 'Amazon_Web_Services_in_Action.epub',
    );
    final pdf = await book(
      title: 'Amazon Web Services in Action',
      author: 'Michael Wittig, Andreas Wittig',
      edition: null,
      language: null,
      format: 'pdf',
      name: 'Amazon_Web_Services_in_Action [from Manning Books].pdf',
    );
    final grouped = (await shelf.page(sources: [])).editions.single;
    expect(grouped.files.map((f) => f.book!.id), [epub.id, pdf.id]);
    expect(grouped.possibleMatches, isEmpty);
    expect(grouped.files.map((f) => f.author), [
      'Michael Wittig Andreas Wittig',
      'Michael Wittig, Andreas Wittig',
    ]);
  });

  test(
    'folder corroborates publication facts but does not replace them',
    () async {
      await book(
        edition: null,
        language: null,
        name: 'publisher.epub',
        folder: 'Agent workflows',
      );
      await book(
        edition: null,
        language: null,
        format: 'pdf',
        name: 'print.pdf',
        folder: 'Agent workflows',
      );
      await book(
        edition: null,
        language: null,
        author: 'Other Author',
        name: 'alternate.epub',
        folder: 'Agent workflows',
      );
      await book(
        edition: null,
        language: null,
        title: 'Another book',
        name: 'another.epub',
        folder: 'Agent workflows',
      );
      final entries = (await shelf.page(sources: [])).editions;
      expect(entries.length, 3);
      final automatic = entries.singleWhere((e) => e.files.length == 2);
      expect(automatic.possibleMatches.length, 1);
      expect(
        automatic.possibleMatches.values.single,
        contains(EditionMatchEvidence.metadataConflict),
      );
    },
  );

  test(
    'bad metadata suggests matching filenames without sharing identity',
    () async {
      await book(
        title: 'Elixir in Action',
        author: 'Saša Jurić',
        edition: null,
        name: 'Elixir_in_Action.epub',
      );
      await book(
        title: 'Elixir.book',
        author: 'Dottie',
        edition: null,
        format: 'pdf',
        name: 'Elixir_in_Action.pdf',
      );
      final entries = (await shelf.page(sources: [])).editions;
      expect(entries.length, 2);
      expect(entries.first.possibleMatches.keys, [entries.last.id]);
      expect(
        entries.first.possibleMatches.values.single,
        containsAll([
          EditionMatchEvidence.filename,
          EditionMatchEvidence.metadataConflict,
        ]),
      );
      await shelf.group(entries.first.id, entries.last.id, sources: []);
      final grouped = (await shelf.page(sources: [])).editions.single;
      expect(grouped.files.length, 2);
      expect(grouped.displayFile.title, 'Elixir in Action');
    },
  );

  test(
    'title and author alone with missing edition remain a suggestion',
    () async {
      await book(edition: null, language: null, name: 'publisher.epub');
      await book(
        edition: null,
        language: null,
        format: 'pdf',
        name: 'different.pdf',
      );
      await book(edition: null, language: null, name: 'book.epub');
      await book(
        edition: null,
        language: null,
        format: 'pdf',
        name: 'book.pdf',
      );
      final entries = (await shelf.page(sources: [])).editions;
      expect(entries.length, 4);
      final publisher = entries.singleWhere(
        (e) => e.files.single.name == 'publisher.epub',
      );
      expect(
        publisher.possibleMatches.values.every(
          (reasons) =>
              reasons.length == 1 &&
              reasons.contains(EditionMatchEvidence.title),
        ),
        isTrue,
      );
    },
  );

  test(
    'edition aliases agree while folder qualifiers and version numbers stay separate',
    () async {
      await book(
        edition: null,
        name: 'Agent_workflows_Second_Ed.epub',
        language: null,
      );
      await book(
        edition: null,
        name: 'Agent_workflows_2nd_Edition.pdf',
        format: 'pdf',
        language: null,
      );
      await book(
        edition: null,
        name: 'Agent_workflows.pdf',
        folder: 'Agent workflows, First Edition',
        format: 'pdf',
      );
      await book(
        edition: null,
        name: 'Agent_workflows_v1.epub',
        folder: 'Agent workflows',
      );
      await book(
        edition: null,
        name: 'Agent_workflows_v2.pdf',
        format: 'pdf',
        folder: 'Agent workflows',
      );
      final entries = (await shelf.page(sources: [])).editions;
      expect(entries.length, 4);
      final first = entries.singleWhere(
        (e) => e.displayFile.folderName?.contains('First Edition') ?? false,
      );
      expect(
        entries.singleWhere((e) => e.files.length == 2).possibleMatches,
        isNot(contains(first.id)),
      );
      final versions = entries
          .where((e) => e.displayFile.name.contains('_v'))
          .toList();
      expect(versions[0].canGroupWith(versions[1]), isFalse);
      expect(versions[0].possibleMatches, isNot(contains(versions[1].id)));
    },
  );

  test(
    'validated ISBN equivalents group but invalid IDs and UUIDs do not',
    () async {
      final a = await book(
        edition: null,
        language: null,
        identifiers: ['0-306-40615-2'],
      );
      final b = await book(
        format: 'pdf',
        edition: null,
        language: null,
        identifiers: ['urn:isbn:9780306406157'],
      );
      await book(
        edition: null,
        language: null,
        title: 'Contradictory title',
        identifiers: ['9780306406157'],
      );
      await book(
        edition: null,
        language: null,
        author: 'Another author',
        identifiers: ['9780306406157'],
      );
      await book(edition: null, identifiers: ['9780306406158']);
      await book(edition: null, identifiers: ['urn:uuid:9780306406157']);
      final result = await shelf.page(sources: []);
      expect(result.bookCount, 5);
      expect(
        result.editions
            .singleWhere((e) => e.files.length == 2)
            .files
            .map((f) => f.book!.id),
        [a.id, b.id],
      );
    },
  );

  test(
    'existing book metadata and meaningful title tokens are preserved',
    () async {
      final a = await book(edition: null, name: 'Agent_workflows.epub');
      final b = await book(
        edition: null,
        name: 'Agent_workflows.pdf',
        format: 'pdf',
      );
      await t.execute(
        'UPDATE books SET publication_metadata = NULL WHERE id IN (?, ?)',
        [a.id, b.id],
      );
      for (final title in [
        'Programming Elixir 1.6',
        'Programming Elixir 16',
        'C in Action',
        'C++ in Action',
      ]) {
        await book(title: title, edition: null, name: '$title.epub');
      }
      await book(
        title: 'Shared book',
        author: 'Ann Lee, Bo Tan',
        edition: null,
        name: 'Shared_book.epub',
      );
      await book(
        title: 'Shared book',
        author: 'Ann Tan, Bo Lee',
        edition: null,
        format: 'pdf',
        name: 'Shared_book.pdf',
      );
      final entries = (await shelf.page(sources: [])).editions;
      expect(entries.length, 7);
      expect(
        entries
            .singleWhere((e) => e.files.length == 2)
            .files
            .map((f) => f.book!.id),
        [a.id, b.id],
      );
    },
  );

  test('Unicode title tokens survive separator normalization', () async {
    final pairs = <List<int>>[];
    for (final token in [
      '第１巻',
      '第２巻',
      '\u{20000}',
      '\u{20001}',
      '½',
      '⅓',
      'ā',
      'ă',
      'C#',
      'C++',
      '1.6',
      '16',
      'e\u0301',
    ]) {
      final a = await book(title: '$token — Guide');
      final b = await book(title: '$token😀\tGuide', format: 'pdf');
      pairs.add([a.id, b.id]);
    }
    final entries = (await shelf.page(sources: [])).editions;
    expect(entries.length, pairs.length);
    for (final pair in pairs) {
      expect(
        entries
            .singleWhere((e) => e.files.any((f) => f.book!.id == pair.first))
            .files
            .map((f) => f.book!.id),
        unorderedEquals(pair),
      );
    }
  });

  test(
    'folder evidence persists through catalog, admission and reopening',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('dropbox', 'Dropbox');
      const entries = [
        LocationEntry(
          key: 'epub',
          name: 'publisher.epub',
          isDirectory: false,
          size: 20,
          folderName: 'Agent workflows',
        ),
        LocationEntry(
          key: 'pdf',
          name: 'print.pdf',
          isDirectory: false,
          size: 20,
          folderName: 'Agent workflows',
        ),
      ];
      await locations.scan('dropbox', generation, entries);
      for (final entry in entries) {
        await locations.savePreview(
          'dropbox',
          generation,
          entry,
          const BookMetadata(
            title: 'Agent workflows',
            author: 'Ada Lee',
            publication: PublicationMetadata(
              title: 'Agent workflows',
              contributors: ['Ada Lee'],
            ),
          ),
        );
      }
      final sources = [
        for (final entry in entries) (locationId: 'dropbox', key: entry.key),
      ];
      expect(
        (await shelf.page(sources: sources)).editions.single.files.length,
        2,
      );
      final admitted = await book(edition: null, language: null);
      await locations.admit(
        'dropbox',
        generation,
        entries.first,
        admitted.contentHash,
      );
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      expect(
        (await LibraryLocations(reopened).catalog()).single.entry.folderName,
        'Agent workflows',
      );
      final grouped = (await LibraryEditions(
        reopened,
      ).page(sources: sources)).editions.single;
      expect(grouped.files.length, 2);
      expect(
        grouped.files.every((file) => file.folderName == 'Agent workflows'),
        isTrue,
      );
    },
  );

  test(
    'subset queries retain preferences and validate hidden members',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('dropbox', 'Dropbox');
      const entry = LocationEntry(
        key: 'first',
        name: 'Agent_workflows_First_Edition.epub',
        isDirectory: false,
        size: 20,
      );
      const locator = (locationId: 'dropbox', key: 'first');
      await locations.scan('dropbox', generation, [entry]);
      final unknown = await book(edition: null, embedded: false);
      final second = await book(format: 'pdf');
      final entries = (await shelf.page(sources: [locator])).editions;
      final original = entries.singleWhere(
        (e) => e.files.any((f) => f.book?.id == unknown.id),
      );
      final other = entries.singleWhere(
        (e) => e.files.any((f) => f.book?.id == second.id),
      );
      final source = entries.singleWhere((e) => e.files.single.locator != null);
      await shelf.group(source.id, original.id, sources: [locator]);
      await shelf.prefer(original.id, source.files.single.key);
      final subset = (await shelf.page(sources: [])).editions;
      expect(subset.singleWhere((e) => e.id == original.id).files.length, 1);
      expect(
        (await shelf.page(
          sources: [locator],
        )).editions.singleWhere((e) => e.id == original.id).preferred?.locator,
        locator,
      );
      for (final sources in [
        <BookLocator>[],
        [locator],
      ]) {
        await expectLater(
          shelf.group(original.id, other.id, sources: sources),
          throwsA(isA<CoreException>()),
        );
      }
      final full = (await shelf.page(sources: [locator])).editions;
      expect(full.length, 2);
      expect(full.singleWhere((e) => e.id == original.id).files.length, 2);
      expect(
        full.singleWhere((e) => e.id == other.id).files.single.book?.id,
        second.id,
      );
    },
  );

  test(
    'manual grouping, chosen file and separation survive a reopened store',
    () async {
      final a = await book(edition: null, embedded: false);
      final b = await book(format: 'pdf', edition: null);
      var entries = (await shelf.page(sources: [])).editions;
      final one = entries.singleWhere((e) => e.files.single.book!.id == a.id);
      final two = entries.singleWhere((e) => e.files.single.book!.id == b.id);
      await shelf.group(two.id, one.id, sources: []);
      await shelf.prefer(one.id, contentEditionKey(b.contentHash));
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final persisted = LibraryEditions(reopened);
      final grouped = (await persisted.page(sources: [])).editions.single;
      expect(grouped.preferred!.book!.id, b.id);
      await persisted.separate(grouped.id, contentEditionKey(b.contentHash));
      entries = (await shelf.page(sources: [])).editions;
      expect(entries.length, 2);
      expect((await persisted.page(sources: [])).bookCount, 2);
    },
  );

  test(
    'unopened source membership survives verified admission but not changed bytes',
    () async {
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('dropbox', 'Dropbox');
      const entry = LocationEntry(
        key: 'id:one',
        name: 'Agent_workflows.epub',
        isDirectory: false,
        size: 20,
        revision: 'r1',
      );
      await locations.scan('dropbox', generation, [entry]);
      const locator = (locationId: 'dropbox', key: 'id:one');
      final pdf = await book(format: 'pdf', edition: null);
      final before = await shelf.page(sources: [locator]);
      final source = before.editions.singleWhere(
        (e) => e.files.single.locator != null,
      );
      final target = before.editions.singleWhere(
        (e) => e.files.single.book != null,
      );
      expect(source.displayFile.title, 'Agent workflows');
      await shelf.group(source.id, target.id, sources: [locator]);
      await shelf.prefer(target.id, source.files.single.key);
      final admitted = await book(edition: null, embedded: false);
      await locations.admit('dropbox', generation, entry, admitted.contentHash);
      final after = (await shelf.page(sources: [])).editions.single;
      expect(after.id, target.id);
      expect(after.preferred!.book!.id, admitted.id);
      expect(after.preferred!.name, 'Agent_workflows.epub');
      expect(after.files.map((f) => f.book!.id), contains(pdf.id));
      const changed = LocationEntry(
        key: 'id:one',
        name: 'Agent_workflows.epub',
        isDirectory: false,
        size: 21,
        revision: 'r2',
      );
      await locations.scan('dropbox', generation, [changed]);
      expect((await shelf.page(sources: [locator])).bookCount, 2);
    },
  );

  test('verified publication facts override a provisional group', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const entry = LocationEntry(
      key: 'id:unknown',
      name: 'Agent_workflows.pdf',
      isDirectory: false,
      size: 20,
      revision: 'r1',
    );
    const locator = (locationId: 'dropbox', key: 'id:unknown');
    await locations.scan('dropbox', generation, [entry]);
    await locations.savePreview(
      'dropbox',
      generation,
      entry,
      const BookMetadata(),
    );
    final first = await book(edition: '1');
    final before = (await shelf.page(sources: [locator])).editions;
    final original = before.singleWhere((e) => e.files.single.book != null);
    final preview = before.singleWhere((e) => e.files.single.locator != null);
    await shelf.group(preview.id, original.id, sources: [locator]);
    await shelf.prefer(original.id, preview.files.single.key);

    final second = await book(format: 'pdf', edition: '2');
    expect(
      await locations.admit('dropbox', generation, entry, second.contentHash),
      isFalse,
    );
    expect(await locations.catalog(), isEmpty);
    final reopened = await Store.open(t.store.path);
    addTearDown(reopened.close);
    final groups = (await LibraryEditions(reopened).page(sources: [])).editions;
    expect(groups.length, 2);
    expect(
      groups.singleWhere((e) => e.id == original.id).files.single.book?.id,
      first.id,
    );
    expect(groups.singleWhere((e) => e.id == original.id).preferred, isNull);
    final verified = groups.singleWhere((e) => e.id != original.id);
    expect(verified.files.single.book?.id, second.id);
    expect(
      verified.canGroupWith(groups.firstWhere((e) => e.id == original.id)),
      isFalse,
    );
  });

  test('an unverifiable revision cannot transfer a preview decision', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const entry = LocationEntry(
      key: 'id:unknown',
      name: 'Agent_workflows.epub',
      isDirectory: false,
      size: 20,
    );
    const locator = (locationId: 'dropbox', key: 'id:unknown');
    await locations.scan('dropbox', generation, [entry]);
    await book(edition: null, embedded: false);
    final before = (await shelf.page(sources: [locator])).editions;
    final original = before.singleWhere((e) => e.files.single.book != null);
    final preview = before.singleWhere((e) => e.files.single.locator != null);
    await shelf.group(preview.id, original.id, sources: [locator]);
    final verified = await book(edition: null, embedded: false);
    expect(
      await locations.admit(
        'dropbox',
        generation,
        entry,
        verified.contentHash,
        inheritPreview: false,
      ),
      isFalse,
    );
    expect((await shelf.page(sources: [])).bookCount, 2);
  });

  test('verified copies cannot bridge two confirmed groups', () async {
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('dropbox', 'Dropbox');
    const entry = LocationEntry(
      key: 'id:copy',
      name: 'Agent_workflows.epub',
      isDirectory: false,
      size: 20,
      revision: 'r1',
    );
    const locator = (locationId: 'dropbox', key: 'id:copy');
    await locations.scan('dropbox', generation, [entry]);
    final original = await book(edition: null, embedded: false);
    final companion = await book(format: 'pdf', edition: null, embedded: false);
    final other = await book(format: 'pdf', edition: null, embedded: false);
    final all = (await shelf.page(sources: [locator])).editions;
    String containing(Book book) => all
        .singleWhere(
          (edition) => edition.files.any((file) => file.book?.id == book.id),
        )
        .id;
    final preview = all.singleWhere((e) => e.files.single.locator != null);
    await shelf.group(
      containing(companion),
      containing(original),
      sources: [locator],
    );
    await shelf.group(preview.id, containing(other), sources: [locator]);
    await expectLater(
      locations.admit('dropbox', generation, entry, original.contentHash),
      throwsA(isA<CoreException>()),
    );
    final groups = (await shelf.page(sources: [locator])).editions;
    expect(groups.length, 2);
    expect(
      groups
          .singleWhere((e) => e.id == containing(original))
          .files
          .map((f) => f.book?.id),
      [original.id, companion.id],
    );
    expect(
      groups
          .singleWhere((e) => e.id == containing(other))
          .files
          .any((f) => f.locator == locator),
      isTrue,
    );
  });

  test(
    'an edition member with an unknown fingerprint hides only its own notes',
    () async {
      final epub = await book(edition: null, identifiers: ['9780306406157']);
      final pdf = await book(
        format: 'pdf',
        edition: null,
        identifiers: ['urn:isbn:9780306406157'],
      );
      final other = await book(
        title: 'Independent',
        author: 'Someone else',
        identifiers: ['9780140449136'],
      );
      final annotations = Annotations(t.store);
      for (final (bookId, body) in [
        (epub.id, 'EPUB note'),
        (pdf.id, 'PDF note'),
        (other.id, 'Other note'),
      ]) {
        await annotations.createNote(bookId, const BookAnchor(), body);
      }
      final grouped = await shelf.page(sources: []);
      expect(grouped.editions.where((e) => e.files.length == 2), hasLength(1));
      // As a later Shōsai might save the PDF's; this schema refuses to write it.
      await t.store.transaction((db) {
        db.execute('PRAGMA ignore_check_constraints = ON');
        db.execute(
          '''UPDATE annotation_document_versions SET fingerprint_version = 2
           WHERE content_hash = ?''',
          [pdf.contentHash],
        );
        db.execute('PRAGMA ignore_check_constraints = OFF');
      });

      // Read while the two files are still one edition.
      final notes = (await annotations.libraryNotes()).books;
      expect(
        {for (final book in notes) ...book.notes.map((n) => n.body)},
        {'EPUB note', 'Other note'},
      );
      final found = await shelf.page(sources: [], query: 'Independent');
      expect(found.editions.expand((e) => e.files).map((f) => f.book!.id), [
        other.id,
      ]);
      expect(await shelf.page(sources: []), isA<EditionPage>());
      await expectLater(
        annotations.summary(pdf.id),
        throwsCoreError(CoreErrorKind.unsupported),
      );
    },
  );
}

/// A location holding [files], which lists no revisions.
final class _Bytes implements LibraryLocation {
  _Bytes(this.id, this.files);

  @override
  final String id;
  final Map<String, List<int>> files;
  int reads = 0;

  /// Runs once a read has delivered its bytes, before the read ends.
  Future<void> Function()? afterRead;

  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) async* {
    reads += 1;
    yield files[key]!.sublist(start, end);
    await afterRead?.call();
  }

  @override
  Future<LocationEntry> stat(
    String key, {
    CancellationToken? cancellation,
  }) async => LocationEntry(
    key: key,
    name: key,
    isDirectory: false,
    size: files[key]!.length,
  );

  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();

  @override
  Future<LocationEntry> write(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();
}
