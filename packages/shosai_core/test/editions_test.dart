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

  Future<Book> book({
    String title = 'Agent workflows',
    String author = 'Ada Lee',
    String format = 'epub',
    String? edition = '2',
    String? language = 'en',
    String? volume,
    String? comicSeries,
    String? comicNumber,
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
          contributors: embedded ? [author] : [],
          identifiers: identifiers,
          edition: edition,
          language: language,
          volume: volume,
          comicSeries: comicSeries,
          comicNumber: comicNumber,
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
    await book(format: 'pdf', genres: ['romance', 'adult']);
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
    expect(chapters.chapterPositions.values, ['1']);
    expect(chapters.bookCount, 1);
    // A creator-less candidate with an adult chapter is not offered either.
    for (final (issue, genres) in [
      ('1', null),
      ('2', ['adult']),
    ]) {
      await book(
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
  });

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
    expect(chapterPage.chapterPositions.values.take(3), ['1.02', '1.10', '3']);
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
    expect(tail.chapterPositions.values.last, 'Annual');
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
      expect(chapters.chapterPositions.values, [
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
      expect(before.seriesCandidates.map((c) => (c.name, c.run, c.bookCount)), [
        ('ナルト NARUTO', null, 3),
        ('ナルト NARUTO', '2', 2),
      ]);
      final candidate = before.seriesCandidates.first;
      expect(
        (await shelf.page(
          sources: [],
          groupSeries: true,
          offset: 1,
        )).seriesCandidates,
        isEmpty,
      );

      await shelf.acceptSeries(candidate.id);
      final reopened = await Store.open(t.store.path);
      addTearDown(reopened.close);
      final other = LibraryEditions(reopened);
      // A rebuild of the derived tables keeps the decision.
      await t.execute('UPDATE edition_page_state SET dirty = 1');
      final after = await other.page(sources: [], groupSeries: true);
      expect(after.seriesCandidates.map((c) => c.run), ['2']);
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
      expect(chapters.chapterPositions.values, ['2', '10', '466.0']);
      expect(chapters.seriesCandidates, isEmpty);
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
      expect(ungrouped.seriesCandidates.map((c) => (c.id, c.bookCount)), [
        (candidate.id, 4),
        (before.seriesCandidates.last.id, 2),
      ]);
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
      )).seriesCandidates;
      expect(runs.map((c) => c.run), ['2', '3']);
      await other.aliasSeries(runs.last.id, runs.first.id);
      final aliased = await other.page(sources: [], groupSeries: true);
      expect(aliased.seriesCandidates, isEmpty);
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
