import 'dart:io';

import '../../../../packages/shosai_rar/tool/property/case.dart';
import '../../../../packages/shosai_rar/tool/property/content.dart';
import '../../../../packages/shosai_rar/tool/property/runner.dart';

void main(List<String> args) {
  var passed = 0;
  for (final solid in [false, true]) {
    for (final size in [1, 2, 7, 8, 9, 15, 16, 17, 131071, 131072, 131073, 1048589]) {
      final spec = CaseSpec(
        id: 'literal-boundary-$size-$solid',
        rar5: true,
        level: 3,
        solid: solid,
        volumeSize: null,
        password: null,
        encryptHeaders: false,
        files: [
          FileSpec('a.bin', ContentKind.alphabet128, size, 799),
          FileSpec('b.bin', ContentKind.skewed, size + 3, 801),
          FileSpec('c.exe', ContentKind.executable, size + 5, 803),
        ],
        extraArgs: ['-md128k', '-ds'],
      );
      final failure = runCase(spec, rar: args[0], extractor: args[0], keep: true);
      if (failure != null) {
        throw StateError('${spec.id}: ${failure.message}; ${failure.directory}');
      }
      print('ok ${spec.id}');
      passed++;
    }
  }
  stdout.writeln('$passed/$passed boundary properties passed');
}
