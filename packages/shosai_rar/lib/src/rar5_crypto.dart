/// RAR 5 password key derivation and data MACs.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'errors.dart';

/// Keys derived from one RAR 5 password, salt, and iteration exponent.
class Rar5Keys {
  const Rar5Keys({
    required this.key,
    required this.hashKey,
    required this.pswCheck,
  });

  final Uint8List key;
  final Uint8List hashKey;
  final Uint8List pswCheck;
}

/// Derives the AES key, hash key, and password-check value for RAR 5.
///
/// RAR continues the same PBKDF2 block for 16 iterations to derive each
/// supplementary value, rather than starting a new PBKDF2 block.
Rar5Keys deriveRar5Keys(String password, Uint8List salt, int lg2) {
  if (lg2 < 0 || lg2 > 24) {
    throw const RarUnsupportedException(
      'RAR5 password iteration exponent is out of range',
    );
  }
  final iterations = 1 << lg2;
  final passwordBytes = utf8.encode(password);
  final firstBlock = Uint8List.fromList([...salt, 0, 0, 0, 1]);
  final hmac = Hmac(sha256, passwordBytes);

  var u = hmac.convert(firstBlock).bytes;
  final function = Uint8List.fromList(u);
  Uint8List? key;
  Uint8List? hashKey;
  Uint8List? checkValue;

  for (var round = 1; ; round++) {
    if (round == iterations) key = Uint8List.fromList(function);
    if (round == iterations + 16) hashKey = Uint8List.fromList(function);
    if (round == iterations + 32) {
      checkValue = Uint8List.fromList(function);
      break;
    }
    u = hmac.convert(u).bytes;
    for (var index = 0; index < function.length; index++) {
      function[index] ^= u[index];
    }
  }

  final pswCheck = Uint8List(8);
  for (var index = 0; index < checkValue.length; index++) {
    pswCheck[index % pswCheck.length] ^= checkValue[index];
  }
  return Rar5Keys(key: key!, hashKey: hashKey!, pswCheck: pswCheck);
}

/// Whether [checksum] is the first four bytes of SHA-256([pswCheck]).
///
/// RAR 5 stores this checksum beside the password-check value so a damaged
/// verifier can be ignored instead of rejecting a valid password.
bool rar5PswCheckValid(Uint8List pswCheck, Uint8List checksum) {
  if (pswCheck.length != 8 || checksum.length != 4) return false;
  final digest = sha256.convert(pswCheck).bytes;
  for (var index = 0; index < checksum.length; index++) {
    if (digest[index] != checksum[index]) return false;
  }
  return true;
}

/// Computes the RAR 5 data MAC for a CRC-32 value.
int rar5Mac(int crc, Uint8List hashKey) {
  final raw = Uint8List(4)
    ..[0] = crc & 0xFF
    ..[1] = (crc >> 8) & 0xFF
    ..[2] = (crc >> 16) & 0xFF
    ..[3] = (crc >> 24) & 0xFF;
  final digest = Hmac(sha256, hashKey).convert(raw).bytes;
  var result = 0;
  for (var index = 0; index < digest.length; index++) {
    result ^= digest[index] << ((index & 3) * 8);
  }
  return result & 0xFFFFFFFF;
}
