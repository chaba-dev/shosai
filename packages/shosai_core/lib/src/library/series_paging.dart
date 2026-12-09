part of 'editions.dart';

/// The shelf's bounded projection of a series. Chapter records are not part
/// of this value; opening it pages [LibraryEditions.page] by [id].
final class SeriesSummary {
  const SeriesSummary(
    this.id,
    this.name,
    this.assignedCount,
    this.memberCount,
    this.finishedCount, {
    this.accepted = false,
    this.split = false,
    this.moved = false,
    this.runsMerged = false,
    this.named = false,
    this.orderUnresolved = false,
    this.parts = const [],
  });

  final String id;
  final String name;
  final int assignedCount;
  final int memberCount;
  final int finishedCount;

  /// The reader grouped this series from a [SeriesCandidate], and only that
  /// decision forms it; [LibraryEditions.ungroupSeries] undoes it.
  final bool accepted;

  /// A split of another series that stands made this series, or put books
  /// in it; [SeriesCorrections.clearSeriesSplit] clears that split.
  final bool split;

  /// The series moved onto RFD 24's reading of Volume: it gained an identity
  /// its books name now, or became one with a series that did.
  /// [SeriesCorrections.useSourceMetadata] moves it back.
  final bool moved;

  /// The reader treated the runs of this series' name as one series;
  /// [SeriesCorrections.useSourceMetadata] separates them again.
  final bool runsMerged;

  /// The reader gave this series, or one of its parts, a name with
  /// [SeriesCorrections.renameSeries]; [SeriesCorrections.clearSeriesName]
  /// clears it.
  final bool named;

  /// Decimal fractions and EPUB component positions cannot be compared.
  /// Numbered books use title order until the metadata is corrected.
  final bool orderUnresolved;

  /// The parts of a joined series, sorted, or only [id], as
  /// [SeriesCorrections.seriesOf] and an open series' page read them; empty
  /// on a shelf card. A decision about the series names them.
  final List<String> parts;
}

/// How a position the reader sets is ordered (RFD 24): decimal, as calibre
/// and ComicInfo number (1.5 before 2), or by components, as EPUB 3 does
/// (1.2 before 1.10).
enum SeriesPositionOrder { decimal, component }

/// Where a series assertion comes from (RFD 24); a rejection names it.
enum SeriesSource { comicinfo, epub3, calibre, catalog }

/// One source's assertion that a file belongs to a series, as
/// [SeriesCorrections.seriesAssertions] lists it for _Edit series_.
final class SeriesAssertion {
  const SeriesAssertion._({
    required this.fileKey,
    required this.source,
    required this.identity,
    required this.seriesId,
    required this.name,
    required this.position,
    required this.rejected,
    required String? runIdentity,
    required String? volumeIdentity,
  }) : _runIdentity = runIdentity,
       _volumeIdentity = volumeIdentity;

  /// The file, as decisions name it.
  final String fileKey;
  final SeriesSource source;

  /// The series identity the assertion names; with [source] and [fileKey]
  /// it is the stable key a rejection records.
  final String identity;

  /// The series the assertion names on the shelf, merges followed.
  final String seriesId;

  /// The series name and raw position as the file spells them.
  final String name;
  final String? position;
  final bool rejected;

  /// The other identities the assertion read as when listed, under which a
  /// rejection made before Volume was read again is recorded.
  final String? _runIdentity;
  final String? _volumeIdentity;
}

/// A book card's series line outside its series page (RFD 24): the series
/// the book folds into, the one with the most books, then by name and id,
/// and the book's position in it. [position] is null where the position is
/// unknown, not a number, or conflicting; the line then names the series
/// alone. [unit] labels it in a manga series, and is null in every other
/// series, whose positions are _Book N_.
final class SeriesLine {
  const SeriesLine(this.series, {this.position, this.unit});

  /// The series the line opens. Its flags are not read here; the series
  /// page reads them again as it opens.
  final SeriesSummary series;
  final String? position;
  final SeriesUnit? unit;
}

/// The [SeriesLine] of each of [editionIds] in a series, read as
/// [SeriesCorrections.seriesOf] picks the series: by size across the whole
/// library, then name and id. A book whose series [hideAdult] hides has no
/// line; it does not move to another series. [memberFiles] names, for a
/// card that shows only some of its edition's files, as a collection's card
/// does, the files it shows: its line is read from those files alone. None
/// on a store opened at a schema older than the series it reads.
Map<String, SeriesLine> _seriesLines(
  Database db,
  List<String> editionIds, {
  Map<String, Set<String>> memberFiles = const {},
  bool hideAdult = false,
}) {
  if (editionIds.isEmpty || !_keepsEpubAssertions(db)) return const {};
  _reconcileSeries(db);
  final hidden = hideAdult
      ? '''series_id IN (SELECT series_id FROM series_chapters
          WHERE edition_id IN ($_adultEditionIds))'''
      : '0';
  // A card that shows all its edition's files reads the edition's place.
  final fileCounts = <String, int>{
    for (final row in db.select(
      '''SELECT edition_id, count(*) FROM series_file_evidence
      WHERE edition_id IN (SELECT value FROM json_each(?)) GROUP BY 1''',
      [jsonEncode(memberFiles.keys.toList())],
    ))
      row.columnAt(0) as String: row.columnAt(1) as int,
  };
  final partial = {
    for (final MapEntry(key: id, value: files) in memberFiles.entries)
      if (files.length < (fileCounts[id] ?? 0)) id: files,
  };
  final whole = [
    for (final id in editionIds)
      if (!partial.containsKey(id)) id,
  ];
  // A partial card is placed by the rows of its shown files alone, in the
  // series as the whole library classifies them.
  const shown = '''(SELECT x.* FROM series_file_members x
    JOIN json_each(?1) p ON x.edition_id = json_extract(p.value, '\$[0]')
      AND x.file_key = json_extract(p.value, '\$[1]'))''';
  const mangaSeries = '''(SELECT max(s.manga) FROM series_file_members s
    WHERE s.series_id = chapters.series_id)''';
  final rows = [
    if (whole.isNotEmpty)
      ...db.select(
        '''WITH page AS (SELECT value AS id FROM json_each(?1)),
        mine AS (SELECT DISTINCT series_id FROM series_chapters
          WHERE edition_id IN (SELECT id FROM page)),
        counts AS (SELECT series_id, count(*) AS members,
            sum(finished) AS finished
          FROM series_chapters WHERE series_id IN (SELECT series_id FROM mine)
          GROUP BY series_id),
        names AS (SELECT * FROM ($_seriesNames)
          WHERE id IN (SELECT series_id FROM mine)),
        ranked AS (SELECT c.edition_id, c.series_id, n.name, k.members,
            k.finished, c.position, c.unit,
            c.parsed_position_key IS NOT NULL
              AND coalesce(c.unit, '') != 'other' AS numbered,
            row_number() OVER (PARTITION BY c.edition_id
              ORDER BY k.members DESC, n.name, n.id) AS rank
          FROM series_chapters c JOIN counts k USING (series_id)
          JOIN names n ON n.id = c.series_id
          WHERE c.edition_id IN (SELECT id FROM page))
        SELECT *, $hidden AS hidden FROM ranked WHERE rank = 1''',
        [jsonEncode(whole)],
      ),
    if (partial.isNotEmpty)
      ...db.select(
        '''WITH ranked AS (SELECT c.edition_id, c.series_id, n.name,
            k.members, k.finished, c.position, c.unit,
            c.parsed_position_key IS NOT NULL
              AND coalesce(c.unit, '') != 'other' AS numbered,
            row_number() OVER (PARTITION BY c.edition_id
              ORDER BY k.members DESC, n.name, n.id) AS rank
          FROM (${_chapterSelect(shown, mangaSeries)}) c
          JOIN (SELECT series_id, count(*) AS members,
              sum(finished) AS finished FROM series_chapters
            WHERE series_id IN (SELECT series_id FROM $shown m)
            GROUP BY series_id) k USING (series_id)
          JOIN (SELECT * FROM ($_seriesNames)
            WHERE id IN (SELECT series_id FROM $shown m)) n
            ON n.id = c.series_id)
        SELECT *, $hidden AS hidden FROM ranked WHERE rank = 1''',
        [
          jsonEncode([
            for (final MapEntry(key: id, value: files) in partial.entries)
              for (final file in files) [id, file],
          ]),
        ],
      ),
  ];
  return {
    for (final row in rows)
      if (row['hidden'] != 1)
        row['edition_id'] as String: () {
          final numbered = row['numbered'] == 1;
          final members = row['members'] as int;
          return SeriesLine(
            SeriesSummary(
              row['series_id'] as String,
              row['name'] as String,
              members,
              members,
              row['finished'] as int,
            ),
            position: numbered ? row['position'] as String? : null,
            unit: numbered
                ? switch (row['unit']) {
                    final String unit => SeriesUnit.values.byName(unit),
                    _ => null,
                  }
                : null,
          );
        }(),
  };
}

String? _seriesText(String value) {
  try {
    return caseFold(normalizeQuoteV1(value));
  } on CoreException catch (error) {
    if (error.kind != CoreErrorKind.limitExceeded) rethrow;
    return null;
  }
}

/// The normalized series name and creators a ComicInfo assertion carries,
/// or null when they make no identity.
(String, List<String>)? _comicNameCreators(PublicationMetadata facts) {
  return _nameCreators(facts.comicSeries ?? '', facts.contributors);
}

(String, List<String>)? _nameCreators(String raw, List<String> contributors) {
  final name = _seriesText(raw);
  if (name == null || name.isEmpty) return null;
  final normalizedCreators = contributors.map(_seriesText).toList();
  if (normalizedCreators.contains(null)) return null;
  final creators =
      normalizedCreators.nonNulls.where((s) => s.isNotEmpty).toSet().toList()
        ..sort();
  return (name, creators);
}

/// The names and creators whose runs the reader treated as one series, as
/// [mergedRunKey] keys them.
/// How the reader's merges read Volume (RFD 24): [names] holds the series
/// names and creators they treated as one series, [runs] the identities of
/// runs they merged by hand with _Edit series_.
typedef _Merges = ({Set<String> names, Set<String> runs});

const _Merges _noMerges = (names: {}, runs: {});

_Merges _mergedRuns(Database db) => (
  names: {
    for (final row in db.select(
      'SELECT name, creators FROM series_runs_merged',
    ))
      jsonEncode([row.columnAt(0), jsonDecode(row.columnAt(1) as String)]),
  },
  // A merge by hand of series that differ only by run joins just those.
  runs: {
    for (final row in db.select('SELECT identity FROM series_runs_joined'))
      row.columnAt(0) as String,
  },
);

String _mergedRunKey(String name, List<String> creators) =>
    jsonEncode([name, creators]);

/// Whether [facts]' Volume is the collected volume (RFD 24): the file's Manga
/// field says yes, or the reader treated the runs of its name and creators
/// as one series, or merged its run by hand with another of that name.
/// Otherwise Volume is the run.
bool _readsCollectedVolume(PublicationMetadata facts, _Merges merges) {
  if (facts.comicManga == true) return true;
  if (merges.names.isEmpty && merges.runs.isEmpty) return false;
  final key = _comicNameCreators(facts);
  if (key == null) return false;
  return merges.names.contains(_mergedRunKey(key.$1, key.$2)) ||
      merges.runs.contains(_comicIdentity(facts, asRun: true));
}

/// The ComicInfo series identity [facts] assert. Volume is part of it only
/// as a run; [asRun] reads it as the run whatever the file says, as every
/// file was read before Manga was kept.
String? _comicIdentity(
  PublicationMetadata facts, {
  _Merges mergedRuns = _noMerges,
  bool asRun = false,
}) {
  final key = _comicNameCreators(facts);
  // A run merged by hand keeps its identity: the alias joins it.
  final run =
      !asRun &&
          (facts.comicManga == true ||
              (key != null &&
                  mergedRuns.names.contains(_mergedRunKey(key.$1, key.$2))))
      ? ''
      : _seriesText(facts.volume ?? '');
  if (key == null || run == null) return null;
  // An empty creator set is recorded as evidence but stays unresolved until
  // the reader accepts it as a series (RFD 24); see [SeriesCandidate].
  return jsonEncode(['comicinfo', key.$1, key.$2, run]);
}

/// A ComicInfo series name and run asserted by several books without any
/// creator. RFD 24 leaves it ungrouped until the reader accepts it; once
/// accepted, later books with the same name, run and no creator join it.
/// The most series candidates one shelf page offers.
const seriesCandidateLimit = 20;

final class SeriesCandidate {
  const SeriesCandidate(
    this.id,
    this.name,
    this.run,
    this.bookCount, {
    this.runCount = 0,
  });

  final String id;
  final String name;

  /// The normalized ComicInfo Volume that tells runs of one name apart, or
  /// null when the books assert none.
  final String? run;
  final int bookCount;

  /// For _Treat as one series_ (RFD 24): how many runs the books assert under
  /// one name and creators, no run counted as one. Zero for a creator-less
  /// name to group; [LibraryEditions.treatAsOneSeries] takes the others.
  final int runCount;

  /// Whether this offers _Treat as one series_ rather than grouping.
  bool get mergesRuns => runCount > 0;
}

/// A series the reader may add books to or merge into. [author] and [run]
/// tell apart series that share a name.
final class SeriesChoice {
  const SeriesChoice(
    this.id,
    this.name,
    this.memberCount, {
    this.author,
    this.run,
    this.parts = const [],
  });

  final String id;
  final String name;
  final int memberCount;
  final String? author;

  /// The normalized ComicInfo Volume, as [SeriesCandidate.run].
  final String? run;

  /// Where a joined series' parts share more than one identity, the series
  /// of each (RFD 24): a book added to this series is placed in the one the
  /// reader picks, passed to [SeriesCorrections.addToSeries] as its `part`.
  /// [memberCount] of each counts its books in this series. Empty for any
  /// other series.
  final List<SeriesChoice> parts;
}

/// A series as _Rename series…_ showed it (RFD 24): its [id], the [parts]
/// it had, sorted, or only [id] for a series that was not joined, the
/// [name] it showed, and [offers], the names the reader gave it and its
/// parts that it did not show. [SeriesCorrections.renameSeries] writes only
/// while the series still has those parts.
final class SeriesNaming {
  const SeriesNaming._(
    this.id,
    this._locations,
    this.parts,
    this.name,
    this.offers,
  );

  final String id;

  /// The shelf's sources, which the write reads changed files from too.
  final List<String> _locations;
  final List<String> parts;
  final String name;
  final List<String> offers;
}

/// The message of the conflict a decision about a series meets when the
/// series changed since the reader saw it.
const seriesChangedMessage = 'The series changed. Look again.';

/// The most series one picker lookup returns; a search narrows the rest.
const seriesChoiceLimit = 50;

/// The longest series name the reader can give, in characters.
const seriesNameLimit = 256;

