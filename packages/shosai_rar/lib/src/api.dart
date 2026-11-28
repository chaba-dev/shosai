/// Public surface of the clean-room RAR reader.
///
/// The format and behavior contract lives in `docs/format-spec.md`.
library;

export 'archive.dart' show RarArchive;
export 'entry.dart' show RarEntry;
export 'errors.dart';
export 'types.dart' show RarByteSource, RarBytes, RarFormat, RarLimits;
