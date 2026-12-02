import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shosai_core/catalog.dart';
import 'package:shosai_core/src/catalog/aozora_epub.dart' show decodeCp932;
import 'package:sqlite3/sqlite3.dart';

/// Asks Jev one batch of questions about one book and returns its answers by
/// question key, as Jev's `answers` object.
typedef AskJev =
    Future<Map<String, Object?>> Function(
      Map<String, Object?> state,
      Map<String, Object?> questions,
    );

/// Fetches what an Aozora card adds to a book's context (RFD 25): the NDC
/// class as words, subtitle, first publication, the card's blurb and the
/// opening of the text. Missing fields are left out.
typedef FetchAozoraContext =
    Future<Map<String, Object?>> Function(Uri card, Uri xhtml);

/// One value of the genre taxonomy (`genres/taxonomy.json` in the catalog
/// repository).
typedef GenreValue = ({
  String id,
  String kind,
  String labelEn,
  String labelJa,
  String description,
});

const _parallelAsks = 8;
// Aozora asks wait for its one request a second, so they get lanes of their
// own and never hold up books that need no fetch.
const _aozoraAsks = 2;
const _maxGenres = 4;
const _threshold = 0.5;
// Adult hides a book by default (RFD 25), so it needs a surer answer: at 0.5
// to 0.6 the full-catalog run tagged mostly mature classics, such as All
// Quiet on the Western Front, rather than books for adults only.
const _adultThreshold = 0.8;
// Stop asking after this many failures in a row: Jev is down or the key is
// wrong, and every further call would fail the same way.
const _maxConsecutiveFailures = 10;
const _userAgent =
    'Shosai-catalog-genres (+https://github.com/chaba-dev/shosai)';

Future<void> main(List<String> args) async {
  final options = <String, String>{};
  for (var i = 3; i + 1 < args.length; i += 2) {
    if (!{
      '--limit',
      '--aozora-evidence',
      '--aozora-source',
      '--fill-aozora-source',
    }.contains(args[i])) {
      break;
    }
    options[args[i]] = args[i + 1];
  }
  final limit = int.tryParse(options['--limit'] ?? '');
  final fill = int.tryParse(options['--fill-aozora-source'] ?? '');
  if (args.length < 3 ||
      args.length != 3 + 2 * options.length ||
      (options.containsKey('--limit') && (limit == null || limit < 0)) ||
      (options.containsKey('--fill-aozora-source') &&
          (fill == null ||
              fill < 0 ||
              !options.containsKey('--aozora-source')))) {
    stderr.writeln(
      'Usage: TYPESAFE_API_KEY=... dart run tool/classify_genres.dart '
      '<catalog.sqlite> <taxonomy.json> <answers-directory> [--limit <asks>] '
      '[--aozora-evidence <directory>] [--aozora-source <directory>] '
      '[--fill-aozora-source <works>]',
    );
    stderr.writeln(
      'Writes the genres and book_genres tables from stored Jev answers, '
      'asking Jev about new or changed books first. Without a key it only '
      'reuses stored answers.',
    );
    exitCode = 64;
    return;
  }
  final key = Platform.environment['TYPESAFE_API_KEY'] ?? '';
  final client = HttpClient()
    ..userAgent = _userAgent
    ..connectionTimeout = const Duration(seconds: 30)
    ..idleTimeout = const Duration(seconds: 30);
  final db = sqlite3.open(args[0]);
  final gate = AozoraGate();
  final source = switch (options['--aozora-source']) {
    final directory? => AozoraSource(Directory(directory)),
    null => null,
  };
  final aozora = aozoraFetcher(
    gate,
    (uri) => _request(client, 'GET', uri),
    keep: source?.add,
  );
  final evidence = switch (options['--aozora-evidence']) {
    final directory? => AozoraEvidence(Directory(directory)),
    null => null,
  };
  final fetchAozora =
      evidence?.through(aozora, lacksSource: source?.lacks) ?? aozora;
  try {
    if (fill != null) {
      final filled = await fillAozoraSource(db, fetchAozora, source!, fill);
      stdout.writeln(
        'Kept the source of ${filled.kept} Aozora works; '
        '${filled.missing} still lack it.',
      );
      if (gate.stopped case final reason?) {
        stdout.writeln('Aozora stopped for this run: $reason');
      }
      await gate.cooldown();
      return;
    }
    final result = await classifyGenres(
      db,
      parseTaxonomy(File(args[1]).readAsStringSync()),
      Directory(args[2]),
      ask: key.isEmpty ? null : _jev(client, key),
      fetchAozora: fetchAozora,
      limit: limit,
    );
    if (key.isEmpty) stdout.writeln('TYPESAFE_API_KEY is unset; no new asks.');
    stdout.writeln(
      'Classified ${result.published} books: reused ${result.reused} stored '
      'answers, asked Jev about ${result.asked}, ${result.failed} failed and '
      '${result.unasked} were left unasked. ${result.insufficient} had too '
      'little information and ${result.unfitted.length} fit no genre.',
    );
    for (final id in result.unfitted) {
      stdout.writeln('No genre fits: $id');
    }
    // The refresh workflow stops its batches on this line, so a later batch
    // does not reopen a source that asked to be left alone.
    if (gate.stopped case final reason?) {
      stdout.writeln('Aozora stopped for this run: $reason');
    }
    await gate.cooldown();
  } on Exception catch (error) {
    stderr.writeln('Genre classification failed: $error');
    exitCode = 1;
  } finally {
    evidence?.write();
    source?.write();
    db.close();
    client.close(force: true);
  }
}

