import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../tool/classify_genres.dart';
import 'support/temp_store.dart';

GenreValue _value(String id, String kind) =>
    (id: id, kind: kind, labelEn: id, labelJa: id, description: 'About $id');

final _taxonomy = [
  for (final id in ['mystery', 'horror', 'romance', 'essays', 'poetry'])
    _value(id, 'genre'),
  _value('children', 'audience'),
  _value('adult', 'audience'),
  _value('novel', 'form'),
  _value('other', 'form'),
];

/// Jev's answers by book title: yes/no probabilities by question key and the
/// winning value of each choice. Unlisted yes/no questions answer 0.1.
final _replies = <String, Map<String, Object>>{
  // Five genres pass and the lowest is dropped; 0.5 exactly passes.
  'Many': {
    'genre_mystery': 0.9,
    'genre_horror': 0.5,
    'genre_romance': 0.7,
    'genre_essays': 0.6,
    'genre_poetry': 0.8,
    // The adult audience needs 0.8; any other audience 0.5.
    'audience_adult': 0.8,
    'audience_children': 0.49,
    'primary': 'romance',
    'form': 'novel',
  },
  // The primary choice is not tagged, so the book has no primary.
  'Untagged primary': {
    'genre_essays': 0.8,
    'audience_adult': 0.79,
    'audience_children': 0.5,
    'primary': 'horror',
    'form': 'other',
  },
  // Too little information: nothing is published.
  'Vague': {'genre_mystery': 0.9, 'enough_information': 0.49},
  'Card': {'genre_poetry': 0.95, 'primary': 'poetry', 'form': 'other'},
};

Map<String, Object?> _reply(
  Map<String, Object?> state,
  Map<String, Object?> questions,
) {
  final reply = _replies[state['title']] ?? const {};
  return {
    for (final MapEntry(:key, value: question) in questions.entries)
      key: (question as Map)['type'] == 'noul'
          ? {
              'type': 'noul',
              'noul': reply[key] ?? (key == 'enough_information' ? 0.9 : 0.123),
            }
          : _choice(
              (question['criteria'] as Map).keys.cast<String>(),
              (reply[key] ?? 'mystery') as String,
            ),
  };
}

/// A choice Jev makes by a hair: rounded, the runner-up ties the choice, so
/// only the stored choice tells them apart.
Map<String, Object?> _choice(Iterable<String> criteria, String chosen) {
  final runnerUp = criteria.firstWhere((id) => id != chosen);
  return {
    'type': 'choice',
    'choice': chosen,
    'probabilities': {
      for (final id in criteria)
        id: id == chosen ? 0.501 : (id == runnerUp ? 0.499 : 0.0),
    },
  };
}

Database _catalog() {
  final db = sqlite3.openInMemory()..execute(catalogSchema);
  addTearDown(db.close);
  db.execute('''
    INSERT INTO sources (id, name, website) VALUES
      ('gutenberg', 'Project Gutenberg', 'https://www.gutenberg.org'),
      ('aozora', 'Aozora Bunko', 'https://www.aozora.gr.jp');
    INSERT INTO books VALUES ('gutenberg:1', 'Many'), ('gutenberg:2', 'Untagged primary'),
      ('gutenberg:3', 'Vague'), ('aozora:4', 'Card');
    INSERT INTO authors VALUES ('gutenberg:a', 'Ann', 'Ann', NULL);
    INSERT INTO book_authors VALUES ('gutenberg:1', 'gutenberg:a', 0);
    INSERT INTO categories VALUES ('gutenberg:Crime', 'Crime');
    INSERT INTO book_categories VALUES ('gutenberg:1', 'gutenberg:Crime');
    INSERT INTO book_details (book_id, summary) VALUES ('gutenberg:1', 'A murder.');
    INSERT INTO editions VALUES ('aozora', '4', 'aozora:4', 'Card', '新字新仮名', 0,
      'ja', 'https://www.aozora.gr.jp/cards/1/card4.html', 'Public domain in Japan.',
      'https://www.aozora.gr.jp/cards/1/files/4.html', 'xhtml', NULL, NULL);
  ''');
  return db;
}

