part of 'editions.dart';

// Persistent prototype read model. Cache rows and invalidation triggers commit
// with their source writes, including writes made by another Store connection.
void _reconcilePages(
  Database db,
  Set<String>? allowed,
  List<String>? locations,
) {
  _preparePages(db);
  final state = db.select('SELECT * FROM edition_page_state').single;
  final scope = jsonEncode(
    locations == null
        ? ['lazy-files', allowed!.toList()]
        : ['lazy-locations', locations],
  );
  final dirty = db.select(
    'SELECT location, locator FROM edition_page_dirty LIMIT 501',
  );
  var rebuild = state['dirty'] == 1;
  if (!rebuild && state['scope'] != scope) {
    final old = jsonDecode(state['scope'] as String) as List;
    if (locations != null || old[0] != 'lazy-files') {
      rebuild = true;
    } else {
      final previous = (old[1] as List).cast<String>().toSet();
      final changed = {
        for (final row in dirty) jsonEncode([row['location'], row['locator']]),
      };
      rebuild =
          previous.difference(allowed!).any((key) => !changed.contains(key)) ||
          allowed.difference(previous).any((key) => !changed.contains(key));
    }
  }
  if (!rebuild && dirty.isNotEmpty) {
    rebuild =
        state['all_visible'] != 1 ||
        dirty.length > 500 ||
        !_updateSourceComponents(db, allowed, locations, dirty);
  }
  if (rebuild) {
    allowed ??= {
      for (final source in LibraryLocations.catalogKeysInTransaction(
        db,
        locations!,
      ))
        jsonEncode([source.locationId, source.key]),
    };
    final editions = _snapshot(db, allowed, includePossibleMatches: false);
    db.execute(
      'DELETE FROM edition_pages; DELETE FROM edition_page_files; '
      'DELETE FROM edition_page_keys; DELETE FROM edition_page_search;',
    );
    _savePageEditions(db, editions);
    var visibleSources = 0;
    for (final edition in editions) {
      visibleSources += edition.files.where((f) => f.locator != null).length;
    }
    final sources = db
        .select('''SELECT count(*) FROM library_source_files f
      JOIN library_locations l ON l.id = f.location_id WHERE l.removed = 0''')
        .single
        .columnAt(0);
    db.execute(
      'UPDATE edition_page_state SET all_visible = ?, book_count = ?',
      [visibleSources == sources ? 1 : 0, editions.length],
    );
  }
  final rederive = _rederiveSeriesEvidence(db, rebuilt: rebuild);
  // Internal membership writes fired invalidation triggers too. Clear them
  // only after every affected cached row is in the same transaction.
  if (rebuild || rederive || dirty.isNotEmpty || state['scope'] != scope) {
    db.execute('DELETE FROM edition_page_dirty');
    db.execute(
      '''UPDATE edition_page_state
      SET dirty = 0, scope = ?, generation = generation + 1''',
      [scope],
    );
  }
}

/// The gaps each shelf of a manga series names (RFD 24), from its volume
/// and chapter members' unit, position and sort key: the whole numbers
/// missing between the numbered members of each unit, none among the
/// chapters when the series has volumes, numbered or not. A position that
/// is not exactly a whole number, such as 1.5, is a member but neither makes
/// nor closes a gap. Positions are read digit by digit, never rounded.
Map<SeriesUnit, SeriesGaps> _seriesGaps(Iterable<Row> rows) {
  final numbers = <SeriesUnit, Set<BigInt>>{};
  final units = <SeriesUnit>{};
  for (final row in rows) {
    final unit = SeriesUnit.values.byName(row['unit'] as String);
    units.add(unit);
    if (row['position_key'] == null) continue;
    final raw = row['position'] as String;
    // Only whole positions count. An EPUB component sequence such as 2.0
    // must not close the gap at integer 2 by being read as a decimal.
    if (row['position_key'] != _decimalKey(raw)) continue;
    if (_wholePosition(raw) case final value?) {
      (numbers[unit] ??= {}).add(value);
    }
  }
  final gaps = <SeriesUnit, SeriesGaps>{};
  for (final MapEntry(key: unit, value: present) in numbers.entries) {
    if (unit == SeriesUnit.chapter && units.contains(SeriesUnit.volume)) {
      continue;
    }
    final sorted = present.toList()..sort();
    final ranges = <(BigInt, BigInt)>[];
    var missing = BigInt.zero;
    for (var i = 1; i < sorted.length; i++) {
      final between = sorted[i] - sorted[i - 1] - BigInt.one;
      if (between <= BigInt.zero) continue;
      missing += between;
      if (ranges.length < seriesGapRanges) {
        ranges.add((sorted[i - 1] + BigInt.one, sorted[i] - BigInt.one));
      }
    }
    if (missing > BigInt.zero) {
      gaps[unit] = SeriesGaps(List.unmodifiable(ranges), missing);
    }
  }
  return gaps;
}

/// The non-negative whole number [raw] is, read by the grammar of the sort
/// key ([_decimalKey]), so every spelling of one value gives one number:
/// `0`, `.0`, `+.00` and `-0.0` are all zero. Null for a fraction or a
/// negative number.
BigInt? _wholePosition(String raw) {
  final match = _decimal.firstMatch(raw.trim());
  if (match == null || (match[2]!.isEmpty && match[3] == null)) return null;
  if ((match[3] ?? '').replaceAll('0', '').isNotEmpty) return null;
  final value = BigInt.parse(match[2]!.isEmpty ? '0' : match[2]!);
  return match[1] == '-' && value != BigInt.zero ? null : value;
}

