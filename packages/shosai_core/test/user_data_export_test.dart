import 'dart:convert';
import 'dart:io';

import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

void main() {
  test('the versioned export includes user records, not device data', () async {
    final t = await TempLibrary.create();
    final book = await t.importBook(
      t.copyFixture('sample.pdf', 'private-source-path/document.pdf'),
    );
    final hash = book.contentHash;
    await Bookmarks(t.store).toggle(book.id, 2, title: '目印');
    await Annotations(t.store).createNote(book.id, const BookAnchor(), '私のノート');
    await ReadingState(
      t.store,
    ).save(book.id, const ReadingPosition(unit: 3, pdfY: 48), unitCount: 8);
    await ReaderSettingsStore(t.store).save(
      const ReaderSettings(theme: ReaderTheme.dark, zonesHintDismissed: true),
    );
    final removedHash = 'a' * 64;
    const date = '2024-06-23T12:00:00.000Z';
    await t.execute(
      '''INSERT INTO pending_bookmark_notes
      (content_hash, unit, location_offset, note, created_at) VALUES (?, ?, ?, ?, ?)''',
      [removedHash, 7, 145, 'Note from a removed document', date],
    );
    const privateIdentifier = 'https://private.example/location';
    await t.execute('UPDATE books SET publication_metadata = ? WHERE id = ?', [
      const PublicationMetadata(
        contributors: ['A contributor'],
        identifiers: [privateIdentifier],
        language: 'ja',
        edition: 'second',
        volume: '12',
        genreStrings: [
          (field: GenreField.subject, value: 'History'),
          (field: GenreField.subject, value: privateIdentifier),
        ],
        genres: (
          taxonomyVersion: 2,
          aliases: 'internal-alias-table',
          ids: ['history'],
        ),
        otherGenres: [
          {'source': 'unknown', 'url': privateIdentifier},
        ],
      ).encode(),
      book.id,
    ]);
    final series = jsonEncode(['identifier', privateIdentifier, [], '']);
    await t.execute('INSERT INTO series_given_names VALUES (?, ?, ?, ?)', [
      series,
      'My series name',
      'my series name',
      date,
    ]);
    await t.execute(
      '''INSERT INTO series_file_corrections
      (file_key, series_id, removed, decided) VALUES (?, ?, 0, 5), (?, ?, 0, 6)''',
      ['hash:$hash', series, 'source:private-locator-sentinel', series],
    );
    await t.execute('INSERT INTO preferences (key, value) VALUES (?, ?)', [
      'reader.unapproved_key',
      'private-preference-sentinel',
    ]);
    await t.library.recordCatalogAcquisition(hash, (
      sourceId: 'gutenberg',
      editionId: '1342:epub3.images',
      bookId: 'gutenberg:1342',
    ));
    await t.execute(
      'INSERT INTO genre_corrections (file_key, kind, ids) VALUES (?, ?, ?)',
      ['hash:$hash', 'genre', '["mystery","humor"]'],
    );
    final collection = await LibraryCollections(
      LibraryEditions(t.store),
    ).createCollection('To read', files: ['hash:$hash']);

    final output = File(t.path('export.json'));
    await writeUserDataExport(t.store, output.path);
    final text = await output.readAsString();
    final data = jsonDecode(text) as Map<String, dynamic>;
    Map<String, dynamic> first(String key) =>
        (data[key] as List).single as Map<String, dynamic>;

    expect(data['version'], 1);
    expect(first('books'), containsPair('content_hash', hash));
    expect(
      first('books')['publication'],
      allOf(
        containsPair('contributors', ['A contributor']),
        containsPair('language', 'ja'),
        containsPair('edition', 'second'),
        containsPair('volume', '12'),
        containsPair('genre_strings', [
          {'field': 'subject', 'value': 'History'},
        ]),
        containsPair('genres', {
          'taxonomy_version': 2,
          'ids': ['history'],
        }),
      ),
    );
    final seriesId = first('seriesGivenNames')['series_id'];
    expect(seriesId, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(first('seriesGivenNames'), containsPair('name', 'My series name'));
    expect(first('seriesGivenNames'), containsPair('series_ids', [seriesId]));
    expect(
      first('seriesFileCorrections'),
      allOf(
        containsPair('series_id', seriesId),
        containsPair('content_hash', hash),
      ),
    );
    expect(first('collections'), containsPair('name', 'To read'));
    expect(
      first('collectionMembers'),
      containsPair('collection_id', collection),
    );
    expect(
      first('catalogAcquisitions'),
      allOf(
        containsPair('content_hash', hash),
        containsPair('source_id', 'gutenberg'),
        containsPair('source_edition_id', '1342:epub3.images'),
        containsPair('book_id', 'gutenberg:1342'),
      ),
    );
    expect(
      first('genreCorrections'),
      allOf(
        containsPair('content_hash', hash),
        containsPair('kind', 'genre'),
        containsPair('ids', ['mystery', 'humor']),
      ),
    );
    expect(first('bookmarks'), containsPair('title', '目印'));
    expect(first('pendingBookmarkNotes'), {
      'content_hash': removedHash,
      'unit': 7,
      'location_offset': 145,
      'body': 'Note from a removed document',
      'created_at': date,
    });
    expect(first('annotations'), containsPair('body', '私のノート'));
    expect(first('readingPositions'), containsPair('unit', 3));
    expect(
      data['readerPreferences'],
      contains(
        allOf(
          containsPair('key', 'reader.theme'),
          containsPair('value', 'dark'),
        ),
      ),
    );
    expect(
      data['readerPreferences'],
      contains(
        allOf(
          containsPair('key', 'reader.zones_hint_dismissed'),
          containsPair('value', 'true'),
        ),
      ),
    );
    expect(text, isNot(contains('private-source-path')));
    expect(text, isNot(contains('private-preference-sentinel')));
    expect(text, isNot(contains('private-locator-sentinel')));
    expect(text, isNot(contains(privateIdentifier)));
    for (final key in ['cover', 'file_path', 'original_path']) {
      expect(first('books'), isNot(contains(key)));
    }
  });
}