List<String> _rows(Database db) => [
  for (final row in db.select(
    'SELECT book_id, genre_id, is_primary FROM book_genres ORDER BY rowid',
  ))
    '${row['book_id']} ${row['genre_id']}${row['is_primary'] == 1 ? '*' : ''}',
];

void main() {
  test('publishes Jev answers by the RFD 25 rules and stores them', () async {
    final db = _catalog();
    final answers = Directory('${tempDataDirectory().path}/answers');
    final states = <String, Map<String, Object?>>{};
    final result = await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) async {
        states[state['title'] as String] = state;
        return _reply(state, questions);
      },
      fetchAozora: (card, xhtml) async {
        expect(card.path, '/cards/1/card4.html');
        expect(xhtml.path, '/cards/1/files/4.html');
        return {
          'library_classification': ['日本文学・詩歌'],
        };
      },
    );

    expect(_rows(db), [
      'aozora:4 poetry*',
      'aozora:4 other',
      'gutenberg:1 mystery',
      'gutenberg:1 poetry',
      'gutenberg:1 romance*',
      'gutenberg:1 essays',
      'gutenberg:1 adult',
      'gutenberg:1 novel',
      'gutenberg:2 essays',
      'gutenberg:2 children',
      'gutenberg:2 other',
    ]);
    expect(db.select('SELECT * FROM genres WHERE id = ?', ['adult']).single, {
      'id': 'adult',
      'kind': 'audience',
      'label_en': 'adult',
      'label_ja': 'adult',
      'position': 6,
    });
    expect(result.asked, 4);
    expect(result.insufficient, 1);
    // The card is added only for the ask; Aozora's categories come from it.
    expect(states['Card'], {
      'title': 'Card',
      'authors': <String>[],
      'library_classification': ['日本文学・詩歌'],
    });
    expect(states['Many'], {
      'title': 'Many',
      'authors': ['Ann'],
      'source_categories': ['Crime'],
      'subjects': <String>[],
      'description': 'A murder.',
    });
    // Probabilities are stored rounded to 0.01.
    final stored = answers
        .listSync()
        .expand((file) => (file as File).readAsLinesSync())
        .singleWhere((line) => line.contains('"gutenberg:2"'));
    expect(stored, contains('"genre_horror":0.12,'));
    expect(
      stored,
      contains(
        '"form":{"choice":"other","probabilities":{"novel":0.5,"other":0.5}}',
      ),
    );
  });

  test('reuses stored answers and asks only what changed', () async {
    final db = _catalog();
    final answers = Directory('${tempDataDirectory().path}/answers');
    Future<Map<String, Object?>> fetch(Uri card, Uri xhtml) async => {};
    await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) async => _reply(state, questions),
      fetchAozora: fetch,
    );
    final published = _rows(db);

    // Unchanged books ask nothing, and the stored answers still publish.
    final again = await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) => fail('asked about ${state['title']}'),
      fetchAozora: fetch,
    );
    expect((again.reused, again.asked), (4, 0));
    expect(_rows(db), published);

    // A new genre asks its own question and reruns the primary choice; a
    // changed book is asked everything.
    db.execute("UPDATE books SET title = 'Renamed' WHERE id = 'gutenberg:2'");
    final asked = <String, Set<String>>{};
    final grown = await classifyGenres(
      db,
      [..._taxonomy, _value('war', 'genre')],
      answers,
      ask: (state, questions) async {
        asked[state['title'] as String] = {
          ...?asked[state['title']],
          ...questions.keys,
        };
        return _reply(state, questions);
      },
      fetchAozora: fetch,
    );
    expect(asked['Many'], {'genre_war', 'primary'});
    expect(asked['Card'], {'genre_war', 'primary'});
    // Six genres, two audiences, the two choices and enough_information.
    expect(asked['Renamed'], hasLength(11));
    // No genre fits the renamed book; it keeps its form.
    expect(_rows(db).where((row) => row.startsWith('gutenberg:2')), [
      'gutenberg:2 novel',
    ]);
    expect(grown.unfitted, ['gutenberg:2']);
    // Books asked only the new questions keep their earlier labels.
    expect(
      _rows(db),
      containsAll(['gutenberg:1 romance*', 'aozora:4 poetry*']),
    );
  });

  test('keeps stored answers when Jev is missing or failing', () async {
    final db = _catalog();
    final answers = Directory('${tempDataDirectory().path}/answers');
    await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) async => _reply(state, questions),
      fetchAozora: (card, xhtml) async => {},
    );
    final published = _rows(db);
    db.execute('''
      INSERT INTO books VALUES ('gutenberg:5', 'New');
      UPDATE book_details SET summary = 'A different murder.';
    ''');

    final failing = await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) async => throw const HttpException('HTTP 503'),
    );
    expect((failing.failed, failing.unasked), (2, 0));
    // The changed book keeps its last labels until Jev answers again.
    expect(_rows(db), published);

    final keyless = await classifyGenres(db, _taxonomy, answers);
    expect((keyless.reused, keyless.unasked), (3, 2));
    expect(_rows(db), published);

    // New values with nobody to ask leave every earlier label in place,
    // primary included, until Jev answers their questions.
    final grown = await classifyGenres(db, [
      ..._taxonomy,
      _value('war', 'genre'),
      _value('young_adult', 'audience'),
    ], answers);
    expect(grown.unasked, 5);
    expect(_rows(db), published);

    // A stored value out of range is unanswered: it publishes nothing, is
    // asked again, and never fails a run.
    for (final file in answers.listSync().cast<File>()) {
      file.writeAsStringSync(
        file.readAsStringSync().replaceAll(
          '"genre_poetry":0.95,',
          '"genre_poetry":1.7,',
        ),
      );
    }
    await classifyGenres(db, _taxonomy, answers);
    expect(_rows(db), isNot(contains('aozora:4 poetry*')));
    final asked = <String, Set<String>>{};
    await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) async {
        asked[state['title'] as String] = questions.keys.toSet();
        return _reply(state, questions);
      },
    );
    expect(asked['Card'], {'genre_poetry'});
  });

  test(
    'asks again when an Aozora source changes or its evidence moves',
    () async {
      final db = _catalog();
      final answers = Directory('${tempDataDirectory().path}/answers');
      var opening = 'Spring rain.';
      final asked = <String, Set<String>>{};
      final states = <String, Map<String, Object?>>{};
      Future<void> run(List<GenreValue> taxonomy) async {
        asked.clear();
        await classifyGenres(
          db,
          taxonomy,
          answers,
          ask: (state, questions) async {
            asked[state['title'] as String] = questions.keys.toSet();
            states[state['title'] as String] = state;
            return _reply(state, questions);
          },
          fetchAozora: (card, xhtml) async => {'opening_text': opening},
        );
      }

      // The whole description is sent, however long.
      final long = 'A murder. ' * 300;
      db.execute(
        "UPDATE book_details SET summary = ? WHERE book_id = 'gutenberg:1'",
        [long],
      );
      await run(_taxonomy);
      expect(states['Many']!['description'], long);

      // A new text URL alone invalidates the stored answers.
      db.execute(
        "UPDATE editions SET acquisition_url = 'https://www.aozora.gr.jp/cards/1/files/4_2.html'",
      );
      await run(_taxonomy);
      expect(asked.keys, ['Card']);
      expect(asked['Card'], hasLength(10));

      // A new value is asked alone while the evidence is unchanged; once the
      // fetched opening differs, every question is asked again.
      await run([..._taxonomy, _value('war', 'genre')]);
      expect(asked['Card'], {'genre_war', 'primary'});
      opening = 'Autumn wind.';
      await run([
        ..._taxonomy,
        _value('war', 'genre'),
        _value('school', 'genre'),
      ]);
      expect(asked['Card'], hasLength(12));
    },
  );

  test('a failing Aozora does not stop asking about other books', () async {
    final db = _catalog();
    for (var i = 10; i < 50; i++) {
      db.execute('INSERT INTO books VALUES (?, ?)', ['aozora:$i', 'Card $i']);
      db.execute(
        '''INSERT INTO editions VALUES ('aozora', ?, ?, ?, '新字新仮名', 0,
        'ja', 'https://www.aozora.gr.jp/cards/1/card.html', 'Public domain in Japan.',
        'https://www.aozora.gr.jp/cards/1/files/x.html', 'xhtml', NULL, NULL)''',
        ['$i', 'aozora:$i', 'Card $i'],
      );
    }
    final asked = <String>{};
    final result = await classifyGenres(
      db,
      _taxonomy,
      Directory('${tempDataDirectory().path}/answers'),
      ask: (state, questions) async {
        asked.add(state['title'] as String);
        return _reply(state, questions);
      },
      fetchAozora: (card, xhtml) async => throw const HttpException('HTTP 503'),
    );
    expect(asked, {'Many', 'Untagged primary', 'Vague'});
    expect(result.asked, 3);
  });

  test('a slow Aozora does not hold up other books', () async {
    final db = _catalog();
    for (var i = 10; i < 50; i++) {
      db.execute('INSERT INTO books VALUES (?, ?)', ['aozora:$i', 'Card $i']);
      db.execute(
        '''INSERT INTO editions VALUES ('aozora', ?, ?, ?, '新字新仮名', 0,
        'ja', 'https://www.aozora.gr.jp/cards/1/card.html', 'Public domain in Japan.',
        'https://www.aozora.gr.jp/cards/1/files/x.html', 'xhtml', NULL, NULL)''',
        ['$i', 'aozora:$i', 'Card $i'],
      );
    }
    // Aozora answers only once every book that needs no fetch was asked.
    final others = Completer<void>();
    final asked = <String>{};
    final result = await classifyGenres(
      db,
      _taxonomy,
      Directory('${tempDataDirectory().path}/answers'),
      ask: (state, questions) async {
        asked.add(state['title'] as String);
        if (asked.containsAll({'Many', 'Untagged primary', 'Vague'}) &&
            !others.isCompleted) {
          others.complete();
        }
        return _reply(state, questions);
      },
      fetchAozora: (card, xhtml) async {
        await others.future;
        return {};
      },
    ).timeout(const Duration(seconds: 10));
    expect(result.failed, 0);
    expect(asked, containsAll(['Many', 'Untagged primary', 'Vague']));
  });

  test('malformed stored choices publish nothing and are not kept', () async {
    final db = _catalog();
    final answers = Directory('${tempDataDirectory().path}/answers');
    await classifyGenres(
      db,
      _taxonomy,
      answers,
      ask: (state, questions) async => _reply(state, questions),
      fetchAozora: (card, xhtml) async => {},
    );
    expect(
      _rows(db),
      containsAll(['gutenberg:1 romance*', 'gutenberg:1 novel']),
    );
    for (final file in answers.listSync().cast<File>()) {
      file.writeAsStringSync(
        file
            .readAsStringSync()
            .replaceAll(
              RegExp(
                r'"primary":\{"choice":"romance","probabilities":\{[^}]*\}\}',
              ),
              '"primary":{"choice":"romance"}',
            )
            .replaceAll(
              '"form":{"choice":"novel","probabilities":{"novel":0.5,',
              '"form":{"choice":"novel","probabilities":{"novel":1.7,',
            ),
      );
    }
    await classifyGenres(db, _taxonomy, answers);
    final many = _rows(db).where((row) => row.startsWith('gutenberg:1 '));
    expect(many, contains('gutenberg:1 romance'));
    expect(many, isNot(contains('gutenberg:1 romance*')));
    expect(many, isNot(contains('gutenberg:1 novel')));
    final stored = answers
        .listSync()
        .expand((file) => (file as File).readAsLinesSync())
        .singleWhere((line) => line.contains('"gutenberg:1"'));
    expect(stored, isNot(contains('"primary"')));
    expect(stored, isNot(contains('1.7')));
  });

  test(
    'the ask limit counts Jev calls, not books skipped for a source',
    () async {
      final db = _catalog();
      final asked = <String>[];
      final result = await classifyGenres(
        db,
        _taxonomy,
        Directory('${tempDataDirectory().path}/answers'),
        ask: (state, questions) async {
          asked.add(state['title'] as String);
          return _reply(state, questions);
        },
        fetchAozora: (card, xhtml) async =>
            throw const HttpException('HTTP 503'),
        limit: 1,
      );
      // The Aozora card sorts first and fails; one Gutenberg book is asked.
      expect(asked, hasLength(1));
      expect(asked.single, isNot('Card'));
      expect(result.asked, 1);
    },
  );

  test('Aozora evidence is fetched once per card and text', () async {
    final cache = Directory('${tempDataDirectory().path}/aozora');
    var fetches = 0;
    Future<Map<String, Object?>> source(Uri card, Uri xhtml) async {
      fetches++;
      return {'opening_text': 'Spring rain $fetches.'};
    }

    final evidence = AozoraEvidence(cache);
    final fetch = evidence.through(source);
    final card = Uri.parse('https://www.aozora.gr.jp/cards/1/card4.html');
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/4.html');
    expect(await fetch(card, text), {'opening_text': 'Spring rain 1.'});
    expect(await fetch(card, text), {'opening_text': 'Spring rain 1.'});
    expect(fetches, 1);
    // A moved text is new evidence.
    await fetch(card, text.replace(path: '/cards/1/files/4_2.html'));
    expect(fetches, 2);

    // Kept as sorted JSON lines a later run reads back, even when the run
    // stopped before writing them in order or mid-line.
    final lines = [
      for (final file in cache.listSync().whereType<File>())
        ...file.readAsLinesSync(),
    ];
    expect(lines, hasLength(2));
    final shard = cache.listSync().whereType<File>().first;
    shard.writeAsStringSync('{"card":', mode: FileMode.append);
    final reread = AozoraEvidence(cache).through(source);
    expect(await reread(card, text), {'opening_text': 'Spring rain 1.'});
    expect(fetches, 2);
    evidence.write();
    final names = [
      for (final file in cache.listSync().whereType<File>())
        file.uri.pathSegments.last,
    ]..sort();
    expect(names, hasLength(16));
    expect(names.first, '0.jsonl');
    for (final name in names) {
      final keys = [
        for (final line in File('${cache.path}/$name').readAsLinesSync())
          (jsonDecode(line) as Map)['card'] as String,
      ];
      expect(keys.every((key) => key.isNotEmpty), isTrue);
    }
  });

  test('Retry-After holds every Aozora worker', () async {
    final gate = AozoraGate(interval: const Duration(milliseconds: 10));
    final sent = <(DateTime, Uri)>[];
    DateTime? limited;
    final fetch = aozoraFetcher(gate, (uri) async {
      sent.add((DateTime.now(), uri));
      if (limited == null) {
        limited = DateTime.now();
        throw HttpStatusException(429, uri, const Duration(seconds: 1));
      }
      return Uint8List.fromList(utf8.encode('<html></html>'));
    }, retryBase: const Duration(milliseconds: 10));
    Uri card(int i) =>
        Uri.parse('https://www.aozora.gr.jp/cards/1/card$i.html');
    Uri text(int i) =>
        Uri.parse('https://www.aozora.gr.jp/cards/1/files/$i.html');
    await Future.wait([for (var i = 0; i < 3; i++) fetch(card(i), text(i))]);
    // Nothing, from any worker, until the second Aozora asked for is over.
    final after = [for (final (at, _) in sent.skip(1)) at.difference(limited!)];
    expect(after, hasLength(6));
    expect(
      after.every((wait) => wait >= const Duration(milliseconds: 990)),
      isTrue,
      reason: '$after',
    );
  });

  test('a long Retry-After stops Aozora, but kept evidence stays', () async {
    final cache = Directory('${tempDataDirectory().path}/aozora');
    final card = Uri.parse('https://www.aozora.gr.jp/cards/1/card4.html');
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/4.html');
    await AozoraEvidence(cache).through((_, _) async => {'opening_text': 'A'})(
      card,
      text,
    );
    final gate = AozoraGate(interval: Duration.zero);
    var requests = 0;
    final fetch = AozoraEvidence(cache).through(
      aozoraFetcher(gate, (uri) async {
        requests++;
        throw HttpStatusException(503, uri, const Duration(minutes: 5));
      }),
    );
    final other = card.replace(path: '/cards/1/card5.html');
    await expectLater(fetch(other, text), throwsA(isA<HttpStatusException>()));
    expect(gate.stopped, isNotNull);
    await expectLater(fetch(other, text), throwsA(isA<AozoraStopped>()));
    expect(requests, 1);
    expect(await fetch(card, text), {'opening_text': 'A'});
  });

  test('a cut inside a character is dropped before the next append', () async {
    final cache = Directory('${tempDataDirectory().path}/aozora')
      ..createSync(recursive: true);
    final card = Uri.parse('https://www.aozora.gr.jp/cards/1/card4.html');
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/4.html');
    await AozoraEvidence(cache).through((_, _) async => {'opening_text': '春雨'})(
      card,
      text,
    );
    final shard = cache.listSync().whereType<File>().singleWhere(
      (file) => file.lengthSync() > 0,
    );
    final whole = utf8.encode('{"card":"x","xhtml":"y","context":{"o":"メロス"}}');
    // Cut in the middle of a three-byte character.
    shard.writeAsBytesSync(
      whole.sublist(0, whole.length - 8),
      mode: FileMode.append,
    );
    final evidence = AozoraEvidence(cache);
    expect(shard.readAsStringSync().endsWith('\n'), isTrue);
    // Find a second work in the same shard, so the append lands there.
    var other = card;
    for (var i = 0; ; i++) {
      other = card.replace(path: '/cards/1/card9$i.html');
      final key = sha256.convert(utf8.encode('$other\n$text')).toString();
      if (shard.path.endsWith('${key[0]}.jsonl')) break;
    }
    await evidence.through((_, _) async => {'opening_text': '勇者'})(other, text);
    final reread = AozoraEvidence(
      cache,
    ).through((_, _) async => throw StateError('fetched again'));
    expect(await reread(card, text), {'opening_text': '春雨'});
    expect(await reread(other, text), {'opening_text': '勇者'});

    // A complete line that is not valid evidence is refused.
    shard.writeAsStringSync('not json\n', mode: FileMode.append);
    expect(() => AozoraEvidence(cache), throwsFormatException);
  });

  test('a last failed try still holds every worker', () async {
    final gate = AozoraGate(interval: Duration.zero);
    final sent = <DateTime>[];
    final fetch = aozoraFetcher(gate, (uri) async {
      sent.add(DateTime.now());
      if (uri.path.contains('card1')) {
        throw HttpStatusException(500, uri, const Duration(seconds: 1));
      }
      return Uint8List.fromList(utf8.encode('<html></html>'));
    }, retryBase: Duration.zero);
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/1.html');
    await expectLater(
      fetch(Uri.parse('https://www.aozora.gr.jp/cards/1/card1.html'), text),
      throwsA(isA<HttpStatusException>()),
    );
    final failedAt = sent.last;
    // The run waits out the cooldown before it exits, so the next batch's
    // process does not start inside it.
    await gate.cooldown();
    expect(
      DateTime.now().difference(failedAt),
      greaterThanOrEqualTo(const Duration(milliseconds: 990)),
    );
    await fetch(Uri.parse('https://www.aozora.gr.jp/cards/1/card2.html'), text);
    expect(
      sent.last.difference(failedAt),
      greaterThanOrEqualTo(const Duration(milliseconds: 990)),
    );
  });

  test('failures in a row stop live fetches but never kept ones', () async {
    final cache = Directory('${tempDataDirectory().path}/aozora');
    final kept = Uri.parse('https://www.aozora.gr.jp/cards/1/card0.html');
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/1.html');
    await AozoraEvidence(cache).through((_, _) async => {'opening_text': 'A'})(
      kept,
      text,
    );
    final gate = AozoraGate(interval: Duration.zero);
    var requests = 0;
    final fetch = AozoraEvidence(cache).through(
      aozoraFetcher(gate, (uri) async {
        requests++;
        throw HttpStatusException(404, uri, null);
      }),
    );
    for (var i = 1; i <= 10; i++) {
      await expectLater(
        fetch(Uri.parse('https://www.aozora.gr.jp/cards/1/card$i.html'), text),
        throwsA(isA<HttpStatusException>()),
      );
    }
    expect(gate.stopped, isNotNull);
    await expectLater(
      fetch(Uri.parse('https://www.aozora.gr.jp/cards/1/card11.html'), text),
      throwsA(isA<AozoraStopped>()),
    );
    expect(requests, 10);
    expect(await fetch(kept, text), {'opening_text': 'A'});
  });

  test('texts that do not decode count as failed works', () async {
    final gate = AozoraGate(interval: Duration.zero);
    var requests = 0;
    final fetch = aozoraFetcher(gate, (uri) async {
      requests++;
      return uri.path.contains('files')
          ? Uint8List.fromList([0x81])
          : Uint8List.fromList(utf8.encode('<html></html>'));
    });
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/1.html');
    for (var i = 1; i <= 10; i++) {
      await expectLater(
        fetch(Uri.parse('https://www.aozora.gr.jp/cards/1/card$i.html'), text),
        throwsA(isNot(isA<AozoraStopped>())),
      );
    }
    expect(gate.stopped, isNotNull);
    expect(requests, 20);
  });

  test('evidence rows need both URLs and nothing else', () {
    final cache = Directory('${tempDataDirectory().path}/aozora')
      ..createSync(recursive: true);
    for (final row in [
      {'card': '', 'xhtml': '', 'context': {}},
      {'card': 'a', 'xhtml': 'b', 'context': {}, 'extra': 1},
    ]) {
      final card = row['card'] as String, xhtml = row['xhtml'] as String;
      final part = sha256.convert(utf8.encode('$card\n$xhtml')).toString()[0];
      File(
        '${cache.path}/$part.jsonl',
      ).writeAsStringSync('${jsonEncode(row)}\n');
      expect(() => AozoraEvidence(cache), throwsFormatException);
      File('${cache.path}/$part.jsonl').deleteSync();
    }
  });

  test('workers missing the same work share one fetch', () async {
    final cache = Directory('${tempDataDirectory().path}/aozora');
    var fetches = 0;
    final release = Completer<void>();
    final fetch = AozoraEvidence(cache).through((_, _) async {
      fetches++;
      await release.future;
      return {'opening_text': 'A'};
    });
    final card = Uri.parse('https://www.aozora.gr.jp/cards/1/card4.html');
    final text = Uri.parse('https://www.aozora.gr.jp/cards/1/files/4.html');
    final both = Future.wait([fetch(card, text), fetch(card, text)]);
    release.complete();
    await both;
    expect(fetches, 1);
    final lines = [
      for (final file in cache.listSync().whereType<File>())
        ...file.readAsLinesSync(),
    ];
    expect(lines, hasLength(1));
  });

  test(
    'keeps the source of each Aozora work once, even for kept evidence',
    () async {
      final root = tempDataDirectory().path;
      final cache = Directory('$root/evidence');
      final kept = Directory('$root/source');
      final card = Uri.parse(
        'https://www.aozora.gr.jp/cards/000035/card1567.html',
      );
      final text = Uri.parse(
        'https://www.aozora.gr.jp/cards/000035/files/1567_14913.html',
      );
      // Evidence from before sources were kept.
      await AozoraEvidence(
        cache,
      ).through((_, _) async => {'opening_text': 'A'})(card, text);
      var fetches = 0;
      final gate = AozoraGate(interval: Duration.zero);
      final source = AozoraSource(kept);
      final fetch = AozoraEvidence(cache).through(
        aozoraFetcher(gate, (uri) async {
          fetches++;
          return Uint8List.fromList(
            uri == card
                ? utf8.encode(
                    '<table summary="作品データ"><tr><td class="header">分類：</td>'
                    '<td>NDC 913</td></tr></table>',
                  )
                : latin1.encode(
                    '<div class="main_text">A<ruby><rb>B</rb><rp>(</rp>'
                    '<rt>b</rt><rp>)</rp></ruby><br />C</div>'
                    '<div class="bibliographical_information">N</div>',
                  ),
          );
        }, keep: source.add),
        lacksSource: source.lacks,
      );
      // The kept answer stands; the work is fetched once more for its source.
      expect(await fetch(card, text), {'opening_text': 'A'});
      expect(await fetch(card, text), {'opening_text': 'A'});
      expect(fetches, 2);
      source.write();
      final line = jsonDecode(
        File('${kept.path}/567.jsonl').readAsStringSync(),
      );
      expect(line['fields'], [
        {
          'table': '作品データ',
          'rows': [
            ['分類：', 'NDC 913'],
          ],
        },
      ]);
      expect(line['text'], 'AB《b》\nC');
      expect(line['notes'], 'N');

      // A revised text is kept again, replacing the line.
      final revised = text.replace(path: '/cards/000035/files/1567_99999.html');
      expect(AozoraSource(kept).lacks(card, text), isFalse);
      expect(AozoraSource(kept).lacks(card, revised), isTrue);
      final again = AozoraSource(kept)
        ..add({...line, 'xhtml': '$revised'})
        ..write();
      expect(again.lacks(card, revised), isFalse);
      expect(File('${kept.path}/567.jsonl').readAsLinesSync(), hasLength(1));
    },
  );

  test('a Jev reply without an answers object is a failed ask', () {
    for (final body in ['[]', '"answers"', '{"answers": []}', '{}']) {
      expect(() => jevAnswers(body), throwsFormatException, reason: body);
    }
    expect(jevAnswers('{"answers": {"form": 1}}'), {'form': 1});
  });

  test('writes an Aozora card as words', () {
    expect(ndcLabels('NDC K913 914'), ['児童書・日本文学・小説・物語', '日本文学・評論・随筆']);
    expect(ndcLabels('NDC 596'), ['食品・料理']);
    final page = '''
      <tr><td class="header">分類：</td><td>NDC 911</td></tr>
      <tr><td class="header">初出：</td><td>「明星」<br>1901年</td></tr>
      <tr><td class="header">作品について：</td><td>恋の歌&amp;集</td></tr>''';
    expect(
      aozoraCardContext(
        page,
        opening: aozoraOpening(
          '<div class="main_text">春<ruby>雨<rp>(</rp><rt>はるさめ</rt>'
          '<rp>)</rp></ruby>\n だ</div> <div class="bibliographical_information">',
        ),
      ),
      {
        'library_classification': ['日本文学・詩歌'],
        'first_published': '「明星」1901年',
        'about': '恋の歌&集',
        'opening_text': '春雨 だ',
      },
    );
  });
}
