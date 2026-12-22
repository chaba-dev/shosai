import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:shosai_flutter/core/catalog.dart';
import 'package:shosai_flutter/core/catalog_downloads.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';
import 'package:sqlite3/sqlite3.dart';

import '../support/catalog_fixture.dart';

// Real socket/stream fixture, with the production HTTPS URLs routed to a
// loopback HTTP server. This does not test TLS or contact a public source.
class _LocalClient implements HttpClient {
  _LocalClient(
    this.root,
    this.requests, {
    this.primaryFailure,
    this.onPrimaryFailure,
  }) : client = HttpClient();
  final Uri root;
  final List<Uri> requests;
  final IOException? primaryFailure;
  final void Function()? onPrimaryFailure;
  final HttpClient client;
  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requests.add(url);
    if (url.host == 'www.gutenberg.org' && primaryFailure != null) {
      onPrimaryFailure?.call();
      throw primaryFailure!;
    }
    return client.getUrl(root.resolve('${url.host}${url.path}'));
  }

  @override
  void close({bool force = false}) => client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  late Store store;
  late Library library;
  late LibraryFolders folders;
  late CatalogClient catalog;
  late CatalogDownloads downloads;
  late HttpServer server;
  late List<int> bytes;
  final requests = <Uri>[];
  var responseCode = 200;
  int? primaryCode;
  IOException? primaryFailure;
  void Function()? onPrimaryFailure;
  String? mirrorPath;
  var compressed = false;
  Completer<void>? wait;
  Completer<void>? partialRead;
  late Completer<void> arrived;
  // When set, the only paths the server has, by `/host/path`, and the
  // paths it redirects, to their `Location`.
  final bodies = <String, List<int>>{};
  final redirects = <String, String>{};
  // Paths that answer 503, as a source does while it is down.
  final unavailable = <String>{};

  setUp(() async {
    root = Directory.systemTemp.createTempSync('catalog-add-');
    store = await Store.open('${root.path}/personal.sqlite3');
    library = Library(store, managedDirectory: '${root.path}/books');
    folders = LibraryFolders(
      Preferences(store),
      library,
      LibraryLocations(store),
      () async => '${root.path}/stage',
      BookFileCache(store, '${root.path}/cache'),
    );
    catalog = createCatalogFixture(Directory('${root.path}/catalog'));
    bytes = File('packages/shosai_core/test/fixtures/sample.epub')
        .readAsBytesSync();
    requests.clear();
    bodies.clear();
    redirects.clear();
    unavailable.clear();
    responseCode = 200;
    primaryCode = null;
    primaryFailure = null;
    onPrimaryFailure = null;
    mirrorPath = null;
    compressed = false;
    wait = null;
    partialRead = null;
    arrived = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      expect(
        request.headers.value(HttpHeaders.userAgentHeader),
        catalogUserAgent,
      );
      if (!arrived.isCompleted) arrived.complete();
      await wait?.future;
      if (partialRead != null &&
          request.uri.path.startsWith('/www.gutenberg.org/')) {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 65556\r\n\r\n');
        socket.add(List.filled(65536, 44));
        await socket.flush();
        try {
          await partialRead!.future.timeout(const Duration(seconds: 3));
        } finally {
          socket.destroy();
        }
        return;
      }
      if (unavailable.contains(request.uri.path)) {
        request.response.statusCode = 503;
        await request.response.close();
        return;
      }
      if (redirects[request.uri.path] case final location?) {
        request.response.statusCode = 302;
        request.response.headers.set(HttpHeaders.locationHeader, location);
        await request.response.close();
        return;
      }
      request.response.statusCode = bodies.isNotEmpty
          ? bodies.containsKey(request.uri.path)
                ? 200
                : 404
          : request.uri.path.startsWith('/www.gutenberg.org/')
          ? primaryCode ?? responseCode
          : mirrorPath != null &&
                request.uri.path != '/gutenberg.pglaf.org$mirrorPath'
          ? 404
          : responseCode;
      if (responseCode == 302) {
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://insecure.example/book.epub',
        );
      } else {
        final content = bodies[request.uri.path] ?? bytes;
        final body = compressed ? gzip.encode(content) : content;
        if (compressed) {
          request.response.headers.set('Content-Encoding', 'gzip');
        }
        request.response.contentLength = body.length;
        request.response.add(body);
      }
      await request.response.close();
    });
    var sequence = 0;
    downloads = CatalogDownloads(
      catalog,
      folders,
      () async => '${root.path}/download-${sequence++}',
      client: () => _LocalClient(
        Uri.parse('http://127.0.0.1:${server.port}/'),
        requests,
        primaryFailure: primaryFailure,
        onPrimaryFailure: onPrimaryFailure,
      ),
    );
  });
  tearDown(() async {
    if (wait?.isCompleted == false) wait!.complete();
    if (partialRead?.isCompleted == false) partialRead!.complete();
    await server.close(force: true);
    await folders.close();
    await catalog.close();
    await store.close();
    root.deleteSync(recursive: true);
  });

  Future<({Book book, bool existing})> add({
    String catalogId = 'gutenberg',
    String editionId = '0:0',
    String? location,
    CancellationToken? token,
    void Function(int received, int? total)? progress,
  }) async {
    final option = (await folders.saveOptions()).locations
        .where((g) => g.connection.id == location)
        .firstOrNull;
    return downloads.add(
      bookId: '0',
      catalogId: catalogId,
      editionId: editionId,
      locationId: location,
      destination: option == null
          ? null
          : (
              generation: option.generation,
              directory: option.connection.directory,
            ),
      cancellation: token ?? CancellationToken(),
      progress: progress,
    );
  }

  Future<Directory> connect() async {
    final target = Directory('${root.path}/connected')..createSync();
    await folders.add(
      LibraryConnection('folder', 'My books', 'folder', {
        'kind': 'path',
        'grant': target.path,
      }),
    );
    return target;
  }

  void acquisitionUrl(String url) {
    final db = sqlite3.open('${root.path}/catalog/catalog.sqlite3');
    try {
      db.execute(
        "UPDATE editions SET acquisition_url = ? WHERE source_edition_id = '0:0'",
        [url],
      );
    } finally {
      db.close();
    }
  }

  group('Aozora Bunko', () {
    const page = '/www.aozora.gr.jp/cards/000879/files/43016_16836.html';
    const png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3];
    // Work 43016, トロッコ: a Shift_JIS page whose one gaiji reads as text.
    final torokko = File('packages/shosai_core/test/fixtures/aozora_43016.html')
        .readAsBytesSync();
    // An ASCII page, which Shift_JIS shares, showing one illustration.
    final illustrated =
        '<?xml version="1.0" encoding="Shift_JIS"?>'
                '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
                '<div class="main_text">Torokko<br />'
                '<img src="fig1.png" alt="A trolley" class="illustration" />'
                '</div></body></html>'
            .codeUnits;
    final rejected = throwsA(
      isA<LocationException>().having(
        (e) => e.failure,
        'failure',
        LocationFailure.offline,
      ),
    );
    Future<({Book book, bool existing})> addAozora() =>
        add(catalogId: 'aozora', editionId: '043016');
    List<String> paths() => [for (final url in requests) url.path];
    Map<String, List<int>> files(Book book) => {
      for (final file in ZipDecoder().decodeBytes(
        File(book.path).readAsBytesSync(),
      ))
        file.name: file.content,
    };
    setUp(() {
      final db = sqlite3.open('${root.path}/catalog/catalog.sqlite3');
      try {
        db.execute(
          "INSERT INTO sources VALUES ('aozora', '青空文庫', "
          "'https://www.aozora.gr.jp', NULL, NULL)",
        );
        db.execute(
          "INSERT INTO editions VALUES ('aozora', '043016', '0', 'トロッコ', "
          "'新字新仮名', 9, 'ja', "
          "'https://www.aozora.gr.jp/cards/000879/card43016.html', "
          "'Public domain in Japan.', 'https:/$page', "
          "'xhtml', NULL, NULL)",
        );
      } finally {
        db.close();
      }
    });
    Future<void> nothingPublished() async {
      expect((await library.page()).books, isEmpty);
      expect(
        await store.read(
          (db) => db.select('SELECT 1 FROM catalog_acquisitions').length,
        ),
        0,
      );
      expect(
        root.listSync().where((f) => f.path.contains('/download-')),
        isEmpty,
      );
    }

    test('a profile edition\'s other address serves the page', () async {
      const other = '/www.aozora.gr.jp/cards/000879/files/43016_mirror.html';
      final db = sqlite3.open('${root.path}/catalog/catalog.sqlite3');
      try {
        db.execute(catalogProfileSchema);
        db.execute(
          "INSERT INTO profile_catalog VALUES ('aozora', '青空文庫', "
          "'${'0' * 64}')",
        );
        // Every edition of a profile catalog carries its rules.
        db.execute(
          "INSERT INTO profile_editions SELECT source_id, source_edition_id, "
          "1, NULL, '[]' FROM editions",
        );
        db.execute(
          'UPDATE profile_editions SET conversion = ?, alternates = ? '
          "WHERE source_edition_id = '043016'",
          [aozoraXhtmlConversion, '["https:/$other"]'],
        );
      } finally {
        db.close();
      }
      unavailable.add(page);
      bodies[other] = torokko;
      final saved = await addAozora();
      expect(saved.book.format, BookFormat.epub);
      expect(paths(), [
        '/cards/000879/files/43016_16836.html',
        '/cards/000879/files/43016_mirror.html',
      ]);
    });

    test('a page is added as one vertical EPUB', () async {
      bodies[page] = torokko;
      final saved = await addAozora();
      expect(saved.book.format, BookFormat.epub);
      expect(saved.book.path, endsWith('.epub'));
      // Its gaiji needs no image.
      expect(paths(), ['/cards/000879/files/43016_16836.html']);
      final chapter = openEpubBytes(File(saved.book.path).readAsBytesSync())
          .chapters
          .single;
      expect(chapter.writingMode, EpubWritingMode.verticalRl);
      expect(chapter.canonicalText, contains('石油の匀がしみついていた。'));
      // The same page adds the same bytes, so a second add finds the book.
      expect((await addAozora()).existing, true);
      expect(await library.catalogAcquisition(saved.book.contentHash), (
        sourceId: 'aozora',
        editionId: '043016',
        bookId: '0',
      ));
    });

    test('illustrations come from where the page was served', () async {
      const moved = '/www.aozora.gr.jp/cards/000879/files/moved/43016.html';
      redirects[page] = 'moved/43016.html';
      bodies[moved] = illustrated;
      bodies['/www.aozora.gr.jp/cards/000879/files/moved/fig1.png'] = png;
      final saved = await addAozora();
      expect(paths(), [
        '/cards/000879/files/43016_16836.html',
        '/cards/000879/files/moved/43016.html',
        '/cards/000879/files/moved/fig1.png',
      ]);
      expect(files(saved.book)['OEBPS/images/0.png'], png);
      final blocks = openEpubBytes(File(saved.book.path).readAsBytesSync())
          .chapters
          .single
          .blocks;
      expect(blocks.whereType<EpubImage>().single.alt, 'A trolley');
    });

    test('a missing illustration fails the add without publishing', () async {
      bodies[page] = illustrated;
      await expectLater(addAozora(), rejected);
      expect(paths(), [
        '/cards/000879/files/43016_16836.html',
        '/cards/000879/files/fig1.png',
      ]);
      await nothingPublished();
    });

    test('a redirect away from Aozora is refused', () async {
      bodies[page] = illustrated;
      redirects['/www.aozora.gr.jp/cards/000879/files/fig1.png'] =
          'https://images.example/fig1.png';
      await expectLater(
        addAozora(),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.malformed,
          ),
        ),
      );
      expect(requests.map((url) => url.host), everyElement('www.aozora.gr.jp'));
      await nothingPublished();
    });

    test('illustrations share one size budget', () async {
      bodies[page] = illustrated;
      bodies['/www.aozora.gr.jp/cards/000879/files/fig1.png'] = List.filled(
        maxAozoraImageBytes + 1,
        0,
      );
      await expectLater(
        addAozora(),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.limitExceeded,
          ),
        ),
      );
      await nothingPublished();
    });
  });

  for (final (variant, filename) in [
    ('epub.noimages', 'pg1342.epub'),
    ('epub.images', 'pg1342-images.epub'),
    ('epub3.images', 'pg1342-images-3.epub'),
  ]) {
    test('source maintenance uses the same $variant on the mirror', () async {
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.$variant');
      primaryCode = 503;
      mirrorPath = '/cache/epub/1342/$filename';
      final saved = await add();
      expect(saved.existing, false);
      expect(File(saved.book.path).readAsBytesSync(), bytes);
      expect(saved.book.lastRead, isNull);
      expect((await library.page()).books.single.id, saved.book.id);
      expect(requests.map((url) => url.toString()), [
        'https://www.gutenberg.org/ebooks/1342.$variant',
        'https://gutenberg.pglaf.org$mirrorPath',
      ]);
    });
  }

  test('a working original source needs no mirror', () async {
    acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
    final saved = await add();
    expect(File(saved.book.path).readAsBytesSync(), bytes);
    expect(requests, hasLength(1));
  });

  test('a permanent proxy CONNECT denial never tries the mirror', () async {
    acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxy.close(force: true));
    final connects = <String>[];
    proxy.listen((request) async {
      expect(request.method, 'CONNECT');
      connects.add(request.headers.value(HttpHeaders.hostHeader)!);
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
    });
    downloads = CatalogDownloads(
      catalog,
      folders,
      () async => '${root.path}/download-proxy',
      client: () =>
          HttpClient()..findProxy = (_) => 'PROXY 127.0.0.1:${proxy.port}',
    );
    await expectLater(add(), throwsA(isA<LocationException>()));
    expect(connects, ['www.gutenberg.org:443']);
    expect((await library.page()).books, isEmpty);
    expect(
      root.listSync().where((f) => f.path.contains('/download-')),
      isEmpty,
    );
  });

  for (final error in [
    const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
    const TlsException('TLS trust failure'),
  ]) {
    test('TLS failure is terminal without publishing: $error', () async {
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
      primaryFailure = error;
      await expectLater(add(), throwsA(same(error)));
      expect(requests, [
        Uri.parse('https://www.gutenberg.org/ebooks/1342.epub.noimages'),
      ]);
      expect((await library.page()).books, isEmpty);
      expect(
        root.listSync().where((f) => f.path.contains('/download-')),
        isEmpty,
      );
    });
  }

  for (final error in [
    const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
    const HttpException('Proxy CONNECT denied'),
  ]) {
    test(
      'cancellation takes precedence over connection failure: $error',
      () async {
        acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
        final token = CancellationToken();
        primaryFailure = error;
        onPrimaryFailure = token.cancel;
        await expectLater(
          add(token: token),
          throwsA(
            isA<CoreException>().having(
              (e) => e.kind,
              'kind',
              CoreErrorKind.cancelled,
            ),
          ),
        );
        expect(requests, hasLength(1));
        expect((await library.page()).books, isEmpty);
      },
    );
  }

  test('transient socket failure recovers with the matching mirror', () async {
    acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
    primaryFailure = const SocketException('Connection reset by peer');
    mirrorPath = '/cache/epub/1342/pg1342.epub';
    final saved = await add();
    expect(File(saved.book.path).readAsBytesSync(), bytes);
    expect((await library.page()).books.single.id, saved.book.id);
    expect(requests.map((url) => url.toString()), [
      'https://www.gutenberg.org/ebooks/1342.epub.noimages',
      'https://gutenberg.pglaf.org$mirrorPath',
    ]);
  });

  test(
    'a disconnected body is replaced by the complete mirror edition',
    () async {
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
      partialRead = Completer<void>();
      final received = <int>[];
      final saved = await add(
        progress: (count, _) {
          received.add(count);
          if (count > 0 && !partialRead!.isCompleted) partialRead!.complete();
        },
      );
      expect(received.first, greaterThan(0));
      expect(received, contains(0));
      expect(received.last, bytes.length);
      expect(File(saved.book.path).readAsBytesSync(), bytes);
      expect((await library.page()).books.single.id, saved.book.id);
      expect(requests.map((url) => url.toString()), [
        'https://www.gutenberg.org/ebooks/1342.epub.noimages',
        'https://gutenberg.pglaf.org/cache/epub/1342/pg1342.epub',
      ]);
    },
  );

  test('both unavailable sources fail once each without publishing', () async {
    acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
    responseCode = 503;
    await expectLater(add(), throwsA(isA<LocationException>()));
    expect(requests, hasLength(2));
    expect((await library.page()).books, isEmpty);
    expect(
      root.listSync().where((f) => f.path.contains('/download-')),
      isEmpty,
    );
  });

  for (final status in [403, 404, 429]) {
    test('HTTP $status is not retried through a mirror', () async {
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
      primaryCode = status;
      await expectLater(add(), throwsA(isA<LocationException>()));
      expect(requests, hasLength(1));
      expect((await library.page()).books, isEmpty);
    });
  }

  for (final url in [
    'https://other.example/ebooks/1342.epub.noimages',
    'https://www.gutenberg.org/ebooks/1342.epub',
    'https://www.gutenberg.org/ebooks/1342.epub.noimages?different=edition',
  ]) {
    test(
      'unknown acquisition URL is never mapped to another edition: $url',
      () async {
        acquisitionUrl(url);
        responseCode = 503;
        await expectLater(add(), throwsA(isA<LocationException>()));
        expect(requests, hasLength(1));
        expect((await library.page()).books, isEmpty);
      },
    );
  }

  test('Add is content-idempotent, preserves reading state and writes no duplicate to a new destination', () async {
    final first = await add();
    expect(first.existing, false);
    expect(first.book.storageKind, StorageKind.managed);
    expect(first.book.lastRead, isNull);
    final original = File(first.book.path).statSync();
    final target = await connect();
    final again = await add(location: 'folder');
    expect(again.existing, true);
    expect(again.book.id, first.book.id);
    expect(again.book.lastRead, isNull);
    expect(File(first.book.path).statSync().modified, original.modified);
    expect(target.listSync(), isEmpty);
    expect(
      root.listSync().where((f) => f.path.contains('/download-')),
      isEmpty,
    );
    expect((await library.page()).books, hasLength(1));
    // The edition the bytes came from is kept with them.
    expect(await library.catalogAcquisition(first.book.contentHash), (
      sourceId: 'gutenberg',
      editionId: '0:0',
      bookId: '0',
    ));
  });

  test(
    'the acquisition commits with the saved book, even when caching it fails',
    () async {
      await connect();
      // A file where the cache directory goes fails the copy kept on this
      // device, after the book is saved and admitted.
      File('${root.path}/cache').writeAsStringSync('');
      await expectLater(add(location: 'folder'), throwsA(anything));
      final books = (await library.page()).books;
      expect(books, hasLength(1));
      expect(await library.catalogAcquisition(books.single.contentHash), (
        sourceId: 'gutenberg',
        editionId: '0:0',
        bookId: '0',
      ));
    },
  );

  group('a profile catalog', () {
    // Names its catalog, mirror and acquisition on the edition, from a
    // source with no rule of its own, so the merged adapter cannot apply.
    void profile({required String rel}) {
      final db = sqlite3.open('${root.path}/catalog/catalog.sqlite3');
      try {
        db.execute(catalogProfileSchema);
        db.execute(
          "INSERT INTO sources VALUES ('press', 'The Press', "
          "'https://press.example', NULL, NULL)",
        );
        db.execute(
          "UPDATE editions SET source_id = 'press' "
          "WHERE source_edition_id = '0:0'",
        );
        db.execute(
          "INSERT INTO profile_catalog VALUES ('catalog-list', 'Reading List', "
          "'${'0' * 64}')",
        );
        db.execute('INSERT INTO profile_editions VALUES (?, ?, ?, ?, ?)', [
          'press',
          '0:0',
          rel == 'buy' ? 0 : 1,
          null,
          '["https://gutenberg.pglaf.org/cache/epub/1342/pg1342.epub"]',
        ]);
      } finally {
        db.close();
      }
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
    }

    test('tries the edition\'s own other address and saves under the catalog', () async {
      profile(rel: 'open-access');
      primaryCode = 503;
      mirrorPath = '/cache/epub/1342/pg1342.epub';
      final target = await connect();
      await add(catalogId: 'catalog-list', location: 'folder');
      expect(requests.map((url) => url.toString()), [
        'https://www.gutenberg.org/ebooks/1342.epub.noimages',
        'https://gutenberg.pglaf.org/cache/epub/1342/pg1342.epub',
      ]);
      expect(
        File(
          '${target.path}/Reading List/Pride and Prejudice - Jane Austen.epub',
        ).readAsBytesSync(),
        bytes,
      );
    });

    test('an edition for sale is not downloaded', () async {
      profile(rel: 'buy');
      await expectLater(
        add(catalogId: 'catalog-list'),
        throwsA(isA<CoreException>()),
      );
      expect(requests, isEmpty);
    });
  });

  test('a source the application has never heard of saves under its catalog name made portable, with no other source\'s mirror', () async {
    final db = sqlite3.open('${root.path}/catalog/catalog.sqlite3');
    try {
      db.execute(
        "INSERT INTO sources VALUES ('poetry', 'Poetry / 詩歌', "
        "'https://poetry.example', NULL, NULL)",
      );
      db.execute(
        "UPDATE editions SET source_id = 'poetry' "
        "WHERE source_edition_id = '0:0'",
      );
    } finally {
      db.close();
    }
    // Shaped like a Gutenberg link that has a mirror, from another source.
    acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
    primaryCode = 503;
    final target = await connect();
    await expectLater(
      add(catalogId: 'poetry', location: 'folder'),
      throwsA(isA<LocationException>()),
    );
    expect(requests, hasLength(1));
    primaryCode = null;
    await add(catalogId: 'poetry', location: 'folder');
    expect(
      File('${target.path}/Poetry 詩歌/Pride and Prejudice - Jane Austen.epub')
          .readAsBytesSync(),
      bytes,
    );
  });

  test('matching preferred filename is adopted without rewriting; a differing collision gets the lowest free suffix', () async {
    final target = await connect();
    final source = Directory('${target.path}/Project Gutenberg')..createSync();
    final name = 'Pride and Prejudice - Jane Austen.epub';
    final original = File('${source.path}/$name')..writeAsBytesSync(bytes);
    final modified = original.statSync().modified;
    final adopted = await add(location: 'folder');
    expect(source.listSync(), hasLength(1));
    expect(original.statSync().modified, modified);
    expect(adopted.book.located, true);
    expect(
      await folders.withBookFile(
        adopted.book,
        (path) => File(path).readAsBytes(),
      ),
      bytes,
    );

    // Another valid EPUB with different bytes (ZIP archive comment).
    final changed = [...bytes, 120];
    changed[bytes.length - 2] = 1;
    bytes = changed;
    final second = await add(location: 'folder');
    expect(second.book.id, isNot(adopted.book.id));
    expect(original.readAsBytesSync(), isNot(bytes));
    expect(
      File('${source.path}/Pride and Prejudice - Jane Austen (2).epub')
          .readAsBytesSync(),
      bytes,
    );
    expect(source.listSync(), hasLength(2));
  });

  test('portable case/normalization collisions are not replaced and a file cannot be treated as a source folder', () async {
    final target = await connect();
    File('${target.path}/Project Gutenberg').writeAsStringSync('keep me');
    final source = Directory('${target.path}/Project Gutenberg (2)')
      ..createSync();
    final collision = File(
      '${source.path}/PRIDE AND PREJUDICE - JANE AUSTEN.EPUB',
    )..writeAsStringSync('different');
    final saved = await add(location: 'folder');
    expect(saved.book.located, true);
    expect(collision.readAsStringSync(), 'different');
    expect(
      File('${source.path}/Pride and Prejudice - Jane Austen (2).epub')
          .readAsBytesSync(),
      bytes,
    );
  });

  test(
    'invalid bytes and HTTPS downgrade never publish or admit a book',
    () async {
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
      final target = await connect();
      bytes = [1, 2, 3, 4];
      await expectLater(add(location: 'folder'), throwsA(isA<CoreException>()));
      responseCode = 302;
      await expectLater(add(location: 'folder'), throwsA(isA<CoreException>()));
      expect(target.listSync(), isEmpty);
      expect((await library.page()).books, isEmpty);
      expect(
        root.listSync().where((f) => f.path.contains('/download-')),
        isEmpty,
      );
    },
  );

  for (final repair in [false, true]) {
    test(
      'failed local admission rolls back and retry adopts published bytes (repair: $repair)',
      () async {
        final target = await connect();
        Book? previous;
        if (repair) {
          final stage = File('${root.path}/old-stage.epub')
            ..writeAsBytesSync(bytes);
          previous = (await library.importFile(
            stage.path,
            managed: false,
          )).book!;
          await library.updateProgress(previous.id, 0.375);
          stage.deleteSync();
          final source = Directory('${target.path}/Project Gutenberg')
            ..createSync();
          File('${source.path}/Pride and Prejudice - Jane Austen.epub')
              .writeAsStringSync('occupied');
        }
        await store.transaction(
          (db) => db.execute(
            "CREATE TRIGGER fault BEFORE INSERT ON book_locators BEGIN SELECT RAISE(ABORT, 'fixture storage failure'); END",
          ),
        );
        await expectLater(
          add(location: 'folder'),
          throwsA(isA<CoreException>()),
        );
        expect((await library.page()).books, hasLength(repair ? 1 : 0));
        final published = File(
          '${target.path}/Project Gutenberg/Pride and Prejudice - Jane Austen${repair ? ' (2)' : ''}.epub',
        );
        final modified = published.statSync().modified;
        await store.transaction((db) => db.execute('DROP TRIGGER fault'));
        final saved = await add(location: 'folder');
        expect((await library.page()).books, hasLength(1));
        expect(saved.existing, repair);
        if (repair) {
          expect(saved.book.id, previous!.id);
          expect(saved.book.progress, 0.375);
        }
        expect(published.statSync().modified, modified);
        expect(published.parent.listSync(), hasLength(repair ? 2 : 1));
        expect(
          await folders.withBookFile(
            saved.book,
            (path) => File(path).readAsBytes(),
          ),
          bytes,
        );
      },
    );
  }

  test('Add honors the displayed destination even when it changes before catalog lookup', () async {
    final target = await connect();
    for (final name in ['Original', 'Changed']) {
      Directory('${target.path}/$name').createSync();
    }
    await folders.configure('folder', directory: 'Original', label: 'Original');
    final option = (await folders.saveOptions()).locations.single;
    await folders.configure('folder', directory: 'Changed', label: 'Changed');
    await expectLater(
      downloads.add(
        bookId: '0',
        catalogId: 'gutenberg',
        editionId: '0:0',
        locationId: 'folder',
        destination: (
          generation: option.generation,
          directory: option.connection.directory,
        ),
        cancellation: CancellationToken(),
      ),
      throwsA(isA<CatalogDestinationChanged>()),
    );
    expect(Directory('${target.path}/Original').listSync(), isEmpty);
    expect(Directory('${target.path}/Changed').listSync(), isEmpty);
    expect((await library.page()).books, isEmpty);
  });

  test('changing the selected directory during download requires reselection and writes nowhere', () async {
    final target = await connect();
    for (final name in ['Original', 'Changed']) {
      Directory('${target.path}/$name').createSync();
    }
    await folders.configure('folder', directory: 'Original', label: 'Original');
    wait = Completer<void>();
    final pending = add(location: 'folder');
    final failure = expectLater(
      pending,
      throwsA(isA<CatalogDestinationChanged>()),
    );
    await arrived.future;
    await folders.configure('folder', directory: 'Changed', label: 'Changed');
    wait!.complete();
    await failure;
    expect(Directory('${target.path}/Original').listSync(), isEmpty);
    expect(Directory('${target.path}/Changed').listSync(), isEmpty);
    expect((await library.page()).books, isEmpty);
    final saved = await add(location: 'folder');
    expect(
      await folders.withBookFile(
        saved.book,
        (path) => File(path).readAsBytes(),
      ),
      bytes,
    );
    expect(Directory('${target.path}/Original').listSync(), isEmpty);
  });

  test(
    'gzip transfers validate decoded book bytes rather than wire length',
    () async {
      compressed = true;
      expect(gzip.encode(bytes).length, isNot(bytes.length));
      final saved = await add();
      expect(File(saved.book.path).readAsBytesSync(), bytes);
      expect((await library.page()).books, hasLength(1));
    },
  );

  test('unsupported destination items reserve portable names without being read or adopted', () async {
    final target = await connect();
    final adapter = _InterceptSave(
      await FolderLocation.open('folder', target.path),
      true,
      occupied: [
        LocationEntry(
          key: 'unowned-folder',
          name: 'Project Gutenberg',
          isDirectory: true,
          readable: false,
        ),
        LocationEntry(
          key: 'unsupported-item',
          name: 'PRIDE AND PREJUDICE - JANE AUSTEN.EPUB',
          isDirectory: false,
          size: bytes.length,
          readable: false,
        ),
      ],
    );
    await folders.close();
    folders = LibraryFolders(
      Preferences(store),
      library,
      LibraryLocations(store),
      () async => '${root.path}/stage',
      BookFileCache(store, '${root.path}/cache'),
      providers: [_SaveProvider(adapter)],
    );
    final result = await folders.saveDownloadedBook(
      'packages/shosai_core/test/fixtures/sample.epub',
      locationId: 'folder',
      destination: (
        generation: (await folders.saveOptions()).locations.single.generation,
        directory: null,
      ),
      catalog: 'Project Gutenberg',
      title: 'Pride and Prejudice',
      author: 'Jane Austen',
      format: BookFormat.epub,
      acquisition: _acquisition,
    );
    expect(
      File(
        '${target.path}/Project Gutenberg (2)/Pride and Prejudice - Jane Austen (2).epub',
      ).readAsBytesSync(),
      bytes,
    );
    expect(
      await folders.withBookFile(
        result.book,
        (path) => File(path).readAsBytes(),
      ),
      bytes,
    );
  });

  test('saving keeps its 100k-entry budget independent of discovery', () async {
    final target = await connect();
    final adapter = _LargeSaveInventory(
      await FolderLocation.open('folder', target.path),
    );
    await folders.close();
    folders = LibraryFolders(
      Preferences(store),
      library,
      LibraryLocations(store),
      () async => '${root.path}/stage',
      BookFileCache(store, '${root.path}/cache'),
      providers: [_SaveProvider(adapter)],
    );
    Future<({Book book, bool existing})> save() async =>
        folders.saveDownloadedBook(
          'packages/shosai_core/test/fixtures/sample.epub',
          locationId: 'folder',
          destination: (
            generation:
                (await folders.saveOptions()).locations.single.generation,
            directory: null,
          ),
          catalog: 'Project Gutenberg',
          title: 'Pride and Prejudice',
          author: 'Jane Austen',
          format: BookFormat.epub,
          acquisition: _acquisition,
        );
    await expectLater(
      save(),
      throwsA(
        isA<CoreException>().having(
          (error) => error.kind,
          'budget',
          CoreErrorKind.limitExceeded,
        ),
      ),
    );
    expect(target.listSync(), isEmpty);
    expect((await library.page()).books, isEmpty);

    adapter.count = 100000;
    final saved = await save();
    expect(
      await folders.withBookFile(
        saved.book,
        (path) => File(path).readAsBytes(),
      ),
      bytes,
    );
  });

  for (final lateCancel in [false, true]) {
    test(
      'save ${lateCancel ? 'finishes association after late cancellation' : 'adopts a concurrent identical publication without a suffix'}',
      () async {
        final target = await connect();
        final adapter = _InterceptSave(
          await FolderLocation.open('folder', target.path),
          lateCancel,
        );
        await folders.close();
        folders = LibraryFolders(
          Preferences(store),
          library,
          LibraryLocations(store),
          () async => '${root.path}/stage',
          BookFileCache(store, '${root.path}/cache'),
          providers: [_SaveProvider(adapter)],
        );
        final token = CancellationToken();
        final result = await folders.saveDownloadedBook(
          'packages/shosai_core/test/fixtures/sample.epub',
          locationId: 'folder',
          destination: (
            generation:
                (await folders.saveOptions()).locations.single.generation,
            directory: null,
          ),
          catalog: 'Project Gutenberg',
          title: 'Pride and Prejudice',
          author: 'Jane Austen',
          format: BookFormat.epub,
          acquisition: _acquisition,
          cancellation: token,
        );
        expect(token.isCancelled, lateCancel);
        expect(result.book.located, true);
        expect(
          Directory('${target.path}/Project Gutenberg').listSync(),
          hasLength(1),
        );
        expect(
          await folders.withBookFile(
            result.book,
            (path) => File(path).readAsBytes(),
          ),
          bytes,
        );
      },
    );
  }

  test(
    'cancelling a stalled download cleans staging and admits nothing',
    () async {
      acquisitionUrl('https://www.gutenberg.org/ebooks/1342.epub.noimages');
      wait = Completer<void>();
      final token = CancellationToken();
      final pending = add(token: token);
      final failure = expectLater(
        pending,
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.cancelled,
          ),
        ),
      );
      await arrived.future;
      token.cancel();
      await failure;
      expect(requests, hasLength(1));
      expect((await library.page()).books, isEmpty);
      expect(
        root.listSync().where((f) => f.path.contains('/download-')),
        isEmpty,
      );
    },
  );

  group('handed books', () {
    late Directory handed;
    setUp(() async {
      handed = Directory('${root.path}/handed')..createSync();
      // Production staging paths are unique per call, like DocumentSnapshots.
      await folders.close();
      var staged = 0;
      folders = LibraryFolders(
        Preferences(store),
        library,
        LibraryLocations(store),
        () async => '${root.path}/stage-${staged++}',
        BookFileCache(store, '${root.path}/cache'),
      );
    });

    String hand(String name, [List<int>? content]) =>
        (File('${handed.path}/$name')..writeAsBytesSync(content ?? bytes)).path;

    test(
      'are saved at the top of the save location under their cleaned names',
      () async {
        final target = await connect();
        final pdf = File('packages/shosai_core/test/fixtures/sample.pdf')
            .readAsBytesSync();
        // Each new book is matched to the catalog (RFD 25).
        var matches = 0;
        library.onCatalogMatchNeeded = () => matches++;
        final report = await folders.saveHandedBooks([
          hand('Notes: Draft?.epub'),
          hand('CON.pdf', pdf),
        ]);
        expect(report.failed, 0);
        expect(report.imported, 2);
        expect(target.listSync().map((e) => e.uri.pathSegments.last).toSet(), {
          'Notes Draft.epub',
          '_CON.pdf',
        });
        expect(
          File('${target.path}/Notes Draft.epub').readAsBytesSync(),
          bytes,
        );
        expect(report.items.map((i) => i.book!.located), [true, true]);
        expect(Directory('${root.path}/books').existsSync(), false);
        expect(matches, 2);
        // The same bytes handed again add no book.
        await folders.saveHandedBooks([hand('Again.pdf', pdf)]);
        expect(matches, 2);
      },
    );

    test('a taken name with other bytes gets the next number', () async {
      final target = await connect();
      File('${target.path}/NOTES.epub').writeAsBytesSync([1, 2, 3]);
      Directory('${target.path}/notes (2).epub').createSync();
      final report = await folders.saveHandedBooks([hand('Notes.epub')]);
      expect(report.imported, 1);
      expect(File('${target.path}/NOTES.epub').readAsBytesSync(), [1, 2, 3]);
      expect(File('${target.path}/Notes (3).epub').readAsBytesSync(), bytes);
    });

    for (final published in [false, true]) {
      for (final failure in [
        LocationFailure.offline,
        LocationFailure.revoked,
      ]) {
        test(
          'lost upload response ($failure, published: $published)',
          () async {
            final target = await connect();
            final original = File('${target.path}/Notes.epub')
              ..writeAsBytesSync([1, 2, 3]);
            await folders.close();
            folders = LibraryFolders(
              Preferences(store),
              library,
              LibraryLocations(store),
              () async => '${root.path}/recovery-stage',
              BookFileCache(store, '${root.path}/recovery-cache'),
              providers: [
                _SaveProvider(
                  _InterceptSave(
                    await FolderLocation.open('folder', target.path),
                    false,
                    failure: failure,
                    failBeforePublication: !published,
                  ),
                ),
              ],
            );
            final report = await folders.saveHandedBooks([hand('Notes.epub')]);
            final recovered = published && failure == LocationFailure.offline;
            expect(report.imported, recovered ? 1 : 0);
            expect(report.failed, recovered ? 0 : 1);
            expect((await library.page()).books, hasLength(recovered ? 1 : 0));
            expect(original.readAsBytesSync(), [1, 2, 3]);
            expect(target.listSync(), hasLength(published ? 2 : 1));
            if (published) {
              expect(
                File('${target.path}/Notes (2).epub').readAsBytesSync(),
                bytes,
              );
            }
            expect(Directory('${root.path}/books').existsSync(), false);
            if (recovered) {
              final book = report.items.single.book!;
              expect(book.located, true);
              expect(await LibraryLocations(store).copies(book.contentHash), [
                (
                  locator: (locationId: 'folder', key: 'Notes (2).epub'),
                  failure: null,
                ),
              ]);
              expect(
                await folders.withBookFile(
                  book,
                  (path) => File(path).readAsBytes(),
                ),
                bytes,
              );
            }
          },
        );
      }
    }

    test(
      'the same bytes under the plain name are adopted, not written again',
      () async {
        final target = await connect();
        File('${target.path}/notes.EPUB').writeAsBytesSync(bytes);
        final report = await folders.saveHandedBooks([hand('Notes.epub')]);
        expect(report.imported, 1);
        expect(target.listSync(), hasLength(1));
        expect(
          await folders.withBookFile(
            report.items.single.book!,
            (path) => File(path).readAsBytes(),
          ),
          bytes,
        );
      },
    );

    test(
      'an extensionless staged copy takes the name it was handed under',
      () async {
        final target = await connect();
        final report = await folders.saveHandedBooks(
          [hand('Document')],
          names: ['こころ.epub'],
        );
        expect(report.imported, 1);
        expect(File('${target.path}/こころ.epub').readAsBytesSync(), bytes);
      },
    );

    test('books already kept privately stay there; without a location new ones go private', () async {
      final private = await folders.saveHandedBooks([hand('Kept.epub')]);
      final kept = private.items.single.book!;
      expect(kept.managed, true);
      expect(kept.path, endsWith('/books/${kept.contentHash}.epub'));
      final target = await connect();
      final again = await folders.saveHandedBooks([hand('Again.epub')]);
      expect(again.items.single.duplicate, true);
      expect(again.items.single.book!.id, kept.id);
      expect(target.listSync(), isEmpty);
      expect(File(kept.path).readAsBytesSync(), bytes);
    });

    test('a reused handed path saves each new book on its own', () async {
      final target = await connect();
      final pdf = File('packages/shosai_core/test/fixtures/sample.pdf')
          .readAsBytesSync();
      final first = await folders.saveHandedBooks([hand('Notes.pdf', pdf)]);
      final second = await folders.saveHandedBooks([
        hand('Notes.pdf', [...pdf, 10]),
      ]);
      expect(first.failed + second.failed, 0);
      expect(second.items.single.book!.id, isNot(first.items.single.book!.id));
      expect(
        await folders.withBookFile(
          second.items.single.book!,
          (path) => File(path).readAsBytes(),
        ),
        [...pdf, 10],
      );
      expect(target.listSync(), hasLength(2));
    });

    test('a saved copy that went missing is saved again', () async {
      final target = await connect();
      final first = await folders.saveHandedBooks([hand('Notes.epub')]);
      File('${target.path}/Notes.epub').deleteSync();
      for (final cached in Directory('${root.path}/cache').listSync()) {
        cached.deleteSync(recursive: true);
      }
      // The new copy's facts may change what the catalog matches (RFD 24).
      var matches = 0;
      library.onCatalogMatchNeeded = () => matches++;
      final again = await folders.saveHandedBooks([hand('Notes.epub')]);
      expect(again.failed, 0);
      expect(again.items.single.book!.id, first.items.single.book!.id);
      expect(File('${target.path}/Notes.epub').readAsBytesSync(), bytes);
      expect(matches, 1);
    });

    test(
      'a missing saved copy handed back to Private opens privately',
      () async {
        final target = await connect();
        final first = await folders.saveHandedBooks([hand('Notes.epub')]);
        File('${target.path}/Notes.epub').deleteSync();
        for (final cached in Directory('${root.path}/cache').listSync()) {
          cached.deleteSync(recursive: true);
        }
        await expectLater(
          folders.withBookFile(first.items.single.book!, (_) async {}),
          throwsA(isA<LocationException>()),
        );
        await folders.selectSaveLocation(null);
        final again = await folders.saveHandedBooks([hand('Notes.epub')]);
        final book = again.items.single.book!;
        expect(book.id, first.items.single.book!.id);
        expect(book.managed, true);
        expect(book.locationFailure, isNull);
        final reopened = (await library.get(book.id))!;
        expect(reopened.locationFailure, isNull);
        expect(
          await folders.withBookFile(
            reopened,
            (path) => File(path).readAsBytes(),
          ),
          bytes,
        );
        expect(target.listSync(), isEmpty);
      },
    );

    test('a damaged private copy is repaired where it is', () async {
      final kept = (await folders.saveHandedBooks([hand('Kept.epub')]))
          .items
          .single
          .book!;
      File(kept.path).writeAsBytesSync([1, 2, 3, 4, 5, 6, 7]);
      final target = await connect();
      final again = await folders.saveHandedBooks([hand('Kept.epub')]);
      expect(again.items.single.book!.id, kept.id);
      expect(File(kept.path).readAsBytesSync(), bytes);
      expect(target.listSync(), isEmpty);
    });

    test('a dotted handed name keeps its inner dots and its content decides the format', () async {
      final target = await connect();
      final pdf = File('packages/shosai_core/test/fixtures/sample.pdf')
          .readAsBytesSync();
      final report = await folders.saveHandedBooks(
        [hand('document', pdf), hand('document-2')],
        names: ['Paper.epub.pdf', 'Report.v2.epub'],
      );
      expect(report.failed, 0);
      expect(target.listSync().map((e) => e.uri.pathSegments.last).toSet(), {
        'Paper.epub.pdf',
        'Report.v2.epub',
      });
      expect(File('${target.path}/Paper.epub.pdf').readAsBytesSync(), pdf);
    });

    test(
      'staged FB2 uses the provider name only when bytes have no signature',
      () async {
        final target = await connect();
        final pdf = File('packages/shosai_core/test/fixtures/sample.pdf')
            .readAsBytesSync();
        final report = await folders.saveHandedBooks(
          [
            hand(
              'document',
              '<FictionBook><body><section><p>Text</p></section></body></FictionBook>'
                  .codeUnits,
            ),
            hand('document-2', pdf),
            hand('document-3', '<not-a-book/>'.codeUnits),
          ],
          names: ['Reading.FB2', 'Renamed.fb2', 'Broken.fb2'],
        );
        expect(report.imported, 2);
        expect(report.failed, 1);
        expect(report.items.map((item) => item.book?.format), [
          BookFormat.fb2,
          BookFormat.pdf,
          null,
        ]);
        expect(target.listSync().map((e) => e.uri.pathSegments.last).toSet(), {
          'Reading.fb2',
          'Renamed.pdf',
        });
      },
    );

    test('staged TXT uses its provider name and validates UTF-8', () async {
      final report = await folders.saveHandedBooks(
        [
          hand('document', 'Line one\n  Line two'.codeUnits),
          hand('bad', [0xff]),
        ],
        names: ['Field notes.TXT', 'Broken.txt'],
      );
      expect((report.imported, report.failed), (1, 1));
      expect(report.items.first.book?.format, BookFormat.txt);
      expect(report.items.first.book?.title, 'Field notes');
      expect(report.items.last.error, isNotNull);
    });

    test(
      'staged Markdown accepts both suffixes and preserves title precedence',
      () async {
        final report = await folders.saveHandedBooks(
          [
            hand('document', '# First heading\n\nBody'.codeUnits),
            hand('second', 'Only prose'.codeUnits),
          ],
          names: ['Notebook.mD', 'Fallback.MARKDOWN'],
        );
        expect((report.imported, report.failed), (2, 0));
        expect(
          report.items.map((item) => (item.book?.format, item.book?.title)),
          [
            (BookFormat.markdown, 'First heading'),
            (BookFormat.markdown, 'Fallback'),
          ],
        );
      },
    );

    test('a failed file is reported and the rest are still saved', () async {
      final target = await connect();
      final report = await folders.saveHandedBooks([
        hand('broken.epub', [0, 1, 2]),
        hand('Fine.epub'),
      ]);
      expect(report.failed, 1);
      expect(report.imported, 1);
      expect(report.items.first.error, isNotNull);
      expect(target.listSync().map((e) => e.uri.pathSegments.last), [
        'Fine.epub',
      ]);
    });
  });

  test(
    'private choice survives reconnects and mobile never offers folder sources',
    () async {
      await connect();
      expect((await folders.saveOptions()).selected, 'folder');
      await folders.selectSaveLocation(null);
      expect((await folders.saveOptions()).selected, isNull);
      final mobile = LibraryFolders(
        Preferences(store),
        library,
        LibraryLocations(store),
        () async => '${root.path}/mobile-stage',
        BookFileCache(store, '${root.path}/mobile-cache'),
        folderSources: false,
      );
      expect((await mobile.saveOptions()).locations, isEmpty);
      await mobile.close();
    },
  );
}

