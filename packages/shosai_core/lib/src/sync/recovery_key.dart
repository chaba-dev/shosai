import 'dart:typed_data';

/// Accepted RFD 11 recovery text; vectors still NOT FROZEN: 256 bits in 52 Crockford Base32
/// symbols, then 6 Bech32m checksum symbols. Thirteen groups of four data
/// symbols, then one group of six. No secrets are removed to fit the text.
///
/// Alphabet: 0123456789ABCDEFGHJKMNPQRSTVWXYZ. Accept lowercase and O→0,
/// I/L→1, ASCII spaces/newlines and hyphens. Reject all other characters.
/// Four zero padding bits must be canonical. Bech32m polymod (BIP 350),
/// with the expanded HRP "shosai" used internally, detects up to four symbol
/// substitutions in this 58-symbol code; it is a typo check, not authentication.
/// There is no displayed HRP, Bech32 separator or Bitcoin address here.
abstract final class RecoveryKeyText {
  static const alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const _generators = [
    0x3b6a57b2,
    0x26508e6d,
    0x1ea119fa,
    0x3d4233dd,
    0x2a1462b3,
  ];

  static String encode(List<int> key) {
    if (key.length != 32) throw ArgumentError('Recovery key must be 32 bytes');
    final values = <int>[];
    var buffer = 0;
    var bits = 0;
    for (final byte in key) {
      RangeError.checkValueInInterval(byte, 0, 255);
      buffer = ((buffer << 8) | byte) & 0xffff;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        values.add((buffer >> bits) & 31);
      }
    }
    if (bits > 0) values.add((buffer << (5 - bits)) & 31);
    final check = _polymod([...values, 0, 0, 0, 0, 0, 0]) ^ 0x2bc830a3;
    final data = values.map((v) => alphabet[v]).join();
    final suffix = List.generate(
      6,
      (i) => alphabet[(check >> (5 * (5 - i))) & 31],
    ).join();
    return [
      ...List.generate(13, (i) => data.substring(i * 4, i * 4 + 4)),
      suffix,
    ].join('-');
  }

  /// Validates length, alphabet, checksum and padding before returning any key.
  /// A mistyped key is rejected locally, before trying the locked copy.
  static Uint8List decode(String text) {
    if (text.codeUnits.any((c) => c > 127)) {
      throw const FormatException('Recovery key must be ASCII');
    }
    final compact = text
        .toUpperCase()
        .replaceAll(RegExp(r'[ \r\n\t-]'), '')
        .replaceAll('O', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1');
    if (compact.length != 58) {
      throw const FormatException('Recovery key length');
    }
    final values = compact.split('').map(alphabet.indexOf).toList();
    if (values.contains(-1) ||
        _polymod(values) != 0x2bc830a3 ||
        (values[51] & 15) != 0) {
      throw const FormatException('Recovery key check failed');
    }
    final bytes = <int>[];
    var buffer = 0;
    var bits = 0;
    for (final value in values.take(52)) {
      buffer = ((buffer << 5) | value) & 0xffff;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add((buffer >> bits) & 255);
      }
    }
    return Uint8List.fromList(bytes);
  }

  static int _polymod(List<int> values) {
    final hrp = 'shosai'.codeUnits;
    var check = 1;
    for (final value in [
      ...hrp.map((c) => c >> 5),
      0,
      ...hrp.map((c) => c & 31),
      ...values,
    ]) {
      final top = check >> 25;
      check = ((check & 0x1ffffff) << 5) ^ value;
      for (var i = 0; i < 5; i++) {
        if (((top >> i) & 1) != 0) check ^= _generators[i];
      }
    }
    return check;
  }
}
