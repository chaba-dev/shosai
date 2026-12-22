/// Book metadata and cover extraction for import.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_epub/shosai_epub.dart';

import '../cancellation.dart';
import '../errors.dart';
import 'book.dart';
import 'editions.dart';
import 'fb2.dart';
import 'files.dart';
import 'location.dart';
import 'markdown_book.dart';
import 'plain_text.dart';

/// Largest cover thumbnail the library stores.
const maxCoverBytes = 512 * 1024;

/// Covers are scaled down to fit this box.
const coverMaxWidth = 300;
const coverMaxHeight = 400;

/// Covers with more source pixels than this are not decoded.
const maxCoverSourcePixels = 16 * 1024 * 1024;

/// What a format engine reports about a book for the library.
final class BookMetadata {
  const BookMetadata({
    this.title,
    this.author,
    this.cover,
    this.publication = const PublicationMetadata(),
    this.protection = BookProtection.none,
  });

  final BookProtection protection;
  final PublicationMetadata publication;

  /// The document's own title, or null to use the file name.
  final String? title;
  final String? author;

  /// A PNG thumbnail no larger than [coverMaxWidth] × [coverMaxHeight], or
  /// null when the book has no usable cover.
  final Uint8List? cover;
}

/// Reads a book's metadata for import. One inspector serves each format; the
/// PDF inspector belongs to the PDF engine and is supplied by the host.
abstract interface class BookInspector {
  Future<BookMetadata> inspect(String path, {CancellationToken? cancellation});
}

/// Validates Markdown and uses its first H1, never its staging filename.
final class MarkdownInspector implements BookInspector {
  const MarkdownInspector();

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    final parsed = await readMarkdown(path, cancellation: cancellation);
    return BookMetadata(title: parsed.embeddedTitle);
  }
}

/// Validates TXT with the reader's parser before the library admits it.
final class PlainTextInspector implements BookInspector {
  const PlainTextInspector();

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    await readPlainText(path, cancellation: cancellation);
    // The library supplies the original file name, not the staging name.
    return const BookMetadata();
  }
}

/// FictionBook metadata and cover from the same bounded parser the reader uses.
final class Fb2Inspector implements BookInspector {
  const Fb2Inspector();

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    final parsed = await readFb2(path, cancellation: cancellation);
    cancellation.throwIfCancelled();
    final cover = parsed.cover;
    final thumbnail = cover == null
        ? null
        : await _thumbnailOffIsolate(Uint8List.fromList(cover.bytes));
    cancellation.throwIfCancelled();
    return BookMetadata(
      // The library applies the original filename, not the staging path.
      title: parsed.embeddedTitle,
      author: parsed.book.author,
      cover: thumbnail,
    );
  }
}

/// EPUB metadata and cover through the Dart EPUB engine, off the calling
/// isolate.
final class EpubInspector implements BookInspector {
  const EpubInspector({
    this.limits = const EpubLimits(),
    this.includeCover = true,
  });

  final EpubLimits limits;
  final bool includeCover;

  /// With [expectedHash], inspect only bytes already admitted to the library.
  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
    String? expectedHash,
  }) async {
    final bytes = await readBookBytes(path, cancellation: cancellation);
    final limits = this.limits;
    final includeCover = this.includeCover;
    return Isolate.run(() {
      if (expectedHash != null &&
          sha256.convert(bytes).toString() != expectedHash) {
        throw const CoreException.conflict(
          'The book changed before its metadata was read.',
        );
      }
      return _inspectEpub(bytes, limits, includeCover);
    });
  }
}

