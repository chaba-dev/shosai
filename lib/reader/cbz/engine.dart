/// Comic archives behind the reader's fixed-page document contract.
///
/// A comic is a sequence of images, so it serves the same paged, spread,
/// continuous and zoom presentation a PDF does through [PdfEngineDocument].
/// The archive and its metadata come from `shosai_cbz`; Flutter's image codec
/// decodes the pixels. A page's size in points is its size in pixels. Pages
/// have no text: selection surfaces are empty and search finds nothing.
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_flutter/core/bridge.dart';

import '../pdf/engine.dart';
import '../pdf/page_geometry.dart';

/// An open comic archive read as fixed pages.
final class CbzPageDocument implements PdfEngineDocument {
  CbzPageDocument._(
    this._file,
    this._archive,
    this._sizes,
    this._measured,
    this.comicInfo,
  );

  final RandomAccessFile _file;
  final CbzArchive _archive;
  final List<CbzImageSize> _sizes;

  /// Whether each page's own header gave its size. A page laid out at its
  /// neighbour's size is never admitted for decoding on that size.
  final List<bool> _measured;

  /// The archive's ComicInfo.xml metadata, empty when it has none.
  final CbzComicInfo comicInfo;

  /// The last decoded page, kept so a re-render at the same size, as a spread
  /// partner or after a relayout, does not decode it again.
  ({int page, int width, int height, Uint8List pixels})? _last;
  var _disposed = false;

  /// Open the archive at [path] and measure every page from its image
  /// header. A page whose header cannot be read is laid out at its
  /// neighbour's size and fails, undecoded, when it is rendered.
  static Future<CbzPageDocument> open(String path) async {
    final RandomAccessFile file;
    try {
      file = await File(path).open();
    } on FileSystemException catch (error) {
      throw PdfEngineException(
        'The comic cannot be read: ${error.osError?.message ?? error.message}',
      );
    }
    CbzArchive? archive;
    try {
      final signature = String.fromCharCodes(await file.read(4));
      archive = await CbzArchive.open(CbzFileSource(file, await file.length()));
      // Keep exact geometry for every page without thousands of file I/O
      // completions on Flutter's UI isolate. RAR retains its existing worker
      // and solid-stream state; this extra scan is only for ZIP comics, from
      // the application's immutable document snapshot.
      final sizes = signature == 'Rar!'
          ? await _measurePages(archive)
          : await Isolate.run(() => _measureComic(path));
      final known = sizes.whereType<CbzImageSize>().firstOrNull;
      if (known == null) {
        throw const PdfEngineException('The comic has no readable pages.');
      }
      var previous = known;
      final measured = [for (final size in sizes) previous = size ?? previous];
      return CbzPageDocument._(
        file,
        archive,
        measured,
        List.unmodifiable([for (final size in sizes) size != null]),
        await archive.comicInfo(),
      );
    } on CbzProtectedError {
      await archive?.close();
      await file.close();
      throw const PdfEngineProtectedException();
    } on CbzLimitError catch (error) {
      await archive?.close();
      await file.close();
      throw PdfEngineLimitException(error.message);
    } on CbzFormatError catch (error) {
      await archive?.close();
      await file.close();
      throw PdfEngineException(error.message);
    } catch (_) {
      await archive?.close();
      await file.close();
      rethrow;
    }
  }

  static Future<List<CbzImageSize?>> _measureComic(String path) async {
    final file = await File(path).open();
    CbzArchive? archive;
    try {
      archive = await CbzArchive.open(CbzFileSource(file, await file.length()));
      return await _measurePages(archive);
    } finally {
      await archive?.close();
      await file.close();
    }
  }

  static Future<List<CbzImageSize?>> _measurePages(CbzArchive archive) async {
    final sizes = <CbzImageSize?>[];
    for (var page = 0; page < archive.pages.length; page++) {
      try {
        sizes.add(await archive.pageSize(page));
      } on CbzFormatError {
        sizes.add(null);
      }
    }
    return sizes;
  }

  @override
  int get pageCount => _sizes.length;

  @override
  bool get isEncrypted => false;

  @override
  bool get allowsCopying => false;

  /// The comic's own direction, its manga mark. The reader decides the
  /// direction it shows from this, the reader settings and the book's saved
  /// choice, and sets it here so spreads are laid out that way.
  bool get markedRightToLeft => comicInfo.manga.rightToLeft;

  @override
  bool rightToLeft = false;

  /// Which pages are wider than tall, such as two-page art in one image;
  /// a spread shows each of them alone.
  late final List<bool> widePages = List.unmodifiable([
    for (final size in _sizes) size.width > size.height,
  ]);

  @override
  PdfPageSize pageSize(int page) {
    final size = _sizes[page];
    return PdfPageSize(size.width.toDouble(), size.height.toDouble());
  }

  @override
  PdfBitmapSize bitmapSize(int page, double scale) =>
      pdfBitmapSizeFor(pageSize(page), _decodeScale(page, scale));

