/// The documents the application bridge opens: EPUB books parsed by the
/// Dart EPUB engine and PDF documents opened by the PDF engine, each behind a
/// handle until it is released.
///
/// Every document is read from one immutable snapshot of its file, verified
/// by content hash before anything is parsed: an EPUB's bytes, read once, or
/// a PDF's private copy, which the PDF engine reads for metadata, rendering
/// and text for as long as the document is open. A file replaced while it is
/// opened or read can therefore not put other content behind a library
/// book's identity or annotations.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_epub/shosai_epub.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/reader/epub/content.dart' show parseEpubBytes;
import 'package:shosai_flutter/reader/pdf/engine.dart';

/// The library identity a document must match: the book it opens as and
/// the content hash its bytes must have.
typedef ExpectedBook = ({int bookId, String title, String contentHash});

/// A process's private directory of PDF snapshots under [parent] (the
/// application's data directory), created on first use, restricted to its
/// owner, locked by the process while it is in use, and deleted when
/// closed.
///
/// It lives beside the database rather than in the shared temporary
/// directory: the data directory is already the application's own (a
/// sandbox on mobile hosts, the person's profile on desktop ones), and each
/// process takes a fresh directory in it, which POSIX hosts set to `0700`.
final class DocumentSnapshots {
  DocumentSnapshots(String parent) : _parent = parent;

  final String _parent;
  Future<Directory>? _directory;
  RandomAccessFile? _lock;
  var _closed = false;

  /// The directories this isolate's [DocumentSnapshots] hold. [sweep] skips
  /// them: POSIX locks belong to the process, so trying a held directory's
  /// lock from this process would succeed, and closing that descriptor
  /// would release the lock its owner holds.
  static final _held = <String>{};

  /// The directory, once a snapshot has been taken.
  Future<Directory>? get directory => _directory;

  /// A fresh path for one snapshot; the caller creates the file.
  Future<String> newPath() async {
    if (_closed) {
      throw const CoreException.invalidRequest(
        'The document snapshots are closed.',
      );
    }
    final pending = _directory ??= _create();
    try {
      return uniqueTemporaryPath((await pending).path, 'snapshot');
    } catch (_) {
      if (identical(_directory, pending)) _directory = null;
      rethrow;
    }
  }

  /// Release the directory's lock, then delete the directory and every
  /// snapshot left in it.
  Future<void> close() async {
    _closed = true;
    final pending = _directory;
    if (pending == null) return;
    try {
      final directory = await pending;
      await _lock?.close();
      _lock = null;
      _held.remove(directory.path);
      await directory.delete(recursive: true);
    } on Object {
      // Never created, or already gone; a leftover is swept on a later start.
    }
  }

  /// Delete snapshot directories that no running process holds: an earlier
  /// process left them (it did not close, or could not delete them).
  ///
  /// A directory enters the `process-` names this sweeps only by a rename,
  /// after its process has locked its lock file, and the process holds that
  /// lock for as long as it uses the directory. So a directory is deleted
  /// only when its lock can be taken without waiting. One without a lock
  /// file was left by an earlier version of the application, and goes once
  /// untouched for [age]. A directory still being set up keeps its
  /// `staging-` name, which the sweep never touches.
  Future<void> sweep({Duration age = const Duration(days: 1)}) async {
    final parent = Directory(_parent);
    if (!await parent.exists()) return;
    final root = await parent.resolveSymbolicLinks();
    final cutoff = DateTime.now().subtract(age);
    await for (final entry in Directory(root).list(followLinks: false)) {
      if (entry is! Directory ||
          !_basename(entry.path).startsWith(_published) ||
          _held.contains(entry.path)) {
        continue;
      }
      try {
        final lockFile = File('${entry.path}/$_lockName');
        if (await lockFile.exists()) {
          final lock = await lockFile.open(mode: FileMode.append);
          try {
            await lock.lock(FileLock.exclusive);
          } on FileSystemException {
            continue; // Held by a running process.
          } finally {
            await lock.close();
          }
        } else if (!(await entry.stat()).modified.isBefore(cutoff)) {
          continue;
        }
        await entry.delete(recursive: true);
      } on FileSystemException {
        // Retried on the next start.
      }
    }
  }

