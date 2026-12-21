/// Bounded FictionBook XML input for the reflowable reader.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shosai_cbz/shosai_cbz.dart' show imageSizeFromHeader;
import 'package:shosai_epub/shosai_epub.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

import '../cancellation.dart';
import '../errors.dart';
import '../worker.dart';
import 'files.dart';

const maxFb2Bytes = 16 * 1024 * 1024;
const _maxImageBytes = 4 * 1024 * 1024;
const _maxImagePixels = 16 * 1024 * 1024;
const _fb2Namespace = 'http://www.gribuser.ru/xml/fictionbook/2.0';
const _xlinkNamespace = 'http://www.w3.org/1999/xlink';
final _spaces = RegExp(r'[ \t\r\n]+');

/// The reading payload, embedded title (without filename fallback) and cover.
typedef Fb2Book = ({EpubBook book, String? embeddedTitle, EpubResource? cover});

Future<Fb2Book> readFb2(String path, {CancellationToken? cancellation}) async {
  final bytes = await readBookBytes(
    path,
    maxBytes: maxFb2Bytes,
    cancellation: cancellation,
  );
  return parseFb2(bytes, path: path, cancellation: cancellation);
}

Future<Fb2Book> parseFb2(
  Uint8List bytes, {
  required String path,
  CancellationToken? cancellation,
}) async {
  cancellation.throwIfCancelled();
  if (bytes.length > maxFb2Bytes) {
    throw const CoreException.limitExceeded(
      'The FB2 file exceeds the size limit.',
    );
  }
  final fallback = p.basenameWithoutExtension(path).trim();
  return runCancellable(
    () => _parse(bytes, fallback),
    cancellation: cancellation,
  );
}

