/// EPUB container parsing: ZIP admission, OPF/spine/TOC, resources and
/// per-chapter normalization.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as image;
import 'package:xml/xml.dart';

import 'canonical.dart';
import 'css.dart';
import 'limits.dart';
import 'model.dart';
import 'normalize.dart';
import 'paths.dart';
import 'protection.dart';

/// Open an EPUB from bytes.
EpubBook openEpubBytes(
  Uint8List bytes, {
  EpubLimits limits = const EpubLimits(),
}) {
  final warnings = <String>[];
  final entries = _admittedEntries(bytes, limits, warnings);
  if (_protected(entries)) throw const EpubProtectedError();

  final mimetype = entries['mimetype'];
  if (mimetype == null) {
    warnings.add('EPUB archive has no mimetype entry');
  } else if (utf8.decode(mimetype.content, allowMalformed: true).trim() !=
      'application/epub+zip') {
    warnings.add('EPUB mimetype entry is not application/epub+zip');
  }

  final containerFile = entries['META-INF/container.xml'];
  if (containerFile == null) {
    throw const EpubFormatError('EPUB archive has no META-INF/container.xml');
  }
  final container = _parseXml(containerFile.content, 'META-INF/container.xml');
  final rootfile = container.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'rootfile')
      .firstOrNull;
  final opfPath = rootfile?.getAttribute('full-path');
  if (opfPath == null) {
    throw const EpubFormatError('EPUB container has no rootfile');
  }
  final canonicalOpfPath = canonicalEpubPath(opfPath);
  final opfFile = entries[canonicalOpfPath];
  if (opfFile == null) {
    throw EpubFormatError(
      'EPUB package document is missing: $canonicalOpfPath',
    );
  }
  final opf = _parseXml(opfFile.content, canonicalOpfPath);
  final opfDirectory = directoryOf(canonicalOpfPath);

  final metadata = opf.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'metadata')
      .firstOrNull;
  String? metadataValue(String localName) => metadata?.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == localName)
      .map((element) => element.innerText.trim())
      .firstOrNull;

  final manifestItems = <String, _ManifestItem>{};
  final manifest = opf.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'manifest')
      .firstOrNull;
  if (manifest != null) {
    for (final item in manifest.children.whereType<XmlElement>()) {
      if (item.name.local != 'item') continue;
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id == null || href == null) continue;
      manifestItems[id] = _ManifestItem(
        id: id,
        href: href,
        mediaType: item.getAttribute('media-type') ?? '',
      );
    }
  }
  final spineElement = opf.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'spine')
      .firstOrNull;
  final pageProgression =
      spineElement?.getAttribute('page-progression-direction')?.trim() == 'rtl'
      ? EpubDirection.rtl
      : EpubDirection.ltr;
  final spineItems = <String>[];
  if (spineElement != null) {
    for (final itemref in spineElement.children.whereType<XmlElement>()) {
      if (itemref.name.local != 'itemref') continue;
      final idref = itemref.getAttribute('idref');
      if (idref == null) continue;
      spineItems.add(idref);
    }
  }
  if (spineItems.isEmpty) {
    throw const EpubFormatError('EPUB package has an empty spine');
  }

  // Admit every manifest resource except content documents (which are parsed
  // separately) and the package document itself.
  final resources = <String, EpubResource>{};
  final stylesheets = <(String, CssStylesheet)>[];
  for (final item in manifestItems.values) {
    final resolved = _tryResolve(opfDirectory, item.href);
    if (resolved == null) {
      warnings.add('manifest item has an unusable href: ${item.href}');
      continue;
    }
    if (resolved == canonicalOpfPath) continue;
    final isContentDocument =
        item.mediaType == 'application/xhtml+xml' ||
        resolved.toLowerCase().endsWith('.xhtml') ||
        resolved.toLowerCase().endsWith('.html');
    final file = entries[resolved];
    if (file == null) {
      warnings.add('manifest item is missing from the archive: $resolved');
      continue;
    }
    if (item.mediaType == 'text/css') {
      final source = utf8.decode(
        file.read(limits.maxStyleSheetBytes, 'stylesheet bytes'),
        allowMalformed: true,
      );
      stylesheets.add((resolved, CssStylesheet.parse(source, limits)));
      continue;
    }
    if (isContentDocument) continue;
    if (resources.length >= limits.maxResources) {
      throw EpubLimitError('admitted resources', limits.maxResources);
    }
    var byteLimit = limits.maxEntryBytes;
    var kind = 'resource bytes';
    if (item.mediaType == 'image/svg+xml' ||
        item.mediaType == 'application/x-dtbncx+xml') {
      byteLimit = limits.maxMetadataBytes;
      kind = 'metadata bytes';
    } else if (item.mediaType.startsWith('image/')) {
      byteLimit = limits.maxImageBytes;
      kind = 'image bytes';
    } else if (item.mediaType.startsWith('font/') ||
        RegExp(
          r'\.(ttf|otf|woff2?)$',
          caseSensitive: false,
        ).hasMatch(resolved)) {
      byteLimit = limits.maxFontBytes;
      kind = 'font bytes';
    }
    resources[resolved] = EpubResource(
      path: resolved,
      mediaType: item.mediaType,
      bytes: file.read(byteLimit, kind),
    );
  }

  final allWarnings = [
    ...warnings,
    for (final (_, sheet) in stylesheets) ...sheet.warnings,
  ];

  final embeddedFonts = _resolveEmbeddedFonts(
    stylesheets,
    resources,
    allWarnings,
  );

  final toc = _parseToc(
    manifestItems: manifestItems,
    entries: entries,
    opfDirectory: opfDirectory,
    warnings: allWarnings,
    limits: limits,
  );
  final tocTitles = <String, String>{};
  void collectTitles(List<EpubTocEntry> entries) {
    for (final entry in entries) {
      // A title-only entry (a part heading with no target) contributes no
      // chapter title; an empty resource is not a chapter path.
      if (entry.resource.isNotEmpty) {
        tocTitles.putIfAbsent(entry.resource, () => entry.title);
      }
      collectTitles(entry.children);
    }
  }

  collectTitles(toc);

  final chapters = <EpubChapter>[];
  for (var spineIndex = 0; spineIndex < spineItems.length; spineIndex++) {
    final idref = spineItems[spineIndex];
    final item = manifestItems[idref];
    if (item == null) {
      throw EpubFormatError(
        'EPUB spine references unknown manifest id: $idref',
      );
    }
    final resolved = _tryResolve(opfDirectory, item.href);
    if (resolved == null) {
      throw EpubFormatError(
        'EPUB spine item has an unusable href: ${item.href}',
      );
    }
    final file = entries[resolved];
    if (file == null) {
      throw EpubFormatError('failed to read chapter: $resolved');
    }
    final xhtml = utf8.decode(
      file.read(limits.maxChapterBytes, 'chapter bytes'),
      allowMalformed: true,
    );
    final normalized = normalizeChapter(
      xhtml: xhtml,
      chapterPath: resolved,
      stylesheets: [for (final (_, sheet) in stylesheets) sheet],
      limits: limits,
    );
    allWarnings.addAll(normalized.warnings);
    final canonicalText = extractCanonicalText(normalized.nodes);
    final index = CanonicalIndex(canonicalText);
    _populateImageMetadata(normalized.nodes, resources, limits);
    chapters.add(
      EpubChapter(
        spine: spineIndex,
        resource: resolved,
        title: tocTitles[resolved] ?? '',
        blocks: normalized.nodes,
        canonicalText: canonicalText,
        anchors: normalized.anchors,
        scalarCount: index.scalarCount,
        writingMode: normalized.writingMode,
      ),
    );
  }

  return EpubBook(
    title: metadataValue('title') ?? '',
    author: metadataValue('creator'),
    language: metadataValue('language'),
    spine: [for (final chapter in chapters) chapter.resource],
    toc: toc,
    resources: resources,
    chapters: chapters,
    embeddedFonts: embeddedFonts,
    warnings: allWarnings,
    pageProgression: pageProgression,
  );
}