class _SaveProvider implements ConnectionProvider {
  _SaveProvider(this.location);
  final LibrarySaveLocation location;
  @override
  String get id => 'folder';
  @override
  Future<LibraryLocation> open(LibraryConnection connection) async => location;
  @override
  Future<LibraryConnection> refresh(LibraryConnection connection) async =>
      connection;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InterceptSave implements LibrarySaveLocation, LibrarySaveInventory {
  _InterceptSave(
    this.location,
    this.lateCancel, {
    this.occupied = const [],
    this.failure,
    this.failBeforePublication = false,
  });
  final LibrarySaveLocation location;
  final bool lateCancel;
  final List<LocationEntry> occupied;
  final LocationFailure? failure;
  final bool failBeforePublication;
  var first = true;
  @override
  String get id => location.id;
  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) => location.list(
    directory: directory,
    cursor: cursor,
    limit: limit,
    cancellation: cancellation,
  );
  @override
  Future<LocationPage> listForSave({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) async {
    final page = await list(
      directory: directory,
      cursor: cursor,
      limit: limit,
      cancellation: cancellation,
    );
    return LocationPage([
      ...page.entries,
      ...occupied,
    ], nextCursor: page.nextCursor);
  }

  @override
  Future<LocationEntry> stat(String key, {CancellationToken? cancellation}) =>
      location.stat(key, cancellation: cancellation);
  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) => location.read(key, start: start, end: end, cancellation: cancellation);
  @override
  Future<LocationEntry> createDirectory(
    String name, {
    String? directory,
    CancellationToken? cancellation,
  }) => location.createDirectory(
    name,
    directory: directory,
    cancellation: cancellation,
  );
  @override
  Future<LocationEntry> createFile(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  }) async {
    if (failBeforePublication) throw LocationException(failure!);
    final result = await location.createFile(
      name,
      bytes,
      directory: directory,
      cancellation: cancellation,
    );
    if (failure != null) throw LocationException(failure!);
    if (lateCancel) cancellation?.cancel();
    if (first && !lateCancel) {
      first = false;
      throw const CoreException.conflict('Another device published first.');
    }
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LargeSaveInventory extends _InterceptSave {
  _LargeSaveInventory(LibrarySaveLocation location) : super(location, true);
  var count = 100001;

  @override
  Future<LocationPage> listForSave({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) async {
    final start = int.parse(cursor ?? '0');
    final end = (start + limit).clamp(0, count);
    return LocationPage([
      for (var i = start; i < end; i++)
        LocationEntry(
          key: 'reserved-$i',
          name: 'reserved-$i.txt',
          isDirectory: false,
          readable: false,
        ),
    ], nextCursor: end < count ? '$end' : null);
  }
}

const CatalogAcquisition _acquisition = (
  sourceId: 'gutenberg',
  editionId: '1342:epub.noimages',
  bookId: 'gutenberg:1342',
);
