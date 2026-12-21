/// CommonMark input for the reflowable reader. The parser's AST is mapped to
/// inert reader nodes, never to HTML, a WebView or resource URLs.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;
import 'package:shosai_epub/shosai_epub.dart';

import '../cancellation.dart';
import '../errors.dart';
import '../worker.dart';
import 'files.dart';

const maxMarkdownBytes = 512 * 1024;
const _maxChapterScalars = 64 * 1024;
const _maxNodes = 32768;

/// The reading payload and its first level-one heading, if one was present.
typedef MarkdownBook = ({EpubBook book, String? embeddedTitle});

Future<MarkdownBook> readMarkdown(
  String path, {
  CancellationToken? cancellation,
}) async {
  final bytes = await readBookBytes(
    path,
    maxBytes: maxMarkdownBytes,
    cancellation: cancellation,
  );
  return _parseMarkdown(bytes, path: path, cancellation: cancellation);
}

/// Map the markdown package's CommonMark AST on a worker isolate.
/// Raw HTML remains literal. Links can only jump to headings in this book;
/// linked images contribute their alt text and never request a resource.
Future<EpubBook> parseMarkdown(
  Uint8List bytes, {
  required String path,
  CancellationToken? cancellation,
}) async =>
    (await _parseMarkdown(bytes, path: path, cancellation: cancellation)).book;

Future<MarkdownBook> _parseMarkdown(
  Uint8List bytes, {
  required String path,
  CancellationToken? cancellation,
}) async {
  cancellation.throwIfCancelled();
  if (bytes.length > maxMarkdownBytes) {
    throw const CoreException.limitExceeded(
      'The Markdown file exceeds $maxMarkdownBytes bytes.',
    );
  }
  final fallback = p.basenameWithoutExtension(path).trim();
  return runCancellable(
    () => _parse(bytes, fallback),
    cancellation: cancellation,
  );
}

