/// Aozora Bunko XHTML to EPUB 3, so an Aozora work reads like any other EPUB:
/// vertical, right to left, with its ruby, emphasis dots, gaiji, illustrations
/// and colophon (底本, 入力, 校正), which Aozora asks copies to keep, under
/// a vertical cover drawn from its title and author.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:characters/characters.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

import '../cancellation.dart';
import '../errors.dart';
import '../worker.dart';
import 'cp932_table.dart';
import 'jisx0213_table.dart';

/// The conversion [aozoraEpub] performs, as the Shōsai catalog profile
/// names it on an edition (RFD 30). The same page always gives the same
/// bytes under one version, since a book is known by its content hash; a
/// change to those bytes changes the version.
const aozoraXhtmlConversion = 'aozora-xhtml-v2';

/// The largest Aozora page converted. The largest works are a few megabytes.
const maxAozoraPageBytes = 16 * 1024 * 1024;

/// The most illustrations, and their total bytes, one work may hold.
const maxAozoraImages = 256;
const maxAozoraImageBytes = 64 * 1024 * 1024;

const _maxElements = 1000000;

/// How deep a page's markup may nest, well inside the reader's 64 levels
/// once lines are wrapped in paragraphs.
const _maxDepth = 32;

/// What the converted text may hold. The reader opens a chapter of up to
/// 32 MiB with up to 4 Mi characters of text; these leave room for the page
/// around the body. The node count, attributes included, bounds memory.
const _maxBytes = 30 * 1024 * 1024;
const _maxScalars = 3900000;
const _maxNodes = 1000000;

/// Decodes Shift_JIS as Microsoft's CP932, the superset Aozora's files use.
String decodeCp932(List<int> bytes) {
  final out = StringBuffer();
  for (var i = 0; i < bytes.length; i++) {
    final byte = bytes[i];
    if (byte <= 0x80) {
      out.writeCharCode(byte);
    } else if (byte >= 0xa1 && byte <= 0xdf) {
      out.writeCharCode(0xff61 + byte - 0xa1);
    } else if (byte == 0xa0 || byte >= 0xfd) {
      // Microsoft maps these single bytes to private-use characters.
      out.writeCharCode(byte == 0xa0 ? 0xf8f0 : 0xf8f1 + byte - 0xfd);
    } else {
      final lead = byte <= 0x9f
          ? byte - 0x81
          : byte >= 0xe0 && byte <= 0xfc
          ? byte - 0xe0 + 0x1f
          : -1;
      final trail = i + 1 < bytes.length ? bytes[++i] : -1;
      final char = lead < 0 || trail < 0x40 || trail > 0xfc || trail == 0x7f
          ? 0xfffd
          : cp932DoubleBytes.codeUnitAt(lead * 0xbd + trail - 0x40);
      if (char == 0xfffd) {
        throw FormatException('Invalid Shift_JIS at byte $i');
      }
      out.writeCharCode(char);
    }
  }
  return out.toString();
}

/// The illustrations an Aozora XHTML file shows, resolved against [url], its
/// final address, in order of first use. [aozoraEpub] needs the bytes of
/// each. Gaiji read as characters and need none. Runs on a worker isolate.
Future<List<Uri>> aozoraImages(
  List<int> xhtml,
  Uri url, {
  CancellationToken? cancellation,
}) => runCancellable(() {
  final images = {
    for (final image in _body(xhtml).descendantElements)
      if (image.localName == 'img') _image(image.getAttribute('src'), url),
  }.toList();
  if (images.length > maxAozoraImages) {
    throw const CoreException.limitExceeded(
      'The book has too many illustrations.',
    );
  }
  return images;
}, cancellation: cancellation);

/// The EPUB of an Aozora XHTML file. The same input always gives the same
/// bytes, so adding a work twice finds the copy already in the library.
/// Runs on a worker isolate.
Future<Uint8List> aozoraEpub(
  List<int> xhtml,
  Uri url, {
  required String identifier,
  required String title,
  required List<String> authors,
  required Map<Uri, List<int>> images,
  CancellationToken? cancellation,
}) => runCancellable(
  () => _epub(
    xhtml,
    url,
    identifier: identifier,
    title: title,
    authors: authors,
    images: images,
  ),
  cancellation: cancellation,
);

