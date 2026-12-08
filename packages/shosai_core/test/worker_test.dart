import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_core/src/worker.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:test/test.dart';

void main() {
  test('cooperative cancellation waits for resource cleanup', () async {
    final directory = await Directory.systemTemp.createTemp(
      'shosai-cooperative-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final started = '${directory.path}/started';
    final released = '${directory.path}/released';
    final cancellation = CancellationToken();
    final running = runCooperatively<void>((token) async {
      try {
        File(started).writeAsStringSync('ready');
        while (true) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          token.throwIfCancelled();
        }
      } finally {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        File(released).writeAsStringSync('released');
      }
    }, cancellation: cancellation);
    while (!File(started).existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    cancellation.cancel();
    await expectLater(
      running,
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
    expect(File(released).readAsStringSync(), 'released');
  });

  test(
    'cancellation during a synchronous tail waits for cleanup then fails',
    () async {
      final directory = await Directory.systemTemp.createTemp('shosai-tail-');
      addTearDown(() => directory.delete(recursive: true));
      final started = '${directory.path}/started';
      final finish = '${directory.path}/finish';
      final released = '${directory.path}/released';
      final cancellation = CancellationToken();
      final running = runCooperatively<int>((token) async {
        try {
          token.throwIfCancelled();
          File(started).writeAsStringSync('ready');
          final deadline = DateTime.now().add(const Duration(seconds: 5));
          // Model the final flush: the worker cannot process cancellation
          // messages while completing a synchronous operation.
          while (!File(finish).existsSync()) {
            if (DateTime.now().isAfter(deadline)) {
              throw StateError('not released');
            }
            sleep(const Duration(milliseconds: 1));
          }
          return 42;
        } finally {
          File(released).writeAsStringSync('released');
        }
      }, cancellation: cancellation);
      while (!File(started).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      cancellation.cancel();
      File(finish).writeAsStringSync('finish');
      await expectLater(
        running,
        throwsA(
          isA<CoreException>().having(
            (e) => e.kind,
            'kind',
            CoreErrorKind.cancelled,
          ),
        ),
      );
      expect(File(released).readAsStringSync(), 'released');
    },
  );

  test('a worker returns its value and rethrows its error', () async {
    final cancellation = CancellationToken();
    expect(await runCancellable(() => 6 * 7, cancellation: cancellation), 42);
    await expectLater(
      runCancellable<int>(
        () => throw const CoreException.notFound('gone'),
        cancellation: cancellation,
      ),
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.notFound,
        ),
      ),
    );
  });

  test('an uncaught worker error does not reach VM stderr', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'test/support/uncaught_worker_error.dart',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout, contains('Worker exit reported to caller'));
    expect(result.stderr, isEmpty);
  });

  test('cancelling kills a worker that never yields', () async {
    final cancellation = CancellationToken();
    final running = runCancellable<int>(() {
      while (true) {}
    }, cancellation: cancellation);
    cancellation.cancel();
    await expectLater(
      running,
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
  });

  test('a cancelled worker has stopped when its future settles', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-worker-');
    addTearDown(() => directory.delete(recursive: true));
    final marker = '${directory.path}/marker';
    final cancellation = CancellationToken();
    final running = runCancellable<int>(() {
      final file = File(marker);
      while (true) {
        file.writeAsStringSync('x', mode: FileMode.append);
      }
    }, cancellation: cancellation);
    while (!File(marker).existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    cancellation.cancel();
    await expectLater(running, throwsA(isA<CoreException>()));

    final settled = File(marker).lengthSync();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(File(marker).lengthSync(), settled);
  });

  test('a copy cancelled mid-way leaves no destination behind', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-worker-');
    addTearDown(() => directory.delete(recursive: true));
    final source = File('${directory.path}/book.pdf')
      ..writeAsBytesSync(
        Uint8List(256 * 1024 * 1024)..fillRange(0, 256 * 1024 * 1024, 7),
      );
    final destination = '${directory.path}/copy.pdf';
    final cancellation = CancellationToken();
    final copying = copyAndFingerprint(
      source.path,
      destination,
      cancellation: cancellation,
    );
    while ((File(destination).statSync().size) <= 0) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(File(destination).lengthSync(), lessThan(source.lengthSync()));
    cancellation.cancel();
    await expectLater(
      copying,
      throwsA(
        isA<CoreException>().having(
          (e) => e.kind,
          'kind',
          CoreErrorKind.cancelled,
        ),
      ),
    );
    expect(File(destination).existsSync(), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(File(destination).existsSync(), isFalse);
  });

  test('a cancelled copy leaves no destination behind', () async {
    final directory = await Directory.systemTemp.createTemp('shosai-worker-');
    addTearDown(() => directory.delete(recursive: true));
    final source = File('${directory.path}/book.pdf')
      ..writeAsBytesSync(List.filled(8 * 1024 * 1024, 7));
    final destination = '${directory.path}/copy.pdf';
    final cancellation = CancellationToken();
    final copying = copyAndFingerprint(
      source.path,
      destination,
      cancellation: cancellation,
    );
    cancellation.cancel();
    await expectLater(copying, throwsA(isA<CoreException>()));
    expect(File(destination).existsSync(), isFalse);

    final copied = await copyAndFingerprint(source.path, '$destination.2');
    expect(copied, await fingerprintFile(source.path));
  });
}