/// Package metadata and the cover image, read without parsing any chapter.
class EpubInspection {
  const EpubInspection({
    required this.title,
    required this.author,
    required this.coverPath,
    required this.coverMediaType,
    required this.cover,
    this.contributors = const [],
    this.identifiers = const [],
    this.subjects = const [],
    this.language,
    this.edition,
    this.volume,
    this.series,
    this.isProtected = false,
  });

  final bool isProtected;
  final List<String> contributors;
  final List<String> identifiers;

  /// Each `dc:subject`, in document order.
  final List<String> subjects;
  final String? language;
  final String? edition;
  final String? volume;

  /// The series the package says the book belongs to (RFD 24): each EPUB 3
  /// collection of type series, then calibre's series, in document order;
  /// null when OPF metadata is missing or could not be read.
  final List<EpubSeries>? series;

  /// `dc:title`, or null when the package has none.
  final String? title;

  /// The first `dc:creator`, or null.
  final String? author;

  /// Canonical archive path of the cover image, or null.
  final String? coverPath;
  final String? coverMediaType;

  /// The cover image's admitted bytes, still encoded.
  final Uint8List? cover;
}

/// Read an EPUB's title, author and cover for the library without parsing
/// its chapters. The archive passes the same admission rules as
/// [openEpubBytes].
///
/// The cover is the manifest item with the `cover-image` property (EPUB 3),
/// else the item named by `<meta name="cover" content="…">` (EPUB 2). An image
/// over [EpubLimits.maxImageBytes], or one that is not an image, is ignored.
/// With [includeCover] false, the cover is not read.
EpubInspection inspectEpubBytes(
  Uint8List bytes, {
  EpubLimits limits = const EpubLimits(),
  bool includeCover = true,
}) {
  final entries = _admittedEntries(bytes, limits, <String>[]);
  final isProtected = _protected(entries);
  try {
    return _inspectEntries(entries, limits, isProtected, includeCover);
  } on EpubFormatError {
    if (!isProtected) rethrow;
  } on EpubProtectedError {
    if (!isProtected) rethrow;
  }
  return const EpubInspection(
    title: null,
    author: null,
    coverPath: null,
    coverMediaType: null,
    cover: null,
    isProtected: true,
  );
}

bool _protected(Map<String, _EpubEntry> entries) =>
    entries.values.any((entry) => entry.file.flags & 1 != 0) ||
    epubHasProtection(
      encryption: entries['META-INF/encryption.xml']?.content,
      rights: entries['META-INF/rights.xml']?.content,
      license: entries['META-INF/license.lcpl']?.content,
    );

EpubInspection _inspectEntries(
  Map<String, _EpubEntry> entries,
  EpubLimits limits,
  bool isProtected,
  bool includeCover,
) {
  final containerFile = entries['META-INF/container.xml'];
  if (containerFile == null) {
    throw const EpubFormatError('EPUB archive has no META-INF/container.xml');
  }
  final opfPath = epubPackagePath(containerFile.content);
  final opfFile = entries[opfPath];
  if (opfFile == null) {
    throw EpubFormatError('EPUB package document is missing: $opfPath');
  }
  final package = inspectEpubPackage(opfFile.content, opfPath);
  String? coverPath;
  String? coverMediaType;
  Uint8List? cover;
  final file = switch (includeCover ? package.coverPath : null) {
    final path? => entries[path],
    null => null,
  };
  if (file != null &&
      file.file.flags & 1 == 0 &&
      file.size <= limits.maxImageBytes &&
      (package.coverMediaType != 'image/svg+xml' ||
          file.size <= limits.maxMetadataBytes)) {
    try {
      if (!epubResourceIsEncrypted(
        entries['META-INF/encryption.xml']?.content,
        package.coverPath!,
      )) {
        cover = file.read(limits.maxImageBytes, 'image bytes');
        coverPath = package.coverPath;
        coverMediaType = package.coverMediaType;
      }
    } on EpubFormatError {
      if (!isProtected) rethrow;
    } on EpubProtectedError {
      if (!isProtected) rethrow;
    }
  }
  return EpubInspection(
    isProtected: isProtected,
    title: package.title,
    author: package.author,
    contributors: package.contributors,
    identifiers: package.identifiers,
    subjects: package.subjects,
    language: package.language,
    edition: package.edition,
    volume: package.volume,
    series: package.series,
    coverPath: coverPath,
    coverMediaType: coverMediaType,
    cover: cover,
  );
}