/// Parses the taxonomy file: `{"version": 1, "values": [{"id", "kind",
/// "label_en", "label_ja", "description"}]}`, in display order.
List<GenreValue> parseTaxonomy(String json) {
  final values = [
    for (final value in (jsonDecode(json) as Map)['values'] as List)
      (
        id: value['id'] as String,
        kind: value['kind'] as String,
        labelEn: value['label_en'] as String,
        labelJa: value['label_ja'] as String,
        description: value['description'] as String,
      ),
  ];
  final ids = <String>{};
  for (final value in values) {
    if (!RegExp(r'^[a-z][a-z_]*$').hasMatch(value.id) || !ids.add(value.id)) {
      throw FormatException('Invalid taxonomy ID ${value.id}');
    }
    if (!catalogGenreKinds.contains(value.kind)) {
      throw FormatException('Invalid taxonomy kind ${value.kind}');
    }
  }
  for (final kind in catalogGenreKinds) {
    if (!values.any((value) => value.kind == kind)) {
      throw FormatException('Taxonomy has no $kind values');
    }
  }
  return values;
}

/// Replaces the catalog's `genres` and `book_genres` rows from the answers
/// stored in [answers], first asking Jev about books whose context changed or
/// that lack an answer to a current question. Each stored answer keeps the
/// hash of the context it was given, so an unchanged book is never asked
/// again and a new taxonomy value asks only its own question.
///
/// Without [ask], or when an ask fails, the stored answers stand and the book
/// is retried next run; a refresh never fails for want of Jev. [limit] bounds
/// the asks in one run.
Future<
  ({
    int published,
    int reused,
    int asked,
    int failed,
    int unasked,
    int insufficient,
    List<String> unfitted,
  })
>
classifyGenres(
  Database db,
  List<GenreValue> taxonomy,
  Directory answers, {
  AskJev? ask,
  FetchAozoraContext? fetchAozora,
  int? limit,
}) async {
  final stored = _readAnswers(answers);
  final questions = _questions(taxonomy);
  final contexts = _contexts(db);
  final records = <String, _Record>{};
  final pending = <(String, _Record?, Map<String, Map<String, Object?>>)>[];
  for (final MapEntry(key: id, value: context) in contexts.entries) {
    final old = stored[id];
    final reusable = old != null && old.context == context.hash;
    final missing = <String, Map<String, Object?>>{
      for (final entry in questions.entries)
        if (!reusable || !_complete(old.answers[entry.key], entry.value))
          entry.key: entry.value,
    };
    if (old != null) records[id] = old;
    if (missing.isNotEmpty) pending.add((id, reusable ? old : null, missing));
  }
  final reused = contexts.length - pending.length;

  // Jev and Aozora fail independently: Aozora being down stops only the
  // Aozora asks, and Jev being down stops every ask.
  var asked = 0, failed = 0, consecutiveFailures = 0;
  // [limit] counts Jev calls, reserved just before each one, so a book
  // skipped for want of its source never uses up the budget.
  var reserved = 0;
  bool spent() => limit != null && reserved >= limit;
  final toAsk = ask == null
      ? const <(String, _Record?, Map<String, Map<String, Object?>>)>[]
      : pending;
  Future<void> worker(
    Iterator<(String, _Record?, Map<String, Map<String, Object?>>)> queue,
  ) async {
    while (!spent() &&
        consecutiveFailures < _maxConsecutiveFailures &&
        queue.moveNext()) {
      var (id, base, missing) = queue.current;
      final context = contexts[id]!;
      final state = {...context.state};
      if (context.aozora case final aozora? when fetchAozora != null) {
        // Kept evidence is always served; a failing live source is cut off
        // by its fetcher, never ahead of the cache.
        try {
          state.addAll(await fetchAozora(aozora.card, aozora.xhtml));
        } on AozoraStopped {
          // Aozora asked to be left alone: works it already gave stay
          // available from the kept evidence, and the rest wait.
          failed++;
          continue;
        } on Exception catch (error) {
          stderr.writeln('Skipped $id: Aozora: $error');
          failed++;
          continue;
        }
      }
      // Answers judged on different evidence are never combined: when the
      // fetched card or opening changed, every question is asked again.
      final enriched = _hash(state);
      if (base != null && base.state != enriched) {
        base = null;
        missing = questions;
      }
      if (spent()) break;
      reserved++;
      try {
        final reply = await ask!(state, missing);
        records[id] = _Record(context.hash, enriched, {
          ...?base?.answers,
          for (final MapEntry(:key, :value) in missing.entries)
            key: _parseAnswer(key, value, reply[key]),
        });
        asked++;
        consecutiveFailures = 0;
      } on Exception catch (error) {
        stderr.writeln('Skipped $id: $error');
        failed++;
        consecutiveFailures++;
      }
    }
  }

  bool fetches((String, _Record?, Map<String, Map<String, Object?>>) item) =>
      fetchAozora != null && contexts[item.$1]!.aozora != null;
  final fetching = toAsk.where(fetches).iterator;
  final others = toAsk.where((item) => !fetches(item)).iterator;
  await Future.wait([
    for (var i = 0; i < _aozoraAsks; i++) worker(fetching),
    for (var i = 0; i < _parallelAsks; i++) worker(others),
  ]);
  records.removeWhere((id, _) => !contexts.containsKey(id));
  _writeAnswers(answers, records);

  var published = 0, insufficient = 0;
  final unfitted = <String>[];
  db.execute('BEGIN');
  try {
    db.execute('DELETE FROM book_genres');
    db.execute('DELETE FROM genres');
    final insertValue = db.prepare('INSERT INTO genres VALUES (?, ?, ?, ?, ?)');
    final insertBook = db.prepare('INSERT INTO book_genres VALUES (?, ?, ?)');
    try {
      for (final (position, value) in taxonomy.indexed) {
        insertValue.execute([
          value.id,
          value.kind,
          value.labelEn,
          value.labelJa,
          position,
        ]);
      }
      for (final id in contexts.keys.toList()..sort()) {
        final record = records[id];
        // Without a usable enough-information answer nothing is known yet.
        // Otherwise the labels its valid answers support are published, and
        // questions without an answer, such as a new value's, wait for Jev.
        if (record == null ||
            !_probability(record.answers['enough_information'])) {
          continue;
        }
        final labels = publishedGenres(taxonomy, record.answers);
        if (labels == null) {
          insufficient++;
          continue;
        }
        if (!labels.any((label) => label.kind == 'genre')) unfitted.add(id);
        for (final label in labels) {
          insertBook.execute([id, label.id, label.primary ? 1 : 0]);
        }
        published++;
      }
    } finally {
      insertValue.close();
      insertBook.close();
    }
    db.execute('COMMIT');
  } on Object {
    db.execute('ROLLBACK');
    rethrow;
  }
  return (
    published: published,
    reused: reused,
    asked: asked,
    failed: failed,
    unasked: pending.length - asked - failed,
    insufficient: insufficient,
    unfitted: unfitted,
  );
}

