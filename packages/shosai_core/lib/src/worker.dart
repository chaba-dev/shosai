/// Work that runs off the calling isolate and stops when it is cancelled.
library;

import 'dart:async';
import 'dart:isolate';

import 'cancellation.dart';
import 'errors.dart';

/// Run bounded, yielding work off-isolate, forwarding cancellation rather
/// than killing it. Unlike [runCancellable], this lets native resources and
/// file handles be released in finally blocks before the future settles.
/// [work] must yield to the event loop and check its token between chunks.
Future<R> runCooperatively<R>(
  Future<R> Function(CancellationToken) work, {
  CancellationToken? cancellation,
}) async {
  cancellation.throwIfCancelled();
  final ready = RawReceivePort();
  ready.handler = (SendPort worker) {
    if (cancellation != null) {
      unawaited(cancellation.whenCancelled.then((_) => worker.send(null)));
    }
  };
  final request = (work, ready.sendPort);
  try {
    final result = await _runCooperatively(request);
    // A synchronous tail (such as flush) cannot receive the worker's cancel
    // message. Honor the caller's token after all worker cleanup completes.
    cancellation.throwIfCancelled();
    return result;
  } finally {
    ready.close();
  }
}

// Create the isolate closure outside the caller's context: otherwise it can
// capture the caller's unsendable cancellation completer along with request.
Future<R> _runCooperatively<R>(
  (Future<R> Function(CancellationToken), SendPort) request,
) => Isolate.run(() async {
  final (work, ready) = request;
  final cancellation = CancellationToken();
  final port = RawReceivePort((_) => cancellation.cancel());
  ready.send(port.sendPort);
  try {
    return await work(cancellation);
  } finally {
    port.close();
  }
});

/// Run [work] on a new isolate, as [Isolate.run] does, and kill that isolate
/// if [cancellation] is cancelled first; the returned future then fails with
/// [CoreErrorKind.cancelled]. It settles only once the worker has exited, so
/// after a cancellation the caller can clean up knowing the worker is gone.
///
/// A killed worker stops between any two of its steps, so [work] must leave
/// nothing behind that the caller cannot clean up. Like [Isolate.run], [work]
/// must capture only values that can be sent to another isolate.
Future<R> runCancellable<R>(
  FutureOr<R> Function() work, {
  CancellationToken? cancellation,
}) async {
  cancellation.throwIfCancelled();
  if (cancellation == null) return Isolate.run(work);
  final result = Completer<R>();
  final port = RawReceivePort();
  Object? reply;
  var cancelled = false;
  port.handler = (Object? message) {
    // The VM sends uncaught isolate errors as lists. Do not retain their raw
    // text or stacks; the subsequent exit still completes the caller's future.
    if (message is List) return;
    // The worker's reply (never null) arrives before its exit message (null).
    if (message != null) {
      reply = message;
      return;
    }
    port.close();
    if (cancelled && reply == null) {
      result.completeError(const CoreException.cancelled());
      return;
    }
    switch (reply) {
      case (final R value,):
        result.complete(value);
      case (final Object error, final String stack):
        result.completeError(error, StackTrace.fromString(stack));
      default:
        result.completeError(
          RemoteError('The worker isolate exited without a result.', ''),
        );
    }
  };
  final Isolate isolate;
  try {
    isolate = await Isolate.spawn(
      _runWork<R>,
      (work, port.sendPort),
      onError: port.sendPort,
      onExit: port.sendPort,
      errorsAreFatal: true,
    );
  } catch (_) {
    port.close();
    rethrow;
  }
  unawaited(
    cancellation.whenCancelled.then((_) {
      if (result.isCompleted || reply != null) return;
      cancelled = true;
      isolate.kill(priority: Isolate.immediate);
    }),
  );
  return result.future;
}

Future<void> _runWork<R>((FutureOr<R> Function(), SendPort) request) async {
  final (work, reply) = request;
  Object message;
  try {
    message = (await work(),);
  } catch (error, stack) {
    message = (error, stack.toString());
  }
  Isolate.exit(reply, message);
}
