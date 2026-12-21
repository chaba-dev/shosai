import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' show decodePng;
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

void main() {
  Future<Fb2Book> parse(String xml) =>
      parseFb2(utf8.encode(xml), path: 'fixture.fb2');

  test('inspects a staged FB2 without using its temporary name', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-fb2-');
    addTearDown(() => directory.delete(recursive: true));
    final stage = File('${directory.path}/stage-87');
    const inspector = Fb2Inspector();
    await stage.writeAsString('''
<FictionBook xmlns:ref="http://www.w3.org/1999/xlink">
  <description><title-info>
    <book-title>Embedded &amp; distinct</book-title>
    <author><nickname>Writer</nickname></author>
    <coverpage><image ref:href="#cover"/></coverpage>
  </title-info></description>
  <body><p>Text</p></body>
  <binary id="cover" content-type="image/png">$_png</binary>
</FictionBook>''');
    final metadata = await inspector.inspect(stage.path);
    expect(
      (metadata.title, metadata.author),
      ('Embedded & distinct', 'Writer'),
    );
    final cover = decodePng(metadata.cover!);
    expect((cover?.width, cover?.height), (1, 1));

    await stage.writeAsString(
      '<FictionBook><body><p>Text</p></body></FictionBook>',
    );
    final withoutMetadata = await inspector.inspect(stage.path);
    expect((withoutMetadata.title, withoutMetadata.cover), (null, null));
    expect((await readFb2(stage.path)).book.title, 'stage-87');
  });

  test(
    'reads sections, metadata, inline styles and notes in reading order',
    () async {
      final result = await parse('''
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"
             xmlns:ref="http://www.w3.org/1999/xlink" xmlns:ext="urn:extension">
  <description><title-info>
    <ext:book-title>Wrong name</ext:book-title>
    <book-title>Текст &amp; 東京</book-title>
    <author><first-name>Иван</first-name><last-name>Примеров</last-name></author>
    <lang>ru</lang>
    <coverpage><image ref:href="#%63over"/></coverpage>
  </title-info></description>
  <body><section id="main"><title><p>Глава</p></title>
    <epigraph><p>Начало</p></epigraph>
    <p id="origin">😀 <strong>Слово</strong> и <emphasis>знак</emphasis> <a ref:href="#прим">1</a></p>
    <section id="inside"><title><p>Подраздел</p><p>Второй</p></title>
      <poem><stanza><v>Строка 1</v><v>Строка 2</v></stanza></poem>
      <image ref:href="#cover" alt="Image description"/>
      <p>Before <image ref:href="#cover" alt="diagram"/> after.</p>
      <ext:image ref:href="#cover" alt="Foreign image"/>
      <image ref:href="https://invalid.example/img.png" alt="Remote description"/>
      <p><a ref:href="https://invalid.example/">External label</a></p>
      <p><a ref:href="#%D0%BF%D1%80%D0%B8%D0%BC">Encoded note</a> <a ref:href="#%ZZ">Broken fragment</a></p>
    </section>
  </section></body>
  <body name="notes"><section id="прим"><title><p>Примечание</p></title>
    <p><![CDATA[Текст заметки]]> <a ref:href="#origin">↩</a></p></section></body>
  <binary id="cover" content-type="image/png">$_png</binary>
</FictionBook>''');
      final book = result.book;
      expect(book.title, 'Текст & 東京');
      expect(book.author, 'Иван Примеров');
      expect(book.language, 'ru');
      final [main, notes] = book.chapters;
      expect(
        main.canonicalText,
        'Глава\nНачало\n😀 Слово и знак 1\nПодраздел Второй\nСтрока 1\nСтрока 2\nImage description\nBefore diagram after.\nRemote description\nExternal label\nEncoded note Broken fragment\n',
      );
      expect(main.anchors['origin'], 13);
      expect(main.anchors['inside'], 30);
      expect(notes.canonicalText, 'Примечание\nТекст заметки ↩\n');
      final [section, note] = book.toc;
      expect(section.title, 'Глава');
      expect(section.children.single.title, 'Подраздел Второй');
      expect(main.anchors[section.children.single.fragment], 30);
      expect(notes.anchors[note.fragment], 0);
      final spans = main.blocks.whereType<EpubParagraph>().expand(
        (p) => p.spans,
      );
      expect(spans.singleWhere((span) => span.text == 'Слово').bold, isTrue);
      expect(spans.singleWhere((span) => span.text == 'знак').italic, isTrue);
      for (final label in ['1', 'Encoded note']) {
        final noteLink = resolveBookLink(
          book: book,
          fromResource: main.resource,
          href: spans.singleWhere((span) => span.text == label).link!,
        );
        expect((noteLink?.point.spine, noteLink?.point.scalar), (1, 0));
      }
      for (final label in ['External label', 'Broken fragment']) {
        expect(spans.singleWhere((span) => span.text == label).link, isNull);
      }
      final backLink = resolveBookLink(
        book: book,
        fromResource: notes.resource,
        href: notes.blocks.whereType<EpubParagraph>().single.spans.last.link!,
      );
      expect((backLink?.point.spine, backLink?.point.scalar), (0, 13));
      final image = main.blocks.whereType<EpubImage>().single;
      expect(image.intrinsicSize, const EpubImageSize(1, 1));
      expect(result.cover?.path, image.src);
      expect(book.resources.keys, [image.src]);
      expect(result.cover?.bytes, base64.decode(_png));
      expect(decodePng(Uint8List.fromList(result.cover!.bytes))?.width, 1);
    },
  );

  test(
    'rejects document types, mismatched XML and unsupported encodings',
    () async {
      for (final xml in [
        '<!DOCTYPE FictionBook><FictionBook/>',
        '<FictionBook><body></FictionBook>',
      ]) {
        await expectLater(parse(xml), throwsA(_error(CoreErrorKind.malformed)));
      }
      await expectLater(
        parse('<?xml version="1.0" encoding="windows-1251"?><FictionBook/>'),
        throwsA(_error(CoreErrorKind.unsupported)),
      );
    },
  );

  test('rejects deep XML and oversized encoded images or dimensions', () async {
    final deep =
        '<FictionBook><body>${'<section>' * 48}${'</section>' * 48}</body></FictionBook>';
    await expectLater(
      parse(deep),
      throwsA(_error(CoreErrorKind.limitExceeded)),
    );
    final huge = Uint8List.fromList(base64.decode(_png));
    ByteData.sublistView(huge)
      ..setUint32(16, 4097)
      ..setUint32(20, 4096);
    for (final encoded in [base64.encode(huge), 'A' * 5592412]) {
      await expectLater(
        parse(
          '<FictionBook><body><p>Text</p></body><binary id="a" content-type="image/png">$encoded</binary></FictionBook>',
        ),
        throwsA(_error(CoreErrorKind.limitExceeded)),
      );
    }
  });

  test(
    'budgets XML attributes and image labels before publishing content',
    () async {
      final attributes = List.generate(101, (i) => ' a$i="1"').join();
      final dense =
          '<FictionBook><body>${'<p$attributes>x</p>' * 1000}</body></FictionBook>';
      await expectLater(
        parse(dense),
        throwsA(_error(CoreErrorKind.limitExceeded)),
      );
      final image = '<image alt="${'x' * 32769}"/>';
      for (final content in [image, '<p>$image</p>']) {
        await expectLater(
          parse('<FictionBook><body>$content</body></FictionBook>'),
          throwsA(_error(CoreErrorKind.limitExceeded)),
        );
      }
    },
  );
}

Matcher _error(CoreErrorKind kind) =>
    isA<CoreException>().having((error) => error.kind, 'kind', kind);

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMQLL8LAAICAWYrg97OAAAAAElFTkSuQmCC';
