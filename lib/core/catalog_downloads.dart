/// Acquisition goes directly from the source to this device, then to the
/// selected save location. Public catalog metadata never owns personal books.
library;

import 'dart:async';
import 'dart:io';

import 'package:shosai_core/shosai_core.dart';

import 'catalog.dart';
import 'library_folders.dart';

/// What the merged snapshot leaves for the download path to infer by
/// source: the conversion [edition] needs, if any, and the other addresses
/// that serve its bytes. The Shōsai catalog profile states both on the
/// edition (RFD 30); this legacy adapter goes once every source's profile
/// catalog does.
CatalogEditionRules _mergedSnapshotRules(CatalogEdition edition) {
  if (edition.sourceId == 'aozora' && edition.format == 'xhtml') {
    return (
      direct: true,
      conversion: aozoraXhtmlConversion,
      otherAddresses: const [],
    );
  }
  // Gutenberg's website rewrites these links; its static mirrors do not.
  // Keep the exact EPUB variant using the source's documented mapping:
  // https://github.com/gutenbergtools/libgutenberg/blob/master/pg_archive_urls.py
  final url = Uri.tryParse(edition.acquisitionUrl);
  final match =
      edition.sourceId == 'gutenberg' &&
          url != null &&
          url.scheme == 'https' &&
          url.host == 'www.gutenberg.org' &&
          url.port == 443 &&
          url.userInfo.isEmpty &&
          !url.hasQuery &&
          !url.hasFragment
      ? RegExp(
          r'^/ebooks/([0-9]+)\.(epub\.noimages|epub\.images|epub3\.images)$',
        ).firstMatch(url.path)
      : null;
  final suffix = switch (match?.group(2)) {
    'epub.noimages' => '',
    'epub.images' => '-images',
    'epub3.images' => '-images-3',
    _ => null,
  };
  return (
    direct: true,
    conversion: null,
    otherAddresses: [
      if (suffix != null)
        Uri.https(
          'gutenberg.pglaf.org',
          '/cache/epub/${match!.group(1)}/pg${match.group(1)}$suffix.epub',
        ),
    ],
  );
}

final class CatalogDownloads {
  CatalogDownloads(
    this.catalog,
    this.folders,
    this.newPath, {
    HttpClient Function()? client,
  }) : _client = client ?? HttpClient.new;

  final CatalogClient catalog;
  final LibraryFolders folders;
  final Future<String> Function() newPath;
  final HttpClient Function() _client;

