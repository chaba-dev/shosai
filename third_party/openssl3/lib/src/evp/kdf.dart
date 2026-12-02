/// Key derivation over `EVP_KDF` (HKDF, RFC 5869).
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../capabilities.dart';
import '../errors.dart';
import '../third_party/openssl.g.dart' as ssl;
import 'bytes.dart';

abstract final class Hkdf {
  /// HKDF-Extract-and-Expand with [digest] (OpenSSL name, default SHA2-256).
  ///
  /// [salt] may be empty (RFC 5869 then uses a zero-filled salt), [info] may
  /// be empty. [length] is bounded by 255 × digest size.
  static Uint8List derive({
    required List<int> ikm,
    required int length,
    List<int> salt = const [],
    List<int> info = const [],
    String digest = 'SHA2-256',
  }) {
    RangeError.checkNotNegative(length, 'length');
    if (length == 0) return Uint8List(0);
    initNoConfig();
    return using((arena) {
      final kdf = checkNotNull(
        ssl.EVP_KDF_fetch(nullptr, cString(arena, 'HKDF'), nullptr),
        'EVP_KDF_fetch(HKDF)',
      );
      arena.onReleaseAll(() => ssl.EVP_KDF_free(kdf));
      final ctx = checkNotNull(ssl.EVP_KDF_CTX_new(kdf), 'EVP_KDF_CTX_new');
      arena.onReleaseAll(() => ssl.EVP_KDF_CTX_free(ctx));

      // Construct borrowed parameters directly. The builder would copy key
      // material into ordinary native memory not cleansed by OSSL_PARAM_free.
      // These buffers remain alive for derive and are wiped before release.
      final params = arena<ssl.OSSL_PARAM>(5);
      var count = 0;
      params[count++] = ssl.OSSL_PARAM_construct_utf8_string(
        cString(arena, 'digest'),
        cString(arena, digest),
        0,
      );
      params[count++] = ssl.OSSL_PARAM_construct_octet_string(
        cString(arena, 'key'),
        secretToNative(arena, ikm).cast(),
        ikm.length,
      );
      if (salt.isNotEmpty) {
        params[count++] = ssl.OSSL_PARAM_construct_octet_string(
          cString(arena, 'salt'),
          secretToNative(arena, salt).cast(),
          salt.length,
        );
      }
      if (info.isNotEmpty) {
        params[count++] = ssl.OSSL_PARAM_construct_octet_string(
          cString(arena, 'info'),
          secretToNative(arena, info).cast(),
          info.length,
        );
      }
      params[count] = ssl.OSSL_PARAM_construct_end();

      final out = secretBuffer(arena, length);
      checkOne(
        ssl.EVP_KDF_derive(ctx, out, length, params),
        'EVP_KDF_derive(HKDF)',
      );
      return fromNative(out, length);
    });
  }
}
