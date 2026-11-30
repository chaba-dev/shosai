import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:shosai_rar/shosai_rar.dart';
import 'replay.dart' show Source;

void main(List<String> args) {
  final base=args.single;
  var probes=0, seeks=0;
  for (final solid in ['solid','nonsolid']) {
    final source=Source(File('$base/unique200-$solid.cbr').openSync());
    final archive=RarArchive.open([source]);
    final order=List.of(archive.entries)..shuffle(Random(3411));
    for (final entry in order.take(30)) {
      final expected=File('$base/unique200/${entry.name}').readAsBytesSync();
      for (final n in [0,1,4095,4096,65536,expected.length+1]) {
        if (solid=='solid' && n!=4096) continue;
        final got=entry.readPrefix(n);
        check(got,expected,min(expected.length,n));
        probes++;
      }
      check(entry.read(),expected,expected.length);
      seeks++;
    }
    source.file.closeSync();
  }
  print('$probes prefix and $seeks full reads matched original JPEG bytes');
}

void check(Uint8List actual, Uint8List expected, int length) {
  if(actual.length!=length) throw StateError('length');
  for(var i=0;i<length;i++) {if(actual[i]!=expected[i]) throw StateError('byte $i');}
}