/// Applies RFD 25's publication rules to one book's stored answers: nothing
/// when the information is not enough; otherwise up to four genres at 0.5 or
/// more, highest first, the primary only when it is also tagged, every
/// audience at 0.5 or more (adult at 0.8 or more) and the form Jev chose. A missing or invalid
/// answer contributes nothing.
List<({String id, String kind, bool primary})>? publishedGenres(
  List<GenreValue> taxonomy,
  Map<String, Object?> answers,
) {
  double yes(String key) => switch (answers[key]) {
    final num value when _probability(value) => value.toDouble(),
    _ => 0,
  };
  // The value Jev chose, which rounding the stored distribution may hide.
  String? chosen(String key, String kind) => switch (answers[key]) {
    {'choice': final String id}
        when taxonomy.any((value) => value.id == id && value.kind == kind) =>
      id,
    _ => null,
  };
  if (yes('enough_information') < _threshold) return null;

  final genres = [
    for (final value in taxonomy)
      if (value.kind == 'genre' && yes('genre_${value.id}') >= _threshold)
        value.id,
  ];
  // Equal probabilities keep taxonomy order.
  final kept =
      (genres.indexed.toList()..sort((a, b) {
            final order = yes('genre_${b.$2}').compareTo(yes('genre_${a.$2}'));
            return order != 0 ? order : a.$1.compareTo(b.$1);
          }))
          .take(_maxGenres)
          .map((entry) => entry.$2)
          .toList();
  final primary = chosen('primary', 'genre');
  return [
    for (final id in kept) (id: id, kind: 'genre', primary: id == primary),
    for (final value in taxonomy)
      if (value.kind == 'audience' &&
          yes('audience_${value.id}') >=
              (value.id == 'adult' ? _adultThreshold : _threshold))
        (id: value.id, kind: 'audience', primary: false),
    if (chosen('form', 'form') case final form?)
      (id: form, kind: 'form', primary: false),
  ];
}

/// One book's stored answers. [context] hashes what the catalog says about
/// the book, including its Aozora card and text URLs; [state] hashes
/// everything Jev was shown, fetched card and opening included.
final class _Record {
  _Record(this.context, this.state, this.answers);

  final String context;
  final String state;
  final Map<String, Object?> answers;
}

String _hash(Map<String, Object?> state) =>
    sha256.convert(utf8.encode(jsonEncode(state))).toString();

typedef _Context = ({
  Map<String, Object?> state,
  String hash,
  ({Uri card, Uri xhtml})? aozora,
});

/// The questions for the current taxonomy, by stored answer key. Yes/no
/// questions store a probability; choices store a probability per value.
Map<String, Map<String, Object?>> _questions(List<GenreValue> taxonomy) {
  String describe(GenreValue value) =>
      '${value.labelEn} (${value.labelJa}): ${value.description}';
  Map<String, Object?> choice(String instructions, String kind) => {
    'type': 'choice',
    'instructions': instructions,
    'criteria': {
      for (final value in taxonomy)
        if (value.kind == kind) value.id: describe(value),
    },
  };
  return {
    for (final value in taxonomy)
      if (value.kind != 'form')
        '${value.kind}_${value.id}': {
          'type': 'noul',
          'instructions':
              'Is this book ${value.labelEn} (${value.labelJa})? '
              '${value.description}.',
        },
    'primary': choice('Which single genre describes this book best?', 'genre'),
    'form': choice('What form is this book?', 'form'),
    'enough_information': {
      'type': 'noul',
      'instructions':
          "Does the information given say enough about the book's content to "
          'judge its genre, beyond guessing from words in the title?',
    },
  };
}

bool _probability(Object? value) =>
    value is num && value.isFinite && value >= 0 && value <= 1;

/// Whether a stored answer has the shape of its question: `primary` and
/// `form` are choices, a winner with a probability for each value; every
/// other question is a yes/no probability. A choice from an earlier option
/// set stays valid; whether it answers today's question is checked apart.
bool validStoredAnswer(String key, Object? value) {
  if (key != 'primary' && key != 'form') return _probability(value);
  if (value case {
    'choice': final String choice,
    'probabilities': final Map<Object?, Object?> probabilities,
  } when value.length == 2 && choice.isNotEmpty) {
    return probabilities.containsKey(choice) &&
        probabilities.values.every(_probability);
  }
  return false;
}

/// Whether a stored answer is valid and answers [question] as currently
/// asked: a choice must cover exactly the current values.
bool _complete(Object? answer, Map<String, Object?> question) {
  if (question['type'] == 'noul') return _probability(answer);
  final criteria = (question['criteria'] as Map).keys.toSet();
  if (answer is! Map || answer.length != 2) return false;
  final probabilities = answer['probabilities'];
  return criteria.contains(answer['choice']) &&
      probabilities is Map &&
      probabilities.length == criteria.length &&
      probabilities.keys.every(criteria.contains) &&
      probabilities.values.every(_probability);
}

Object _parseAnswer(String key, Map<String, Object?> question, Object? reply) {
  double round(Object? value) {
    if (value is! num || value < 0 || value > 1) {
      throw FormatException('Invalid probability for $key');
    }
    return (value * 100).round() / 100;
  }

  if (reply is! Map) throw FormatException('No answer for $key');
  if (question['type'] == 'noul') return round(reply['noul']);
  final probabilities = reply['probabilities'];
  final criteria = (question['criteria'] as Map).keys.cast<String>();
  if (probabilities is! Map) throw FormatException('No answer for $key');
  final rounded = {for (final id in criteria) id: round(probabilities[id])};
  // Jev's own choice, or else the likeliest value before rounding.
  final choice = criteria.contains(reply['choice'])
      ? reply['choice'] as String
      : criteria.reduce(
          (a, b) =>
              (probabilities[b] as num) > (probabilities[a] as num) ? b : a,
        );
  return {'choice': choice, 'probabilities': rounded};
}

