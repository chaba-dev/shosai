// The benchmark reaches the bundled libcrypto that `shosai_core` already
// ships, without adding a dependency to the application for a measurement.
// ignore_for_file: depend_on_referenced_packages

/// Chunked authenticated encryption with one cipher context per file.
///
/// The package's `Aead.seal` fetches the cipher, builds a context and copies
/// the bytes for every call. A file is thousands of chunks under one key, so
/// this keeps the key schedule and the native buffers for the whole file and
/// changes only the nonce per chunk. It stands in for the loop a stored book
/// would use; the wire format is not settled here.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:openssl3/openssl3.dart' as ssl;

/// The nonce for chunk [index]: a per-file random prefix, the chunk counter,
/// and a final-chunk flag, so chunks cannot be reordered, dropped from the
/// end, or moved between files that use different prefixes.
Uint8List chunkNonce(Uint8List prefix, int index, {required bool last}) {
  if (prefix.length != ChunkCipher.noncePrefixBytes) {
    throw ArgumentError.value(prefix.length, 'prefix', 'needs 7 bytes');
  }
  final nonce = Uint8List(ChunkCipher.nonceBytes)..setAll(0, prefix);
  ByteData.sublistView(nonce).setUint32(ChunkCipher.noncePrefixBytes, index);
  nonce[ChunkCipher.nonceBytes - 1] = last ? 1 : 0;
  return nonce;
}

final class ChunkCipher {
  static const tagBytes = 16;
  static const nonceBytes = 12;
  static const noncePrefixBytes = 7;

  /// OpenSSL algorithm name: `AES-256-GCM` or `ChaCha20-Poly1305`.
  final String algorithm;

  /// Plaintext bytes per chunk; the last chunk of a file may be shorter.
  final int chunkBytes;

  final int _headerBytes;
  final Pointer<ssl.EVP_CIPHER_CTX> _sealing;
  final Pointer<ssl.EVP_CIPHER_CTX> _opening;
  final Pointer<UnsignedChar> _input;
  final Pointer<UnsignedChar> _output;
  final Pointer<UnsignedChar> _nonce;
  final Pointer<UnsignedChar> _header;
  final Pointer<Int> _produced;
  var _disposed = false;

  /// Native memory the caller fills before [seal] (plaintext) or [open]
  /// (ciphertext followed by its tag). Reading a file straight into it saves
  /// a copy.
  late final Uint8List input = _input.cast<Uint8>().asTypedList(
    chunkBytes + tagBytes,
  );

  /// Native memory holding the result of the last [seal] (ciphertext followed
  /// by its tag) or [open] (plaintext).
  late final Uint8List output = _output.cast<Uint8>().asTypedList(
    chunkBytes + tagBytes,
  );

  ChunkCipher._(
    this.algorithm,
    this.chunkBytes,
    this._headerBytes,
    this._sealing,
    this._opening,
    this._input,
    this._output,
    this._nonce,
    this._header,
    this._produced,
  );

  /// [noncePrefix] is 7 random bytes for this file. [header] is authenticated
  /// with every chunk and never encrypted, as a key version and file id would
  /// be.
  factory ChunkCipher(
    String algorithm, {
    required Uint8List key,
    required Uint8List noncePrefix,
    required Uint8List header,
    required int chunkBytes,
  }) {
    if (key.length != 32) {
      throw ArgumentError.value(key.length, 'key', 'needs 32 bytes');
    }
    if (noncePrefix.length != noncePrefixBytes) {
      throw ArgumentError.value(noncePrefix.length, 'noncePrefix', '7 bytes');
    }
    if (header.isEmpty || chunkBytes <= 0) {
      throw ArgumentError('header and chunkBytes must not be empty');
    }
    ssl.initNoConfig();
    final sealing = ssl.EVP_CIPHER_CTX_new();
    final opening = ssl.EVP_CIPHER_CTX_new();
    final cipher = ChunkCipher._(
      algorithm,
      chunkBytes,
      header.length,
      sealing,
      opening,
      calloc<UnsignedChar>(chunkBytes + tagBytes),
      calloc<UnsignedChar>(chunkBytes + tagBytes),
      calloc<UnsignedChar>(nonceBytes),
      calloc<UnsignedChar>(header.length),
      calloc<Int>(),
    );
    try {
      if (sealing == nullptr || opening == nullptr) {
        throw ssl.OpenSSLException.drain('EVP_CIPHER_CTX_new');
      }
      cipher._nonce
          .cast<Uint8>()
          .asTypedList(nonceBytes)
          .setAll(0, noncePrefix);
      cipher._header.cast<Uint8>().asTypedList(header.length).setAll(0, header);
      cipher._setKey(key);
      return cipher;
    } catch (_) {
      cipher.dispose();
      rethrow;
    }
  }

