/// Portable names for new books; never rename the reader's existing files.
library;

import 'dart:convert';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../annotations/graphemes.dart';
import '../search/case_fold.dart';

String bookNameKey(String name) => unorm.nfd(caseFold(unorm.nfd(name)));

/// Builds a portable name with the book format's dotless [extension].
/// Throws [ArgumentError] if adding [number] exceeds 255 UTF-8 bytes.
String bookFileName(
  String title,
  String? author,
  String extension, {
  int number = 1,
}) {
  final writer = _cut(_clean(author ?? ''), 100);
  final tail = '${writer.isEmpty ? '' : ' - $writer'}.$extension';
  final heading = _cut(_clean(title), 239 - utf8.encode(tail).length);
  final name = _portable('${heading.isEmpty ? 'Untitled' : heading}$tail');
  if (number == 1) return name;
  final numbered =
      '${name.substring(0, name.length - extension.length - 1)} ($number).$extension';
  if (utf8.encode(numbered).length > 255) {
    throw ArgumentError.value(number, 'number', 'Filename exceeds 255 bytes');
  }
  return numbered;
}

/// Builds one portable folder name from a display [name], such as a
/// catalog's, under the rules of [bookFileName], leaving room for a ` (n)`.
String bookFolderName(String name) {
  final heading = _cut(_clean(name), 239);
  return _portable(heading.isEmpty ? 'Untitled' : heading);
}

/// Windows reserves these device names, with or without an extension.
String _portable(String name) =>
    RegExp(
      r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *($|\.)',
      caseSensitive: false,
    ).hasMatch(name)
    ? '_$name'
    : name;

String _clean(String text) => unorm.nfc(
  text
      .replaceAll(RegExp(r'[\/\\:*?"<>|\x00-\x1f\x7f-\x9f]'), ' ')
      .replaceAll(RegExp(r' +'), ' ')
      .replaceAll(RegExp(r'^[ .]+|[ .]+$'), ''),
);

String _cut(String value, int budget) {
  final breaker = GraphemeBreaker();
  final result = StringBuffer();
  final cluster = StringBuffer();
  var bytes = 0;
  bool flush() {
    final text = cluster.toString();
    final length = utf8.encode(text).length;
    if (bytes + length > budget) return false;
    result.write(text);
    bytes += length;
    cluster.clear();
    return true;
  }

  for (final scalar in value.runes) {
    if (breaker.next(scalar) && !flush()) break;
    cluster.writeCharCode(scalar);
  }
  flush();
  return result.toString().replaceAll(RegExp(r'[ .]+$'), '');
}