// An edition is adult when the audience that stands for any of its files,
// opened or not, is adult. A file is known by its content as
// [EditionFile.contentHash] knows it: the opened book's hash (element 7 of
// the book at element 14), else a hash key (element 0), else the verified
// digest (element 15); its publication is element 8, an unopened file's
// preview. Series tables carry no payload, so every shelf filters by
// edition id. A series is hidden whole when any of its chapters is adult.
//
// Hide 18+ reads every edition's files, so the ids are remembered in a TEMP
// table of this connection until the shelf's generation moves on, which
// every change to the pages advances, or the reader's audience corrections
// change, however they were written. A TEMP table owns no stored schema; a
// rolled-back write rolls it back too.
String _adultIds(Database db) {
  if (!_adultRemembered(db)) {
    db.execute('''CREATE TEMP TABLE IF NOT EXISTS edition_pages_adult
      (id TEXT PRIMARY KEY) WITHOUT ROWID''');
    db.execute('''CREATE TEMP TABLE IF NOT EXISTS edition_pages_adult_at
      (generation INTEGER, corrections TEXT)''');
    // Forget the generation first: a failure part way leaves nothing that
    // looks current.
    db.execute('DELETE FROM temp.edition_pages_adult_at');
    db.execute('DELETE FROM temp.edition_pages_adult');
    db.execute('INSERT INTO temp.edition_pages_adult $_adultEditionsLive');
    db.execute('''INSERT INTO temp.edition_pages_adult_at
      SELECT generation, $_audienceCorrections FROM edition_page_state''');
  }
  return 'SELECT id FROM temp.edition_pages_adult';
}

/// The adult editions worked out from the pages, for a query that asks about
/// few editions or none, so a shelf with Hide 18+ off builds no remembered
/// set.
final _adultEditionsLive = '''SELECT id FROM edition_pages WHERE EXISTS (
    SELECT 1 FROM json_each(payload, '\$[3]') f
    WHERE ${adultFileSql(_fileContentKeySql, "json(f.value ->> '\$[8]')")})''';

bool _adultRemembered(Database db) =>
    db
        .select(
          "SELECT 1 FROM sqlite_temp_schema WHERE name = 'edition_pages_adult_at'",
        )
        .isNotEmpty &&
    db.select('''SELECT 1 FROM temp.edition_pages_adult_at
      WHERE generation = (SELECT generation FROM edition_page_state)
        AND corrections IS $_audienceCorrections''').isNotEmpty;

/// Every audience correction the reader made, as one value: a handful of
/// hand edits, cheap to compare on each read.
const _audienceCorrections =
    '''(SELECT group_concat(file_key || ids, ';') FROM (SELECT file_key, ids
      FROM genre_corrections WHERE kind = 'audience' ORDER BY file_key))''';

const _fileContentKeySql = '''('hash:' || coalesce(f.value ->> '\$[14][7]',
      CASE WHEN f.value ->> '\$[0]' GLOB 'hash:*'
        THEN substr(f.value ->> '\$[0]', 6) END,
      f.value ->> '\$[15]'))''';

/// The WHERE terms one shelf applies to its editions, and whether it folds
/// series into cards. Pages and [SeriesCorrections.shelfBooks] share it.
({List<String> conditions, List<Object?> arguments, bool folds}) _shelfFilter(
  Database db,
  String query,
  BookFormat? format,
  bool hideAdult, {
  required bool groupSeries,
  required String? seriesId,
  bool newOnly = false,
}) {
  final needle = _normalized(query);
  final conditions = <String>[if (hideAdult) 'id NOT IN (${_adultIds(db)})'];
  final arguments = <Object?>[];
  if (format != null) {
    conditions.add('(formats & ?) != 0');
    arguments.add(1 << format.index);
  }
  if (needle.isNotEmpty) {
    // Preserve arbitrary normalized substring matching, including punctuation
    // and CJK. FTS token matching would silently change this contract.
    conditions.add(
      'id IN (SELECT id FROM edition_page_search WHERE instr(text, ?) > 0)',
    );
    arguments.add(needle);
  }
  // Under New, series stay folded while Group series is on (RFD 29).
  final folds = groupSeries && needle.isEmpty && format == null;
  if (folds || seriesId != null || needle.isNotEmpty) _reconcileSeries(db);
  if (needle.isNotEmpty) {
    conditions[conditions.length - 1] =
        '(${conditions.last} OR ${_seriesNameMatch('id')})';
    arguments.addAll([needle, needle, needle, needle]);
  }
  // The New filter (RFD 29) keeps the New books. A store from before the
  // New mark has nothing New.
  if (newOnly) {
    conditions.add(db.userVersion < 44 ? '0' : 'id IN ($_newEditionIds)');
  }
  return (conditions: conditions, arguments: arguments, folds: folds);
}

/// Series named by the normalized filter, bound three times.
const _matchingSeriesIds =
    '''SELECT coalesce(a.target, e.identity) FROM series_evidence e
        LEFT JOIN series_aliases a USING (identity) WHERE instr(e.search_name, ?) > 0
        UNION SELECT id FROM series_names WHERE instr(search_name, ?) > 0
        UNION SELECT series_id FROM series_given_names
          WHERE instr(search_name, ?) > 0''';

/// Whether the edition [id] asserts or is in a series whose name holds the
/// filter; takes the normalized filter four times. Needs series_chapters.
String _seriesNameMatch(String id) =>
    '''($id IN (SELECT edition_id FROM series_evidence WHERE instr(search_name, ?) > 0) OR
      $id IN (SELECT edition_id FROM series_chapters WHERE series_id IN ($_matchingSeriesIds)))''';