  void _setKey(Uint8List key) => using((arena) {
    final name = algorithm.toNativeUtf8(allocator: arena).cast<Char>();
    final fetched = ssl.EVP_CIPHER_fetch(nullptr, name, nullptr);
    if (fetched == nullptr) {
      throw ssl.OpenSSLException.drain('EVP_CIPHER_fetch($algorithm)');
    }
    final nativeKey = calloc<UnsignedChar>(key.length);
    try {
      nativeKey.cast<Uint8>().asTypedList(key.length).setAll(0, key);
      // Cipher first so the nonce length can be set, then the key. Later
      // calls pass only the nonce and keep this key schedule.
      ssl.checkOne(
        ssl.EVP_EncryptInit_ex2(_sealing, fetched, nullptr, nullptr, nullptr),
        'EVP_EncryptInit_ex2',
      );
      ssl.checkOne(
        ssl.EVP_DecryptInit_ex2(_opening, fetched, nullptr, nullptr, nullptr),
        'EVP_DecryptInit_ex2',
      );
      for (final context in [_sealing, _opening]) {
        ssl.checkOne(
          ssl.EVP_CIPHER_CTX_ctrl(
            context,
            ssl.EVP_CTRL_AEAD_SET_IVLEN,
            nonceBytes,
            nullptr,
          ),
          'EVP_CIPHER_CTX_ctrl(SET_IVLEN)',
        );
      }
      ssl.checkOne(
        ssl.EVP_EncryptInit_ex2(_sealing, nullptr, nativeKey, nullptr, nullptr),
        'EVP_EncryptInit_ex2(key)',
      );
      ssl.checkOne(
        ssl.EVP_DecryptInit_ex2(_opening, nullptr, nativeKey, nullptr, nullptr),
        'EVP_DecryptInit_ex2(key)',
      );
    } finally {
      ssl.OPENSSL_cleanse(nativeKey.cast(), key.length);
      calloc.free(nativeKey);
      ssl.EVP_CIPHER_free(fetched);
    }
  });

  void _setNonce(int index, bool last) {
    final nonce = _nonce.cast<Uint8>();
    nonce[noncePrefixBytes] = (index >> 24) & 0xff;
    nonce[noncePrefixBytes + 1] = (index >> 16) & 0xff;
    nonce[noncePrefixBytes + 2] = (index >> 8) & 0xff;
    nonce[noncePrefixBytes + 3] = index & 0xff;
    nonce[nonceBytes - 1] = last ? 1 : 0;
  }

  /// Seals the first [length] bytes of [input] as chunk [index]. Returns the
  /// number of bytes now in [output]: the ciphertext and its tag.
  int seal(int index, int length, {required bool last}) {
    RangeError.checkValueInInterval(length, 0, chunkBytes, 'length');
    _setNonce(index, last);
    ssl.checkOne(
      ssl.EVP_EncryptInit_ex2(_sealing, nullptr, nullptr, _nonce, nullptr),
      'EVP_EncryptInit_ex2(nonce)',
    );
    ssl.checkOne(
      ssl.EVP_EncryptUpdate(
        _sealing,
        nullptr,
        _produced,
        _header,
        _headerBytes,
      ),
      'EVP_EncryptUpdate(header)',
    );
    ssl.checkOne(
      ssl.EVP_EncryptUpdate(_sealing, _output, _produced, _input, length),
      'EVP_EncryptUpdate',
    );
    final produced = _produced.value;
    ssl.checkOne(
      ssl.EVP_EncryptFinal_ex(_sealing, _output + produced, _produced),
      'EVP_EncryptFinal_ex',
    );
    if (produced + _produced.value != length) {
      throw StateError('$algorithm produced an unexpected ciphertext length');
    }
    ssl.checkOne(
      ssl.EVP_CIPHER_CTX_ctrl(
        _sealing,
        ssl.EVP_CTRL_AEAD_GET_TAG,
        tagBytes,
        (_output + length).cast(),
      ),
      'EVP_CIPHER_CTX_ctrl(GET_TAG)',
    );
    return length + tagBytes;
  }

  /// Opens the first [sealedLength] bytes of [input] as chunk [index].
  /// Returns the number of plaintext bytes now in [output], or -1 when the
  /// chunk does not authenticate; [output] must not be used then.
  int open(int index, int sealedLength, {required bool last}) {
    RangeError.checkValueInInterval(
      sealedLength,
      tagBytes,
      chunkBytes + tagBytes,
      'sealedLength',
    );
    final length = sealedLength - tagBytes;
    _setNonce(index, last);
    ssl.checkOne(
      ssl.EVP_DecryptInit_ex2(_opening, nullptr, nullptr, _nonce, nullptr),
      'EVP_DecryptInit_ex2(nonce)',
    );
    ssl.checkOne(
      ssl.EVP_DecryptUpdate(
        _opening,
        nullptr,
        _produced,
        _header,
        _headerBytes,
      ),
      'EVP_DecryptUpdate(header)',
    );
    ssl.checkOne(
      ssl.EVP_DecryptUpdate(_opening, _output, _produced, _input, length),
      'EVP_DecryptUpdate',
    );
    final produced = _produced.value;
    ssl.checkOne(
      ssl.EVP_CIPHER_CTX_ctrl(
        _opening,
        ssl.EVP_CTRL_AEAD_SET_TAG,
        tagBytes,
        (_input + length).cast(),
      ),
      'EVP_CIPHER_CTX_ctrl(SET_TAG)',
    );
    if (ssl.EVP_DecryptFinal_ex(_opening, _output + produced, _produced) != 1) {
      ssl.ERR_clear_error();
      return -1;
    }
    return length;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // Freeing a context wipes its key schedule; the buffers held plaintext.
    ssl.EVP_CIPHER_CTX_free(_sealing);
    ssl.EVP_CIPHER_CTX_free(_opening);
    ssl.OPENSSL_cleanse(_input.cast(), chunkBytes + tagBytes);
    ssl.OPENSSL_cleanse(_output.cast(), chunkBytes + tagBytes);
    calloc.free(_input);
    calloc.free(_output);
    calloc.free(_nonce);
    calloc.free(_header);
    calloc.free(_produced);
  }
}
