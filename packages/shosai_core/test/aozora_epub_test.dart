import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:shosai_core/catalog.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_core/src/catalog/aozora_epub.dart' show decodeCp932;
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

// Aozora Bunko's トロッコ by 芥川龍之介 (work 43016), public domain, as
// published at the URL below on 2026-11-29: Shift_JIS XHTML with ruby, one
// gaiji used twice (once as a ruby base) and the colophon.
final _xhtml = File('test/fixtures/aozora_43016.html').readAsBytesSync();
final _url = Uri.parse(
  'https://www.aozora.gr.jp/cards/000879/files/43016_16836.html',
);
const _png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3];

/// Shift_JIS bytes for [text], writing each non-ASCII character as a
/// character reference, which every XHTML page may use.
List<int> _sjis(String text) => [
  for (final rune in text.runes)
    ...(rune < 0x80 ? [rune] : '&#x${rune.toRadixString(16)};'.codeUnits),
];

List<int> _page(String body) => _sjis(
  '<?xml version="1.0" encoding="Shift_JIS"?>'
  '<html xmlns="http://www.w3.org/1999/xhtml"><body>$body</body></html>',
);

Future<Uint8List> _convert(
  List<int> xhtml, {
  String title = 'トロッコ',
  Map<Uri, List<int>> images = const {},
}) => aozoraEpub(
  xhtml,
  _url,
  identifier: 'https://www.aozora.gr.jp/cards/000879/card43016.html',
  title: title,
  authors: ['芥川竜之介'],
  images: images,
);

Map<String, List<int>> _files(List<int> epub) => {
  for (final file in ZipDecoder().decodeBytes(epub)) file.name: file.content,
};

