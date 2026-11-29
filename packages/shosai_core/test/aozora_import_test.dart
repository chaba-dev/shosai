import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_core/catalog.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../tool/export_catalog_json.dart';
import '../tool/import_aozora.dart';
import 'support/temp_store.dart';

// The columns of Aozora Bunko's list_person_all_extended_utf8.csv.
const _columns = [
  '作品ID',
  '作品名',
  '作品名読み',
  'ソート用読み',
  '副題',
  '副題読み',
  '原題',
  '初出',
  '分類番号',
  '文字遣い種別',
  '作品著作権フラグ',
  '公開日',
  '最終更新日',
  '図書カードURL',
  '人物ID',
  '姓',
  '名',
  '姓読み',
  '名読み',
  '姓読みソート用',
  '名読みソート用',
  '姓ローマ字',
  '名ローマ字',
  '役割フラグ',
  '生年月日',
  '没年月日',
  '人物著作権フラグ',
  '底本名1',
  '底本出版社名1',
  '底本初版発行年1',
  '入力に使用した版1',
  '校正に使用した版1',
  '底本の親本名1',
  '底本の親本出版社名1',
  '底本の親本初版発行年1',
  '底本名2',
  '底本出版社名2',
  '底本初版発行年2',
  '入力に使用した版2',
  '校正に使用した版2',
  '底本の親本名2',
  '底本の親本出版社名2',
  '底本の親本初版発行年2',
  '入力者',
  '校正者',
  'テキストファイルURL',
  'テキストファイル最終更新日',
  'テキストファイル符号化方式',
  'テキストファイル文字集合',
  'テキストファイル修正回数',
  'XHTML/HTMLファイルURL',
  'XHTML/HTMLファイル最終更新日',
  'XHTML/HTMLファイル符号化方式',
  'XHTML/HTMLファイル文字集合',
  'XHTML/HTMLファイル修正回数',
];

const _people = {
  '000879': {
    '姓': '芥川',
    '名': '竜之介',
    '姓読み': 'あくたがわ',
    '名読み': 'りゅうのすけ',
    '生年月日': '1892-03-01',
    '没年月日': '1927-07-24',
  },
  '000235': {
    '姓': '上田',
    '名': '敏',
    '姓読み': 'うえだ',
    '名読み': 'びん',
    '生年月日': '1874-10-30',
    '没年月日': '1916-07-09',
  },
  '001257': {
    '姓': 'アーヴィング',
    '名': 'ワシントン',
    '姓読み': 'アーヴィング',
    '名読み': 'ワシントン',
    '生年月日': '1783-04-03',
    '没年月日': '1859-11-28',
  },
  '001256': {
    '姓': '吉田',
    '名': '甲子太郎',
    '姓読み': 'よしだ',
    '名読み': 'きねたろう',
    '生年月日': '1894-03-25',
    '没年月日': '1957-01-08',
  },
  '001400': {
    '姓': 'サッフォ',
    '名': '',
    '姓読み': 'サッフォ',
    '名読み': '',
    '生年月日': '紀元前7世紀末',
    '没年月日': '前570',
  },
};

String _row(
  String id,
  String person, {
  required String title,
  String? reading,
  String subtitle = '',
  String orthography = '新字新仮名',
  String role = '著者',
  String ndc = 'NDC 913',
  String copyright = 'なし',
  String released = '1999-01-24',
  String? xhtml,
}) {
  final number = int.parse(id);
  final values = {
    '作品ID': id,
    '作品名': title,
    '作品名読み': reading ?? title,
    '副題': subtitle,
    '副題読み': subtitle,
    '分類番号': ndc,
    '文字遣い種別': orthography,
    '作品著作権フラグ': copyright,
    '公開日': released,
    '図書カードURL': 'https://www.aozora.gr.jp/cards/000000/card$number.html',
    '人物ID': person,
    '役割フラグ': role,
    'XHTML/HTMLファイル符号化方式': 'ShiftJIS',
    'XHTML/HTMLファイルURL':
        xhtml ?? 'https://www.aozora.gr.jp/cards/000000/files/${number}_1.html',
    ..._people[person]!,
    '姓読みソート用': _people[person]!['姓読み']!,
    '名読みソート用': _people[person]!['名読み']!,
  };
  return [for (final c in _columns) '"${values[c] ?? ''}"'].join(',');
}

String _csv(List<String> rows) =>
    '\ufeff${[_columns.join(','), ...rows].join('\r\n')}\r\n';

({Database db, String path}) _catalog() {
  final path = '${tempDataDirectory().path}/catalog.sqlite';
  final db = sqlite3.open(path)..execute(catalogSchema);
  return (db: db, path: path);
}