/// The reader's own series decisions (RFD 24): books placed in or removed
/// from a series, and series they name. Corrections are kept per file, never
/// written into the files, and survive rescans, rebuilds and opening an
/// unopened file. Merging is [LibraryEditions.aliasSeries] and undoing a
/// named series is [LibraryEditions.ungroupSeries].
extension SeriesCorrections on LibraryEditions {
  /// Series with at least one book, by name, including one-book series that
  /// have no card; [query] matches any name a merged series asserts.
  /// [excluding] leaves out the series being merged.
  Future<List<SeriesChoice>> seriesChoices({
    String query = '',
    String? excluding,
    bool hideAdult = false,
  }) => _store.transaction((db) {
    _reconcileSeries(db);
    final needle = _normalized(query);
    return [
      for (final row in db.select(
        '''WITH names AS ($_seriesNames)
          SELECT c.series_id, n.name, count(*) AS members
          FROM series_chapters c JOIN names n ON n.id = c.series_id
        WHERE c.series_id IS NOT ?1 AND (?2 = '' OR c.series_id IN (
          SELECT coalesce(a.target, e.identity) FROM series_evidence e
          LEFT JOIN series_aliases a USING (identity) WHERE instr(e.search_name, ?2) > 0
          UNION SELECT id FROM series_names WHERE instr(search_name, ?2) > 0
          UNION SELECT series_id FROM series_given_names
            WHERE instr(search_name, ?2) > 0))
        ${hideAdult ? 'AND c.series_id NOT IN (SELECT series_id FROM series_chapters WHERE edition_id IN ($_adultEditionIds))' : ''}
          GROUP BY c.series_id ORDER BY lower(n.name), c.series_id
          LIMIT $seriesChoiceLimit''',
        [excluding, needle],
      ))
        SeriesChoice(
          row['series_id'] as String,
          row['name'] as String,
          row['members'] as int,
          author: _seriesCreators(db, row['series_id'] as String),
          run: switch (_seriesRun(row['series_id'] as String)) {
            '' => null,
            final run => run,
          },
          parts: _placementParts(db, row['series_id'] as String),
        ),
    ];
  });

  /// How many listing scans each connection has had, as
  /// [EditionPage.listings]. Read before an edition is looked up, these bind
  /// its files to a listing no later than the one it shows, so a rescan
  /// after the read refuses decisions about them.
  Future<Map<String, int>> seriesListings() => _store.read(_seriesListings);

  /// The files of [editionIds] as decisions name them now, per edition, as
  /// [seriesFilesOf] names a shelf edition's files, on the shelf [sources] or
  /// [sourceLocations] scope, as [page] takes them, brought up to date. An
  /// edition a change since has replaced is refused with a conflict, so a
  /// decision never names another book's files.
  Future<Map<String, SeriesFiles>> seriesFiles(
    List<String> editionIds, {
    List<BookLocator>? sources,
    List<String>? sourceLocations,
  }) {
    if ((sources == null) == (sourceLocations == null)) {
      throw const CoreException.invalidRequest('Invalid edition scope.');
    }
    final allowed = sources
        ?.map((s) => jsonEncode([s.locationId, s.key]))
        .toSet();
    final locations = sourceLocations?.toSet().toList()?..sort();
    return _store.transaction((db) {
      _reconcilePages(db, allowed, locations);
      final ids = editionIds.toSet();
      final found = db
          .select(
            '''SELECT count(*) FROM edition_pages
            WHERE id IN (SELECT value FROM json_each(?))''',
            [jsonEncode(ids.toList())],
          )
          .single
          .columnAt(0);
      if (found != ids.length) throw _changedFiles;
      return _filesOf(db, editionIds);
    });
  }

  /// The digests now read for [files], which [seriesFiles] or
  /// [seriesFilesOf] reported unread; those still unread stay so. A file
  /// whose connection was listed again since it was shown may be other bytes
  /// at its place, so the decision is refused with a conflict. One
  /// transaction reads the listings and digests together: separate reads
  /// could pair a listing with a later scan's digest.
  Future<SeriesFiles> resolveUnread(List<UnreadSeriesFile> files) =>
      _store.transaction((db) {
        final keys = <String>[];
        final unread = <UnreadSeriesFile>[];
        final listings = _seriesListings(db);
        for (final file in files) {
          if ((listings[file.locationId] ?? 0) != file.listing) {
            throw _changedFiles;
          }
          final hash =
              db
                      .select(
                        '''SELECT content_hash FROM library_source_files
                WHERE location_id = ? AND locator_key = ? AND size IS ?
                  AND revision IS NULL AND content_hash IS NOT NULL''',
                        [file.locationId, file.key, file.size],
                      )
                      .firstOrNull
                      ?.columnAt(0)
                  as String?;
          if (hash == null) {
            unread.add(file);
          } else {
            keys.add(contentEditionKey(hash));
          }
        }
        return (keys: keys, unread: unread);
      });