Uint8List _epub(
  List<int> xhtml,
  Uri url, {
  required String identifier,
  required String title,
  required List<String> authors,
  required Map<Uri, List<int>> images,
}) {
  if (images.values.fold(0, (sum, bytes) => sum + bytes.length) >
      maxAozoraImageBytes) {
    throw const CoreException.limitExceeded(
      "The book's illustrations exceed the size limit.",
    );
  }
  final source = _body(xhtml);
  final writer = _Writer(url, images);
  final blocks = _blocks(source.children.toList(), writer, 0);
  final names = writer.names;
  final lines = title.split('\n');
  // The page's <title>.
  writer.text(lines.first);
  XmlElement titled(String name, String type, String text) => writer.element(
    name,
    [XmlAttribute(XmlName.qualified('class'), type)],
    [writer.text(text)],
  );
  final body = writer.element('body', source.attributes, [
    // About half the files open with the title and author; the rest get
    // them from the catalog.
    if (!blocks.whereType<XmlElement>().any(
      (b) => [
        b,
        ...b.descendantElements,
      ].any((e) => _classes(e).contains('title')),
    ))
      writer.element(
        'div',
        [XmlAttribute(XmlName.qualified('class'), 'metadata')],
        [
          titled('h1', 'title', lines.first),
          for (final subtitle in lines.skip(1))
            titled('h2', 'subtitle', subtitle),
          for (final author in authors) titled('h2', 'author', author),
        ],
      ),
    ...blocks,
  ]);
  // Headings carry Aozora's midashi anchors; the Contents panel lists them.
  final contents = [
    for (final heading in body.descendantElements)
      if (RegExp(r'^h[1-6]$').hasMatch(heading.localName) &&
          !_classes(heading).any({'title', 'subtitle', 'author'}.contains))
        if ([
              heading,
              ...heading.descendantElements,
            ].map((e) => e.getAttribute('id')).nonNulls.firstOrNull
            case final id?)
          (id: id, text: _text(heading)),
  ];
  // The colophon's latest 公開, 修正 or 作成 date stands for the file's
  // version, which keeps the package bytes stable.
  final dates = [
    for (final m in RegExp(
      r'([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日(?:公開|修正|作成)',
    ).allMatches(body.innerText))
      DateTime.utc(
        int.parse(m.group(1)!),
        int.parse(m.group(2)!),
        int.parse(m.group(3)!),
      ),
  ]..sort();
  final modified = dates.lastOrNull ?? DateTime.utc(2000);
  String escape(String text) => const HtmlEscape().convert(text);
  final heading = escape(lines.first);
  String page(String content) =>
      '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE html>\n'
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="ja" lang="ja">\n'
      '<head><meta charset="UTF-8"/><title>$heading</title>'
      '<link rel="stylesheet" type="text/css" href="style.css"/></head>\n'
      '$content\n</html>\n';
  final nav = page(
    '<body><nav epub:type="toc" id="toc"><h1>目次</h1><ol>'
    '${contents.isEmpty ? '<li><a href="text.xhtml">$heading</a></li>' : [for (final c in contents) '<li><a href="text.xhtml#${escape(c.id)}">${escape(c.text)}</a></li>'].join()}'
    '</ol></nav></body>',
  );
  final opf =
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="id" xml:lang="ja">\n'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:identifier id="id">${escape(identifier)}</dc:identifier>'
      '<dc:title>$heading</dc:title>'
      '${[for (final a in authors) '<dc:creator>${escape(a)}</dc:creator>'].join()}'
      '<dc:language>ja</dc:language><dc:publisher>青空文庫</dc:publisher>'
      '<dc:source>${escape(url.toString())}</dc:source>'
      '<meta property="dcterms:modified">'
      '${modified.toIso8601String().substring(0, 10)}T00:00:00Z</meta>'
      '<meta name="cover" content="cover"/>'
      '</metadata>\n<manifest>'
      '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
      '<item id="css" href="style.css" media-type="text/css"/>'
      '<item id="text" href="text.xhtml" media-type="application/xhtml+xml"/>'
      '<item id="cover" href="cover.svg" media-type="image/svg+xml" properties="cover-image"/>'
      '${[for (final (i, name) in names.values.indexed) '<item id="image$i" href="$name" media-type="${_mediaTypes[name.split('.').last]}"/>'].join()}'
      '</manifest>\n<spine page-progression-direction="rtl">'
      '<itemref idref="text"/></spine>\n</package>\n';
  final archive = Archive()
    ..add(
      ArchiveFile.noCompress(
        'mimetype',
        20,
        utf8.encode('application/epub+zip'),
      ),
    )
    ..add(ArchiveFile.string('META-INF/container.xml', _container))
    ..add(ArchiveFile.string('OEBPS/package.opf', opf))
    ..add(ArchiveFile.string('OEBPS/nav.xhtml', nav))
    ..add(ArchiveFile.string('OEBPS/style.css', _style))
    ..add(ArchiveFile.string('OEBPS/text.xhtml', page(body.toXmlString())))
    ..add(ArchiveFile.string('OEBPS/cover.svg', _cover(lines.first, authors)));
  for (final MapEntry(key: source, value: name) in names.entries) {
    archive.add(ArchiveFile.bytes('OEBPS/$name', images[source]!));
  }
  return ZipEncoder().encodeBytes(archive, modified: modified);
}

