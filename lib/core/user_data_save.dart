import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';

const _channel = MethodChannel('dev.shosai/user_data_save');
const _fileName = 'shosai-user-data.json';
const _stagePrefix = '.shosai-user-export-';

bool get _mobile => Platform.isAndroid || Platform.isIOS;

/// Runs once at mobile app startup, before any picker can own a stage.
Future<void> reclaimUserDataExports() async {
  if (!_mobile) return;
  try {
    final cache = await getTemporaryDirectory();
    await for (final entry in cache.list(followLinks: false)) {
      if (entry is Directory &&
          entry.path.startsWith(
            '${cache.path}${Platform.pathSeparator}$_stagePrefix',
          )) {
        try {
          await entry.delete(recursive: true);
        } on FileSystemException {
          // A purge or a failed cleanup must not prevent startup.
        }
      }
    }
  } on FileSystemException {
    // The OS may already have purged the cache.
  } on MissingPlatformDirectoryException {
    // No cache has been allocated yet.
  }
}

/// The staging file stays private. Only a destination chosen in the system
/// picker gets a copy, and cancellation is not an error.
Future<bool> saveUserData(Future<void> Function(String) write) async {
  final location = _mobile
      ? null
      : await getSaveLocation(suggestedName: _fileName);
  if (!_mobile && location == null) return false;
  final cache = _mobile ? await getTemporaryDirectory() : Directory.systemTemp;
  final directory = await cache.createTemp(_stagePrefix);
  final file = File('${directory.path}/$_fileName');
  try {
    await write(file.path);
    if (location == null) {
      return await _channel.invokeMethod<bool>('save', file.path) ?? false;
    }
    await _publishDesktop(file.path, location.path);
    return true;
  } finally {
    await directory.delete(recursive: true);
  }
}

Future<void> _publishDesktop(
  String snapshot,
  String destination,
) => Isolate.run(
  () => using((arena) {
    // A Flatpak SaveFile grant permits a sibling file, not a directory.
    // Never reopen its name for writing: the parent may be shared.
    final parent = File(destination).parent.path;
    final template = '$parent/${_stagePrefix}XXXXXX'.toNativeUtf8(
      allocator: arena,
    );
    final fd = _mkstemp(template.cast()); // Exclusive, owner-only.
    if (fd < 0) throw const FileSystemException('Cannot create export stage');
    final stage = File(template.toDartString());
    var published = false;
    try {
      try {
        final input = File(snapshot).openSync();
        try {
          const chunkSize = 64 * 1024;
          final buffer = arena<Uint8>(chunkSize);
          final bytes = buffer.asTypedList(chunkSize);
          int count;
          while ((count = input.readIntoSync(bytes)) != 0) {
            for (var offset = 0; offset < count;) {
              final written = _write(fd, buffer + offset, count - offset);
              if (written <= 0) {
                throw const FileSystemException('Cannot write export stage');
              }
              offset += written;
            }
          }
        } finally {
          input.closeSync();
        }
      } finally {
        if (_close(fd) != 0) {
          throw const FileSystemException('Cannot close export stage');
        }
      }
      stage.renameSync(destination);
      published = true;
    } finally {
      if (!published) {
        try {
          stage.deleteSync();
        } on FileSystemException {
          // Preserve the original write or rename failure.
        }
      }
    }
  }),
);

final _mkstemp = DynamicLibrary.process()
    .lookupFunction<Int Function(Pointer<Char>), int Function(Pointer<Char>)>(
      'mkstemp',
    );
final _close = DynamicLibrary.process()
    .lookupFunction<Int Function(Int), int Function(int)>('close');
final _write = DynamicLibrary.process()
    .lookupFunction<
      IntPtr Function(Int, Pointer<Uint8>, Size),
      int Function(int, Pointer<Uint8>, int)
    >('write');