/// What the classifier sees from the catalog itself, by book: title and
/// authors; for Gutenberg and Standard Ebooks also categories, subjects and
/// the summary or description. Aozora books add their card when asked.
Map<String, _Context> _contexts(Database db) {
  Map<String, List<String>> grouped(String sql) {
    final out = <String, List<String>>{};
    for (final row in db.select(sql)) {
      (out[row['book_id'] as String] ??= []).add(row['value'] as String);
    }
    return out;
  }

  final authors = grouped('''
    SELECT ba.book_id, a.name AS value FROM book_authors ba
    JOIN authors a ON a.id = ba.author_id ORDER BY ba.book_id, ba.position
  ''');
  final categories = grouped('''
    SELECT bc.book_id, c.label AS value FROM book_categories bc
    JOIN categories c ON c.id = bc.category_id ORDER BY bc.book_id, c.label
  ''');
  final subjects = grouped('''
    SELECT bs.book_id, s.label AS value FROM book_subjects bs
    JOIN subjects s ON s.id = bs.subject_id ORDER BY bs.book_id, s.label
  ''');
  final cards = {
    for (final row in db.select('''
      SELECT book_id, source_url, acquisition_url FROM editions
      WHERE source_id = 'aozora' AND display_order = 0
    '''))
      row['book_id'] as String: (
        card: Uri.parse(row['source_url'] as String),
        xhtml: Uri.parse(row['acquisition_url'] as String),
      ),
  };
  final contexts = <String, _Context>{};
  for (final row in db.select('''
    SELECT b.id, b.title, d.description, d.summary FROM books b
    LEFT JOIN book_details d ON d.book_id = b.id ORDER BY b.id
  ''')) {
    final id = row['id'] as String;
    final aozora = cards[id];
    final text = (row['description'] ?? row['summary']) as String?;
    final state = {
      'title': row['title'],
      'authors': authors[id] ?? const [],
      if (aozora == null) ...{
        'source_categories': categories[id] ?? const [],
        'subjects': subjects[id] ?? const [],
      },
      'description': ?text,
    };
    contexts[id] = (
      state: state,
      // A different card or text invalidates the answers as surely as a
      // different title does.
      hash: _hash({
        ...state,
        if (aozora != null) 'aozora': ['${aozora.card}', '${aozora.xhtml}'],
      }),
      aozora: aozora,
    );
  }
  return contexts;
}

String _partition(String bookId) =>
    sha256.convert(utf8.encode(bookId)).toString()[0];

Map<String, _Record> _readAnswers(Directory directory) {
  final records = <String, _Record>{};
  if (!directory.existsSync()) return records;
  for (final part in '0123456789abcdef'.split('')) {
    final file = File(p.join(directory.path, '$part.json'));
    if (!file.existsSync()) continue;
    final rows = jsonDecode(file.readAsStringSync());
    if (rows is! List) throw FormatException('$part.json is not a list');
    for (final row in rows) {
      // Values inside answers are checked where they are used; an invalid
      // one counts as unanswered.
      if (row case {
        'book_id': final String id,
        'context': final String context,
        'state': final String state,
        'answers': final Map<String, Object?> answers,
      } when _partition(id) == part) {
        // A malformed answer is dropped here, so it is neither published
        // nor written back, and Jev is asked it again.
        records[id] = _Record(context, state, {
          for (final MapEntry(:key, :value) in answers.entries)
            if (validStoredAnswer(key, value)) key: value,
        });
      } else {
        throw FormatException('Invalid stored answer in $part.json');
      }
    }
  }
  return records;
}

/// Writes every partition, one row per line in book order, replacing each
/// file only once its new contents are complete.
void _writeAnswers(Directory directory, Map<String, _Record> records) {
  directory.createSync(recursive: true);
  final parts = {
    for (final part in '0123456789abcdef'.split('')) part: <String>[],
  };
  for (final id in records.keys.toList()..sort()) {
    final record = records[id]!;
    final answers = record.answers.keys.toList()..sort();
    parts[_partition(id)]!.add(
      jsonEncode({
        'book_id': id,
        'context': record.context,
        'state': record.state,
        'answers': {for (final key in answers) key: record.answers[key]},
      }),
    );
  }
  for (final MapEntry(key: part, value: rows) in parts.entries) {
    final file = File(p.join(directory.path, '$part.json'));
    final temporary = File('${file.path}.tmp')
      ..writeAsStringSync(
        rows.isEmpty ? '[]\n' : '[\n  ${rows.join(',\n  ')}\n]\n',
      );
    temporary.renameSync(file.path);
  }
}

AskJev _jev(HttpClient client, String key) => (state, questions) async {
  final body = await _retry(
    () => _request(
      client,
      'POST',
      Uri.https('api.typesafe.ai', '/v1/systemone'),
      body: utf8.encode(
        jsonEncode({
          'model': 'jev-latest',
          'state': state,
          'questions': questions,
        }),
      ),
      headers: {
        'authorization': 'Bearer $key',
        'content-type': 'application/json',
      },
    ),
  );
  return jevAnswers(utf8.decode(body));
};

/// The answers in a Jev reply. Any reply that is not the expected envelope
/// is a failed ask ([FormatException]), never a crash: the stored answers
/// stand.
Map<String, Object?> jevAnswers(String body) {
  if (jsonDecode(body) case {'answers': final Map<String, Object?> answers}) {
    return answers;
  }
  throw const FormatException('Jev returned no answers');
}