final _rows = [
  // トロッコ in its modern and older spelling: one work, modern first.
  _row(
    '000169',
    '000879',
    title: 'トロツコ',
    reading: 'とろっこ',
    orthography: '新字旧仮名',
    ndc: 'NDC K913',
  ),
  _row(
    '043016',
    '000879',
    title: 'トロッコ',
    reading: 'とろっこ',
    released: '2004-11-16',
    ndc: 'NDC K913',
  ),
  // 仙人 twice in modern spelling, perhaps different texts, and once in
  // older spelling: three works, not a modern and an older pair.
  _row('000143', '000879', title: '仙人'),
  _row('000144', '000879', title: '仙人'),
  _row('002325', '000879', title: '仙人', orthography: '新字旧仮名'),
  // The same title in different translations stays apart.
  _row('056033', '001257', title: 'クリスマス・イーヴ', ndc: ''),
  _row('056033', '001256', title: 'クリスマス・イーヴ', role: '翻訳者', ndc: ''),
  _row('060232', '001257', title: 'クリスマス・イーヴ', orthography: '旧字旧仮名', ndc: ''),
  _row(
    '060232',
    '000235',
    title: 'クリスマス・イーヴ',
    role: '翻訳者',
    orthography: '旧字旧仮名',
    ndc: '',
  ),
  // 上田敏 is both author and translator, credited in either order.
  _row(
    '002259',
    '000235',
    title: '海潮音',
    orthography: '新字旧仮名',
    ndc: 'NDC 911 188',
  ),
  _row(
    '002259',
    '000235',
    title: '海潮音',
    role: '翻訳者',
    orthography: '新字旧仮名',
    ndc: 'NDC 911 188',
  ),
  _row(
    '051172',
    '000235',
    title: '海潮音',
    role: '翻訳者',
    orthography: '旧字旧仮名',
    ndc: 'NDC 121',
  ),
  _row('051172', '000235', title: '海潮音', orthography: '旧字旧仮名', ndc: 'NDC 121'),
  _row('000500', '001400', title: '詩', subtitle: '断片', ndc: 'NDC 911'),
  // In copyright, or without XHTML on aozora.gr.jp: left out.
  _row('000600', '000879', title: '著作権', copyright: 'あり'),
  _row(
    '000601',
    '000879',
    title: '外部',
    xhtml: 'https://www.example.com/cards/000879/files/601.html',
  ),
  // Only one of these credits 上田敏 as translator too: two works.
  _row('003000', '000235', title: '牧羊神'),
  _row('003000', '000235', title: '牧羊神', role: '翻訳者'),
  _row('003001', '000235', title: '牧羊神', orthography: '旧字旧仮名'),
  // Co-authors are ordered by person ID, whatever the row order.
  _row('004000', '001256', title: '合作'),
  _row('004000', '000879', title: '合作'),
];

