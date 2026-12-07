import 'dart:convert';
import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

void main() {
  group('bookFileName', () {
    test('preserves Japanese title and author in their own script', () {
      expect(bookFileName(' 海の記録 ', ' 山田花子 ', 'epub'), '海の記録 - 山田花子.epub');
    });

    test('cleans title and author separately before adding a number', () {
      expect(
        bookFileName(' a/b:c? . ', 'd*e', 'epub', number: 2),
        'a b c - d e (2).epub',
      );
    });

    test('escapes a reserved basename before the extension', () {
      expect(bookFileName('CON', null, 'pdf'), '_CON.pdf');
    });

    test('escapes a reserved first component at the 240-byte limit', () {
      // The handed name is 240 bytes before cutting; lose one 'a' before escape.
      final name = bookFileName('CON.${'a' * 232}', null, 'pdf');
      expect(name, '_CON.${'a' * 231}.pdf');
      expect(utf8.encode(name), hasLength(240));
    });

    test('fills a title whose first grapheme alone exceeds the budget', () {
      final cluster = 'x${'\u0301' * 118}'; // 237 bytes in one grapheme.
      expect(bookFileName('${cluster}y', null, 'pdf'), 'Untitled.pdf');
    });

    test('fills an empty cleaned title and omits an empty cleaned author', () {
      expect(bookFileName(' .?/. ', ' \\* ', 'pdf'), 'Untitled.pdf');
    });

    test('changes a handed name only by NFC normalization', () {
      expect(bookFileName('カ\u3099.資料', null, 'pdf'), 'ガ.資料.pdf');
    });

    test(
      'preserves Unicode spaces but collapses ASCII spaces and controls',
      () {
        expect(
          bookFileName('A\u3000\u3000B\t  C', 'D\u00a0E', 'pdf'),
          'A\u3000\u3000B C - D\u00a0E.pdf',
        );
      },
    );

    test('cuts a handed name to 239 bytes including its extension', () {
      final stem = '界' * 78 + 'x'; // 235 bytes before the extension.
      expect(bookFileName(stem, null, 'pdf'), '$stem.pdf');
      final cut = bookFileName('${stem}y', null, 'pdf');
      expect(cut, '$stem.pdf');
      expect(utf8.encode(cut), hasLength(239));
    });

    test('cuts the author to 100 UTF-8 bytes before cutting the title', () {
      const family = '👨‍👩‍👧‍👦'; // 25 bytes in one grapheme.
      expect(
        bookFileName(family * 6, 'é' * 51, 'epub'),
        '${family * 5} - ${'é' * 50}.epub',
      );
    });

    test('drops dots and spaces exposed at a cut', () {
      final stem = 'a' * 233;
      expect(bookFileName('$stem. z', null, 'pdf'), '$stem.pdf');
    });

    test('adds a number after escape at the 255-byte limit', () {
      final stem = 'CON.${'a' * 231}';
      final name = bookFileName(stem, null, 'pdf', number: 100000000000);
      expect(name, '_$stem (100000000000).pdf');
      expect(utf8.encode(name), hasLength(255));
    });

    test('rejects a suffix that would take the escaped name to 256 bytes', () {
      final stem = 'CON.${'a' * 231}';
      expect(
        () => bookFileName(stem, null, 'pdf', number: 1000000000000),
        throwsArgumentError,
      );
      // The same number still fits when the stem needs no escape.
      final unreserved = '界${'a' * 232}';
      expect(
        bookFileName(unreserved, null, 'pdf', number: 1000000000000),
        '$unreserved (1000000000000).pdf',
      );
    });
  });

  group('bookNameKey', () {
    test('decomposes precomposed Japanese kana', () {
      expect(bookNameKey('ガ.epub'), bookNameKey('カ\u3099.epub'));
    });

    test('uses full Unicode case folding', () {
      expect(bookNameKey('STRASSE.EPUB'), bookNameKey('Straße.epub'));
    });

    test('combines canonical equivalence with case folding', () {
      expect(bookNameKey('École.epub'), bookNameKey('E\u0301COLE.epub'));
    });
  });
}
