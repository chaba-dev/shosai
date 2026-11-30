/// Settings' Storage section: this device's automatic download limit, the
/// removal of downloads left unread, and the space downloads take now.
library;

import 'package:flutter/foundation.dart';
import 'package:shosai_core/shosai_core.dart';

sealed class StorageMessage {
  const StorageMessage();
}

/// Loads the settings and the space used; also retries after a failure.
final class StorageStarted extends StorageMessage {
  const StorageStarted();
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

final class _StorageLoaded extends StorageMessage {
  const _StorageLoaded(this.revision, this.storage);
  final int revision;

  /// Null when reading or saving failed.
  final DownloadStorage? storage;
}

@immutable
final class StorageModel {
  const StorageModel({this.storage, this.failed = false});

  /// Null until it first loads.
  final DownloadStorage? storage;

  /// Whether the last load or change failed; [storage] then shows what was
  /// last read, or the change that failed until it is read again.
  final bool failed;
}

/// A change shows at once and saves; its completion reads the settings and
/// space used back, and only the latest change's result is applied.
final class StorageController extends ChangeNotifier {
  StorageController(this._downloads);

  final BookFileCache _downloads;
  StorageModel _model = const StorageModel();
  int _revision = 0;
  bool _closed = false;

  StorageModel get model => _model;

  void dispatch(StorageMessage message) {
    if (_closed) return;
    final storage = _model.storage;
    switch (message) {
      case StorageStarted():
        _run(() async {});
      case StorageLimitChanged(:final limit):
        if (storage != null) {
          _emit(
            StorageModel(
              storage: (
                limit: limit,
                removeUnread: storage.removeUnread,
                used: storage.used,
              ),
            ),
          );
        }
        _run(() => _downloads.setLimit(limit));
      case StorageRemoveUnreadChanged(:final remove):
        if (storage != null) {
          _emit(
            StorageModel(
              storage: (
                limit: storage.limit,
                removeUnread: remove,
                used: storage.used,
              ),
            ),
          );
        }
        _run(() => _downloads.setRemoveUnread(remove));
      case _StorageLoaded():
        if (message.revision != _revision) return;
        _emit(
          StorageModel(
            storage: message.storage ?? storage,
            failed: message.storage == null,
          ),
        );
    }
  }

  void _run(Future<void> Function() change) {
    final revision = ++_revision;
    () async {
      DownloadStorage? storage;
      try {
        await change();
        storage = await _downloads.storage();
      } on Object {
        storage = null;
      }
      dispatch(_StorageLoaded(revision, storage));
    }();
  }

  void _emit(StorageModel model) {
    _model = model;
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