/// Aozora's shared request gate (RFD 25): one request every [interval]
/// across all workers, no request before a time Aozora asked for, and none
/// at all once it asked to be left alone for this run. Every check is made
/// immediately before a request is sent, so a request queued earlier cannot
/// slip past a later `Retry-After`.
final class AozoraGate {
  AozoraGate({this.interval = const Duration(seconds: 1)});

  final Duration interval;
  var _notBefore = DateTime.fromMillisecondsSinceEpoch(0);
  var _turn = Future<void>.value();
  Object? _stopped;

  /// Why Aozora is left alone for the rest of this run, or null.
  Object? get stopped => _stopped;

  /// Completes when one request may be sent now; throws [AozoraStopped] once
  /// [stop] was called.
  Future<void> admit() {
    final mine = _turn.then((_) async {
      while (true) {
        if (_stopped case final reason?) throw AozoraStopped(reason);
        final wait = _notBefore.difference(DateTime.now());
        if (wait <= Duration.zero) break;
        await Future<void>.delayed(wait);
      }
      _notBefore = DateTime.now().add(interval);
    });
    _turn = mine.then((_) {}, onError: (Object _) {});
    return mine;
  }

  /// No request for [wait] from now, for every worker.
  void defer(Duration wait) {
    final until = DateTime.now().add(wait);
    if (until.isAfter(_notBefore)) _notBefore = until;
  }

  void stop(Object reason) => _stopped ??= reason;

  /// Completes once a cooldown [defer] set has passed, at once when Aozora
  /// is stopped. The run waits on it before it exits, so the next batch's
  /// process, which starts with a fresh gate, cannot cut the wait short.
  Future<void> cooldown() async {
    final wait = _notBefore.difference(DateTime.now());
    if (_stopped == null && wait > Duration.zero) {
      await Future<void>.delayed(wait);
    }
  }
}

/// Aozora asked not to be fetched again in this run.
final class AozoraStopped implements Exception {
  const AozoraStopped(this.reason);

  final Object reason;

  @override
  String toString() => 'Aozora stopped for this run: $reason';
}

/// Fetches a card and its text through [gate] with [request]. A 429 or 5xx
/// waits as long as its `Retry-After` asks, or [retryBase] times the
/// attempt, whichever is longer, and makes every worker wait. A wait over
/// [_maxRetryAfter], or a 429 or 503 still answered after three retries,
/// stops Aozora for the run.
FetchAozoraContext aozoraFetcher(
  AozoraGate gate,
  Future<Uint8List> Function(Uri uri) request, {
  Duration retryBase = const Duration(seconds: 5),
  void Function(Map<String, Object?> source)? keep,
}) {
  Future<Uint8List> get(Uri uri) async {
    for (var tries = 1; ; tries++) {
      await gate.admit();
      try {
        return await request(uri);
      } on Object catch (error) {
        final status = error is HttpStatusException ? error.status : null;
        final transient = status != null
            ? status == 429 || status >= 500
            : error is IOException || error is TimeoutException;
        if (!transient) rethrow;
        final asked = error is HttpStatusException ? error.retryAfter : null;
        if (asked != null && asked > _maxRetryAfter) {
          gate.stop(error);
          rethrow;
        }
        // Every worker waits out the cooldown, even after this URI's last try.
        final backoff = retryBase * tries;
        gate.defer(asked != null && asked > backoff ? asked : backoff);
        if (tries == 4) {
          if (status == 429 || status == 503) gate.stop(error);
          rethrow;
        }
      }
    }
  }

  // Works failing one after another mean Aozora is down or refusing us:
  // after [_maxConsecutiveFailures], no more requests this run.
  var failures = 0;
  // A work counts as fetched only once its context is built, so texts that
  // will not decode count as failures too.
  return (card, xhtml) async {
    try {
      final page = utf8.decode(await get(card), allowMalformed: true);
      final xhtmlText = decodeCp932(await get(xhtml));
      final context = aozoraCardContext(
        page,
        opening: aozoraOpening(xhtmlText),
      );
      keep?.call(aozoraSource(card, xhtml, page, xhtmlText));
      failures = 0;
      return context;
    } on AozoraStopped {
      rethrow;
    } on Object {
      if (++failures >= _maxConsecutiveFailures) {
        gate.stop('$failures Aozora works failed in a row');
      }
      rethrow;
    }
  };
}

/// What each Aozora card and text added to a book's context, kept so a
/// work's evidence is fetched once (RFD 25) and a later run, such as one
/// asking a new taxonomy value, reuses it. The URLs are the source identity:
/// a work whose card or text moves is fetched again.
///
/// The directory holds sixteen JSON-lines files, `0.jsonl` to `f.jsonl`, by
/// the first hex digit of SHA-256 of the card and text URLs, one work per
/// line in key order, as the catalog repository keeps them. Fetches are
/// appended as they arrive, so a run cut short keeps them; [write] puts every
/// file back in order.
final class AozoraEvidence {
  AozoraEvidence(this.directory) {
    for (final part in _parts.split('')) {
      final file = File(p.join(directory.path, '$part.jsonl'));
      if (!file.existsSync()) continue;
      final bytes = file.readAsBytesSync();
      // A run stopped mid-append leaves bytes after the last newline, maybe
      // inside a character. They are cut off before anything is appended,
      // so they cannot join the next line; every complete line must parse.
      final complete = bytes.lastIndexOf(0x0A) + 1;
      if (complete < bytes.length) {
        final open = file.openSync(mode: FileMode.append);
        try {
          open.truncateSync(complete);
        } finally {
          open.closeSync();
        }
      }
      final text = utf8.decode(bytes.sublist(0, complete));
      for (final line in text.split('\n')..removeLast()) {
        final row = jsonDecode(line);
        // The same rule as the catalog's Go validator.
        if (row
            case {
              'card': final String card,
              'xhtml': final String xhtml,
              'context': final Map<String, Object?> context,
            }
            when row.length == 3 &&
                card.isNotEmpty &&
                xhtml.isNotEmpty &&
                _key(card, xhtml)[0] == part) {
          _entries[_key(card, xhtml)] = (
            card: card,
            xhtml: xhtml,
            context: context,
          );
        } else {
          throw FormatException('Invalid Aozora evidence in $part.jsonl');
        }
      }
    }
  }