  Future<Directory> _create() async {
    try {
      await Directory(_parent).create(recursive: true);
      // One spelling of the directory for every instance in this isolate,
      // so [_held] recognizes it however [_parent] names it.
      final root = await Directory(_parent).resolveSymbolicLinks();
      final staging = await Directory(root).createTemp(_staging);
      if (Platform.isLinux || Platform.isMacOS) {
        if (!_restrictToOwner(staging.path) ||
            ((await staging.stat()).mode & _groupOrOther) != 0) {
          await staging.delete(recursive: true);
          throw const CoreException(
            CoreErrorKind.inaccessible,
            'The document snapshot directory could not be made private.',
          );
        }
      }
      final lock = await File('${staging.path}/$_lockName')
          .open(mode: FileMode.append);
      final published =
          '$root/$_published${_basename(staging.path).substring(_staging.length)}';
      try {
        await lock.lock(FileLock.exclusive);
        // The lock belongs to the file, so it moves with the directory.
        _held.add(published);
        final directory = await staging.rename(published);
        _lock = lock;
        return directory;
      } catch (_) {
        _held.remove(published);
        await lock.close();
        await staging.delete(recursive: true);
        rethrow;
      }
    } on FileSystemException catch (error) {
      throw CoreException(
        CoreErrorKind.inaccessible,
        'Could not create the document snapshot directory: '
        '${error.osError?.message ?? error.message}',
      );
    }
  }

  static String _basename(String path) =>
      path.substring(path.lastIndexOf(Platform.pathSeparator) + 1);

  static const _staging = 'staging-';
  static const _published = 'process-';
  static const _lockName = '.lock';
  static const _groupOrOther = 0x3f;
}

/// The open documents of one bridge, by handle.
final class OpenDocuments {
  OpenDocuments(this._pdfEngine, this._snapshots);

  final PdfEngine _pdfEngine;
  final DocumentSnapshots _snapshots;
  final Map<FlutterDocumentHandle, OpenDocument> _open = {};
  final Set<Future<void>> _pending = {};
  var _lastId = BigInt.zero;
  var _closed = false;

  /// Whether [close] has run: no document is admitted after it.
  bool get isClosed => _closed;

  /// How many documents are open.
  int get length => _open.length;

  /// Verify a password against an identity-checked snapshot before saving it.
  Future<bool> unlockPdf(
    String path,
    String? password, {
    ExpectedBook? expected,
    CancellationToken? cancellation,
  }) async {
    _checkAdmission(cancellation);
    final snapshot = await _snapshots.newPath();
    try {
      final fingerprint = await copyAndFingerprint(
        path,
        snapshot,
        cancellation: cancellation,
      );
      _verify(fingerprint.hash, expected, path);
      _checkAdmission(cancellation);
      if (password == null) {
        final document = await _pdfEngine.open(snapshot);
        await _disposeQuietly(document);
      } else {
        final engine = _pdfEngine;
        if (engine is! UnlockablePdfEngine) {
          throw const CoreException(
            CoreErrorKind.unsupported,
            'PDF unlocking is unavailable.',
          );
        }
        await engine.rememberPassword(
          snapshot,
          password,
          checkCancelled: () => _checkAdmission(cancellation),
        );
      }
      _checkAdmission(cancellation);
      return true;
    } on PdfEnginePasswordException {
      return false;
    } on PdfEngineLimitException catch (error) {
      throw CoreException.limitExceeded(error.message);
    } on PdfEngineException catch (error) {
      throw CoreException.malformed(error.message);
    } finally {
      await _deleteQuietly(snapshot);
    }
  }

  /// Open the book at [path] as [format], or as the format its extension or
  /// content names. A library book passes the identity it must match as
  /// [expected]; the content read must have its content hash.
  Future<OpenDocument> open(
    String path, {
    BookFormat? format,
    ExpectedBook? expected,
    CancellationToken? cancellation,
  }) {
    if (_closed) {
      return Future.error(
        const CoreException.invalidRequest('The bridge is disposed.'),
      );
    }
    final opening = _admit(path, format, expected, cancellation);
    _track(opening);
    return opening;
  }

  Future<OpenDocument> _admit(
    String path,
    BookFormat? format,
    ExpectedBook? expected,
    CancellationToken? cancellation,
  ) async {
    final kind =
        format ??
        await detectBookFormat(path) ??
        (throw const CoreException(
          CoreErrorKind.unsupported,
          'The file is not a supported book format.',
        ));
    _checkAdmission(cancellation);
    final OpenDocument document = switch (kind) {
      BookFormat.epub ||
      BookFormat.fb2 ||
      BookFormat.txt ||
      BookFormat.markdown => await _openReflowable(
        path,
        kind,
        expected,
        cancellation,
      ),
      BookFormat.pdf => await _openPdf(path, expected, cancellation),
      BookFormat.cbz ||
      BookFormat.cbr => await _openCbz(path, kind, expected, cancellation),
    };
    try {
      _checkAdmission(cancellation);
    } catch (_) {
      _track(document._release());
      rethrow;
    }
    _open[document.summary.handle] = document;
    return document;
  }

