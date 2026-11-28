/// Errors raised while opening or reading a RAR archive.
///
/// The hierarchy mirrors the failure classes in the reader contract: bad
/// structure is a format error, a valid but unimplemented feature is
/// unsupported, a checksum or truncation failure is corruption, a missing or
/// wrong password is a password error, and an admission limit is a limit
/// error.
sealed class RarException implements Exception {
  const RarException(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The input is not a RAR archive, or its structure cannot be valid.
class RarFormatException extends RarException {
  const RarFormatException(super.message);
}

/// The archive uses a feature this reader does not implement.
class RarUnsupportedException extends RarException {
  const RarUnsupportedException(super.message);
}

/// A checksum, size, or truncation check failed.
class RarCorruptException extends RarException {
  const RarCorruptException(super.message);
}

/// A password is required or does not match.
class RarPasswordException extends RarException {
  const RarPasswordException(super.message);
}

/// An archive would exceed an admission limit.
class RarLimitException extends RarException {
  const RarLimitException(super.message);
}