/// The body of an Aozora XHTML file without its scripts or the notes on
/// Aozora's notation, which describe the web page rather than the text.
XmlElement _body(List<int> xhtml) {
  if (xhtml.length > maxAozoraPageBytes) {
    throw const CoreException.limitExceeded('The page exceeds the size limit.');
  }
  final text = decodeCp932(xhtml);
  final XmlDocument document;
  try {
    // Bound the tree before building it: elements, and how deep they nest.
    var elements = 0;
    var depth = 0;
    for (final event in parseEvents(text, entityMapping: _entities)) {
      if (event is XmlStartElementEvent) {
        if (++elements > _maxElements ||
            (!event.isSelfClosing && ++depth > _maxDepth)) {
          throw const CoreException.limitExceeded('The page is too complex.');
        }
      } else if (event is XmlEndElementEvent) {
        depth--;
      }
    }
    document = XmlDocument.parse(text, entityMapping: _entities);
  } on XmlException catch (error) {
    throw FormatException('Invalid Aozora XHTML: ${error.message}');
  }
  final body = document.rootElement.childElements
      .where((e) => e.localName == 'body')
      .firstOrNull;
  if (body == null) throw const FormatException('Aozora XHTML has no body');
  // CDATA is text; comments are not content.
  for (final node in body.descendants.toList()) {
    if (node is XmlCDATA) {
      node.replace(XmlText(node.value));
    } else if (node is XmlComment || node is XmlProcessing) {
      node.remove();
    }
  }
  for (final element in body.descendantElements.toList()) {
    if (element.localName == 'script' ||
        _classes(element).contains('notation_notes')) {
      element.remove();
    } else if (element.localName == 'img' &&
        _classes(element).contains('gaiji')) {
      element.replace(
        XmlText(
          _gaiji(
            element.getAttribute('alt') ?? '',
            element.getAttribute('src') ?? '',
          ),
        ),
      );
    }
  }
  return body;
}

/// The characters of a gaiji image: the first of the JIS X 0213 cells its
/// alt text names, such as `※(「均のつくり」、第3水準1-14-75)`, the code
/// points it names, such as `「月＋侯」、U+26788`, and the cell its file name
/// gives, such as `gaiji/1-09/1-09-81.png`, that is assigned; otherwise the
/// alt text itself, Aozora's own notation for the character.
String _gaiji(String alt, String src) {
  String? cell(RegExpMatch code) {
    final [plane, row, cell] = [
      for (final part in [1, 2, 3]) int.parse(code.group(part)!),
    ];
    if (row < 1 || row > 94 || cell < 1 || cell > 94) return null;
    final chars = _jisx0213[plane - 1][(row - 1) * 94 + cell - 1];
    return chars.isEmpty ? null : chars;
  }

  String? point(RegExpMatch code) {
    final point = int.parse(code.group(1)!, radix: 16);
    return point > 0x10ffff || (point >= 0xd800 && point <= 0xdfff)
        ? null
        : String.fromCharCode(point);
  }

  return [
        for (final code in RegExp(
          r'(?<![0-9-])([12])-([0-9]{1,2})-([0-9]{1,2})(?![0-9-])',
        ).allMatches(alt))
          cell(code),
        for (final code in RegExp(
          r'U\+([0-9A-Fa-f]{4,6})(?![0-9A-Fa-f])',
        ).allMatches(alt))
          point(code),
        for (final code in RegExp(
          r'/([12])-([0-9]{2})-([0-9]{2})\.png$',
        ).allMatches(src))
          cell(code),
      ].nonNulls.firstOrNull ??
      alt;
}