/// The editions on the shelf that are New (RFD 29): one holding a listed
/// file that is New, or a book whose bytes are New. Read live, as New
/// changes without changing what the shelf holds.
final _newEditionIds =
    '''SELECT pf.id FROM edition_page_files pf
    WHERE (pf.location, pf.locator) IN (${LibraryLocations.newFilesSql})
    UNION SELECT m.edition_id FROM shelf_members m
    WHERE m.file_key IN (SELECT 'hash:' || digest
      FROM (${LibraryLocations.newContentSql}))''';

/// How many New books each series card on a folded shelf folds, by series
/// id; cards with none are left out. A New book folded into a card is not
/// standalone, and counts on the card it is assigned to: of its series
/// cards, the one with the most chapters, then by name and id. Read from the
/// persisted fold, as another connection may have folded the shelf.
Map<String, int> _newSeriesCards(Database db) {
  if (db.userVersion < 44) return const {};
  return {
    for (final row in db.select('''WITH fresh AS MATERIALIZED (
        SELECT id FROM ($_newEditionIds)
        WHERE id NOT IN (SELECT id FROM series_standalone)
      ), ranked AS (
        SELECT c.series_id, row_number() OVER (PARTITION BY c.edition_id
            ORDER BY s.member_count DESC, s.name, s.id) AS rank
        FROM series_chapters c JOIN series_cards s ON s.id = c.series_id
        WHERE c.edition_id IN (SELECT id FROM fresh)
      ) SELECT series_id, count(*) FROM ranked WHERE rank = 1
      GROUP BY series_id'''))
      row.columnAt(0) as String: row.columnAt(1) as int,
  };
}

/// How many New books each card in [editions] shows: one for a New book,
/// and for a series card the New books it folds; cards with none are left
/// out.
Map<String, int> _newCards(
  Database db,
  List<BookEdition> editions,
  Map<String, SeriesSummary> series,
  Map<String, int> newSeries,
) {
  // The New mark arrived at schema 44. Stores open migrated, so only upgrade
  // tests that build an older shelf with this code page one without it.
  if (db.userVersion < 44) return const {};
  // A book card is New when a file it shows is: a collection's card shows
  // only its member files.
  final files = [
    for (final e in editions)
      if (!series.containsKey(e.id))
        for (final f in e.files)
          [e.id, f.locator?.locationId, f.locator?.key, f.book?.contentHash],
  ];
  final result = <String, int>{
    for (final row in db.select(
      '''SELECT DISTINCT value ->> 0 FROM json_each(?1) j
      WHERE EXISTS (SELECT 1 FROM library_source_files f
          WHERE f.location_id = j.value ->> 1 AND f.locator_key = j.value ->> 2
            AND ${LibraryLocations.isNewFileSql})
        OR (j.value ->> 3) IN (${LibraryLocations.newContentSql})''',
      [jsonEncode(files)],
    ))
      row.columnAt(0) as String: 1,
  };
  if (series.isEmpty) return result;
  for (final MapEntry(key: card, value: summary) in series.entries) {
    if (newSeries[summary.id] case final count?) result[card] = count;
  }
  return result;
}

/// How many cards in the library are New (RFD 29), before series fold and
/// any format, text or New filter; hidden adult books ([adultIds]) are not
/// counted.
int _newCount(Database db, String? adultIds) {
  if (db.userVersion < 44) return 0;
  return db
          .select(
            '''SELECT count(*) FROM edition_pages WHERE id IN ($_newEditionIds)
            ${adultIds == null ? '' : 'AND id NOT IN ($adultIds)'}''',
          )
          .single
          .columnAt(0)
      as int;
}

/// When the New files on the shelf arrived, by connection, latest first
/// (RFD 29): listed files, and files admitted before the reader opened them,
/// from the [permitted] connections. Files of hidden adult books ([adultIds])
/// are left out. A connection whose New files have no added time is listed
/// with none, last.
List<NewArrivals> _newArrivals(
  Database db,
  List<String> permitted,
  String? adultIds,
) {
  const minuteSql = "strftime('%Y-%m-%dT%H:%M:00Z', added_at)";
  final visible = '''SELECT id FROM edition_pages WHERE id IN ($_newEditionIds)
      ${adultIds == null ? '' : 'AND id NOT IN ($adultIds)'}''';
  final rows = db.select(
    '''WITH arrived AS MATERIALIZED (
      SELECT DISTINCT location_id AS location, $minuteSql AS minute
      FROM library_source_files
      WHERE (location_id, locator_key) IN (${LibraryLocations.newFilesSql})
        AND (location_id, locator_key) IN (
          SELECT location, locator FROM edition_page_files
          WHERE id IN ($visible))
      UNION SELECT location_id, $minuteSql FROM library_source_admissions
      WHERE location_id IN (SELECT value FROM json_each(?1))
        AND content_hash IN (${LibraryLocations.newContentSql})
        AND 'hash:' || content_hash IN (
          SELECT file_key FROM shelf_members WHERE edition_id IN ($visible))
    ), ranked AS (
      SELECT location, minute,
        row_number() OVER (PARTITION BY location ORDER BY minute DESC) AS rank,
        count(minute) OVER (PARTITION BY location) AS total,
        min(minute) OVER (PARTITION BY location) AS first,
        max(minute) OVER (PARTITION BY location) AS last
      FROM arrived
    ) SELECT location, minute, total, first FROM ranked
    WHERE rank <= $newArrivalTimes
    ORDER BY last DESC NULLS LAST, location, rank''',
    [jsonEncode(permitted)],
  );
  // In order of the rows: latest arrival first.
  final times = <String, List<DateTime>>{};
  final firsts = <String, (DateTime?, bool)>{};
  for (final row in rows) {
    final location = row.columnAt(0) as String;
    final listed = times[location] ??= [];
    if (row.columnAt(1) case final String minute) {
      listed.add(DateTime.parse(minute));
    }
    firsts[location] ??= (
      switch (row.columnAt(3)) {
        final String first => DateTime.parse(first),
        _ => null,
      },
      (row.columnAt(2) as int) <= newArrivalTimes,
    );
  }
  return [
    for (final MapEntry(key: location, value: listed) in times.entries)
      NewArrivals(
        location,
        List.unmodifiable(listed),
        first: firsts[location]!.$1,
        complete: firsts[location]!.$2,
      ),
  ];
}