/// What a package document says about its book for the library: the part of
/// [inspectEpubBytes] that needs only the package document, for a reader that
/// fetches the cover image itself.
class EpubPackageInspection {
  const EpubPackageInspection({
    required this.title,
    required this.author,
    required this.coverPath,
    required this.coverMediaType,
    this.contributors = const [],
    this.identifiers = const [],
    this.subjects = const [],
    this.language,
    this.edition,
    this.volume,
    this.series = const [],
  });

  final List<String> contributors;
  final List<String> identifiers;

  /// Each `dc:subject`, in document order.
  final List<String> subjects;
  final String? language;
  final String? edition;
  final String? volume;

  /// The series the package says the book belongs to (RFD 24): each EPUB 3
  /// collection of type series, then calibre's series, in document order;
  /// null when the package has no OPF metadata element.
  final List<EpubSeries>? series;

  /// `dc:title`, or null when the package has none.
  final String? title;

  /// The first `dc:creator`, or null.
  final String? author;

  /// Canonical archive path of the manifest's cover image, or null when the
  /// manifest names none or names one that is not an image.
  final String? coverPath;
  final String? coverMediaType;
}

/// The canonical archive path of the package document that
/// `META-INF/container.xml` ([containerXml]) names.
String epubPackagePath(List<int> containerXml) {
  final container = _parseXml(containerXml, 'META-INF/container.xml');
  final opfPath = container.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'rootfile')
      .firstOrNull
      ?.getAttribute('full-path');
  if (opfPath == null) {
    throw const EpubFormatError('EPUB container has no rootfile');
  }
  return canonicalEpubPath(opfPath);
}