final _jisx0213 = [for (final plane in jisx0213Planes) plane.split('|')];

/// Elements that hold their own lines; any other content is inline.
const _blockNames = {
  'blockquote', 'div', 'dl', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr', //
  'ol', 'p', 'pre', 'table', 'ul',
};

/// XML's entities, and HTML's no-break space, the one named entity Aozora
/// uses beyond them.
const _entities = XmlDefaultEntityMapping({
  'amp': '&',
  'apos': "'",
  'gt': '>',
  'lt': '<',
  'quot': '"',
  'nbsp': '\u00a0',
});

/// The whitespace XHTML collapses. U+3000, Aozora's indent, is text.
final _space = RegExp(r'^[ \t\r\n]*$');

/// The blocks of [nodes]. Aozora writes each paragraph as a line of a `div`
/// or `p`, ended by `<br/>`. Each line becomes a `p`, the shape EPUB readers
/// lay out as one paragraph, with the attributes of the [paragraph] it came
/// from, and each illustration its own block between them; empty lines are
/// dropped. A `<br/>` inside phrasing markup such as `em` ends the line
/// there, and the markup reopens on the next one.
List<XmlNode> _blocks(
  List<XmlNode> nodes,
  _Writer writer,
  int depth, [
  XmlElement? paragraph,
]) {
  if (depth > _maxDepth) {
    throw const CoreException.limitExceeded('The page is too complex.');
  }
  final blocks = <XmlNode>[];
  // The paragraph's id goes to the first block made from it, so links to the
  // paragraph still land where it starts.
  var id = paragraph?.getAttributeNode('id');
  final attributes = [...?paragraph?.attributes.where((a) => a != id)];
  var line = <XmlNode>[];
  void flush() {
    if (line.any(_hasContent)) {
      if (line.first case final XmlText start) {
        start.value = start.value.replaceFirst(RegExp(r'^[ \t\r\n]+'), '');
      }
      if (line.last case final XmlText end) {
        end.value = end.value.replaceFirst(RegExp(r'[ \t\r\n]+$'), '');
      }
      blocks.add(writer.element('p', [...attributes, ?id], line));
      id = null;
    }
    line = [];
  }

  for (final node in nodes) {
    if (node is XmlElement &&
        (node.localName == 'div' || node.localName == 'blockquote')) {
      flush();
      blocks.add(
        writer.element(
          node.name.qualified,
          node.attributes,
          _blocks(node.children, writer, depth + 1),
        ),
      );
    } else if (node is XmlElement && node.localName == 'p') {
      flush();
      blocks.addAll(_blocks(node.children, writer, depth + 1, node));
    } else if (node is XmlElement && _blockNames.contains(node.localName)) {
      flush();
      blocks.add(writer.copy(node)!);
    } else {
      _split(node, writer, (n) => line.add(n), flush, (image) {
        flush();
        if (id case final target?) {
          id = null;
          // An image with an id of its own keeps it, inside the target.
          blocks.add(
            image.getAttributeNode('id') == null
                ? writer.element('img', [...image.attributes, target])
                : writer.element('div', [target], [writer.copy(image)!]),
          );
        } else {
          blocks.add(writer.copy(image)!);
        }
      }, depth + 1);
    }
  }
  flush();
  if (id case final target?) blocks.add(writer.element('div', [target]));
  return blocks;
}

/// Makes the converted body, charging each node, attribute and character
/// before it exists, so the chapter stops at what the reader opens. Links
/// become absolute and illustrations take their packaged names on the way.
final class _Writer {
  _Writer(this.url, this.images);