  /// Place the files [files] names, from [seriesFiles], in [seriesId], out
  /// of any series their metadata names; a book keeps its own ComicInfo
  /// Number. Files that changed since are refused with a conflict. Where
  /// [seriesId] is a joined series whose parts share more than one
  /// identity, [part], one of its [SeriesChoice.parts], alone holds the
  /// placement (RFD 24); it is refused with a conflict when the series no
  /// longer offers it, or offers parts and none was picked, and so is a
  /// series that no longer shows as itself, being a part of a joined series
  /// another part shows as. [sourceLocations] are the shelf's, as
  /// [LibraryEditions.page] takes them, so files changed since it was shown
  /// count.
  Future<void> addToSeries(
    String seriesId,
    List<String> files, {
    String? part,
    List<String> sourceLocations = const [],
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _reconcileSeries(db);
      final series = _canonicalSeries(db, seriesId);
      if (!_seriesExists(db, series) || _splitAway(db, series)) {
        throw const CoreException.notFound('Series not found.');
      }
      if (_liveSeries(db, series) != series) {
        throw const CoreException.conflict(seriesChangedMessage);
      }
      final parts = [for (final p in _placementParts(db, series)) p.id];
      if (parts.isEmpty ? part != null : !parts.contains(part)) {
        throw const CoreException.conflict(seriesChangedMessage);
      }
      _place(db, part ?? series, files);
    });
  }

  /// Name a new series and place [files] in it; returns its id.
  Future<String> createSeries(String name, List<String> files) =>
      _store.transaction((db) {
        _reconcileShown(db);
        final trimmed = name.trim();
        if (trimmed.isEmpty || trimmed.length > seriesNameLimit) {
          throw const CoreException.invalidRequest('Invalid series name.');
        }
        final id = 'manual:${newUuid()}';
        db.execute(
          '''INSERT INTO series_names (id, name, search_name,
        created_at) VALUES (?, ?, ?, ?)''',
          [
            id,
            trimmed,
            _normalized(trimmed),
            DateTime.now().toUtc().toIso8601String(),
          ],
        );
        _place(db, id, files);
        return id;
      });

  /// What _Rename series…_ shows for [seriesId] and writes against
  /// (RFD 24): the series and the parts it has now, the name it shows, and
  /// the names the reader gave it and its parts that it does not show.
  /// [sourceLocations] are the shelf's, as [LibraryEditions.page] takes
  /// them, so files changed since it was shown count.
  Future<SeriesNaming> seriesNaming(
    String seriesId, {
    List<String> sourceLocations = const [],
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _reconcileSeries(db);
      // Only a series the shelf shows: not one that became a part another
      // part of its joined series shows as.
      final series = _canonicalSeries(db, seriesId);
      if (_liveSeries(db, series) != series) {
        throw const CoreException.notFound('Series not found.');
      }
      final shown =
          db
                  .select('SELECT name FROM ($_seriesNames) WHERE id = ?', [
                    series,
                  ])
                  .firstOrNull
                  ?.columnAt(0)
              as String?;
      if (shown == null) {
        throw const CoreException.notFound('Series not found.');
      }
      return SeriesNaming._(series, locations, _partsOf(db, series), shown, [
        for (final row in db.select(
          '''SELECT DISTINCT coalesce(g.name, k.name) AS name FROM (
                SELECT part_id AS id FROM series_parts WHERE series_id = ?1
                UNION SELECT ?1) p
              LEFT JOIN series_given_names g ON g.series_id = p.id
              LEFT JOIN series_names k ON k.id = p.id AND p.id GLOB 'manual:*'
              WHERE coalesce(g.name, k.name) IS NOT NULL
                AND coalesce(g.name, k.name) IS NOT ?2
              ORDER BY 1''',
          [series, shown],
        ))
          row.columnAt(0) as String,
      ]);
    });
  }

  /// Name the series [naming] describes (RFD 24), any series. The name is
  /// recorded on the series and on every part it has, in place of any name
  /// there, also one equal to the name it shows. It shows while the series
  /// has those parts, and stays on each of them after the move is undone.
  /// Refused with a conflict when the series no longer has the parts the
  /// reader saw; a file joining one of them changes nothing.
  Future<void> renameSeries(SeriesNaming naming, String name) =>
      _store.transaction((db) {
        final trimmed = name.trim();
        if (trimmed.isEmpty || trimmed.length > seriesNameLimit) {
          throw const CoreException.invalidRequest('Invalid series name.');
        }
        _reconcilePages(db, null, naming._locations);
        _reconcileSeries(db);
        final parts = _shownAs(db, naming.id, naming.parts);
        final record = db.prepare(
          '''INSERT INTO series_given_names VALUES (?, ?, ?, ?, ?)
          ON CONFLICT DO UPDATE SET name = excluded.name,
            search_name = excluded.search_name, parts = excluded.parts,
            given_at = excluded.given_at''',
        );
        try {
          final now = DateTime.now().toUtc().toIso8601String();
          for (final part in parts) {
            record.execute([
              part,
              trimmed,
              _normalized(trimmed),
              jsonEncode(parts),
              now,
            ]);
          }
        } finally {
          record.close();
        }
        db.execute('UPDATE edition_page_state SET generation = generation + 1');
      });

  /// Clear the names the reader gave [seriesId] and its [parts], those of
  /// the [SeriesSummary] the reader acted on, and only those (RFD 24): it
  /// shows the name its files give again, or the one it was made with.
  /// Refused with a conflict when the series no longer has those parts. A
  /// move, a merge and every other correction stand, and a series named
  /// before stays one the reader corrected, so it keeps what it gained.
  /// [sourceLocations] are the shelf's, as [LibraryEditions.page] takes
  /// them, so files changed since it was shown count.
  Future<void> clearSeriesName(
    String seriesId,
    List<String> parts, {
    List<String> sourceLocations = const [],
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _reconcileSeries(db);
      db.execute(
        '''UPDATE series_given_names SET name = NULL, search_name = NULL
          WHERE name IS NOT NULL
            AND series_id IN (SELECT value FROM json_each(?))''',
        [jsonEncode(_shownAs(db, seriesId, parts))],
      );
      if (db.updatedRows == 0) {
        throw const CoreException.notFound('Series not found.');
      }
      db.execute('UPDATE edition_page_state SET generation = generation + 1');
    });
  }

  /// Take [files], from [seriesFiles], out of [seriesId]. Books placed there
  /// return to the series their metadata names, if any; books whose metadata
  /// names it stay out of it through later rescans. A named series left
  /// with no books is forgotten.
  Future<void> removeFromSeries(String seriesId, List<String> files) =>
      _store.transaction((db) {
        _reconcileShown(db);
        final series = _canonicalSeries(db, seriesId);
        final decided = _nextDecision(db);
        // A removal covers the identities the series holds now, those of
        // every part of a joined series included (RFD 24). Each file's
        // removal is recorded on each part the file is a member of, and
        // suppresses the assertions of that file that put it there now,
        // under whatever identity they name later. A chosen file that is
        // no member is recorded on the series, so no assertion of a
        // covered identity puts the book back.
        final parts = {
          series,
          for (final row in db.select(
            'SELECT part_id FROM series_parts WHERE series_id = ?',
            [series],
          ))
            row.columnAt(0) as String,
        };
        final covers = jsonEncode([
          for (final row in db.select(
            '''SELECT value FROM json_each(?1)
            UNION SELECT identity FROM series_aliases
              WHERE target IN (SELECT value FROM json_each(?1))
            UNION SELECT identity FROM series_gains
              WHERE series_id IN (SELECT value FROM json_each(?1))
            ORDER BY 1''',
            [jsonEncode(parts.toList())],
          ))
            row.columnAt(0) as String,
        ]);
        final memberships = db.prepare('''SELECT m.part_id, m.identity
          FROM series_file_evidence f JOIN series_file_members m
            ON m.edition_id = f.edition_id AND m.file_key = f.file_key
          WHERE (f.file_key = ?1 OR f.hash_key = ?1) AND m.series_id = ?2''');
        final decide = db.prepare(_decide);
        try {
          for (final key in _currentFiles(db, files)) {
            final owners = <String>{};
            final suppressed = <String>{};
            for (final row in memberships.select([key, series])) {
              owners.add(row.columnAt(0) as String);
              if (row.columnAt(1) case final String identity) {
                suppressed.add(identity);
              }
            }
            final encoded = jsonEncode(suppressed.toList()..sort());
            for (final part in owners.isEmpty ? {series} : owners) {
              decide.execute([key, part, 1, decided, covers, encoded]);
            }
          }
        } finally {
          memberships.close();
          decide.close();
        }
        _forgetIfEmpty(db, series);
        db.execute('UPDATE edition_page_state SET generation = generation + 1');
      });

  /// What each of [files], from [seriesFiles], asserts about its series
  /// (RFD 24), for _Edit series_: one row per source assertion, with whether
  /// the reader rejected it. Rejected assertions stay listed so the reader
  /// can restore them.
  /// [sourceLocations] are the shelf's, as [LibraryEditions.page] takes
  /// them, so a digest read since the shelf was shown counts.
  Future<List<SeriesAssertion>> seriesAssertions(
    List<String> files, {
    List<String> sourceLocations = const [],
  }) => _store.transaction((db) {
    _reconcilePages(db, null, sourceLocations.toSet().toList()..sort());
    _reconcileSeries(db);
    final keys = jsonEncode(files);
    return [
      for (final row in db.select(
        '''SELECT DISTINCT coalesce(a.hash_key, a.file_key) AS file_key,
              a.source, a.identity, a.run_identity, a.volume_identity, a.name,
              -- A collected volume's number is its unit's value.
              coalesce(a.unit_position, a.position) AS position,
              coalesce(j.series_id, t.target, a.identity) AS series_id,
              EXISTS (SELECT 1 FROM series_rejections x
                WHERE x.file_key IN (a.file_key, a.hash_key)
                  AND x.source = a.source AND x.identity IN
                    (a.identity, a.run_identity, a.volume_identity)) AS rejected
            FROM series_file_assertions a
            LEFT JOIN series_aliases t ON t.identity = a.identity
            -- The series the shelf shows a part of a joined series as.
            LEFT JOIN series_parts j
              ON j.part_id = coalesce(t.target, a.identity)
            WHERE a.file_key IN (SELECT value FROM json_each(?1))
              OR a.hash_key IN (SELECT value FROM json_each(?1))
            ORDER BY a.name, a.source, a.identity''',
        [keys],
      ))
        SeriesAssertion._(
          fileKey: row['file_key'] as String,
          source: SeriesSource.values.byName(row['source'] as String),
          identity: row['identity'] as String,
          seriesId: row['series_id'] as String,
          name: row['name'] as String,
          position: row['position'] as String?,
          rejected: row['rejected'] == 1,
          runIdentity: row['run_identity'] as String?,
          volumeIdentity: row['volume_identity'] as String?,
        ),
    ];
  });

  /// Reject one source's assertion (RFD 24): [assertion], from
  /// [seriesAssertions], no longer puts its file in a series or gives it a
  /// position, through rescans and rebuilds. The file's other assertions
  /// still count, also for the same series. Files that changed since are
  /// refused with a conflict.
  Future<void> rejectAssertion(SeriesAssertion assertion) =>
      _store.transaction((db) {
        _reconcileShown(db);
        for (final key in _currentFiles(db, [assertion.fileKey])) {
          db.execute(
            '''INSERT INTO series_rejections VALUES (?, ?, ?, ?)
            ON CONFLICT DO NOTHING''',
            [
              key,
              assertion.source.name,
              assertion.identity,
              DateTime.now().toUtc().toIso8601String(),
            ],
          );
        }
        db.execute('UPDATE edition_page_state SET generation = generation + 1');
      });

  /// Restore [assertion], clearing its rejection and nothing else; a no-op
  /// when it is not rejected.
  Future<void> restoreAssertion(SeriesAssertion assertion) =>
      _store.transaction((db) {
        _reconcileShown(db);
        db.execute(
          // Recorded under the identity the assertion named then, which may
          // be its run or its collected volume now, as it read when listed.
          '''DELETE FROM series_rejections WHERE source = ?2
            AND identity IN (?3, ?4, ?5)
            AND file_key IN (?1, (SELECT 'hash:' || content_hash
              FROM library_source_files WHERE content_hash IS NOT NULL AND
                'source:' || json_array(location_id, locator_key, size,
                  revision) = ?1))''',
          [
            assertion.fileKey,
            assertion.source.name,
            assertion.identity,
            assertion._runIdentity,
            assertion._volumeIdentity,
          ],
        );
        db.execute('UPDATE edition_page_state SET generation = generation + 1');
      });

  /// Set the position of [files], from [seriesFiles], in [seriesId] (RFD
  /// 24), read with [order]: it stands over what their metadata gives,
  /// through rescans and rebuilds, until [clearSeriesPosition]. It replaces
  /// every position the reader set that shows for those files there, and is
  /// recorded on each part of the series a file is a member of. Refused as
  /// invalid when [position] does not parse under [order], and with a
  /// conflict when a file is no longer in the series. [sourceLocations] are
  /// the shelf's, as [LibraryEditions.page] takes them, so files changed
  /// since it was shown count.
  Future<void> setSeriesPosition(
    String seriesId,
    List<String> files,
    String position,
    SeriesPositionOrder order, {
    List<String> sourceLocations = const [],
  }) {
    final raw = position.trim();
    final key = switch (order) {
      SeriesPositionOrder.decimal => _decimalKey(raw),
      SeriesPositionOrder.component => _componentKey(raw),
    };
    if (raw.isEmpty || raw.length > 32 || key == null) {
      throw const CoreException.invalidRequest('Invalid series position.');
    }
    final kind = _positionKind(
      raw,
      key,
      components: order == SeriesPositionOrder.component,
    )!;
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _reconcileSeries(db);
      final series = _liveSeries(db, seriesId);
      final decided = _nextDecision(db);
      final memberships = db.prepare('''SELECT m.part_id, min(m.identity)
        FROM series_file_evidence f JOIN series_file_members m
          ON m.edition_id = f.edition_id AND m.file_key = f.file_key
        WHERE (f.file_key = ?1 OR f.hash_key = ?1) AND m.series_id = ?2
        GROUP BY m.part_id''');
      try {
        final found = [
          for (final file in _currentFiles(db, files))
            (file, memberships.select([file, series])),
        ];
        if (found.any((f) => f.$2.isEmpty)) {
          throw const CoreException.conflict(seriesChangedMessage);
        }
        for (final (file, parts) in found) {
          _setPosition(
            db,
            series,
            file,
            {
              for (final row in parts)
                row.columnAt(0) as String: row.columnAt(1) as String?,
            },
            [raw, order.name, key, kind, decided],
          );
        }
      } finally {
        memberships.close();
      }
      db.execute('UPDATE edition_page_state SET generation = generation + 1');
    });
  }

  /// Clear the positions the reader set that show for [files] in
  /// [seriesId], and nothing else: their metadata places them there again.
  /// [sourceLocations] are as [setSeriesPosition] takes them.
  Future<void> clearSeriesPosition(
    String seriesId,
    List<String> files, {
    List<String> sourceLocations = const [],
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _reconcileSeries(db);
      final series = _liveSeries(db, seriesId);
      for (final file in _currentFiles(db, files)) {
        _clearPositions(db, series, file);
      }
      db.execute('UPDATE edition_page_state SET generation = generation + 1');
    });
  }

  /// Split [seriesId] into new series (RFD 24): each of [groups] names one,
  /// with the files, from [seriesFiles], the reader assigned to it. Every
  /// file of the series is assigned to exactly one. While the split stands
  /// each file is in its new series with the position it showed in
  /// [seriesId], and in neither [seriesId] nor a part of it; the identities
  /// the series held are protected, so no rescan joins what the reader
  /// split and a file that names one stays unresolved. What the reader
  /// recorded in [seriesId] about membership and position is set aside, not
  /// deleted; removals and rejections stay in force. Returns the new series,
  /// in the order of [groups]. Refused as invalid with fewer than two
  /// groups, an empty group or name, or a file in two groups, and with a
  /// conflict when the files are not those the series has now or a file's
  /// content is not yet known: a split names content, so two copies of one
  /// book cannot land on both sides. [sourceLocations] are the shelf's, as
  /// [LibraryEditions.page] takes them, so files changed since it was shown
  /// count.
  Future<List<String>> splitSeries(
    String seriesId,
    List<({String name, List<String> files})> groups, {
    List<String> sourceLocations = const [],
  }) {
    final names = [for (final group in groups) group.name.trim()];
    if (groups.length < 2 ||
        groups.any((g) => g.files.isEmpty) ||
        names.any((n) => n.isEmpty || n.length > seriesNameLimit)) {
      throw const CoreException.invalidRequest('Invalid series split.');
    }
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      _reconcileSeries(db);
      final series = _canonicalSeries(db, seriesId);
      if (!_seriesExists(db, series) || _splitAway(db, series)) {
        throw const CoreException.notFound('Series not found.');
      }
      if (_liveSeries(db, series) != series) {
        throw const CoreException.conflict(seriesChangedMessage);
      }
      final assigned = [
        for (final group in groups) _currentFiles(db, group.files),
      ];
      final all = [for (final files in assigned) ...files];
      if (all.toSet().length != all.length) {
        throw const CoreException.invalidRequest('Invalid series split.');
      }
      if (all.any((key) => !key.startsWith('hash:'))) {
        throw const CoreException.conflict(seriesChangedMessage);
      }
      // What each member file shows now, by either of its keys, read once,
      // and whether the series is a manga series.
      final shown = <String, Set<String>>{};
      final rows = <String, List<List<Object?>>>{};
      var manga = 0;
      for (final row in db.select(
        '''SELECT DISTINCT f.file_key, f.hash_key, m.manga, m.identity,
          -- Only the sources whose assertions made it a member.
          (SELECT json_group_array(DISTINCT a.source)
            FROM series_file_assertions a WHERE a.edition_id = m.edition_id
              AND a.file_key = m.file_key AND a.identity = m.identity
              AND ${_assertionCounts('a')} AND ${_splitAllows('a')}),
          m.unit, m.unit_position, m.unit_key, m.position, m.position_key,
          m.position_kind
        FROM series_file_members m JOIN series_file_evidence f
          ON f.edition_id = m.edition_id AND f.file_key = m.file_key
        WHERE m.series_id = ?''',
        [series],
      )) {
        final keys = {row.columnAt(0) as String, ?row.columnAt(1) as String?};
        final value = row.values.sublist(3);
        if (row.columnAt(2) == 1) manga = 1;
        for (final key in keys) {
          (shown[key] ??= {}).addAll(keys);
          final list = rows[key] ??= [];
          if (!list.any((v) => _sameValues(v, value))) list.add(value);
        }
      }
      // Every member file is assigned, and every assigned file is one.
      final covered = {for (final key in all) ...?shown[key]};
      if (all.any((key) => !shown.containsKey(key)) ||
          shown.keys.any((key) => !covered.contains(key))) {
        throw const CoreException.conflict(seriesChangedMessage);
      }
      final parts = _partsOf(db, series);
      final identities = [
        for (final row in db.select(
          '''SELECT value FROM json_each(?1)
          UNION SELECT identity FROM series_aliases
            WHERE target IN (SELECT value FROM json_each(?1))
          UNION SELECT identity FROM series_gains
            WHERE series_id IN (SELECT value FROM json_each(?1))
          UNION SELECT coalesce(a.target, g.identity) FROM series_gains g
            LEFT JOIN series_aliases a ON a.identity = g.identity
            WHERE g.series_id IN (SELECT value FROM json_each(?1))
          ORDER BY 1''',
          [
            jsonEncode({series, ...parts}.toList()),
          ],
        ))
          row.columnAt(0) as String,
      ];
      final split = 'split:${newUuid()}';
      final now = DateTime.now().toUtc().toIso8601String();
      db.execute('INSERT INTO series_splits VALUES (?, ?, ?, ?)', [
        split,
        series,
        jsonEncode(identities),
        _nextDecision(db),
      ]);
      final record = db.prepare(
        '''INSERT INTO series_split_members (split_id, file_key, series_id,
          identity, sources, manga, unit, unit_position, unit_key, position,
          position_key, position_kind)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
      );
      try {
        final made = <String>[];
        for (final (i, files) in assigned.indexed) {
          final id = 'manual:${newUuid()}';
          db.execute(
            '''INSERT INTO series_names (id, name, search_name, created_at)
            VALUES (?, ?, ?, ?)''',
            [id, names[i], _normalized(names[i]), now],
          );
          db.execute('INSERT INTO series_split_results VALUES (?, ?)', [
            id,
            split,
          ]);
          for (final file in files) {
            for (final value in rows[file]!) {
              record.execute([
                split,
                file,
                id,
                value[0],
                value[1],
                manga,
                ...value.skip(2),
              ]);
            }
          }
          made.add(id);
        }
        db.execute('UPDATE edition_page_state SET generation = generation + 1');
        return made;
      } finally {
        record.close();
      }
    });
  }

  /// Clear the split that made [seriesId], or the one split whose books the
  /// reader merged into it (RFD 24): its protection and its
  /// assignments end, what it set aside applies again, and every book goes
  /// where the corrections that remain put it. A series it made, or one its
  /// books were merged into, that holds no other book is forgotten. Refused
  /// with not found when no split that stands made [seriesId].
  Future<void> clearSeriesSplit(String seriesId) => _store.transaction((db) {
    // The split that made [seriesId], else the one split whose books are in
    // it now; several are refused, as is none.
    var splits = [
      for (final row in db.select(
        'SELECT split_id FROM series_split_results WHERE series_id = ?',
        [seriesId],
      ))
        row.columnAt(0) as String,
    ];
    if (splits.isEmpty) {
      splits = [
        for (final row in db.select(
          '''SELECT DISTINCT split_id FROM series_split_members
          WHERE series_id = ?''',
          [_canonicalSeries(db, seriesId)],
        ))
          row.columnAt(0) as String,
      ];
    }
    if (splits.length > 1) {
      throw const CoreException.conflict(seriesChangedMessage);
    }
    if (splits.isEmpty) {
      throw const CoreException.notFound('Series not found.');
    }
    final split = splits.single;
    final made = [
      for (final row in db.select(
        '''SELECT series_id FROM series_split_results WHERE split_id = ?1
        UNION SELECT series_id FROM series_split_members WHERE split_id = ?1''',
        [split],
      ))
        row.columnAt(0) as String,
    ];
    db.execute('DELETE FROM series_splits WHERE id = ?', [split]);
    for (final id in made) {
      _forgetIfEmpty(db, id);
    }
    db.execute('UPDATE edition_page_state SET generation = generation + 1');
  });

  /// Undo the move of [seriesId] onto RFD 24's reading of Volume: every part
  /// of it holds the identities it held before, and each book goes where its
  /// assertions name now. The parts gain no identity afterwards. Changes no
  /// other correction. A series that did not move but whose runs the reader
  /// treated as one series has that merge undone instead.
  Future<void> useSourceMetadata(String seriesId) => _store.transaction((db) {
    _reconcileShown(db);
    final series = _canonicalSeries(db, seriesId);
    final parts = [
      for (final row in db.select(
        'SELECT part_id FROM series_parts WHERE series_id = ?',
        [series],
      ))
        row.columnAt(0) as String,
    ];
    // The move, _Treat as one series_ and runs merged by hand are separate
    // corrections, undone one at a time in that order. Undoing runs merged
    // by hand reads their Volume as the run again; the merge itself, and
    // any later merge of the result, stand.
    final merged = parts.isEmpty ? _runsMergeOf(db, series) : null;
    final joined = parts.isEmpty && merged == null
        ? [
            for (final row in db.select(
              '''SELECT j.identity FROM series_runs_joined j
              LEFT JOIN series_aliases a ON a.identity = j.identity
              WHERE coalesce(a.target, j.identity) = ?''',
              [series],
            ))
              row.columnAt(0) as String,
          ]
        : const <String>[];
    if (parts.isEmpty && merged == null && joined.isEmpty) {
      throw const CoreException.notFound('Series not found.');
    }
    if (joined.isNotEmpty) {
      db.execute(
        'DELETE FROM series_runs_joined WHERE identity IN (SELECT value FROM json_each(?))',
        [jsonEncode(joined)],
      );
      _rederiveIdentities(db, joined.toSet());
    }
    final now = DateTime.now().toUtc().toIso8601String();
    for (final part in parts) {
      db.execute(
        'INSERT INTO series_moves_undone VALUES (?, ?) ON CONFLICT DO NOTHING',
        [part, now],
      );
    }
    if (merged case (final name, final creators)) {
      final row = db.select(
        'DELETE FROM series_runs_merged WHERE name = ? AND creators = ? '
        'RETURNING accepted',
        [name, creators],
      ).single;
      if (row.columnAt(0) == 1) {
        db.execute('DELETE FROM series_accepted WHERE identity = ?', [
          jsonEncode(['comicinfo', name, jsonDecode(creators), '']),
        ]);
      }
      _rederiveName(db, name, creators);
    }
    db.execute('UPDATE edition_page_state SET generation = generation + 1');
  });

  /// _Treat as one series_ (RFD 24) for the books [candidateId], a
  /// [SeriesCandidate.mergesRuns] candidate, names: for that series name and
  /// creators the run is left out and Volume is read as the collected volume,
  /// for later files too. Creator-less books are grouped as one series as
  /// well. It survives rescans; [useSourceMetadata] undoes it.
  Future<void> treatAsOneSeries(String candidateId) => _store.transaction((db) {
    if (!candidateId.startsWith(_runsPrefix)) {
      throw const CoreException.invalidRequest('Not a runs candidate.');
    }
    final [name as String, creators as List] =
        jsonDecode(candidateId.substring(_runsPrefix.length)) as List;
    final encoded = jsonEncode(creators);
    // Only the offer as it stands: names merged or no longer under two runs
    // since the row was shown are not merged, and neither is one whose
    // books changed and are not on the shelf yet.
    if (db.select('''SELECT 1 FROM edition_page_state WHERE dirty != 0
        UNION ALL SELECT 1 FROM edition_page_dirty LIMIT 1''').isNotEmpty) {
      throw _changedFiles;
    }
    _reconcileSeries(db);
    if (db.select(
      'SELECT 1 FROM series_run_offers WHERE key_name = ? AND creators = json(?)',
      [name, encoded],
    ).isEmpty) {
      throw const CoreException.notFound('Series not found.');
    }
    final runless = jsonEncode(['comicinfo', name, creators, '']);
    final accept =
        creators.isEmpty &&
        db.select('SELECT 1 FROM series_accepted WHERE identity = ?', [
          runless,
        ]).isEmpty;
    db.execute(
      'INSERT INTO series_runs_merged VALUES (?, ?, ?) ON CONFLICT DO NOTHING',
      [name, encoded, accept ? 1 : 0],
    );
    if (accept) {
      db.execute('INSERT INTO series_accepted VALUES (?, ?)', [
        runless,
        DateTime.now().toUtc().toIso8601String(),
      ]);
    }
    _rederiveName(db, name, encoded);
    db.execute('UPDATE edition_page_state SET generation = generation + 1');
  });

  /// The series [editionId] folds into, or null when it is in none or the
  /// series is hidden by [hideAdult]. A book alone in its series has no card,
  /// so this is how the reader reaches that series.
  Future<SeriesSummary?> seriesOf(String editionId, {bool hideAdult = false}) =>
      _store.transaction((db) {
        _reconcileSeries(db);
        return _seriesSummary(
          db,
          'SELECT series_id FROM series_chapters WHERE edition_id = ?1',
          editionId,
          hideAdult: hideAdult,
        );
      });

  /// Every edition one shelf lists, unbounded by paging, for Select all,
  /// with its files as decisions name them now, in the order the shelf
  /// shows them: by [sort], or a series' order. The arguments match
  /// [LibraryEditions.page]; a folded shelf lists its books, not its series
  /// cards.
  Future<Map<String, SeriesFiles>> shelfBooks({
    required List<String> sourceLocations,
    String query = '',
    BookFormat? format,
    String? seriesId,
    LibrarySort sort = LibrarySort.recent,
    bool hideAdult = false,
    bool groupSeries = true,
  }) {
    final locations = sourceLocations.toSet().toList()..sort();
    return _store.transaction((db) {
      _reconcilePages(db, null, locations);
      final (:conditions, :arguments, :folds) = _shelfFilter(
        db,
        query,
        format,
        hideAdult,
        groupSeries: groupSeries,
        seriesId: seriesId,
      );
      final where = conditions.isEmpty ? '' : conditions.join(' AND ');
      final rows = seriesId != null
          ? db.select(
              '''SELECT p.id FROM series_chapters c
              JOIN edition_pages p ON p.id = c.edition_id
              WHERE c.series_id = ? ${where.isEmpty ? '' : 'AND $where'}
              ORDER BY c.unit_rank, c.missing_position, c.position_key,
                c.title, c.content_key, c.edition_id''',
              [seriesId, ...arguments],
            )
          : db.select(
              '''SELECT id FROM ${folds ? 'series_standalone' : 'edition_pages'}
              ${where.isEmpty ? '' : 'WHERE $where'}
              ORDER BY ${switch (sort) {
                LibrarySort.recent => 'recent DESC, title, id',
                LibrarySort.author => 'missing_author, author, title, id',
                LibrarySort.title => 'title, id',
              }}''',
              arguments,
            );
      return _filesOf(db, [for (final row in rows) row.columnAt(0) as String]);
    });
  }
}

/// How decisions name [edition]'s files as the shelf showed them: by content
/// wherever it is known, an opened book's hash or an unopened source's
/// digest, else by an unopened source's key, which carries its revision. A
/// source with neither is [SeriesFiles.unread] until its digest is read, and
/// known only by the listing that showed it: [listings], from the
/// [EditionPage] that showed [edition].
SeriesFiles seriesFilesOf(BookEdition edition, Map<String, int> listings) {
  final keys = <String>[];
  final unread = <UnreadSeriesFile>[];
  for (final file in edition.files) {
    if (file.key.startsWith('hash:')) {
      keys.add(file.key);
    } else if (file.digest case final digest?) {
      keys.add(contentEditionKey(digest));
    } else if (file.key.startsWith('source:')) {
      final [location, locator, size, revision] =
          jsonDecode(file.key.substring('source:'.length)) as List;
      if (revision != null) {
        keys.add(file.key);
      } else {
        unread.add((
          locationId: location as String,
          key: locator as String,
          size: size as int?,
          name: file.name,
          listing: listings[location] ?? 0,
        ));
      }
    }
  }
  return (keys: keys, unread: unread);
}

// [seriesFilesOf] for the library's current state, without decoding payloads.
Map<String, SeriesFiles> _filesOf(Database db, List<String> editionIds) {
  final ids = jsonEncode(editionIds);
  final keys = {for (final id in editionIds) id: <String>[]};
  final unread = {for (final id in editionIds) id: <UnreadSeriesFile>[]};
  final listings = _seriesListings(db);
  // Opened books only: the shelf keeps a removed book's member record while
  // its notes name the edition, but the shelf no longer shows it.
  for (final row in db.select(
    '''SELECT m.edition_id, m.file_key FROM shelf_members m
    WHERE m.file_key GLOB 'hash:*' AND m.edition_id IN (SELECT value FROM json_each(?))
      AND EXISTS (SELECT 1 FROM books b WHERE b.content_hash = substr(m.file_key, 6))''',
    [ids],
  )) {
    keys[row.columnAt(0) as String]?.add(row.columnAt(1) as String);
  }
  for (final row in db.select(
    '''SELECT p.id, f.location_id, f.locator_key, f.size, f.revision,
      f.content_hash, f.name
    FROM edition_page_files p JOIN library_source_files f
      ON f.location_id = p.location AND f.locator_key = p.locator
    WHERE p.id IN (SELECT value FROM json_each(?))''',
    [ids],
  )) {
    final id = row.columnAt(0) as String;
    final locator = (
      locationId: row.columnAt(1) as String,
      key: row.columnAt(2) as String,
    );
    final size = row.columnAt(3) as int?;
    final revision = row.columnAt(4) as String?;
    if (row.columnAt(5) case final String hash) {
      keys[id]?.add(contentEditionKey(hash));
    } else if (revision != null) {
      keys[id]?.add(sourceEditionKey(locator, size, revision));
    } else {
      unread[id]?.add((
        locationId: locator.locationId,
        key: locator.key,
        size: size,
        name: row.columnAt(6) as String,
        listing: listings[locator.locationId] ?? 0,
      ));
    }
  }
  return {
    for (final id in editionIds)
      if (keys[id]!.isNotEmpty || unread[id]!.isNotEmpty)
        id: (keys: keys[id]!, unread: unread[id]!),
  };
}

String _canonicalSeries(Database db, String id) =>
    db
            .select('SELECT target FROM series_aliases WHERE identity = ?', [
              id,
            ])
            .firstOrNull
            ?.columnAt(0)
        as String? ??
    id;

bool _seriesExists(Database db, String id) => db
    .select(
      '''SELECT 1 FROM series_names WHERE id = ?1 UNION ALL
  SELECT 1 FROM series_evidence e LEFT JOIN series_aliases a USING (identity)
  WHERE coalesce(a.target, e.identity) = ?1 LIMIT 1''',
      [id],
    )
    .isNotEmpty;

bool _readerNamed(String series) => series.startsWith('manual:');

/// The series the shelf shows [id] in: the one its joined series shows as.
/// Needs series_parts.
String _liveSeries(Database db, String id) {
  final series = _canonicalSeries(db, id);
  return db
              .select('SELECT series_id FROM series_parts WHERE part_id = ?', [
                series,
              ])
              .firstOrNull
              ?.columnAt(0)
          as String? ??
      series;
}

/// [parts], when series [id] still shows on the shelf as itself with
/// exactly those parts; a decision about the series as the reader saw it is
/// refused with a conflict otherwise. Needs series_parts.
List<String> _shownAs(Database db, String id, List<String> parts) {
  if (!_seriesExists(db, _canonicalSeries(db, id))) {
    throw const CoreException.notFound('Series not found.');
  }
  final series = _liveSeries(db, id);
  if (series != id || !_sameList(_partsOf(db, series), parts)) {
    throw const CoreException.conflict(seriesChangedMessage);
  }
  return parts;
}

/// [SeriesChoice.parts] for [series]: the series of each identity the parts
/// of joined series [series] share, by id, when there is more than one.
/// Needs series_parts and series_file_members.
List<SeriesChoice> _placementParts(Database db, String series) {
  final ids = [
    for (final row in db.select(
      '''SELECT DISTINCT coalesce(a.target, g.identity)
      FROM series_parts p JOIN series_gains g ON g.series_id = p.part_id
      LEFT JOIN series_aliases a ON a.identity = g.identity
      WHERE p.series_id = ? ORDER BY 1''',
      [series],
    ))
      row.columnAt(0) as String,
  ];
  if (ids.length < 2) return const [];
  return [
    for (final id in ids)
      SeriesChoice(
        id,
        db
                .select(
                  // Each by the name its own books give, not one the reader
                  // gave the joined series, which every part carries.
                  '''SELECT coalesce(
                    ${_assertedName('coalesce(a.target, e.identity) = ?1')},
                    (SELECT name FROM series_names WHERE id = ?1), '')''',
                  [id],
                )
                .single
                .columnAt(0)
            as String,
        db
                .select(
                  '''SELECT count(DISTINCT edition_id) FROM series_file_members
                  WHERE series_id = ? AND part_id = ?''',
                  [series, id],
                )
                .single
                .columnAt(0)
            as int,
        author: _seriesCreators(db, id),
        run: switch (_seriesRun(id)) {
          '' => null,
          final run => run,
        },
      ),
  ];
}

/// The parts of joined series [series], sorted, or only [series].
List<String> _partsOf(Database db, String series) {
  final parts = [
    for (final row in db.select(
      'SELECT part_id FROM series_parts WHERE series_id = ? ORDER BY 1',
      [series],
    ))
      row.columnAt(0) as String,
  ];
  return parts.isEmpty ? [series] : parts;
}

bool _sameValues(List<Object?> a, List<Object?> b) =>
    a.length == b.length &&
    [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((same) => same);

bool _sameList(List<String> a, List<String> b) =>
    a.length == b.length &&
    [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((same) => same);

/// Record as merged by hand the runs that merging [source] into
/// [destination] brings together: identities of one ComicInfo name and
/// creators, under different runs, one held by each side before the merge
/// (the series itself and the identities aliased to it). Runs already
/// together on one side stay as the reader left them, also after they undid
/// their reading. Call before the aliases are flattened. Returns those newly
/// recorded.
Set<String> _recordJoinedRuns(Database db, String source, String destination) =>
    {
      for (final row in db.select(
        '''WITH held AS (
      SELECT identity AS id, target AS side FROM series_aliases
        WHERE target IN (?1, ?2)
      UNION SELECT ?1, ?1 UNION SELECT ?2, ?2)
    INSERT OR IGNORE INTO series_runs_joined
    SELECT h.id, ?3 FROM held h
    WHERE h.id GLOB '[[]*' AND json_extract(h.id, '\$[0]') = 'comicinfo'
      AND EXISTS (SELECT 1 FROM held o WHERE o.side != h.side
        AND o.id GLOB '[[]*' AND json_extract(o.id, '\$[0]') = 'comicinfo'
        AND json_extract(o.id, '\$[1]') = json_extract(h.id, '\$[1]')
        AND json(json_extract(o.id, '\$[2]')) = json(json_extract(h.id, '\$[2]'))
        AND json_extract(o.id, '\$[3]') != json_extract(h.id, '\$[3]'))
    RETURNING identity''',
        [source, destination, DateTime.now().toUtc().toIso8601String()],
      ))
        row.columnAt(0) as String,
    };

String _seriesRun(String series) =>
    _readerNamed(series) ? '' : (jsonDecode(series) as List)[3] as String;

/// A file of [SeriesCorrections.seriesFiles] that names neither its content
/// nor its revision: it must be read before a decision can name it, and
/// before its connection's next listing ([listing] counts those so far).
typedef UnreadSeriesFile = ({
  String locationId,
  String key,
  int? size,
  String name,
  int listing,
});

/// How many listing scans [locationId] has had: a digest read from one of its
/// files is that file's only while this has not changed. 0 on stores opened
/// at older schemas, which do not count them.
int seriesListingScans(Database db, String locationId) =>
    _keepsSeriesCorrections(db)
    ? db
                  .select(
                    'SELECT scans FROM series_listings WHERE location_id = ?',
                    [locationId],
                  )
                  .firstOrNull
                  ?.columnAt(0)
              as int? ??
          0
    : 0;

/// How many listing scans each connection has had, as [EditionPage.listings].
Map<String, int> _seriesListings(Database db) => {
  for (final row in db.select('SELECT location_id, scans FROM series_listings'))
    row.columnAt(0) as String: row.columnAt(1) as int,
};

/// A chosen book's files as series decisions name them, and those still to
/// read. Decisions take [keys] as they were when the book was chosen, so
/// bytes that change meanwhile are refused rather than decided about.
typedef SeriesFiles = ({List<String> keys, List<UnreadSeriesFile> unread});

/// The books changed after they were chosen.
const _changedFiles = CoreException.conflict(
  'The books changed. Choose them again.',
);

/// Whether [key] still names a file in the library: an opened book or an
/// unopened source by its content, or a source at the listed revision.
bool _isCurrentFile(Database db, String key) {
  if (key.startsWith('hash:')) {
    return db
        .select(
          '''SELECT 1 FROM books WHERE content_hash = ?1 UNION ALL
      SELECT 1 FROM library_source_files WHERE content_hash = ?1 LIMIT 1''',
          [key.substring(5)],
        )
        .isNotEmpty;
  }
  final [location, locator, size, revision] =
      jsonDecode(key.substring('source:'.length)) as List;
  return db
      .select(
        '''SELECT 1 FROM library_source_files WHERE location_id = ? AND
    locator_key = ? AND size IS ? AND revision IS ?''',
        [location, locator, size, revision],
      )
      .isNotEmpty;
}

// The keys a decision writes, checked current. A digest learned since a
// source was decided about by its revision now names it, so those decisions
// move to the hash first and the newest decision about the file stands.
// Unopened sources read for their digest are remembered, to be read again.
List<String> _currentFiles(Database db, List<String> keys) {
  if (keys.isEmpty) {
    throw const CoreException.invalidRequest('No books chosen.');
  }
  final files = <String>{};
  for (final key in keys) {
    if (!_isCurrentFile(db, key)) throw _changedFiles;
    if (key.startsWith('source:')) {
      final [location, locator, size, revision] =
          jsonDecode(key.substring('source:'.length)) as List;
      final hash =
          db
                  .select(
                    '''SELECT content_hash FROM library_source_files
              WHERE location_id = ? AND locator_key = ? AND size IS ?
                AND revision IS ? AND content_hash IS NOT NULL''',
                    [location, locator, size, revision],
                  )
                  .firstOrNull
                  ?.columnAt(0)
              as String?;
      if (hash == null) {
        files.add(key);
        continue;
      }
      _adoptSourceCorrections(db, key, hash);
      files.add(contentEditionKey(hash));
      continue;
    }
    final hash = key.substring(5);
    for (final row in db.select(
      '''SELECT location_id, locator_key, size, revision
      FROM library_source_files WHERE content_hash = ?''',
      [hash],
    )) {
      _adoptSourceCorrections(
        db,
        sourceEditionKey(
          (
            locationId: row.columnAt(0) as String,
            key: row.columnAt(1) as String,
          ),
          row.columnAt(2) as int?,
          row.columnAt(3) as String?,
        ),
        hash,
      );
    }
    // A digest read from a file with no revision is forgotten on each scan,
    // so the file is read again while a decision names this content.
    db.execute(
      '''INSERT OR IGNORE INTO series_read_sources
      SELECT location_id, locator_key, content_hash FROM library_source_files
      WHERE content_hash = ? AND revision IS NULL''',
      [hash],
    );
    files.add(key);
  }
  return files.toList();
}

/// Records one decision about a file and series, replacing an earlier one.
const _decide = '''INSERT INTO series_file_corrections VALUES (?, ?, ?, ?, ?, ?)
  ON CONFLICT DO UPDATE SET removed = excluded.removed, decided = excluded.decided,
    covers = excluded.covers, suppressed = excluded.suppressed''';

/// Where moved decisions meet another about the same file and series, the
/// later stands.
const _keepLater = '''ON CONFLICT DO UPDATE SET removed = excluded.removed,
  decided = excluded.decided, covers = excluded.covers,
  suppressed = excluded.suppressed
  WHERE excluded.decided > series_file_corrections.decided''';

int _nextDecision(Database db) =>
    (db
                .select('''SELECT max(decided) FROM (
                  SELECT decided FROM series_file_corrections
                  ${_keepsPositions(db) ? 'UNION ALL SELECT decided FROM series_positions' : ''})''')
                .single
                .columnAt(0)
            as int? ??
        0) +
    1;

void _place(Database db, String series, List<String> files) {
  final decided = _nextDecision(db);
  final left = <String>{};
  final previous = db.prepare('''SELECT series_id FROM series_file_corrections
    WHERE file_key = ? AND removed = 0 AND series_id != ?''');
  final clear = db.prepare('''DELETE FROM series_file_corrections
    WHERE file_key = ? AND removed = 0''');
  final decide = db.prepare(_decide);
  try {
    for (final key in _currentFiles(db, files)) {
      // One placement per file: a later choice replaces the earlier one.
      for (final row in previous.select([key, series])) {
        left.add(row.columnAt(0) as String);
      }
      clear.execute([key]);
      decide.execute([key, series, 0, decided, null, null]);
    }
  } finally {
    previous.close();
    clear.close();
    decide.close();
  }
  for (final id in left) {
    _forgetIfEmpty(db, id);
  }
  _keepSeriesName(db, series);
  db.execute('UPDATE edition_page_state SET generation = generation + 1');
}

/// A ComicInfo series the reader's decisions target keeps its name and
/// creators after its own books leave the library.
void _keepSeriesName(Database db, String series) {
  if (_readerNamed(series) ||
      db.select('SELECT 1 FROM series_names WHERE id = ?', [
        series,
      ]).isNotEmpty) {
    return;
  }
  // From an assertion the reader did not reject, so a rejected spelling is
  // not what the series keeps.
  final name =
      db
              .select(
                '''SELECT e.name FROM series_file_assertions e
    LEFT JOIN series_aliases a USING (identity)
    WHERE coalesce(a.target, e.identity) = ?1
      AND ${_notRejected('e', 'e.source')}
    ORDER BY e.identity != ?1, e.name LIMIT 1''',
                [series],
              )
              .firstOrNull
              ?.columnAt(0)
          as String?;
  if (name == null) return;
  db.execute('INSERT INTO series_names VALUES (?, ?, ?, ?, ?)', [
    series,
    name,
    _normalized(name),
    DateTime.now().toUtc().toIso8601String(),
    _seriesCreators(db, series) ?? '',
  ]);
}

/// The creators that tell a ComicInfo series from its namesakes, as its
/// books spell them: kept with its name, else read from a book asserting it,
/// else the normalized creators of its identity. Null for a series the
/// reader named or one asserted without creators.
String? _seriesCreators(Database db, String series) {
  if (_readerNamed(series)) return null;
  final kept =
      db
              .select('SELECT creators FROM series_names WHERE id = ?', [
                series,
              ])
              .firstOrNull
              ?.columnAt(0)
          as String?;
  if (kept != null) return kept.isEmpty ? null : kept;
  for (final row in db.select(
    '''SELECT p.payload FROM series_evidence e
    JOIN edition_pages p ON p.id = e.edition_id WHERE e.identity = ? LIMIT 1''',
    [series],
  )) {
    for (final file in _decodeEdition(row.columnAt(0) as String).files) {
      if (_comicIdentity(file.publication, mergedRuns: _mergedRuns(db)) !=
              series &&
          _comicIdentity(file.publication, asRun: true) != series &&
          !(file.publication.epubSeries ?? const <EpubSeriesAssertion>[]).any(
            (s) => _epubIdentity(s, file.publication) == series,
          )) {
        continue;
      }
      final names = [
        for (final name in file.publication.contributors)
          if (name.trim().isNotEmpty) name.trim(),
      ];
      return names.isEmpty ? null : names.join(', ');
    }
  }
  final creators = switch (jsonDecode(series)) {
    [_, _, final List creators, _] => creators.cast<String>(),
    _ => const <String>[],
  };
  return creators.isEmpty ? null : creators.join(', ');
}

/// Forget a kept name no placement or merge relies on any more. A series the
/// reader named has no other members, so its removals go with it; a ComicInfo
/// series keeps them, as its books still name it.
void _forgetIfEmpty(Database db, String series) {
  if (db
      .select(
        '''SELECT 1 FROM series_file_corrections WHERE series_id = ?1
    AND removed = 0 UNION ALL
    SELECT 1 FROM series_aliases WHERE target = ?1
    ${_keepsSplits(db) ? 'UNION ALL SELECT 1 FROM ($_splitMade) WHERE series_id = ?1 UNION ALL SELECT 1 FROM series_split_kept WHERE series_id = ?1' : ''}
    LIMIT 1''',
        [series],
      )
      .isNotEmpty) {
    return;
  }
  db.execute('DELETE FROM series_names WHERE id = ?', [series]);
  if (_readerNamed(series)) {
    db.execute('DELETE FROM series_file_corrections WHERE series_id = ?', [
      series,
    ]);
    db.execute('DELETE FROM series_given_names WHERE series_id = ?', [series]);
    db.execute('DELETE FROM series_positions WHERE series_id = ?', [series]);
  }
}

/// The series a position the reader set in [p]'s series shows in now, its
/// merges and joins followed.
String _positionSeries(String p) =>
    '''coalesce(
    (SELECT j.series_id FROM series_parts j WHERE j.part_id = coalesce(
      (SELECT target FROM series_aliases WHERE identity = $p.series_id),
      $p.series_id)),
    (SELECT target FROM series_aliases WHERE identity = $p.series_id),
    $p.series_id)''';

/// The positions the reader set that apply to each series member, one row
/// each: those set in the series it shows in, merges and joins followed;
/// else, while there are none, those set under the identity of the
/// counting assertion that makes it a member, as that assertion reads
/// Volume now or did. A book the reader placed has no such assertion.
/// Needs series_file_members.
final _positionsApplying =
    '''SELECT DISTINCT p.rowid AS row, m.series_id,
    m.edition_id, m.file_key, e.hash_key, p.position, p.position_key,
    p.position_kind, p.series_id AS owner, p.identity,
    ${_positionSeries('p')} = m.series_id AS direct
  FROM series_file_members m
  JOIN series_file_evidence e ON e.edition_id = m.edition_id
    AND e.file_key = m.file_key
  JOIN series_positions p ON p.file_key IN (m.file_key, e.hash_key)
  WHERE p.series_id NOT IN ($_protected)
    AND coalesce((SELECT target FROM series_aliases WHERE identity = p.series_id),
      p.series_id) NOT IN ($_protected)
    AND (${_positionSeries('p')} = m.series_id
    OR (m.identity IS NOT NULL AND p.identity IS NOT NULL
      AND EXISTS (SELECT 1 FROM series_file_assertions s
        WHERE s.edition_id = m.edition_id AND s.file_key = m.file_key
          AND s.identity = m.identity AND ${_notRejected('s', 's.source')}
          AND p.identity IN (s.identity, s.run_identity, s.volume_identity))
      AND NOT EXISTS (SELECT 1 FROM series_positions o
        WHERE o.file_key IN (m.file_key, e.hash_key)
          AND ${_positionSeries('o')} = m.series_id)))''';

/// Set [file]'s position in [series]: it replaces the positions set in that
/// series, on every part they were set in, and is recorded on each of
/// [parts], with the identity each gives. A position set in another series
/// that shows there only while none was set there stays with that series.
void _setPosition(
  Database db,
  String series,
  String file,
  Map<String, String?> parts,
  List<Object?> value,
) {
  final owners = <String, String?>{
    for (final row in db.select(
      '''SELECT owner, identity FROM ($_positionsApplying)
      WHERE direct AND series_id = ?1 AND ?2 IN (file_key, hash_key)''',
      [series, file],
    ))
      row.columnAt(0) as String: row.columnAt(1) as String?,
    ...parts,
  };
  db.execute(
    '''DELETE FROM series_positions WHERE rowid IN (
      SELECT row FROM ($_positionsApplying)
      WHERE direct AND series_id = ?1 AND ?2 IN (file_key, hash_key))''',
    [series, file],
  );
  final record = db.prepare(
    'INSERT INTO series_positions VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
  );
  try {
    for (final MapEntry(key: owner, value: identity) in owners.entries) {
      record.execute([file, owner, identity, ...value]);
    }
  } finally {
    record.close();
  }
}

/// Delete the positions the reader set that show for [file] in [series].
void _clearPositions(Database db, String series, String file) => db.execute(
  '''DELETE FROM series_positions WHERE rowid IN (
    SELECT row FROM ($_positionsApplying)
    WHERE series_id = ?1 AND ?2 IN (file_key, hash_key))''',
  [series, file],
);

/// Stores opened at schemas before 38 keep no splits.
bool _keepsSplits(Database db) => db
    .select("SELECT 1 FROM sqlite_schema WHERE name = 'series_splits'")
    .isNotEmpty;

/// Whether [series] is one a split that stands set apart.
bool _splitAway(Database db, String series) =>
    _keepsSplits(db) &&
    db.select('SELECT 1 FROM ($_protected) WHERE value = ?', [
      series,
    ]).isNotEmpty;

/// Stores opened at schemas before 37 keep no positions the reader set.
bool _keepsPositions(Database db) => db
    .select("SELECT 1 FROM sqlite_schema WHERE name = 'series_positions'")
    .isNotEmpty;

/// Stores opened at schemas before 36 keep no rejections.
bool _keepsRejections(Database db) => db
    .select("SELECT 1 FROM sqlite_schema WHERE name = 'series_rejections'")
    .isNotEmpty;

// Scans also run on stores opened at older schemas, which keep no series
// corrections.
bool _keepsSeriesCorrections(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_schema WHERE name = 'series_file_corrections'",
    )
    .isNotEmpty;

/// A listing scan of [locationId], in its transaction: files shown with
/// neither a digest nor a revision before it can no longer be decided about,
/// and a digest now known for a source revision that decisions name by its
/// key names that file from then on: those decisions move to the digest, the
/// newest standing.
void seriesListingScanned(Database db, String locationId) {
  if (!_keepsSeriesCorrections(db)) return;
  db.execute(
    '''INSERT INTO series_listings VALUES (?, 1)
    ON CONFLICT(location_id) DO UPDATE SET scans = scans + 1''',
    [locationId],
  );
  final candidates = [
    for (final row in db.select(
      '''SELECT file_key FROM series_file_corrections
      WHERE file_key GLOB 'source:*'
      ${_keepsRejections(db) ? "UNION SELECT file_key FROM series_rejections WHERE file_key GLOB 'source:*'" : ''}
      ${_keepsPositions(db) ? "UNION SELECT file_key FROM series_positions WHERE file_key GLOB 'source:*'" : ''}
      ${_keepsSplits(db) ? "UNION SELECT file_key FROM series_split_kept WHERE file_key GLOB 'source:*'" : ''}''',
    ))
      row.columnAt(0) as String,
  ];
  var adopted = false;
  for (final key in candidates) {
    final [location, locator, size, revision] =
        jsonDecode(key.substring('source:'.length)) as List;
    if (location != locationId || revision == null) continue;
    final hash =
        db
                .select(
                  '''SELECT content_hash FROM library_source_files
          WHERE location_id = ? AND locator_key = ? AND size IS ?
            AND revision = ? AND content_hash IS NOT NULL''',
                  [location, locator, size, revision],
                )
                .firstOrNull
                ?.columnAt(0)
            as String?;
    if (hash == null) continue;
    _adoptSourceCorrections(db, key, hash);
    adopted = true;
  }
  if (adopted) {
    db.execute('UPDATE edition_page_state SET generation = generation + 1');
  }
}

/// [hash] was just read for the source at [locator], [size] and [revision],
/// in the transaction that records it: decisions naming that revision by its
/// key move to the digest, the newest standing.
void adoptSeriesDigest(
  Database db,
  BookLocator locator,
  int? size,
  String? revision,
  String hash,
) {
  if (revision == null || !_keepsSeriesCorrections(db)) return;
  final key = sourceEditionKey(locator, size, revision);
  if (db
      .select(
        '''SELECT 1 FROM series_file_corrections WHERE file_key = ?1
    ${_keepsRejections(db) ? 'UNION ALL SELECT 1 FROM series_rejections WHERE file_key = ?1' : ''}
    ${_keepsPositions(db) ? 'UNION ALL SELECT 1 FROM series_positions WHERE file_key = ?1' : ''}
    ${_keepsSplits(db) ? 'UNION ALL SELECT 1 FROM series_split_kept WHERE file_key = ?1' : ''}
    LIMIT 1''',
        [key],
      )
      .isEmpty) {
    return;
  }
  _adoptSourceCorrections(db, key, hash);
  db.execute('UPDATE edition_page_state SET generation = generation + 1');
}

/// Verified admission of an unopened source names its file by content from
/// then on: its corrections move from [sourceKey] to [hash]. The content may
/// already carry decisions of its own; per series the later stands, and the
/// file keeps only its latest placement, so removing it from that series
/// returns it to what its metadata names.
void _adoptSourceCorrections(Database db, String sourceKey, String hash) {
  final key = contentEditionKey(hash);
  db.execute(
    '''INSERT INTO series_file_corrections
    SELECT ?2, series_id, removed, decided, covers, suppressed
    FROM series_file_corrections WHERE file_key = ?1 $_keepLater''',
    [sourceKey, key],
  );
  db.execute('DELETE FROM series_file_corrections WHERE file_key = ?', [
    sourceKey,
  ]);
  // Rejections name the file the same way and follow it to its content.
  if (_keepsRejections(db)) {
    db.execute(
      '''INSERT OR IGNORE INTO series_rejections
      SELECT ?2, source, identity, rejected_at FROM series_rejections
      WHERE file_key = ?1''',
      [sourceKey, key],
    );
    db.execute('DELETE FROM series_rejections WHERE file_key = ?', [sourceKey]);
  }
  if (_keepsPositions(db)) {
    // Of the two keys' positions in one series, those of the later decision
    // stand, all of them.
    db.execute(
      '''WITH latest AS (SELECT series_id, file_key, max(decided) AS decided
        FROM series_positions WHERE file_key IN (?1, ?2)
        GROUP BY series_id, file_key)
      DELETE FROM series_positions WHERE (series_id, file_key) IN (
        SELECT a.series_id, a.file_key FROM latest a JOIN latest b
          ON b.series_id = a.series_id AND b.file_key != a.file_key
        WHERE b.decided > a.decided)''',
      [sourceKey, key],
    );
    db.execute(
      '''INSERT OR IGNORE INTO series_positions
      SELECT ?2, series_id, identity, position, kind, position_key,
        position_kind, decided FROM series_positions WHERE file_key = ?1''',
      [sourceKey, key],
    );
    db.execute('DELETE FROM series_positions WHERE file_key = ?', [sourceKey]);
  }
  if (_keepsSplits(db)) {
    // A placement a split recorded follows the bytes, once.
    db.execute(
      'UPDATE OR IGNORE series_split_kept SET file_key = ? WHERE file_key = ?',
      [key, sourceKey],
    );
    db.execute('DELETE FROM series_split_kept WHERE file_key = ?', [sourceKey]);
  }
  final displaced = [
    for (final row in db.select(
      '''SELECT series_id FROM (SELECT series_id, row_number() OVER (
        ORDER BY decided DESC, series_id) AS latest
        FROM series_file_corrections WHERE file_key = ? AND removed = 0)
      WHERE latest > 1''',
      [key],
    ))
      row.columnAt(0) as String,
  ];
  for (final series in displaced) {
    db.execute(
      '''DELETE FROM series_file_corrections
      WHERE file_key = ? AND series_id = ? AND removed = 0''',
      [key, series],
    );
    _forgetIfEmpty(db, series);
  }
}

/// Each corrected file's current edition: an opened book or a listed source
/// revision named by its key, or an unopened source whose verified digest
/// names the content decided about. A removed copy, or one its edition no
/// longer shows, keeps its corrections, in case it returns, but they decide
/// nothing meanwhile.
/// The standing decision about each shown file and series: the latest one
/// about the file, by its own key or by its content's. A decision follows
/// only the bytes it was made about, as a file's key names them.
const _seriesDecisions = '''SELECT edition_id, file_key, series_id, removed,
    decided, covers, suppressed FROM (
    SELECT *, row_number() OVER (PARTITION BY edition_id, file_key, series_id
      ORDER BY decided DESC, removed DESC) AS latest FROM (
      SELECT f.edition_id, f.file_key, c.series_id, c.removed, c.decided,
        coalesce(c.covers, json_array(c.series_id)) AS covers,
        c.suppressed AS suppressed
      FROM series_file_corrections c
      JOIN series_file_evidence f ON f.file_key = c.file_key
      UNION ALL
      SELECT f.edition_id, f.file_key, c.series_id, c.removed, c.decided,
        coalesce(c.covers, json_array(c.series_id)),
        c.suppressed
      FROM series_file_corrections c
      JOIN series_file_evidence f ON f.hash_key = c.file_key
        AND f.file_key != c.file_key))
  WHERE latest = 1''';

const _runsPrefix = 'runs:';

/// Whether the series `n.id` is a ComicInfo series whose name and creators
/// the reader treated as one series, or holds runs they merged by hand.
const _runsMergedSql =
    """(EXISTS (SELECT 1 FROM series_runs_merged m
    LEFT JOIN series_aliases a ON a.identity = $_runlessOfMerge
    WHERE coalesce(a.target, $_runlessOfMerge) = n.id)
  OR EXISTS (SELECT 1 FROM series_runs_joined j
    LEFT JOIN series_aliases a ON a.identity = j.identity
    WHERE coalesce(a.target, j.identity) = n.id))""";

/// The largest series [mine], a query of series ids that reads [argument]
/// as ?1, lists, as the shelf shows it; null when it lists none with
/// chapters, or only series [hideAdult] hides.
SeriesSummary? _seriesSummary(
  Database db,
  String mine,
  String argument, {
  bool hideAdult = false,
}) {
  final row = db
      .select(
        '''WITH mine AS ($mine), names AS (
      SELECT * FROM ($_seriesNames) WHERE id IN (SELECT * FROM mine))
    SELECT n.id, n.name, count(*) AS members, sum(c.finished) AS finished,
      ${_acceptedSql(db, 'n.id')} AS accepted,
      ${_splitSql(db, 'n.id')} AS split,
      n.id IN (SELECT series_id FROM series_parts) AS moved,
      $_runsMergedSql AS runs_merged, $_namedSql AS named,
      max(c.order_unresolved) AS order_unresolved
    FROM names n JOIN series_chapters c ON c.series_id = n.id
    ${hideAdult ? 'WHERE n.id NOT IN (SELECT series_id FROM series_chapters WHERE edition_id IN ($_adultEditionIds))' : ''}
    GROUP BY n.id ORDER BY members DESC, n.name, n.id LIMIT 1''',
        [argument],
      )
      .firstOrNull;
  if (row == null) return null;
  final members = row['members'] as int;
  return SeriesSummary(
    row['id'] as String,
    row['name'] as String,
    members,
    members,
    row['finished'] as int,
    accepted: row['accepted'] == 1,
    split: row['split'] == 1,
    moved: row['moved'] == 1,
    runsMerged: row['runs_merged'] == 1,
    named: row['named'] == 1,
    orderUnresolved: row['order_unresolved'] == 1,
    parts: _partsOf(db, row['id'] as String),
  );
}

/// Whether the reader gave the series `n.id`, or one of its parts, a name
/// they have not cleared.
const _namedSql = """EXISTS (SELECT 1 FROM series_given_names g
  WHERE g.name IS NOT NULL AND (g.series_id = n.id
    OR g.series_id IN (SELECT part_id FROM series_parts WHERE series_id = n.id)))""";

/// The runless identity of the series_runs_merged row `m`.
const _runlessOfMerge = "json_array('comicinfo', m.name, json(m.creators), '')";

/// The merged name and creators, as series_runs_merged keeps them, that
/// [series] belongs to, or null.
(String, String)? _runsMergeOf(Database db, String series) {
  // Resolved through the series that holds the runless identity now, so a
  // later merge of it elsewhere keeps it undoable there.
  final row = db
      .select(
        '''SELECT m.name, m.creators FROM series_runs_merged m
    LEFT JOIN series_aliases a ON a.identity = $_runlessOfMerge
    WHERE coalesce(a.target, $_runlessOfMerge) = ?
    ORDER BY m.name, m.creators LIMIT 1''',
        [series],
      )
      .firstOrNull;
  return row == null
      ? null
      : (row.columnAt(0) as String, row.columnAt(1) as String);
}

/// Derive again the series evidence and Numbers of the editions asserting
/// [name] under [creators], as the reader's choice to merge its runs changes
/// how their Volume is read.
void _rederiveName(Database db, String name, String creators) {
  _rederiveEditions(db, [
    for (final row in db.select(
      """SELECT DISTINCT edition_id FROM series_evidence
      WHERE json_extract(identity, '\$[1]') = ?
        AND json(json_extract(identity, '\$[2]')) = json(?)""",
      [name, creators],
    ))
      row.columnAt(0) as String,
  ]);
}

/// Derive again the series evidence and Numbers of the editions asserting
/// any of [identities], as reading their Volume changed.
void _rederiveIdentities(Database db, Set<String> identities) {
  if (identities.isEmpty) return;
  _rederiveEditions(db, [
    for (final row in db.select(
      '''SELECT DISTINCT edition_id FROM series_file_evidence
      WHERE run_identity IN (SELECT value FROM json_each(?))''',
      [jsonEncode(identities.toList())],
    ))
      row.columnAt(0) as String,
  ]);
}

/// Derive again the series evidence and Numbers of [ids] from their stored
/// edition rows, a bounded batch of rows at a time.
void _rederiveEditions(Database db, List<String> ids) {
  final mergedRuns = _mergedRuns(db);
  for (var start = 0; start < ids.length; start += 500) {
    final encoded = jsonEncode(
      ids.sublist(start, (start + 500).clamp(0, ids.length)),
    );
    for (final table in [
      'series_evidence',
      'series_file_evidence',
      if (_keepsEpubAssertions(db)) 'series_file_assertions',
    ]) {
      db.execute(
        'DELETE FROM $table WHERE edition_id IN (SELECT value FROM json_each(?))',
        [encoded],
      );
    }
    for (final row in db.select(
      'SELECT payload FROM edition_pages WHERE id IN (SELECT value FROM json_each(?))',
      [encoded],
    )) {
      final edition = _decodeEdition(row.columnAt(0) as String);
      _saveSeriesEvidence(
        db,
        edition,
        _normalized(edition.displayFile.title),
        mergedRuns,
      );
    }
  }
}

/// Each series' display name (RFD 24): a name the reader gave the series as
/// it is now, else the reader's own name for a series they named that did
/// not move, else the name the files of a series that moved give, else the
/// first name its own books assert, else the name kept for it, else the
/// first name a series merged into it asserts. A joined series is as it was
/// named while it has the parts it had then. Covers the series that have
/// chapters.
/// The name a series' own assertions give, from those the reader did not
/// reject; `?` stands for the series the subquery reads.
String _assertedName(String series) =>
    '''(SELECT min(e.name) FROM series_file_assertions e
      LEFT JOIN series_aliases a USING (identity)
      WHERE $series AND ${_notRejected('e', 'e.source')})''';

final _seriesNames =
    '''SELECT s.id, coalesce(
        (SELECT g.name FROM series_given_names g WHERE g.series_id = s.id
          AND CASE WHEN s.id IN (SELECT series_id FROM series_parts)
            THEN json_array_length(g.parts) = (SELECT count(*)
                FROM series_parts p WHERE p.series_id = s.id)
              AND NOT EXISTS (SELECT 1 FROM series_parts p
                WHERE p.series_id = s.id AND p.part_id NOT IN (
                  SELECT value FROM json_each(g.parts)))
            ELSE 1 END),
        CASE WHEN s.id GLOB 'manual:*'
          AND s.id NOT IN (SELECT series_id FROM series_parts) THEN k.name END,
        (SELECT m.name FROM series_moved_names m WHERE m.id = s.id),
        ${_assertedName('e.identity = s.id')},
        k.name,
        ${_assertedName('a.target = s.id')}) AS name
      FROM (SELECT DISTINCT series_id AS id FROM series_chapters) s
      LEFT JOIN series_names k ON k.id = s.id''';

/// Evidence that may form a series card: creators known, or accepted or
/// aliased by the reader, from either side of the alias. `e` is a
/// series_evidence row, `a` its alias.
const _resolvedEvidence = '''(json_extract(e.identity, '\$[0]') = 'identifier'
  OR json_array_length(e.identity, '\$[2]') > 0
  OR a.identity IS NOT NULL
  OR e.identity IN (SELECT target FROM series_aliases)
  OR e.identity IN (SELECT identity FROM series_accepted)
  OR e.identity IN (SELECT identity FROM series_gains))''';

// Bounded: the shelf shows a short list, never one row per chapter, and
// both kinds of offer share the one [seriesCandidateLimit]. [hidden] selects
// edition ids the shelf hides; a candidate with any hidden book is not
// offered, as its series card would be hidden too. Still-eligible [offered]
// ids, the rows already on screen, keep their place in the window ahead of
// larger newcomers, so a row never vanishes under a tap.
//
// _Treat as one series_ (RFD 24) is offered for one series name and
// creators asserted under two or more runs, not merged yet; its id is
// [_runsPrefix] and the JSON of the two.
List<SeriesCandidate> _seriesCandidates(
  Database db, {
  String? hidden,
  required List<String> offered,
}) => [
  for (final row in db.select(
    '''
    SELECT * FROM (SELECT * FROM (
      SELECT '$_runsPrefix' || json_array(key_name, json(creators)) AS id,
        name, NULL AS run, books, runs, adult, 0 AS kind
      FROM series_run_offers
      UNION ALL
      SELECT identity, name, nullif(run, ''), books, 1, adult, 1
      FROM series_group_offers)
    ${hidden == null ? '' : 'WHERE adult = 0'}
    ORDER BY id IN (SELECT value FROM json_each(?)) DESC, kind,
      books DESC, name, id LIMIT $seriesCandidateLimit)
    ORDER BY kind, books DESC, name, id''',
    [jsonEncode(offered)],
  ))
    SeriesCandidate(
      row['id'] as String,
      row['name'] as String,
      row['run'] as String?,
      row['books'] as int,
      runCount: row['kind'] == 0 ? row['runs'] as int : 0,
    ),
];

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

// EPUB 3 positions are integer sequences: 1.2 precedes 1.10. Whole numbers
// share the decimal key, so all conventions agree on integer positions.
String? _componentKey(String? raw) {
  if (raw == null || !RegExp(r'^[0-9]+(?:\.[0-9]+)*$').hasMatch(raw.trim())) {
    return null;
  }
  return raw.trim().split('.').map((s) => _decimalKey(s)!).join(':');
}

String? _positionKind(String? raw, String? key, {bool components = false}) {
  if (key == null || raw == null) return null;
  if (components) return raw.trim().contains('.') ? 'component' : 'integer';
  return (_decimal.firstMatch(raw.trim())?[3] ?? '').replaceAll('0', '').isEmpty
      ? 'integer'
      : 'decimal';
}

String? _epubIdentity(EpubSeriesAssertion series, PublicationMetadata facts) {
  if (series.identifier case final identifier?
      when identifier.trim().isNotEmpty) {
    return jsonEncode(['identifier', identifier.trim(), <String>[], '']);
  }
  final key = _nameCreators(series.name, facts.contributors);
  // Use the same name/creator identity as a runless comic assertion. The
  // source belongs to the assertion, not to the identity of the series.
  return key == null ? null : jsonEncode(['comicinfo', key.$1, key.$2, '']);
}

bool _keepsEpubAssertions(Database db) => db
    .select("SELECT 1 FROM sqlite_schema WHERE name = 'series_file_assertions'")
    .isNotEmpty;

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

/// The shelf a book stands on in a manga series (RFD 24), with the label of
/// its position; [other] holds unnumbered books. Every other series has no
/// units and labels _Book N_. [book] holds EPUB positions in a manga series.
enum SeriesUnit { volume, chapter, book, other }

// The unit and value one file's ComicInfo gives it in a manga series: with
// Number it is a chapter, also when Volume is set; with Volume alone and the
// Manga field saying yes, a collected volume. Without Manga, Volume is a run,
// never a position.
(SeriesUnit, String)? _unitOf(PublicationMetadata facts, _Merges mergedRuns) {
  if (facts.comicNumber case final number?) return (SeriesUnit.chapter, number);
  if (facts.volume != null && _readsCollectedVolume(facts, mergedRuns)) {
    return (SeriesUnit.volume, facts.volume!);
  }
  return null;
}

void _saveSeriesEvidence(
  Database db,
  BookEdition edition,
  String title,
  _Merges mergedRuns,
) {
  final lastRead = edition.files
      .map((f) => f.book?.lastRead)
      .nonNulls
      .fold<String?>(
        null,
        (latest, value) =>
            latest == null || latest.compareTo(value) < 0 ? value : latest,
      );
  final finished = edition.files.any((f) => (f.book?.progress ?? 0) >= 1);
  final evidence = <String, ({String name, List<EditionFile> files})>{};
  final keepsAssertions = _keepsEpubAssertions(db);
  for (final file in edition.files) {
    final facts = file.publication;
    final identity = facts.comicSeries == null
        ? null
        : _comicIdentity(facts, mergedRuns: mergedRuns);
    if (identity != null) {
      (evidence[identity] ??= (
        name: facts.comicSeries!,
        files: [],
      )).files.add(file);
    }
    // Each file's own assertion, by which membership is worked out file by
    // file (RFD 24), with the identities its Volume names under either
    // reading.
    final key = _comicNameCreators(facts);
    final unit = _unitOf(facts, mergedRuns);
    db.execute(
      '''INSERT OR REPLACE INTO series_file_evidence
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
      [
        edition.id,
        file.key,
        file.key.startsWith('hash:')
            ? file.key
            : file.digest == null
            ? null
            : contentEditionKey(file.digest!),
        identity,
        facts.volume == null ? null : _comicIdentity(facts, asRun: true),
        facts.volume == null || key == null
            ? null
            : jsonEncode(['comicinfo', key.$1, key.$2, '']),
        facts.comicSeries,
        facts.comicNumber,
        _decimalKey(facts.comicNumber),
        _readsCollectedVolume(facts, mergedRuns) ? 1 : 0,
        unit?.$1.name,
        unit?.$2,
        _decimalKey(unit?.$2),
      ],
    );
    if (!keepsAssertions) continue;
    if (identity != null) {
      db.execute(
        '''INSERT INTO series_file_assertions
        SELECT *, 'comicinfo', 0, ? FROM series_file_evidence
        WHERE edition_id = ? AND file_key = ?''',
        [
          _positionKind(
            unit?.$2 ?? facts.comicNumber,
            _decimalKey(unit?.$2 ?? facts.comicNumber),
          ),
          edition.id,
          file.key,
        ],
      );
    }
    final assertions = facts.epubSeries ?? const <EpubSeriesAssertion>[];
    for (var ordinal = 0; ordinal < assertions.length; ordinal++) {
      final series = assertions[ordinal];
      final id = _epubIdentity(series, facts);
      if (id == null) continue;
      (evidence[id] ??= (name: series.name, files: [])).files.add(file);
      final components = series.source == EpubSeriesSource.epub3;
      final positionKey = components
          ? _componentKey(series.position)
          : _decimalKey(series.position);
      db.execute(
        '''INSERT INTO series_file_assertions
        VALUES (?, ?, ?, ?, NULL, NULL, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?)''',
        [
          edition.id,
          file.key,
          file.key.startsWith('hash:')
              ? file.key
              : file.digest == null
              ? null
              : contentEditionKey(file.digest!),
          id,
          series.name,
          series.position,
          positionKey,
          series.position == null ? null : 'book',
          series.position,
          positionKey,
          series.source.name,
          ordinal,
          _positionKind(series.position, positionKey, components: components),
        ],
      );
    }
  }
  for (final MapEntry(key: identity, value: assertion) in evidence.entries) {
    db.execute('INSERT INTO series_evidence VALUES (?, ?, ?, ?, ?, ?, ?, ?)', [
      edition.id,
      identity,
      assertion.name,
      _normalized(assertion.name),
      _sortBytes(title),
      assertion.files
          .map((f) => f.key)
          .reduce((a, b) => a.compareTo(b) < 0 ? a : b),
      lastRead,
      finished ? 1 : 0,
    ]);
  }
}

