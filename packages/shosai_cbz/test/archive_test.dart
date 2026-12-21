import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:test/test.dart';

/// A ZIP of [files], each stored or deflated as [stored] says.
Uint8List zip(Map<String, List<int>> files, {Set<String> stored = const {}}) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    archive.add(
      stored.contains(key)
          ? ArchiveFile.noCompress(key, value.length, value)
          : ArchiveFile.bytes(key, value),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List png(int width, int height) =>
    img.encodePng(img.Image(width: width, height: height));

/// The central-directory header offsets of [bytes].
List<int> directoryHeaders(Uint8List bytes) => [
  for (var i = 0; i + 4 <= bytes.length; i++)
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4B &&
        bytes[i + 2] == 0x01 &&
        bytes[i + 3] == 0x02)
      i,
];

/// The local-record offsets of [bytes].
List<int> localHeaders(Uint8List bytes) => [
  for (var i = 0; i + 4 <= bytes.length; i++)
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4B &&
        bytes[i + 2] == 0x03 &&
        bytes[i + 3] == 0x04)
      i,
];

Future<CbzArchive> open(Uint8List bytes, {CbzLimits? limits}) =>
    CbzArchive.open(CbzBytesSource(bytes), limits: limits ?? const CbzLimits());

void main() {
  for (final version in [4, 5]) {
    for (final inMemory in [false, true]) {
      test(
        'RAR$version comics preserve pages and metadata (memory: $inMemory)',
        () async {
          final fixture = File('../../fixtures/cbr/sample-rar$version.cbr');
          final file = await fixture.open();
          final archive = await CbzArchive.open(
            inMemory
                ? CbzBytesSource(await fixture.readAsBytes())
                : CbzFileSource(file, await file.length()),
          );
          addTearDown(() async {
            await archive.close();
            await file.close();
          });
          final reference = ZipDecoder().decodeBytes(
            File('../../fixtures/cbz/sample-manga.cbz').readAsBytesSync(),
          );
          expect(archive.pages.map((page) => page.path), [
            for (var page = 1; page <= 10; page++) 'page$page.png',
          ]);
          expect(archive.pageList, [
            for (var page = 1; page <= 10; page++)
              (
                crc32: getCrc32(reference.findFile('page$page.png')!.content),
                byteLength: reference.findFile('page$page.png')!.size,
              ),
          ]);
          for (final page in [9, 0, 4, 2, 9]) {
            expect(
              await archive.pageBytes(page),
              reference.findFile('page${page + 1}.png')!.content,
            );
            expect(
              await archive.pageSize(page),
              CbzImageSize(page == 4 ? 600 : 300, 450),
            );
          }
          final info = await archive.comicInfo();
          expect(info.displayTitle, 'Sample Manga');
          expect(info.writers, ['Test Author', 'Second Author']);
          expect(info.language, 'ja');
          expect(info.manga.rightToLeft, isTrue);
          expect(archive.decodable(const CbzImageSize(20000, 1)), isFalse);
          final reading = archive.pageBytes(9);
          final rejected = expectLater(reading, throwsA(isA<CbzFormatError>()));
          await archive.close();
          await rejected;
          await archive.close();
          await expectLater(
            archive.pageBytes(0),
            throwsA(isA<CbzFormatError>()),
          );
        },
      );
    }
  }

  test(
    'page lists use the ZIP directory in reader order, including CRC zero',
    () async {
      final bytes = zip(
        {
          '10.png': [1, 2],
          '.hidden.png': [2, 3, 4],
          '2.png': [0x9d, 0x0a, 0xd9, 0x6d],
        },
        stored: {'10.png', '2.png'},
      );
      // ZIP local headers can omit the CRC. Deliberately disagree with the
      // directory to catch a page list that fetches headers or image payloads.
      final header = ByteData.sublistView(bytes);
      for (final offset in localHeaders(bytes)) {
        header.setUint32(offset + 14, 0, Endian.little);
      }
      final archive = await open(bytes);
      addTearDown(archive.close);
      expect(archive.pageList, [
        (crc32: 0, byteLength: 4),
        (crc32: 0xb6cc4292, byteLength: 2),
      ]);
    },
  );

  test(
    'one RAR page without a recorded CRC makes the whole list unavailable',
    () async {
      // Two stored RAR5 image entries: page1 has four bytes and a recorded zero
      // CRC; page2 has one byte and omits the optional CRC field entirely.
      final archive = await open(
        base64Decode(
          'UmFyIRoHAQDFGjMyAwEAADMei14WAgIEBAQAAAAAAAAACXBhZ2UxLnBuZ50K2W3'
          'mMvu+EgICAQABAAAACXBhZ2UyLnBuZ3gZsjo1AwUAAA==',
        ),
      );
      addTearDown(archive.close);
      expect(archive.pages.map((page) => page.byteLength), [4, 1]);
      expect(archive.pageList, isNull);
    },
  );

  test('unnumbered RAR volumes can read pages but have no page list', () async {
    for (final volume in [
      // RAR4 with MHD_VOLUME set and no optional end-block volume number.
      'UmFyIRoHAPH7cwEADQAAAAAAAAAw4XQAgCUAAQAAAAEAAAADgxbcjAAAAAAUMAUAAAAAADIucG5neASwewAABwA=',
      // RAR5 with the volume flag set and no main-header volume number.
      'UmFyIRoHAQBTKjRFAwEAAYpNw/YSAgIBBAEAgxbcjAAABTIucG5neBmyOjUDBQAA',
    ]) {
      final archive = await open(base64Decode(volume));
      addTearDown(archive.close);
      expect(archive.pages.single.path, '2.png');
      expect(await archive.pageBytes(0), [0x78]);
      expect(archive.pageList, isNull);
    }
  });

  test(
    'RAR comics apply limits before extraction and reject locked or truncated inputs',
    () async {
      final bytes = File(
        '../../fixtures/cbr/sample-rar5.cbr',
      ).readAsBytesSync();
      for (final limits in [
        const CbzLimits(maxArchiveBytes: 8),
        const CbzLimits(maxEntries: 1),
        const CbzLimits(maxDirectoryBytes: 16),
        const CbzLimits(maxDirectoryBytes: 128),
        const CbzLimits(maxEntryBytes: 100),
        const CbzLimits(maxTotalUncompressedBytes: 1000),
        const CbzLimits(maxCompressionRatio: 1),
      ]) {
        await expectLater(
          open(bytes, limits: limits),
          throwsA(isA<CbzLimitError>()),
        );
      }
      await expectLater(
        open(File('../../fixtures/cbr/locked.cbr').readAsBytesSync()),
        throwsA(isA<CbzProtectedError>()),
      );
      await expectLater(
        open(Uint8List.sublistView(bytes, 0, bytes.length - 16)),
        throwsA(isA<CbzFormatError>()),
      );
    },
  );

  test(
    'pages are the images in natural order, without metadata files',
    () async {
      final page = png(2, 3);
      final archive = await open(
        zip({
          'Vol 1/page10.png': page,
          'Vol 1/page2.png': page,
          'Vol 1/Page1.PNG': page,
          'Vol 10/page1.png': page,
          'Vol 2/page1.png': page,
          '__MACOSX/Vol 1/._page2.png': page,
          'Vol 1/.hidden.png': page,
          'Vol 1/notes.txt': utf8.encode('not a page'),
          'ComicInfo.xml': utf8.encode('<ComicInfo/>'),
        }),
      );
      expect(archive.pages.map((p) => p.path), [
        'Vol 1/Page1.PNG',
        'Vol 1/page2.png',
        'Vol 1/page10.png',
        'Vol 2/page1.png',
        'Vol 10/page1.png',
      ]);
    },
  );

  test(
    'stored and deflated pages read back exactly, with header sizes',
    () async {
      final wide = png(300, 120);
      final jpeg = img.encodeJpg(img.Image(width: 17, height: 9));
      final gif = img.encodeGif(img.Image(width: 5, height: 7));
      final bmp = img.encodeBmp(img.Image(width: 11, height: 4));
      final archive = await open(
        zip(
          {'1.png': wide, '2.jpg': jpeg, '3.gif': gif, '4.bmp': bmp},
          stored: {'2.jpg', '4.bmp'},
        ),
      );
      expect(await archive.pageBytes(0), wide);
      expect(await archive.pageBytes(1), jpeg);
      expect(await archive.pageBytes(3), bmp);
      expect(
        [for (var i = 0; i < 4; i++) await archive.pageSize(i)],
        const [
          CbzImageSize(300, 120),
          CbzImageSize(17, 9),
          CbzImageSize(5, 7),
          CbzImageSize(11, 4),
        ],
      );
    },
  );

  test('a JPEG frame header past the probe window is still measured', () async {
    final jpeg = img.encodeJpg(img.Image(width: 33, height: 21));
    // An APP15 segment of 65 000 bytes and another, before the frame header.
    final padding = <int>[
      for (var segment = 0; segment < 2; segment++) ...[
        0xFF,
        0xEF,
        0xFD,
        0xEA,
        ...List.filled(65000, 0),
      ],
    ];
    final padded = [...jpeg.sublist(0, 2), ...padding, ...jpeg.sublist(2)];
    final archive = await open(zip({'1.jpg': padded}));
    expect(await archive.pageSize(0), const CbzImageSize(33, 21));
  });

  test('WebP headers report their canvas sizes', () {
    Uint8List riff(String chunk, List<int> body) => Uint8List.fromList([
      ...ascii.encode('RIFF'),
      0,
      0,
      0,
      0,
      ...ascii.encode('WEBP'),
      ...ascii.encode(chunk),
      0,
      0,
      0,
      0,
      ...body,
    ]);
    // VP8X: 24-bit width-1 and height-1 at bytes 24 and 27.
    expect(
      imageSizeFromHeader(
        riff('VP8X', [0, 0, 0, 0, 0xFF, 0x03, 0x00, 0x57, 0x02, 0x00]),
      ),
      const CbzImageSize(1024, 600),
    );
    // VP8L: 14-bit width-1 and height-1 packed after the 0x2F signature.
    final w = 799, h = 1199;
    final bits = w | (h << 14);
    expect(
      imageSizeFromHeader(
        riff('VP8L', [
          0x2F,
          bits & 0xFF,
          (bits >> 8) & 0xFF,
          (bits >> 16) & 0xFF,
          (bits >> 24) & 0xFF,
          0,
          0,
          0,
          0,
        ]),
      ),
      const CbzImageSize(800, 1200),
    );
  });

  test('ComicInfo supplies the title, writers and manga mark', () async {
    final archive = await open(
      zip({
        '1.png': png(1, 1),
        'extras/ComicInfo.xml': utf8.encode(
          '<ComicInfo><Title>Wrong</Title></ComicInfo>',
        ),
        'ComicInfo.xml': utf8.encode('''<?xml version="1.0"?>
<ComicInfo>
  <Series>Comet Courier</Series><Number>2</Number>
  <Writer>A. Writer, B. Writer</Writer>
  <LanguageISO>ja</LanguageISO>
  <Manga>YesAndRightToLeft</Manga>
</ComicInfo>'''),
      }),
    );
    final info = await archive.comicInfo();
    expect(info.displayTitle, 'Comet Courier 2');
    expect(info.writers, ['A. Writer', 'B. Writer']);
    expect(info.language, 'ja');
    expect(info.manga.rightToLeft, isTrue);
  });

  test('missing ComicInfo differs from unreadable ComicInfo', () async {
    for (final (xml, unreadable) in <(String?, bool)>[
      (null, false),
      ('<ComicInfo/>', false),
      ('<ComicInfo>', true),
      ('<!-- no root -->', true),
      ('<other/>', true),
      (
        '<ComicInfo>${' ' * const CbzLimits().maxComicInfoBytes}</ComicInfo>',
        true,
      ),
    ]) {
      final archive = await open(
        zip({
          '1.png': png(1, 1),
          if (xml != null) 'ComicInfo.xml': utf8.encode(xml),
        }),
      );
      final info = await archive.comicInfo();
      expect(info.unreadable, unreadable);
      expect(info.displayTitle, isNull);
      expect(await archive.pageSize(0), isNotNull);
      await archive.close();
    }
  });

  test('ComicInfo with a document type declaration is unreadable', () async {
    const external =
        '<!DOCTYPE ComicInfo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>';
    for (final (doctype, series, unreadable) in [
      // The declaration alone refuses the file, even when nothing uses it.
      (external, 'Star', true),
      (external, '&xxe;', true),
      (
        '<!DOCTYPE ComicInfo [<!ENTITY a "aaaa"><!ENTITY b "&a;&a;&a;&a;">]>',
        '&b;',
        true,
      ),
      // The same body without a declaration is read.
      ('', 'Star', false),
    ]) {
      final archive = await open(
        zip({
          '1.png': png(1, 1),
          'ComicInfo.xml': utf8.encode(
            '<?xml version="1.0"?>$doctype'
            '<ComicInfo><Series>$series</Series></ComicInfo>',
          ),
        }),
      );
      final info = await archive.comicInfo();
      expect(info.unreadable, unreadable, reason: '$doctype$series');
      expect(
        info.series,
        unreadable ? isNull : 'Star',
        reason: '$doctype$series',
      );
      expect(await archive.pageSize(0), isNotNull);
      await archive.close();
    }
  });

  test('one series in two runs keeps each archive\'s Volume', () async {
    final volumes = <String?>[];
    for (final volume in ['1', '2']) {
      final archive = await open(
        zip({
          '1.png': png(1, 1),
          'ComicInfo.xml': utf8.encode(
            '<ComicInfo><Series>Star</Series><Number>1</Number>'
            '<Volume>$volume</Volume></ComicInfo>',
          ),
        }),
      );
      final info = await archive.comicInfo();
      expect((info.series, info.number), ('Star', '1'));
      volumes.add(info.volume);
      await archive.close();
    }
    expect(volumes, ['1', '2']);
  });

  test('an Annual keeps its own series name', () {
    final info = parseComicInfo(
      utf8.encode(
        '<ComicInfo><Series>Star Annual</Series><Number>1</Number></ComicInfo>',
      ),
    );
    expect((info.series, info.number), ('Star Annual', '1'));
  });

  test('the manga mark is Yes or YesAndRightToLeft only', () {
    CbzManga manga(String value) => parseComicInfo(
      utf8.encode('<ComicInfo><Manga>$value</Manga></ComicInfo>'),
    ).manga;
    expect(manga('Yes').rightToLeft, isTrue);
    expect(manga('No').rightToLeft, isFalse);
    expect(manga('Unknown').rightToLeft, isFalse);
    expect(parseComicInfo(utf8.encode('<ComicInfo>')).manga, CbzManga.unknown);
  });

  test('an archive without images, or not a ZIP, is malformed', () async {
    await expectLater(
      open(zip({'readme.txt': utf8.encode('x')})),
      throwsA(isA<CbzFormatError>()),
    );
    await expectLater(
      open(Uint8List.fromList(utf8.encode('%PDF-1.7 not a zip at all'))),
      throwsA(isA<CbzFormatError>()),
    );
  });

  test('an encrypted page makes the archive protected', () async {
    final bytes = zip({'1.png': png(1, 1)});
    for (final header in directoryHeaders(bytes)) {
      bytes[header + 8] |= 1;
    }
    await expectLater(open(bytes), throwsA(isA<CbzProtectedError>()));
  });

  test('an encrypted entry that is not a page still protects', () async {
    final bytes = zip({'1.png': png(1, 1), 'notes.txt': utf8.encode('x')});
    bytes[directoryHeaders(bytes)[1] + 8] |= 1;
    await expectLater(open(bytes), throwsA(isA<CbzProtectedError>()));
    // Without pages it is no comic, protected or not.
    final notes = zip({'notes.txt': utf8.encode('x')});
    notes[directoryHeaders(notes)[0] + 8] |= 1;
    await expectLater(open(notes), throwsA(isA<CbzFormatError>()));
  });

  test('a local record must agree on its data descriptor', () async {
    final bytes = zip({'1.png': png(4, 4), '2.png': png(2, 2)});
    bytes[localHeaders(bytes)[0] + 6] ^= 0x08;
    final archive = await open(bytes);
    await expectLater(archive.pageBytes(0), throwsA(isA<CbzFormatError>()));
    expect(await archive.pageSize(1), const CbzImageSize(2, 2));
  });

  test('a directory record past the counted entries is malformed', () async {
    final bytes = zip({'1.png': png(4, 4), '2.png': png(2, 2)});
    final end = bytes.length - 22;
    bytes.buffer.asByteData()
      ..setUint16(end + 8, 1, Endian.little)
      ..setUint16(end + 10, 1, Endian.little);
    await expectLater(open(bytes), throwsA(isA<CbzFormatError>()));
  });

  test('aliased or overlapping local records are malformed', () async {
    for (final shift in [0, 1]) {
      final bytes = zip(
        {'1.png': png(4, 4), '2.png': png(4, 4)},
        stored: {'1.png', '2.png'},
      );
      final second = directoryHeaders(bytes)[1] + 42;
      bytes.buffer.asByteData().setUint32(second, shift, Endian.little);
      await expectLater(
        open(bytes),
        throwsA(isA<CbzFormatError>()),
        reason: 'second record at $shift',
      );
    }
  });

  test('a local record must name the directory\'s entry', () async {
    final bytes = zip({'1.png': png(4, 4), '2.png': png(2, 2)});
    bytes[localHeaders(bytes)[0] + 30] = 0x33; // 1.png → 3.png
    final archive = await open(bytes);
    await expectLater(archive.pageBytes(0), throwsA(isA<CbzFormatError>()));
    expect(await archive.pageSize(1), const CbzImageSize(2, 2));
  });

  test('a ZIP64 offset past 53 bits is malformed, not a range error', () async {
    final valid = zip({'1.png': png(1, 1)});
    final eocd = valid.length - 22;
    final locator = ByteData(20)
      ..setUint32(0, 0x07064b50, Endian.little)
      ..setUint32(8, 0xFFFFFFFF, Endian.little)
      ..setUint32(12, 0xFFFFFFFF, Endian.little);
    final bytes = Uint8List.fromList([
      ...valid.sublist(0, eocd),
      ...locator.buffer.asUint8List(),
      ...valid.sublist(eocd),
    ]);
    bytes.buffer.asByteData()
      ..setUint16(bytes.length - 22 + 8, 0xFFFF, Endian.little)
      ..setUint16(bytes.length - 22 + 10, 0xFFFF, Endian.little);
    await expectLater(open(bytes), throwsA(isA<CbzFormatError>()));
  });

  test('a comment that holds a record signature is skipped', () async {
    final valid = zip({'1.png': png(1, 1)});
    final comment = [0x50, 0x4B, 0x05, 0x06, ...List.filled(18, 0), 1, 2, 3];
    final bytes = Uint8List.fromList([...valid, ...comment]);
    bytes.buffer.asByteData().setUint16(
      valid.length - 2,
      comment.length,
      Endian.little,
    );
    expect((await open(bytes)).pages.single.path, '1.png');
  });

  test('legacy names decode as code page 437 and stay distinct', () async {
    final page = png(2, 2);
    final bytes = zip({'a.png': page, 'b.png': page});
    for (final (i, header) in localHeaders(bytes).indexed) {
      bytes[header + 7] &= ~0x08;
      bytes[header + 30] = 0x80 + i;
    }
    for (final (i, header) in directoryHeaders(bytes).indexed) {
      bytes[header + 9] &= ~0x08;
      bytes[header + 46] = 0x80 + i;
    }
    final archive = await open(bytes);
    expect(archive.pages.map((p) => p.path), {'Ç.png', 'ü.png'});
    expect(await archive.pageBytes(1), page);
  });

  test('a name listed twice is malformed', () async {
    final bytes = zip({'a.png': png(1, 1), 'b.png': png(1, 1)});
    final second = directoryHeaders(bytes)[1];
    bytes[second + 46] = 0x61; // b.png → a.png
    await expectLater(open(bytes), throwsA(isA<CbzFormatError>()));
  });

  test('a damaged page fails its own read, not the archive', () async {
    final page = png(4, 4);
    final bytes = zip({'1.png': page, '2.png': png(2, 2)}, stored: {'1.png'});
    // Flip a byte inside the first page's stored data, past its header.
    final data = 30 + '1.png'.length + 20;
    bytes[data] ^= 0xFF;
    final archive = await open(bytes);
    await expectLater(archive.pageBytes(0), throwsA(isA<CbzFormatError>()));
    expect(await archive.pageSize(1), const CbzImageSize(2, 2));
  });

  test('a truncated archive is malformed', () async {
    final bytes = zip({'1.png': png(8, 8), '2.png': png(8, 8)});
    await expectLater(
      open(Uint8List.sublistView(bytes, 0, bytes.length - 30)),
      throwsA(isA<CbzFormatError>()),
    );
  });

  test('limits are checked before anything is inflated', () async {
    final bomb = zip({'1.png': List.filled(4 * 1024 * 1024, 0)});
    await expectLater(
      open(bomb, limits: const CbzLimits(maxCompressionRatio: 100)),
      throwsA(isA<CbzLimitError>()),
    );
    await expectLater(
      open(
        zip({'1.png': png(1, 1), '2.png': png(1, 1)}),
        limits: const CbzLimits(maxEntries: 1),
      ),
      throwsA(isA<CbzLimitError>()),
    );
    await expectLater(
      open(
        zip({'1.png': png(64, 64)}),
        limits: const CbzLimits(maxEntryBytes: 10),
      ),
      throwsA(isA<CbzLimitError>()),
    );
  });

  test('a file source reads pages without loading the archive', () async {
    final directory = await Directory.systemTemp.createTemp('cbz-test');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/book.cbz');
    final pages = {for (var i = 1; i <= 12; i++) '$i.png': png(i, 2 * i)};
    await file.writeAsBytes(zip(pages));
    final handle = await file.open();
    addTearDown(handle.close);
    final archive = await CbzArchive.open(
      CbzFileSource(handle, await file.length()),
    );
    // Concurrent reads share one file position.
    final sizes = await Future.wait([
      for (var i = 0; i < 12; i++) archive.pageSize(i),
    ]);
    expect(sizes, [for (var i = 1; i <= 12; i++) CbzImageSize(i, 2 * i)]);
  });

  test('natural order compares numbers by value and ignores case', () {
    final names = ['b10', 'B2', 'a', '010', '9', 'b2'];
    names.sort(compareNatural);
    expect(names, ['9', '010', 'a', 'B2', 'b2', 'b10']);
  });
}
