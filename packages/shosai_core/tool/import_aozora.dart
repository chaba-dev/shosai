import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'import_gutenberg.dart' show readCsvRows;

const _source = 'aozora';
const _list = 'list_person_all_extended_utf8.csv';

/// Orthographies in the order a work lists its editions: modern spelling first.
const _orthographies = ['新字新仮名', '新字旧仮名', '旧字新仮名', '旧字旧仮名', 'その他'];

/// Credited roles in byline order. Every role is on the byline, as Aozora's
/// cards list them; a translator also finds the work in search.
const _roles = ['著者', '翻訳者', '編者', '校訂者', 'その他'];

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln(
      'Usage: dart run tool/import_aozora.dart <catalog.sqlite> '
      '<list_person_all_extended_utf8.zip>',
    );
    stderr.writeln(
      'Adds Aozora Bunko to a catalog database made by import_gutenberg.dart.',
    );
    exitCode = 64;
    return;
  }
  try {
    final csv = utf8.decode(zipEntry(File(args[1]).readAsBytesSync(), _list));
    final db = sqlite3.open(args[0]);
    try {
      final result = await importAozora(db, csv);
      stdout.writeln(
        'Imported ${result.editions} Aozora Bunko editions as '
        '${result.works} works (${result.joined} joined another orthography); '
        'skipped ${result.skipped} in copyright or without Aozora XHTML.',
      );
    } finally {
      db.close();
    }
  } on Exception catch (error) {
    stderr.writeln('Aozora Bunko import failed: $error');
    exitCode = 1;
  }
}

/// The bytes of one stored or deflated entry in a ZIP archive, checked
/// against the entry's CRC-32.
Uint8List zipEntry(Uint8List zip, String name) {
  final data = ByteData.sublistView(zip);
  int u16(int at) => data.getUint16(at, Endian.little);
  int u32(int at) => data.getUint32(at, Endian.little);
  // The end-of-central-directory record: 22 bytes and a comment of at most
  // 65,535 bytes at the end of the archive.
  var end = zip.length - 22;
  while (end >= 0 &&
      end >= zip.length - 22 - 0xffff &&
      u32(end) != 0x06054b50) {
    end--;
  }
  if (end < 0 || end < zip.length - 22 - 0xffff) {
    throw const FormatException('Not a ZIP archive');
  }
  var at = u32(end + 16);
  for (var i = 0; i < u16(end + 10); i++) {
    if (u32(at) != 0x02014b50) {
      throw const FormatException('Invalid ZIP central directory');
    }
    final length = u16(at + 28);
    if (utf8.decode(zip.sublist(at + 46, at + 46 + length)) == name) {
      final local = u32(at + 42);
      if (u32(local) != 0x04034b50) {
        throw const FormatException('Invalid ZIP entry');
      }
      final start = local + 30 + u16(local + 26) + u16(local + 28);
      final stored = zip.sublist(start, start + u32(at + 20));
      final bytes = switch (u16(at + 10)) {
        0 => stored,
        8 => Uint8List.fromList(ZLibDecoder(raw: true).convert(stored)),
        _ => throw const FormatException('Unsupported ZIP compression'),
      };
      if (bytes.length != u32(at + 24)) {
        throw const FormatException('Truncated ZIP entry');
      }
      if (_crc32(bytes) != u32(at + 16)) {
        throw FormatException('ZIP entry $name fails its CRC check');
      }
      return bytes;
    }
    at += 46 + length + u16(at + 30) + u16(at + 32);
  }
  throw FormatException('ZIP archive has no $name');
}

final _crcTable = [
  for (var n = 0; n < 256; n++)
    [
      for (var k = 0; k < 8; k++) k,
    ].fold(n, (c, _) => c & 1 != 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1),
];

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xff] ^ (crc >>> 8);
  }
  return crc ^ 0xffffffff;
}

typedef _Person = ({
  String heading,
  String display,
  String reading,
  String sort,
  int? born,
  int? died,
});

typedef _Record = ({
  String id,
  String title,
  String key,
  String orthography,
  String card,
  String xhtml,
  String released,
  List<String> categories,
  List<String> credits,
});

