import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

import 'support/large_entries_fixture.dart';

void main() {
  test(
    'protected EPUBs retain metadata but cannot open, including ranged previews',
    () async {
      for (final marker in [
        {
          'META-INF/rights.xml':
              '<adept:rights xmlns:adept="http://ns.adobe.com/adept"><adept:encryptedKey>sample</adept:encryptedKey></adept:rights>',
        },
        {
          'META-INF/license.lcpl':
              '{"id":"synthetic-license","encryption":{"profile":"http://readium.org/lcp/basic-profile"}}',
        },
        for (final algorithm in [
          'http://www.w3.org/2001/04/xmlenc#aes128-cbc',
          'http://itunes.apple.com/dataenc',
          'urn:synthetic:kindle-derived-encryption',
        ])
          {
            'META-INF/encryption.xml':
                '<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><EncryptedData xmlns="http://www.w3.org/2001/04/xmlenc#"><EncryptionMethod Algorithm="$algorithm"/><CipherData><CipherReference URI="OEBPS/ch1.xhtml"/></CipherData></EncryptedData></encryption>',
          },
      ]) {
        final bytes = _epub(
          metadata:
              '<dc:title>Protected sample</dc:title><dc:creator>Fixture author</dc:creator>',
          files: marker.map(
            (name, xml) => MapEntry(name, Uint8List.fromList(xml.codeUnits)),
          ),
        );
        final inspection = inspectEpubBytes(bytes);
        final preview = await inspectEpubRanges(
          (start, end) async => Uint8List.sublistView(bytes, start, end),
          bytes.length,
        );
        for (final result in [inspection, preview]) {
          expect(result.isProtected, isTrue, reason: marker.toString());
          expect(result.title, 'Protected sample');
          expect(result.author, 'Fixture author');
        }
        expect(() => openEpubBytes(bytes), throwsA(isA<EpubProtectedError>()));
      }
    },
  );

  test(
    'font obfuscation and unrelated rights metadata do not lock readable EPUBs',
    () async {
      for (final algorithm in [
        'http://www.idpf.org/2008/embedding',
        'http://ns.adobe.com/pdf/enc#RC',
      ]) {
        final bytes = _epub(
          files: {
            'META-INF/encryption.xml': Uint8List.fromList(
              '<encryption><EncryptedData><EncryptionMethod Algorithm="$algorithm"/><CipherData><CipherReference URI="OEBPS/font.otf"/></CipherData></EncryptedData></encryption>'
                  .codeUnits,
            ),
            'META-INF/rights.xml': Uint8List.fromList(
              '<rights>Copyright fixture author</rights>'.codeUnits,
            ),
          },
        );
        expect(inspectEpubBytes(bytes).isProtected, isFalse);
        expect(
          (await inspectEpubRanges(
            (start, end) async => Uint8List.sublistView(bytes, start, end),
            bytes.length,
          )).isProtected,
          isFalse,
        );
        expect(openEpubBytes(bytes).chapters.single.canonicalText, 'Hi\n');
      }
    },
  );

  test(
    'a protected package with encrypted metadata still produces a locked entry',
    () async {
      final bytes = _epub(
        files: {
          'META-INF/encryption.xml': Uint8List.fromList(
            '<encryption><EncryptedData><EncryptionMethod Algorithm="urn:synthetic:encrypted-package"/></EncryptedData></encryption>'
                .codeUnits,
          ),
          'OEBPS/content.opf': Uint8List.fromList([0, 255, 0, 255]),
        },
      );
      expect(inspectEpubBytes(bytes).isProtected, isTrue);
      expect(inspectEpubBytes(bytes).title, isNull);
      final preview = await inspectEpubRanges(
        (start, end) async => Uint8List.sublistView(bytes, start, end),
        bytes.length,
      );
      expect(preview.isProtected, isTrue);
      expect(preview.title, isNull);
    },
  );

  test('only the package\'s own Dublin Core identifiers name it', () async {
    final bytes = _epub(
      metadata:
          '<dc:identifier id="id"> http://www.gutenberg.org/1342 </dc:identifier>'
          '<dc:identifier>urn:uuid:own</dc:identifier><dc:identifier> </dc:identifier>'
          '<ext:related-work xmlns:ext="urn:example:ext">'
          '<dc:identifier>http://www.gutenberg.org/84</dc:identifier>'
          '</ext:related-work>'
          '<ext:identifier xmlns:ext="urn:example:ext">urn:uuid:foreign</ext:identifier>'
          '<identifier>urn:uuid:no-namespace</identifier>',
    );
    final preview = await inspectEpubRanges(
      (start, end) async => Uint8List.sublistView(bytes, start, end),
      bytes.length,
    );
    for (final result in [inspectEpubBytes(bytes), preview]) {
      expect(result.identifiers, [
        'http://www.gutenberg.org/1342',
        'urn:uuid:own',
      ]);
    }
    // OEBPS 1 packages keep their Dublin Core fields in dc-metadata.
    final oebps = _epub(
      packageXml:
          '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0">'
          '<metadata><dc-metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:identifier>http://www.gutenberg.org/11</dc:identifier>'
          '</dc-metadata></metadata>'
          '<manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>'
          '<spine><itemref idref="ch1"/></spine></package>',
    );
    expect(inspectEpubBytes(oebps).identifiers, [
      'http://www.gutenberg.org/11',
    ]);
    // A wrapper of that name in another namespace is not the package's.
    final foreign = _epub(
      metadata:
          '<dc:identifier>urn:uuid:own</dc:identifier>'
          '<ext:dc-metadata xmlns:ext="urn:example:ext">'
          '<dc:identifier>http://www.gutenberg.org/1342</dc:identifier>'
          '</ext:dc-metadata>',
    );
    expect(inspectEpubBytes(foreign).identifiers, ['urn:uuid:own']);
  });

  test('opens and inspects a book with image and XHTML entries over 8 MiB', () {
    final bytes = largeEntriesEpub(compressImage: true);
    final entries = ZipDecoder().decodeBytes(bytes);
    expect(entries.find('chapter.xhtml')!.size, greaterThan(8 * 1024 * 1024));
    expect(entries.find('landscape.png')!.size, greaterThan(8 * 1024 * 1024));

    final book = openEpubBytes(bytes);
    expect(
      book.chapters.single.canonicalText,
      startsWith('Large entries, readable book\n'),
    );
    expect(
      book.chapters.single.canonicalText,
      endsWith('The end of the large XHTML part is readable too.\n'),
    );
    final art = book.chapters.single.blocks.whereType<EpubImage>().single;
    expect(art.intrinsicSize?.width, 1800);
    expect(art.intrinsicSize?.height, 1600);
    final inspection = inspectEpubBytes(bytes);
    expect(inspection.title, 'Large entries');
    expect(inspection.cover, book.resources['landscape.png']!.bytes);
  });

  test(
    'resource byte ceilings depend on manifest type, not just the ZIP cap',
    () {
      for (final (path, mediaType, limits, kind) in [
        ('art', 'image/png', const EpubLimits(maxImageBytes: 8), 'image bytes'),
        (
          'face.ttf',
          'application/octet-stream',
          const EpubLimits(maxFontBytes: 8),
          'font bytes',
        ),
        (
          'style',
          'text/css',
          const EpubLimits(maxStyleSheetBytes: 8),
          'stylesheet bytes',
        ),
        (
          'vector',
          'image/svg+xml',
          const EpubLimits(maxMetadataBytes: 1024),
          'metadata bytes',
        ),
      ]) {
        final ceiling = mediaType == 'image/svg+xml' ? 1024 : 8;
        Uint8List book(int size) => _epub(
          manifest: '<item id="r" href="$path" media-type="$mediaType"/>',
          files: {'OEBPS/$path': Uint8List(size)..fillRange(0, size, 32)},
        );
        expect(
          () => openEpubBytes(book(ceiling), limits: limits),
          returnsNormally,
        );
        expect(
          () => openEpubBytes(book(ceiling + 1), limits: limits),
          throwsA(isA<EpubLimitError>().having((e) => e.kind, 'kind', kind)),
        );
      }
    },
  );

  test(
    'chapter, metadata and aggregate limits include their exact boundary',
    () {
      final bytes = _epub();
      final archive = ZipDecoder().decodeBytes(bytes);
      final chapterSize = archive.find('OEBPS/ch1.xhtml')!.size;
      final metadataSize = archive.find('OEBPS/content.opf')!.size;
      final total = archive.files.fold<int>(0, (sum, file) => sum + file.size);
      for (final (accepted, rejected, kind) in [
        (
          EpubLimits(maxChapterBytes: chapterSize),
          EpubLimits(maxChapterBytes: chapterSize - 1),
          'chapter bytes',
        ),
        (
          EpubLimits(maxMetadataBytes: metadataSize),
          EpubLimits(maxMetadataBytes: metadataSize - 1),
          'metadata bytes',
        ),
        (
          EpubLimits(maxTotalUncompressedBytes: total),
          EpubLimits(maxTotalUncompressedBytes: total - 1),
          'archive uncompressed bytes',
        ),
        (
          EpubLimits(maxEntryBytes: metadataSize),
          EpubLimits(maxEntryBytes: metadataSize - 1),
          'archive entry bytes',
        ),
      ]) {
        expect(() => openEpubBytes(bytes, limits: accepted), returnsNormally);
        expect(
          () => openEpubBytes(bytes, limits: rejected),
          throwsA(isA<EpubLimitError>().having((e) => e.kind, 'kind', kind)),
        );
      }
      expect(
        () => inspectEpubBytes(
          bytes,
          limits: EpubLimits(maxTotalUncompressedBytes: total - 1),
        ),
        throwsA(isA<EpubLimitError>()),
      );
    },
  );

  test('high aggregate expansion is refused even below the byte budget', () {
    final bytes = _epub(files: {'padding': Uint8List(4 * 1024 * 1024)});
    for (final read in [openEpubBytes, inspectEpubBytes]) {
      expect(
        () => read(bytes),
        throwsA(
          isA<EpubLimitError>().having(
            (e) => e.kind,
            'kind',
            'archive compression ratio',
          ),
        ),
      );
    }
  });

  test('inflation cannot exceed forged ZIP sizes, stored or deflated', () {
    for (final compression in [CompressionType.none, CompressionType.deflate]) {
      final bytes = _epub(
        compression: compression,
        manifest:
            '<item id="r" href="art" media-type="image/png" properties="cover-image"/>',
        files: {'OEBPS/art': Uint8List(64 * 1024)},
      );
      _declareEntrySize(bytes, 'OEBPS/art', 8);
      for (final read in [openEpubBytes, inspectEpubBytes]) {
        expect(() => read(bytes), throwsA(isA<EpubFormatError>()));
      }
    }
  });

  test('an entry shorter than its declared size is not silently accepted', () {
    final bytes = _epub();
    final size = ZipDecoder().decodeBytes(bytes).find('OEBPS/ch1.xhtml')!.size;
    _declareEntrySize(bytes, 'OEBPS/ch1.xhtml', size + 1);
    expect(() => openEpubBytes(bytes), throwsA(isA<EpubFormatError>()));
  });

  test('protected EPUBs retain only unencrypted available covers', () async {
    for (final encryptedResource in [
      'OEBPS/ch1.xhtml',
      'OEBPS/images/cover%20art.png',
    ]) {
      final bytes = _epub(
        metadata: '<dc:title>Protected cover fixture</dc:title>',
        manifest:
            '<item id="c" href="images/cover%20art.png" media-type="image/png" properties="cover-image"/>',
        files: {
          'OEBPS/images/cover art.png': _png,
          'META-INF/encryption.xml': Uint8List.fromList(
            '<encryption><EncryptedData><EncryptionMethod Algorithm="urn:synthetic:encrypted"/><CipherData><CipherReference URI="$encryptedResource"/></CipherData></EncryptedData></encryption>'
                .codeUnits,
          ),
        },
      );
      final results = [
        inspectEpubBytes(bytes),
        await inspectEpubRanges(
          (start, end) async => Uint8List.sublistView(bytes, start, end),
          bytes.length,
        ),
      ];
      for (final result in results) {
        expect(result.isProtected, isTrue);
        expect(result.title, 'Protected cover fixture');
        expect(
          result.cover,
          encryptedResource.endsWith('.xhtml') ? _png : isNull,
        );
      }
    }
  });

  test('reads title, author and the EPUB 3 cover-image item', () {
    final inspection = inspectEpubBytes(
      _epub(
        metadata:
            '<dc:title> Sample Book </dc:title><dc:creator>Test Author</dc:creator>',
        manifest:
            '<item id="c" href="images/cover.png" media-type="image/png" properties="cover-image"/>',
        files: {'OEBPS/images/cover.png': _png},
      ),
    );

    expect(inspection.title, 'Sample Book');
    expect(inspection.author, 'Test Author');
    expect(inspection.coverPath, 'OEBPS/images/cover.png');
    expect(inspection.coverMediaType, 'image/png');
    expect(inspection.cover, _png);
  });

  Future<List<EpubInspection>> inspectBoth(Uint8List bytes) async => [
    inspectEpubBytes(bytes),
    await inspectEpubRanges(
      (start, end) async => Uint8List.sublistView(bytes, start, end),
      bytes.length,
    ),
  ];

  test(
    'reads EPUB 3 series collections and calibre series, as written',
    () async {
      final bytes = _epub(
        packageAttributes: ' prefix="t: http://purl.org/dc/terms/"',
        metadata: '''
<meta property="belongs-to-collection" id="set">Box set</meta>
<meta refines="#set" property="collection-type">set</meta>
<meta property="belongs-to-collection" id="untyped">Untyped</meta>
<meta property="belongs-to-collection" id="custom">Custom</meta>
<meta refines="#custom" property="collection-type" scheme="x:kind">series</meta>
<meta property="belongs-to-collection" id="a">  Saga
  of  Stars </meta>
<meta refines="content.opf#a" property="collection-type">series</meta>
<meta refines="#a" property="group-position">1.10</meta>
<meta refines="other.opf#a" property="dcterms:identifier">urn:other</meta>
<meta refines="#a" property="t:identifier">urn:series:a</meta>
<meta refines="#a" property="belongs-to-collection" id="parent">Universe</meta>
<meta refines="#parent" property="collection-type">series</meta>
<meta property="belongs-to-collection" id="b%20c">Side stories</meta>
<meta refines="#b%2520c" property="collection-type">series</meta>
<meta refines="#b%2520c" property="group-position">   </meta>
<meta property="belongs-to-collection" id="blank"> </meta>
<meta refines="#blank" property="collection-type">series</meta>
<x:meta xmlns:x="urn:foreign" property="belongs-to-collection" id="f">Foreign</x:meta>
<x:meta xmlns:x="urn:foreign" refines="#f" property="collection-type">series</x:meta>
<dc:subject><meta property="belongs-to-collection" id="n">Nested</meta></dc:subject>
<meta refines="#n" property="collection-type">series</meta>
<meta name="calibre:series" content="Saga of Stars"/>
<meta name="calibre:series_index" content="7"/>''',
      );
      for (final inspection in await inspectBoth(bytes)) {
        expect(inspection.series, const [
          EpubSeries(
            EpubSeriesSource.epub3,
            'Saga of Stars',
            position: '1.10',
            identifier: 'urn:series:a',
          ),
          EpubSeries(EpubSeriesSource.epub3, 'Side stories'),
          EpubSeries(EpubSeriesSource.calibre, 'Saga of Stars', position: '7'),
        ]);
      }
    },
  );

  test('keeps a series whose position is unusable, within bounds', () async {
    final long = 'x' * (maxEpubSeriesPosition + 1);
    final overlong = inspectEpubBytes(
      _epub(
        metadata:
            '<meta name="calibre:series" content="Saga"/>'
            '<meta name="calibre:series_index" content="$long"/>',
      ),
    );
    expect(overlong.series, const [
      EpubSeries(EpubSeriesSource.calibre, 'Saga'),
    ]);

    // Limits count code points: 129 supplementary characters are 258 UTF-16
    // code units but fit 256.
    final wide = '𝔖' * 129;
    final many = inspectEpubBytes(
      _epub(
        metadata: [
          '<meta property="belongs-to-collection" id="n">'
              '${'n' * (maxEpubSeriesText + 1)}</meta>'
              '<meta refines="#n" property="collection-type">series</meta>',
          '<meta property="belongs-to-collection" id="w">$wide</meta>'
              '<meta refines="#w" property="collection-type">series</meta>',
          for (var i = 0; i < maxEpubSeries + 2; i++)
            '<meta property="belongs-to-collection" id="s$i">S$i</meta>'
                '<meta refines="#s$i" property="collection-type">series</meta>',
        ].join(),
      ),
    );
    expect(many.series!.map((s) => s.name), [
      wide,
      for (var i = 0; i < maxEpubSeries - 1; i++) 'S$i',
    ]);

    expect(inspectEpubBytes(_epub()).series, isEmpty);
  });

  test(
    'a protected book whose package cannot be read has unknown series',
    () async {
      final bytes = _epub(
        packageXml: '<package',
        files: {
          'META-INF/encryption.xml': Uint8List.fromList(
            '<encryption><EncryptedData><EncryptionMethod Algorithm="urn:synthetic:encrypted"/><CipherData><CipherReference URI="OEBPS/ch1.xhtml"/></CipherData></EncryptedData></encryption>'
                .codeUnits,
          ),
        },
      );
      for (final inspection in await inspectBoth(bytes)) {
        expect(inspection.isProtected, isTrue);
        expect(inspection.series, isNull);
      }
    },
  );

  test('does not report empty series from XML without OPF metadata', () {
    for (final packageXml in [
      '<notice>Package unavailable</notice>',
      '<notice><package><metadata/></package></notice>',
      '<package><manifest/></package>',
      '<package xmlns="urn:not-opf"><metadata/></package>',
    ]) {
      expect(
        () => inspectEpubBytes(_epub(packageXml: packageXml)),
        throwsA(isA<EpubFormatError>()),
        reason: packageXml,
      );
    }
  });

  test('requires OPF structure for packages that omit the namespace', () {
    expect(
      () => inspectEpubBytes(
        _epub(
          packageXml:
              '<package><metadata><id>widgets</id><version>1.0</version>'
              '<authors>Example</authors></metadata></package>',
        ),
      ),
      throwsA(isA<EpubFormatError>()),
    );
    expect(
      inspectEpubBytes(
        _epub(packageXml: '<package><metadata/><manifest/><spine/></package>'),
      ).series,
      isEmpty,
    );
  });

  test('reads direct series metadata in a namespace-free package', () async {
    final bytes = _epub(
      packageXml: '''<package xmlns:x="urn:foreign"><metadata>
<x:meta name="calibre:series" content="Foreign"/>
<x:wrapper><meta name="calibre:series" content="Nested"/></x:wrapper>
<meta name="calibre:series" content="Legacy series"/>
<meta name="calibre:series_index" content="12.5"/>
</metadata><manifest/><spine/></package>''',
    );
    for (final inspection in await inspectBoth(bytes)) {
      expect(inspection.series, [
        const EpubSeries(
          EpubSeriesSource.calibre,
          'Legacy series',
          position: '12.5',
        ),
      ]);
    }
  });

  test('falls back to the EPUB 2 cover meta', () {
    final inspection = inspectEpubBytes(
      _epub(
        metadata: '<meta name="cover" content="art"/>',
        manifest: '<item id="art" href="art.jpg" media-type="image/jpeg"/>',
        files: {'OEBPS/art.jpg': _png},
      ),
    );

    expect(inspection.title, isNull);
    expect(inspection.author, isNull);
    expect(inspection.coverPath, 'OEBPS/art.jpg');
  });

  test('ignores a cover that is not an image or exceeds the image limit', () {
    final notImage = inspectEpubBytes(
      _epub(
        metadata: '<meta name="cover" content="c"/>',
        manifest:
            '<item id="c" href="c.xhtml" media-type="application/xhtml+xml"/>',
        files: {'OEBPS/c.xhtml': Uint8List.fromList('<html/>'.codeUnits)},
      ),
    );
    final tooLarge = inspectEpubBytes(
      _epub(
        metadata: '<meta name="cover" content="c"/>',
        manifest: '<item id="c" href="c.png" media-type="image/png"/>',
        files: {'OEBPS/c.png': _png},
      ),
      limits: const EpubLimits(maxImageBytes: 4),
    );
    final tooLargeSvg = inspectEpubBytes(
      _epub(
        manifest:
            '<item id="c" href="art.svg" media-type="image/svg+xml" properties="cover-image"/>',
        files: {'OEBPS/art.svg': Uint8List(1025)},
      ),
      limits: const EpubLimits(maxMetadataBytes: 1024),
    );

    expect(notImage.cover, isNull);
    expect(tooLarge.cover, isNull);
    expect(tooLargeSvg.cover, isNull);
  });

  test('reads the spine page progression, left to right by default', () {
    EpubDirection progression(String attributes) =>
        openEpubBytes(_epub(spineAttributes: attributes)).pageProgression;
    expect(progression(''), EpubDirection.ltr);
    expect(
      progression(' page-progression-direction="default"'),
      EpubDirection.ltr,
    );
    expect(progression(' page-progression-direction="ltr"'), EpubDirection.ltr);
    expect(progression(' page-progression-direction="rtl"'), EpubDirection.rtl);
  });

  test('applies archive admission before reading metadata', () {
    expect(
      () => inspectEpubBytes(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<EpubFormatError>()),
    );
    expect(
      () => inspectEpubBytes(
        _epub(),
        limits: const EpubLimits(maxArchiveEntries: 1),
      ),
      throwsA(isA<EpubLimitError>()),
    );
  });
}