  void _checkAdmission(CancellationToken? cancellation) {
    if (_closed) {
      throw const CoreException(
        CoreErrorKind.cancelled,
        'The bridge was disposed while the document opened.',
      );
    }
    cancellation.throwIfCancelled();
  }

  FlutterDocumentHandle _nextHandle() {
    _lastId += BigInt.one;
    return FlutterDocumentHandle(registry: BigInt.one, id: _lastId);
  }

  Future<OpenDocument> _openReflowable(
    String path,
    BookFormat format,
    ExpectedBook? expected,
    CancellationToken? cancellation,
  ) async {
    final bytes = await readBookBytes(
      path,
      maxBytes: switch (format) {
        BookFormat.fb2 => maxFb2Bytes,
        BookFormat.txt => maxPlainTextBytes,
        BookFormat.markdown => maxMarkdownBytes,
        _ => maxBookInputBytes,
      },
      cancellation: cancellation,
    );
    final hash = await hashBookBytes(bytes, cancellation: cancellation);
    _verify(hash, expected, path);
    _checkAdmission(cancellation);
    final book = switch (format) {
      BookFormat.fb2 => (await parseFb2(
        bytes,
        path: path,
        cancellation: cancellation,
      )).book,
      BookFormat.txt => await parsePlainText(
        bytes,
        path: path,
        cancellation: cancellation,
      ),
      BookFormat.markdown => await parseMarkdown(
        bytes,
        path: path,
        cancellation: cancellation,
      ),
      _ => await _parseEpub(bytes),
    };
    final dropboxHash = await dropboxContentHash(_yielding(bytes));
    return OpenDocument._(
      FlutterDocumentSummary(
        handle: _nextHandle(),
        bookId: expected?.bookId,
        format: format,
        title: expected?.title ?? _nonEmpty(book.title),
        logicalUnitCount: BigInt.from(book.chapters.length),
      ),
      path,
      contentHash: hash,
      size: bytes.length,
      dropboxHash: dropboxHash,
      epub: book,
    );
  }

  Future<OpenDocument> _openPdf(
    String path,
    ExpectedBook? expected,
    CancellationToken? cancellation,
  ) async {
    final snapshot = await _snapshots.newPath();
    final FileFingerprint fingerprint;
    try {
      fingerprint = await copyAndFingerprint(
        path,
        snapshot,
        cancellation: cancellation,
      );
    } on CoreException catch (error) {
      if (error.kind == CoreErrorKind.notFound) {
        throw CoreException.notFound('There is no file at $path.');
      }
      rethrow;
    }
    try {
      _verify(fingerprint.hash, expected, path);
      _checkAdmission(cancellation);
      final pdf = await openPdfDocument(_pdfEngine, snapshot);
      try {
        _checkAdmission(cancellation);
        final title = expected?.title ?? _nonEmpty((await pdf.info()).title);
        return OpenDocument._(
          FlutterDocumentSummary(
            handle: _nextHandle(),
            bookId: expected?.bookId,
            format: FlutterBookFormat.pdf,
            title: title,
            logicalUnitCount: BigInt.from(pdf.pageCount),
            contentPath: snapshot,
          ),
          path,
          contentHash: fingerprint.hash,
          size: fingerprint.size,
          snapshot: snapshot,
          pdfEngine: _pdfEngine,
        );
      } finally {
        await _disposeQuietly(pdf);
      }
    } catch (_) {
      await _deleteQuietly(snapshot);
      rethrow;
    }
  }