  final Uri url;
  final Map<Uri, List<int>> images;

  /// The packaged name of each illustration, in order of first use.
  final names = <Uri, String>{};
  var _nodes = 0;
  var _bytes = 0;
  var _scalars = 0;

  void _charge(int bytes, [int scalars = 0]) {
    _nodes++;
    _bytes += bytes;
    _scalars += scalars;
    if (_nodes > _maxNodes || _bytes > _maxBytes || _scalars > _maxScalars) {
      throw const CoreException.limitExceeded(
        'The work is too long to read as one chapter.',
      );
    }
  }

  XmlText text(String value) {
    _charge(_utf8Bytes(defaultEntityMapping.encodeText(value)), value.length);
    return XmlText(value);
  }

  /// An element named [name] with copies of [attributes] around [children],
  /// which are already charged.
  XmlElement element(
    String name,
    Iterable<XmlAttribute> attributes, [
    Iterable<XmlNode> children = const [],
  ]) {
    // `<name>` and `</name>`.
    _charge(2 * _utf8Bytes(name) + 5);
    return XmlElement(XmlName.qualified(name), [
      for (final attribute in attributes) _attribute(name, attribute),
    ], children);
  }

  /// A copy of [node], or null when it is not content.
  XmlNode? copy(XmlNode node) => switch (node) {
    XmlText(:final value) => text(value),
    XmlElement() => element(node.name.qualified, node.attributes, [
      for (final child in node.children) ?copy(child),
    ]),
    _ => null,
  };

  XmlAttribute _attribute(String element, XmlAttribute attribute) {
    final name = attribute.name.qualified;
    var value = attribute.value;
    if (element == 'img' && name == 'src') {
      final source = _image(value, url);
      if (!images.containsKey(source)) {
        throw FormatException('Missing Aozora image $source');
      }
      value = names[source] ??=
          'images/${names.length}.${source.path.split('.').last.toLowerCase()}';
    } else if (element == 'a' && name == 'href' && !value.startsWith('#')) {
      value = url.resolve(value).toString();
    }
    // ` name="value"`, escaped as the page is written.
    _charge(
      _utf8Bytes(name) +
          _utf8Bytes(
            defaultEntityMapping.encodeAttributeValue(
              value,
              XmlAttributeType.DOUBLE_QUOTE,
            ),
          ) +
          4,
    );
    return XmlAttribute(XmlName.qualified(name), value);
  }
}

/// The UTF-8 bytes of [text].
int _utf8Bytes(String text) {
  var bytes = 0;
  for (final unit in text.codeUnits) {
    bytes += unit < 0x80
        ? 1
        : unit < 0x800
        ? 2
        : unit >= 0xd800 && unit <= 0xdfff
        ? 2 // half of a four-byte pair
        : 3;
  }
  return bytes;
}

/// Passes [node]'s inline content, as [writer] makes it, to [inline],
/// calling [lineEnd] at each `<br/>` and handing each illustration to
/// [block]. An element that holds either is split, a shallow copy of it
/// holding each part.
void _split(
  XmlNode node,
  _Writer writer,
  void Function(XmlNode) inline,
  void Function() lineEnd,
  void Function(XmlElement) block,
  int depth,
) {
  if (depth > _maxDepth) {
    throw const CoreException.limitExceeded('The page is too complex.');
  }
  if (node is! XmlElement) {
    if (writer.copy(node) case final copy?) inline(copy);
  } else if (node.localName == 'br') {
    lineEnd();
  } else if (node.localName == 'img') {
    block(node);
  } else if (!node.descendantElements.any(
    (e) => e.localName == 'br' || e.localName == 'img',
  )) {
    inline(writer.copy(node)!);
  } else {
    // Only the first part keeps the element's id, which must stay unique.
    late XmlElement part;
    var first = true;
    void open() {
      part = writer.element(node.name.qualified, [
        for (final a in node.attributes)
          if (first || a.localName != 'id') a,
      ]);
      first = false;
      inline(part);
    }

    open();
    for (final child in node.children) {
      _split(
        child,
        writer,
        (n) => part.children.add(n),
        () {
          lineEnd();
          open();
        },
        (image) {
          block(image);
          open();
        },
        depth + 1,
      );
    }
  }
}