EditionPage _indexedPage(
  Database db,
  Set<String>? allowed,
  List<String>? locations,
  String query,
  BookFormat? format,
  LibrarySort sort,
  int limit,
  int offset,
  bool hideAdult,
  bool includePossibleMatches, {
  required bool groupSeries,
  required bool offerSeries,
  required String? seriesId,
  required List<String> offeredSeries,
  required bool newOnly,
}) {
  _reconcilePages(db, allowed, locations);
  final (:conditions, :arguments, :folds) = _shelfFilter(
    db,
    query,
    format,
    hideAdult,
    groupSeries: groupSeries,
    seriesId: seriesId,
    newOnly: newOnly,
  );
  // Offers name series to group, so the first unfiltered page of All books
  // makes them whether or not it folds series into cards.
  final offers =
      offerSeries &&
      seriesId == null &&
      offset == 0 &&
      _normalized(query).isEmpty &&
      format == null &&
      !newOnly;
  if (offers && !folds) _reconcileSeries(db);
  final adultIds = hideAdult ? _adultIds(db) : '';
  final order = switch (sort) {
    LibrarySort.recent => 'recent DESC, title, id',
    LibrarySort.author => 'missing_author, author, title, id',
    LibrarySort.title => 'title, id',
  };
  // Read once for the cards the shelf lists and the counts they show.
  final newSeries = folds ? _newSeriesCards(db) : const <String, int>{};
  final rows = seriesId != null
      ? db.select(
          '''SELECT p.payload, c.position, c.unit, NULL AS series_id
          FROM series_chapters c JOIN edition_pages p ON p.id = c.edition_id
          WHERE c.series_id = ? ${conditions.isEmpty ? '' : 'AND ${conditions.join(' AND ')}'}
          ORDER BY c.unit_rank, c.missing_position, c.position_key, c.title, c.content_key, c.edition_id
          LIMIT ? OFFSET ?''',
          [seriesId, ...arguments, limit + 1, offset],
        )
      : db.select(
          '''WITH visible AS MATERIALIZED (
      SELECT id AS edition_id, NULL AS series_id, title, author, missing_author, recent, id
      FROM ${folds ? 'series_standalone' : 'edition_pages'}
      ${conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}'}
      ${folds ? '''UNION ALL
        SELECT representative, id, title, author, missing_author, recent, id FROM series_cards
        WHERE 1 ${hideAdult ? 'AND id NOT IN (SELECT series_id FROM series_chapters WHERE edition_id IN ($adultIds))' : ''}
        ${newOnly ? 'AND id IN (SELECT value FROM json_each(?))' : ''}''' : ''}
      ORDER BY $order LIMIT ? OFFSET ?
    ) SELECT p.payload, NULL AS position, NULL AS unit, v.series_id, s.name,
        s.assigned_count, s.member_count, s.finished,
        ${_acceptedSql(db, 's.id')} AS accepted,
        ${_splitSql(db, 's.id')} AS split,
        ${_runsMergedSql.replaceAll('n.id', 's.id')} AS runs_merged,
        ${_namedSql.replaceAll('n.id', 's.id')} AS named
      FROM visible v JOIN edition_pages p ON p.id = v.edition_id
      LEFT JOIN series_cards s ON s.id = v.series_id
      ORDER BY v.${order.replaceAll(', ', ', v.')}''',
          [
            ...arguments,
            if (folds && newOnly) jsonEncode(newSeries.keys.toList()),
            limit + 1,
            offset,
          ],
        );
  final editions = <BookEdition>[];
  final summaries = <String, SeriesSummary>{};
  final positions = <String, List<String>>{};
  final alternatives = <String, List<SeriesPosition>>{};
  final units = <String, SeriesUnit>{};
  for (final row in rows.take(limit)) {
    final edition = _decodeEdition(row['payload'] as String);
    if (row['series_id'] case final String id) {
      editions.add(BookEdition(edition.id, [edition.displayFile]));
      summaries[edition.id] = SeriesSummary(
        id,
        row['name'] as String,
        row['assigned_count'] as int,
        row['member_count'] as int,
        row['finished'] as int,
        accepted: row['accepted'] == 1,
        split: row['split'] == 1,
        runsMerged: row['runs_merged'] == 1,
        named: row['named'] == 1,
      );
    } else {
      // A card shows its representative only; possible matches are looked up
      // for standalone editions, and only when the caller asks (#446).
      editions.add(
        includePossibleMatches ? _withPossibleMatches(db, edition) : edition,
      );
    }
    if (row['position'] case final String position) {
      final values = _positionValues(position);
      positions[edition.id] = List.unmodifiable([
        for (final p in values) p.value,
      ]);
      if (values.map((p) => p.unit).toSet().length > 1) {
        alternatives[edition.id] = values;
      }
    }
    if (row['unit'] case final String unit) {
      units[edition.id] = SeriesUnit.values.byName(unit);
    }
  }
  // A book listed outside its series page names its series under its title.
  final lines = seriesId != null
      ? const <String, SeriesLine>{}
      : _seriesLines(db, [
          for (final edition in editions)
            if (!summaries.containsKey(edition.id)) edition.id,
        ], hideAdult: hideAdult);
  // The line above the New shelf (RFD 29) names the matching cards only
  // while another filter narrows it; a filter unfolds series.
  final narrowed = format != null || _normalized(query).isNotEmpty;
  final newLine = newOnly && offset == 0 && db.userVersion >= 44;
  return EditionPage(
    List.unmodifiable(editions),
    newCount: offset == 0 ? _newCount(db, hideAdult ? adultIds : null) : null,
    newMatching: newLine && narrowed
        ? db
                  .select(
                    seriesId != null
                        ? '''SELECT count(*) FROM series_chapters c
                        JOIN edition_pages p ON p.id = c.edition_id
                        WHERE c.series_id = ? AND ${conditions.join(' AND ')}'''
                        : '''SELECT count(*) FROM edition_pages
                        WHERE ${conditions.join(' AND ')}''',
                    [?seriesId, ...arguments],
                  )
                  .single
                  .columnAt(0)
              as int
        : null,
    newArrivals: newLine
        ? List.unmodifiable(
            _newArrivals(
              db,
              locations ??
                  {
                    for (final key in allowed!)
                      (jsonDecode(key) as List).first as String,
                  }.toList(),
              hideAdult ? adultIds : null,
            ),
          )
        : const [],
    newCards: Map.unmodifiable(_newCards(db, editions, summaries, newSeries)),
    seriesLines: Map.unmodifiable(lines),
    series: Map.unmodifiable(summaries),
    chapterPositions: Map.unmodifiable(positions),
    chapterUnits: Map.unmodifiable(units),
    chapterAlternatives: Map.unmodifiable(alternatives),
    // Gaps are numbers not in the library, so a search or format filter,
    // which narrows what is shown, names none; only hidden adult books are
    // left out, as their shelf is.
    seriesGaps:
        seriesId != null &&
            offset == 0 &&
            units.isNotEmpty &&
            _normalized(query).isEmpty &&
            format == null &&
            !newOnly
        ? Map.unmodifiable(
            _seriesGaps(
              db.select(
                '''SELECT c.unit, c.position, c.parsed_position_key AS position_key
                FROM series_chapters c JOIN edition_pages p ON p.id = c.edition_id
                WHERE c.series_id = ? AND c.unit IN ('volume', 'chapter', 'book')
                  ${conditions.isEmpty ? '' : 'AND ${conditions.join(' AND ')}'}''',
                [seriesId, ...arguments],
              ),
            ),
          )
        : const {},
    seriesCandidates: offers
        ? List.unmodifiable(
            _seriesCandidates(
              db,
              hidden: hideAdult ? adultIds : null,
              offered: offeredSeries,
            ),
          )
        : const [],
    hasMore: rows.length > limit,
    listings: Map.unmodifiable(_seriesListings(db)),
    activeSeries: seriesId == null
        ? null
        : _seriesSummary(db, 'SELECT ?1', seriesId, hideAdult: hideAdult),
    // What is New changes without changing what the shelf holds, so a New
    // shelf's snapshot also names its New editions: opening one moves later
    // pages' offsets, and paging restarts.
    snapshot: [
      db
          .select('SELECT generation FROM edition_page_state')
          .single
          .columnAt(0)
          .toString(),
      if (newOnly && db.userVersion >= 44)
        sha1
            .convert(
              utf8.encode(
                db
                            .select(
                              '''SELECT group_concat(id, ' ') FROM (SELECT id
                          FROM edition_pages WHERE id IN ($_newEditionIds)
                          ORDER BY id)''',
                            )
                            .single
                            .columnAt(0)
                        as String? ??
                    '',
              ),
            )
            .toString(),
    ].join(':'),
    bookCount: switch ((seriesId, hideAdult)) {
      (final String id, _) =>
        db
                .select(
                  'SELECT count(*) FROM series_chapters WHERE series_id = ?'
                  '${hideAdult ? ' AND edition_id NOT IN ($adultIds)' : ''}',
                  [id],
                )
                .single
                .columnAt(0)
            as int,
      // Every remembered id is an edition on the shelf.
      (null, true) =>
        db
                .select(
                  '''SELECT book_count - (SELECT count(*) FROM temp.edition_pages_adult)
                  FROM edition_page_state''',
                )
                .single
                .columnAt(0)
            as int,
      (null, false) =>
        db
                .select('SELECT book_count FROM edition_page_state')
                .single
                .columnAt(0)
            as int,
    },
  );
}