/// Adds Aozora Bunko's copyright-free works with XHTML on aozora.gr.jp.
/// Records join one work when their title and subtitle readings and their
/// credited people and roles match and each record has its own orthography;
/// records repeating an orthography may be different texts and stay apart.
Future<({int works, int editions, int joined, int skipped})> importAozora(
  Database db,
  String csv,
) async {
  final rows = await readCsvRows(Stream.value(csv)).toList();
  if (rows.isEmpty) throw const FormatException('Empty Aozora list');
  final header = {for (final (i, name) in rows.first.indexed) name: i};
  final records = <String, _Record>{};
  final people = <String, _Person>{};
  final skipped = <String>{};
  final fields = <String, String>{};
  for (final row in rows.skip(1)) {
    if (row.length != header.length) {
      throw const FormatException('Invalid Aozora row');
    }
    String field(String name) {
      final index = header[name];
      if (index == null) throw FormatException('Aozora list lacks $name');
      return row[index].trim();
    }

    final id = field('作品ID');
    final person = field('人物ID');
    final role = field('役割フラグ');
    final card = field('図書カードURL');
    final released = field('公開日');
    if (!_id.hasMatch(id) ||
        !_id.hasMatch(person) ||
        !_roles.contains(role) ||
        !_orthographies.contains(field('文字遣い種別')) ||
        !card.startsWith('https://www.aozora.gr.jp/cards/') ||
        DateTime.tryParse(released)?.toIso8601String().substring(0, 10) !=
            released ||
        field('作品名').isEmpty ||
        field('作品名読み').isEmpty) {
      throw FormatException('Invalid Aozora record $id');
    }
    final xhtml = field('XHTML/HTMLファイルURL');
    // A work has one row per credited person; they repeat its fields.
    final work = _workFields.map(field).join('\u0000');
    if ((fields[id] ??= work) != work) {
      throw FormatException('Inconsistent Aozora record $id');
    }
    if (field('作品著作権フラグ') != 'なし' || !_xhtml.hasMatch(xhtml)) {
      skipped.add(id);
      continue;
    }
    final record = records[id] ??= (
      id: id,
      title: [field('作品名'), if (field('副題').isNotEmpty) field('副題')].join('\n'),
      key: '${field('作品名読み')}\n${field('副題読み')}',
      orthography: field('文字遣い種別'),
      card: card,
      xhtml: xhtml,
      released: released,
      categories: [
        for (final ndc in field('分類番号').split(' ').skip(1)) ?_category(ndc),
      ],
      credits: [],
    );
    // Every role counts toward joining, such as both roles of an anthology's
    // author and translator; the byline names each person once.
    if (!record.credits.contains('$role:$person')) {
      record.credits.add('$role:$person');
    }
    final surname = field('姓');
    final given = field('名');
    if (surname.isEmpty) throw FormatException('Invalid Aozora person $person');
    // Aozora writes names surname first. Japanese names read the same way
    // without the space; the order of a foreign name is not known, so it
    // stays as Aozora gives it (アーヴィング ワシントン).
    final foreign = _katakana.hasMatch(surname);
    final reading = '${field('姓読み')}${field('名読み')}';
    final sort = '${field('姓読みソート用')}${field('名読みソート用')}';
    people[person] ??= (
      heading: given.isEmpty ? surname : '$surname $given',
      display: given.isEmpty
          ? surname
          : foreign
          ? '$surname $given'
          : '$surname$given',
      reading: reading,
      sort: sort.isEmpty ? reading : sort,
      born: _year(field('生年月日')),
      died: _year(field('没年月日')),
    );
  }
  // Byline order: by role, then by person ID, so it never depends on the
  // order of the list's rows.
  for (final record in records.values) {
    record.credits.sort((a, b) {
      final [roleA, personA] = a.split(':');
      final [roleB, personB] = b.split(':');
      final byRole = _roles.indexOf(roleA).compareTo(_roles.indexOf(roleB));
      return byRole != 0 ? byRole : personA.compareTo(personB);
    });
  }
  final groups = <String, List<_Record>>{};
  for (final record in records.values) {
    final credits = [...record.credits]..sort();
    (groups['${record.key}\n${credits.join(',')}'] ??= []).add(record);
  }
  final works = <List<_Record>>[];
  for (final group in groups.values) {
    if (group.length > 1 &&
        group.map((r) => r.orthography).toSet().length == group.length) {
      works.add(
        group..sort(
          (a, b) => _orthographies
              .indexOf(a.orthography)
              .compareTo(_orthographies.indexOf(b.orthography)),
        ),
      );
    } else {
      works.addAll([
        for (final record in group) [record],
      ]);
    }
  }
  String workId(List<_Record> editions) =>
      '$_source:${editions.map((r) => r.id).reduce((a, b) => a.compareTo(b) < 0 ? a : b)}';
  works.sort((a, b) => workId(a).compareTo(workId(b)));

  final statements = <String, PreparedStatement>{};
  void write(String sql, List<Object?> values) =>
      statements.putIfAbsent(sql, () => db.prepare(sql)).execute(values);
  var joined = 0;
  db.execute('BEGIN');
  try {
    write(
      'INSERT INTO sources (id, name, website, catalog_credit) '
      'VALUES (?, ?, ?, ?)',
      [
        _source,
        '青空文庫',
        'https://www.aozora.gr.jp/',
        'Catalog metadata adapted from 青空文庫 (https://www.aozora.gr.jp/), '
            'CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).',
      ],
    );
    // People credited only on skipped works are left out.
    final credited = {
      for (final record in records.values)
        for (final credit in record.credits) credit.split(':').last,
    };
    for (final MapEntry(key: id, value: person) in people.entries) {
      if (!credited.contains(id)) continue;
      write(
        'INSERT INTO authors (id, name, sort_name, name_reading) '
        'VALUES (?, ?, ?, ?)',
        ['$_source:$id', person.heading, person.sort, person.reading],
      );
      write('INSERT INTO author_details VALUES (?, ?, ?, ?)', [
        '$_source:$id',
        person.display,
        person.born,
        person.died,
      ]);
    }
    for (final editions in works) {
      final work = workId(editions);
      final first = editions.first;
      joined += editions.length - 1;
      write('INSERT INTO books (id, title) VALUES (?, ?)', [work, first.title]);
      final byline = {
        for (final credit in first.credits) credit.split(':').last,
      };
      for (final (position, person) in byline.indexed) {
        write('INSERT INTO book_authors VALUES (?, ?, ?)', [
          work,
          '$_source:$person',
          position,
        ]);
      }
      for (final (order, edition) in editions.indexed) {
        write(
          '''
          INSERT INTO editions (
            source_id, source_edition_id, book_id, title, variant_label,
            display_order, language, source_url, rights_line, acquisition_url,
            acquisition_format, size_bytes, cover_url
          ) VALUES (?, ?, ?, ?, ?, ?, 'ja', ?, ?, ?, 'xhtml', NULL, NULL)
          ''',
          [
            _source,
            edition.id,
            work,
            edition.title,
            edition.orthography,
            order,
            edition.card,
            'Public domain in Japan.',
            edition.xhtml,
          ],
        );
        for (final category in edition.categories) {
          write(
            'INSERT INTO categories VALUES (?, ?) ON CONFLICT (id) DO NOTHING',
            ['gutenberg:$category', category],
          );
          write(
            'INSERT INTO book_categories VALUES (?, ?) ON CONFLICT DO NOTHING',
            [work, 'gutenberg:$category'],
          );
        }
      }
      write(
        'INSERT INTO book_details (book_id, released, released_by) '
        'VALUES (?, ?, ?)',
        [work, first.released, _source],
      );
    }
    db.execute('COMMIT');
  } on Object {
    db.execute('ROLLBACK');
    rethrow;
  } finally {
    for (final statement in statements.values) {
      statement.close();
    }
  }
  return (
    works: works.length,
    editions: records.length,
    joined: joined,
    skipped: skipped.length,
  );
}

