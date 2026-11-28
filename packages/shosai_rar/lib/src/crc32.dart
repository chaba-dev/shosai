import 'dart:typed_data';

/// Reflected IEEE CRC-32 with polynomial `0xEDB88320`, initial value
/// `0xFFFFFFFF`, and final XOR `0xFFFFFFFF`.
int crc32Of(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc = _table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

final Uint32List _table = _buildTable();

Uint32List _buildTable() {
  final table = Uint32List(256);
  for (var index = 0; index < table.length; index++) {
    var value = index;
    for (var bit = 0; bit < 8; bit++) {
      value = (value & 1) != 0 ? 0xEDB88320 ^ (value >> 1) : value >> 1;
    }
    table[index] = value;
  }
  return table;
}