  /// A comic is read like a PDF, from a private snapshot verified by its
  /// content hash; the reader opens its pages from that snapshot.
  Future<OpenDocument> _openCbz(
    String path,
    BookFormat format,
    ExpectedBook? expected,
    CancellationToken? cancellation,
  ) async {
    final snapshot = await _snapshots.newPath();
    try {
      final FileFingerprint fingerprint;
      try {
        fingerprint = await copyAndFingerprint(
          path,
          snapshot,
          cancellation: cancellation,
        );
      } on CoreException catch (error) {
        if (error.kind == CoreErrorKind.notFound) {
          throw CoreException.notFound('There is no file at $path.');
        }
        rethrow;
      }
      _verify(fingerprint.hash, expected, path);
      _checkAdmission(cancellation);
      final file = await File(snapshot).open();
      CbzArchive? archive;
      final CbzComicInfo info;
      final int pageCount;
      try {
        archive = await CbzArchive.open(
          CbzFileSource(file, await file.length()),
        );
        info = await archive.comicInfo();
        pageCount = archive.pages.length;
      } on CbzProtectedError {
        throw const CoreException(
          CoreErrorKind.protected,
          'The comic archive is encrypted.',
        );
      } on CbzLimitError catch (error) {
        throw CoreException.limitExceeded(error.message);
      } on CbzFormatError catch (error) {
        throw CoreException.malformed(
          'The comic cannot be read: ${error.message}',
        );
      } finally {
        await archive?.close();
        await file.close();
      }
      _checkAdmission(cancellation);
      return OpenDocument._(
        FlutterDocumentSummary(
          handle: _nextHandle(),
          bookId: expected?.bookId,
          format: format,
          title: expected?.title ?? info.displayTitle,
          logicalUnitCount: BigInt.from(pageCount),
          contentPath: snapshot,
        ),
        path,
        contentHash: fingerprint.hash,
        size: fingerprint.size,
        snapshot: snapshot,
      );
    } catch (_) {
      await _deleteQuietly(snapshot);
      rethrow;
    }
  }

  /// The open document behind [handle].
  OpenDocument operator [](FlutterDocumentHandle handle) =>
      _open[handle] ??
      (throw const CoreException.invalidRequest(
        'unknown or released document handle',
      ));

  /// Forget [handle] and release its resources; false when it was not open.
  bool release(FlutterDocumentHandle handle) {
    final document = _open.remove(handle);
    if (document == null) return false;
    _track(document._release());
    return true;
  }

  /// Admit no more documents and release every open one. [drain] completes
  /// once the releases and the opens that were running have finished.
  void close() {
    _closed = true;
    for (final document in _open.values) {
      _track(document._release());
    }
    _open.clear();
  }

  /// Completes when no open or release this registry started is running.
  /// Their failures were reported to their callers or are ignored here.
  Future<void> drain() async {
    while (_pending.isNotEmpty) {
      await Future.wait([
        for (final pending in List.of(_pending))
          pending.then<void>((_) {}, onError: (_) {}),
      ]);
    }
  }

  void _track(Future<Object?> work) {
    late final Future<void> tracked;
    tracked = work.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      _pending.remove(tracked);
    });
    _pending.add(tracked);
  }

  PdfEngine get pdfEngine => _pdfEngine;
}

/// One open document: its summary, the path it was opened from, its content
/// hash, the parsed book of an EPUB, and for a PDF the private snapshot the
/// engine reads and an engine document opened on it on first use.
final class OpenDocument {
  OpenDocument._(
    this.summary,
    this.path, {
    required this.contentHash,
    required this.size,
    this._dropboxHash,
    this.epub,
    this._snapshot,
    this._pdfEngine,
  });

  final FlutterDocumentSummary summary;

  /// The path the document was opened from. Its content is never read
  /// again; read [snapshotPath] instead.
  final String path;

  /// Lowercase hexadecimal SHA-256 of the content this document reads.
  final String contentHash;

  /// The length of that content in bytes.
  final int size;

  /// The parsed book; null for a PDF.
  final EpubBook? epub;

  final String? _dropboxHash;
  final String? _snapshot;
  final PdfEngine? _pdfEngine;
  Future<PdfEngineDocument>? _pdf;
  var _released = false;

  /// Operations reading the engine document, which its release waits for.
  var _users = 0;
  Completer<void>? _idle;

  /// The private copy a PDF or comic is read from until it is released;
  /// null for an EPUB, whose bytes were parsed when it opened.
  String? get snapshotPath => _snapshot;

  /// Run [use] on this PDF's engine document. The document is not disposed
  /// while [use] runs, even when it is released meanwhile.
  Future<T> withPdf<T>(
    Future<T> Function(PdfEngineDocument document) use,
  ) async {
    final document = _pdfDocument();
    _users += 1;
    try {
      return await use(await document);
    } finally {
      _leave();
    }
  }

  /// Dropbox's content hash of the content this document reads (RFD 29),
  /// from the bytes it verified, never its path again; null once released.
  Future<String?> dropboxHash() async {
    final snapshot = _snapshot;
    if (snapshot == null) return _dropboxHash;
    if (_released) return null;
    _users += 1;
    try {
      return await dropboxContentHash(File(snapshot).openRead());
    } finally {
      _leave();
    }
  }