void main() {
  test('Shift_JIS decodes as CP932, refusing invalid sequences', () {
    expect(
      decodeCp932([
        ...'a\\~'.codeUnits,
        0xb1, // halfwidth ｱ
        0x82, 0xa0, // あ
        0x93, 0xfa, // 日
        0x87, 0x40, // ① (NEC)
        0xfa, 0x40, // ⅰ (IBM)
        0x81, 0x5f, // ＼
        0x80, 0xa0, 0xfd, 0xfe, 0xff, // Microsoft's single bytes
      ]),
      'a\\~ｱあ日①ⅰ＼\u0080\uf8f0\uf8f1\uf8f2\uf8f3',
    );
    for (final invalid in [
      [0x81, 0x7f],
      [0x81, 0x3f],
      [0x82],
      [0x85, 0x40],
    ]) {
      expect(() => decodeCp932(invalid), throwsFormatException);
    }
  });

  test('converts a work into a vertical EPUB the reader opens', () async {
    // Its only image is a gaiji, which reads as its character.
    expect(await aozoraImages(_xhtml, _url), isEmpty);
    final epub = await _convert(_xhtml);
    // The same file always packs to the same bytes.
    expect(await _convert(_xhtml), epub);

    final book = openEpubBytes(epub);
    expect(book.pageProgression, EpubDirection.rtl);
    final chapter = book.chapters.single;
    expect(chapter.writingMode, EpubWritingMode.verticalRl);
    final text = chapter.canonicalText;
    // One line of Aozora's text reads as one paragraph, ruby and all.
    expect(text, contains('\n　小田原熱海間に、軽便鉄道敷設の工事が始まったのは、'));
    // The gaiji 第3水準1-14-75, in a sentence and as a ruby base.
    expect(text, contains('石油の匀がしみついていた。'));
    expect(text, contains('蜜柑畑の匀を煽りながら'));
    // Aozora indents with U+3000, which is text.
    expect(text, contains('\n　'));
    // The colophon Aozora asks copies to keep, a line to a paragraph.
    expect(text, contains('\n底本：「蜘蛛の糸・杜子春」新潮文庫、新潮社\n'));
    expect(text, contains('\n　　　1968（昭和43）年11月15日発行\n'));
    expect(text, contains('入力：蒋龍'));
    // The page's notes on Aozora's notation are not part of the book.
    expect(text, isNot(contains('XHTML1.1')));

    final files = _files(epub);
    expect(files.keys.first, 'mimetype');
    expect(files.keys.where((name) => name.contains('images/')), isEmpty);
    final page = utf8.decode(files['OEBPS/text.xhtml']!);
    expect(page, isNot(contains('<script')));
    // The file opens with its own title, so none is added.
    expect('class="title"'.allMatches(page), hasLength(1));
    final opf = utf8.decode(files['OEBPS/package.opf']!);
    expect(opf, contains('<dc:title>トロッコ</dc:title>'));
    expect(opf, contains('<dc:creator>芥川竜之介</dc:creator>'));
    // The colophon's 2004年10月31日作成 dates the package.
    expect(opf, contains('2004-10-31T00:00:00Z'));

    // Other apps show a vertical cover drawn from the catalog's title and
    // authors. Shōsai cannot decode SVG, so its shelf draws its own.
    final inspection = inspectEpubBytes(epub);
    expect(inspection.coverMediaType, 'image/svg+xml');
    final cover = utf8.decode(inspection.cover!);
    expect(cover, contains('writing-mode="tb-rl"'));
    expect(cover, contains('>トロッコ</text>'));
    expect(cover, contains('>芥川竜之介</text>'));
    expect(coverThumbnail(inspection.cover!), isNull);
  });

  test('a page gives the same bytes under one conversion version', () async {
    // A book is known by its content hash, so these bytes are pinned to the
    // version: a change to either digest must change the version with it.
    final illustrated = _page(
      '<div class="main_text">Torokko<br />'
      '<img src="fig1.png" alt="A trolley" class="illustration" /></div>',
    );
    final [plain, pictured] = [
      for (final epub in [
        await _convert(_xhtml),
        await _convert(illustrated, images: {_url.resolve('fig1.png'): _png}),
      ])
        sha256.convert(epub).toString(),
    ];
    expect(
      (aozoraXhtmlConversion, plain, pictured),
      (
        'aozora-xhtml-v2',
        '1898ea8ef40c6cc895b5f2da3b63abd3262793ec57398e5025c267c23c2583d3',
        'e990ef748a1551ad379243c7e43730d8437d6fe3ff068c9662d11407a8b57b7f',
      ),
    );
  });

  test('a vertical cover fits any title and authors in its box', () {
    // A short title stands in one column at the largest size.
    final short = VerticalCover('門', ['著者']);
    expect(short.titleSize, 96.0);
    expect(short.titleColumns, ['門']);
    // 200 characters cannot fit even at 28: 8 columns of 20 (630 units over
    // 28 plus 3 of tracking each), the last ending in an ellipsis. Three
    // authors keep two, and a long one stops at 10 characters.
    final long = VerticalCover('あ' * 199 + '𠀋', ['い' * 15, 'う', 'え']);
    expect(long.titleSize, 28.0);
    expect(long.titleColumns, hasLength(8));
    expect(long.titleColumns.every((c) => c.runes.length == 20), isTrue);
    expect(long.titleColumns.last, endsWith('あ…'));
    expect(long.authors, ['${'い' * 9}…', 'う']);
    // A combining dakuten stays with its kana at a column break: 21
    // characters set at 76 in columns of 7 (630 over 76 plus 9), the seventh
    // being か and its mark.
    final marked = VerticalCover('${'あ' * 6}\u304b\u3099${'い' * 14}', []);
    expect(marked.titleSize, 76.0);
    expect(marked.titleColumns.first, '${'あ' * 6}\u304b\u3099');
    // The leftmost title column stays clear of the authors.
    expect(
      long.titleX(7) - long.titleSize / 2,
      greaterThan(long.authorX(0) + VerticalCover.authorSize / 2),
    );
  });

  test('lines, illustrations and gaiji read as Aozora shows them', () async {
    final xhtml = _page(
      '<div class="main_text">'
      '　<em class="sesame_dot" id="e">north<br />south</em>ward<br />\r\n'
      '<img src="fig1.png" alt="A map" class="illustration" />'
      '<span class="caption">（Map）</span><br />\r\n'
      '<br />\r\n'
      '<img class="gaiji" src="../../../gaiji/1-14/1-14-75.png" '
      'alt="※(「均のつくり」、第3水準1-14-75)" />'
      '<img class="gaiji" src="../../../gaiji/2-01/2-01-01.png" '
      'alt="※(「丿／一」、第4水準2-1-1)" />'
      '<img class="gaiji" src="../../../gaiji/1-02/1-02-22.png" '
      'alt="※(二の字点、1-2-22)" />'
      '<img class="gaiji" src="../../../gaiji/others/x.png" '
      'alt="「月＋侯」、U+26788" />'
      '<img class="gaiji" src="../../../gaiji/1-09/1-09-81.png" '
      'alt="※(ダイエレシス付きU小文字)" />'
      '<img class="gaiji" src="../../../gaiji/others/y.png" '
      'alt="※(ダイエレシス付きU小文字)" />'
      '</div>',
    );
    final map = _url.resolve('fig1.png');
    expect(await aozoraImages(xhtml, _url), [map]);
    final epub = await _convert(xhtml, images: {map: _png});
    expect(_files(epub)['OEBPS/images/0.png'], _png);

    final blocks = openEpubBytes(epub).chapters.single.blocks;
    String spans(EpubContentNode node) =>
        (node as EpubParagraph).spans.map((span) => span.text).join();
    // The title from the catalog, then the text.
    expect(blocks.whereType<EpubHeading>(), isNotEmpty);
    final body = blocks.skipWhile((b) => b is EpubHeading).toList();
    expect(spans(body[0]), '　north');
    expect(spans(body[1]), 'southward');
    // The emphasis reopens on the second line.
    expect(
      (body[1] as EpubParagraph).spans.first.emphasis,
      (body[0] as EpubParagraph).spans.last.emphasis,
    );
    expect(body[2], isA<EpubImage>());
    expect((body[2] as EpubImage).alt, 'A map');
    expect(spans(body[3]), '（Map）');
    expect(spans(body[4]), '匀𠂉〻𦞈ü※(ダイエレシス付きU小文字)');
    expect(body, hasLength(5));
    // The split element keeps its id once.
    final page = utf8.decode(_files(epub)['OEBPS/text.xhtml']!);
    expect('id="e"'.allMatches(page), hasLength(1));
  });

  test('a paragraph splits at its lines and illustrations', () async {
    final xhtml = _page(
      '<div class="main_text"><p class="jisage" id="q">'
      'north<br/>south<img src="fig1.png" alt="A map" class="illustration"/>'
      'end</p></div>',
    );
    final map = _url.resolve('fig1.png');
    expect(await aozoraImages(xhtml, _url), [map]);
    final epub = await _convert(xhtml, images: {map: _png});
    final body = openEpubBytes(
      epub,
    ).chapters.single.blocks.skipWhile((b) => b is EpubHeading).toList();
    expect(body.map((b) => b.runtimeType), [
      EpubParagraph,
      EpubParagraph,
      EpubImage,
      EpubParagraph,
    ]);
    expect(
      [
        for (final b in body.whereType<EpubParagraph>())
          b.spans.map((span) => span.text).join(),
      ],
      ['north', 'south', 'end'],
    );
    final page = utf8.decode(_files(epub)['OEBPS/text.xhtml']!);
    expect('<p class="jisage"'.allMatches(page), hasLength(3));
    expect('id="q"'.allMatches(page), hasLength(1));
    expect(page, isNot(contains('<p><p')));
  });

  test(
    'CDATA is text, and links reach a paragraph however it starts',
    () async {
      final xhtml = _page(
        '<div class="main_text"><a href="#map">See the map</a><br/>'
        'before<br/><![CDATA[the middle stanza]]><br/>after<br/>'
        '<![CDATA[Write &nbsp; here.]]><br/>'
        '<p id="map"><img src="fig1.png" alt="A map" class="illustration"/></p>'
        '<p id="mixed"><img src="fig1.png" alt="Again" class="illustration"/>'
        'and text</p>'
        '<p id="own"><img id="fig" src="fig1.png" alt="Once more" '
        'class="illustration"/></p>'
        '<p id="empty"></p>end</div>',
      );
      final chapter = openEpubBytes(
        await _convert(xhtml, images: {_url.resolve('fig1.png'): _png}),
      ).chapters.single;
      expect(
        chapter.canonicalText,
        contains('before\nthe middle stanza\nafter\nWrite &nbsp; here.'),
      );
      // Each id resolves where its paragraph's first block starts.
      final body = chapter.blocks.skipWhile((b) => b is EpubHeading).toList();
      final images = body.whereType<EpubImage>().toList();
      expect(images.map((i) => i.alt), ['A map', 'Again', 'Once more']);
      expect(images[0].anchorIds, contains('map'));
      expect(images[1].anchorIds, contains('mixed'));
      expect(images[2].anchorIds, containsAll(['own', 'fig']));
      expect(
        chapter.anchors.keys,
        containsAll(['map', 'mixed', 'own', 'empty']),
      );
    },
  );

  test('a gaiji reads as the first code that names a character', () async {
    Future<String> read(String alt, String src) async {
      final epub = await _convert(
        _page(
          '<div><img class="gaiji" src="../../../gaiji/$src" alt="$alt"/></div>',
        ),
      );
      final blocks = openEpubBytes(epub).chapters.single.blocks;
      return (blocks.last as EpubParagraph).spans.map((s) => s.text).join();
    }

    // JIS X 0213 in the alt text comes before its code point.
    expect(await read('U+0041、第3水準1-14-75', 'others/a.png'), '匀');
    // An unassigned cell gives way to the next code, then the file name.
    expect(await read('※(2-02-01、U+26788)', 'others/a.png'), '𦞈');
    expect(await read('※(2-02-01)', '1-14/1-14-75.png'), '匀');
    expect(await read('※(2-02-01)', 'others/a.png'), '※(2-02-01)');
  });

  test('a work without its own heading gets one from the catalog', () async {
    final epub = await _convert(
      _page('<div class="main_text">a&nbsp;b</div>'),
      title: 'Kappa\nA subtitle',
    );
    final page = utf8.decode(_files(epub)['OEBPS/text.xhtml']!);
    expect(
      page,
      contains(
        '<div class="metadata"><h1 class="title">Kappa</h1>'
        '<h2 class="subtitle">A subtitle</h2>'
        '<h2 class="author">芥川竜之介</h2></div>',
      ),
    );
    expect(page, contains('a\u00a0b'));
  });

  test('every illustration must come from Aozora and be supplied', () async {
    final figure = _page('<div><img src="fig1.png" alt=""/></div>');
    await expectLater(_convert(figure), throwsFormatException);
    for (final src in [
      'https://example.com/a.png',
      'http://www.aozora.gr.jp/a.png',
      'https://www.aozora.gr.jp:8443/a.png',
      'https://user@www.aozora.gr.jp/a.png',
      '../a.svg',
    ]) {
      await expectLater(
        aozoraImages(_page('<img src="$src" alt=""/>'), _url),
        throwsFormatException,
        reason: src,
      );
    }
  });

  test('oversized and overly complex pages are refused', () async {
    final limit = throwsA(
      isA<CoreException>().having(
        (e) => e.kind,
        'kind',
        CoreErrorKind.limitExceeded,
      ),
    );
    await expectLater(
      aozoraImages(List.filled(maxAozoraPageBytes + 1, 0x20), _url),
      limit,
    );
    await expectLater(
      aozoraImages(_page('<div>' * 40 + '</div>' * 40), _url),
      limit,
    );
    // Only real elements count: not tags in comments, CDATA or attributes.
    expect(
      await aozoraImages(
        _page(
          '<!--${'<div>' * 40}--><![CDATA[${'<div>' * 40}]]>'
          '<span title="${'<div>' * 40}">a</span>',
        ),
        _url,
      ),
      isEmpty,
    );
    // Lines reopen the markup around them, attribute names and all, so a
    // page within the input limits can still convert to more than the
    // reader opens.
    await expectLater(
      _convert(_page('<span ${'x' * 2000}="">${'a<br/>' * 20000}</span>')),
      limit,
    );
    // Counted as written: XML writes U+0080 as `&#x80;`, six bytes.
    await expectLater(
      _convert(
        _page('<span title="${'\u0080' * 1000}">${'a<br/>' * 6000}</span>'),
      ),
      limit,
    );
    await expectLater(
      aozoraImages(
        _page(
          [
            for (var i = 0; i <= maxAozoraImages; i++)
              '<img src="f$i.png" alt=""/>',
          ].join(),
        ),
        _url,
      ),
      limit,
    );
    final big = _url.resolve('fig1.png');
    await expectLater(
      _convert(
        _page('<div><img src="fig1.png" alt=""/></div>'),
        images: {big: Uint8List(maxAozoraImageBytes + 1)},
      ),
      limit,
    );
  });
}
