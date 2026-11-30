/// The device's automatic downloads, for Settings' Storage section.
library;

import 'package:shosai_core/shosai_core.dart';

/// A bridge whose books are fetched from sources into [downloads].
abstract interface class DownloadStorageHost {
  BookFileCache get downloads;
}
