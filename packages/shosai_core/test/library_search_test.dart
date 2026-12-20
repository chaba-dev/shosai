import 'dart:convert';

import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

const _chapter = 'OEBPS/chapter1.xhtml';

/// A book's unit texts, as a format engine would supply them.
final class _Text implements UnitTextSource {
  _Text(this.units);

  final List<String?> units;

  @override
  int get unitCount => units.length;

  @override
  Future<UnitText?> unitText(
    int unit, {
    CancellationToken? cancellation,
  }) async => switch (units[unit]) {
    final text? => UnitText(text, resourcePath: _chapter),
    null => null,
  };
}

void main() {
  late TempLibrary t;
  late Annotations annotations;
  late LibrarySearch search;
  var books = 0;

  /// Each book's text by id, and the books [reader] opened.
  final texts = <int, List<String?>>{};
  final opened = <int>[];
  final failing = <int, Exception>{};

  Future<void> reader(Book book, Future<void> Function(UnitTextSource) read) {
    opened.add(book.id);
    if (failing[book.id] case final error?) return Future.error(error);
    return read(_Text(texts[book.id]!));
  }

  Future<int> book(
    String format,
    List<String?> text, {
    String title = 'Book',
    String? lastRead,
  }) async {
    final hash = (++books).toRadixString(16).padLeft(64, 'c');
    final path = '/books/$hash.$format';
    final id = await t.execute(
      '''INSERT INTO books (title, format, file_path, storage_kind,
           original_path, content_hash, file_size, last_read)
         VALUES (?, ?, ?, 'referenced', ?, ?, 0, ?)''',
      [title, format, path, path, hash, lastRead],
    );
    texts[id] = text;
    return id;
  }

  Future<List<BookTextHits>> searchText(String query, {int? bookId}) =>
      search.text(query, bookId: bookId, read: reader).toList();

  setUp(() async {
    t = await TempLibrary.create();
    annotations = Annotations(t.store);
    search = LibrarySearch(
      t.store,
      textVersions: const {BookFormat.epub: 'epub-1', BookFormat.pdf: 'pdf-1'},
    );
    texts.clear();
    opened.clear();
    failing.clear();
  });

  test(
    'per kind, a correction replaces the catalog, which replaces the file',
    () async {
      const taxonomy = [
        (id: 'romance', kind: 'genre', labelEn: 'Romance', labelJa: '恋愛'),
        (id: 'mystery', kind: 'genre', labelEn: 'Mystery', labelJa: '推理'),
        (id: 'children', kind: 'audience', labelEn: 'Children', labelJa: '児童'),
        (id: 'adult', kind: 'audience', labelEn: '18+', labelJa: '18+'),
        (id: 'novel', kind: 'form', labelEn: 'Novel', labelJa: '長編小説'),
        (id: 'comic', kind: 'form', labelEn: 'Comic', labelJa: 'コミック'),
      ];
      final a = await book('epub', ['x'], title: 'A');
      final b = await book('epub', ['x'], title: 'B');
      for (final (id, catalog) in [
        // The catalog gives a genre and an audience, and no form.
        (
          a,
          {
            'ids': ['mystery', 'children'],
            'kinds': ['genre', 'audience'],
          },
        ),
        (b, null),
      ]) {
        await t.execute(
          'UPDATE books SET publication_metadata = ? WHERE id = ?',
          [
            jsonEncode({
              'genres': [
                {
                  'source': 'file',
                  'ids': ['romance', 'adult', 'novel'],
                },
                if (catalog != null)
                  {
                    'source': 'catalog',
                    'taxonomy_version': 1,
                    'book_id': 'w',
                    ...catalog,
                  },
              ],
            }),
            id,
          ],
        );
      }
      var index = await search.genreIndex(taxonomy);
      expect(index.books[a], ['mystery', 'children', 'novel']);
      expect(index.books[b], ['romance', 'adult', 'novel']);
      final hash = (await t.library.get(a))!.contentHash;
      // The reader says A has no genre and is a comic; its audience is
      // still the catalog's.
      await t.execute(
        'INSERT INTO genre_corrections (file_key, kind, ids) VALUES (?, ?, ?), (?, ?, ?)',
        ['hash:$hash', 'genre', '[]', 'hash:$hash', 'form', '["comic"]'],
      );
      index = await search.genreIndex(taxonomy);
      expect(index.books[a], ['children', 'comic']);
      expect(index.matching(['mystery']), isEmpty);
      expect(index.matching(['romance']), {b});
      expect(index.matching(['children', 'comic']), {a});
      expect(
        {for (final v in index.facets([]).values) v.id: v.books},
        {'romance': 1, 'children': 1, 'adult': 1, 'novel': 1, 'comic': 1},
      );
    },
  );

  test(
    'genre scopes count books, OR within kinds and AND between kinds',
    () async {
      const taxonomy = [
        (id: 'romance', kind: 'genre', labelEn: 'Romance', labelJa: '恋愛'),
        (id: 'mystery', kind: 'genre', labelEn: 'Mystery', labelJa: '推理'),
        (id: 'shonen', kind: 'audience', labelEn: 'Shōnen', labelJa: '少年'),
        (id: 'adult', kind: 'audience', labelEn: '18+', labelJa: '18+'),
        (id: 'comic', kind: 'form', labelEn: 'Comic', labelJa: 'コミック'),
        (id: 'novel', kind: 'form', labelEn: 'Novel', labelJa: '長編小説'),
      ];
      final a = await book('epub', ['needle'], title: 'Match A');
      final b = await book('pdf', ['needle'], title: 'Match B');
      final c = await book('epub', ['needle'], title: 'Match C');
      final untagged = await book('pdf', ['needle'], title: 'Match D');
      for (final (id, ids) in [
        (a, ['romance', 'mystery', 'shonen', 'comic']),
        (b, ['mystery', 'novel']),
        (c, ['romance', 'adult', 'novel']),
      ]) {
        await t.execute(
          'UPDATE books SET publication_metadata = ? WHERE id = ?',
          [
            jsonEncode({
              'genres': [
                {'source': 'file', 'ids': ids},
              ],
            }),
            id,
          ],
        );
      }
      await annotations.createNote(a, const BookAnchor(), 'needle needle');
      await annotations.createNote(c, const BookAnchor(), 'needle');
      final deleted = await annotations.createNote(
        b,
        const BookAnchor(),
        'gone',
      );
      await annotations.delete(b, deleted.id);
      final index = await search.genreIndex(taxonomy);
      expect(index.matching([]), {a, b, c, untagged});
      expect(index.matching(['romance', 'mystery']), {a, b, c});
      expect(index.matching(['romance', 'novel']), {c});
      expect(index.matching(['unknown', 'romance']), isEmpty);
      const mergedKinds = {'catalog-only': 'genre'};
      expect(
        index.matching(['romance', 'catalog-only'], genreKinds: mergedKinds),
        {a, c},
      );
      final unavailable = index.facets([
        'catalog-only',
      ], genreKinds: mergedKinds);
      expect(unavailable.books, 0);
      expect(unavailable.values.singleWhere((v) => v.id == 'romance').books, 2);
      expect(index.facets(['unknown']).values, isEmpty);
      final facets = index.facets(['romance', 'novel']);
      expect(facets.books, 1);
      expect(
        {for (final v in facets.values) v.id: v.books},
        {'romance': 1, 'mystery': 1, 'adult': 1, 'comic': 1, 'novel': 1},
      );
      // The query's matching books constrain every facet, even its own kind.
      expect(index.facets(['romance'], matchingBooks: {a, b}).books, 1);
      final hidden = await search.genreIndex(taxonomy, hideAdult: true);
      expect(hidden.matching(['romance']), {a});
      expect(hidden.facets([]).values.any((v) => v.id == 'adult'), isFalse);
      final notes = await search.genreIndex(taxonomy, notesOnly: true);
      expect(notes.matching([]), {a, c});
      expect(await search.matchingNoteBooks('needle', bookIds: {a, b}), {a});
      // Filter before paging or reading text, not after a page/hit limit.
      final page = await t.library.page(bookIds: {a, b}, limit: 1);
      final next = await t.library.page(bookIds: {a, b}, limit: 1, offset: 1);
      expect({page.books.single.id, next.books.single.id}, {a, b});
      expect(page.hasMore, isTrue);
      expect(next.hasMore, isFalse);
      final hits = await search
          .text('needle', bookIds: {a}, read: reader)
          .toList();
      expect(hits.map((hit) => hit.book.id), [a]);
      expect(opened, [a]);
      expect(
        (await search.notes('needle', bookIds: {c})).map((hit) => hit.book.id),
        [c],
      );
      expect((await t.library.page(bookIds: {})).books, isEmpty);
    },
  );

  test(
    'title counts use literal shelf matching without a page limit',
    () async {
      final ids = <int>{};
      for (var i = 0; i < 120; i++) {
        ids.add(await book('cbz', [], title: '100%_\\code literal $i'));
      }
      final author = await book('pdf', [], title: 'Other');
      await t.execute('UPDATE books SET author = ? WHERE id = ?', [
        'A contributor',
        author,
      ]);
      await book('epub', [], title: '100xxxcode');
      expect(await search.matchingTitleBooks(r'%_\code'), ids);
      expect(await search.matchingTitleBooks('LITERAL'), ids);
      expect(await search.matchingTitleBooks('contributor'), {author});
      expect(await search.matchingTitleBooks('absent'), isEmpty);
      // Comic metadata participates, but comics have no searchable text.
      expect(await searchText('literal'), isEmpty);
    },
  );

  test(
    'passage counts include late books, reuse saved text and honor scope',
    () async {
      final selected = <int>{};
      final expected = <int>{};
      for (var i = 0; i < 105; i++) {
        final id = await book(i.isEven ? 'epub' : 'pdf', [
          i % 3 == 0 ? 'Straße needle' : 'Other text',
        ]);
        selected.add(id);
        if (i % 3 == 0) expected.add(id);
      }
      await book('epub', ['needle']); // Outside the selected scope.
      selected.add(await book('cbz', ['needle'])); // No searchable text.
      final missing = await book('pdf', ['needle']);
      selected.add(missing);
      failing[missing] = const CoreException(
        CoreErrorKind.inaccessible,
        'Missing',
      );
      expect(
        await search.matchingTextBooks(
          'needle',
          bookIds: selected,
          read: reader,
        ),
        expected,
      );
      expect(
        await search.matchingTextBooks(
          'NEEDLE',
          bookIds: selected,
          read: reader,
        ),
        expected,
      );
      expect(
        await search.matchingTextBooks(
          'straße',
          bookIds: selected,
          read: reader,
        ),
        expected,
      );
      expect(
        await search.matchingTextBooks(
          'absent',
          bookIds: selected,
          read: reader,
        ),
        isEmpty,
      );
      // Every accessible document is opened once, not once per count query.
      expect(opened.where((id) => id != missing).length, 105);
      await expectLater(
        search.matchingTextBooks(
          'needle',
          bookIds: selected,
          read: reader,
          cancellation: CancellationToken()..cancel(),
        ),
        throwsCoreError(CoreErrorKind.cancelled),
      );
    },
  );

  group('notes', () {
    test('finds quotes and bodies across books, recent first', () async {
      const text = 'The STRASSE runs north.';
      final older = await book(
        'epub',
        [text],
        title: 'Older',
        lastRead: '2026-01-01T00:00:00.000Z',
      );
      final newer = await book(
        'pdf',
        ['page'],
        title: 'Newer',
        lastRead: '2026-02-01T00:00:00.000Z',
      );
      final highlight = await annotations.create(
        older,
        const EpubTextSelection(
          spineIndex: 0,
          resourcePath: _chapter,
          text: text,
          start: 4,
          end: 11,
        ),
        body: 'Look up the straße',
      );
      final whole = await annotations.createNote(
        older,
        const BookAnchor(),
        'A Straße novel',
      );
      final page = await annotations.createNote(
        newer,
        const PdfPageAnchor(0),
        'Map of the strasse',
      );
      await annotations.createNote(newer, const BookAnchor(), 'Unrelated');
      final gone = await annotations.createNote(
        newer,
        const PdfPageAnchor(1),
        'strasse, deleted',
      );
      await annotations.delete(newer, gone.id);

      final found = await search.notes('straße');

      expect(found.map((b) => b.book.title), ['Newer', 'Older']);
      expect(found[0].hits.map((h) => h.note.id), [page.id]);
      expect(found[0].hits.single.matches, [
        const NoteMatch(NoteField.body, 11, 7),
      ]);
      // The book note first, then the highlight.
      expect(found[1].hits.map((h) => h.note.id), [whole.id, highlight.id]);
      expect(found[1].hits[1].matches, [
        const NoteMatch(NoteField.quote, 0, 7),
        const NoteMatch(NoteField.body, 12, 6),
      ]);

      final scoped = await search.notes('strasse', bookId: older);
      expect(scoped.single.book.id, older);
      expect(await search.notes(''), isEmpty);
      expect(await search.notes('nowhere'), isEmpty);
    });

    test('stops reading notes once the results are full', () async {
      /// Copy book [id]'s one note until it has [count].
      Future<void> fill(int id, int count) => t.execute(
        '''WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n
             WHERE i < ?2)
           INSERT INTO annotations (id, version_id, format, kind,
             anchor_version, body)
           SELECT printf('%08d-0000-4000-8000-%012d', ?1, i), a.version_id,
             a.format, a.kind, a.anchor_version, a.body
           FROM annotations a, n
           JOIN annotation_document_versions v ON v.id = a.version_id
           JOIN books b ON b.content_hash = v.content_hash
           WHERE b.id = ?1''',
        [id, count - 1],
      );

      final recent = await book(
        'epub',
        [],
        lastRead: '2026-02-01T00:00:00.000Z',
      );
      await annotations.createNote(recent, const BookAnchor(), 'match');
      await fill(recent, maxLibraryNoteHits);
      final laterMatch = await book('epub', []);
      await annotations.createNote(laterMatch, const BookAnchor(), 'match');
      expect(
        await search.matchingNoteBooks('match', bookIds: {recent, laterMatch}),
        {recent, laterMatch},
      );
      expect(
        (await search.notes('match', bookIds: {laterMatch})).single.book.id,
        laterMatch,
      );
      // Older books hold more notes than one search reads.
      for (var index = 0; index < 65; index++) {
        final older = await book('epub', []);
        await annotations.createNote(older, const BookAnchor(), 'other');
        await fill(older, maxAnnotationsPerDocument);
      }

      final found = await search.notes('match');

      expect(found.single.book.id, recent);
      expect(found.single.hits, hasLength(maxLibraryNoteHits));
    });

    test('observes cancellation while the notes are read', () async {
      final cancellation = CancellationToken();
      final pending = search.notes('needle', cancellation: cancellation);
      cancellation.cancel();

      await expectLater(pending, throwsCoreError(CoreErrorKind.cancelled));
    });

    test('a query over its limit is refused', () async {
      await expectLater(
        search.notes('x' * 5000),
        throwsCoreError(CoreErrorKind.limitExceeded),
      );
    });
  });

  group('text', () {
    test('reads a book once, then searches its saved text', () async {
      final epub = await book('epub', [
        'Café one',
        null,
        'two CAFÉ',
      ], lastRead: '2026-01-01T00:00:00.000Z');
      final pdf = await book('pdf', [
        'no match here',
        'café',
      ], lastRead: '2026-02-01T00:00:00.000Z');
      await book('epub', ['nothing']);

      final first = await searchText('café');

      expect(first.map((b) => b.book.id), [pdf, epub]);
      expect(first[0].matches.map((m) => (m.unit, m.offset, m.length)), [
        (1, 0, 4),
      ]);
      expect(first[1].matches.map((m) => (m.unit, m.offset)), [(0, 0), (2, 4)]);
      expect(first[1].more, isFalse);
      expect(first[1].partial, isFalse);
      expect(opened, hasLength(3));
      expect(await t.count('book_texts'), 3);

      opened.clear();
      final second = await searchText('two');
      expect(opened, isEmpty);
      expect(second.single.book.id, epub);
      expect(second.single.matches.single.context, 'two CAFÉ');

      final scoped = await searchText('café', bookId: epub);
      expect(scoped.single.book.id, epub);
    });

    test('a changed text version reads the book again', () async {
      await book('epub', ['words']);
      await searchText('words');
      opened.clear();

      final updated = LibrarySearch(
        t.store,
        textVersions: const {BookFormat.epub: 'epub-2'},
      );
      final found = await updated.text('words', read: reader).toList();

      expect(found, hasLength(1));
      expect(opened, hasLength(1));
      expect(await t.count('book_texts'), 1);
    });

    test('a book that cannot be read is reported and skipped', () async {
      final missing = await book('epub', [
        'word',
      ], lastRead: '2026-02-01T00:00:00.000Z');
      final kept = await book('epub', ['word']);
      failing[missing] = const CoreException.notFound('The file is missing.');

      final found = await searchText('word');

      expect(found.map((b) => (b.book.id, b.error?.kind)), [
        (missing, CoreErrorKind.notFound),
        (kept, null),
      ]);
      expect(await t.count('book_texts'), 1);

      failing[kept] = Exception('engine failure');
      failing[missing] = Exception('engine failure');
      final again = await searchText('word');
      // The kept book's text is saved; the other still fails.
      expect(again.map((b) => (b.book.id, b.error?.kind)), [
        (missing, CoreErrorKind.inaccessible),
        (kept, null),
      ]);
    });

    test('keeps the first matches and what one search covers', () async {
      final many = await book('epub', [
        List.filled(maxLibraryTextMatchesPerBook + 1, 'a').join(' '),
      ]);
      final large = await book('pdf', [
        'needle ${'x' * (maxLibraryTextBytes - 100)}',
        'needle ${'y' * 200}',
      ]);

      final found = await searchText('a', bookId: many);
      expect(found.single.matches, hasLength(maxLibraryTextMatchesPerBook));
      expect(found.single.more, isTrue);

      final partial = await searchText('needle', bookId: large);
      expect(partial.single.matches.map((m) => m.unit), [0]);
      expect(partial.single.partial, isTrue);
      final saved = await searchText('needle', bookId: large);
      expect(saved.single.partial, isTrue);
    });

    test('a book searched in part is reported without matches', () async {
      final large = await book('pdf', [
        'x' * (maxLibraryTextBytes - 100),
        'needle ${'y' * 200}',
      ]);

      for (final pass in ['read', 'saved']) {
        final [hits] = await searchText('needle', bookId: large);
        expect(hits.matches, isEmpty, reason: pass);
        expect(hits.partial, isTrue, reason: pass);
      }
      expect(opened, [large]);

      // A first unit past the limit leaves nothing saved but the book.
      final first = await book('pdf', ['needle ${'x' * maxLibraryTextBytes}']);
      for (final pass in ['read', 'saved']) {
        final [hits] = await searchText('needle', bookId: first);
        expect(hits.matches, isEmpty, reason: pass);
        expect(hits.partial, isTrue, reason: pass);
      }
      expect(opened, [large, first]);
    });

    test('a removed book forgets its saved text', () async {
      final removed = await book('epub', ['gone']);
      await book('epub', ['kept']);
      await searchText('gone');
      await t.execute('DELETE FROM books WHERE id = ?', [removed]);

      await searchText('kept');

      expect(await t.count('book_texts'), 1);
      expect(await t.count('book_text_units'), 1);
    });

    test('observes cancellation', () async {
      await book('epub', ['word']);
      final cancellation = CancellationToken()..cancel();

      await expectLater(
        search.text('word', read: reader, cancellation: cancellation).toList(),
        throwsCoreError(CoreErrorKind.cancelled),
      );
      expect(opened, isEmpty);
    });

    test('text versions are checked', () {
      expect(
        () => LibrarySearch(t.store, textVersions: const {BookFormat.pdf: ''}),
        throwsCoreError(CoreErrorKind.invalidRequest),
      );
    });
  });
}
