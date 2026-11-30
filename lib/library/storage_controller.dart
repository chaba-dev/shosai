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

final class _StorageLoaded extends StorageMessage {
  const _StorageLoaded(
    this.revision,
    this.storage, {
    required this.change,
    required this.changeFailed,
  });
  final int revision;

  /// Null when reading back failed.
  final DownloadStorage? storage;

  /// The change this load followed, if any.
  final _StorageChange? change;
  final bool changeFailed;
}

/// A change to save: a limit or the unread removal switch.
typedef _StorageChange = ({int? limit, bool? removeUnread});

@immutable
final class StorageModel {
  const StorageModel({this.storage, this.failed = false});

  /// What was last read back, with a change being saved already applied;
  /// null until it first loads.
  final DownloadStorage? storage;

  /// Whether a change could not be saved, or the settings could not be read.
  final bool failed;
}

/// A change shows at once and saves; its completion reads the settings and
/// space used back, so a change that failed shows what is actually saved.
/// Only the latest operation's result is applied.
final class StorageController extends ChangeNotifier {
  StorageController(this._host);

  final DownloadStorageHost _host;
  StorageModel _model = const StorageModel();
  int _revision = 0;

  /// The revision of the latest change, whose outcome decides
  /// [_failedChange] even when a later read overtakes it.
  int _changeRevision = 0;
  _StorageChange? _failedChange;
  bool _closed = false;

  StorageModel get model => _model;

  void dispatch(StorageMessage message) {
    if (_closed) return;
    switch (message) {
      case StorageRefreshed():
        _run(null);
      case StorageRetried():
        _run(_failedChange);
      case StorageLimitChanged(:final limit):
        _run((limit: limit, removeUnread: null));
      case StorageRemoveUnreadChanged(:final remove):
        _run((limit: null, removeUnread: remove));
      case _StorageLoaded():
        if (message.change != null && message.revision == _changeRevision) {
          _failedChange = message.changeFailed ? message.change : null;
        }
        if (message.revision != _revision) return;
        _emit(
          StorageModel(
            storage: message.storage ?? _model.storage,
            failed: _failedChange != null || message.storage == null,
          ),
        );
    }
  }

  void _run(_StorageChange? change) {
    final revision = ++_revision;
    if (change != null) _changeRevision = revision;
    if ((_model.storage, change) case (final storage?, final change?)) {
      _emit(
        StorageModel(
          storage: (
            limit: change.limit ?? storage.limit,
            removeUnread: change.removeUnread ?? storage.removeUnread,
            used: storage.used,
          ),
          failed: _model.failed,
        ),
      );
    }
    () async {
      var changeFailed = false;
      if (change != null) {
        try {
          if (change.limit case final limit?) {
            await _host.setDownloadLimit(limit);
          }
          if (change.removeUnread case final remove?) {
            await _host.setRemoveUnreadDownloads(remove);
          }
        } on Object {
          changeFailed = true;
        }
      }
      DownloadStorage? storage;
      try {
        storage = await _host.downloadStorage();
      } on Object {
        storage = null;
      }
      dispatch(
        _StorageLoaded(
          revision,
          storage,
          change: change,
          changeFailed: changeFailed,
        ),
      );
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
