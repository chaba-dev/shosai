import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

import 'support/library_fixtures.dart';

/// A location that serves one file's bytes and records the ranges read.
final class _Files implements LibraryLocation {
  _Files(this.files);

  final Map<String, Uint8List> files;
  final List<(String, int, int?)> reads = [];

  /// The revision [stat] reports for each key, as the provider has it now.
  final Map<String, String> revisions = {};

  /// Called before each read, so a test can change the file meanwhile.
  void Function()? onRead;

  @override
  String get id => 'cloud';

  @override
  Future<LocationPage> list({
    String? directory,
    String? cursor,
    int limit = 100,
    CancellationToken? cancellation,
  }) async => LocationPage(const []);

  @override
  Future<LocationEntry> stat(
    String key, {
    CancellationToken? cancellation,
  }) async => LocationEntry(
    key: key,
    name: key,
    isDirectory: false,
    size: files[key]!.length,
    revision: revisions[key],
  );

  @override
  Stream<List<int>> read(
    String key, {
    int start = 0,
    int? end,
    CancellationToken? cancellation,
  }) async* {
    reads.add((key, start, end));
    onRead?.call();
    final bytes = files[key]!;
    final stop = end == null || end > bytes.length ? bytes.length : end;
    // Two chunks, as a network body would arrive.
    final middle = start + (stop - start) ~/ 2;
    yield bytes.sublist(start, middle);
    yield bytes.sublist(middle, stop);
  }

  @override
  Future<LocationEntry> write(
    String name,
    Stream<List<int>> bytes, {
    String? directory,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();
}

LocationEntry _entry(String key, int size, {String revision = 'r1'}) =>
    LocationEntry(
      key: key,
      name: key,
      isDirectory: false,
      size: size,
      revision: revision,
    );

void main() {
  final epub = File(fixturePath('sample.epub')).readAsBytesSync();

  test(
    'previews an unopened EPUB through ranges, as import reads it',
    () async {
      final location = _Files({'book.epub': epub});
      // A cancellation token is in scope, as it is for every real preview;
      // nothing that holds one may be sent to the thumbnail's isolate.
      final preview = await previewEpub(
        location,
        _entry('book.epub', epub.length),
        cancellation: CancellationToken(),
      );
      final imported = await const EpubInspector().inspect(
        fixturePath('sample.epub'),
      );
      expect(preview.title, imported.title);
      expect(preview.author, imported.author);
      expect(preview.cover, imported.cover);
      expect(location.reads, isNotEmpty);
      expect(location.reads.every((read) => read.$3 != null), isTrue);
    },
  );

  test('an unknown size is asked of the location', () async {
    final location = _Files({'book.epub': epub});
    final preview = await previewEpub(
      location,
      const LocationEntry(
        key: 'book.epub',
        name: 'book.epub',
        isDirectory: false,
      ),
    );
    expect(preview.title, isNotNull);
  });

  test('a file that is not an EPUB fails as malformed', () async {
    final junk = Uint8List(1024);
    await expectLater(
      previewEpub(_Files({'x.epub': junk}), _entry('x.epub', junk.length)),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.malformed,
        ),
      ),
    );
  });