  final Directory directory;
  final _entries =
      <String, ({String card, String xhtml, Map<String, Object?> context})>{};
  final _fetching = <String, Future<Map<String, Object?>>>{};

  static const _parts = '0123456789abcdef';

  static String _key(String card, String xhtml) =>
      sha256.convert(utf8.encode('$card\n$xhtml')).toString();

  static String _line(
    String card,
    String xhtml,
    Map<String, Object?> context,
  ) => jsonEncode({'card': card, 'xhtml': xhtml, 'context': context});

  /// [fetch], answered from the kept evidence when it has the work. A kept
  /// work that [lacksSource] is fetched again only to keep its source; it
  /// is still answered from the kept evidence, so its answers stand.
  FetchAozoraContext through(
    FetchAozoraContext fetch, {
    bool Function(Uri card, Uri xhtml)? lacksSource,
  }) => (card, xhtml) async {
    final key = _key('$card', '$xhtml');
    final kept = _entries[key];
    if (kept != null && !(lacksSource?.call(card, xhtml) ?? false)) {
      return kept.context;
    }
    // Two workers missing the same work share one fetch.
    return _fetching[key] ??= () async {
      try {
        if (kept != null) {
          try {
            await fetch(card, xhtml);
          } on Exception {
            // Kept evidence is always served.
          }
          return kept.context;
        }
        final context = await fetch(card, xhtml);
        _entries[key] = (card: '$card', xhtml: '$xhtml', context: context);
        directory.createSync(recursive: true);
        File(p.join(directory.path, '${key[0]}.jsonl')).writeAsStringSync(
          '${_line('$card', '$xhtml', context)}\n',
          mode: FileMode.append,
          flush: true,
        );
        return context;
      } finally {
        _fetching.remove(key);
      }
    }();
  };

  /// Writes all sixteen files in key order, each replaced only once its new
  /// contents are complete.
  void write() {
    directory.createSync(recursive: true);
    final keys = _entries.keys.toList()..sort();
    for (final part in _parts.split('')) {
      final lines = [
        for (final key in keys)
          if (key[0] == part)
            _line(
              _entries[key]!.card,
              _entries[key]!.xhtml,
              _entries[key]!.context,
            ),
      ];
      final file = File(p.join(directory.path, '$part.jsonl'));
      final temporary = File('${file.path}.tmp')
        ..writeAsStringSync(lines.map((line) => '$line\n').join());
      temporary.renameSync(file.path);
    }
  }
}

/// Fetches, through [fetch], up to [limit] Aozora works in [db] whose
/// source [source] lacks, so every work's source is kept once (RFD 25).
/// Returns how many it kept and how many works still lack theirs.
Future<({int kept, int missing})> fillAozoraSource(
  Database db,
  FetchAozoraContext fetch,
  AozoraSource source,
  int limit,
) async {
  final byCard = <String, ({Uri card, Uri xhtml})>{};
  for (final context in _contexts(db).values) {
    if (context.aozora case final aozora?) byCard['${aozora.card}'] = aozora;
  }
  final works = byCard.values
      .where((work) => source.lacks(work.card, work.xhtml))
      .toList();
  final queue = works.take(limit).iterator;
  Future<void> worker() async {
    while (queue.moveNext()) {
      try {
        await fetch(queue.current.card, queue.current.xhtml);
      } on Exception catch (error) {
        stderr.writeln('Skipped ${queue.current.card}: $error');
      }
    }
  }

  await Future.wait([for (var i = 0; i < _aozoraAsks; i++) worker()]);
  final missing = works
      .where((work) => source.lacks(work.card, work.xhtml))
      .length;
  return (kept: works.length - missing, missing: missing);
}

/// Everything an Aozora card and text say, extracted as text (RFD 25), so
/// a later question never needs the work fetched again: one JSON line per
/// work, in `<work ID mod 1000>.jsonl` (`000.jsonl` to `999.jsonl`), in
/// order of work ID and card URL. Each line starts with the card and text
/// URLs; a work whose text moves is kept again, replacing its line. Works
/// are appended as they arrive, so a run cut short keeps them; [write]
/// puts the files it touched back in order.
final class AozoraSource {
  AozoraSource(this.directory) {
    if (!directory.existsSync()) return;
    for (final file in directory.listSync().whereType<File>()) {
      final name = p.basename(file.path);
      if (!RegExp(r'^\d{3}\.jsonl$').hasMatch(name)) continue;
      final bytes = file.readAsBytesSync();
      final complete = bytes.lastIndexOf(0x0A) + 1;
      if (complete < bytes.length) {
        final open = file.openSync(mode: FileMode.append);
        try {
          open.truncateSync(complete);
        } finally {
          open.closeSync();
        }
      }
      for (final line
          in utf8.decode(bytes.sublist(0, complete)).split('\n')
            ..removeLast()) {
        final match = _head.firstMatch(line);
        if (match == null || _shard(Uri.parse(match[1]!)) != name) {
          throw FormatException('Invalid Aozora source in $name');
        }
        _texts[match[1]!] = match[2]!;
      }
    }
  }

  final Directory directory;
  // Card URL to the text URL its kept source came from.
  final _texts = <String, String>{};
  final _touched = <String>{};

  static final _head = RegExp(r'^\{"card":"([^"\\]+)","xhtml":"([^"\\]+)",');

  static String _shard(Uri card) {
    final work = RegExp(r'card(\d+)\.html$').firstMatch(card.path);
    if (work == null) throw FormatException('Not an Aozora card: $card');
    final mod = int.parse(work[1]!) % 1000;
    return '${'$mod'.padLeft(3, '0')}.jsonl';
  }

  /// Whether the source of [card] from [xhtml] is not kept yet.
  bool lacks(Uri card, Uri xhtml) => _texts['$card'] != '$xhtml';

