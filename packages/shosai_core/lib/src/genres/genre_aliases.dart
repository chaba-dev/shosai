/// The catalog's genre alias table (RFD 25): metadata strings from any
/// producer, such as ComicInfo `Genre`, `Tags` and `AgeRating` or EPUB
/// `dc:subject`, mapped offline to taxonomy IDs.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../library/editions.dart' show FileGenres, GenreString;
import '../search/case_fold.dart';

part 'non_starters.dart';

/// The Unicode version of the stream-safe non-starter table.
const genreNonStarterUnicodeVersion = _nonStarterUnicodeVersion;

const _maxNonStarters = 30;

bool _isNonStarter(int scalar) => _inRanges(_nonStarters, scalar);

bool _inRanges(List<int> ranges, int scalar) {
  var low = 0;
  var high = ranges.length ~/ 2 - 1;
  while (low <= high) {
    final middle = (low + high) >> 1;
    if (scalar < ranges[middle * 2]) {
      high = middle - 1;
    } else if (scalar > ranges[middle * 2 + 1]) {
      low = middle + 1;
    } else {
      return true;
    }
  }
  return false;
}

bool _isSeparator(int scalar) =>
    scalar == 0x5F ||
    scalar == 0x2D ||
    (scalar >= 0x2010 && scalar <= 0x2015) ||
    scalar == 0x30FB ||
    scalar == 0xB7 ||
    _isSpace(scalar);

// Go's unicode.IsSpace: the White_Space property.
bool _isSpace(int scalar) =>
    (scalar >= 0x09 && scalar <= 0x0D) ||
    scalar == 0x20 ||
    scalar == 0x85 ||
    scalar == 0xA0 ||
    scalar == 0x1680 ||
    (scalar >= 0x2000 && scalar <= 0x200A) ||
    scalar == 0x2028 ||
    scalar == 0x2029 ||
    scalar == 0x202F ||
    scalar == 0x205F ||
    scalar == 0x3000;

/// The lookup key of one metadata string, or null when it can match nothing.
///
/// Each step runs once, in order: NFKC, full case folding, a right single
/// quotation mark to an apostrophe, and each run of whitespace, underscores,
/// hyphens, dashes and middle dots to one space, trimmed. A string with
/// U+034F, or whose NFKD form has more than 30 non-starters in a row, matches
/// nothing, because NFKC libraries differ there. So does a string holding a
/// surrogate or a code point unassigned in Unicode 15.0, the Go validator's
/// version: unorm_dart carries Unicode 17, which decomposes newer
/// compatibility characters such as U+1CCD6. The catalog's Go validator
/// applies the same rule; both test against the shared vectors.
String? normalizeGenreAlias(String text) {
  for (final scalar in text.runes) {
    if (_inRanges(_unassigned, scalar)) return null;
  }
  var run = 0;
  for (final scalar in unorm.nfkd(text).runes) {
    if (scalar == 0x34F) return null;
    if (!_isNonStarter(scalar)) {
      run = 0;
    } else if (++run > _maxNonStarters) {
      return null;
    }
  }
  final folded = caseFold(unorm.nfkc(text)).replaceAll('\u2019', "'");
  final key = StringBuffer();
  var pending = false;
  for (final scalar in folded.runes) {
    if (_isSeparator(scalar)) {
      pending = key.isNotEmpty;
    } else {
      if (pending) key.write(' ');
      pending = false;
      key.writeCharCode(scalar);
    }
  }
  final result = key.toString();
  return result.isEmpty ? null : result;
}

/// One row of the alias table.
typedef GenreAlias = ({String match, String id});

/// A shared catalog/personal-library taxonomy value, including offline labels.
typedef GenreTaxonomyValue = ({
  String id,
  String kind,
  String labelEn,
  String labelJa,
});

