import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'library/editions.dart';
import 'store/store.dart';

/// Writes a portable snapshot of user records to an app-owned staging file.
/// This is not a database backup. Explicit projections keep device locations,
/// connection data and derived caches out of the export.
Future<void> writeUserDataExport(Store store, String stagingPath) =>
    store.read((db) {
      // The store serializes this app's requests. A deferred read transaction
      // also keeps one snapshot if another desktop instance writes meanwhile.
      db.execute('BEGIN');
      try {
        final file = File(stagingPath).openSync(mode: FileMode.write);
        try {
          file.writeStringSync('{"version":1');
          for (final MapEntry(key: name, value: query) in _sections.entries) {
            file.writeStringSync(',"$name":[');
            final statement = db.prepare(query);
            try {
              var separator = '';
              final cursor = statement.selectCursor();
              while (cursor.moveNext()) {
                final row = _portableRecord(cursor.current);
                file.writeStringSync('$separator${jsonEncode(row)}');
                separator = ',';
              }
            } finally {
              statement.close();
            }
            file.writeStringSync(']');
          }
          file.writeStringSync('}\n');
        } finally {
          file.closeSync();
        }
      } finally {
        db.execute('ROLLBACK');
      }
    });

// Series identities can contain raw publication identifiers. Hash them
// consistently across decisions, including the IDs in nested lists.
String _seriesId(String value) => sha256.convert(utf8.encode(value)).toString();

Map<String, Object?> _portableRecord(Map<String, Object?> row) => {
  for (final MapEntry(:key, :value) in row.entries)
    key: switch ((key, value)) {
      ('publication', final String encoded) => _publication(encoded),
      ('series_id', final String id) => _seriesId(id),
      (
        'series_ids' || 'covers' || 'suppressed' || 'suppressed_comicinfo',
        final String encoded,
      ) =>
        [
          for (final id in (jsonDecode(encoded) as List).cast<String>())
            _seriesId(id),
        ],
      ('creators' || 'ids', final String encoded) => jsonDecode(encoded),
      _ => value,
    },
};

Map<String, Object?> _publication(String encoded) {
  final facts = PublicationMetadata.decode(encoded);
  return {
    'title': facts.title,
    'contributors': facts.contributors,
    'language': facts.language,
    'edition': facts.edition,
    'volume': facts.volume,
    'comic_series': facts.comicSeries,
    'comic_number': facts.comicNumber,
    'comic_manga': facts.comicManga,
    if (facts.epubSeries case final series?)
      'epub_series': [
        for (final s in series)
          {'source': s.source.name, 'name': s.name, 'position': s.position},
      ],
    if (facts.genreStrings case final strings?)
      'genre_strings': [
        for (final entry in strings)
          if (!RegExp(
            r'^(?:[a-zA-Z][a-zA-Z0-9+.-]*:|[/\\])',
          ).hasMatch(entry.value.trimLeft()))
            {'field': entry.field.name, 'value': entry.value},
      ],
    if (facts.genres case final genres?)
      'genres': {'taxonomy_version': genres.taxonomyVersion, 'ids': genres.ids},
  };
}

const _sections = {
  'books': '''
    SELECT content_hash, title, author, format, display_name, progress,
           date_added, last_read, publication_metadata AS publication
    FROM books ORDER BY id''',
  'shelfMembers': '''
    SELECT m.edition_id, substr(m.file_key, 6) AS content_hash, m.manual,
           CAST(m.file_key IS e.preferred_key AS INTEGER) AS preferred
    FROM shelf_members m JOIN shelf_editions e ON e.id = m.edition_id
    WHERE length(m.file_key) = 69 AND m.file_key GLOB 'hash:*'
      AND substr(m.file_key, 6) NOT GLOB '*[^0-9a-f]*'
    ORDER BY m.edition_id, m.file_key''',
  'seriesNames': '''
    SELECT id AS series_id, name, created_at FROM series_names ORDER BY id''',
  'seriesGivenNames': '''
    SELECT series_id, name, json_array(series_id) AS series_ids, given_at
    FROM series_given_names ORDER BY series_id''',
  'seriesFileCorrections': '''
    SELECT substr(file_key, 6) AS content_hash, series_id, removed, decided,
           covers, suppressed, suppressed_comicinfo FROM series_file_corrections
    WHERE length(file_key) = 69 AND file_key GLOB 'hash:*'
      AND substr(file_key, 6) NOT GLOB '*[^0-9a-f]*'
    ORDER BY file_key, series_id''',
  'seriesAccepted': '''
    SELECT identity AS series_id, accepted_at FROM series_accepted ORDER BY identity''',
  'seriesAliases': '''
    SELECT identity AS series_id, json_array(target) AS series_ids
    FROM series_aliases ORDER BY identity''',
  'seriesRunsJoined': '''
    SELECT identity AS series_id, joined_at FROM series_runs_joined ORDER BY identity''',
  'seriesRunsMerged': '''
    SELECT name, creators, accepted FROM series_runs_merged ORDER BY name, creators''',
  'collections': '''
    SELECT id, name, created_at, sort, sort_descending
    FROM collections ORDER BY id''',
  'collectionMembers': '''
    SELECT collection_id, substr(file_key, 6) AS content_hash, position
    FROM collection_members ORDER BY collection_id, position, file_key''',
  'catalogAcquisitions': '''
    SELECT content_hash, source_id, source_edition_id, book_id, acquired_at
    FROM catalog_acquisitions ORDER BY content_hash''',
  'genreCorrections': '''
    SELECT substr(file_key, 6) AS content_hash, kind, ids, decided_at
    FROM genre_corrections ORDER BY file_key, kind''',
  'bookmarks': '''
    SELECT id, content_hash, unit, location_offset, title, color, created_at
    FROM bookmarks ORDER BY id''',
  'pendingBookmarkNotes': '''
    SELECT content_hash, unit, location_offset, note AS body, created_at
    FROM pending_bookmark_notes ORDER BY id''',
  'annotations': '''
    SELECT a.id, v.document_id, v.content_hash, v.title, a.format, a.kind,
           a.original_quote AS quote, a.body, a.color,
           a.epub_spine_index, a.epub_scalar_start, a.epub_scalar_end,
           a.pdf_page, a.pdf_char_start, a.pdf_char_end,
           CASE WHEN a.pdf_rectangles IS NOT NULL THEN hex(a.pdf_rectangles)
           END AS pdf_rectangles_f32le_hex,
           a.created_at, a.modified_at
    FROM annotations a JOIN annotation_document_versions v ON a.version_id = v.id
    WHERE a.deleted_at IS NULL ORDER BY a.id''',
  'readingPositions': '''
    SELECT content_hash, unit, location_offset, zoom, pdf_y, pdf_x, pdf_fit,
           right_to_left, two_pages, continuous, manual_zoom, updated_at
    FROM reading_state ORDER BY content_hash''',
  'readerPreferences': '''
    SELECT key, value FROM preferences WHERE key IN (
      'reader.mode', 'reader.theme', 'reader.epub_font_size',
      'reader.epub_line_spacing', 'reader.pdf_zoom', 'reader.pdf_fit',
      'reader.pages', 'reader.comics_direction', 'reader.animations',
      'reader.page_turn', 'reader.progress', 'reader.zones_hint_dismissed'
    ) ORDER BY key''',
};
