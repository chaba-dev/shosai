import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

// The app's copies of the catalog's genres/ files.
Object? _read(String name) =>
    jsonDecode(File('../../assets/genres/$name').readAsStringSync());

void main() {
  test('normalizes like the catalog validator', () {
    final vectors = (_read('normalization.json') as Map)['vectors'] as List;
    for (final vector in vectors) {
      expect(
        normalizeGenreAlias(vector['input'] as String),
        vector['key'],
        reason: jsonEncode(vector['input']),
      );
    }
  });

  test('hashes tables like the catalog validator', () {
    final vectors = (_read('aliases-hash.json') as Map)['vectors'] as List;
    for (final vector in vectors) {
      final rows = [
        for (final row in vector['aliases'] as List)
          (match: row['match'] as String, id: row['id'] as String),
      ];
      expect(genreAliasesHash(rows), vector['sha256']);
      expect(
        sha256.convert(utf8.encode(vector['canonical'] as String)).toString(),
        vector['sha256'],
      );
    }
  });

  test('bundles a table that matches its taxonomy', () {
    final source = File('../../assets/genres/aliases.json').readAsStringSync();
    final table = GenreAliasTable.parse(source);
    final taxonomy = _read('taxonomy.json') as Map;
    expect(table.taxonomyVersion, taxonomy['version']);
    for (final key in table.keys) {
      expect(normalizeGenreAlias(key), key, reason: key);
    }
    expect(
      table.hash,
      'da197dbaea2b1e940c54307e7c9abd46d564c89b5b2ef01dba414cce37ed1148',
    );
  });

  test('looks up raw metadata strings', () {
    final table = GenreAliasTable.parse(
      File('../../assets/genres/aliases.json').readAsStringSync(),
    );
    expect(table.lookup('Sci-Fi'), ['scifi']);
    expect(table.lookup('ﾗﾌﾞｺﾒ'), ['humor', 'romance']);
    expect(table.lookup('  SHŌNEN '), ['shonen']);
    expect(table.lookup('Adults Only 18+'), ['adult']);
    expect(table.lookup('Adult'), isEmpty);
    expect(table.lookup('Mature 17+'), isEmpty);
    expect(table.lookup('science'), isEmpty);
  });

  test('refuses characters newer than the catalog validator knows', () {
    final table = GenreAliasTable.parse(
      File('../../assets/genres/aliases.json').readAsStringSync(),
    );
    // Unicode 16 decomposes U+1CCD6 to A; Go's Unicode 15.0 keeps it.
    expect(table.lookup('\u{1CCD6}dults Only 18+'), isEmpty);
  });

  test('keeps lookup results read-only', () {
    final table = GenreAliasTable.parse(
      File('../../assets/genres/aliases.json').readAsStringSync(),
    );
    expect(() => table.lookup('Romance').clear(), throwsUnsupportedError);
    expect(table.lookup('Romance'), ['romance']);
  });

  test('refuses to hash an unpaired surrogate', () {
    expect(
      () => genreAliasesHash([(match: 'a\uD800', id: 'x')]),
      throwsFormatException,
    );
  });
}