// Candidate keys are indexed, but suggestion edges are not materialized. Only
// the edition being inspected pays for its candidate comparisons and result.
BookEdition _withPossibleMatches(Database db, BookEdition edition) {
  final keys = {for (final file in edition.files) ..._candidateKeys(file)};
  final candidates = [
    for (final row in db.select(
      '''SELECT payload FROM edition_pages WHERE id != ? AND id IN (
        SELECT id FROM edition_page_keys
        WHERE key IN (SELECT value FROM json_each(?)))''',
      [edition.id, jsonEncode(keys.toList())],
    ))
      _decodeEdition(row['payload'] as String),
  ];
  if (candidates.isEmpty) return edition;
  final members = <String, Map<String, bool>>{};
  for (final row in db.select(
    '''SELECT edition_id, file_key, manual FROM shelf_members
      WHERE edition_id IN (SELECT value FROM json_each(?))''',
    [
      jsonEncode([
        edition.id,
        for (final candidate in candidates) candidate.id,
      ]),
    ],
  )) {
    (members[row['edition_id'] as String] ??= {})[row['file_key'] as String] =
        row['manual'] == 1;
  }

  // Hidden members still constrain grouping. A missing/replaced original
  // suppresses suggestions rather than weakening the known conflicts.
  BookEdition? complete(BookEdition visible) {
    final files = {for (final file in visible.files) file.key: file};
    for (final key in members[visible.id]!.keys) {
      if (files.containsKey(key)) continue;
      if (!key.startsWith('source:')) return null;
      final locator = jsonDecode(key.substring('source:'.length)) as List;
      final hidden = _sourceFiles(
        db,
        location: locator[0] as String,
        locatorKey: locator[1] as String,
      ).where((file) => file.key == key).firstOrNull;
      if (hidden == null) return null;
      files[key] = hidden;
    }
    return BookEdition(visible.id, files.values.toList());
  }

  final full = complete(edition);
  if (full == null) return edition;
  final manual = edition.files.every((f) => members[edition.id]![f.key]!);
  final matches = <String, Set<EditionMatchEvidence>>{};
  for (final candidate in candidates) {
    final other = complete(candidate);
    if (other == null ||
        !full.canGroupWith(other) ||
        (manual && members[other.id]!.values.every((value) => value))) {
      continue;
    }
    matches[other.id] = Set.unmodifiable({
      for (final a in edition.files)
        for (final b in other.files) ..._matchEvidence(a, b),
    });
  }
  return BookEdition(
    edition.id,
    edition.files,
    preferredKey: edition.preferredKey,
    possibleMatches: Map.unmodifiable(matches),
  );
}

