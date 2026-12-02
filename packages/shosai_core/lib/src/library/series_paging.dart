part of 'editions.dart';

/// The shelf's bounded projection of a series. Chapter records are not part
/// of this value; opening it pages [LibraryEditions.page] by [id].
final class SeriesSummary {
  const SeriesSummary(
    this.id,
    this.name,
    this.assignedCount,
    this.memberCount,
    this.finishedCount,
  );

  final String id;
  final String name;
  final int assignedCount;
  final int memberCount;
  final int finishedCount;
}

String? _seriesText(String value) {
  try {
    return caseFold(normalizeQuoteV1(value));
  } on CoreException catch (error) {
    if (error.kind != CoreErrorKind.limitExceeded) rethrow;
    return null;
  }
}

String? _comicIdentity(PublicationMetadata facts) {
  final name = _seriesText(facts.comicSeries ?? '');
  final run = _seriesText(facts.volume ?? '');
  if (name == null || name.isEmpty || run == null) return null;
  final normalizedCreators = facts.contributors.map(_seriesText).toList();
  if (normalizedCreators.contains(null)) return null;
  final creators =
      normalizedCreators.nonNulls.where((s) => s.isNotEmpty).toSet().toList()
        ..sort();
  if (creators.isEmpty) return null;
  return jsonEncode(['comicinfo', name, creators, run]);
}

final _decimal = RegExp(r'^([+-]?)([0-9]*)(?:\.([0-9]+))?$');

// Exact decimal ordering for arbitrarily long ComicInfo issue numbers. A
// terminator makes the digit complement reverse fractional prefixes too.
String? _decimalKey(String? raw) {
  if (raw == null) return null;
  final match = _decimal.firstMatch(raw.trim());
  if (match == null || (match[2]!.isEmpty && match[3] == null)) return null;
  final whole = match[2]!.replaceFirst(RegExp(r'^0+'), '');
  final fraction = (match[3] ?? '').replaceFirst(RegExp(r'0+$'), '');
  final magnitude =
      '${whole.length.toString().padLeft(6, '0')}$whole.$fraction';
  if (match[1] != '-' || (whole.isEmpty && fraction.isEmpty)) {
    return '1$magnitude';
  }
  return '0${String.fromCharCodes(magnitude.codeUnits.map((c) => 126 - c))}~';
}

bool _differentComicIssues(PublicationMetadata a, PublicationMetadata b) {
  final leftSeries = a.comicSeries == null ? null : _seriesText(a.comicSeries!);
  final rightSeries = b.comicSeries == null
      ? null
      : _seriesText(b.comicSeries!);
  if (leftSeries != null && rightSeries != null && leftSeries != rightSeries) {
    return true;
  }
  final left = a.comicNumber;
  final right = b.comicNumber;
  return left != null &&
      right != null &&
      (_decimalKey(left) ?? _seriesText(left) ?? left) !=
          (_decimalKey(right) ?? _seriesText(right) ?? right);
}

