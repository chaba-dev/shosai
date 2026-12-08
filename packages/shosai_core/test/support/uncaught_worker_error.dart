import 'dart:async';
import 'dart:isolate';

import 'package:shosai_core/src/cancellation.dart';
import 'package:shosai_core/src/worker.dart';

Future<void> main() async {
  try {
    await runCancellable<void>(() async {
      scheduleMicrotask(() => throw StateError('PRIVATE_WORKER_QUOTE'));
      await Completer<void>().future;
    }, cancellation: CancellationToken());
  } on RemoteError catch (error) {
    if (error.toString() == 'The worker isolate exited without a result.') {
      print('Worker exit reported to caller');
      return;
    }
    rethrow;
  }
  throw StateError('Expected the worker to fail');
}