void _preparePages(Database db) {
  if (db
      .select(
        "SELECT 1 FROM sqlite_temp_schema WHERE name = 'edition_pages_prepared'",
      )
      .isNotEmpty) {
    return;
  }
  // Install durable triggers before the first materialization. The TEMP marker
  // only avoids repeated setup on this connection; it owns no cached data.
  // Preferences and reading_state are not snapshot inputs. Books hold the
  // progress shown on cards, and annotation records constrain grouping.
  db.execute(
    'DROP TRIGGER IF EXISTS edition_page_library_source_previews_UPDATE',
  );
  for (final name in [
    'library_source_files',
    'library_source_previews',
    'library_locations',
    'library_removed_contents',
    'books',
    'book_locators',
    'book_file_cache',
    'shelf_members',
    'shelf_editions',
    'annotations',
    'annotation_documents',
    'annotation_document_versions',
  ]) {
    for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
      final body =
          name == 'library_source_files' || name == 'library_source_previews'
          ? [
              if (event != 'INSERT')
                'INSERT INTO edition_page_dirty VALUES(old.location_id, old.locator_key) ON CONFLICT DO NOTHING;',
              if (event != 'DELETE')
                'INSERT INTO edition_page_dirty VALUES(new.location_id, new.locator_key) ON CONFLICT DO NOTHING;',
            ].join('\n')
          : 'UPDATE edition_page_state SET dirty = 1;';
      final condition = event != 'UPDATE'
          ? ''
          : switch (name) {
              'book_file_cache' =>
                'WHEN old.kept != new.kept OR old.content_hash != new.content_hash',
              'library_locations' =>
                'WHEN old.label != new.label OR old.removed != new.removed',
              'library_source_previews' =>
                '''WHEN
                old.location_id IS NOT new.location_id OR old.locator_key IS NOT new.locator_key
                OR old.size IS NOT new.size OR old.revision IS NOT new.revision
                OR old.title IS NOT new.title OR old.author IS NOT new.author
                OR old.publication_metadata IS NOT new.publication_metadata
                OR old.protection IS NOT new.protection
                OR (${_sourceCoverRank('old')}) IS NOT (${_sourceCoverRank('new')})''',
              _ => '',
            };
      db.execute(
        'CREATE TRIGGER IF NOT EXISTS "edition_page_${name}_$event" '
        'AFTER $event ON "$name" '
        '$condition '
        'BEGIN $body END',
      );
    }
  }
  db.execute('CREATE TEMP TABLE edition_pages_prepared(ready INTEGER)');
}