/// Whether the ComicInfo assertion of the series_file_evidence row [f]
/// still counts: the reader placed the file nowhere, and no removal of the
/// file keeps it out. A removal keeps out an assertion that names an
/// identity it covers, and the assertions it suppressed under whatever
/// identity they name now; one made before RFD 24's reading of Volume
/// (suppressed NULL) suppressed the assertion as that reading named it.
/// [source] is the assertion's source, a column of [f] or a literal, and
/// the reader rejected no assertion of that source about the file's content
/// under any identity it names under either reading of Volume.
String _assertionCounts(String f, {String? source}) =>
    '''NOT EXISTS (SELECT 1 FROM series_placed p
      WHERE p.edition_id = $f.edition_id AND p.file_key = $f.file_key)
    AND ${_notRejected(f, source ?? '$f.source')}
    AND NOT EXISTS (SELECT 1 FROM series_corrected r WHERE r.removed = 1
      AND r.edition_id = $f.edition_id AND r.file_key = $f.file_key AND (
        EXISTS (SELECT 1 FROM json_each(r.covers) WHERE value = $f.identity)
        OR (r.suppressed IS NULL AND EXISTS (SELECT 1 FROM json_each(r.covers)
          WHERE value = coalesce($f.run_identity, $f.identity)))
        OR EXISTS (SELECT 1 FROM json_each(r.suppressed)
          WHERE value IN ($f.identity, $f.run_identity, $f.volume_identity))))''';

