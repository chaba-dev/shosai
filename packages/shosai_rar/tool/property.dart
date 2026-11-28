// Differential property test for the pure-Dart RAR reader.
//
// Generates random or fixed-matrix archives with the RAR authoring binary,
// decodes them with this package, and compares every entry with the reference
// RAR extractor and with the source files. The oracle is the real extractor,
// not a hand-written expectation.
//
// Usage:
//   dart run tool/property.dart --cases=40 --rar=/path/to/rar \
//       --extractor=/path/to/extractor
//   dart run tool/property.dart --matrix --rar=... --extractor=...
//
// The harness is opt-in because it needs the proprietary RAR authoring binary
// and a RAR extractor. `dart test` uses committed fixtures instead.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_rar/shosai_rar.dart';

import 'property/case.dart';
import 'property/runner.dart';

void main(List<String> arguments) {
  final options = _Options.parse(arguments);
  if (!File(options.rar).existsSync()) {
    stderr.writeln('RAR authoring binary not found: ${options.rar}');
    exitCode = 2;
    return;
  }
  if (options.extractor.isEmpty || !File(options.extractor).existsSync()) {
    stderr.writeln('Set --extractor or EXTRACTOR to the RAR extractor');
    exitCode = 2;
    return;
  }

  var cases = options.matrix
      ? CaseSpec.matrix()
      : options.seed != null
      ? [CaseSpec.random(options.seed!)]
      : List.generate(
          options.cases,
          (index) => CaseSpec.random(options.start + index),
        );
  if (options.filter != null) {
    cases = cases.where((spec) => spec.id.contains(options.filter!)).toList();
  }

  var failures = 0;
  for (final spec in cases) {
    var result = runCase(
      spec,
      rar: options.rar,
      extractor: options.extractor,
      keep: options.keep,
    );
    if (result == null) {
      stdout.writeln('ok   ${spec.describe()}');
      continue;
    }
    failures++;
    var best = spec;
    var bestFailure = result;
    if (options.shrink &&
        !spec.expectUnsupported &&
        !spec.id.startsWith('matrix')) {
      final shrunk = _shrink(
        spec,
        result,
        rar: options.rar,
        extractor: options.extractor,
      );
      best = shrunk.spec;
      bestFailure = shrunk.failure;
    }
    stdout.writeln('FAIL ${best.describe()}');
    stdout.writeln('     ${bestFailure.message}');
    if (options.keep) {
      stdout.writeln('     kept: ${bestFailure.directory}');
    } else {
      _delete(bestFailure.directory);
    }
  }

  if (!options.matrix && options.seed == null) {
    final nonRar = _nonRarCheck();
    if (!nonRar) {
      failures++;
      stdout.writeln('FAIL non-RAR input was accepted');
    }
  }

  final total = cases.length + (options.matrix || options.seed != null ? 0 : 1);
  stdout.writeln('${total - failures}/$total property checks passed');
  if (failures != 0) exitCode = 1;
}

({CaseSpec spec, Failure failure}) _shrink(
  CaseSpec spec,
  Failure failure, {
  required String rar,
  required String extractor,
}) {
  var best = spec;
  var bestFailure = failure;
  var attempts = 0;
  while (attempts < 20) {
    attempts++;
    CaseSpec? candidate;
    Failure? candidateFailure;
    for (var index = 0; index < best.files.length; index++) {
      final next = best.withoutFile(index);
      if (identical(next, best)) continue;
      final result = runCase(next, rar: rar, extractor: extractor, keep: false);
      if (result != null) {
        candidate = next;
        candidateFailure = result;
        break;
      }
    }
    if (candidate == null) {
      final next = best.scaled(0.5);
      if (next.files.any((file) => file.size > 0)) {
        final result = runCase(
          next,
          rar: rar,
          extractor: extractor,
          keep: false,
        );
        if (result != null) {
          candidate = next;
          candidateFailure = result;
        }
      }
    }
    if (candidate == null) break;
    _delete(bestFailure.directory);
    best = candidate;
    bestFailure = candidateFailure!;
  }
  return (spec: best, failure: bestFailure);
}

bool _nonRarCheck() {
  try {
    RarArchive.fromBytes(
      Uint8List.fromList(utf8.encode('this is not a rar archive')),
    );
    return false;
  } on RarFormatException {
    return true;
  } catch (_) {
    return false;
  }
}

void _delete(String path) {
  final directory = Directory(path);
  if (directory.existsSync()) directory.deleteSync(recursive: true);
}

class _Options {
  _Options({
    required this.cases,
    required this.start,
    required this.rar,
    required this.extractor,
    required this.keep,
    required this.matrix,
    required this.shrink,
    required this.seed,
    required this.filter,
  });

  factory _Options.parse(List<String> arguments) {
    var cases = 25;
    var start = 0;
    var rar = Platform.environment['RAR'] ?? 'rar';
    var extractor = Platform.environment['EXTRACTOR'] ?? '';
    var keep = false;
    var matrix = false;
    var shrink = true;
    String? filter;
    int? seed;
    for (final argument in arguments) {
      if (argument.startsWith('--cases=')) {
        cases = int.parse(argument.substring(8));
      } else if (argument.startsWith('--start=')) {
        start = int.parse(argument.substring(8));
      } else if (argument.startsWith('--rar=')) {
        rar = argument.substring(6);
      } else if (argument.startsWith('--extractor=')) {
        extractor = argument.substring(12);
      } else if (argument == '--keep') {
        keep = true;
      } else if (argument == '--matrix') {
        matrix = true;
      } else if (argument == '--no-shrink') {
        shrink = false;
      } else if (argument.startsWith('--seed=')) {
        seed = int.parse(argument.substring(7));
      } else if (argument.startsWith('--filter=')) {
        filter = argument.substring(9);
      } else {
        stderr.writeln('Unknown option: $argument');
        exit(2);
      }
    }
    return _Options(
      cases: cases,
      start: start,
      rar: rar,
      extractor: extractor,
      keep: keep,
      matrix: matrix,
      shrink: shrink,
      seed: seed,
      filter: filter,
    );
  }

  final int cases;
  final int start;
  final String rar;
  final String extractor;
  final bool keep;
  final bool matrix;
  final bool shrink;
  final int? seed;
  final String? filter;
}
