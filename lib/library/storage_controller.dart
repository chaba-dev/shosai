/// Settings' Storage section: this device's automatic download limit, the
/// removal of downloads left unread, and the space downloads take now.
library;

import 'package:flutter/foundation.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_flutter/core/download_storage.dart';

sealed class StorageMessage {
  const StorageMessage();
}

/// Reads the settings and the space used, as when Settings opens or after
/// something else, such as disconnecting a source, removed downloads.
final class StorageRefreshed extends StorageMessage {
  const StorageRefreshed();
}

/// Tries the change that failed again, then reads back; with no failed
/// change it only reads.
final class StorageRetried extends StorageMessage {
  const StorageRetried();
}

/// Chooses one of [downloadLimits].
final class StorageLimitChanged extends StorageMessage {
  const StorageLimitChanged(this.limit);
  final int limit;
}

final class StorageRemoveUnreadChanged extends StorageMessage {
  const StorageRemoveUnreadChanged(this.remove);
  final bool remove;
}

/// A read of the settings and space used finished; [storage] is null when it
/// failed.
final class _StorageRead extends StorageMessage {
  const _StorageRead(this.revision, this.storage);
  final int revision;
  final DownloadStorage? storage;
}

/// Saving the limit finished.
final class _LimitSaved extends StorageMessage {
  const _LimitSaved(this.revision, {required this.saved});
  final int revision;
  final bool saved;
}

/// Saving the unread removal switch finished.
final class _RemoveUnreadSaved extends StorageMessage {
  const _RemoveUnreadSaved(this.revision, {required this.saved});
  final int revision;
  final bool saved;
}

@immutable
final class StorageModel {
  const StorageModel({this.storage, this.failed = false});

  /// What was last read back, with a change being saved already applied;
  /// null until it first loads.
  final DownloadStorage? storage;

  /// Whether a change could not be saved, or the settings could not be read.
  final bool failed;
}

/// A change shows at once and saves; each setting keeps the outcome of its
/// own latest change, so a read or a change to the other setting never hides
/// a failure. A failed change shows what is actually saved until Retry saves
/// it again or a newer change to that setting replaces it. Each completed
/// change reads the settings and space used back; only the latest read is
/// applied.
final class StorageController extends ChangeNotifier {
  StorageController(this._host);

  final DownloadStorageHost _host;
  StorageModel _model = const StorageModel();
  bool _closed = false;

  /// What was last read back, with completed changes applied.
  DownloadStorage? _saved;
  int _readRevision = 0;
  bool _readFailed = false;

  int _limitRevision = 0;
  int? _limitPending;
  int? _limitFailed;

  int _removeRevision = 0;
  bool? _removePending;
  bool? _removeFailed;

  StorageModel get model => _model;

  void dispatch(StorageMessage message) {
    if (_closed) return;
    switch (message) {
      case StorageRefreshed():
        _read();
      case StorageRetried():
        final limit = _limitFailed, remove = _removeFailed;
        if (limit != null) _saveLimit(limit);
        if (remove != null) _saveRemoveUnread(remove);
        if (limit == null && remove == null) _read();
      case StorageLimitChanged(:final limit):
        _saveLimit(limit);
      case StorageRemoveUnreadChanged(:final remove):
        _saveRemoveUnread(remove);
      case _StorageRead(:final revision, :final storage):
        if (revision != _readRevision) return;
        _readFailed = storage == null;
        _saved = storage ?? _saved;
        _emit();
      case _LimitSaved(:final revision, :final saved):
        if (revision != _limitRevision) return;
        final limit = _limitPending!;
        _limitPending = null;
        if (saved) {
          if (_saved case final storage?) {
            _saved = (
              limit: limit,
              removeUnread: storage.removeUnread,
              used: storage.used,
            );
          }
        } else {
          _limitFailed = limit;
        }
        _emit();
        _read();
      case _RemoveUnreadSaved(:final revision, :final saved):
        if (revision != _removeRevision) return;
        final remove = _removePending!;
        _removePending = null;
        if (saved) {
          if (_saved case final storage?) {
            _saved = (
              limit: storage.limit,
              removeUnread: remove,
              used: storage.used,
            );
          }
        } else {
          _removeFailed = remove;
        }
        _emit();
        _read();
    }
  }

  void _saveLimit(int limit) {
    final revision = ++_limitRevision;
    _limitPending = limit;
    _limitFailed = null;
    _emit();
    () async {
      var saved = true;
      try {
        await _host.setDownloadLimit(limit);
      } on Object {
        saved = false;
      }
      dispatch(_LimitSaved(revision, saved: saved));
    }();
  }

  void _saveRemoveUnread(bool remove) {
    final revision = ++_removeRevision;
    _removePending = remove;
    _removeFailed = null;
    _emit();
    () async {
      var saved = true;
      try {
        await _host.setRemoveUnreadDownloads(remove);
      } on Object {
        saved = false;
      }
      dispatch(_RemoveUnreadSaved(revision, saved: saved));
    }();
  }

  void _read() {
    final revision = ++_readRevision;
    () async {
      DownloadStorage? storage;
      try {
        storage = await _host.downloadStorage();
      } on Object {
        storage = null;
      }
      dispatch(_StorageRead(revision, storage));
    }();
  }

  void _emit() {
    final saved = _saved;
    _model = StorageModel(
      storage: saved == null
          ? null
          : (
              limit: _limitPending ?? saved.limit,
              removeUnread: _removePending ?? saved.removeUnread,
              used: saved.used,
            ),
      failed: _readFailed || _limitFailed != null || _removeFailed != null,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