/// Title, author and cover image of the package document [opf] stored at
/// the canonical archive path [opfPath].
///
/// The cover is the manifest item with the `cover-image` property (EPUB 3),
/// else the item named by `<meta name="cover" content="…">` (EPUB 2).
EpubPackageInspection inspectEpubPackage(List<int> opf, String opfPath) {
  final document = _parseXml(opf, opfPath);
  final package = document.children.whereType<XmlElement>().firstOrNull;
  final namespace = package?.name.namespaceUri;
  // Older books sometimes omit the OPF namespace or metadata. Still require
  // a package root, not similarly named elements in unrelated XML.
  if (package == null ||
      package.name.local != 'package' ||
      (namespace != null && namespace != _opfNamespace)) {
    throw EpubFormatError('EPUB XML at $opfPath is not an OPF package');
  }
  XmlElement? packageChild(String local) => package.childElements
      .where((e) => e.name.local == local && e.name.namespaceUri == namespace)
      .firstOrNull;
  final metadata = packageChild('metadata');
  final manifest = packageChild('manifest');
  if ((namespace == null || metadata == null) &&
      (manifest == null || packageChild('spine') == null)) {
    throw EpubFormatError('EPUB XML at $opfPath is not an OPF package');
  }
  final fields = metadata?.descendants.whereType<XmlElement>() ?? const [];
  String? metadataValue(String local) {
    final value = fields
        .where((e) => e.name.local == local)
        .firstOrNull
        ?.innerText;
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  final items = manifest == null
      ? const <XmlElement>[]
      : manifest.children
            .whereType<XmlElement>()
            .where((element) => element.name.local == 'item')
            .toList();
  final legacyCoverId = fields
      .where(
        (element) =>
            element.name.local == 'meta' &&
            element.getAttribute('name') == 'cover',
      )
      .map((element) => element.getAttribute('content'))
      .firstOrNull;
  final coverItem =
      items
          .where(
            (item) => (item.getAttribute('properties') ?? '')
                .split(RegExp(r'\s+'))
                .contains('cover-image'),
          )
          .firstOrNull ??
      items
          .where((item) => item.getAttribute('id') == legacyCoverId)
          .firstOrNull;
  final href = coverItem?.getAttribute('href');
  final mediaType = coverItem?.getAttribute('media-type') ?? '';
  final coverPath = href != null && mediaType.startsWith('image/')
      ? _tryResolve(directoryOf(opfPath), href)
      : null;
  return EpubPackageInspection(
    title: metadataValue('title'),
    author: metadataValue('creator'),
    contributors: List.unmodifiable(
      fields
          .where((e) => e.name.local == 'creator')
          .map((e) => e.innerText.trim())
          .where((e) => e.isNotEmpty),
    ),
    // Only the package's own Dublin Core identifiers name this publication:
    // one nested under another element, such as a related work, does not.
    // OEBPS 1 packages hold theirs in a dc-metadata element.
    identifiers: List.unmodifiable([
      for (final parent in [
        ?metadata,
        ...?metadata?.childElements.where(
          (e) =>
              e.name.local == 'dc-metadata' && e.name.namespaceUri == namespace,
        ),
      ])
        for (final e in parent.childElements)
          if (e.name.local == 'identifier' &&
              e.name.namespaceUri == 'http://purl.org/dc/elements/1.1/' &&
              e.innerText.trim().isNotEmpty)
            e.innerText.trim(),
    ]),
    subjects: List.unmodifiable(
      fields
          .where(
            (e) =>
                e.name.local == 'subject' &&
                e.name.namespaceUri == 'http://purl.org/dc/elements/1.1/',
          )
          .map((e) => e.innerText.trim())
          .where((e) => e.isNotEmpty),
    ),
    language: metadataValue('language'),
    edition: _publicationMeta(metadata, {'schema:bookEdition', 'edition'}),
    volume: _publicationMeta(metadata, {'volume'}),
    series: metadata == null ? null : _series(package, metadata, opfPath),
    coverPath: coverPath,
    coverMediaType: coverPath == null ? null : mediaType,
  );
}

const _opfNamespace = 'http://www.idpf.org/2007/opf';

/// Where an EPUB's series assertion comes from.
enum EpubSeriesSource { epub3, calibre }

/// One series a package says its book belongs to, as written: [position] is
/// the raw `group-position` or `calibre:series_index`, unparsed, because the
/// two use different conventions (RFD 24).
final class EpubSeries {
  const EpubSeries(this.source, this.name, {this.position, this.identifier});

  final EpubSeriesSource source;
  final String name;
  final String? position;

  /// The EPUB 3 collection's `dcterms:identifier` refinement.
  final String? identifier;

  @override
  bool operator ==(Object other) =>
      other is EpubSeries &&
      other.source == source &&
      other.name == name &&
      other.position == position &&
      other.identifier == identifier;

  @override
  int get hashCode => Object.hash(source, name, position, identifier);

  @override
  String toString() => 'EpubSeries($source, $name, $position, $identifier)';
}

/// Most series one package keeps.
const maxEpubSeries = 8;

/// Longest series name or identifier kept, in Unicode code points; a longer name is
/// left out, a longer identifier dropped.
const maxEpubSeriesText = 256;

/// Longest raw position kept, in Unicode code points; a longer one is dropped and the
/// series kept without a position.
const maxEpubSeriesPosition = 32;

/// The package's series (RFD 24): each top-level `belongs-to-collection`
/// refined by `collection-type` series, with its own `group-position` and
/// Dublin Core `identifier`, then `calibre:series` with
/// `calibre:series_index`. Only direct `meta` children of [metadata] in the
/// package's namespace count, including when the package has no namespace.
/// A set, an untyped collection, a collection type in a custom scheme and a
/// collection that refines another, a parent collection, are not series.
/// Blank names are ignored; a blank or overlong position keeps the name.
List<EpubSeries> _series(
  XmlElement package,
  XmlElement metadata,
  String opfPath,
) {
  const metaVocabulary = 'http://idpf.org/epub/vocab/package/meta/#';
  const dcterms = 'http://purl.org/dc/terms/';
  final namespace = package.name.namespaceUri;
  final metas = metadata.childElements
      .where((e) => e.name.local == 'meta' && e.name.namespaceUri == namespace)
      .toList();
  // Property prefixes: the reserved dcterms, then the package's own.
  final prefixes = {'dcterms': dcterms};
  final declared = (package.getAttribute('prefix') ?? '').trim().split(
    RegExp(r'\s+'),
  );
  for (var i = 0; i + 1 < declared.length; i += 2) {
    if (declared[i].endsWith(':') && declared[i].length > 1) {
      prefixes[declared[i].substring(0, declared[i].length - 1)] =
          declared[i + 1];
    }
  }
  // One of the four properties series use, as a fixed key, or null: no
  // other property is resolved, refined or kept.
  String? property(XmlElement e) {
    final raw = e.getAttribute('property')?.trim();
    if (raw == null || raw.isEmpty) return null;
    final colon = raw.indexOf(':');
    final (vocabulary, local) = colon < 0
        ? (metaVocabulary, raw)
        : (prefixes[raw.substring(0, colon)], raw.substring(colon + 1));
    return switch ((vocabulary, local)) {
      (metaVocabulary, 'belongs-to-collection') => 'belongs-to-collection',
      (metaVocabulary, 'collection-type') => 'collection-type',
      (metaVocabulary, 'group-position') => 'group-position',
      (dcterms, 'identifier') => 'identifier',
      _ => null,
    };
  }

  String? text(XmlElement e, int limit) {
    final value = (e.getAttribute('content') ?? e.innerText)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return value.isEmpty || value.runes.length > limit ? null : value;
  }

  // The id a refinement names in this package document, or null.
  String? refined(String refines) {
    try {
      if (refines.startsWith('#')) {
        return decodeEpubFragment(refines.substring(1));
      }
      final target = resolveEpubReference(directoryOf(opfPath), refines);
      return target.path == opfPath ? target.fragment : null;
    } on EpubPathError {
      return null;
    }
  }

  final refinements = <String, Map<String, String?>>{};
  for (final meta in metas) {
    final refines = meta.getAttribute('refines');
    final name = property(meta);
    if (refines == null || name == null) continue;
    final id = refined(refines);
    if (id == null || id.isEmpty) continue;
    // A collection type in a scheme of its own is not the built-in type.
    if (name == 'collection-type' && meta.getAttribute('scheme') != null) {
      continue;
    }
    final limit = name == 'group-position'
        ? maxEpubSeriesPosition
        : maxEpubSeriesText;
    // The first refinement of a property counts, as for any metadata value.
    (refinements[id] ??= {}).putIfAbsent(name, () => text(meta, limit));
  }
  final series = <EpubSeries>[];
  for (final meta in metas) {
    if (property(meta) != 'belongs-to-collection' ||
        meta.getAttribute('refines') != null) {
      continue;
    }
    final refined = refinements[meta.getAttribute('id')] ?? const {};
    final name = text(meta, maxEpubSeriesText);
    if (name == null || refined['collection-type'] != 'series') {
      continue;
    }
    series.add(
      EpubSeries(
        EpubSeriesSource.epub3,
        name,
        position: refined['group-position'],
        identifier: refined['identifier'],
      ),
    );
  }
  String? calibre(String key, int limit) {
    for (final meta in metas) {
      if (meta.getAttribute('name') == key) return text(meta, limit);
    }
    return null;
  }

  if (calibre('calibre:series', maxEpubSeriesText) case final name?) {
    series.add(
      EpubSeries(
        EpubSeriesSource.calibre,
        name,
        position: calibre('calibre:series_index', maxEpubSeriesPosition),
      ),
    );
  }
  return List.unmodifiable(series.take(maxEpubSeries));
}

String? _publicationMeta(XmlElement? metadata, Set<String> names) {
  for (final element
      in metadata?.descendants.whereType<XmlElement>() ??
          const <XmlElement>[]) {
    if (element.name.local != 'meta' ||
        !names.contains(
          element.getAttribute('property') ?? element.getAttribute('name'),
        )) {
      continue;
    }
    final value = (element.getAttribute('content') ?? element.innerText).trim();
    if (value.isNotEmpty) return value;
  }
  return null;
}

/// Decode the archive and apply the entry-count, entry-size, aggregate-size,
/// compression-ratio and duplicate-name admission rules.
Map<String, _EpubEntry> _admittedEntries(
  Uint8List bytes,
  EpubLimits limits,
  List<String> warnings,
) {
  // ZipDecoder eagerly inflates Unix symlink entries. Read the directory
  // directly so no payload is inflated before the size/ratio admission pass.
  _detectDuplicateEntries(bytes, limits, warnings);
  final archive = ZipDirectory();
  try {
    archive.read(InputMemoryStream(bytes));
  } catch (error) {
    throw EpubFormatError('failed to read EPUB archive: $error');
  }
  if (archive.fileHeaders.length > limits.maxArchiveEntries) {
    throw EpubLimitError(
      'archive entries',
      limits.maxArchiveEntries,
      archive.fileHeaders.length,
    );
  }
  final entries = <String, _EpubEntry>{};
  for (final header in archive.fileHeaders) {
    final file = header.file!;
    final name = file.filename;
    if (name.endsWith('/') || name.endsWith('\\')) continue;
    if (entries.containsKey(name)) {
      throw EpubFormatError('duplicate EPUB archive entry: $name');
    }
    if (file.uncompressedSize > limits.maxEntryBytes) {
      throw EpubLimitError(
        'archive entry bytes',
        limits.maxEntryBytes,
        file.uncompressedSize,
      );
    }
    if (header.compressionMethod != 0 && header.compressionMethod != 8) {
      throw EpubFormatError('unsupported EPUB ZIP encoding: $name');
    }
    entries[name] = _EpubEntry(file, limits);
  }
  final totalUncompressed = entries.values.fold<int>(
    0,
    (sum, file) => sum + file.size,
  );
  if (totalUncompressed > limits.maxTotalUncompressedBytes) {
    throw EpubLimitError(
      'archive uncompressed bytes',
      limits.maxTotalUncompressedBytes,
      totalUncompressed,
    );
  }
  if (bytes.isNotEmpty &&
      totalUncompressed > bytes.length * limits.maxCompressionRatio) {
    throw EpubLimitError(
      'archive compression ratio',
      limits.maxCompressionRatio,
      totalUncompressed ~/ bytes.length,
    );
  }

  return entries;
}

/// One lazy entry; reads stream inflate output into a single bounded buffer.
/// Encoded images remain in memory for Flutter, but the ZIP decoder never
/// accumulates a second, unbounded copy before applying admission limits.
class _EpubEntry {
  _EpubEntry(this.file, this.limits);

  final ZipFile file;
  final EpubLimits limits;
  int get size => file.uncompressedSize;
  Uint8List get content => read(limits.maxMetadataBytes, 'metadata bytes');

  Uint8List read(int limit, String kind) {
    if (size > limit) throw EpubLimitError(kind, limit, size);
    if (file.flags & 1 != 0) throw const EpubProtectedError();
    final output = OutputMemoryStream(size: size);
    try {
      // archive >=4.5 bounds every output write by the declared ZIP size,
      // including on the native streaming path, and restores the read cursor.
      file.decompress(output);
      if (output.length != size) {
        throw EpubFormatError(
          'incorrect EPUB ZIP entry size: ${file.filename}',
        );
      }
      return output.getBytes();
    } on EpubFormatError {
      rethrow;
    } catch (error) {
      throw EpubFormatError(
        'failed to read EPUB entry ${file.filename}: $error',
      );
    }
  }
}

/// Bounded ZIP central-directory scan that rejects duplicate entry names.
///
/// The `archive` package de-duplicates entries while decoding, so the
/// admission rule must be enforced from the raw bytes, as the former Rust
/// reader did. ZIP64 end-of-central-directory records are supported; an
/// unreadable directory is reported as a warning rather than guessed at.
void _detectDuplicateEntries(
  Uint8List bytes,
  EpubLimits limits,
  List<String> warnings,
) {
  final eocd = _findEndOfCentralDirectory(bytes);
  if (eocd < 0) {
    warnings.add('ZIP end-of-central-directory record not found');
    return;
  }
  int u16(int offset) => bytes[offset] | (bytes[offset + 1] << 8);
  int u32(int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);
  var entryCount = u16(eocd + 10);
  var directoryOffset = u32(eocd + 16);
  if (entryCount == 0xFFFF || directoryOffset == 0xFFFFFFFF) {
    final locator = _findZip64Locator(bytes, eocd);
    if (locator < 0) {
      warnings.add('ZIP64 directory without a locator; duplicate scan skipped');
      return;
    }
    final zip64 = _u64(bytes, locator + 8);
    if (zip64 == null || zip64 + 56 > bytes.length) {
      warnings.add('ZIP64 end-of-central-directory is out of range');
      return;
    }
    entryCount = _u64(bytes, zip64 + 32) ?? entryCount;
    directoryOffset = _u64(bytes, zip64 + 48) ?? directoryOffset;
  }
  if (entryCount > limits.maxArchiveEntries) {
    throw EpubLimitError(
      'archive entries',
      limits.maxArchiveEntries,
      entryCount,
    );
  }
  final names = <String>{};
  var offset = directoryOffset;
  for (var index = 0; index < entryCount; index++) {
    if (offset + 46 > bytes.length ||
        bytes[offset] != 0x50 ||
        bytes[offset + 1] != 0x4B ||
        bytes[offset + 2] != 0x01 ||
        bytes[offset + 3] != 0x02) {
      warnings.add('ZIP central directory ended early; duplicate scan partial');
      return;
    }
    final nameLength = u16(offset + 28);
    final extraLength = u16(offset + 30);
    final commentLength = u16(offset + 32);
    final nameStart = offset + 46;
    if (nameStart + nameLength > bytes.length) {
      warnings.add('ZIP central directory name is out of range');
      return;
    }
    final name = utf8.decode(
      bytes.sublist(nameStart, nameStart + nameLength),
      allowMalformed: true,
    );
    if (!names.add(name)) {
      throw EpubFormatError('duplicate EPUB archive entry: $name');
    }
    offset = nameStart + nameLength + extraLength + commentLength;
  }
}

int _findEndOfCentralDirectory(Uint8List bytes) {
  if (bytes.length < 22) return -1;
  final start = bytes.length - 22 - 0xFFFF;
  for (
    var offset = bytes.length - 22;
    offset >= (start < 0 ? 0 : start);
    offset--
  ) {
    if (bytes[offset] == 0x50 &&
        bytes[offset + 1] == 0x4B &&
        bytes[offset + 2] == 0x05 &&
        bytes[offset + 3] == 0x06) {
      return offset;
    }
  }
  return -1;
}

int _findZip64Locator(Uint8List bytes, int eocd) {
  final offset = eocd - 20;
  if (offset < 0) return -1;
  if (bytes[offset] == 0x50 &&
      bytes[offset + 1] == 0x4B &&
      bytes[offset + 2] == 0x06 &&
      bytes[offset + 3] == 0x07) {
    return offset;
  }
  return -1;
}

int? _u64(Uint8List bytes, int offset) {
  if (offset + 8 > bytes.length) return null;
  var value = 0;
  for (var index = 7; index >= 0; index--) {
    value = value * 256 + bytes[offset + index];
  }
  return value;
}

class _ManifestItem {
  const _ManifestItem({
    required this.id,
    required this.href,
    required this.mediaType,
  });

  final String id;
  final String href;
  final String mediaType;
}

String? _tryResolve(String baseDirectory, String reference) {
  try {
    return resolveEpubReference(baseDirectory, reference).path;
  } on EpubPathError {
    return null;
  }
}

XmlDocument _parseXml(List<int> bytes, String path) {
  final source = utf8.decode(bytes, allowMalformed: true);
  try {
    return XmlDocument.parse(source);
  } on XmlException catch (error) {
    throw EpubFormatError(
      'failed to parse EPUB XML at $path: ${error.message}',
    );
  }
}

Map<String, String> _resolveEmbeddedFonts(
  List<(String, CssStylesheet)> stylesheets,
  Map<String, EpubResource> resources,
  List<String> warnings,
) {
  final fonts = <String, String>{};
  for (final (path, sheet) in stylesheets) {
    final directory = directoryOf(path);
    for (final face in sheet.fontFaces) {
      for (final source in face.sources) {
        final resolved = _tryResolve(directory, source);
        if (resolved == null) continue;
        final resource = resources[resolved];
        if (resource == null) {
          warnings.add('embedded font is missing: $resolved');
          continue;
        }
        final lower = resolved.toLowerCase();
        if (lower.endsWith('.woff') || lower.endsWith('.woff2')) {
          warnings.add(
            'embedded font format is not loadable by Flutter: $resolved '
            '(WOFF/WOFF2 are not supported; TTF/OTF are)',
          );
          continue;
        }
        fonts.putIfAbsent(face.family, () => resolved);
        break;
      }
    }
  }
  return fonts;
}

void _populateImageMetadata(
  List<EpubContentNode> nodes,
  Map<String, EpubResource> resources,
  EpubLimits limits,
) {
  void visit(EpubContentNode node) {
    switch (node) {
      case EpubImage image:
        final resource = resources[image.src];
        if (resource == null) return;
        final size = _imageIntrinsicSize(resource, limits);
        if (size != null) {
          image.intrinsicSize = size;
        }
      case EpubBlockQuote(:final children):
      case EpubFigure(:final children):
        for (final child in children) {
          visit(child);
        }
      case EpubTable(:final rowGroups):
        for (final group in rowGroups) {
          for (final row in group.rows) {
            for (final cell in row.cells) {
              for (final child in cell.children) {
                visit(child);
              }
            }
          }
        }
      case EpubHeading() ||
          EpubParagraph() ||
          EpubMathNode() ||
          EpubUnorderedList() ||
          EpubOrderedList() ||
          EpubCodeBlock() ||
          EpubHorizontalRule():
        break;
    }
  }

  for (final node in nodes) {
    visit(node);
  }
}

EpubImageSize? _imageIntrinsicSize(EpubResource resource, EpubLimits limits) {
  if (resource.byteLength > limits.maxImageBytes) return null;
  final bytes = resource.bytes is Uint8List
      ? resource.bytes as Uint8List
      : Uint8List.fromList(resource.bytes);
  try {
    final decoder = image.findDecoderForData(bytes);
    if (decoder != null) {
      final info = decoder.startDecode(bytes);
      if (info != null) {
        final width = info.width;
        final height = info.height;
        if (width <= 0 || height <= 0) return null;
        if (width * height > limits.maxImagePixels) {
          throw EpubLimitError(
            'image pixels',
            limits.maxImagePixels,
            width * height,
          );
        }
        return EpubImageSize(width, height);
      }
    }
  } catch (error) {
    if (error is EpubLimitError) rethrow;
    return null;
  }
  // SVG: read width/height or viewBox from the root element.
  final text = utf8.decode(bytes, allowMalformed: true);
  if (!text.contains('<svg')) return null;
  try {
    final document = XmlDocument.parse(text);
    final root = document.rootElement;
    double? dimension(String name) {
      final raw = root.getAttribute(name);
      if (raw == null) return null;
      return _svgLength(raw);
    }

    var width = dimension('width');
    var height = dimension('height');
    final viewBox = root.getAttribute('viewBox');
    List<double>? box;
    if (viewBox != null) {
      final parts = viewBox
          .split(RegExp(r'[\s,]+'))
          .where((value) => value.isNotEmpty)
          .map(double.tryParse)
          .toList();
      if (parts.length == 4 && parts.every((value) => value != null)) {
        box = [for (final value in parts) value!];
      }
    }
    if (width != null && height == null && box != null) {
      height = box[3] * width / box[2];
    } else if (height != null && width == null && box != null) {
      width = box[2] * height / box[3];
    } else if (width == null && height == null && box != null) {
      width = box[2];
      height = box[3];
    }
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    if (width * height > limits.maxImagePixels) {
      throw EpubLimitError(
        'image pixels',
        limits.maxImagePixels,
        (width * height).round(),
      );
    }
    return EpubImageSize(width.round(), height.round());
  } on XmlException {
    return null;
  }
}

double? _svgLength(String raw) {
  final value = raw.trim().toLowerCase();
  final match = RegExp(r'^([0-9.]+)(px|pt|in|cm|mm|pc)?$').firstMatch(value);
  if (match == null) return null;
  final number = double.tryParse(match.group(1)!);
  if (number == null) return null;
  return switch (match.group(2)) {
    null || 'px' => number,
    'pt' => number * 96.0 / 72.0,
    'in' => number * 96.0,
    'cm' => number * 96.0 / 2.54,
    'mm' => number * 96.0 / 25.4,
    'pc' => number * 16.0,
    _ => null,
  };
}

List<EpubTocEntry> _parseToc({
  required Map<String, _ManifestItem> manifestItems,
  required Map<String, _EpubEntry> entries,
  required String opfDirectory,
  required List<String> warnings,
  required EpubLimits limits,
}) {
  // The production parser tries an NCX first (EPUB 2): the manifest item whose
  // media type is the NCX type — there is no `.ncx` suffix rule — and only
  // then an EPUB 3 nav document. A book whose two navigation documents
  // disagree therefore shows the NCX's table of contents, like the retained
  // reader. The production manifest is a HashMap, so its candidate is an
  // arbitrary one; this port takes the first in manifest order, a documented
  // deterministic superset of that behaviour.
  final ncxItem = manifestItems.values
      .where((item) => item.mediaType == 'application/x-dtbncx+xml')
      .firstOrNull;
  if (ncxItem != null) {
    final path = _tryResolve(opfDirectory, ncxItem.href);
    final file = path == null ? null : entries[path];
    if (path != null && file != null) {
      // Non-null means the NCX is usable: parseable XML with a `<navMap>` and
      // every entry's src resolved, even when it has no points. `null` —
      // unparseable XML here, a missing `<navMap>`, or any entry whose src
      // fails to resolve — falls through to the nav document, like the
      // production `if let Ok(entries)` guard. (The retained TOC reader
      // validates a selected NCX's UTF-8 and lexically inspectable XML — a
      // tolerant shape walk under byte/depth/text limits — and fails the whole
      // book on that read; structural mismatches that pass the inspection only
      // fail the candidate's own parse and fall through. This package reads
      // the NCX without that gate, so an unparseable one reaches this fallback
      // with a warning instead.)
      final toc = _parseNcx(file.content, path, warnings);
      if (toc != null) return toc;
    }
  }
  // The production nav heuristic is the manifest id containing "nav"
  // (case-sensitive substring), not the `properties="nav"` attribute.
  final navItem = manifestItems.values
      .where(
        (item) =>
            item.mediaType == 'application/xhtml+xml' &&
            item.id.contains('nav'),
      )
      .firstOrNull;
  if (navItem != null) {
    final path = _tryResolve(opfDirectory, navItem.href);
    final file = path == null ? null : entries[path];
    if (path != null && file != null) {
      return _parseNavDocument(
        file.read(limits.maxChapterBytes, 'chapter bytes'),
        path,
        warnings,
      );
    }
  }
  return const [];
}

List<EpubTocEntry> _parseNavDocument(
  List<int> bytes,
  String path,
  List<String> warnings,
) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
  } on XmlException catch (error) {
    warnings.add(
      'failed to parse EPUB nav document at $path: ${error.message}',
    );
    return const [];
  }
  final directory = directoryOf(path);
  // The production parser takes the first `<nav>` element in document order;
  // it does not prefer one by `epub:type`, `type` or `role`.
  final tocNav = document.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'nav')
      .firstOrNull;
  if (tocNav == null) return const [];
  // The `<ol>` is the first one among the nav's descendants, not only its
  // direct children.
  final list = tocNav.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'ol')
      .firstOrNull;
  if (list == null) return const [];
  // One unusable href abandons this candidate's whole table of contents (the
  // production `parse_nav_ol` propagates the resolution error through `?`),
  // and the nav document is the last candidate, so the book keeps no table of
  // contents. The warning keeps the divergence visible; the production parser
  // falls through silently.
  try {
    return _parseNavList(list, directory, warnings);
  } on _UnusableTocEntry catch (error) {
    warnings.add('nav entry has an unusable href: ${error.source}');
    return const [];
  }
}

