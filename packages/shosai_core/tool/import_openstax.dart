import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:xml/xml.dart' show XmlDefaultEntityMapping;

import 'import_standard_ebooks.dart' show plainDescription;

const _source = 'openstax';

/// OpenStax's public CMS listing of its books, with the fields the import
/// reads. The refresh saves it and passes the file to [main].
const openstaxBooksUrl =
    'https://openstax.org/apps/cms/api/v2/pages/?type=books.Book'
    '&fields=title,book_state,cover_url,high_resolution_pdf_url,authors,'
    'license_name,license_url,license_text,description,book_subjects,'
    'publish_date'
    '&limit=250';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln(
      'Usage: dart run tool/import_openstax.dart <catalog.sqlite> '
      '<openstax-books.json>',
    );
    stderr.writeln(
      'Adds OpenStax textbooks to a catalog database made by '
      'import_gutenberg.dart. Save the books list from $openstaxBooksUrl',
    );
    exitCode = 64;
    return;
  }
  try {
    final listing = jsonDecode(File(args[1]).readAsStringSync());
    final db = sqlite3.open(args[0]);
    try {
      final result = importOpenStax(db, listing);
      stdout.writeln(
        'Imported ${result.books} OpenStax textbooks as PDF editions; '
        'skipped ${result.skipped} not live or without a PDF or a license.',
      );
    } finally {
      db.close();
    }
  } on Exception catch (error) {
    stderr.writeln('OpenStax import failed: $error');
    exitCode = 1;
  }
}