  /// [scale], or less when the page would decode larger than its own pixels
  /// or than the engine's bitmap limits: a page never renders past its
  /// source, and the painter scales the raster up to the page's box.
  double _decodeScale(int page, double scale) {
    final size = _sizes[page];
    final pixels = size.width * size.height;
    var limit = math.min(
      1.0,
      math.min(
        pdfMaxBitmapDimension / size.width,
        pdfMaxBitmapDimension / size.height,
      ),
    );
    if (pixels * limit * limit > pdfMaxBitmapPixels) {
      limit = math.sqrt(pdfMaxBitmapPixels / pixels);
    }
    return math.min(scale, limit);
  }

  /// Renders [page] at [scale]; with [clip], the pixels covering that area of
  /// the page, as the Columns strip asks when a comic is read in Scroll mode.
  /// The page decodes whole either way, so a clip only saves the copy.
  @override
  Future<PdfRenderedPage> render(
    int page,
    double scale, {
    PdfRect? clip,
  }) async {
    final whole = await _renderWhole(page, scale);
    if (clip == null) return whole;
    final size = pageSize(page);
    if (clip.left < 0 ||
        clip.top < 0 ||
        clip.right > size.width ||
        clip.bottom > size.height ||
        clip.right <= clip.left ||
        clip.bottom <= clip.top) {
      throw const PdfEngineException('The crop is outside the page.');
    }
    final sx = whole.width / size.width;
    final sy = whole.height / size.height;
    final left = (clip.left * sx).floor();
    final top = (clip.top * sy).floor();
    final right = math
        .max(left + 1, (clip.right * sx).ceil())
        .clamp(1, whole.width);
    final bottom = math
        .max(top + 1, (clip.bottom * sy).ceil())
        .clamp(1, whole.height);
    final width = right - left;
    final height = bottom - top;
    final pixels = Uint8List(width * height * 4);
    for (var row = 0; row < height; row++) {
      final from = ((top + row) * whole.width + left) * 4;
      pixels.setRange(
        row * width * 4,
        (row + 1) * width * 4,
        whole.pixels,
        from,
      );
    }
    return PdfRenderedPage(
      width: width,
      height: height,
      pixels: pixels,
      source: PdfRect(left / sx, top / sy, right / sx, bottom / sy),
    );
  }

  Future<PdfRenderedPage> _renderWhole(int page, double scale) async {
    if (_disposed) throw const PdfEngineException('The comic is closed.');
    final target = bitmapSize(page, scale);
    if (_last case final last?
        when last.page == page &&
            last.width == target.width &&
            last.height == target.height) {
      return PdfRenderedPage(
        width: last.width,
        height: last.height,
        pixels: last.pixels,
      );
    }
    if (!_measured[page]) {
      throw PdfEngineException('Page ${page + 1} is not a readable image.');
    }
    final source = _sizes[page];
    if (!_archive.decodable(source)) {
      throw PdfEngineLimitException(
        'Page ${page + 1} is larger than the reader decodes.',
      );
    }
    final Uint8List bytes;
    try {
      bytes = await _archive.pageBytes(page);
    } on CbzFormatError catch (error) {
      throw PdfEngineException(error.message);
    } on CbzLimitError catch (error) {
      throw PdfEngineLimitException(error.message);
    }
    final ui.Image image;
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: target.width,
        targetHeight: target.height,
      );
      try {
        image = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } on Exception catch (error) {
      throw PdfEngineException('Page ${page + 1} cannot be decoded: $error');
    }
    try {
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (data == null) {
        throw PdfEngineException('Page ${page + 1} cannot be decoded.');
      }
      final pixels = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      _last = (
        page: page,
        width: image.width,
        height: image.height,
        pixels: pixels,
      );
      return PdfRenderedPage(
        width: image.width,
        height: image.height,
        pixels: pixels,
      );
    } finally {
      image.dispose();
    }
  }

  @override
  Future<FlutterSelectionSurface> selectionSurface(
    int page,
    double scale,
  ) async {
    final size = pageSize(page);
    return FlutterSelectionSurface(
      width: size.width * scale,
      height: size.height * scale,
      text: '',
      copyEligible: false,
      endpoints: const [],
      graphemeBoundaries: Uint32List(0),
      wordBoundaries: Uint32List(0),
      visualLines: const [],
    );
  }

  @override
  Future<String> pageText(int page) async => '';

  @override
  Future<PdfPageGeometry> pageGeometry(int page) async {
    final size = pageSize(page);
    return PdfPageGeometry(
      width: size.width,
      height: size.height,
      lines: const [],
      images: [PdfRect(0, 0, size.width, size.height)],
    );
  }

  @override
  Future<List<FlutterSearchMatch>> search(String query) async => const [];

  @override
  Future<PdfDocumentInfo> info() async => PdfDocumentInfo(
    title: comicInfo.displayTitle,
    author: comicInfo.writers.isEmpty ? null : comicInfo.writers.join(', '),
    language: comicInfo.language,
    volume: comicInfo.volume,
  );

  @override
  Future<List<PdfOutlineEntry>> outline() async => const [];

  @override
  Future<List<PdfPageLink>> links(int page) async => const [];

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _last = null;
    await _archive.close();
    await _file.close();
  }
}