MarkdownBook _parse(Uint8List bytes, String fallback) {
  final String source;
  try {
    source = utf8.decode(bytes);
  } on FormatException {
    throw const CoreException.malformed(
      'The Markdown file is not valid UTF-8.',
    );
  }
  if (source.contains('\u0000')) {
    throw const CoreException.malformed(
      'The Markdown file contains a null character.',
    );
  }
  final parsed = md.Document(
    extensionSet: md.ExtensionSet.commonMark,
    inlineSyntaxes: [_InertImageSyntax()],
    encodeHtml: false,
  ).parse(source);
  var budget = _maxNodes;
  void checkNodes(List<md.Node> nodes) {
    for (final node in nodes) {
      if (--budget < 0) {
        throw const CoreException.limitExceeded(
          'The Markdown file has too many elements.',
        );
      }
      if (node case md.Element(:final children?)) {
        checkNodes(children);
      }
    }
  }

  checkNodes(parsed);

  final headings = <String, String>{};
  final links = <EpubTextSpan>[];
  final chapters = <EpubChapter>[];
  final toc = <EpubTocEntry>[];
  var firstHeading = '';
  var chapterTitle = '';
  var blocks = <EpubContentNode>[];
  String resource() => 'markdown-${chapters.length}';

  void finishChapter() {
    if (blocks.isEmpty) return;
    final builder = CanonicalTextBuilder(maxScalars: _maxChapterScalars);
    final CanonicalBuildResult result;
    try {
      result = builder.build(blocks);
    } on EpubLimitError {
      throw const CoreException.limitExceeded(
        'A Markdown chapter exceeds $_maxChapterScalars characters.',
      );
    }
    chapters.add(
      EpubChapter(
        spine: chapters.length,
        resource: resource(),
        title: chapterTitle,
        blocks: List.unmodifiable(blocks),
        canonicalText: result.text,
        anchors: Map.unmodifiable(builder.anchors),
        scalarCount: result.scalarCount,
      ),
    );
    blocks = [];
  }

  final headingIds = <String, int>{};
  void recordHeadings(EpubContentNode block) {
    if (block is EpubHeading) {
      final title = block.spans.map((span) => span.text).join().trim();
      if (block.level == 1 && firstHeading.isEmpty) firstHeading = title;
      final slug = title
          .toLowerCase()
          .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}_ -]', unicode: true), '')
          .replaceAll(RegExp(r' +'), '-');
      if (admitsAnchorName(slug) && headings.length < 4096) {
        var suffix = headingIds[slug] ?? 0;
        var id = suffix == 0 ? slug : '$slug-$suffix';
        while (headings.containsKey(id)) {
          id = '$slug-${++suffix}';
        }
        if (!admitsAnchorName(id)) return;
        headingIds[slug] = suffix + 1;
        headings[id] = resource();
        block.anchorIds = [id];
        toc.add(EpubTocEntry(title: title, resource: resource(), fragment: id));
      }
    } else {
      final children = switch (block) {
        EpubBlockQuote(:final children) ||
        EpubFigure(:final children) => children,
        _ => const <EpubContentNode>[],
      };
      for (final child in children) {
        recordHeadings(child);
      }
    }
  }

  for (final node in parsed) {
    final block = _block(node, links);
    if (block == null) continue;
    if (block is EpubHeading && block.level <= 2) {
      finishChapter();
      chapterTitle = block.spans.map((span) => span.text).join().trim();
    }
    recordHeadings(block);
    blocks.add(block);
  }
  finishChapter();
  if (chapters.isEmpty) {
    throw const CoreException.malformed(
      'The Markdown file has no readable blocks.',
    );
  }
  for (final span in links) {
    final String id;
    try {
      id = Uri.decodeComponent(span.link!.substring(1));
    } on FormatException {
      span.link = null;
      continue;
    } on ArgumentError {
      span.link = null;
      continue;
    }
    final target = headings[id];
    span.link = target == null ? null : '$target#${Uri.encodeComponent(id)}';
  }
  return (
    embeddedTitle: firstHeading.isEmpty ? null : firstHeading,
    book: EpubBook(
      title: firstHeading.isNotEmpty
          ? firstHeading
          : fallback.isNotEmpty
          ? fallback
          : 'Untitled',
      author: null,
      language: null,
      spine: List.unmodifiable(chapters.map((chapter) => chapter.resource)),
      toc: List.unmodifiable(toc),
      resources: const {},
      chapters: List.unmodifiable(chapters),
      embeddedFonts: const {},
      warnings: const [],
    ),
  );
}

// ImageSyntax normally serializes the alt attribute for HTML. Keep the parsed
// inline children instead, and discard the destination before mapping them.
class _InertImageSyntax extends md.ImageSyntax {
  @override
  md.Element createNode(
    String destination,
    String? title, {
    required List<md.Node> Function() getChildren,
  }) => md.Element('img', getChildren());
}

EpubContentNode? _block(md.Node node, List<EpubTextSpan> links) {
  if (node is md.Element) {
    final children = node.children ?? const [];
    switch (node.tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final spans = _inlines(children, links, bold: true);
        if (spans.isEmpty) return null;
        final level = int.parse(node.tag[1]);
        return EpubHeading(
          level: level,
          spans: spans,
          nodeStyle: EpubNodeStyle(
            fontSizeMultiplier: const [2.0, 1.6, 1.3, 1.1, 1.0, 1.0][level - 1],
          ),
        );
      case 'blockquote':
        final blocks = [for (final child in children) ?_block(child, links)];
        return blocks.isEmpty ? null : EpubBlockQuote(children: blocks);
      case 'ol' || 'ul':
        return _list(node, links);
      case 'pre':
        return node.textContent.trim().isEmpty
            ? null
            : EpubCodeBlock(code: node.textContent);
      case 'hr':
        return EpubHorizontalRule();
    }
  }
  final spans = _inlines([node], links);
  return spans.isEmpty ? null : EpubParagraph(spans, const EpubNodeStyle());
}