final _png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4]);

Uint8List _epub({
  String metadata = '',
  String packageAttributes = '',
  String? packageXml,
  String manifest = '',
  String spineAttributes = '',
  Map<String, Uint8List> files = const {},
  CompressionType compression = CompressionType.deflate,
}) {
  final archive = Archive();
  void add(String name, List<int> bytes) => archive.addFile(
    ArchiveFile(name, bytes.length, bytes)..compression = compression,
  );
  add('mimetype', 'application/epub+zip'.codeUnits);
  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'
        .codeUnits,
  );
  add(
    'OEBPS/content.opf',
    utf8.encode(
      packageXml ??
          '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0"$packageAttributes><metadata>$metadata</metadata><manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>$manifest</manifest><spine$spineAttributes><itemref idref="ch1"/></spine></package>',
    ),
  );
  add(
    'OEBPS/ch1.xhtml',
    '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Hi</p></body></html>'
        .codeUnits,
  );
  files.forEach(add);
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Change both size declarations, leaving compressed payload and CRC intact.
void _declareEntrySize(Uint8List bytes, String name, int size) {
  final directory = ZipDirectory()..read(InputMemoryStream(bytes));
  final data = ByteData.sublistView(bytes);
  var offset = directory.centralDirectoryOffset;
  for (final header in directory.fileHeaders) {
    if (header.filename == name) {
      data.setUint32(offset + 24, size, Endian.little);
      data.setUint32(header.localHeaderOffset + 22, size, Endian.little);
      return;
    }
    offset +=
        46 +
        data.getUint16(offset + 28, Endian.little) +
        data.getUint16(offset + 30, Endian.little) +
        data.getUint16(offset + 32, Endian.little);
  }
  throw StateError('fixture entry not found: $name');
}
