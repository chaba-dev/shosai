/// The Shōsai catalog profile (RFD 30): OPDS 2.0 with Shōsai's own fields,
/// downloaded whole and indexed on the device, and how a catalog's address
/// is told apart from an ordinary OPDS feed.
library;

import 'dart:convert';

/// The profile's address. Its last part is the profile's major version: a
/// field added later without changing what an older one means stays under
/// it, and only a change an older reader would misread starts a version 2.
const catalogProfile = 'https://shosai.dev/ns/catalog/1';

/// The fields the profile adds to OPDS 2.0, each named by a URI under
/// [catalogProfile], as the Readium manifest model allows. A reader skips
/// the fields it does not know.
abstract final class CatalogProfileField {
  /// A work's genres, its primary genre, its audiences and its form, as
  /// values of RFD 25's taxonomy.
  static const genre = '$catalogProfile#genre';
  static const primaryGenre = '$catalogProfile#primaryGenre';
  static const audience = '$catalogProfile#audience';
  static const form = '$catalogProfile#form';

  /// The browse categories a work is listed under.
  static const category = '$catalogProfile#category';

  /// A work's reading ease, word count and short summary.
  static const readingEase = '$catalogProfile#readingEase';
  static const wordCount = '$catalogProfile#wordCount';
  static const summary = '$catalogProfile#summary';

  /// An edition's rights line, the source that published it and the
  /// source's page for it.
  static const rights = '$catalogProfile#rights';
  static const source = '$catalogProfile#source';
  static const sourcePage = '$catalogProfile#sourcePage';

  /// An author's kana reading, reading-order name and life years.
  static const reading = '$catalogProfile#reading';
  static const readingOrderName = '$catalogProfile#readingOrderName';
  static const birthYear = '$catalogProfile#birthYear';
  static const deathYear = '$catalogProfile#deathYear';

  /// An edition file's SHA-256, when the catalog knows it.
  static const sha256 = '$catalogProfile#sha256';

  /// The conversion an edition needs before it reads, such as
  /// `aozora-xhtml-v1`.
  static const conversion = '$catalogProfile#conversion';

  /// Other addresses that serve an edition's same bytes.
  static const alternate = '$catalogProfile#alternate';

  /// An edition of the same work in another Shōsai catalog.
  static const alsoIn = '$catalogProfile#alsoIn';

  /// An edition's identifier, which stays the same from one revision to the
  /// next, its own title when it differs from the work's, and its cover.
  static const identifier = '$catalogProfile#identifier';
  static const title = '$catalogProfile#title';
  static const cover = '$catalogProfile#cover';

  /// The date a work's edition was released and the source that released it.
  static const released = '$catalogProfile#released';
  static const releasedBy = '$catalogProfile#releasedBy';

  /// The relation of a descriptor's link to its snapshot's manifest.
  static const manifest = '$catalogProfile#manifest';

  /// The relations of a manifest's files: the vocabulary of sources,
  /// categories and genres, and the files of publications.
  static const vocabulary = '$catalogProfile#vocabulary';
  static const publications = '$catalogProfile#publications';
}

/// What a catalog's address serves: a profile descriptor, which makes an
/// indexed catalog, or an OPDS 2.0 feed, which makes a live one.
sealed class CatalogDocument {
  const CatalogDocument(this.title);
  final String title;
}

/// A document whose metadata names [catalogProfile] in `conformsTo`. It is
/// not an OPDS feed: it carries no publications, only the link to its
/// snapshot's [manifest].
final class CatalogDescriptor extends CatalogDocument {
  const CatalogDescriptor(super.title, this.manifest);
  final Uri manifest;
}

/// A valid OPDS 2.0 feed with no descriptor, paginated or not.
final class CatalogFeed extends CatalogDocument {
  const CatalogFeed(super.title);
}

/// The most a catalog's address may serve, as each file of a snapshot.
const maxCatalogDocumentBytes = 24 * 1024 * 1024;