BookMetadata _inspectEpub(
  Uint8List bytes,
  EpubLimits limits,
  bool includeCover,
) {
  final EpubInspection inspection;
  try {
    inspection = inspectEpubBytes(
      bytes,
      limits: limits,
      includeCover: includeCover,
    );
  } on EpubLimitError catch (error) {
    throw CoreException.limitExceeded('The EPUB exceeds a limit: $error');
  } on EpubFormatError catch (error) {
    throw CoreException.malformed('The EPUB cannot be read: ${error.message}');
  } on EpubPathError catch (error) {
    throw CoreException.malformed('The EPUB cannot be read: $error');
  }
  return BookMetadata(
    protection: inspection.isProtected
        ? BookProtection.drm
        : BookProtection.none,
    title: inspection.title,
    author: inspection.author,
    publication: _publication(inspection),
    cover: switch (inspection.cover) {
      final cover? => coverThumbnail(cover),
      null => null,
    },
  );
}

/// Reads an unopened book's metadata through its location's byte ranges,
/// without downloading it. One previewer serves each format; the PDF one
/// belongs to the PDF engine and is supplied by the host.
abstract interface class BookPreviewer {
  Future<BookMetadata> preview(
    LibraryLocation location,
    LocationEntry entry, {
    CancellationToken? cancellation,
  });
}

/// [previewEpub] as a [BookPreviewer].
final class EpubPreviewer implements BookPreviewer {
  const EpubPreviewer();

  @override
  Future<BookMetadata> preview(
    LibraryLocation location,
    LocationEntry entry, {
    CancellationToken? cancellation,
  }) => previewEpub(location, entry, cancellation: cancellation);
}

/// The most a PDF preview reads from one file. A PDF whose first page needs
/// more (a file without a nearby cross-reference table, or a heavy first
/// page) is not previewed rather than downloaded.
const maxPreviewPdfReadBytes = 4 * 1024 * 1024;

/// The size of each ranged read [PreviewRanges] makes.
const previewBlockBytes = 64 * 1024;

/// Serves a document engine's small, random reads of an unopened file from
/// a few larger ranged reads of its location, within a byte budget.
///
/// Reads are aligned [blockBytes] blocks, fetched once and kept, with
/// neighbouring missing blocks fetched in one range. A read that would take
/// the file past [budget] bytes fails and sets [exceeded]; a read the
/// location fails, or one after [cancellation], fails and keeps the error in
/// [failure]. An engine that reports failed reads only as a failure to open
/// lets its caller tell these apart.
final class PreviewRanges {
  PreviewRanges(
    this._location,
    this._key,
    this.size, {
    this.budget = maxPreviewPdfReadBytes,
    this.blockBytes = previewBlockBytes,
    CancellationToken? cancellation,
  }) : _cancellation = cancellation;

  final LibraryLocation _location;
  final String _key;
  final CancellationToken? _cancellation;

  /// The file's size in bytes.
  final int size;
  final int budget;
  final int blockBytes;
  final Map<int, Uint8List> _blocks = {};

  /// The bytes fetched from the location so far.
  int fetched = 0;

  /// Whether a read was refused because it would exceed [budget].
  bool exceeded = false;

  /// The first error a fetch failed with, other than the budget.
  Object? failure;

  /// Copy up to [length] bytes at [position] into [buffer] and return how
  /// many were copied: fewer only at the end of the file.
  Future<int> read(Uint8List buffer, int position, int length) async {
    if (position < 0 || length < 0) {
      throw const CoreException.invalidRequest('Invalid byte range.');
    }
    final end = position + length > size ? size : position + length;
    if (end <= position) return 0;
    final first = position ~/ blockBytes;
    final last = (end - 1) ~/ blockBytes;
    var index = first;
    while (index <= last) {
      if (_blocks.containsKey(index)) {
        index++;
        continue;
      }
      var stop = index;
      while (stop < last && !_blocks.containsKey(stop + 1)) {
        stop++;
      }
      await _fetch(index, stop);
      index = stop + 1;
    }
    var copied = 0;
    for (var block = first; block <= last; block++) {
      final bytes = _blocks[block]!;
      final blockStart = block * blockBytes;
      final from = (position > blockStart ? position : blockStart) - blockStart;
      final to =
          (end < blockStart + bytes.length ? end : blockStart + bytes.length) -
          blockStart;
      buffer.setRange(copied, copied + to - from, bytes, from);
      copied += to - from;
    }
    return copied;
  }