/// Whether the reader rejected none of the series_file_* row [f]'s
/// assertion of [source] (RFD 24): a rejection names the file by its own key
/// or its content's, and the identity the assertion named then, which may
/// be its run or its collected volume now.
String _notRejected(String f, String source) =>
    '''NOT EXISTS (SELECT 1 FROM series_rejections x
      WHERE x.file_key IN ($f.file_key, $f.hash_key) AND x.source = $source
        AND x.identity IN ($f.identity, $f.run_identity, $f.volume_identity))''';

/// The identities the splits that stand protect (RFD 24): those each series
/// the reader split held then.
const _protected =
    'SELECT j.value FROM series_splits t, json_each(t.identities) j';

/// Whether no split keeps out the series_file_assertions row [f]: no split
/// assigned its file by an assertion of its source naming one of its
/// identities, and no placement a split recorded took the place of its
/// ComicInfo assertion. Membership and a split's snapshot both read it.
String _splitAllows(String f) =>
    '''NOT EXISTS (SELECT 1 FROM series_split_members x
        WHERE x.file_key IN ($f.file_key, $f.hash_key)
          AND x.identity IN ($f.identity, $f.run_identity, $f.volume_identity)
          AND $f.source IN (SELECT value FROM json_each(x.sources)))
      AND NOT ($f.source = 'comicinfo' AND EXISTS (
        SELECT 1 FROM series_split_kept k
        WHERE k.file_key IN ($f.file_key, $f.hash_key)
          AND k.identity = $f.identity))''';