/// Whether [node] shows anything: text beyond collapsible whitespace, or an
/// element with such text or an id a link can reach.
bool _hasContent(XmlNode node) => node is XmlText
    ? !_space.hasMatch(node.value)
    : node is XmlElement &&
          (node.getAttribute('id') != null || node.children.any(_hasContent));

/// An image on Aozora's own site, in a format EPUB readers show.
Uri _image(String? src, Uri url) {
  final source = url.resolve(src ?? '');
  if (source.scheme != 'https' ||
      source.origin != url.origin ||
      source.userInfo.isNotEmpty ||
      source.hasQuery ||
      !_mediaTypes.containsKey(source.path.split('.').last.toLowerCase())) {
    throw FormatException('Unsupported Aozora image $source');
  }
  return source.removeFragment();
}

Set<String> _classes(XmlElement element) =>
    (element.getAttribute('class') ?? '').split(' ').toSet();

/// Text without ruby readings, so a heading lists as it reads.
String _text(XmlNode node) => node is XmlText
    ? node.value
    : node is XmlElement && (node.localName == 'rt' || node.localName == 'rp')
    ? ''
    : node.children.map(_text).join().trim();

/// Shōsai's five generated-cover grounds (`docs/design-system.md`,
/// LibraryBook), chosen by the title as the app chooses them, so the shelf
/// and the file's cover agree.
const _coverGrounds = ['#2d3848', '#313030', '#b23c1b', '#2b3a5c', '#4e755d'];

/// A vertical cover in the manner of a bunko jacket, in a 600 × 900 box:
/// the title set vertically from the top right in columns, the authors at
/// the bottom left above a hairline. The Aozora conversion draws it as its
/// SVG cover and the shelf draws it for a book with a Japanese title, so
/// both show one layout.
final class VerticalCover {
  VerticalCover(String title, List<String> authors)
    : authors = [
        // An author runs up from the hairline no further than the title.
        for (final author in authors.take(2))
          if (author.characters.toList() case final g)
            g.length > _perColumn(authorSize.toInt())
                ? '${g.take(_perColumn(authorSize.toInt()) - 1).join()}…'
                : author,
      ] {
    // Characters, so a combining mark stays with its base at a column break.
    final glyphs = title.characters.toList();
    // The largest size of 96, 92, … 28 whose columns fit the right 300
    // units; a title too long even at 28 ends in an ellipsis.
    var size = 96;
    while (size > 28 &&
        (glyphs.length / _perColumn(size)).ceil() > _columnsFit(size)) {
      size -= 4;
    }
    final per = _perColumn(size);
    final fit = _columnsFit(size);
    final kept = glyphs.length > per * fit
        ? [...glyphs.take(per * fit - 1), '…']
        : glyphs;
    titleSize = size.toDouble();
    titleColumns = [
      for (var i = 0; i < kept.length; i += per)
        kept.sublist(i, (i + per).clamp(0, kept.length)).join(),
    ];
  }

  static const width = 600.0;
  static const height = 900.0;

  /// Where the first title column's characters start, and where the
  /// authors' end.
  static const titleTop = 170.0;
  static const authorBottom = 800.0;
  static const authorSize = 52.0;

  /// The hairline under the authors.
  static const ruleLeft = 72.0;
  static const ruleTop = 830.0;
  static const ruleWidth = 456.0;
  static const ruleHeight = 2.0;

  late final double titleSize;

  /// The title's columns, right to left.
  late final List<String> titleColumns;

  /// Up to two authors, a column each, right to left.
  final List<String> authors;

  /// The length each character takes in a column, its size and tracking.
  /// The SVG sets each column to this length, so a wide Latin letter is
  /// narrowed rather than pushed past the hairline.
  static double advance(double size) => size + tracking(size);

  /// The tracking added after each character: an eighth of its size.
  static double tracking(double size) => (size ~/ 8).toDouble();

  /// The centre of title column [i].
  double titleX(int i) => 490 - i * (titleSize * 1.3).roundToDouble();