/// One level of an EPUB 3 nav list.
///
/// The shape follows the production `parse_nav_ol`: a part heading keeps its
/// own entry (a `<span>` title with no `<a>`, an empty target) and its nested
/// list becomes its children, so the authored depth survives into the contents
/// rows. The title is the link's own first text child, falling back to the
/// list item's `<span>`, matching the production extraction.
///
/// A link whose href fails to resolve aborts the whole candidate — the
/// production `parse_nav_ol` propagates the error through `?` before pushing
/// any entry, so already-parsed siblings are discarded too. A missing href
/// attribute is not an error: the entry keeps its empty target like the
/// production `unwrap_or_default`, and only a link element's own attribute is
/// resolved.
List<EpubTocEntry> _parseNavList(
  XmlElement list,
  String directory,
  List<String> warnings,
) {
  final entries = <EpubTocEntry>[];
  for (final item in list.children.whereType<XmlElement>()) {
    if (item.name.local != 'li') continue;
    final anchor = item.children
        .whereType<XmlElement>()
        .where((element) => element.name.local == 'a')
        .firstOrNull;
    final span = item.children
        .whereType<XmlElement>()
        .where((element) => element.name.local == 'span')
        .firstOrNull;
    final title = (_firstTextChild(anchor) ?? _firstTextChild(span) ?? '')
        .trim();
    // The production parser resolves the href before the nested list, so one
    // bad href is reported even when a child also fails.
    final href = anchor == null ? null : _attributeByLocalName(anchor, 'href');
    var resource = '';
    String? fragment;
    if (href != null) {
      try {
        final resolved = resolveEpubReference(directory, href);
        resource = resolved.path;
        fragment = resolved.fragment;
      } on EpubPathError catch (error) {
        throw _UnusableTocEntry(href, error);
      }
    }
    final nested = item.children
        .whereType<XmlElement>()
        .where((element) => element.name.local == 'ol')
        .firstOrNull;
    final children = nested == null
        ? const <EpubTocEntry>[]
        : _parseNavList(nested, directory, warnings);
    if (title.isEmpty && resource.isEmpty && children.isEmpty) continue;
    entries.add(
      EpubTocEntry(
        title: title,
        resource: resource,
        fragment: fragment,
        children: children,
      ),
    );
  }
  return entries;
}

