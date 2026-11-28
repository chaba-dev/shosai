import 'dart:typed_data';

import 'errors.dart';

/// A post-processing filter record from a RAR 5 compressed stream.
class Rar5Filter {
  const Rar5Filter({
    required this.start,
    required this.length,
    required this.type,
    required this.channels,
  });

  /// Offset of the filtered block inside the unpacked file.
  final int start;

  /// Number of bytes the filter processes.
  final int length;

  /// 0 delta, 1 E8, 2 E8/E9, 3 ARM.
  final int type;

  /// Channel count of the delta filter; one for the other filters.
  final int channels;
}

/// Applies a file's filter records to its raw decoded bytes, in order.
void applyRar5Filters(Uint8List data, List<Rar5Filter> filters) {
  for (final filter in filters) {
    if (filter.length == 0) continue;
    if (filter.start < 0 || filter.length > data.length - filter.start) {
      throw const RarCorruptException('a filter block lies outside its file');
    }
    switch (filter.type) {
      case 0:
        _delta(data, filter);
      case 1:
        _e8(data, filter, includeE9: false);
      case 2:
        _e8(data, filter, includeE9: true);
      case 3:
        _arm(data, filter);
      default:
        throw RarUnsupportedException(
          'filter type ${filter.type} is not supported',
        );
    }
  }
}

/// Undoes the per-channel delta transform.
void _delta(Uint8List data, Rar5Filter filter) {
  final end = filter.start + filter.length;
  // The encoded bytes are consumed channel by channel, so the source must be
  // a copy; reading the destination positions in place is only equivalent for
  // a single channel.
  final source = Uint8List.fromList(
    Uint8List.sublistView(data, filter.start, end),
  );
  var sourcePosition = 0;
  for (var channel = 0; channel < filter.channels; channel++) {
    var previous = 0;
    for (
      var position = filter.start + channel;
      position < end;
      position += filter.channels
    ) {
      previous = (previous - source[sourcePosition++]) & 0xFF;
      data[position] = previous;
    }
  }
}

/// Rewrites relative x86 call and jump targets, in place.
void _e8(Uint8List data, Rar5Filter filter, {required bool includeE9}) {
  final end = filter.start + filter.length;
  var position = filter.start;
  while (position + 4 < end) {
    final opcode = data[position];
    if (opcode != 0xE8 && !(includeE9 && opcode == 0xE9)) {
      position++;
      continue;
    }
    final addressPosition = position + 1;
    var address =
        data[addressPosition] |
        (data[addressPosition + 1] << 8) |
        (data[addressPosition + 2] << 16) |
        (data[addressPosition + 3] << 24);
    final offset = addressPosition % 0x1000000;
    if ((address & 0x80000000) != 0) {
      if (((address + offset) & 0x80000000) == 0) {
        address = (address + 0x1000000) & 0xFFFFFFFF;
      }
    } else {
      if (((address - 0x1000000) & 0x80000000) != 0) {
        address = (address - offset) & 0xFFFFFFFF;
      }
    }
    data[addressPosition] = address & 0xFF;
    data[addressPosition + 1] = (address >> 8) & 0xFF;
    data[addressPosition + 2] = (address >> 16) & 0xFF;
    data[addressPosition + 3] = (address >> 24) & 0xFF;
    position = addressPosition + 4;
  }
}

/// Rewrites ARM branch targets, in place.
void _arm(Uint8List data, Rar5Filter filter) {
  final end = filter.start + filter.length;
  for (var position = filter.start; position + 4 <= end; position += 4) {
    if (data[position + 3] != 0xEB) continue;
    var value =
        data[position] | (data[position + 1] << 8) | (data[position + 2] << 16);
    value = (value - position ~/ 4) & 0xFFFFFF;
    data[position] = value & 0xFF;
    data[position + 1] = (value >> 8) & 0xFF;
    data[position + 2] = (value >> 16) & 0xFF;
  }
}