/// SHA-256 of the RFC 8785 canonical JSON, in UTF-8, of [rows]: how an
/// installed copy notices a changed table, since its version stays fixed.
/// Throws a [FormatException] for a string with an unpaired surrogate, which
/// RFC 8785 cannot encode.
String genreAliasesHash(List<GenreAlias> rows) {
  final text = StringBuffer('[');
  void string(String value) {
    for (final scalar in value.runes) {
      if (scalar >= 0xD800 && scalar <= 0xDFFF) {
        throw FormatException('Unpaired surrogate in a genre alias', value);
      }
    }
    text.write('"');
    for (final unit in value.codeUnits) {
      switch (unit) {
        case 0x22:
          text.write(r'\"');
        case 0x5C:
          text.write(r'\\');
        case 0x08:
          text.write(r'\b');
        case 0x09:
          text.write(r'\t');
        case 0x0A:
          text.write(r'\n');
        case 0x0C:
          text.write(r'\f');
        case 0x0D:
          text.write(r'\r');
        case < 0x20:
          text.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
        default:
          text.writeCharCode(unit);
      }
    }
    text.write('"');
  }

  for (final (index, row) in rows.indexed) {
    if (index > 0) text.write(',');
    text.write('{"id":');
    string(row.id);
    text.write(',"match":');
    string(row.match);
    text.write('}');
  }
  text.write(']');
  return sha256.convert(utf8.encode(text.toString())).toString();
}

/// The bundled alias table, with the kind of each taxonomy value it names.
final class GenreAliasTable {
  GenreAliasTable._(this.taxonomyVersion, this.hash, this._ids, this.taxonomy)
    : _kinds = {for (final value in taxonomy) value.id: value.kind};

  /// Parses `genres/aliases.json` against `genres/taxonomy.json`. Throws a
  /// [FormatException] when their versions differ or a row names a value the
  /// taxonomy does not have.
  factory GenreAliasTable.parse(String aliases, String taxonomy) {
    final table = jsonDecode(aliases) as Map<String, dynamic>;
    final values = jsonDecode(taxonomy) as Map<String, dynamic>;
    if (table['taxonomy_version'] != values['version']) {
      throw const FormatException(
        'The genre alias table names another taxonomy version.',
      );
    }
    final kinds = {
      for (final value in values['values'] as List)
        value['id'] as String: value['kind'] as String,
    };
    final rows = [
      for (final row in table['aliases'] as List)
        (match: row['match'] as String, id: row['id'] as String),
    ];
    final ids = <String, List<String>>{};
    for (final row in rows) {
      if (!kinds.containsKey(row.id)) {
        throw FormatException('Unknown taxonomy value', row.id);
      }
      (ids[row.match] ??= []).add(row.id);
    }
    return GenreAliasTable._(
      table['taxonomy_version'] as int,
      genreAliasesHash(rows),
      {
        for (final entry in ids.entries)
          entry.key: List.unmodifiable(entry.value),
      },
      List.unmodifiable([
        for (final value in values['values'] as List)
          (
            id: value['id'] as String,
            kind: value['kind'] as String,
            labelEn: value['label_en'] as String,
            labelJa:
                (value['label_ja'] as String?) ?? value['label_en'] as String,
          ),
      ]),
    );
  }

  final int taxonomyVersion;

  /// [genreAliasesHash] of the rows; a derived assertion records it.
  final String hash;
  final Map<String, List<String>> _ids;
  final Map<String, String> _kinds;
  final List<GenreTaxonomyValue> taxonomy;

  /// Every lookup key, for checking that each is a fixed point.
  Iterable<String> get keys => _ids.keys;

  /// The taxonomy IDs [text] maps to, in table order; empty when none.
  List<String> lookup(String text) {
    final key = normalizeGenreAlias(text);
    return key == null ? const [] : _ids[key] ?? const [];
  }

  /// The values a file's [strings] map to, combined across its fields: every
  /// genre in reading order, so the first is the primary, then every
  /// audience, then one form. A [comic] archive is a comic whatever its tags
  /// say; another file takes the first form its strings name.
  FileGenres assign(List<GenreString> strings, {required bool comic}) {
    final genres = <String>{};
    final audiences = <String>{};
    String? form = comic ? 'comic' : null;
    for (final string in strings) {
      for (final id in lookup(string.value)) {
        switch (_kinds[id]) {
          case 'genre':
            genres.add(id);
          case 'audience':
            audiences.add(id);
          case 'form':
            form ??= id;
        }
      }
    }
    return (
      taxonomyVersion: taxonomyVersion,
      aliases: hash,
      ids: List.unmodifiable([...genres, ...audiences, ?form]),
    );
  }
}
