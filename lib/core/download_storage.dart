/// The device's automatic downloads, for Settings' Storage section.
library;

import 'package:shosai_core/shosai_core.dart';

/// A bridge whose books are fetched from sources into a download cache. Its
/// operations are tracked, so closing the bridge waits for a change being
/// saved.
abstract interface class DownloadStorageHost {
  /// The chosen limit, whether unread downloads are removed, and the bytes
  /// automatic downloads take now.
  Future<DownloadStorage> downloadStorage();

  /// Chooses one of [downloadLimits].
  Future<void> setDownloadLimit(int limit);

  Future<void> setRemoveUnreadDownloads(bool remove);
}