  /// Keeps [source], as [aozoraSource] makes it.
  void add(Map<String, Object?> source) {
    final card = Uri.parse(source['card'] as String);
    final name = _shard(card);
    directory.createSync(recursive: true);
    File(p.join(directory.path, name)).writeAsStringSync(
      '${jsonEncode(source)}\n',
      mode: FileMode.append,
      flush: true,
    );
    _texts['$card'] = source['xhtml'] as String;
    _touched.add(name);
  }

  /// Rewrites each file [add] touched: one line per card, the last kept,
  /// in order of work ID and card URL; each file is replaced only once its
  /// new contents are complete.
  void write() {
    for (final name in _touched) {
      final file = File(p.join(directory.path, name));
      final lines = <String, String>{};
      for (final line in file.readAsLinesSync()) {
        lines[_head.firstMatch(line)![1]!] = line;
      }
      int work(String card) =>
          int.parse(RegExp(r'card(\d+)\.html$').firstMatch(card)![1]!);
      final cards = lines.keys.toList()
        ..sort((a, b) {
          final order = work(a).compareTo(work(b));
          return order != 0 ? order : a.compareTo(b);
        });
      final temporary = File('${file.path}.tmp')
        ..writeAsStringSync(cards.map((card) => '${lines[card]}\n').join());
      temporary.renameSync(file.path);
    }
    _touched.clear();
  }
}

/// Everything [page], a card, and [xhtml], its text, say, as text: every
/// table of the card by its summary, as rows of cells; the text's header,
/// headings, body and notes. The body keeps ruby as `base《reading》` and
/// unencoded characters by their description; it keeps line breaks and
/// indentation, not other layout.
Map<String, Object?> aozoraSource(
  Uri card,
  Uri xhtml,
  String page,
  String document,
) {
  String text(String html) =>
      _unescape(
            html
                .replaceAll(RegExp(r'[\r\n]'), '')
                .replaceAll(RegExp(r'<rp>.*?</rp>', dotAll: true), '')
                .replaceAllMapped(
                  RegExp(r'<rt>(.*?)</rt>', dotAll: true),
                  (match) => '《${match[1]}》',
                )
                .replaceAllMapped(
                  RegExp(r'<img[^>]*\balt="([^"]*)"[^>]*>'),
                  (match) => match[1]!,
                )
                .replaceAll(RegExp(r'<br\s*/?>|</(p|div|h\d|li|tr)>'), '\n')
                .replaceAll(RegExp('<[^>]+>'), ''),
          )
          .replaceAll(RegExp(r'[ \t]+\n'), '\n')
          .replaceAll(RegExp(r'\n{3,}'), '\n\n')
          .trim();

  // Aozora's blocks do not nest divs, so each ends at the first </div>.
  String? block(String name) {
    final match = RegExp(
      '<div class="$name">(.*?)</div>',
      dotAll: true,
    ).firstMatch(document);
    return match == null ? null : text(match[1]!);
  }

  final main = RegExp(
    r'<div class="main_text">(.*?)</div>\s*<div class="bibliographical',
    dotAll: true,
  ).firstMatch(document)?[1];
  return {
    'card': '$card',
    'xhtml': '$xhtml',
    'fields': [
      for (final table in RegExp(
        r'<table[^>]*\bsummary="([^"]*)"[^>]*>(.*?)</table>',
        dotAll: true,
      ).allMatches(page))
        {
          'table': table[1],
          'rows': [
            for (final row in RegExp(
              r'<tr[^>]*>(.*?)</tr>',
              dotAll: true,
            ).allMatches(table[2]!))
              [
                for (final cell in RegExp(
                  r'<t[hd][^>]*>(.*?)</t[hd]>',
                  dotAll: true,
                ).allMatches(row[1]!))
                  text(cell[1]!).replaceAll('\n', ' '),
              ],
          ],
        },
    ],
    'metadata': ?block('metadata'),
    'headings': [
      for (final heading in RegExp(
        r'<h\d[^>]*\bclass="([^"]*)"[^>]*>(.*?)</h\d>',
        dotAll: true,
      ).allMatches(main ?? ''))
        {'class': heading[1], 'text': text(heading[2]!)},
    ],
    'text': text(main ?? ''),
    'notes': ?block('bibliographical_information'),
    'notation_notes': ?block('notation_notes'),
  };
}

/// The context an Aozora card page adds, with [opening] as the text's start.
Map<String, Object?> aozoraCardContext(String page, {String? opening}) {
  String? field(String label) {
    final match = RegExp(
      '${RegExp.escape(label)}</td>\\s*<td[^>]*>(.*?)</td>',
      dotAll: true,
    ).firstMatch(page);
    if (match == null) return null;
    final value = _unescape(
      match.group(1)!.replaceAll(RegExp('<[^>]+>'), ''),
    ).trim();
    return value.isEmpty ? null : value;
  }

  final classes = ndcLabels(field('分類：') ?? '');
  return {
    if (classes.isNotEmpty) 'library_classification': classes,
    'subtitle': ?field('副題：'),
    'first_published': ?field('初出：'),
    'about': ?field('作品について：'),
    if (opening != null && opening.isNotEmpty) 'opening_text': opening,
  };
}