/// A table-of-contents entry whose href the reference resolver rejected.
///
/// The production `parse_ncx_toc`/`parse_nav_ol` propagate such a resolution
/// error through `?`, abandoning that candidate's whole table of contents so
/// the caller falls to the next navigation document; the port raises this
/// instead of keeping the entry with an empty target.
class _UnusableTocEntry implements Exception {
  const _UnusableTocEntry(this.source, this.error);

  /// The unresolved href or src attribute value.
  final String source;

  final EpubPathError error;
}

/// The element's own text: its leading text run, when it starts with text.
///
/// The production `Node::text` returns an element's text only when the first
/// child node is text (a later text child after an element or comment does not
/// count), and the production parser coalesces the adjacent text and CDATA
/// chunks of that leading run into one node, so `A<![CDATA[B]]>C` is `ABC`
/// while `<em/>Later` is no text at all. A CDATA section is text to the
/// production parser, so it counts here too. An existing run is returned even
/// when it is empty — the production link text is `Some("")` there, so the
/// list item's `<span>` fallback does not trigger; `null` means the element
/// starts with a non-text node.
String? _firstTextChild(XmlElement? element) {
  if (element == null) return null;
  final run = StringBuffer();
  var found = false;
  for (final child in element.children) {
    if (child is XmlText) {
      found = true;
      run.write(child.value);
    } else if (child is XmlCDATA) {
      found = true;
      run.write(child.value);
    } else {
      break;
    }
  }
  return found ? run.toString() : null;
}