bool _updateSourceComponents(
  Database db,
  Set<String>? allowed,
  List<String>? locations,
  List<Row> dirty,
) {
  final changed = <BookLocator>{};
  final replacements = <EditionFile>[];
  final ids = <String>{};
  final keys = <String>{};
  for (final row in dirty) {
    final location = row['location'] as String;
    final locator = row['locator'] as String;
    changed.add((locationId: location, key: locator));
    final oldId =
        db.select(
              'SELECT id FROM edition_page_files WHERE location = ? AND locator = ?',
              [location, locator],
            ).firstOrNull?['id']
            as String?;
    if (oldId != null) ids.add(oldId);
    final files = _sourceFiles(db, location: location, locatorKey: locator);
    if (files.isNotEmpty) {
      // Incremental updates require the complete source scope. A hidden source
      // could otherwise provide grouping evidence absent from this read model.
      if (allowed != null
          ? !allowed.contains(jsonEncode([location, locator]))
          : LibraryLocations.catalogKeysInTransaction(
              db,
              locations!,
              locator: (locationId: location, key: locator),
            ).isEmpty) {
        return false;
      }
      final file = files.single;
      replacements.add(file);
      keys.addAll(_evidence(file));
      final membership = db.select(
        'SELECT edition_id FROM shelf_members WHERE file_key = ?',
        [file.key],
      ).firstOrNull;
      if (membership != null) ids.add(membership['edition_id'] as String);
    }
  }
  ids.addAll(
    db
        .select(
          '''SELECT DISTINCT id FROM edition_page_keys
       WHERE key IN (SELECT value FROM json_each(?)) LIMIT 501''',
          [jsonEncode(keys.toList())],
        )
        .map((row) => row['id'] as String),
  );

  // Only strong evidence can change membership. Weak suggestions are queried
  // when requested, so their neighbors need no rewritten page payloads.
  // A large connected component falls back to the complete inference path.
  final visited = <String>{};
  final previous = <BookEdition>[];
  var fileCount = replacements.length;
  while (ids.difference(visited).isNotEmpty) {
    if (ids.length > 500) return false;
    final frontier = ids.difference(visited);
    visited.addAll(frontier);
    final encoded = jsonEncode(frontier.toList());
    for (final row in db.select(
      'SELECT payload FROM edition_pages WHERE id IN (SELECT value FROM json_each(?))',
      [encoded],
    )) {
      final edition = _decodeEdition(row['payload'] as String);
      fileCount += edition.files.length;
      if (fileCount > 2000) return false;
      previous.add(edition);
    }
    ids.addAll(
      db
          .select(
            '''SELECT DISTINCT b.id FROM edition_page_keys a
         JOIN edition_page_keys b ON b.key = a.key
         WHERE a.id IN (SELECT value FROM json_each(?))
           AND a.key NOT LIKE 'name:%' LIMIT 501''',
            [encoded],
          )
          .map((row) => row['id'] as String),
    );
  }
  final next = _snapshot(
    db,
    null,
    componentFiles: [
      for (final edition in previous)
        for (final file in edition.files)
          if (!changed.contains(file.locator)) file,
      ...replacements,
    ],
    componentIds: ids,
    includePossibleMatches: false,
  );
  for (final table in [
    'edition_pages',
    'edition_page_files',
    'edition_page_keys',
    'edition_page_search',
  ]) {
    db.execute(
      'DELETE FROM $table WHERE id IN (SELECT value FROM json_each(?))',
      [jsonEncode(ids.toList())],
    );
  }
  _savePageEditions(db, next);
  db.execute('UPDATE edition_page_state SET book_count = book_count + ?', [
    next.length - previous.length,
  ]);
  return true;
}

/// Derive series evidence and Numbers again from the materialized edition
/// rows, as a migration that changed only their columns asks: editions keep
/// their membership and payload. Returns whether it did. A full rebuild has
/// just derived them, so it only clears the request.
bool _rederiveSeriesEvidence(Database db, {required bool rebuilt}) {
  if (db
      .select(
        "SELECT 1 FROM sqlite_schema WHERE name = 'series_evidence_pending'",
      )
      .isEmpty) {
    return false;
  }
  final pending = db
      .select('SELECT 1 FROM series_evidence_pending LIMIT 1')
      .isNotEmpty;
  if (!pending) return false;
  if (!rebuilt) {
    _rederiveEditions(db, [
      for (final row in db.select('SELECT id FROM edition_pages'))
        row.columnAt(0) as String,
    ]);
  }
  db.execute('DELETE FROM series_evidence_pending');
  return true;
}

void _savePageEditions(Database db, Iterable<BookEdition> editions) {
  final page = db.prepare(
    'INSERT INTO edition_pages VALUES (?, ?, ?, ?, ?, ?, ?)',
  );
  final locatorRow = db.prepare(
    'INSERT INTO edition_page_files VALUES (?, ?, ?)',
  );
  final keyRow = db.prepare(
    'INSERT OR IGNORE INTO edition_page_keys VALUES (?, ?)',
  );
  final search = db.prepare('INSERT INTO edition_page_search VALUES (?, ?)');
  final mergedRuns = _mergedRuns(db);
  try {
    for (final edition in editions) {
      final keys = _EditionSortKeys(edition);
      page.execute([
        edition.id,
        _sortBytes(keys.title),
        _sortBytes(keys.author),
        (keys.displayFile.author ?? '').isEmpty ? 1 : 0,
        keys.recent,
        edition.formats.fold<int>(0, (bits, f) => bits | (1 << f.index)),
        _encodeEdition(edition),
      ]);
      _saveSeriesEvidence(db, edition, keys.title, mergedRuns);
      for (final file in edition.files) {
        if (file.locator case final locator?) {
          locatorRow.execute([locator.locationId, locator.key, edition.id]);
        }
        for (final key in {..._evidence(file), ..._candidateKeys(file)}) {
          keyRow.execute([key, edition.id]);
        }
        search.execute([
          edition.id,
          _normalized('${file.title}\n${file.author ?? ''}\n${file.name}'),
        ]);
      }
    }
  } finally {
    page.close();
    locatorRow.close();
    keyRow.close();
    search.close();
  }
}

// SQLite compares BLOB bytes. Big-endian UTF-16 preserves Dart's string order
// without a Dart callback on every comparison while building three indexes.
Uint8List _sortBytes(String value) {
  final bytes = Uint8List(value.length * 2);
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    bytes[i * 2] = unit >> 8;
    bytes[i * 2 + 1] = unit & 255;
  }
  return bytes;
}

