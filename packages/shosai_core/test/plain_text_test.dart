import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

void main() {
  test(
    'BOM, line endings and Unicode produce literal searchable paragraphs',
    () async {
      final directory = await Directory.systemTemp.createTemp('shosai-text-');
      try {
        final file = File('${directory.path}/Reader fixture.TXT');
        await file.writeAsBytes(
          utf8.encode('\ufeff   東京😀\r\n\tindented\r\n\r\n<b>literal</b>'),
        );
        final book = await readPlainText(file.path);
        final chapter = book.chapters.single;
        expect(book.title, 'Reader fixture');
        expect(book.author, isNull);
        expect(book.resources, isEmpty);
        expect(chapter.canonicalText, '   東京😀\n\tindented\n\n<b>literal</b>');
        expect(chapter.scalarCount, 32);
        final span = chapter.blocks.cast<EpubParagraph>().single.spans.single;
        expect(span.text, '   東京😀\n\tindented\n\n<b>literal</b>');
        expect(span.preserveWhitespace, isTrue);
        expect(span.canonical?.start, 0);
        expect(span.canonical?.end, 32);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'chapter boundaries keep graphemes and scalar locations intact',
    () async {
      final prefix = '界' * 8191;
      for (final (word, scalars) in [('😀尾', 2), ('e\u0301尾', 3)]) {
        final book = await parsePlainText(
          utf8.encode('$prefix$word'),
          path: 'large.txt',
        );
        expect(book.spine, ['text/0', 'text/8191']);
        expect(book.chapters.map((chapter) => chapter.canonicalText), [
          prefix,
          word,
        ]);
        expect(book.chapters.map((chapter) => chapter.scalarCount), [
          8191,
          scalars,
        ]);
      }
    },
  );

  test('rejects invalid UTF-8, excess input and cancelled work', () async {
    Matcher error(CoreErrorKind kind) =>
        isA<CoreException>().having((error) => error.kind, 'kind', kind);

    await expectLater(
      parsePlainText(Uint8List.fromList([0x61, 0xf0, 0x9f]), path: 'bad.txt'),
      throwsA(error(CoreErrorKind.malformed)),
    );
    await expectLater(
      parsePlainText(Uint8List(maxPlainTextBytes + 1), path: 'large.txt'),
      throwsA(error(CoreErrorKind.limitExceeded)),
    );
    await expectLater(
      parsePlainText(utf8.encode('e${'\u0301' * 8192}'), path: 'cluster.txt'),
      throwsA(error(CoreErrorKind.limitExceeded)),
    );
    // The same input would finish with a limit error without cancellation.
    final cancellation = CancellationToken();
    final pending = parsePlainText(
      utf8.encode('e${'\u0301' * (512 * 1024)}'),
      path: 'cancel.txt',
      cancellation: cancellation,
    );
    cancellation.cancel();
    await expectLater(pending, throwsA(error(CoreErrorKind.cancelled)));
  });
}
