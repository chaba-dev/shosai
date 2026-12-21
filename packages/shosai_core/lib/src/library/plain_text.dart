/// Plain UTF-8 input for the reflowable reader. No markup parser or external
/// resources participate: text that looks like HTML remains literal text.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:characters/characters.dart';
import 'package:path/path.dart' as p;
import 'package:shosai_epub/shosai_epub.dart';

import '../cancellation.dart';
import '../errors.dart';
import '../worker.dart';
import 'files.dart';

const maxPlainTextBytes = 4 * 1024 * 1024;
const _chapterCodeUnits = 8 * 1024;
final _newlines = RegExp(r'\r\n?');

/// Read and parse a plain-text file off the caller's isolate. The engine
/// returns the chapter and canonical text payload the reflowable reader uses;
/// it does not open an EPUB container or consult the library database.
Future<EpubBook> readPlainText(
  String path, {
  CancellationToken? cancellation,
}) async {
  final bytes = await readBookBytes(
    path,
    maxBytes: maxPlainTextBytes,
    cancellation: cancellation,
  );
  return parsePlainText(bytes, path: path, cancellation: cancellation);
}

/// Parse a bounded byte snapshot. A UTF-8 BOM is optional. The path supplies
/// only a fallback title, so callers can pass the original name of a snapshot.
Future<EpubBook> parsePlainText(
  Uint8List bytes, {
  required String path,
  CancellationToken? cancellation,
}) async {
  cancellation.throwIfCancelled();
  if (bytes.length > maxPlainTextBytes) {
    throw const CoreException.limitExceeded(
      'The text file is larger than $maxPlainTextBytes bytes.',
    );
  }
  final title = p.basenameWithoutExtension(path).trim();
  return runCancellable(() => _parse(bytes, title), cancellation: cancellation);
}

EpubBook _parse(Uint8List bytes, String title) {
  final String text;
  try {
    text = utf8.decode(bytes).replaceAll(_newlines, '\n');
  } on FormatException {
    throw const CoreException.malformed('The text file is not valid UTF-8.');
  }
  if (text.contains('\u0000') || text.trim().isEmpty) {
    throw const CoreException.malformed(
      'The file does not contain readable text.',
    );
  }

  final chapters = <EpubChapter>[];
  var sourceOffset = 0;
  var start = 0;
  var end = 0;
  void appendChapter() {
    final chapterText = text.substring(start, end);
    final scalarCount = chapterText.runes.length;
    // One painter preserves interior newlines exactly. The final LF terminates
    // the last line rather than creating an extra empty line in the painter.
    final terminated = chapterText.endsWith('\n') && chapterText.length > 1;
    final displayText = switch (chapterText) {
      '\n' => ' ', // One blank line, mapped to the source LF.
      _ when terminated => chapterText.substring(0, chapterText.length - 1),
      _ => chapterText,
    };
    final range = EpubCanonicalSpan(0, scalarCount - (terminated ? 1 : 0));
    chapters.add(
      EpubChapter(
        spine: chapters.length,
        resource: 'text/$sourceOffset',
        title: '',
        blocks: List.unmodifiable([
          EpubParagraph([
            EpubTextSpan(
              text: displayText,
              preserveWhitespace: true,
              canonical: range,
            ),
          ], const EpubNodeStyle(blockBeforeEm: 0))..canonical = range,
        ]),
        canonicalText: chapterText,
        anchors: const {},
        scalarCount: scalarCount,
      ),
    );
    sourceOffset += scalarCount;
    start = end;
  }

  // Prefer a line break in the latter half of the window near a chapter
  // boundary. Traverse the source once, including newline-free paragraphs.
  for (final grapheme in text.characters) {
    if (grapheme.length > _chapterCodeUnits) {
      throw const CoreException.limitExceeded(
        'The text file contains a character too large to display.',
      );
    }
    final length = end - start;
    if (grapheme == '\n') {
      // A terminal LF may occupy one extra canonical code unit; it is not
      // painted. Delay a soft cut until the entire newline run is consumed.
      if (length > _chapterCodeUnits) appendChapter();
    } else if (length + grapheme.length > _chapterCodeUnits ||
        (length >= _chapterCodeUnits ~/ 2 &&
            text.codeUnitAt(end - 1) == 0x0a)) {
      appendChapter();
    }
    end += grapheme.length;
  }
  if (end > start) appendChapter();
  return EpubBook(
    title: title.isEmpty ? 'Untitled' : title,
    author: null,
    language: null,
    spine: List.unmodifiable(chapters.map((chapter) => chapter.resource)),
    toc: const [],
    resources: const {},
    chapters: List.unmodifiable(chapters),
    embeddedFonts: const {},
    warnings: const [],
  );
}