// Comic thumbnails are demand-loaded. Give a cover candidate the same
// edition rank before and after that I/O; the actual thumbnail is read separately.
String _sourceCoverRank(String row) => '''CASE WHEN $row.comic_preview != 0
  THEN $row.protection = 'none' ELSE $row.cover IS NOT NULL END''';

List<EditionFile> _sourceFiles(
  Database db, {
  String? location,
  String? locatorKey,
}) {
  final files = <EditionFile>[];
  for (final row in db.select(
    '''SELECT f.location_id, f.locator_key, f.name, f.size, f.revision,
      p.title, p.author, ${_sourceCoverRank('p')}, p.publication_metadata, l.label, f.folder_name, p.protection,
      f.content_hash
    FROM library_source_files f JOIN library_locations l ON l.id = f.location_id
    LEFT JOIN library_source_previews p ON p.location_id = f.location_id AND p.locator_key = f.locator_key
    WHERE l.removed = 0 ${location == null ? '' : 'AND f.location_id = ? AND f.locator_key = ?'}''',
    location == null ? [] : [location, locatorKey],
  )) {
    final locator = (
      locationId: row.columnAt(0) as String,
      key: row.columnAt(1) as String,
    );
    final name = row.columnAt(2) as String;
    final format = BookFormat.fromExtension(name.split('.').last);
    if (format == null) continue;
    final size = row.columnAt(3) as int?;
    files.add(
      EditionFile(
        key: sourceEditionKey(locator, size, row.columnAt(4) as String?),
        locator: locator,
        title:
            row.columnAt(5) as String? ??
            name.replaceFirst(RegExp(r'\.[^.]+$'), '').replaceAll('_', ' '),
        author: row.columnAt(6) as String?,
        format: format,
        name: name,
        source: row.columnAt(9) as String,
        size: size,
        hasCover: row.columnAt(7) == 1,
        publication: PublicationMetadata.decode(row.columnAt(8) as String?),
        folderName: row.columnAt(10) as String?,
        protection: BookProtection.values.byName(
          row.columnAt(11) as String? ?? 'none',
        ),
        digest: row.columnAt(12) as String?,
      ),
    );
  }
  return files;
}

String _encodeEdition(BookEdition edition) => jsonEncode([
  edition.id,
  edition.preferredKey,
  {
    for (final e in edition.possibleMatches.entries)
      e.key: e.value.map((v) => v.index).toList(),
  },
  [
    for (final f in edition.files)
      [
        f.key,
        f.title,
        f.author,
        f.format.index,
        f.name,
        f.source,
        f.size,
        f.hasCover,
        // These are already-admitted facts. Legacy records can synthesize
        // publication metadata larger than the new-metadata admission limit.
        f.publication._json(),
        f.locator == null ? null : [f.locator!.locationId, f.locator!.key],
        f.unavailable,
        [
          for (final l in f.locations) [l.label, l.key, l.unavailable],
        ],
        f.folderName,
        f.protection.index,
        if (f.book case final b?)
          [
            b.id,
            b.title,
            b.author,
            b.format.index,
            b.path,
            b.storageKind.index,
            b.originalPath,
            b.contentHash,
            b.fileSize,
            b.hasCover,
            b.progress,
            b.dateAdded,
            b.lastRead,
            b.locationFailure?.index,
            b.located,
            b.keptOnDevice,
            b.protection.index,
            b.protectionChecked,
          ]
        else
          null,
        f.digest,
      ],
  ],
]);

BookEdition _decodeEdition(String payload) {
  final value = jsonDecode(payload) as List;
  return BookEdition(
    value[0] as String,
    List.unmodifiable([
      for (final f in value[3] as List)
        EditionFile(
          key: f[0] as String,
          title: f[1] as String,
          author: f[2] as String?,
          format: BookFormat.values[f[3] as int],
          name: f[4] as String,
          source: f[5] as String,
          size: f[6] as int?,
          hasCover: f[7] as bool,
          publication: PublicationMetadata.decode(f[8] as String),
          locator: f[9] == null
              ? null
              : (locationId: f[9][0] as String, key: f[9][1] as String),
          unavailable: f[10] as bool,
          locations: List.unmodifiable([
            for (final l in f[11] as List)
              (
                label: l[0] as String,
                key: l[1] as String,
                unavailable: l[2] as bool,
              ),
          ]),
          folderName: f[12] as String?,
          protection: BookProtection.values[f[13] as int],
          book: f[14] == null ? null : _decodeBook(f[14] as List),
          digest: (f as List).length > 15 ? f[15] as String? : null,
        ),
    ]),
    preferredKey: value[1] as String?,
    possibleMatches: Map.unmodifiable({
      for (final e in (value[2] as Map).entries)
        e.key as String: Set<EditionMatchEvidence>.unmodifiable(
          (e.value as List).map((i) => EditionMatchEvidence.values[i as int]),
        ),
    }),
  );
}

Book _decodeBook(List b) => Book(
  id: b[0] as int,
  title: b[1] as String,
  author: b[2] as String?,
  format: BookFormat.values[b[3] as int],
  path: b[4] as String,
  storageKind: StorageKind.values[b[5] as int],
  originalPath: b[6] as String,
  contentHash: b[7] as String,
  fileSize: b[8] as int,
  hasCover: b[9] as bool,
  progress: (b[10] as num).toDouble(),
  dateAdded: b[11] as String,
  lastRead: b[12] as String?,
  locationFailure: b[13] == null ? null : LocationFailure.values[b[13] as int],
  located: b[14] as bool,
  keptOnDevice: b[15] as bool,
  protection: BookProtection.values[b[16] as int],
  protectionChecked: b[17] as bool,
);
