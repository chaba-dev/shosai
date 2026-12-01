import 'dart:async';
import 'dart:developer';
import 'dart:isolate';

// Experiment-only admission control. Each permit decodes exactly one entry;
// foreground renders wait for that entry, never a whole solid group.
class PrepPriority {
  PrepPriority(this.record, {this.idle = const Duration(milliseconds: 600)});

  final void Function(String, Map<String, Object?>) record;
  final Duration idle;
  SendPort? _waitingWorker;
  Completer<void>? _entry;
  Timer? _timer;
  int readers = 0, pointers = 0;
  int _idleUntil = 0;
  bool stopped = false;

  bool get running => _entry != null;
  bool get waiting => _waitingWorker != null;

  Future<void> beginRead(int page) async {
    readers++;
    _timer?.cancel();
    final start = Timeline.now;
    record('foreground-request', {'page': page, 'entryRunning': running});
    await _entry?.future;
    record('foreground-acquired', {
      'page': page,
      'waitUs': Timeline.now - start,
    });
  }

  void endRead(int page) {
    readers--;
    if (readers < 0) throw StateError('unbalanced foreground completion');
    record('foreground-release', {'page': page, 'readers': readers});
    defer();
  }

  void pointerDown() {
    pointers++;
    _timer?.cancel();
  }

  void pointerUp() {
    pointers--;
    if (pointers < 0) throw StateError('unbalanced pointer completion');
    defer();
  }

  void defer() {
    _idleUntil = Timeline.now + idle.inMicroseconds;
    _schedule();
  }

  // The worker sends this only between fully verified/published entries.
  void ready(SendPort worker) {
    _entry?.complete();
    _entry = null;
    _waitingWorker = worker;
    record('priority-ready', {'readers': readers, 'pointers': pointers});
    _schedule();
  }

  void finish() {
    stopped = true;
    _timer?.cancel();
    _waitingWorker = null;
    _entry?.complete();
    _entry = null;
  }

  void _schedule() {
    _timer?.cancel();
    if (stopped || readers != 0 || pointers != 0 || _waitingWorker == null) {
      return;
    }
    final remaining = _idleUntil - Timeline.now;
    if (remaining > 0) {
      _timer = Timer(Duration(microseconds: remaining), _schedule);
      return;
    }
    final worker = _waitingWorker!;
    _waitingWorker = null;
    _entry = Completer<void>();
    record('prep-grant', {'readers': readers, 'pointers': pointers});
    worker.send(null);
  }
}