  Future<void> _fetch(int first, int last) async {
    try {
      _cancellation.throwIfCancelled();
      final start = first * blockBytes;
      final end = (last + 1) * blockBytes > size
          ? size
          : (last + 1) * blockBytes;
      if (fetched + end - start > budget) {
        exceeded = true;
        throw CoreException.limitExceeded(
          'The preview would read more than $budget bytes.',
        );
      }
      fetched += end - start;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in _location.read(
        _key,
        start: start,
        end: end,
        cancellation: _cancellation,
      )) {
        _cancellation.throwIfCancelled();
        bytes.add(chunk);
        if (bytes.length > end - start) {
          throw const CoreException.malformed(
            'The source returned more than the requested range.',
          );
        }
      }
      final data = bytes.takeBytes();
      if (data.length != end - start) {
        throw const CoreException.malformed(
          'The source ended before its listed size.',
        );
      }
      for (var block = first; block <= last; block++) {
        final from = (block - first) * blockBytes;
        final to = from + blockBytes > data.length
            ? data.length
            : from + blockBytes;
        _blocks[block] = Uint8List.sublistView(data, from, to);
      }
    } catch (error) {
      if (!exceeded) failure ??= error;
      rethrow;
    }
  }
}

/// The limits for reading a book before it is opened: an import's, with a
/// smaller cover image, so a preview costs at most a few megabytes to fetch.
const previewEpubLimits = EpubLimits(maxImageBytes: 8 * 1024 * 1024);

/// The most a preview reads from one file, in all.
const maxPreviewReadBytes = 16 * 1024 * 1024;

/// An unopened EPUB's title, author and cover, read through [location]'s
/// byte ranges without downloading [entry]: the end of the archive, its
/// central directory, the container, the package document and the cover
/// image. The cover is scaled off the calling isolate, as an import's is.
Future<BookMetadata> previewEpub(
  LibraryLocation location,
  LocationEntry entry, {
  CancellationToken? cancellation,
}) async {
  cancellation.throwIfCancelled();
  final size =
      entry.size ??
      (await location.stat(entry.key, cancellation: cancellation)).size;
  if (size == null) {
    throw const CoreException(
      CoreErrorKind.unsupported,
      'The file has no known size.',
    );
  }
  Future<Uint8List> read(int start, int end) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in location.read(
      entry.key,
      start: start,
      end: end,
      cancellation: cancellation,
    )) {
      cancellation.throwIfCancelled();
      bytes.add(chunk);
      if (bytes.length > end - start) {
        throw const CoreException.malformed(
          'The source returned more than the requested range.',
        );
      }
    }
    return bytes.takeBytes();
  }

  final EpubInspection inspection;
  try {
    inspection = await inspectEpubRanges(
      read,
      size,
      limits: previewEpubLimits,
      maxReadBytes: maxPreviewReadBytes,
    );
  } on EpubLimitError catch (error) {
    throw CoreException.limitExceeded('The EPUB exceeds a limit: $error');
  } on EpubFormatError catch (error) {
    throw CoreException.malformed('The EPUB cannot be read: ${error.message}');
  } on EpubPathError catch (error) {
    throw CoreException.malformed('The EPUB cannot be read: $error');
  }
  cancellation.throwIfCancelled();
  final cover = inspection.cover;
  return BookMetadata(
    protection: inspection.isProtected
        ? BookProtection.drm
        : BookProtection.none,
    title: inspection.title,
    author: inspection.author,
    publication: _publication(inspection),
    cover: cover == null ? null : await _thumbnailOffIsolate(cover),
  );
}