/// Bring the series projection current, first reading metadata changed
/// since the shelf was last read in the scope it was read in: a correction
/// made against stale evidence could erase what a split records when it
/// reads the change, such as a placement it keeps.
void _reconcileShown(Database db) {
  _preparePages(db);
  final scope =
      db.select('SELECT scope FROM edition_page_state').single.columnAt(0)
          as String;
  if (scope.isNotEmpty) {
    final [kind, values] = jsonDecode(scope) as List;
    final keys = (values as List).cast<String>();
    if (kind == 'lazy-files') {
      _reconcilePages(db, keys.toSet(), null);
    } else {
      _reconcilePages(db, null, keys);
    }
  }
  _reconcileSeries(db);
}

/// Whether series [id] is one the reader accepted or named, and only that
/// forms it: no alias joins it and no split made it.
String _acceptedSql(Database db, String id) =>
    '''($id IN (SELECT identity FROM series_accepted) OR $id GLOB 'manual:*')
    AND $id NOT IN (SELECT target FROM series_aliases)
    AND NOT ${_splitSql(db, id)}''';

/// Whether series [id] holds the books of a split that stands; never on a
/// store opened at a schema before splits.
String _splitSql(Database db, String id) =>
    _keepsSplits(db) ? '$id IN ($_splitMade)' : '0';