/// The element's first attribute whose local name is [local], ignoring
/// namespace declarations.
///
/// The production `Node::attribute` matches by local name when called without
/// a namespace (the roxmltree 0.21 `attribute_node` rule), so a declared-prefix
/// attribute like `x:href` is the entry's target too, taken in attribute order.
/// Namespace declarations are not attributes to the production parser, so
/// `xmlns:href` never matches; this port skips the `xmlns:` prefix the Dart XML
/// reader reports them with.
String? _attributeByLocalName(XmlElement element, String local) {
  for (final attribute in element.attributes) {
    if (attribute.name.prefix == 'xmlns') continue;
    if (attribute.name.local == local) return attribute.value;
  }
  return null;
}

/// Parses an NCX table of contents.
///
/// Returns `null` — never a non-null empty list — when the NCX is unusable and
/// the caller must fall back to a nav document: XML this package cannot parse,
/// a document without a `<navMap>`, or any entry whose src fails to resolve.
/// (The retained parser reaches the fall-through differently: structural
/// mismatches that pass its tolerant shape inspection fail only the
/// candidate's own `roxmltree` parse and fall through, while a read its
/// inspection rejects — non-UTF-8 bytes, lexical errors or limit violations —
/// fails the whole book before any TOC parse. This package has no such read
/// gate.) A `<navMap>` with no
/// points parses to an empty list on purpose: the production `parse_ncx_toc`
/// succeeds there and no
/// nav fallback happens.
List<EpubTocEntry>? _parseNcx(
  List<int> bytes,
  String path,
  List<String> warnings,
) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
  } on XmlException catch (error) {
    warnings.add('failed to parse EPUB NCX at $path: ${error.message}');
    return null;
  }
  final directory = directoryOf(path);
  final map = document.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == 'navMap')
      .firstOrNull;
  if (map == null) return null;
  List<EpubTocEntry> parsePoints(XmlElement parent) {
    final entries = <EpubTocEntry>[];
    for (final point in parent.children.whereType<XmlElement>()) {
      if (point.name.local != 'navPoint') continue;
      // The production parser reads the first `<text>` descendant's own text
      // child; the label element's nesting is not part of the contract.
      final label = point.descendants
          .whereType<XmlElement>()
          .where((element) => element.name.local == 'text')
          .firstOrNull;
      final content = point.descendants
          .whereType<XmlElement>()
          .where((element) => element.name.local == 'content')
          .firstOrNull;
      final title = (_firstTextChild(label) ?? '').trim();
      // The production parser resolves the src before the nested points, so
      // one bad src is reported even when a child also fails. A missing
      // `<content>` element or src attribute keeps the entry with an empty
      // target, like the production `unwrap_or_default`.
      final src = content == null
          ? null
          : _attributeByLocalName(content, 'src');
      var resource = '';
      String? fragment;
      if (src != null) {
        try {
          final resolved = resolveEpubReference(directory, src);
          resource = resolved.path;
          fragment = resolved.fragment;
        } on EpubPathError catch (error) {
          throw _UnusableTocEntry(src, error);
        }
      }
      final children = parsePoints(point);
      entries.add(
        EpubTocEntry(
          title: title,
          resource: resource,
          fragment: fragment,
          children: children,
        ),
      );
    }
    return entries;
  }

  // One unusable src abandons this candidate's whole table of contents (the
  // production `parse_navpoints` propagates the resolution error through `?`
  // before pushing any entry, so already-parsed siblings are discarded too),
  // and the caller falls to the nav document. The warning keeps the
  // divergence visible; the production parser falls through silently.
  try {
    return parsePoints(map);
  } on _UnusableTocEntry catch (error) {
    warnings.add('NCX entry has an unusable src: ${error.source}');
    return null;
  }
}