  test(
    'a preview lasts while its file is listed unchanged and unopened',
    () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('cloud', 'Cloud');
      final book = _entry('book.epub', epub.length);
      final other = _entry('other.epub', 10);
      await locations.scan('cloud', generation, [book, other]);
      const metadata = BookMetadata(title: '  A   Title ', author: 'Writer');

      expect(
        await locations.savePreview('cloud', generation, book, metadata),
        isNotNull,
      );
      final cover = Uint8List.fromList([1, 2, 3]);
      expect(
        await locations.savePreview(
          'cloud',
          generation,
          other,
          BookMetadata(cover: cover),
        ),
        isNotNull,
      );
      final previews = await locations.previews();
      final saved = previews[(locationId: 'cloud', key: 'book.epub')]!;
      expect(saved.title, 'A Title');
      expect(saved.author, 'Writer');
      expect(saved.hasCover, isFalse);
      expect(
        previews[(locationId: 'cloud', key: 'other.epub')]!.hasCover,
        isTrue,
      );
      expect(
        await locations.previewCover((locationId: 'cloud', key: 'other.epub')),
        cover,
      );

      // A changed file is read again; an unchanged one keeps its preview.
      await locations.scan('cloud', generation, [
        book,
        _entry('other.epub', 11, revision: 'r2'),
      ]);
      expect((await locations.previews()).keys, [
        (locationId: 'cloud', key: 'book.epub'),
      ]);

      // A preview read from bytes that are no longer listed is not kept.
      expect(
        await locations.savePreview('cloud', generation, other, metadata),
        isNull,
      );

      // Opening the file makes it a book; the preview goes.
      final imported = await t.importBook(
        t.copyFixture('sample.epub', 'book.epub'),
      );
      await locations.admit('cloud', generation, book, imported.contentHash);
      expect(await locations.previews(), isEmpty);
    },
  );

  test(
    'a preview from an old grant or a cleared catalog is not kept',
    () async {
      final t = await TempLibrary.create();
      final locations = LibraryLocations(t.store);
      final generation = await locations.connect('cloud', 'Cloud');
      final book = _entry('book.epub', epub.length);
      await locations.scan('cloud', generation, [book]);
      const metadata = BookMetadata(title: 'Title');

      final next = await locations.connect('cloud', 'Cloud');
      expect(
        await locations.savePreview('cloud', generation, book, metadata),
        isNull,
      );
      expect(
        await locations.savePreview('cloud', next, book, metadata),
        isNotNull,
      );

      await locations.clearCatalog('cloud');
      expect(await locations.previews(), isEmpty);

      await locations.scan('cloud', next, [book]);
      await locations.remove('cloud');
      expect(
        await locations.savePreview('cloud', next, book, metadata),
        isNull,
      );
    },
  );

  test('a ZIP comic previewed before Manga was kept, with Volume, is read '
      'again for its listed bytes and keeps its cover', () async {
    final t = await TempLibrary.create();
    final locations = LibraryLocations(t.store);
    final generation = await locations.connect('cloud', 'Cloud');
    // Provider ids, as Dropbox lists them: the name gives the format.
    LocationEntry entry(String key, String name, {String revision = 'r1'}) =>
        LocationEntry(
          key: key,
          name: name,
          isDirectory: false,
          size: 40,
          revision: revision,
        );
    final volume = entry('id:volume', 'Moon v1.cbz');
    final chapter = entry('id:chapter', 'Moon 2.cbz');
    final rar = entry('id:rar', 'Moon v2.cbr');
    final known = entry('id:known', 'Moon v3.cbz');
    await locations.scan('cloud', generation, [volume, chapter, rar, known]);
    BookMetadata comic({String? volume, String? number, bool? manga}) =>
        BookMetadata(
          title: 'Saved title',
          author: 'Saved author',
          cover: Uint8List.fromList([1, 2, 3]),
          publication: PublicationMetadata(
            comicSeries: 'Moon',
            volume: volume,
            comicNumber: number,
            comicManga: manga,
            comicInspected: true,
          ),
        );
    Future<void> save(LocationEntry e, BookMetadata m) async => expect(
      await locations.savePreview('cloud', generation, e, m, comicPreview: 2),
      isNotNull,
    );
    await save(volume, comic(volume: '1'));
    await save(chapter, comic(number: '2'));
    await save(rar, comic(volume: '2'));
    await save(known, comic(volume: '3', manga: true));
    Future<Set<String>> pending() async => {
      for (final MapEntry(:key, :value) in (await locations.previews()).entries)
        if (value.mangaPending) key.key,
    };
    Future<Set<String>> unpreviewed() async => {
      for (final l in await locations.unpreviewedFiles(['cloud'])) l.key,
    };
    expect(await pending(), {'id:volume'});
    expect(await unpreviewed(), {'id:volume'});

    // An answer for bytes listed differently since is discarded.
    await locations.scan('cloud', generation, [
      entry('id:volume', 'Moon v1.cbz', revision: 'r2'),
      chapter,
      rar,
      known,
    ]);
    expect(
      await locations.savePreview(
        'cloud',
        generation,
        volume,
        BookMetadata(
          publication: PublicationMetadata(
            comicSeries: 'Moon',
            volume: '1',
            comicManga: true,
            comicInspected: true,
          ),
        ),
        comicPreview: 1,
      ),
      isNull,
    );

    // The reread of the listed bytes, without the cover, keeps the cover.
    final listed = entry('id:volume', 'Moon v1.cbz', revision: 'r2');
    await save(listed, comic(volume: '1'));
    final before = await t.select(
      '''SELECT publication_metadata FROM
      library_source_previews WHERE locator_key = ?''',
      [listed.key],
    );
    expect(
      await locations.savePreview(
        'cloud',
        generation,
        listed,
        const BookMetadata(),
        comicPreview: 1,
      ),
      isNull,
    );
    expect(
      await t.select(
        '''SELECT publication_metadata FROM
      library_source_previews WHERE locator_key = ?''',
        [listed.key],
      ),
      before,
    );
    expect(await pending(), {'id:volume'});
    final coverOnly = await locations.savePreview(
      'cloud',
      generation,
      listed,
      BookMetadata(cover: Uint8List.fromList([4, 5, 6])),
      comicPreview: 2,
    );
    expect(coverOnly?.title, 'Saved title');
    expect(coverOnly?.author, 'Saved author');
    expect(coverOnly?.mangaPending, isTrue);
    expect(
      await t.select(
        '''SELECT publication_metadata FROM
      library_source_previews WHERE locator_key = ?''',
        [listed.key],
      ),
      before,
    );
    expect(
      await locations.savePreview(
        'cloud',
        generation,
        listed,
        BookMetadata(
          publication: PublicationMetadata(
            comicSeries: 'Moon',
            volume: '1',
            comicManga: true,
            comicInspected: true,
          ),
        ),
        comicPreview: 1,
      ),
      isNotNull,
    );
    expect(await pending(), isEmpty);
    expect(await unpreviewed(), isEmpty);
    expect(
      await locations.previewCover((locationId: 'cloud', key: 'id:volume')),
      [1, 2, 3],
    );
  });

  test('a pinned comic reread reads only the listed revision, and no RAR '
      'beyond its signature', () async {
    final zip = File(
      p.join('..', '..', 'fixtures', 'cbz', 'sample-manga.cbz'),
    ).readAsBytesSync();
    final rar = File(
      p.join('..', '..', 'fixtures', 'cbr', 'sample-rar5.cbr'),
    ).readAsBytesSync();
    final location = _Files({'zip': zip, 'rar': rar})
      ..revisions.addAll({'zip': 'r1', 'rar': 'r1'});
    const pinned = CbzPreviewer(includeCover: false, pinned: true);
    LocationEntry listed(String key, String? revision) => LocationEntry(
      key: key,
      name: '$key.cbz',
      isDirectory: false,
      size: location.files[key]!.length,
      revision: revision,
    );
    Future<Object?> outcome(LocationEntry entry) async {
      try {
        return await pinned.preview(location, entry);
      } on CoreException catch (error) {
        return error.kind;
      }
    }

    expect(await outcome(listed('zip', 'r1')), isA<BookMetadata>());
    // Not the listed revision, before or during the reads, or none listed.
    expect(await outcome(listed('zip', 'r0')), CoreErrorKind.unsupported);
    expect(await outcome(listed('zip', null)), CoreErrorKind.unsupported);
    // No listed size: refused before any read, not filled in from the live
    // file.
    location.reads.clear();
    expect(
      await outcome(
        const LocationEntry(
          key: 'zip',
          name: 'zip.cbz',
          isDirectory: false,
          revision: 'r1',
        ),
      ),
      CoreErrorKind.unsupported,
    );
    expect(location.reads, isEmpty);
    location.onRead = () => location.revisions['zip'] = 'r2';
    expect(await outcome(listed('zip', 'r1')), CoreErrorKind.unsupported);
    location.onRead = null;
    // A RAR named .cbz is refused after one block, not buffered.
    location.reads.clear();
    expect(await outcome(listed('rar', 'r1')), CoreErrorKind.unsupported);
    expect(location.reads, hasLength(1));
    // Unpinned, the same RAR still previews, as a .cbr does.
    expect(
      await const CbzPreviewer(
        includeCover: false,
      ).preview(location, listed('rar', 'r1')),
      isA<BookMetadata>(),
    );
  });

  group('preview ranges', () {
    final bytes = Uint8List.fromList(List.generate(10000, (i) => i % 251));

    test('serve any read from aligned, fetched-once blocks', () async {
      final location = _Files({'f': bytes});
      final ranges = PreviewRanges(
        location,
        'f',
        bytes.length,
        blockBytes: 1024,
      );
      final buffer = Uint8List(3000);
      expect(await ranges.read(buffer, 900, 3000), 3000);
      expect(buffer, bytes.sublist(900, 3900));
      // Blocks 0..3 in one range.
      expect(location.reads, [('f', 0, 4096)]);
      expect(await ranges.read(buffer, 1000, 100), 100);
      expect(location.reads, hasLength(1));
      // The end of the file is short.
      expect(await ranges.read(buffer, 9900, 3000), 100);
      expect(buffer.sublist(0, 100), bytes.sublist(9900));
      expect(location.reads.last, ('f', 9216, 10000));
      expect(ranges.fetched, 4096 + 784);
    });

    test('refuse to read past the budget', () async {
      final location = _Files({'f': bytes});
      final ranges = PreviewRanges(
        location,
        'f',
        bytes.length,
        blockBytes: 1024,
        budget: 2048,
      );
      final buffer = Uint8List(4096);
      expect(await ranges.read(buffer, 0, 2048), 2048);
      await expectLater(
        ranges.read(buffer, 4096, 10),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.limitExceeded,
          ),
        ),
      );
      expect(ranges.exceeded, isTrue);
      expect(ranges.failure, isNull);
      expect(ranges.fetched, 2048);
    });

    test('keep the failure of a cancelled or failed read', () async {
      final cancellation = CancellationToken()..cancel();
      final cancelled = PreviewRanges(
        _Files({'f': bytes}),
        'f',
        bytes.length,
        cancellation: cancellation,
      );
      await expectLater(
        cancelled.read(Uint8List(10), 0, 10),
        throwsA(isA<CoreException>()),
      );
      expect(
        (cancelled.failure! as CoreException).kind,
        CoreErrorKind.cancelled,
      );
      expect(cancelled.exceeded, isFalse);

      // A file shorter than it was listed.
      final short = PreviewRanges(_Files({'f': bytes}), 'f', bytes.length + 5);
      await expectLater(
        short.read(Uint8List(bytes.length + 5), 0, bytes.length + 5),
        throwsA(isA<CoreException>()),
      );
      expect(short.failure, isA<CoreException>());
    });
  });
}