/// The series splits that stand made, and those their books were merged
/// into since.
const _splitMade = '''SELECT series_id FROM series_split_results
    UNION SELECT series_id FROM series_split_members''';

/// The identities series the reader corrected gain under RFD 24's reading of
/// Volume. Each ComicInfo assertion that put a file in such a series under
/// the earlier reading, where every Volume was a run, names an identity now,
/// and the series gains it unless the reader moved it back. Only a file in
/// the library before that reading was kept had such an assertion: a file
/// that arrived since was never read as a run. A file the reader placed
/// counts for nothing, and neither does an assertion a removal suppressed
/// or one naming an identity it covers. Needs series_corrected and
/// series_placed.
const _gainCandidates = """WITH corrected AS (
    SELECT target AS id FROM series_aliases
    UNION SELECT identity FROM series_accepted
    UNION SELECT series_id FROM series_given_names
    UNION SELECT coalesce(a.target, p.series_id) FROM series_placed p
      LEFT JOIN series_aliases a ON a.identity = p.series_id
  ), earlier AS (
    SELECT coalesce(o.target, f.run_identity) AS series_id, f.identity,
      f.edition_id, f.file_key, f.hash_key, f.run_identity, f.volume_identity,
      coalesce(a.target, f.identity) AS now_series
    FROM series_file_evidence f
    LEFT JOIN series_aliases o ON o.identity = f.run_identity
    LEFT JOIN series_aliases a ON a.identity = f.identity
    WHERE f.run_identity IS NOT NULL AND f.identity != f.run_identity
      AND (f.file_key IN (SELECT file_key FROM series_premove_files)
        OR f.hash_key IN (SELECT file_key FROM series_premove_files))
      AND (json_array_length(f.run_identity, '\$[2]') > 0
        OR o.identity IS NOT NULL
        OR f.run_identity IN (SELECT target FROM series_aliases)
        OR f.run_identity IN (SELECT identity FROM series_accepted))
  ) SELECT DISTINCT series_id, identity, edition_id, file_key, hash_key,
    now_series
  FROM earlier m
  WHERE series_id IN (SELECT id FROM corrected)
    AND series_id NOT IN (SELECT series_id FROM series_moves_undone)
    AND series_id != now_series
    AND NOT EXISTS (SELECT 1 FROM series_placed p
      WHERE p.edition_id = m.edition_id AND p.file_key = m.file_key)
    AND NOT EXISTS (SELECT 1 FROM series_rejections x
      WHERE x.file_key IN (m.file_key, m.hash_key) AND x.source = 'comicinfo'
        AND x.identity IN (m.identity, m.run_identity, m.volume_identity))
    AND NOT EXISTS (SELECT 1 FROM series_corrected r WHERE r.removed = 1
      AND r.edition_id = m.edition_id AND r.file_key = m.file_key AND (
        EXISTS (SELECT 1 FROM json_each(r.covers)
          WHERE value IN (m.run_identity, m.series_id))
        OR EXISTS (SELECT 1 FROM json_each(r.suppressed)
          WHERE value IN (m.identity, m.run_identity, m.volume_identity))))""";

/// Whether a split keeps the [_gainCandidates] row [g] from being gained
/// (RFD 24): the identity is protected, or a series a split protects or made
/// holds it now, or a split made the series that would gain it.
const _blockedBySplit =
    '''(g.identity IN ($_protected) OR g.now_series IN ($_protected)
    OR g.now_series IN ($_splitMade) OR g.series_id IN ($_splitMade))''';

/// The identities series gain, as [_gainCandidates] reads them: none a split
/// keeps from them, and none for a series a split set apart.
const _gainsInsert =
    '''INSERT INTO series_gains SELECT DISTINCT series_id, identity
  FROM ($_gainCandidates) g
  WHERE NOT $_blockedBySplit AND series_id NOT IN ($_protected)''';

/// Record where a split keeps a series from a gain (RFD 24): the file stays
/// there by a placement that takes the place of its ComicInfo assertion. It
/// is recorded once, on the split that blocked the gain, and ends with it.
const _keptInsert =
    '''INSERT OR IGNORE INTO series_split_kept
  SELECT coalesce(
      (SELECT t.id FROM series_splits t, json_each(t.identities) j
        WHERE j.value IN (g.identity, g.now_series)),
      (SELECT r.split_id FROM series_split_results r
        WHERE r.series_id IN (g.now_series, g.series_id)),
      (SELECT x.split_id FROM series_split_members x
        WHERE x.series_id IN (g.now_series, g.series_id))),
    coalesce(g.hash_key, g.file_key), g.series_id, g.identity
  FROM ($_gainCandidates) g
  WHERE $_blockedBySplit AND g.series_id NOT IN ($_protected)''';

/// A series a split's recorded placement keeps a book in keeps the name
/// that book's ComicInfo gave it, as a series the reader's decisions target
/// does: its books may name another identity now.
void _nameKeptSeries(Database db) {
  for (final row in db.select('''SELECT k.series_id, min(s.name)
      FROM series_split_kept k JOIN series_file_assertions s
        ON k.file_key IN (s.file_key, s.hash_key) AND s.source = 'comicinfo'
          AND s.identity = k.identity
      WHERE k.series_id NOT IN (SELECT id FROM series_names)
        AND k.series_id NOT GLOB 'manual:*'
      GROUP BY k.series_id''')) {
    final series = row.columnAt(0) as String;
    final name = row.columnAt(1) as String;
    db.execute('INSERT INTO series_names VALUES (?, ?, ?, ?, ?)', [
      series,
      name,
      _normalized(name),
      DateTime.now().toUtc().toIso8601String(),
      _seriesCreators(db, series) ?? '',
    ]);
  }
}

/// Joins each series that gained an identity with the series of that
/// identity, transitively, into series_parts: every part maps to the part
/// that holds the least shared identity, so a placement on the joined series
/// is recorded on the series of a shared identity.
void _joinMovedSeries(Database db) {
  final parent = <String, String>{};
  String find(String id) {
    var root = id;
    while (parent[root] != root) {
      root = parent[root] ??= root;
    }
    return root;
  }

  final identitySeries = <String>{};
  for (final row in db.select('''SELECT g.series_id,
      coalesce(a.target, g.identity) FROM series_gains g
      LEFT JOIN series_aliases a ON a.identity = g.identity''')) {
    final part = row.columnAt(0) as String;
    final shared = row.columnAt(1) as String;
    identitySeries.add(shared);
    final (left, right) = (find(part), find(shared));
    if (left != right) parent[left] = right;
  }
  final representative = <String, String>{};
  for (final id in identitySeries) {
    final root = find(id);
    final current = representative[root];
    if (current == null || id.compareTo(current) < 0) {
      representative[root] = id;
    }
  }
  final insert = db.prepare('INSERT INTO series_parts VALUES (?, ?)');
  try {
    for (final id in parent.keys) {
      insert.execute([id, representative[find(id)]]);
    }
  } finally {
    insert.close();
  }
}