Fb2Book _parse(Uint8List bytes, String fallback) {
  final XmlElement root;
  try {
    final text = utf8.decode(bytes);
    if (text.contains('\u0000')) throw const FormatException();
    var depth = 0;
    var events = 0;
    // Screen the event stream before building a tree. The default entity
    // mapping only recognizes XML's predefined/numeric entities.
    for (final event in parseEvents(
      text,
      validateDocument: true,
      validateNesting: true,
      validateNamespace: true,
    )) {
      if (event is XmlStartElementEvent) events += event.attributes.length;
      if (++events > 100000 ||
          (event is XmlStartElementEvent &&
              !event.isSelfClosing &&
              ++depth > 48)) {
        throw const CoreException.limitExceeded('The FB2 XML is too complex.');
      }
      if (event is XmlEndElementEvent) depth--;
      if (event is XmlDoctypeEvent) {
        throw const CoreException.malformed(
          'FB2 does not allow a document type.',
        );
      }
      if (event is XmlDeclarationEvent &&
          event.attributes.any(
            (a) => a.name == 'encoding' && a.value.toLowerCase() != 'utf-8',
          )) {
        throw const CoreException(
          CoreErrorKind.unsupported,
          'Only UTF-8 FB2 is supported.',
        );
      }
    }
    root = XmlDocument.parse(text).rootElement;
  } on FormatException {
    throw const CoreException.malformed('The FB2 file is not valid UTF-8 XML.');
  } on XmlException {
    throw const CoreException.malformed('The FB2 XML is invalid.');
  }
  if (root.localName != 'FictionBook' ||
      (root.namespaceUri != null && root.namespaceUri != _fb2Namespace)) {
    throw const CoreException.malformed(
      'The XML is not a FictionBook document.',
    );
  }

  final info = _child(_child(root, 'description'), 'title-info');
  final title = _text(_child(info, 'book-title'));
  final language = _text(_child(info, 'lang'));
  final authors = _children(info, 'author');
  final author = authors
      .map((element) {
        final name = [
          for (final tag in ['first-name', 'middle-name', 'last-name'])
            _text(_child(element, tag)),
        ].where((part) => part.isNotEmpty).join(' ');
        return name.isEmpty ? _text(_child(element, 'nickname')) : name;
      })
      .where((name) => name.isNotEmpty)
      .join(', ');

  final images = <String, (EpubResource, EpubImageSize)>{};
  final resources = <String, EpubResource>{};
  var decodedBytes = 0;
  for (final binary in _children(root, 'binary')) {
    final id = binary.getAttribute('id');
    if (id == null || !admitsAnchorName(id) || images.containsKey(id)) continue;
    final mediaType = binary.getAttribute('content-type');
    if (mediaType != 'image/jpeg' && mediaType != 'image/png') continue;
    final encoded = binary.innerText.replaceAll(_spaces, '');
    if (encoded.length > ((_maxImageBytes + 2) ~/ 3) * 4) {
      throw const CoreException.limitExceeded(
        'An FB2 image exceeds the size limit.',
      );
    }
    final Uint8List data;
    try {
      data = base64.decode(encoded);
    } on FormatException {
      continue; // An unusable optional image must not hide otherwise readable text.
    }
    if (data.length > _maxImageBytes ||
        (decodedBytes += data.length) > 12 * 1024 * 1024) {
      throw const CoreException.limitExceeded(
        'The FB2 images exceed the size limit.',
      );
    }
    final matchesType = mediaType == 'image/png'
        ? data.length >= 8 &&
              data[0] == 0x89 &&
              data[1] == 0x50 &&
              data[2] == 0x4e &&
              data[3] == 0x47
        : data.length >= 2 && data[0] == 0xff && data[1] == 0xd8;
    if (!matchesType) continue;
    final size = imageSizeFromHeader(data);
    if (size == null) continue;
    if (size.width > _maxImagePixels ~/ size.height) {
      throw const CoreException.limitExceeded(
        'An FB2 image exceeds the pixel limit.',
      );
    }
    final path = 'fb2/image/${images.length}';
    final resource = EpubResource(
      path: path,
      mediaType: mediaType!,
      bytes: data,
    );
    images[id] = (resource, EpubImageSize(size.width, size.height));
    resources[path] = resource;
  }
  final cover =
      images[_fragment(_child(_child(info, 'coverpage'), 'image'))]?.$1;
  final chapters = <EpubChapter>[];
  final toc = <EpubTocEntry>[];
  final links = <EpubTextSpan>[];
  final targets = <String, String>{};

  void appendChapter(List<XmlElement> elements, {String? bodyId}) {
    final resource = 'fb2/chapter/${chapters.length}';
    final blocks = <EpubContentNode>[];
    final entries = <EpubTocEntry>[];

    void append(XmlElement element, int level, List<EpubTocEntry> entries) {
      final tag = element.namespaceUri == root.namespaceUri
          ? element.localName
          : null;
      final id = tag == null ? null : element.getAttribute('id');
      final start = blocks.length;
      if (tag == 'section' ||
          tag == 'poem' ||
          tag == 'stanza' ||
          tag == 'epigraph' ||
          tag == 'cite') {
        final children = <EpubTocEntry>[];
        final title = tag == 'section' ? _child(element, 'title') : null;
        var name = '';
        for (final child in element.childElements) {
          final before = blocks.length;
          append(child, tag == 'section' ? level + 1 : level, children);
          if (identical(child, title) &&
              blocks.length > before &&
              blocks.last is EpubHeading) {
            name = (blocks.last as EpubHeading).spans
                .map((span) => span.text)
                .join();
          }
        }
        if (tag == 'section' && name.isNotEmpty && blocks.length > start) {
          // Whitespace is not valid in an XML ID; keep generated TOC anchors
          // separate from document-provided IDs.
          final anchor = 'fb2 section $start';
          blocks[start].anchorIds = [...blocks[start].anchorIds, anchor];
          entries.add(
            EpubTocEntry(
              title: name,
              resource: resource,
              fragment: anchor,
              children: List.unmodifiable(children),
            ),
          );
        } else {
          entries.addAll(children);
        }
      } else if (tag == 'image') {
        final image = images[_fragment(element)];
        final alt = _imageAlt(element);
        if (image != null) {
          blocks.add(
            EpubImage(
              src: image.$1.path,
              alt: alt,
              intrinsicSize: image.$2,
              kind: EpubImageKind.raster,
            ),
          );
        } else if (alt.isNotEmpty) {
          blocks.add(
            EpubParagraph([EpubTextSpan(text: alt)], const EpubNodeStyle()),
          );
        }
      } else if (tag == 'empty-line') {
        blocks.add(
          EpubParagraph([
            EpubTextSpan(text: ' ', preserveWhitespace: true),
          ], const EpubNodeStyle(blockBeforeEm: 0)),
        );
      } else {
        final spans = _inline(element, links, root.namespaceUri);
        if (spans.isNotEmpty) {
          _checkBlockText(
            spans.fold<int>(0, (count, span) => count + span.text.length),
          );
          final headingLevel = level.clamp(1, 6);
          final heading = tag == 'title' || tag == 'subtitle';
          blocks.add(switch (tag) {
            'title' || 'subtitle' => EpubHeading(
              level: headingLevel,
              spans: spans,
              nodeStyle: EpubNodeStyle(
                fontSizeMultiplier: const [
                  2.0,
                  1.6,
                  1.3,
                  1.1,
                  1.0,
                  1.0,
                ][headingLevel - 1],
              ),
            ),
            'v' => EpubParagraph(spans, const EpubNodeStyle(blockBeforeEm: 0)),
            _ => EpubParagraph(spans, const EpubNodeStyle()),
          });
          if (heading) {
            for (final span in spans) {
              span.bold = true;
            }
          }
        }
      }
      if (id != null && admitsAnchorName(id) && blocks.length > start) {
        blocks[start].anchorIds = [...blocks[start].anchorIds, id];
      }
    }

    for (final element in elements) {
      append(element, 0, entries);
    }
    if (blocks.isEmpty) return;
    if (bodyId != null && admitsAnchorName(bodyId)) {
      blocks.first.anchorIds = [...blocks.first.anchorIds, bodyId];
    }
    final builder = CanonicalTextBuilder(maxScalars: 128 * 1024);
    final CanonicalBuildResult canonical;
    try {
      canonical = builder.build(blocks);
    } on EpubLimitError {
      throw const CoreException.limitExceeded(
        'An FB2 chapter exceeds the text limit.',
      );
    }
    for (final id in builder.anchors.keys) {
      // All chapter resources share a directory, so the last path segment
      // is relative to every source chapter. Share one href per anchor.
      targets.putIfAbsent(
        id,
        () => '${chapters.length}#${Uri.encodeComponent(id)}',
      );
    }
    chapters.add(
      EpubChapter(
        spine: chapters.length,
        resource: resource,
        title: entries.firstOrNull?.title ?? '',
        blocks: List.unmodifiable(blocks),
        canonicalText: canonical.text,
        anchors: Map.unmodifiable(builder.anchors),
        scalarCount: canonical.scalarCount,
      ),
    );
    toc.addAll(entries);
  }

  for (final body in _children(root, 'body')) {
    final bodyId = body.getAttribute('id');
    final first = chapters.length;
    final preceding = <XmlElement>[];
    for (final child in body.childElements) {
      preceding.add(child);
      if (child.localName == 'section' &&
          child.namespaceUri == root.namespaceUri) {
        appendChapter(
          preceding,
          bodyId: chapters.length == first ? bodyId : null,
        );
        preceding.clear();
      }
    }
    if (preceding.isNotEmpty) {
      appendChapter(
        preceding,
        bodyId: chapters.length == first ? bodyId : null,
      );
    }
  }
  if (chapters.isEmpty) {
    throw const CoreException.malformed('The FB2 file has no readable body.');
  }
  for (final span in links) {
    span.link = targets[span.link];
  }
  return (
    book: EpubBook(
      title: title.isNotEmpty
          ? title
          : fallback.isNotEmpty
          ? fallback
          : 'Untitled',
      author: author.isEmpty ? null : author,
      language: language.isEmpty ? null : language,
      spine: List.unmodifiable(chapters.map((chapter) => chapter.resource)),
      toc: List.unmodifiable(toc),
      resources: Map.unmodifiable(resources),
      chapters: List.unmodifiable(chapters),
      embeddedFonts: const {},
      warnings: const [],
    ),
    embeddedTitle: title.isEmpty ? null : title,
    cover: cover,
  );
}