/// Reads the document [bytes] fetched from [address], or null when it is
/// neither a profile descriptor nor an OPDS 2.0 feed. A descriptor is
/// recognized by its metadata's `conformsTo` before the document is
/// validated as a feed, whatever media type the server sent, since static
/// hosts serve every `.json` file as `application/json`. A descriptor that
/// names another profile, or this one without a manifest, is not one.
CatalogDocument? readCatalogDocument(List<int> bytes, Uri address) {
  if (bytes.length > maxCatalogDocumentBytes) return null;
  final Object? decoded;
  try {
    // Dart's JSON parser keeps its own stack, so deep nesting cannot
    // exhaust the thread's.
    decoded = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final json = decoded;
  final metadata = json['metadata'];
  final links = json['links'];
  if (metadata is! Map || links is! List) return null;
  final title = _title(metadata['title']);
  if (title == null) return null;
  final conformsTo = switch (metadata['conformsTo']) {
    final String profile => [profile],
    final List profiles => profiles,
    _ => const [],
  };
  if (conformsTo.contains(catalogProfile)) {
    for (final link in links) {
      if (link case {'rel': final Object rel, 'href': final String href}
          when href.trim().isNotEmpty &&
              _hasRel(rel, CatalogProfileField.manifest)) {
        final manifest = Uri.tryParse(href.trim());
        if (manifest != null) {
          return CatalogDescriptor(title, address.resolveUri(manifest));
        }
      }
    }
    return null;
  }
  // The OPDS 2.0 feed schema: metadata with a title, links with one to
  // itself, and publications, navigation or groups, each of its own shape.
  final collections = [
    for (final key in const ['publications', 'navigation', 'groups'])
      if (json.containsKey(key)) key,
  ];
  if (links.isEmpty ||
      !links.every(_isLink) ||
      !links.any((link) => _hasRel((link as Map)['rel'], 'self')) ||
      collections.isEmpty ||
      !collections.every((key) => _isCollection(key, json[key]))) {
    return null;
  }
  return CatalogFeed(title);
}

/// A title as the feed metadata schema allows it: a string, a map of
/// languages to strings, or a list of either. The first non-blank string
/// stands for it until the interface chooses by language. Only these
/// shapes are read, so no nesting is followed.
String? _title(Object? value) {
  String? text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;
  String? languages(Object? value) =>
      value is Map ? value.values.map(text).nonNulls.firstOrNull : null;
  return switch (value) {
    final String _ => text(value),
    final Map _ => languages(value),
    final List titles =>
      titles
          .map((title) => text(title) ?? languages(title))
          .nonNulls
          .firstOrNull,
    _ => null,
  };
}

bool _hasRel(Object? rel, String name) =>
    rel == name || (rel is List && rel.contains(name));

/// A Readium link: an address that is not blank, and a title, when it has
/// one, that is a string.
bool _isLink(Object? link) =>
    link is Map &&
    link['href'] is String &&
    (link['href'] as String).trim().isNotEmpty &&
    (!link.containsKey('title') || link['title'] is String);

bool _isLinks(Object? links) =>
    links is List && links.isNotEmpty && links.every(_isLink);

/// The relations OPDS 2.0 counts as acquiring a publication, whether or
/// not Shōsai can follow them.
const _acquisitions = {
  'acquisition',
  'borrow',
  'buy',
  'preview',
  'subscribe',
  'http://opds-spec.org/acquisition',
  'http://opds-spec.org/acquisition/buy',
  'http://opds-spec.org/acquisition/open-access',
  'http://opds-spec.org/acquisition/borrow',
  'http://opds-spec.org/acquisition/sample',
  'http://opds-spec.org/acquisition/subscribe',
};

/// An OPDS publication, with an acquisition link, or a Readium web
/// publication, with a reading order whose resources have media types,
/// which an OPDS feed may list too.
bool _isPublication(Object? item) {
  if (item is! Map ||
      item['metadata'] is! Map ||
      _title((item['metadata'] as Map)['title']) == null) {
    return false;
  }
  // Links are optional for a Readium publication, and valid when present.
  final links = item.containsKey('links') ? item['links'] : const [];
  if (links is! List || !links.every(_isLink)) return false;
  final readingOrder = item['readingOrder'];
  return links.any((link) {
        final rel = (link as Map)['rel'];
        return _acquisitions.contains(rel) ||
            (rel is List && rel.any(_acquisitions.contains));
      }) ||
      // Each resource of a Readium reading order names its media type.
      (_isLinks(readingOrder) &&
          (readingOrder as List).every((link) => link['type'] is String));
}

/// Whether [value] is a valid [key] collection of a feed or a group.
/// Navigation and publications hold at least one item; a feed's groups
/// may be empty.
bool _isCollection(String key, Object? value, {bool inGroup = false}) =>
    value is List &&
    (value.isNotEmpty || (key == 'groups' && !inGroup)) &&
    value.every(
      (item) => switch (key) {
        // Each navigation link has a title.
        'navigation' => _isLink(item) && (item as Map)['title'] is String,
        'publications' => _isPublication(item),
        // A group has metadata with a title, and what it holds is valid.
        _ =>
          item is Map &&
              item['metadata'] is Map &&
              _title((item['metadata'] as Map)['title']) != null &&
              (!item.containsKey('links') || _isLinks(item['links'])) &&
              [
                for (final inner in const ['publications', 'navigation'])
                  if (item.containsKey(inner)) inner,
              ].every(
                (inner) => _isCollection(inner, item[inner], inGroup: true),
              ),
      },
    );

/// The most a profile snapshot's files may total, as for the merged one.
const maxCatalogSnapshotBytes = 512 * 1024 * 1024;

/// A file a profile manifest lists: its path under the manifest's
/// directory, its role ([CatalogProfileField.vocabulary] or
/// [CatalogProfileField.publications]), and its size and SHA-256 before
/// any transport compression.
typedef CatalogProfileFile = ({
  String href,
  String rel,
  int sizeBytes,
  String sha256,
});

/// One revision of an indexed catalog, as its manifest lists it. Parsing
/// checks every limit the profile sets before anything is downloaded.
final class CatalogProfileManifest {
  CatalogProfileManifest._(this.revision, this.files, this.images);

  final String revision;
  final List<CatalogProfileFile> files;

  /// Covers that editions name by a relative address, fetched only when
  /// shown and never as part of an update.
  final Map<String, ({int sizeBytes, String sha256})> images;

  factory CatalogProfileManifest.parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const FormatException('Invalid catalog manifest');
    }
    if (json case {
      'conformsTo': catalogProfile,
      'revision': final String revision,
      'files': final List entries,
    } when revision.trim().isNotEmpty && entries.isNotEmpty) {
      final files = <CatalogProfileFile>[];
      final seen = <String>{};
      var total = 0;
      for (final entry in entries) {
        if (entry
            case {
              'href': final String href,
              'rel': final String rel,
              'sizeBytes': final int size,
              'sha256': final String digest,
            }
            when _isFile(href, size, digest) &&
                seen.add(href) &&
                (rel == CatalogProfileField.vocabulary ||
                    rel == CatalogProfileField.publications)) {
          total += size;
          files.add((href: href, rel: rel, sizeBytes: size, sha256: digest));
        } else {
          throw const FormatException('Invalid catalog manifest file');
        }
      }
      final vocabularies = files
          .where((file) => file.rel == CatalogProfileField.vocabulary)
          .length;
      if (vocabularies > 1 || vocabularies == files.length) {
        throw const FormatException('Invalid catalog manifest files');
      }
      if (total > maxCatalogSnapshotBytes) {
        throw const FormatException('Catalog exceeds download limits');
      }
      final images = <String, ({int sizeBytes, String sha256})>{};
      switch (json['images']) {
        case null:
          break;
        case final List listed:
          for (final image in listed) {
            if (image case {
              'href': final String href,
              'sizeBytes': final int size,
              'sha256': final String digest,
            } when _isFile(href, size, digest) && !images.containsKey(href)) {
              images[href] = (sizeBytes: size, sha256: digest);
            } else {
              throw const FormatException('Invalid catalog manifest image');
            }
          }
        default:
          throw const FormatException('Invalid catalog manifest images');
      }
      return CatalogProfileManifest._(
        revision,
        List.unmodifiable(files),
        Map.unmodifiable(images),
      );
    }
    throw const FormatException('Invalid or unsupported catalog manifest');
  }

  /// Whether [other] lists the same files and images, so nothing changed.
  bool sameAs(CatalogProfileManifest other) =>
      revision == other.revision &&
      files.length == other.files.length &&
      [
        for (var i = 0; i < files.length; i++) files[i] == other.files[i],
      ].every((same) => same) &&
      images.length == other.images.length &&
      images.entries.every((e) => other.images[e.key] == e.value);

  static bool _isFile(String href, int size, String digest) =>
      href.split('/').every(_segment.hasMatch) &&
      size > 0 &&
      size <= maxCatalogDocumentBytes &&
      _sha256.hasMatch(digest);

  static final _segment = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]*$');
  static final _sha256 = RegExp(r'^[0-9a-f]{64}$');
}

/// The profile identifier of a key from the catalog database: its prefix,
/// then the rest percent-encoded as UTF-8 wherever RFC 3986 does not allow
/// the character in a path, `%` included. The profile's validator,
/// `identifier_for`, writes the same identifiers.
String catalogProfileIdentifier(String key) {
  final colon = key.indexOf(':');
  if (colon < 1) throw FormatException('A catalog key needs a prefix: $key');
  final out = StringBuffer(key.substring(0, colon + 1));
  for (final byte in utf8.encode(key.substring(colon + 1))) {
    final char = String.fromCharCode(byte);
    if (byte < 0x80 && _safe.hasMatch(char)) {
      out.write(char);
    } else {
      out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return out.toString();
}

final _safe = RegExp(r"[A-Za-z0-9\-._~!$&'()*+,;=:@/]");