/// The first 600 characters of an Aozora XHTML file's main text, without
/// ruby readings or markup.
String aozoraOpening(String xhtml) {
  final main = RegExp(
    r'<div class="main_text">(.*?)</div>\s*<div class="bibliographical',
    dotAll: true,
  ).firstMatch(xhtml);
  final text = _unescape(
    (main?.group(1) ?? xhtml)
        .replaceAll(RegExp(r'<rt>.*?</rt>|<rp>.*?</rp>', dotAll: true), '')
        .replaceAll(RegExp('<[^>]+>'), ''),
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
  return text.length > 600 ? text.substring(0, 600) : text;
}

String _unescape(String text) => text
    .replaceAllMapped(
      RegExp(r'&#(x[0-9a-fA-F]+|[0-9]+);'),
      (match) => String.fromCharCode(
        match[1]!.startsWith('x')
            ? int.parse(match[1]!.substring(1), radix: 16)
            : int.parse(match[1]!),
      ),
    )
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&');

/// NDC (Nippon Decimal Classification) classes written as words, since Jev
/// does not decode bare class numbers: `NDC K913` is 児童書・日本文学・小説・物語.
List<String> ndcLabels(String field) => [
  for (final code in field.replaceAll('NDC', '').split(RegExp(r'\s+')))
    if (RegExp(r'^K?\d{3}$').hasMatch(code)) _ndcLabel(code),
];

String _ndcLabel(String code) {
  final children = code.startsWith('K');
  final number = children ? code.substring(1) : code;
  final division = _ndcDivisions[int.parse(number.substring(0, 2))];
  var label = _ndcSections[number] ?? division;
  if (number[0] == '9' && _literaryForms.containsKey(number[2])) {
    label = '$division・${_literaryForms[number[2]]}';
  }
  return children ? '児童書・$label' : label;
}

const _ndcSections = {
  '596': '食品・料理',
  '388': '伝説・民話',
  '289': '個人伝記',
  '291': '日本の地理・紀行',
  '786': '戸外レクリエーション・登山',
};
const _literaryForms = {
  '1': '詩歌',
  '2': '戯曲',
  '3': '小説・物語',
  '4': '評論・随筆',
  '5': '日記・書簡・紀行',
  '6': '記録・手記',
  '7': '箴言・小話',
  '8': '作品集',
};
const _ndcDivisions = [
  '総記', '図書館・図書館情報学', '図書・書誌学', '百科事典', '一般論文集', //
  '逐次刊行物', '団体', 'ジャーナリズム・新聞', '叢書・全集', '貴重書・郷土資料',
  '哲学', '哲学各論', '東洋思想', '西洋哲学', '心理学', //
  '倫理学', '宗教', '神道', '仏教', 'キリスト教',
  '歴史', '日本史', 'アジア史', 'ヨーロッパ史', 'アフリカ史', //
  '北アメリカ史', '南アメリカ史', 'オセアニア史', '伝記', '地理・地誌・紀行',
  '社会科学', '政治', '法律', '経済', '財政', //
  '統計', '社会', '教育', '風俗習慣・民俗学', '国防・軍事',
  '自然科学', '数学', '物理学', '化学', '天文学', //
  '地球科学', '生物科学', '植物学', '動物学', '医学',
  '技術・工学', '建設工学', '建築学', '機械工学', '電気工学', //
  '海洋工学', '金属工学', '化学工業', '製造工業', '家政学・生活科学',
  '産業', '農業', '園芸', '蚕糸業', '畜産業', //
  '林業', '水産業', '商業', '運輸・交通', '通信事業',
  '芸術・美術', '彫刻', '絵画', '版画', '写真', //
  '工芸', '音楽', '演劇', 'スポーツ・体育', '諸芸・娯楽',
  '言語', '日本語', '中国語', '英語', 'ドイツ語', //
  'フランス語', 'スペイン語', 'イタリア語', 'ロシア語', 'その他の言語',
  '文学', '日本文学', '中国文学', '英米文学', 'ドイツ文学', //
  'フランス文学', 'スペイン文学', 'イタリア文学', 'ロシア文学', 'その他の文学',
];

const _deadline = Duration(seconds: 90);
// The longest Aozora texts are over 4 MB; all of each is kept.
const _maxResponseBytes = 32 * 1024 * 1024;

/// Every wait has a deadline; a request that misses one is aborted.
Future<Uint8List> _request(
  HttpClient client,
  String method,
  Uri uri, {
  List<int>? body,
  Map<String, String> headers = const {},
}) async {
  final request = await client.openUrl(method, uri).timeout(_deadline);
  try {
    headers.forEach(request.headers.set);
    if (body != null) request.add(body);
    final response = await request.close().timeout(_deadline);
    if (response.statusCode != HttpStatus.ok) {
      throw HttpStatusException(
        response.statusCode,
        uri,
        _retryAfter(response.headers.value(HttpHeaders.retryAfterHeader)),
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(_deadline)) {
      builder.add(chunk);
      if (builder.length > _maxResponseBytes) {
        throw FormatException('Response too large: $uri');
      }
    }
    return builder.takeBytes();
  } finally {
    request.abort();
  }
}

Future<T> _retry<T>(Future<T> Function() attempt) async {
  for (var tries = 1; ; tries++) {
    Duration? asked;
    try {
      return await attempt();
    } on Object catch (error) {
      // HttpException is an IOException; only rate limits and server errors
      // are worth repeating.
      final transient = error is HttpException
          ? RegExp(r'HTTP (429|5\d\d) ').hasMatch(error.message)
          : error is IOException || error is TimeoutException;
      if (error is HttpStatusException) asked = error.retryAfter;
      // A source asking for a longer wait than [_maxRetryAfter] is left for
      // this run.
      if (!transient ||
          tries == 4 ||
          (asked != null && asked > _maxRetryAfter)) {
        rethrow;
      }
    }
    final backoff = Duration(seconds: 5 * tries);
    await Future<void>.delayed(
      asked != null && asked > backoff ? asked : backoff,
    );
  }
}

const _maxRetryAfter = Duration(minutes: 2);

/// A response other than 200, with the wait its `Retry-After` asks for.
final class HttpStatusException extends HttpException {
  HttpStatusException(this.status, Uri uri, this.retryAfter)
    : super('HTTP $status from $uri', uri: uri);

  final int status;
  final Duration? retryAfter;
}

/// A `Retry-After` value, in seconds or as an HTTP date; null when absent
/// or unreadable.
Duration? _retryAfter(String? value) {
  if (value == null) return null;
  if (int.tryParse(value.trim()) case final seconds? when seconds >= 0) {
    return Duration(seconds: seconds);
  }
  try {
    final wait = HttpDate.parse(value).difference(DateTime.now());
    return wait.isNegative ? Duration.zero : wait;
  } on Object {
    return null;
  }
}
