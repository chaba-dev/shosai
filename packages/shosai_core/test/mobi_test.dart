import 'dart:convert';
import 'dart:typed_data';

import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

const _firstRecord = 104;
const _exth = _firstRecord + 248;

// Two tiny content records and a metadata record, written independently from
// the reader. Vary the format fields without bundling any third-party text.
Uint8List _fixture({int version = 6, bool metadata = true}) {
  final bytes = Uint8List(514);
  final data = ByteData.sublistView(bytes);
  bytes.setRange(60, 68, ascii.encode('BOOKMOBI'));
  data.setUint16(76, 3);
  data.setUint32(78, _firstRecord);
  data.setUint32(86, 510);
  data.setUint32(94, 512);
  data.setUint16(_firstRecord, 2);
  data.setUint32(_firstRecord + 4, 4);
  data.setUint16(_firstRecord + 8, 2);
  bytes.setRange(_firstRecord + 16, _firstRecord + 20, ascii.encode('MOBI'));
  data.setUint32(_firstRecord + 20, 232);
  data.setUint32(_firstRecord + 28, 65001);
  data.setUint32(_firstRecord + 36, version);
  if (!metadata) return bytes;

  data.setUint32(_firstRecord + 128, 0x40);
  bytes.setRange(_exth, _exth + 4, ascii.encode('EXTH'));
  data.setUint32(_exth + 8, 2);
  var cursor = _exth + 12;
  for (final (kind, value) in [(100, 'Éditeur'), (503, '見本')]) {
    final text = utf8.encode(value);
    data.setUint32(cursor, kind);
    data.setUint32(cursor + 4, 8 + text.length);
    bytes.setRange(cursor + 8, cursor + 8 + text.length, text);
    cursor += 8 + text.length;
  }
  data.setUint32(_exth + 4, cursor - _exth);
  return bytes;
}

void main() {
  test(
    'distinguishes standalone MOBI 6 and KF8 and reads UTF-8 EXTH',
    () async {
      for (final (version, variant) in [
        (6, MobiVariant.mobi6),
        (8, MobiVariant.kf8),
      ]) {
        final metadata = await inspectMobi(
          _fixture(version: version),
          path: 'fixture.dat',
        );
        expect(metadata, (variant: variant, title: '見本', author: 'Éditeur'));
      }
      expect(
        (await inspectMobi(
          _fixture(metadata: false),
          path: 'some/local-name.mobi',
        )).title,
        'local-name',
      );
    },
  );

  test(
    'refuses a protected header before interpreting its invalid metadata',
    () async {
      final bytes = _fixture();
      ByteData.sublistView(bytes)
        ..setUint16(_firstRecord + 12, 2)
        ..setUint32(_firstRecord + 20, 0xffffffff);
      await expectLater(
        inspectMobi(bytes, path: 'fixture.mobi'),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.protected,
          ),
        ),
      );
    },
  );

  test(
    'rejects the Palm resource-table layout before reading offsets',
    () async {
      final bytes = _fixture();
      ByteData.sublistView(bytes).setUint16(32, 1);
      await expectLater(
        inspectMobi(bytes, path: 'fixture.mobi'),
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.unsupported,
          ),
        ),
      );
    },
  );

  test('the EXTH count cannot hide a combined-edition marker', () async {
    for (final (count, kind) in [
      (1, CoreErrorKind.unsupported),
      (0, CoreErrorKind.malformed),
    ]) {
      final bytes = _fixture();
      ByteData.sublistView(bytes)
        ..setUint32(_exth + 4, 24)
        ..setUint32(_exth + 8, count)
        ..setUint32(_exth + 12, 121)
        ..setUint32(_exth + 16, 12)
        ..setUint32(_exth + 20, 17);
      await expectLater(
        inspectMobi(bytes, path: 'fixture.mobi'),
        throwsA(isA<CoreException>().having((e) => e.kind, 'kind', kind)),
      );
    }
  });

  test(
    'returns typed failures for invalid ranges and unsupported variants',
    () async {
      for (final (offset, value, kind) in [
        (94, 509, CoreErrorKind.malformed), // A later record overlaps.
        (86, 0xffffffff, CoreErrorKind.malformed), // Record zero runs past EOF.
        (_firstRecord + 20, 11, CoreErrorKind.malformed), // Short MOBI header.
        (
          _firstRecord + 4,
          0xffffffff,
          CoreErrorKind.limitExceeded,
        ), // Declared text.
        (_firstRecord + 36, 9, CoreErrorKind.unsupported),
        (_firstRecord + 28, 1252, CoreErrorKind.unsupported),
        (_exth + 16, 7, CoreErrorKind.malformed), // Undersized EXTH entry.
        (
          _exth + 4,
          160,
          CoreErrorKind.malformed,
        ), // EXTH crosses record boundary.
      ]) {
        final bytes = _fixture();
        ByteData.sublistView(bytes).setUint32(offset, value);
        await expectLater(
          inspectMobi(bytes, path: 'fixture.mobi'),
          throwsA(
            isA<CoreException>().having(
              (e) => e.kind,
              'kind at byte $offset',
              kind,
            ),
          ),
        );
      }
    },
  );
}