Iterable<XmlElement> _children(XmlElement? element, String tag) =>
    element?.childElements.where(
      (e) => e.localName == tag && e.namespaceUri == element.namespaceUri,
    ) ??
    const <XmlElement>[];

XmlElement? _child(XmlElement? element, String tag) =>
    _children(element, tag).firstOrNull;

String _text(XmlElement? element) =>
    element?.innerText.replaceAll(_spaces, ' ').trim() ?? '';

String? _fragment(XmlElement? element) {
  final href =
      element?.getAttribute('href', namespaceUri: _xlinkNamespace) ??
      element?.getAttribute('href');
  if (href == null || href.length > 1 + 3 * 1024 || !href.startsWith('#')) {
    return null;
  }
  try {
    final id = decodeEpubFragment(href.substring(1));
    return admitsAnchorName(id) ? id : null;
  } on EpubPathError {
    return null;
  }
}

void _checkBlockText(int length) {
  if (length > 32 * 1024) {
    throw const CoreException.limitExceeded(
      'An FB2 block exceeds the text limit.',
    );
  }
}

String _imageAlt(XmlElement image) {
  final alt = image.getAttribute('alt') ?? '';
  _checkBlockText(alt.length);
  return alt;
}

List<EpubTextSpan> _inline(
  XmlElement element,
  List<EpubTextSpan> links,
  String? namespace,
) {
  final spans = <EpubTextSpan>[];
  var endsWithSpace = true;
  void add(String value, bool bold, bool italic, String? target) {
    var text = value.replaceAll(_spaces, ' ');
    if (endsWithSpace && text.startsWith(' ')) text = text.substring(1);
    if (text.isEmpty) return;
    endsWithSpace = text.endsWith(' ');
    final span = EpubTextSpan(
      text: text,
      bold: bold,
      italic: italic,
      link: target,
    );
    spans.add(span);
    if (target != null) links.add(span);
  }

  void walk(XmlNode node, bool bold, bool italic, String? target) {
    if (node case XmlElement(:final children)) {
      final tag = node.namespaceUri == namespace ? node.localName : null;
      final start = spans.length;
      if (tag == 'image') {
        add(_imageAlt(node), bold, italic, target);
      } else {
        final link = tag == 'a' ? _fragment(node) : target;
        for (final child in children) {
          walk(
            child,
            bold || tag == 'strong',
            italic || tag == 'emphasis',
            link,
          );
        }
      }
      final id = tag == null ? null : node.getAttribute('id');
      if (id != null && spans.length > start && admitsAnchorName(id)) {
        spans[start].anchorIds = [...spans[start].anchorIds, id];
      }
    } else if (node is XmlText || node is XmlCDATA) {
      add(node.value!, bold, italic, target);
    }
  }

  for (final child in element.children) {
    // A multi-paragraph title still has a separating space in the heading.
    if (element.namespaceUri == namespace &&
        element.localName == 'title' &&
        child is XmlElement &&
        !endsWithSpace) {
      spans.last.text += ' ';
      endsWithSpace = true;
    }
    walk(child, false, false, null);
  }
  if (spans.isNotEmpty) {
    spans.last.text = spans.last.text.trimRight();
    if (spans.last.text.isEmpty && spans.last.anchorIds.isEmpty) {
      spans.removeLast();
    }
  }
  return spans;
}