PublicationMetadata _publication(EpubInspection inspection) =>
    PublicationMetadata(
      title: inspection.title,
      contributors: inspection.contributors,
      identifiers: inspection.identifiers,
      language: inspection.language,
      edition: inspection.edition,
      volume: inspection.volume,
      // Null when the package document could not be read, as in a protected
      // book: read again later, never stored as naming no series.
      epubSeries: switch (inspection.series) {
        final series? => [
          for (final s in series)
            (
              source: s.source,
              name: s.name,
              position: s.position,
              identifier: s.identifier,
            ),
        ],
        null => null,
      },
      // The same package read supplies series and subjects. An unreadable
      // package cannot establish that the file has no genre metadata.
      genreStrings: inspection.series == null
          ? null
          : genreStrings(subjects: inspection.subjects),
    );

/// A comic's ComicInfo.xml title, writers and language, and its first page
/// as the cover. File-backed ZIP and RAR archives are indexed in parts;
/// solid RAR extraction may decode entries preceding the cover or metadata.
final class CbzInspector implements BookInspector {
  const CbzInspector({
    this.limits = const CbzLimits(),
    this.includeCover = true,
    this.fitPublication = true,
  });

  final CbzLimits limits;
  final bool includeCover;

  /// Backfill fits against the stored record, not against a new import.
  final bool fitPublication;

  @override
  Future<BookMetadata> inspect(
    String path, {
    CancellationToken? cancellation,
  }) async {
    final RandomAccessFile file;
    try {
      file = await File(path).open();
    } on FileSystemException catch (error) {
      throw CoreException(
        CoreErrorKind.inaccessible,
        'The comic cannot be read: ${error.osError?.message ?? error.message}',
      );
    }
    try {
      final size = await file.length();
      return await _inspectComic(
        CbzFileSource(file, size),
        limits,
        cancellation,
        includeCover: includeCover,
        fitPublication: fitPublication,
      );
    } on FileSystemException catch (error) {
      throw CoreException(
        CoreErrorKind.inaccessible,
        'The comic cannot be read: ${error.osError?.message ?? error.message}',
      );
    } finally {
      await file.close();
    }
  }
}

/// An unopened comic's metadata and cover, read through [location]'s byte
/// ranges, at most [maxPreviewReadBytes] in all. ZIP reads the directory,
/// metadata and cover; RAR buffers the source and has no preview if the
/// archive exceeds that budget.
final class CbzPreviewer implements BookPreviewer {
  const CbzPreviewer({this.includeCover = true});

  final bool includeCover;

  @override
  Future<BookMetadata> preview(
    LibraryLocation location,
    LocationEntry entry, {
    CancellationToken? cancellation,
  }) async {
    cancellation.throwIfCancelled();
    final size =
        entry.size ??
        (await location.stat(entry.key, cancellation: cancellation)).size;
    if (size == null) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'The file has no known size.',
      );
    }
    final ranges = PreviewRanges(
      location,
      entry.key,
      size,
      budget: maxPreviewReadBytes,
      cancellation: cancellation,
    );
    try {
      final metadata = await _inspectComic(
        _RangedComic(ranges),
        const CbzLimits(),
        cancellation,
        includeCover: includeCover,
      );
      if (!metadata.publication.comicInspected && ranges.failure != null) {
        throw ranges.failure!;
      }
      return metadata;
    } on CoreException {
      if (ranges.failure case final failure?) throw failure;
      rethrow;
    }
  }
}

final class _RangedComic implements CbzSource {
  _RangedComic(this._ranges);

  final PreviewRanges _ranges;

  @override
  int get size => _ranges.size;

  @override
  Future<int> read(Uint8List buffer, int position, int length) =>
      _ranges.read(buffer, position, length);
}