const _workFields = [
  '作品名',
  '作品名読み',
  '副題',
  '副題読み',
  '分類番号',
  '文字遣い種別',
  '作品著作権フラグ',
  '公開日',
  '図書カードURL',
  'XHTML/HTMLファイルURL',
];

final _id = RegExp(r'^[0-9]{6}$');
final _xhtml = RegExp(
  r'^https://www\.aozora\.gr\.jp/cards/[0-9]+/files/[^/]+\.html$',
);
final _katakana = RegExp(r'^[\u30a0-\u30ff・＝]+$');
final _born = RegExp(r'^(紀元前|前)?([0-9]{1,4})(?:-|$)');

/// The year of an Aozora life date such as `1892-03-01`, `1892` or `前427`;
/// null for centuries such as `紀元前7世紀末` and partial years such as `192X`.
int? _year(String date) {
  final match = _born.firstMatch(date);
  if (match == null) return null;
  final year = int.parse(match.group(2)!);
  return match.group(1) == null ? year : -year;
}

/// The Browse category for an NDC class, shared with the other sources.
/// Children's classes carry a `K` prefix.
String? _category(String ndc) {
  if (ndc.startsWith('K')) return 'Children & Young Adult Reading';
  return switch (int.tryParse(ndc)) {
    911 => 'Poetry',
    912 => 'Plays/Films/Dramas',
    913 => 'Novels',
    914 || 915 => 'Essays, Letters & Speeches',
    289 => 'Biographies',
    final n? when n >= 100 && n < 200 => 'Philosophy & Ethics',
    _ => null,
  };
}