void main() {
  test('joins one work in different orthographies; repeats stay apart', () async {
    final (:db, :path) = _catalog();
    final result = await importAozora(db, _csv(_rows));
    expect(result, (works: 11, editions: 13, joined: 2, skipped: 2));
    expect(db.select('PRAGMA foreign_key_check'), isEmpty);

    List<Object?> editions(String book) => [
      for (final row in db.select(
        'SELECT source_edition_id, title, variant_label FROM editions '
        'WHERE book_id = ? ORDER BY display_order',
        [book],
      ))
        row.values,
    ];
    List<String> byline(String book) => [
      for (final row in db.select(
        '''SELECT d.display_name FROM book_authors ba
        JOIN author_details d ON d.author_id = ba.author_id
        WHERE ba.book_id = ? ORDER BY ba.position''',
        [book],
      ))
        row['display_name'] as String,
    ];
    List<String> categories(String book) => [
      for (final row in db.select(
        '''SELECT c.label FROM book_categories bc
        JOIN categories c ON c.id = bc.category_id
        WHERE bc.book_id = ? ORDER BY c.label''',
        [book],
      ))
        row['label'] as String,
    ];

    // The lowest record number names the work; the first edition its title.
    expect(
      db
          .select("SELECT title FROM books WHERE id = 'aozora:000169'")
          .single
          .values,
      ['トロッコ'],
    );
    expect(editions('aozora:000169'), [
      ['043016', 'トロッコ', '新字新仮名'],
      ['000169', 'トロツコ', '新字旧仮名'],
    ]);
    expect(
      db
          .select(
            "SELECT released, released_by FROM book_details "
            "WHERE book_id = 'aozora:000169'",
          )
          .single
          .values,
      ['2004-11-16', 'aozora'],
    );
    expect(categories('aozora:000169'), ['Children & Young Adult Reading']);
    for (final id in ['000143', '000144', '002325']) {
      expect(editions('aozora:$id'), hasLength(1));
    }
    expect(byline('aozora:056033'), ['アーヴィング ワシントン', '吉田甲子太郎']);
    expect(editions('aozora:003000'), hasLength(1));
    expect(editions('aozora:003001'), hasLength(1));
    expect(byline('aozora:004000'), ['芥川竜之介', '吉田甲子太郎']);
    expect(editions('aozora:060232'), hasLength(1));
    expect(editions('aozora:002259').map((e) => (e as List).first), [
      '002259',
      '051172',
    ]);
    expect(byline('aozora:002259'), ['上田敏']);
    expect(categories('aozora:002259'), ['Philosophy & Ethics', 'Poetry']);
    expect(
      db
          .select(
            "SELECT b.title, a.name, a.name_reading, d.birth_year, d.death_year "
            "FROM books b JOIN book_authors ba ON ba.book_id = b.id "
            "JOIN authors a ON a.id = ba.author_id "
            "JOIN author_details d ON d.author_id = a.id "
            "WHERE b.id = 'aozora:000500'",
          )
          .single
          .values,
      ['詩\n断片', 'サッフォ', 'サッフォ', null, -570],
    );
    expect(
      db
          .select("SELECT name FROM authors WHERE id = 'aozora:000879'")
          .single
          .values,
      ['芥川 竜之介'],
    );
    expect(
      db.select(
        "SELECT 1 FROM editions WHERE source_edition_id IN ('000600', '000601')",
      ),
      isEmpty,
    );

    // The export's own checks accept the source.
    db.close();
    final output = '${tempDataDirectory().path}/snapshot';
    exportCatalogJson(path, output);
    expect(
      CatalogManifest.parse(
        File('$output/${CatalogManifest.fileName}').readAsStringSync(),
      ).sourceCounts,
      {'aozora': 13},
    );
  });

  test('the catalog does not depend on the order of the list', () async {
    Future<List<Object?>> rows(List<String> list) async {
      final (:db, path: _) = _catalog();
      addTearDown(db.close);
      await importAozora(db, _csv(list));
      return [
        for (final MapEntry(key: table, :value) in {
          ...catalogTables,
          ...optionalCatalogTables,
        }.entries)
          for (final row in db.select(
            'SELECT * FROM $table ORDER BY ${value.orderBy}',
          ))
            [table, ...row.values],
      ];
    }

    expect(await rows(_rows.reversed.toList()), await rows(_rows));
  });

  test('the list must pass its ZIP CRC check', () {
    // A stored entry; gzip's trailer carries the same CRC-32 as ZIP.
    Uint8List zip(List<int> data, List<int> stored) {
      final crc = GZipCodec().encode(data);
      final name = utf8.encode('list.csv');
      final header = BytesBuilder()
        ..add([0x50, 0x4b, 0x03, 0x04, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        ..add(crc.sublist(crc.length - 8, crc.length - 4))
        ..add(_u32(stored.length))
        ..add(_u32(data.length))
        ..add([name.length, 0, 0, 0])
        ..add(name)
        ..add(stored);
      final central = header.length;
      header
        ..add([0x50, 0x4b, 0x01, 0x02, 20, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        ..add(crc.sublist(crc.length - 8, crc.length - 4))
        ..add(_u32(stored.length))
        ..add(_u32(data.length))
        // Name, extra and comment lengths, disk, attributes, then the
        // local header's offset.
        ..add([name.length, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        ..add([0, 0, 0, 0])
        ..add(name);
      final size = header.length - central;
      return (header
            ..add([0x50, 0x4b, 0x05, 0x06, 0, 0, 0, 0, 1, 0, 1, 0])
            ..add(_u32(size))
            ..add(_u32(central))
            ..add([0, 0]))
          .toBytes();
    }

    final data = utf8.encode('"作品ID"\r\n"000001"\r\n');
    expect(zipEntry(zip(data, data), 'list.csv'), data);
    final changed = [...data]..[data.length - 4] ^= 1;
    expect(
      () => zipEntry(zip(data, changed), 'list.csv'),
      throwsFormatException,
    );
  });

  test('a malformed record fails the whole import', () async {
    final (:db, path: _) = _catalog();
    addTearDown(db.close);
    await expectLater(
      importAozora(
        db,
        _csv([
          _row('000069', '000879', title: '河童'),
          _row('000070', '000879', title: '河童', released: '1999-02-30'),
        ]),
      ),
      throwsFormatException,
    );
    // Rows of one work that disagree on its fields.
    await expectLater(
      importAozora(
        db,
        _csv([
          _row('000069', '000879', title: '河童'),
          _row('000069', '001256', title: '河童', orthography: '新字旧仮名'),
        ]),
      ),
      throwsFormatException,
    );
    expect(db.select('SELECT 1 FROM sources'), isEmpty);
  });
}

List<int> _u32(int value) => [
  value & 0xff,
  value >> 8 & 0xff,
  value >> 16 & 0xff,
  value >> 24 & 0xff,
];
