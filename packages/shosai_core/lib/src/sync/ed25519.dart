import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:openssl3/openssl3.dart' as ssl;

/// Pure Ed25519 (RFC 8032), not Ed25519ph or Ed25519ctx. Private keys are
/// 32-byte seeds, public keys 32 bytes, signatures 64 bytes. Uses the app's
/// bundled OpenSSL and its one-shot, null-digest API, like its ML-DSA wrapper.
abstract final class Ed25519 {
  static Uint8List publicKeyOf(List<int> seed) =>
      _withKey(seed, true, (arena, key) {
        final length = arena<Size>()..value = 32;
        final out = arena<UnsignedChar>(32);
        ssl.checkOne(
          ssl.EVP_PKEY_get_raw_public_key(key, out, length),
          'EVP_PKEY_get_raw_public_key(Ed25519)',
        );
        return Uint8List.fromList(out.cast<Uint8>().asTypedList(length.value));
      });

  static Uint8List sign(List<int> seed, List<int> message) =>
      _withKey(seed, true, (arena, key) {
        final md = ssl.checkNotNull(ssl.EVP_MD_CTX_new(), 'EVP_MD_CTX_new');
        arena.onReleaseAll(() => ssl.EVP_MD_CTX_free(md));
        ssl.checkOne(
          ssl.EVP_DigestSignInit(md, nullptr, nullptr, nullptr, key),
          'EVP_DigestSignInit(Ed25519)',
        );
        final length = arena<Size>()..value = 64;
        final out = arena<UnsignedChar>(64);
        ssl.checkOne(
          ssl.EVP_DigestSign(
            md,
            out,
            length,
            _bytes(arena, message),
            message.length,
          ),
          'EVP_DigestSign(Ed25519)',
        );
        return Uint8List.fromList(out.cast<Uint8>().asTypedList(length.value));
      });

  /// A malformed signature is false; a wrong-sized public key is an argument
  /// error. OpenSSL setup failures throw rather than masquerading as forgery.
  static bool verify(
    List<int> publicKey,
    List<int> message,
    List<int> signature,
  ) {
    if (publicKey.length != 32) {
      throw ArgumentError('Ed25519 key must be 32 bytes');
    }
    if (signature.length != 64) return false;
    return _withKey(publicKey, false, (arena, key) {
      final md = ssl.checkNotNull(ssl.EVP_MD_CTX_new(), 'EVP_MD_CTX_new');
      arena.onReleaseAll(() => ssl.EVP_MD_CTX_free(md));
      ssl.checkOne(
        ssl.EVP_DigestVerifyInit(md, nullptr, nullptr, nullptr, key),
        'EVP_DigestVerifyInit(Ed25519)',
      );
      final result = ssl.EVP_DigestVerify(
        md,
        _bytes(arena, signature),
        signature.length,
        _bytes(arena, message),
        message.length,
      );
      if (result == 1) return true;
      if (result == 0) {
        ssl.ERR_clear_error();
        return false;
      }
      throw ssl.OpenSSLException.drain('EVP_DigestVerify(Ed25519)');
    });
  }

  static T _withKey<T>(
    List<int> bytes,
    bool secret,
    T Function(Arena, Pointer<ssl.EVP_PKEY>) body,
  ) {
    if (bytes.length != 32) throw ArgumentError('Ed25519 key must be 32 bytes');
    ssl.initNoConfig();
    return using((arena) {
      // Wipe before freeing independently of Arena's callback ordering.
      final native = calloc<UnsignedChar>(32);
      native.cast<Uint8>().asTypedList(32).setAll(0, bytes);
      arena.onReleaseAll(() {
        ssl.OPENSSL_cleanse(native.cast(), 32);
        calloc.free(native);
      });
      final name = 'ED25519'.toNativeUtf8(allocator: arena).cast<Char>();
      final key = ssl.checkNotNull(
        secret
            ? ssl.EVP_PKEY_new_raw_private_key_ex(
                nullptr,
                name,
                nullptr,
                native,
                32,
              )
            : ssl.EVP_PKEY_new_raw_public_key_ex(
                nullptr,
                name,
                nullptr,
                native,
                32,
              ),
        'EVP_PKEY_new_raw_key(Ed25519)',
      );
      arena.onReleaseAll(() => ssl.EVP_PKEY_free(key));
      return body(arena, key);
    });
  }

  static Pointer<UnsignedChar> _bytes(Arena arena, List<int> bytes) {
    final out = arena<UnsignedChar>(bytes.isEmpty ? 1 : bytes.length);
    out.cast<Uint8>().asTypedList(bytes.length).setAll(0, bytes);
    return out;
  }
}
