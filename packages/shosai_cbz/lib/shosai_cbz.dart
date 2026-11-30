/// Dart-owned CBZ and CBR reading for Shōsai: bounded indexing, natural page
/// order, ComicInfo.xml and image sizes. CBR uses the in-tree RAR decoder
/// off-isolate; the host decodes pixels. Close opened archives after use.
library;

export 'src/archive.dart';
export 'src/comic_info.dart';
export 'src/image_size.dart';
export 'src/limits.dart';
export 'src/natural_order.dart';
