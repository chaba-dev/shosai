import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

void main() {
  test('uses a real H1 and leaves missing titles to the library', () async {
    final folder = await Directory.systemTemp.createTemp('shosai-md-');
    addTearDown(() => folder.delete(recursive: true));
    final stage = File('${folder.path}/stage-87');
    const inspector = MarkdownInspector();
    await stage.writeAsString('## Section only\n\nBody');
    expect((await inspector.inspect(stage.path)).title, isNull);
    await stage.writeAsString('# Untitled\n\nBody');
    expect((await inspector.inspect(stage.path)).title, 'Untitled');
  });

  test(
    'maps CommonMark blocks and resolves a link to the second chapter',
    () async {
      final source = utf8.encode('''# Fixture heading

An *emphasized* and **strong** span with [a jump](#次) and `two  spaces`.

> Quoted words.

3. Third
4. Fourth

---

```text
  line <literal>
```

## 次

Cross-chapter target.
''');
      final book = await parseMarkdown(source, path: 'different-file.md');
      expect(book.title, 'Fixture heading');
      expect(book.chapters.map((chapter) => chapter.title), [
        'Fixture heading',
        '次',
      ]);
      final chapter = book.chapters.first;
      final blocks = chapter.blocks;
      expect(blocks.map((block) => block.runtimeType), [
        EpubHeading,
        EpubParagraph,
        EpubBlockQuote,
        EpubOrderedList,
        EpubHorizontalRule,
        EpubCodeBlock,
      ]);
      expect((blocks[3] as EpubOrderedList).start, 3);
      expect((blocks[5] as EpubCodeBlock).code, '  line <literal>\n');
      final spans = (blocks[1] as EpubParagraph).spans;
      expect(spans.singleWhere((span) => span.italic).text, 'emphasized');
      expect(spans.singleWhere((span) => span.bold).text, 'strong');
      expect(spans.singleWhere((span) => span.monospace).text, 'two  spaces');
      final href = spans.singleWhere((span) => span.text == 'a jump').link!;
      final destination = resolveBookLink(
        book: book,
        fromResource: chapter.resource,
        href: href,
      );
      expect(destination?.point.spine, 1);
      expect(destination?.point.scalar, 0);
      expect(book.toc.last.title, '次');
      expect(book.toc.last.fragment, '次');
      expect(chapter.canonicalText, contains('  line <literal>'));
    },
  );

  test(
    'keeps HTML and image labels inert and strips external destinations',
    () async {
      final book = await parseMarkdown(
        utf8.encode('''<script>ignored as markup</script>

![sibling](cover.png) ![traversal](../cover.png) ![remote](https://example.invalid/cover.png)

![Alice's "Map" <2>](cover.png) `&lt;code&gt;`

![North  ${'\n'}[South](#somewhere)](map.png)

[label](https://example.invalid/) [missing heading](#missing)
'''),
        path: 'Fallback.markdown',
      );
      expect(book.title, 'Fallback');
      expect(book.resources, isEmpty);
      final chapter = book.chapters.single;
      expect(
        chapter.canonicalText,
        contains('<script>ignored as markup</script>'),
      );
      expect(chapter.canonicalText, contains('sibling traversal remote'));
      expect(
        chapter.canonicalText,
        contains('Alice\'s "Map" <2> &lt;code&gt;'),
      );
      expect(chapter.canonicalText, contains('label missing heading'));
      expect(chapter.canonicalText, contains('North South'));
      expect(chapter.blocks.whereType<EpubImage>(), isEmpty);
      expect(
        chapter.blocks
            .cast<EpubParagraph>()
            .expand((p) => p.spans)
            .map((span) => span.link),
        everyElement(isNull),
      );
    },
  );

  test(
    'nested list blocks keep their boundaries, markers and headings',
    () async {
      final book = await parseMarkdown(
        utf8.encode('''
[Go](#किताब)

4. Check

   ```
   result
   ```

   7. Nested
   8. Next

5. Finish

> # किताब
'''),
        path: 'fixture.md',
      );
      expect(book.title, 'किताब');
      final chapter = book.chapters.single;
      expect(
        chapter.canonicalText,
        matches(RegExp(r'Check\n+result\n+Nested\nNext\n+Finish')),
      );
      final list = chapter.blocks.whereType<EpubFigure>().single;
      expect(
        list.children.whereType<EpubOrderedList>().map((block) => block.start),
        [4, 5],
      );
      final nested = list.children.whereType<EpubBlockQuote>().single;
      expect(nested.children.whereType<EpubOrderedList>().single.start, 7);
      expect(
        nested.children.whereType<EpubCodeBlock>().single.code,
        'result\n',
      );
      final heading =
          chapter.blocks.whereType<EpubBlockQuote>().single.children.single
              as EpubHeading;
      expect(heading.nodeStyle?.fontSizeMultiplier, 2);
      expect(heading.spans.single.bold, isTrue);
      final href = (chapter.blocks.first as EpubParagraph).spans.single.link!;
      expect(book.toc.single.fragment, 'किताब');
      expect(
        resolveBookLink(
          book: book,
          fromResource: chapter.resource,
          href: href,
        )?.point.scalar,
        heading.canonical?.start,
      );
    },
  );

  test(
    'tight list groups inline runs after headings and fenced blocks',
    () async {
      final book = await parseMarkdown(
        utf8.encode('''
- # Chapter
  See *the* map.
  ```
  result
  ```
  Take **this** route.
'''),
        path: 'fixture.md',
      );
      final chapter = book.chapters.single;
      expect(
        chapter.canonicalText,
        matches(
          RegExp(r'Chapter\n+See the map\.\n+result\n+Take this route\.'),
        ),
      );
      final item = (chapter.blocks.single as EpubFigure).children
          .whereType<EpubBlockQuote>()
          .single;
      final paragraphs = item.children.whereType<EpubParagraph>().toList();
      expect(paragraphs, hasLength(2));
      expect(
        paragraphs[0].spans.singleWhere((span) => span.italic).text,
        'the',
      );
      expect(paragraphs[1].spans.singleWhere((span) => span.bold).text, 'this');
    },
  );

  test(
    'publishes only anchors that resolve and refuses image-only empty text',
    () async {
      final limit = 'x' * 1024;
      final book = await parseMarkdown(
        utf8.encode('# $limit\n\n# $limit'),
        path: 'fixture.md',
      );
      expect(book.toc.map((entry) => entry.fragment), [limit]);
      expect(book.chapters.first.anchors, {limit: 0});
      expect(book.chapters.last.anchors, isEmpty);
      await expectLater(
        parseMarkdown(utf8.encode('![](cover.png)'), path: 'empty.md'),
        throwsA(
          isA<CoreException>().having(
            (error) => error.kind,
            'kind',
            CoreErrorKind.malformed,
          ),
        ),
      );
      final rule = await parseMarkdown(utf8.encode('---'), path: 'rule.md');
      expect(rule.chapters.single.blocks.single, isA<EpubHorizontalRule>());
    },
  );

  test(
    'rejects a chapter that exceeds its layout budget below the byte limit',
    () async {
      for (final bytes in [
        utf8.encode('x' * (64 * 1024 + 1)),
        Uint8List(maxMarkdownBytes + 1),
      ]) {
        await expectLater(
          parseMarkdown(bytes, path: 'large.md'),
          throwsA(
            isA<CoreException>().having(
              (error) => error.kind,
              'kind',
              CoreErrorKind.limitExceeded,
            ),
          ),
        );
      }
    },
  );
}