Future<BookMetadata> _inspectComic(
  CbzSource source,
  CbzLimits limits,
  CancellationToken? cancellation, {
  bool includeCover = true,
  bool fitPublication = true,
}) async {
  CbzArchive? archive;
  try {
    archive = await CbzArchive.open(source, limits: limits);
    cancellation.throwIfCancelled();
    final info = await archive.comicInfo();
    cancellation.throwIfCancelled();
    Uint8List? cover;
    if (includeCover) {
      try {
        cover = await _thumbnailOffIsolate(await archive.pageBytes(0));
      } on CbzFormatError {
        cover = null; // A damaged first page leaves the comic without a cover.
      }
    }
    cancellation.throwIfCancelled();
    final candidate = info.displayTitle;
    final title =
        info.title ??
        (candidate != null && utf8.encode(candidate).length <= 4096
            ? candidate
            : null);
    final publication = PublicationMetadata(
      title: title,
      contributors: info.writers,
      language: info.language,
      volume: info.volume,
      comicSeries: info.series,
      comicNumber: info.number,
      comicManga: info.unreadable ? null : info.manga.rightToLeft,
      comicInspected: !info.unreadable,
      genreStrings: info.unreadable
          ? null
          : genreStrings(
              genre: info.genre,
              tags: info.tags,
              ageRating: info.ageRating,
            ),
    );
    return BookMetadata(
      title: title,
      author: info.writers.isEmpty ? null : info.writers.join(', '),
      publication: fitPublication ? publication.fitComicInfo() : publication,
      cover: cover,
    );
  } on CbzProtectedError {
    // Protection is known even though ComicInfo could not be read.
    return const BookMetadata(protection: BookProtection.drm);
  } on CbzLimitError catch (error) {
    throw CoreException.limitExceeded(error.message);
  } on CbzFormatError catch (error) {
    throw CoreException.malformed('The comic cannot be read: ${error.message}');
  } finally {
    await archive?.close();
  }
}

/// [coverThumbnail] on another isolate. A closure sends its whole context,
/// so this one is made where nothing else is in scope.
Future<Uint8List?> _thumbnailOffIsolate(Uint8List cover) =>
    Isolate.run(() => coverThumbnail(cover));

/// Scale a straight RGBA rendering ([width] × [height]) into a PNG
/// thumbnail, as [coverThumbnail] does for an encoded image.
Uint8List? coverThumbnailFromRgba(int width, int height, Uint8List pixels) {
  if (width <= 0 ||
      height <= 0 ||
      width * height > maxCoverSourcePixels ||
      pixels.length != width * height * 4) {
    return null;
  }
  return _thumbnail(
    image.Image.fromBytes(
      width: width,
      height: height,
      bytes: pixels.buffer,
      bytesOffset: pixels.offsetInBytes,
      numChannels: 4,
    ),
  );
}

/// Decode an encoded cover image and scale it into a PNG thumbnail.
///
/// Returns null for an image that cannot be decoded (including one whose
/// decoder throws), has more than [maxCoverSourcePixels] pixels, or encodes
/// larger than [maxCoverBytes]. A cover is optional, so a bad one never fails
/// the import.
Uint8List? coverThumbnail(Uint8List encoded) {
  final image.Image? decoded;
  try {
    final decoder = image.findDecoderForData(encoded);
    final info = decoder?.startDecode(encoded);
    if (decoder == null ||
        info == null ||
        info.width <= 0 ||
        info.height <= 0 ||
        info.width * info.height > maxCoverSourcePixels) {
      return null;
    }
    // Only the first frame of an animation is checked and shown.
    decoded = decoder.decode(encoded, frame: 0);
  } on image.ImageException {
    return null;
  } on RangeError {
    // Truncated image data indexes past its buffer.
    return null;
  }
  if (decoded == null) return null;
  return _thumbnail(decoded);
}

Uint8List? _thumbnail(image.Image decoded) {
  final scale = [
    coverMaxWidth / decoded.width,
    coverMaxHeight / decoded.height,
    1.0,
  ].reduce((a, b) => a < b ? a : b);
  final thumbnail = scale < 1
      ? image.copyResize(
          decoded,
          width: (decoded.width * scale).floor().clamp(1, coverMaxWidth),
          height: (decoded.height * scale).floor().clamp(1, coverMaxHeight),
          interpolation: image.Interpolation.average,
        )
      : decoded;
  final png = image.encodePng(thumbnail);
  return png.length <= maxCoverBytes ? png : null;
}