  /// The centre of author column [i].
  double authorX(int i) => 128 + (authors.length - 1) * 30 - i * 60;

  // A column runs from the title's top, below a shelf card's actions, to
  // the hairline, less a gap above it.
  static int _perColumn(int size) => 630 ~/ (size + size ~/ 8);
  static int _columnsFit(int size) => 300 ~/ (size * 1.3);
}

String _cover(String title, List<String> authors) {
  String escape(String text) => const HtmlEscape().convert(text);
  var hash = 0;
  for (final unit in title.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  final ground = _coverGrounds[hash % _coverGrounds.length];
  final cover = VerticalCover(title, authors);
  // Set in the reader's mincho, so the bytes never depend on a font.
  const font =
      "font-family=\"'Shippori Mincho', 'Hiragino Mincho ProN', 'Yu Mincho', serif\"";
  String n(double value) => value.toStringAsFixed(0);
  final [w, h] = [n(VerticalCover.width), n(VerticalCover.height)];
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'viewBox="0 0 $w $h" width="$w" height="$h">'
      '<defs><linearGradient id="sheen" x1="0" y1="0.41" x2="1" y2="0.59">'
      '<stop offset="0" stop-color="#ffffff" stop-opacity="0.12"/>'
      '<stop offset="0.3" stop-color="#ffffff" stop-opacity="0"/>'
      '<stop offset="1" stop-color="#000000" stop-opacity="0.08"/>'
      '</linearGradient></defs>'
      '<rect width="$w" height="$h" fill="$ground"/>'
      '<rect width="$w" height="$h" fill="url(#sheen)"/>'
      '<rect width="$w" height="12" fill="#a18969"/>'
      '${[for (final (i, column) in cover.titleColumns.indexed) '<text x="${n(cover.titleX(i))}" y="${n(VerticalCover.titleTop)}" writing-mode="tb-rl" $font font-size="${n(cover.titleSize)}" font-weight="600" letter-spacing="${n(VerticalCover.tracking(cover.titleSize))}" textLength="${n(VerticalCover.advance(cover.titleSize) * column.characters.length)}" lengthAdjust="spacingAndGlyphs" fill="#fffefb">${escape(column)}</text>'].join()}'
      '${[for (final (i, author) in cover.authors.indexed) '<text x="${n(cover.authorX(i))}" y="${n(VerticalCover.authorBottom)}" writing-mode="tb-rl" text-anchor="end" $font font-size="${n(VerticalCover.authorSize)}" letter-spacing="${n(VerticalCover.tracking(VerticalCover.authorSize))}" textLength="${n(VerticalCover.advance(VerticalCover.authorSize) * author.characters.length)}" lengthAdjust="spacingAndGlyphs" fill="#fffefb" fill-opacity="0.88">${escape(author)}</text>'].join()}'
      '<rect x="${n(VerticalCover.ruleLeft)}" y="${n(VerticalCover.ruleTop)}" '
      'width="${n(VerticalCover.ruleWidth)}" height="${n(VerticalCover.ruleHeight)}" '
      'fill="#fffefb" fill-opacity="0.35"/>'
      '</svg>\n';
}

const _mediaTypes = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
};

const _container =
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/package.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>\n';

/// Aozora's emphasis classes as text-emphasis marks.
const _style = '''
html { writing-mode: vertical-rl; -epub-writing-mode: vertical-rl; }
body { font-family: serif; }
.sesame_dot, .SESAME_DOT, .white_sesame_dot, .black_circle, .white_circle,
.black_up-pointing_triangle, .white_up-pointing_triangle, .bullseye,
.fisheye { font-style: normal; font-weight: normal; }
.sesame_dot, .SESAME_DOT { text-emphasis-style: filled sesame; }
.white_sesame_dot { text-emphasis-style: open sesame; }
.black_circle { text-emphasis-style: filled circle; }
.white_circle { text-emphasis-style: open circle; }
.black_up-pointing_triangle { text-emphasis-style: filled triangle; }
.white_up-pointing_triangle { text-emphasis-style: open triangle; }
.bullseye { text-emphasis-style: filled double-circle; }
.fisheye { text-emphasis-style: open double-circle; }
''';