  void _leave() {
    _users -= 1;
    if (_users == 0) {
      _idle?.complete();
      _idle = null;
    }
  }

  /// This PDF's engine document over its snapshot, opened once.
  Future<PdfEngineDocument> _pdfDocument() {
    final snapshot = _snapshot;
    if (_released || snapshot == null || _pdfEngine == null) {
      return Future.error(
        CoreException.invalidRequest(
          _released
              ? 'The document is released.'
              : 'The document is not a PDF.',
        ),
      );
    }
    return _pdf ??= openPdfDocument(_pdfEngine, snapshot);
  }

  /// Once the operations using it have finished, dispose the engine
  /// document, then delete the snapshot. Completes when both are done; a
  /// failing disposal still deletes the snapshot.
  Future<void> _release() async {
    _released = true;
    if (_users > 0) await (_idle ??= Completer<void>()).future;
    final pdf = _pdf;
    _pdf = null;
    try {
      if (pdf != null) {
        try {
          await _disposeQuietly(await pdf);
        } on Object {
          // The engine document never opened: nothing to dispose.
        }
      }
    } finally {
      if (_snapshot case final snapshot?) await _deleteQuietly(snapshot);
    }
  }
}

/// Open the PDF at [path], reporting an engine failure as a core failure.
Future<PdfEngineDocument> openPdfDocument(PdfEngine engine, String path) async {
  try {
    return await engine.open(path);
  } on PdfEngineProtectedException {
    throw const CoreException(
      CoreErrorKind.protected,
      'The PDF uses unsupported encryption.',
    );
  } on PdfEnginePasswordException {
    throw const CoreException(
      CoreErrorKind.passwordRequired,
      'The PDF needs a password.',
    );
  } on PdfEngineLimitException catch (error) {
    throw CoreException.limitExceeded(error.message);
  } on PdfEngineException catch (error) {
    throw CoreException.malformed(error.message);
  }
}

/// [bytes] in 1 MiB views, yielding between them, so hashing a large book
/// does not hold the isolate.
Stream<List<int>> _yielding(Uint8List bytes) async* {
  const chunk = 1024 * 1024;
  for (var start = 0; start < bytes.length; start += chunk) {
    yield Uint8List.sublistView(bytes, start, min(start + chunk, bytes.length));
    await Future<void>.delayed(Duration.zero);
  }
}

void _verify(String hash, ExpectedBook? expected, String path) {
  if (expected != null && hash != expected.contentHash) {
    throw CoreException.conflict(
      'The file contents no longer match the library book: $path',
    );
  }
}

Future<void> _disposeQuietly(PdfEngineDocument document) async {
  try {
    await document.dispose();
  } on Object {
    // The engine document is unusable either way.
  }
}

Future<void> _deleteQuietly(String path) async {
  try {
    await File(path).delete();
  } on FileSystemException {
    // Already gone, or removed with the snapshot directory.
  }
}

Future<EpubBook> _parseEpub(Uint8List bytes) async {
  try {
    return await parseEpubBytes(bytes);
  } on EpubProtectedError {
    throw const CoreException(
      CoreErrorKind.protected,
      'The book is DRM-protected or encrypted.',
    );
  } on EpubLimitError catch (error) {
    throw CoreException.limitExceeded('The EPUB exceeds a limit: $error');
  } on EpubFormatError catch (error) {
    throw CoreException.malformed('The EPUB cannot be read: ${error.message}');
  } on Exception catch (error) {
    throw CoreException.malformed('The EPUB cannot be read: $error');
  }
}

String? _nonEmpty(String? value) =>
    value == null || value.trim().isEmpty ? null : value;

/// Sets [path]'s mode to 0700 in process. A `chmod` child process would
/// depend on PATH, which NixOS does not populate with `/bin/chmod`.
bool _restrictToOwner(String path) => using((arena) {
  final name = path.toNativeUtf8(allocator: arena).cast<Char>();
  const ownerOnly = 448; // 0700
  return (Platform.isMacOS
          ? _chmodDarwin(name, ownerOnly)
          : _chmodLinux(name, ownerOnly)) ==
      0;
});

// mode_t is 32 bits on Linux and 16 bits on macOS.
final _chmodLinux = DynamicLibrary.process()
    .lookupFunction<
      Int Function(Pointer<Char>, Uint32),
      int Function(Pointer<Char>, int)
    >('chmod');
final _chmodDarwin = DynamicLibrary.process()
    .lookupFunction<
      Int Function(Pointer<Char>, Uint16),
      int Function(Pointer<Char>, int)
    >('chmod');
