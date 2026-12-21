/// The RAR decoder and its solid-stream state live off the UI isolate.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:shosai_rar/shosai_rar.dart';

import 'limits.dart';

typedef RarComicEntry = ({
  String name,
  int size,
  int packedSize,
  int? crc32,
  bool directory,
  bool encrypted,
});

/// Owns one decoder worker. The input is a file path or an in-memory archive.
final class RarComicReader {
  RarComicReader._() {
    _replies.listen((message) {
      if (message == null) {
        _fail(const CbzFormatError('The comic decoder has closed.'));
        _replies.close();
        _exited.complete();
      } else if (message case (final int id, final Object result)) {
        _pending.remove(id)?.complete(result);
      } else if (message case (
        final int id,
        final Object error,
        final StackTrace stack,
      )) {
        _pending.remove(id)?.completeError(error, stack);
      } else {
        _fail(const CbzFormatError('The comic decoder stopped unexpectedly.'));
      }
    });
  }

  final _replies = ReceivePort();
  final _pending = <int, Completer<Object>>{};
  final _exited = Completer<void>();
  late final Isolate _isolate;
  SendPort? _commands;
  late final List<RarComicEntry> entries;
  late final bool isMultiVolume;
  var _next = 0;
  var _closed = false;

  static Future<RarComicReader> open(
    Object input,
    int size,
    CbzLimits limits,
  ) async {
    final reader = RarComicReader._();
    final ready = reader._response(0);
    try {
      reader._isolate = await Isolate.spawn(
        _run,
        (input, size, limits, reader._replies.sendPort),
        onExit: reader._replies.sendPort,
        onError: reader._replies.sendPort,
      );
    } catch (_) {
      reader._replies.close();
      // No worker owns any resources if spawning failed.
      reader._pending.remove(0)?.complete(false);
      rethrow;
    }
    try {
      final (commands, entries, isMultiVolume) =
          await ready as (SendPort, List<RarComicEntry>, bool);
      reader._commands = commands;
      reader.entries = entries;
      reader.isMultiVolume = isMultiVolume;
      return reader;
    } catch (_) {
      await reader.close();
      rethrow;
    }
  }

  Future<Object> _response(int id) {
    final result = Completer<Object>();
    _pending[id] = result;
    // A malformed stream must not strand a worker or an open document.
    return result.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        const error = CbzLimitError('The comic took too long to decode.');
        _fail(error);
        _isolate.kill(priority: Isolate.immediate);
        throw error;
      },
    );
  }

  Future<Uint8List> read(int index) async {
    if (_closed) throw const CbzFormatError('The comic archive is closed.');
    final id = ++_next;
    final response = _response(id);
    _commands!.send((id, index));
    return (await response as TransferableTypedData)
        .materialize()
        .asUint8List();
  }

  void _fail(Object error) {
    _closed = true;
    for (final pending in _pending.values) {
      pending.completeError(error);
    }
    _pending.clear();
  }

  Future<void> close() async {
    if (!_closed) {
      _fail(const CbzFormatError('The comic archive is closed.'));
      final commands = _commands;
      if (commands == null) {
        _isolate.kill(priority: Isolate.immediate);
      } else {
        commands.send(null);
      }
    }
    await _exited.future.timeout(
      const Duration(seconds: 1),
      onTimeout: () {
        _isolate.kill(priority: Isolate.immediate);
      },
    );
    await _exited.future;
  }
}

Future<void> _run((Object, int, CbzLimits, SendPort) request) async {
  final (input, size, limits, reply) = request;
  RandomAccessFile? file;
  final commands = ReceivePort();
  try {
    final RarByteSource source;
    if (input is String) {
      file = File(input).openSync();
      if (file.lengthSync() != size) {
        throw const CbzFormatError('The comic changed while it was opened.');
      }
      source = _RarFile(file, size);
    } else {
      source = RarBytes(
        (input as TransferableTypedData).materialize().asUint8List(),
      );
    }
    final indexedSource = _IndexBudget(source, limits.maxDirectoryBytes);
    final archive = RarArchive.open(
      [indexedSource],
      limits: RarLimits(
        maxEntries: limits.maxEntries,
        maxEntryBytes: limits.maxEntryBytes,
        maxTotalBytes: limits.maxTotalUncompressedBytes,
        maxPackedBytes: limits.maxArchiveBytes,
        maxHeaderBytes: limits.maxDirectoryBytes,
      ),
    );
    indexedSource.remaining = null;
    if (archive.isEncrypted) throw const CbzProtectedError();
    for (final entry in archive.entries) {
      if (!entry.isDirectory &&
          entry.size >
              (entry.packedSize < 1 ? 1 : entry.packedSize) *
                  limits.maxCompressionRatio) {
        throw const CbzLimitError(
          'The comic exceeds the compression ratio limit.',
        );
      }
    }
    reply.send((
      0,
      (
        commands.sendPort,
        <RarComicEntry>[
          for (final entry in archive.entries)
            (
              name: entry.name,
              size: entry.size,
              packedSize: entry.packedSize,
              crc32: entry.crc32,
              directory: entry.isDirectory,
              encrypted: entry.isEncrypted,
            ),
        ],
        archive.isMultiVolume,
      ),
    ));
    await for (final message in commands) {
      if (message == null) break;
      final (id, index) = message as (int, int);
      try {
        final bytes = archive.entries[index].read();
        reply.send((id, TransferableTypedData.fromList([bytes])));
      } catch (error, stack) {
        reply.send((id, _comicError(error), stack));
      }
    }
  } catch (error, stack) {
    reply.send((0, _comicError(error), stack));
  } finally {
    commands.close();
    file?.closeSync();
  }
}

Object _comicError(Object error) => switch (error) {
  RarPasswordException() => const CbzProtectedError(),
  RarLimitException(:final message) => CbzLimitError(message),
  RarException(:final message) => CbzFormatError(message),
  FileSystemException() => CbzFormatError('The comic cannot be read: $error'),
  _ => error,
};

/// Bound all index reads together, not just the largest individual header.
final class _IndexBudget implements RarByteSource {
  _IndexBudget(this.source, this.remaining);

  final RarByteSource source;
  int? remaining;

  @override
  int get length => source.length;

  @override
  Uint8List read(int offset, int length) {
    if (remaining case final budget?) {
      if (length > budget) {
        throw const RarLimitException(
          'The comic index exceeds its byte limit.',
        );
      }
      remaining = budget - length;
    }
    return source.read(offset, length);
  }
}

final class _RarFile implements RarByteSource {
  _RarFile(this.file, this.length);

  final RandomAccessFile file;
  @override
  final int length;

  @override
  Uint8List read(int offset, int length) {
    RangeError.checkValidRange(offset, offset + length, this.length);
    file.setPositionSync(offset);
    final bytes = file.readSync(length);
    if (bytes.length != length) {
      throw const RarCorruptException('The comic archive ends early.');
    }
    return bytes;
  }
}