/// Each card's place in each series it stands in (RFD 24), as series_chapters
/// keeps it, worked out from [members], series_file_members rows or a
/// selection of them. [seriesManga] says, for a `chapters` row, whether its
/// series is a manga series.
String _chapterSelect(String members, String seriesManga) =>
    '''
    WITH common_series AS (
      -- Extra memberships on one file do not make an edition disagree: at
      -- least one series must be shared by every file that has memberships.
      SELECT edition_id, series_id FROM $members m
      GROUP BY edition_id, series_id HAVING count(DISTINCT file_key) = (
        SELECT count(DISTINCT file_key) FROM $members f
        WHERE f.edition_id = m.edition_id)
    ), members AS (
      SELECT *, NOT EXISTS (SELECT 1 FROM common_series c
        WHERE c.edition_id = m.edition_id) AS disagree
      FROM $members m
    ), unit_conflicts AS (
      -- A Book position cannot be hidden by volume/chapter precedence. Any
      -- differing unit/value pair beside it makes this card unresolved.
      SELECT series_id, edition_id, max(unit = 'book') AND count(DISTINCT
        json_array(unit, coalesce(unit_key, unit_position)))
        FILTER (WHERE unit_position IS NOT NULL) > 1 AS book_conflict
      FROM members GROUP BY series_id, edition_id
    ), ranked_units AS (
      -- A card stands with the Volumes when any of its member files is a
      -- volume, else with the Chapters; only that unit's values place it.
      SELECT *, CASE WHEN disagree OR book_conflict THEN NULL
        WHEN max(unit = 'volume') OVER card THEN 'volume'
        WHEN max(unit = 'chapter') OVER card THEN 'chapter'
        WHEN max(unit = 'book') OVER card THEN 'book' END AS card_unit
      FROM members JOIN unit_conflicts USING (series_id, edition_id)
      WINDOW card AS (PARTITION BY series_id, edition_id)
    ), chapters AS (SELECT series_id, edition_id,
           CASE WHEN count(DISTINCT position_key) <= 1 AND
                     count(DISTINCT position) FILTER (WHERE position_key IS NULL) = 0
                THEN min(position) ELSE group_concat(DISTINCT position) END AS position,
           CASE WHEN count(DISTINCT position_key) = 1 AND
                     count(DISTINCT position) FILTER (WHERE position_key IS NULL) = 0
                     AND NOT max(disagree)
                THEN min(position_key) END AS sort_position,
           min(first_title) AS title, min(file_key) AS content_key,
           max(last_read) AS last_read, max(finished) AS finished,
           max(position_kind = 'component') AS components,
           max(position_kind = 'decimal') AS decimals,
           max(manga) AS manga, min(card_unit) AS unit,
           CASE WHEN max(disagree OR book_conflict) THEN group_concat(DISTINCT unit_position)
                WHEN count(DISTINCT unit_key) FILTER (WHERE unit = card_unit) <= 1 AND
                     count(DISTINCT unit_position) FILTER (
                       WHERE unit = card_unit AND unit_key IS NULL) = 0
                THEN min(unit_position) FILTER (WHERE unit = card_unit)
                ELSE group_concat(DISTINCT unit_position) FILTER (WHERE unit = card_unit)
           END AS unit_position,
           CASE WHEN count(DISTINCT unit_key) FILTER (WHERE unit = card_unit) = 1 AND
                     count(DISTINCT unit_position) FILTER (
                       WHERE unit = card_unit AND unit_key IS NULL) = 0
                THEN min(unit_key) FILTER (WHERE unit = card_unit) END AS unit_key
    FROM ranked_units GROUP BY 1, 2)
    -- A series is a manga series when any of its files says Manga yes; there
    -- each card stands on the shelf of its unit (RFD 24).
    SELECT series_id, edition_id,
      CASE WHEN series_manga THEN unit_position ELSE position END AS position,
      CASE WHEN mixed_order THEN NULL
        WHEN series_manga THEN unit_key ELSE sort_position END AS position_key,
      CASE WHEN series_manga THEN unit_key ELSE sort_position END IS NULL
        AS missing_position,
      title, content_key, last_read, finished,
      CASE WHEN series_manga THEN coalesce(unit, 'other') END AS unit,
      CASE WHEN NOT series_manga THEN 0 WHEN unit = 'volume' THEN 0
        WHEN unit = 'chapter' THEN 1 WHEN unit = 'book' THEN 2 ELSE 3 END
        AS unit_rank,
      coalesce(mixed_order, 0) AS order_unresolved,
      CASE WHEN series_manga THEN unit_key ELSE sort_position END
        AS parsed_position_key
    FROM (SELECT *, max(components) OVER ordering AND max(decimals) OVER ordering
        AS mixed_order FROM (
        SELECT *, $seriesManga AS series_manga
        FROM chapters)
      WINDOW ordering AS (PARTITION BY series_id, CASE WHEN series_manga THEN unit END))''';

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
    DELETE FROM series_corrected;
    INSERT INTO series_corrected $_seriesDecisions;
    -- One placement per file: the latest stands.
    DELETE FROM series_placed;
    INSERT INTO series_placed SELECT edition_id, file_key, series_id FROM (
      SELECT edition_id, file_key, series_id, row_number() OVER (
        PARTITION BY edition_id, file_key ORDER BY decided DESC, series_id) AS rank
      FROM series_corrected c WHERE removed = 0
        -- A split sets aside placements recorded in the series it split.
        AND c.series_id NOT IN ($_protected) AND coalesce(
          (SELECT target FROM series_aliases WHERE identity = c.series_id),
          c.series_id) NOT IN ($_protected)) WHERE rank = 1;
    DELETE FROM series_gains;
    DELETE FROM series_parts;
    DELETE FROM series_moved_names;
    $_gainsInsert;
    $_keptInsert;
  ''');
  _nameKeptSeries(db);
  _joinMovedSeries(db);
  db.execute('''
    -- Each file's membership (RFD 24): where the reader placed it, else where
    -- its own assertion names, unless a removal on its book suppressed that
    -- assertion or covers the identity it names. Series that hold one
    -- identity are one series, shown as its part that holds the shared
    -- identity.
    DELETE FROM series_file_members;
    INSERT INTO series_file_members
    SELECT coalesce(j.series_id, coalesce(a.target, f.identity)),
      coalesce(a.target, f.identity), f.edition_id, f.file_key, f.identity, f.name, f.manga, f.unit, f.unit_position,
      f.unit_key, f.position, f.position_key, e.first_title, e.last_read,
      e.finished, f.position_kind
    FROM series_file_assertions f
    JOIN series_evidence e ON e.edition_id = f.edition_id
      AND e.identity = f.identity
    LEFT JOIN series_aliases a ON a.identity = f.identity
    LEFT JOIN series_parts j ON j.part_id = coalesce(a.target, f.identity)
    WHERE $_resolvedEvidence
      AND ${_assertionCounts('f')}
      -- An identity a split protects places no file, and a file a split
      -- assigned is placed by no assertion that made it a member, whatever
      -- Volume reads as now.
      AND f.identity NOT IN ($_protected)
      AND coalesce(a.target, f.identity) NOT IN ($_protected)
      AND ${_splitAllows('f')}
    UNION ALL
    -- A placed comic keeps its own Number and unit. EPUB positions belong
    -- only to the destination series, including its aliases and joined parts.
    SELECT coalesce(j.series_id, m.series_id), m.series_id, m.edition_id,
      m.file_key, NULL,
      NULL, f.manga, coalesce(s.unit, c.unit), coalesce(s.unit_position, c.unit_position),
      coalesce(s.unit_key, c.unit_key), coalesce(s.position, c.position),
      coalesce(s.position_key, c.position_key), p.title,
      (SELECT max(x.value ->> '\$[14][12]') FROM json_each(p.payload, '\$[3]') x),
      (SELECT coalesce(max((x.value ->> '\$[14][10]') >= 1), 0)
        FROM json_each(p.payload, '\$[3]') x), s.position_kind
    FROM series_placed m JOIN edition_pages p ON p.id = m.edition_id
    JOIN series_file_evidence f ON f.edition_id = m.edition_id
      AND f.file_key = m.file_key
    -- The file's own Number and unit, unless its ComicInfo assertion is
    -- rejected.
    LEFT JOIN series_file_evidence c ON c.edition_id = f.edition_id
      AND c.file_key = f.file_key AND ${_notRejected('c', "'comicinfo'")}
    LEFT JOIN series_parts j ON j.part_id = m.series_id
    LEFT JOIN series_file_assertions s ON s.edition_id = m.edition_id
      AND s.file_key = m.file_key
      -- A rejected assertion gives a placed book no position either.
      AND ${_notRejected('s', 's.source')}
      AND (s.source = 'comicinfo' OR coalesce(
        (SELECT target FROM series_aliases WHERE identity = s.identity), s.identity)
        IN (SELECT part_id FROM series_parts
          WHERE series_id = coalesce(j.series_id, m.series_id)
          UNION SELECT coalesce(j.series_id, m.series_id)))
    -- Where a split assigned the file to that series, the assignment stands.
    WHERE NOT EXISTS (SELECT 1 FROM series_split_members x
      WHERE x.file_key IN (f.file_key, f.hash_key) AND x.series_id = m.series_id)
    UNION ALL
    -- A placement a split recorded keeps the book in its series, with its
    -- ComicInfo assertion's unit and number (RFD 24), unless the reader
    -- placed it elsewhere, removed it there or rejected that assertion.
    SELECT coalesce(j.series_id, k.series_id), k.series_id, s.edition_id,
      s.file_key, NULL, NULL, s.manga, s.unit, s.unit_position, s.unit_key,
      s.position, s.position_key, p.title,
      (SELECT max(v.value ->> '\$[14][12]') FROM json_each(p.payload, '\$[3]') v),
      (SELECT coalesce(max((v.value ->> '\$[14][10]') >= 1), 0)
        FROM json_each(p.payload, '\$[3]') v), s.position_kind
    FROM series_split_kept k
    JOIN series_file_assertions s ON k.file_key IN (s.file_key, s.hash_key)
      AND s.source = 'comicinfo' AND s.identity = k.identity
    JOIN edition_pages p ON p.id = s.edition_id
    LEFT JOIN series_parts j ON j.part_id = k.series_id
    WHERE ${_notRejected('s', "'comicinfo'")}
      -- A later split of that series sets it aside, as it does placements.
      AND k.series_id NOT IN ($_protected)
      AND NOT EXISTS (SELECT 1 FROM series_placed q
        WHERE q.edition_id = s.edition_id AND q.file_key = s.file_key)
      AND NOT EXISTS (SELECT 1 FROM series_corrected r WHERE r.removed = 1
        AND r.edition_id = s.edition_id AND r.file_key = s.file_key
        AND r.series_id = k.series_id)
    UNION ALL
    -- While a split stands each of its files is in the new series the reader
    -- assigned it to, with the position it showed in the series that was
    -- split, unless the reader removed it from there.
    SELECT coalesce(j.series_id, x.series_id), x.series_id, f.edition_id,
      f.file_key, NULL, NULL,
      x.manga, x.unit, x.unit_position, x.unit_key, x.position,
      x.position_key, p.title,
      (SELECT max(v.value ->> '\$[14][12]') FROM json_each(p.payload, '\$[3]') v),
      (SELECT coalesce(max((v.value ->> '\$[14][10]') >= 1), 0)
        FROM json_each(p.payload, '\$[3]') v), x.position_kind
    FROM series_split_members x
    JOIN series_file_evidence f ON x.file_key IN (f.file_key, f.hash_key)
    JOIN edition_pages p ON p.id = f.edition_id
    LEFT JOIN series_parts j ON j.part_id = x.series_id
    WHERE x.series_id NOT IN ($_protected)
      AND NOT EXISTS (SELECT 1 FROM series_corrected r WHERE r.removed = 1
        AND r.edition_id = f.edition_id AND r.file_key = f.file_key
        AND r.series_id = x.series_id);

    -- The positions the reader set stand over what metadata gives (RFD 24),
    -- each value once; where several differ for one file they all show. A
    -- position takes the unit the file's metadata gives, a Book position
    -- where that gives none.
    CREATE TEMP TABLE IF NOT EXISTS series_position_values (
        series_id TEXT, edition_id TEXT, file_key TEXT, position TEXT,
        position_key TEXT, position_kind TEXT, rank INTEGER);
    DELETE FROM series_position_values;
    INSERT INTO series_position_values
    SELECT *, row_number() OVER (PARTITION BY series_id, edition_id, file_key
        ORDER BY position_key, position)
    FROM (SELECT DISTINCT series_id, edition_id, file_key, position,
        position_key, position_kind FROM ($_positionsApplying));
    UPDATE series_file_members SET position = v.position,
      position_key = v.position_key, position_kind = v.position_kind,
      unit = coalesce(unit, 'book'), unit_position = v.position,
      unit_key = v.position_key
    FROM series_position_values v
    WHERE v.series_id = series_file_members.series_id
      AND v.edition_id = series_file_members.edition_id
      AND v.file_key = series_file_members.file_key AND v.rank = 1;
    INSERT INTO series_file_members (series_id, part_id, edition_id, file_key,
      identity, name, manga, unit, unit_position, unit_key, position,
      position_key, first_title, last_read, finished, position_kind)
    SELECT m.series_id, m.part_id, m.edition_id, m.file_key, m.identity,
      m.name, m.manga, m.unit, v.position, v.position_key, v.position,
      v.position_key, m.first_title, m.last_read, m.finished, v.position_kind
    FROM series_position_values v JOIN series_file_members m
      ON m.rowid = (SELECT min(x.rowid) FROM series_file_members x
        WHERE x.series_id = v.series_id AND x.edition_id = v.edition_id
          AND x.file_key = v.file_key)
    WHERE v.rank > 1;

    INSERT INTO series_chapters ${_chapterSelect('series_file_members', 'max(manga) OVER (PARTITION BY series_id)')};
    -- A series that moved shows the spelling most of its member files give
    -- for the identities it gained, then the first in code point order. Each
    -- file counts once for each spelling its own assertion gives.
    INSERT INTO series_moved_names
    SELECT series_id, name FROM (
      SELECT m.series_id, m.name, row_number() OVER (
        PARTITION BY m.series_id ORDER BY count(DISTINCT m.file_key) DESC,
          m.name) AS rank
      FROM series_file_members m
      WHERE m.identity IN (SELECT s.identity FROM series_parts p
        JOIN series_gains s ON s.series_id = p.part_id
        WHERE p.series_id = m.series_id)
      GROUP BY m.series_id, m.name) WHERE rank = 1;
  ''');
  db.execute('''
    CREATE TEMP TABLE IF NOT EXISTS series_assignment (
        edition_id TEXT PRIMARY KEY, series_id TEXT NOT NULL);
    DELETE FROM series_assignment;
    INSERT INTO series_assignment
    WITH counts AS (
      SELECT series_id, count(*) AS members FROM series_chapters GROUP BY series_id
    ), names AS (
      $_seriesNames
    ), ranked AS (
      SELECT c.edition_id, c.series_id, row_number() OVER (
        PARTITION BY c.edition_id ORDER BY counts.members DESC, names.name, c.series_id) AS rank
      FROM series_chapters c JOIN counts USING (series_id) JOIN names ON names.id = c.series_id
    ) SELECT edition_id, series_id FROM ranked WHERE rank = 1;
    INSERT INTO series_cards
    WITH names AS (
      $_seriesNames
    ), ranked AS (
      SELECT c.*, p.recent, count(*) OVER series AS assigned,
        sum(c.finished) OVER series AS read_count, max(p.recent) OVER series AS shelf_recent,
        first_value(p.author) OVER chapter_order AS first_author,
        first_value(p.missing_author) OVER chapter_order AS first_missing_author,
        row_number() OVER (series ORDER BY c.last_read DESC,
          c.unit_rank, c.missing_position, c.position_key, c.title, c.content_key,
          c.edition_id) AS cover_rank
      FROM series_assignment a JOIN series_chapters c USING (series_id, edition_id)
      JOIN edition_pages p ON p.id = c.edition_id
      WINDOW series AS (PARTITION BY c.series_id), chapter_order AS (
        series ORDER BY c.unit_rank, c.missing_position, c.position_key, c.title,
          c.content_key, c.edition_id)
    ) SELECT r.series_id, n.name, r.edition_id, r.assigned,
        (SELECT count(*) FROM series_chapters c WHERE c.series_id = r.series_id),
        r.read_count, CAST(lower(n.name) AS BLOB), r.first_author, r.first_missing_author, r.shelf_recent
      FROM ranked r JOIN names n ON n.id = r.series_id WHERE r.cover_rank = 1
        AND r.assigned >= 2;
    INSERT INTO series_standalone
      SELECT p.id, p.title, p.author, p.missing_author, p.recent FROM edition_pages p
      WHERE NOT EXISTS (SELECT 1 FROM series_assignment a JOIN series_cards s
        ON s.id = a.series_id WHERE a.edition_id = p.id);
    -- _Treat as one series_ (RFD 24): one series name and creators asserted
    -- under two or more runs, no run counted as one, not merged yet. A book
    -- the reader placed in a series does not count.
    -- Creator-less series several books assert, unresolved until the reader
    -- groups them, from each file's own assertion. A file the reader placed
    -- in a series is not offered elsewhere, and one they took out of this
    -- series does not count.
    DELETE FROM series_group_offers;
    INSERT INTO series_group_offers
    SELECT e.identity, min(e.name), json_extract(e.identity, '\$[3]'),
      count(DISTINCT e.edition_id), max(e.edition_id IN ($_adultEditionIds))
    FROM series_file_assertions e LEFT JOIN series_aliases a USING (identity)
    WHERE e.identity IS NOT NULL AND NOT $_resolvedEvidence
      AND ${_assertionCounts('e')}
    GROUP BY e.identity HAVING count(DISTINCT e.edition_id) >= 2;
    DELETE FROM series_run_offers;
    INSERT INTO series_run_offers
    SELECT o.key_name, o.creators, min(o.name), count(DISTINCT o.run),
      count(DISTINCT o.edition_id), max(o.edition_id IN ($_adultEditionIds))
    FROM (SELECT json_extract(e.identity, '\$[1]') AS key_name,
        json(json_extract(e.identity, '\$[2]')) AS creators,
        json_extract(e.identity, '\$[3]') AS run, e.name, e.edition_id
      FROM series_file_evidence e
      WHERE e.identity IS NOT NULL
        AND ${_assertionCounts('e', source: "'comicinfo'")})
      AS o
    WHERE NOT EXISTS (SELECT 1 FROM series_runs_merged m
      WHERE m.name = o.key_name AND json(m.creators) = o.creators)
    GROUP BY o.key_name, o.creators HAVING count(DISTINCT o.run) >= 2;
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
