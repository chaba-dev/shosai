import 'dart:convert';
import 'dart:typed_data';

import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:test/test.dart';

void main() {
  test('reads ComicInfo genre fields in RFD 25 order', () {
    final info = parseComicInfo(
      Uint8List.fromList(
        utf8.encode(
          '''<?xml version="1.0"?>
<ComicInfo><Title>T</Title><Genre>Sci-Fi, Romance、恋愛</Genre>
<Tags>School Life,,Romance</Tags><AgeRating>Adults Only 18+</AgeRating></ComicInfo>''',
        ),
      ),
    );
    final strings = genreStrings(
      genre: info.genre,
      tags: info.tags,
      ageRating: info.ageRating,
    );
    expect(strings, [
      (field: GenreField.genre, value: 'Sci-Fi'),
      (field: GenreField.genre, value: 'Romance'),
      (field: GenreField.genre, value: '恋愛'),
      (field: GenreField.tags, value: 'School Life'),
      (field: GenreField.tags, value: 'Romance'),
      (field: GenreField.ageRating, value: 'Adults Only 18+'),
    ]);
  });

  test('reads each dc:subject whole', () {
    final package = inspectEpubPackage(
      utf8.encode(
        '''<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>T</dc:title>
<dc:subject>FICTION / Mystery &amp; Detective / General</dc:subject>
<dc:subject> Fantasy </dc:subject></metadata><manifest/></package>''',
      ),
      'OEBPS/content.opf',
    );
    expect(genreStrings(subjects: package.subjects), [
      (
        field: GenreField.subject,
        value: 'FICTION / Mystery & Detective / General',
      ),
      (field: GenreField.subject, value: 'Fantasy'),
    ]);
  });

  test('keeps at most 32 strings of at most 64 characters', () {
    final strings = genreStrings(
      tags: [
        'x' * 65,
        'y' * 64,
        for (var i = 0; i < 40; i++) 'tag $i',
      ].join(','),
    );
    expect(strings, hasLength(maxGenreStrings));
    expect(strings.first.value, 'y' * 64);
    expect(strings.last.value, 'tag 30');
  });

  test('round-trips genre strings and reads older metadata', () {
    final metadata = PublicationMetadata(
      title: 'T',
      genreStrings: genreStrings(genre: 'Horror', ageRating: 'R18+'),
    );
    expect(
      PublicationMetadata.decode(metadata.encode()).genreStrings,
      metadata.genreStrings,
    );
    final older = jsonEncode({
      'title': 'T',
      'contributors': <String>[],
      'identifiers': <String>[],
      'language': null,
      'edition': null,
      'volume': null,
    });
    expect(PublicationMetadata.decode(older).genreStrings, isEmpty);
    expect(const PublicationMetadata(title: 'T').encode(), older);
  });
}