void _saveSeriesEvidence(Database db, BookEdition edition, String title) {
  final evidence = <String, List<EditionFile>>{};
  for (final file in edition.files) {
    if (file.publication.comicSeries == null) continue;
    if (_comicIdentity(file.publication) case final String identity) {
      (evidence[identity] ??= []).add(file);
    }
  }
  for (final entry in evidence.entries) {
    final files = entry.value;
    final numbers = files
        .map((f) => f.publication.comicNumber)
        .nonNulls
        .toSet();
    final keys = numbers.map((n) => _decimalKey(n) ?? 'unknown:$n').toSet();
    final sorted = numbers.toList()..sort();
    final position = sorted.isEmpty ? null : sorted.join(' / ');
    final lastRead = edition.files
        .map((f) => f.book?.lastRead)
        .nonNulls
        .fold<String?>(
          null,
          (latest, value) =>
              latest == null || latest.compareTo(value) < 0 ? value : latest,
        );
    db.execute(
      '''INSERT INTO series_evidence VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
      [
        edition.id,
        entry.key,
        files.first.publication.comicSeries,
        _normalized(files.first.publication.comicSeries!),
        keys.length == 1 ? sorted.first : position,
        keys.length == 1 ? _decimalKey(sorted.first) : null,
        _sortBytes(title),
        files.map((f) => f.key).reduce((a, b) => a.compareTo(b) < 0 ? a : b),
        lastRead,
        edition.files.any((f) => (f.book?.progress ?? 0) >= 1) ? 1 : 0,
      ],
    );
  }
}

// Rebuild only the derived series projection after edition membership changes.
// No edition payload is decoded and no chapter list leaves the Store worker.
void _reconcileSeries(Database db) {
  if (db.select('''SELECT 1 FROM edition_page_state, series_generation
      WHERE generation != value''').isEmpty) {
    return;
  }
  db.execute('''
    DELETE FROM series_chapters;
    DELETE FROM series_cards;
    DELETE FROM series_standalone;
    INSERT INTO series_chapters
    WITH chapters AS (SELECT coalesce(a.target, e.identity) AS series_id, e.edition_id,
           CASE WHEN count(DISTINCT e.position_key) <= 1 AND
                     count(DISTINCT e.position) FILTER (WHERE e.position_key IS NULL) = 0
                THEN min(e.position) ELSE group_concat(DISTINCT e.position) END AS position,
           CASE WHEN count(DISTINCT e.position_key) = 1 AND
                     count(DISTINCT e.position) FILTER (WHERE e.position_key IS NULL) = 0
                THEN min(e.position_key) END AS sort_position,
           min(e.first_title) AS title, min(e.content_key) AS content_key,
           max(e.last_read) AS last_read, max(e.finished) AS finished
    FROM series_evidence e LEFT JOIN series_aliases a ON a.identity = e.identity
    GROUP BY 1, 2)
    SELECT series_id, edition_id, position, sort_position, sort_position IS NULL,
      title, content_key, last_read, finished FROM chapters;
  ''');
  db.execute('''
    CREATE TEMP TABLE IF NOT EXISTS series_assignment (
        edition_id TEXT PRIMARY KEY, series_id TEXT NOT NULL);
    DELETE FROM series_assignment;
    INSERT INTO series_assignment
    WITH counts AS (
      SELECT series_id, count(*) AS members FROM series_chapters GROUP BY series_id
    ), names AS (
      SELECT coalesce(a.target, e.identity) AS id, min(e.name) AS name
      FROM series_evidence e LEFT JOIN series_aliases a ON a.identity = e.identity GROUP BY 1
    ), ranked AS (
      SELECT c.edition_id, c.series_id, row_number() OVER (
        PARTITION BY c.edition_id ORDER BY counts.members DESC, names.name, c.series_id) AS rank
      FROM series_chapters c JOIN counts USING (series_id) JOIN names ON names.id = c.series_id
    ) SELECT edition_id, series_id FROM ranked WHERE rank = 1;
    INSERT INTO series_cards
    WITH names AS (
      SELECT coalesce(a.target, e.identity) AS id, min(e.name) AS name
      FROM series_evidence e LEFT JOIN series_aliases a ON a.identity = e.identity GROUP BY 1
    ), ranked AS (
      SELECT c.*, p.recent, count(*) OVER series AS assigned,
        sum(c.finished) OVER series AS read_count, max(p.recent) OVER series AS shelf_recent,
        first_value(p.author) OVER chapter_order AS first_author,
        first_value(p.missing_author) OVER chapter_order AS first_missing_author,
        row_number() OVER (series ORDER BY c.last_read DESC,
          c.missing_position, c.position_key, c.title, c.content_key, c.edition_id) AS cover_rank
      FROM series_assignment a JOIN series_chapters c USING (series_id, edition_id)
      JOIN edition_pages p ON p.id = c.edition_id
      WINDOW series AS (PARTITION BY c.series_id), chapter_order AS (
        series ORDER BY c.missing_position, c.position_key, c.title, c.content_key, c.edition_id)
    ) SELECT r.series_id, n.name, r.edition_id, r.assigned,
        (SELECT count(*) FROM series_chapters c WHERE c.series_id = r.series_id),
        r.read_count, CAST(lower(n.name) AS BLOB), r.first_author, r.first_missing_author, r.shelf_recent
      FROM ranked r JOIN names n ON n.id = r.series_id WHERE r.cover_rank = 1 AND r.assigned >= 2;
    INSERT INTO series_standalone
      SELECT p.id, p.title, p.author, p.missing_author, p.recent FROM edition_pages p
      WHERE NOT EXISTS (SELECT 1 FROM series_assignment a JOIN series_cards s
        ON s.id = a.series_id WHERE a.edition_id = p.id);
    UPDATE series_generation SET value = (SELECT generation FROM edition_page_state);
  ''');
  // Match the edition shelf's UTF-16 sort keys, including non-ASCII names.
  for (final row in db.select('SELECT id, name FROM series_cards')) {
    db.execute('UPDATE series_cards SET title = ? WHERE id = ?', [
      _sortBytes(_seriesText(row['name'] as String)!),
      row['id'],
    ]);
  }
}