EpubContentNode? _list(md.Element list, List<EpubTextSpan> links) {
  final ordered = list.tag == 'ol';
  var number = int.tryParse(list.attributes['start'] ?? '') ?? 1;
  var start = number;
  var items = <List<EpubTextSpan>>[];
  final blocks = <EpubContentNode>[];
  void flush() {
    if (items.isEmpty) return;
    blocks.add(
      ordered
          ? EpubOrderedList(items: items, start: start)
          : EpubUnorderedList(items),
    );
    items = [];
  }

  // Tight CommonMark items expose leading inline nodes directly; loose items
  // wrap them in a paragraph. Keep subsequent block children as blocks.
  const blockTags = {
    'p',
    'ol',
    'ul',
    'blockquote',
    'pre',
    'hr',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
  };
  bool isBlock(md.Node node) =>
      node is md.Element && blockTags.contains(node.tag);
  for (final item in list.children!.whereType<md.Element>()) {
    final children = item.children ?? const [];
    var leading = children.takeWhile((node) => !isBlock(node)).toList();
    var consumed = leading.length;
    if (children.firstOrNull case md.Element(
      tag: 'p',
      children: final paragraph?,
    ) when consumed == 0) {
      leading = paragraph;
      consumed = 1;
    }
    final spans = _inlines(leading, links);
    final rest = <EpubContentNode>[];
    while (consumed < children.length) {
      final child = children[consumed];
      if (isBlock(child)) {
        final block = _block(child, links);
        if (block != null) rest.add(block);
        consumed++;
      } else {
        final start = consumed++;
        while (consumed < children.length && !isBlock(children[consumed])) {
          consumed++;
        }
        final paragraph = _inlines(children.sublist(start, consumed), links);
        if (paragraph.isNotEmpty) {
          rest.add(EpubParagraph(paragraph, const EpubNodeStyle()));
        }
      }
    }
    if (spans.isEmpty && rest.isEmpty && children.isNotEmpty) {
      flush();
      number++;
      continue;
    }
    if (items.isEmpty) start = number;
    items.add(
      spans.isEmpty
          ? [EpubTextSpan(text: ' ', preserveWhitespace: true)]
          : spans,
    );
    number++;
    if (rest.isNotEmpty) {
      flush();
      blocks.add(
        EpubBlockQuote(
          children: rest,
          nodeStyle: const EpubNodeStyle(blockBeforeEm: 0),
        ),
      );
    }
  }
  flush();
  return switch (blocks.length) {
    0 => null,
    1 => blocks.single,
    _ => EpubFigure(
      children: blocks,
      nodeStyle: const EpubNodeStyle(blockBeforeEm: 0),
    ),
  };
}

String _imageLabel(md.Element image) {
  final buffer = StringBuffer();
  void collect(md.Node node) {
    if (node is md.Text) {
      buffer.write(node.text);
    } else if (node is md.Element) {
      if (node.tag == 'br') buffer.write(' ');
      for (final child in node.children ?? const []) {
        collect(child);
      }
    }
  }

  collect(image);
  return buffer.toString();
}

List<EpubTextSpan> _inlines(
  List<md.Node> nodes,
  List<EpubTextSpan> links, {
  bool bold = false,
}) {
  final spans = <EpubTextSpan>[];
  void add(String text, bool bold, bool italic, bool code, String? link) {
    if (text.isEmpty) return;
    final span = EpubTextSpan(
      text: text,
      bold: bold,
      italic: italic,
      monospace: code,
      preserveWhitespace: code,
      link: link,
    );
    spans.add(span);
    if (link != null) links.add(span);
  }

  void walk(
    md.Node node, {
    bool bold = false,
    bool italic = false,
    bool code = false,
    String? link,
  }) {
    if (node is md.Text) {
      add(node.text, bold, italic, code, link);
    } else if (node is md.Element) {
      switch (node.tag) {
        case 'img':
          add(_imageLabel(node), bold, italic, code, null);
        case 'br':
          add('\n', bold, italic, code, null);
        default:
          final href = node.attributes['href'];
          for (final child in node.children ?? const []) {
            walk(
              child,
              bold: bold || node.tag == 'strong',
              italic: italic || node.tag == 'em',
              code: code || node.tag == 'code',
              link: node.tag == 'a' && href != null && href.startsWith('#')
                  ? href
                  : link,
            );
          }
      }
    }
  }

  for (final node in nodes) {
    walk(node, bold: bold);
  }
  return spans.any((span) => span.text.trim().isNotEmpty) ? spans : [];
}