  Future<({Book book, bool existing})> add({
    required String bookId,
    required String catalogId,
    required String editionId,
    required String? locationId,
    required ({int generation, String? directory})? destination,
    required CancellationToken cancellation,
    void Function(int received, int? total)? progress,
  }) async {
    final details = await catalog.book(bookId, cancellation: cancellation);
    final edition = details?.editions
        .where((e) => e.catalogId == catalogId && e.editionId == editionId)
        .firstOrNull;
    // A profile catalog states the rules on the edition; the merged
    // snapshot leaves them to the legacy adapter.
    final rules = edition == null
        ? null
        : edition.rules ?? _mergedSnapshotRules(edition);
    final aozora = rules?.conversion == aozoraXhtmlConversion;
    final format = aozora
        ? BookFormat.epub
        : rules?.conversion == null
        ? BookFormat.fromExtension(edition?.format ?? '')
        : null;
    if (details == null ||
        edition == null ||
        format == null ||
        rules?.direct != true) {
      throw const CoreException(
        CoreErrorKind.unsupported,
        'This catalog edition is not available for download.',
      );
    }
    final staging = Directory(await newPath());
    cancellation.throwIfCancelled();
    await staging.create();
    final name = bookFileName(
      details.book.title,
      details.book.authors.firstOrNull,
      format.name,
    );
    final file = File('${staging.path}/$name');
    try {
      final url = Uri.parse(edition.acquisitionUrl);
      if (aozora) {
        await _aozora(
          url,
          staging,
          file,
          otherAddresses: rules!.otherAddresses,
          identifier: edition.sourceUrl,
          title: details.book.title,
          authors: details.book.authors,
          cancellation: cancellation,
          progress: progress,
        );
      } else {
        // The same bytes at another address are tried in turn only while
        // the source is temporarily unavailable.
        var downloaded =
            await _download(url, file, cancellation, progress) != null;
        for (final other in rules!.otherAddresses) {
          if (downloaded) break;
          cancellation.throwIfCancelled();
          progress?.call(0, null);
          downloaded =
              await _download(other, file, cancellation, progress) != null;
        }
        if (!downloaded) {
          throw const LocationException(LocationFailure.offline);
        }
      }
      cancellation.throwIfCancelled();
      return await folders.saveDownloadedBook(
        file.path,
        locationId: locationId,
        destination: destination,
        catalog: edition.catalogName,
        title: details.book.title,
        author: details.book.authors.firstOrNull,
        format: format,
        acquisition: (
          sourceId: edition.sourceId,
          editionId: editionId,
          bookId: details.book.id,
        ),
        cancellation: cancellation,
      );
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Downloads an Aozora page and every illustration it shows, then writes
  /// its EPUB to [file]. Every request stays on Aozora's site, and a missing
  /// illustration fails the add: the book would read with a gap.
  Future<void> _aozora(
    Uri url,
    Directory staging,
    File file, {
    List<Uri> otherAddresses = const [],
    required String identifier,
    required String title,
    required List<String> authors,
    required CancellationToken cancellation,
    void Function(int received, int? total)? progress,
  }) async {
    final origin = Uri.https('www.aozora.gr.jp');
    final page = File('${staging.path}/page.html');
    // The same page at another address is tried in turn only while the
    // first is temporarily unavailable, under the same origin and limit;
    // images resolve against the address that served it.
    Uri? address;
    for (final candidate in [url, ...otherAddresses]) {
      if (candidate != url) {
        cancellation.throwIfCancelled();
        progress?.call(0, null);
      }
      address = await _download(
        candidate,
        page,
        cancellation,
        progress,
        maxBytes: maxAozoraPageBytes,
        origin: origin,
      );
      if (address != null) break;
    }
    if (address == null) throw const LocationException(LocationFailure.offline);
    final xhtml = await page.readAsBytes();
    try {
      final images = <Uri, List<int>>{};
      var budget = maxAozoraImageBytes;
      for (final (index, image) in (await aozoraImages(
        xhtml,
        address,
        cancellation: cancellation,
      )).indexed) {
        final copy = File('${staging.path}/image-$index');
        if (await _download(
              image,
              copy,
              cancellation,
              null,
              maxBytes: budget,
              origin: origin,
            ) ==
            null) {
          throw const LocationException(LocationFailure.offline);
        }
        images[image] = await copy.readAsBytes();
        budget -= images[image]!.length;
      }
      final epub = await aozoraEpub(
        xhtml,
        address,
        identifier: identifier,
        title: title,
        authors: authors,
        images: images,
        cancellation: cancellation,
      );
      cancellation.throwIfCancelled();
      await file.writeAsBytes(epub, flush: true);
    } on FormatException {
      throw const CoreException.malformed(
        'This Aozora Bunko page could not be converted.',
      );
    }
  }

  /// Downloads [url] to [destination] and returns the address it was served
  /// from after redirects, or null when the source is temporarily unavailable.
  /// With [origin], every request must stay on it.
  Future<Uri?> _download(
    Uri url,
    File destination,
    CancellationToken cancellation,
    void Function(int received, int? total)? progress, {
    int maxBytes = maxBookInputBytes,
    Uri? origin,
  }) async {
    final client = _client()..connectionTimeout = const Duration(seconds: 30);
    var active = true;
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (active) client.close(force: true);
      }),
    );
    try {
      for (var redirect = 0; redirect <= 5; redirect++) {
        cancellation.throwIfCancelled();
        if (url.scheme != 'https' ||
            url.host.isEmpty ||
            url.userInfo.isNotEmpty) {
          throw const CoreException.invalidRequest(
            'Book downloads require HTTPS.',
          );
        }
        if (origin != null && url.origin != origin.origin) {
          throw const CoreException.malformed('The book left its source.');
        }
        final HttpClientRequest request;
        try {
          request = await client.getUrl(url);
        } on HttpException {
          // HTTPS setup includes proxy CONNECT. HttpException has no structured
          // status; do not retry its protocol failures as source outages.
          cancellation.throwIfCancelled();
          throw const LocationException(LocationFailure.offline);
        }
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, catalogUserAgent);
        final response = await request.close().timeout(
          const Duration(seconds: 45),
        );
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null) {
            throw const CoreException.malformed('Missing book redirect.');
          }
          url = url.resolve(location);
          continue;
        }
        if (response.statusCode >= 500 && response.statusCode <= 599) {
          return null;
        }
        if (response.statusCode != 200) {
          throw const LocationException(LocationFailure.offline);
        }
        final total =
            response.compressionState ==
                    HttpClientResponseCompressionState.decompressed ||
                response.contentLength < 0
            ? null
            : response.contentLength;
        if (total != null && total > maxBytes) {
          throw const CoreException.limitExceeded(
            'The book exceeds the file limit.',
          );
        }
        final output = await destination.open(mode: FileMode.writeOnly);
        var received = 0;
        try {
          await for (final bytes in response.timeout(
            const Duration(seconds: 45),
          )) {
            cancellation.throwIfCancelled();
            received += bytes.length;
            if (received > maxBytes) {
              throw const CoreException.limitExceeded(
                'The book exceeds the file limit.',
              );
            }
            await output.writeFrom(bytes);
            progress?.call(received, total);
          }
          await output.flush();
        } finally {
          await output.close();
        }
        cancellation.throwIfCancelled();
        if (received == 0 || (total != null && received != total)) {
          throw const CoreException.malformed(
            'The book download was incomplete.',
          );
        }
        return url;
      }
      throw const CoreException.malformed('Too many book redirects.');
    } on FileSystemException {
      // A save failure is not a reason to try another network source.
      rethrow;
    } on TlsException {
      // Trust failures are terminal, not transient source outages.
      cancellation.throwIfCancelled();
      rethrow;
    } on IOException {
      cancellation.throwIfCancelled();
      return null;
    } on TimeoutException {
      cancellation.throwIfCancelled();
      return null;
    } finally {
      active = false;
      client.close(force: true);
    }
  }
}