/// Adds every live OpenStax book with a PDF and a Creative Commons license
/// as a work with one PDF edition, keyed by OpenStax's page ID so a renamed
/// book keeps its identity. Books OpenStax lists without a license are
/// skipped: the edition's rights line cannot be stated. Covers stay
/// null, so the application draws them: OpenStax's covers are SVG on its
/// own host. A malformed listing fails the whole import.
({int books, int skipped}) importOpenStax(Database db, Object? listing) {
  final items = switch (listing) {
    {'meta': {'total_count': final int total}, 'items': final List items}
        when items.length == total =>
      items,
    _ => throw const FormatException('Incomplete OpenStax book listing'),
  };
  final books = <_Book>[];
  for (final item in items) {
    if (_parse(item) case final book?) books.add(book);
  }
  if (books.isEmpty) throw const FormatException('No OpenStax books');
  books.sort((a, b) => a.id.compareTo(b.id));
  final ids = <int>{};
  for (final item in items) {
    if (!ids.add((item as Map)['id'] as int)) {
      throw FormatException('OpenStax book ${item['id']} is listed twice');
    }
  }

  final statements = <String, PreparedStatement>{};
  void write(String sql, List<Object?> values) =>
      statements.putIfAbsent(sql, () => db.prepare(sql)).execute(values);
  db.execute('BEGIN');
  try {
    write(
      'INSERT INTO sources (id, name, website, support_url) VALUES (?, ?, ?, ?)',
      [
        _source,
        'OpenStax',
        'https://openstax.org/',
        'https://openstax.org/give',
      ],
    );
    for (final book in books) {
      final work = '$_source:${book.id}';
      write('INSERT INTO books (id, title) VALUES (?, ?)', [work, book.title]);
      for (final (position, name) in book.authors.indexed) {
        final id = '$_source:$name';
        write(
          'INSERT INTO authors (id, name, sort_name) VALUES (?, ?, ?) '
          'ON CONFLICT (id) DO NOTHING',
          [id, name, name],
        );
        write(
          'INSERT INTO author_details (author_id, display_name) VALUES (?, ?) '
          'ON CONFLICT (author_id) DO NOTHING',
          [id, name],
        );
        write('INSERT INTO book_authors VALUES (?, ?, ?)', [
          work,
          id,
          position,
        ]);
      }
      write(
        '''
        INSERT INTO editions (
          source_id, source_edition_id, book_id, title, variant_label,
          display_order, language, source_url, rights_line, acquisition_url,
          acquisition_format, size_bytes, cover_url
        ) VALUES (?, ?, ?, ?, 'PDF', 0, ?, ?, ?, ?, 'pdf', NULL, NULL)
        ''',
        [
          _source,
          '${book.id}',
          work,
          book.title,
          book.language,
          book.page,
          book.rights,
          book.pdf,
        ],
      );
      if (book.description != null || book.released != null) {
        write(
          'INSERT INTO book_details (book_id, description, released, '
          'released_by) VALUES (?, ?, ?, ?)',
          [
            work,
            book.description,
            book.released,
            book.released == null ? null : _source,
          ],
        );
      }
      for (final subject in book.subjects) {
        write(
          'INSERT INTO subjects VALUES (?, ?) ON CONFLICT (id) DO NOTHING',
          ['$_source:$subject', subject],
        );
        write('INSERT INTO book_subjects VALUES (?, ?)', [
          work,
          '$_source:$subject',
        ]);
        // Each subject is also a Browse category of the OpenStax catalog.
        write(
          'INSERT INTO categories VALUES (?, ?) ON CONFLICT (id) DO NOTHING',
          ['$_source:$subject', subject],
        );
        write('INSERT INTO book_categories VALUES (?, ?)', [
          work,
          '$_source:$subject',
        ]);
      }
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  } finally {
    for (final statement in statements.values) {
      statement.close();
    }
  }
  return (books: books.length, skipped: items.length - books.length);
}

typedef _Book = ({
  int id,
  String title,
  List<String> authors,
  String language,
  String page,
  String rights,
  String pdf,
  String? description,
  String? released,
  List<String> subjects,
});

/// Creative Commons licenses by their URL code.
const _licenses = {
  'by': 'Creative Commons Attribution License',
  'by-sa': 'Creative Commons Attribution-ShareAlike License',
  'by-nd': 'Creative Commons Attribution-NoDerivatives License',
  'by-nc': 'Creative Commons Attribution-NonCommercial License',
  'by-nc-sa': 'Creative Commons Attribution-NonCommercial-ShareAlike License',
  'by-nc-nd':
      'Creative Commons Attribution-NonCommercial-NoDerivatives License',
};
final _licenseUrl = RegExp(
  r'^https://creativecommons\.org/licenses/([a-z-]+)/([0-9]+\.[0-9]+)/$',
);

/// A license label the license text starts with, such as `CC BY NC SA` or
/// `CC BY-NC-SA 4.0`, standing alone: it ends its line, or a sentence
/// (`CC BY-NC-SA. Figures are…`). A label that runs into prose, as in
/// `CC BY 4.0 applies only to the cover`, is not read as the book's.
final _licenseWords = RegExp(
  r'^CC[ -]BY((?:[ -](?:NC|SA|ND))*)'
  r'(?:[ -]V?([0-9]+\.[0-9]+)(?: INTERNATIONAL)?)?(?:$|[.;:](?=\s|$))',
  caseSensitive: false,
);
final _slug = RegExp(
  r'^[\p{Ll}\p{Lo}\p{N}]+(?:-[\p{Ll}\p{Lo}\p{N}]+)*$',
  unicode: true,
);
final _date = RegExp(r'^([0-9]{4})-[0-9]{2}-[0-9]{2}$');

/// The book [item] describes, or null when OpenStax says it is not
/// available as a licensed PDF: not live, without a PDF, or with no license
/// stated in its link or its license text. A record of any other shape
/// throws, so a changed listing fails the refresh instead of losing data.
_Book? _parse(Object? item) {
  Never malformed(String what) =>
      throw FormatException('Malformed OpenStax book: $what');
  if (item is! Map) malformed('not an object');
  String text(Object? value, String what) => switch (value) {
    final String s when s.trim().isNotEmpty => s.trim(),
    _ => malformed(what),
  };
  String? optional(String key) {
    if (!item.containsKey(key)) malformed('no $key');
    return switch (item[key]) {
      null => null,
      final String s => s.trim().isEmpty ? null : s.trim(),
      _ => malformed(key),
    };
  }

  final id = item['id'];
  if (id is! int || id < 1) malformed('id');
  final meta = item['meta'];
  if (meta is! Map) malformed('meta');
  final slug = text(meta['slug'], 'slug');
  if (!_slug.hasMatch(slug)) malformed('slug $slug');
  final state = text(item['book_state'], 'book_state');
  final pdfText = optional('high_resolution_pdf_url');
  final licenseUrl = optional('license_url');
  optional('license_name');
  final licenseText = item['license_text'];
  if (licenseText is! String) malformed('license_text');
  // The license text's lines: a line break ends a label as a sentence does.
  final lines = _lines(licenseText);
  final notes = lines.join(' ');
  final description = optional('description');
  final released = optional('publish_date');
  final title = text(item['title'], 'title');
  final language = text(meta['locale'], 'locale');
  final authors = item['authors'];
  final subjects = item['book_subjects'];
  if (authors is! List) malformed('authors');
  if (subjects is! List) malformed('book_subjects');
  final credited = [
    for (final author in authors)
      switch (author) {
        {
          'value': {
            'name': final String name,
            'senior_author': final bool senior,
          },
        }
            when name.trim().isNotEmpty =>
          (name: name.trim(), senior: senior),
        _ => malformed('author'),
      },
  ];
  final named = {
    for (final subject in subjects)
      switch (subject) {
        {'subject_name': final String name} when name.trim().isNotEmpty =>
          name.trim(),
        _ => malformed('subject'),
      },
  };
  final pdf = pdfText == null ? null : Uri.tryParse(pdfText);
  if (pdfText != null &&
      (pdf == null ||
          pdf.scheme != 'https' ||
          pdf.host.isEmpty ||
          pdf.userInfo.isNotEmpty)) {
    malformed('PDF address $pdfText');
  }

  // The license: a Creative Commons link, else license text that is a bare
  // label and nothing more, such as `CC BY`, with the version only when it
  // is stated. Beside a link, the rest of the license text, such as who
  // holds the rights or what the license leaves out, follows the license.
  // Without one, a label with anything after it may name the license of
  // only part of the book, so the book is skipped.
  final words = lines.isEmpty ? null : _licenseWords.firstMatch(lines.first);
  final stated = words == null
      ? null
      : (
          code: [
            'by',
            for (final part in ['nc', 'sa', 'nd'])
              if (words.group(1)!.toLowerCase().contains(part)) part,
          ].join('-'),
          version: words.group(2),
        );
  if (stated != null && !_licenses.containsKey(stated.code)) {
    malformed('license $notes');
  }
  // Text after the stated license, such as `Figures are All Rights
  // Reserved.`, is kept; the license itself is not repeated.
  var statement = words == null
      ? notes
      : [
          lines.first.substring(words.end).trim(),
          ...lines.skip(1),
        ].where((line) => line.isNotEmpty).join(' ');
  String? license;
  if (licenseUrl != null) {
    final match = _licenseUrl.firstMatch(licenseUrl);
    final name = _licenses[match?.group(1)];
    if (match == null || name == null) malformed('license $licenseUrl');
    if (stated != null &&
        (stated.code != match.group(1) ||
            (stated.version != null && stated.version != match.group(2)))) {
      malformed('license $licenseUrl conflicts with $notes');
    }
    license = '$name ${match.group(2)} ($licenseUrl).';
  } else if (stated != null && statement.isEmpty) {
    license = '${[_licenses[stated.code], ?stated.version].join(' ')}.';
  }
  if (state != 'live' || pdf == null || license == null) return null;
  // OpenStax's page sets the book's title before a statement that starts
  // with “by”.
  if (statement.startsWith('by ')) statement = '$title $statement';
  if (statement.isNotEmpty && !statement.endsWith('.')) statement += '.';

  // The senior authors make the byline, as OpenStax's pages list them
  // first; a book that marks none credits everyone.
  final senior = [
    for (final a in credited)
      if (a.senior) a.name,
  ];
  final date = released == null ? null : _date.firstMatch(released);
  return (
    id: id,
    title: title,
    authors: List.unmodifiable({
      ...(senior.isEmpty ? [for (final a in credited) a.name] : senior),
    }),
    language: language,
    page: Uri.https('openstax.org', '/details/books/$slug').toString(),
    rights: [license, if (statement.isNotEmpty) statement].join(' '),
    pdf: pdf.toString(),
    description: plainDescription(description),
    // A calendar date from year 1: the profile has no year zero.
    released:
        date != null &&
            int.parse(date.group(1)!) > 0 &&
            DateTime.tryParse(
                  released!,
                )?.toIso8601String().startsWith(released) ==
                true
        ? released
        : null,
    subjects: List.unmodifiable(named),
  );
}

/// [html]'s text as lines, each with its whitespace collapsed: a line
/// break (`<br>` or `<br/>`) or a block such as `<p>` starts a new line.
/// HTML that is not well-formed XML keeps its text with its tags removed.
List<String> _lines(String html) {
  // A private-use character marks each break, so both spellings of `<br>`
  // and either parse path keep it.
  const mark = '\uE000';
  final marked = html.replaceAll(
    RegExp(r'<br\s*/?\s*>', caseSensitive: false),
    mark,
  );
  final text =
      plainDescription(marked) ??
      const XmlDefaultEntityMapping.html5().decode(
        marked.replaceAll(RegExp(r'<[^>]*>'), ' '),
      );
  return [
    for (final line in text.split(RegExp('[$mark\n]')))
      if (line.replaceAll(RegExp(r'\s+'), ' ').trim() case final l
          when l.isNotEmpty)
        l,
  ];
}
