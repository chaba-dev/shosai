/// A stand-alone entry point that measures on-device encryption with the
/// application's own native libraries. It opens no library, source or
/// account. See the README beside this file.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'suite.dart';

const _config = (
  memoryMib: int.fromEnvironment('SHOSAI_BENCH_MEMORY_MIB', defaultValue: 128),
  fileMib: int.fromEnvironment('SHOSAI_BENCH_FILE_MIB', defaultValue: 256),
  repeats: int.fromEnvironment('SHOSAI_BENCH_REPEATS', defaultValue: 3),
);

/// For a desktop run with nobody watching: leave once the report is logged.
const _exitWhenDone = bool.fromEnvironment('SHOSAI_BENCH_EXIT_WHEN_DONE');

/// Every report line is logged behind this, so a device log can be filtered.
const _logPrefix = 'SHOSAI_BENCH| ';

void main() => runApp(const _BenchmarkApp());

// Outside the widget so the isolate's closure captures only sendable values.
Future<Map<String, Object?>> _measure(String scratchPath, SendPort progress) =>
    Isolate.run(
      () => runEncryptionBenchmark(_config, scratchPath, progress.send),
    );

class _BenchmarkApp extends StatefulWidget {
  const _BenchmarkApp();

  @override
  State<_BenchmarkApp> createState() => _BenchmarkAppState();
}

class _BenchmarkAppState extends State<_BenchmarkApp>
    with WidgetsBindingObserver {
  var _running = false;
  var _interrupted = false;
  var _status = 'Starting';
  var _lines = const <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Let the first frames and start-up work finish before timing anything.
    unawaited(Future<void>.delayed(const Duration(seconds: 2), _run));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A phone suspends a hidden app, which stretches whatever pass was
    // running. A banner or the notification shade only makes it inactive.
    final hidden =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (hidden && _running && mounted) setState(() => _interrupted = true);
  }

  Future<void> _run() async {
    if (_running || !mounted) return;
    setState(() {
      _running = true;
      _interrupted = false;
      _status = 'Starting';
      _lines = const [];
    });
    final progress = ReceivePort();
    progress.listen((step) {
      if (mounted) setState(() => _status = '$step');
    });
    List<String> lines;
    try {
      final temporary = await getTemporaryDirectory();
      final directory = '${temporary.path}/shosai-encryption-benchmark';
      final report = await _measure('$directory/scratch', progress.sendPort);
      lines = [
        if (_interrupted)
          'INTERRUPTED: the app left the foreground. Run again.',
        ...formatEncryptionReport(report),
      ];
      File('$directory/report.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({...report, 'interrupted': _interrupted}),
        );
      lines.add('');
      lines.add('Full report: $directory/report.json');
    } on Object catch (error, stack) {
      lines = ['FAILED: $error', ...'$stack'.split('\n').take(12)];
    } finally {
      progress.close();
    }
    for (final line in lines) {
      // The device log is how a lab reads the numbers without a screenshot.
      // ignore: avoid_print
      print('$_logPrefix$line');
    }
    if (_exitWhenDone) exit(lines.first.startsWith('FAILED') ? 1 : 0);
    if (!mounted) return;
    setState(() {
      _running = false;
      _status = _interrupted ? 'Interrupted' : 'Done';
      _lines = lines;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Shosai encryption benchmark',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: Brightness.light, useMaterial3: true),
      home: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _running ? 'Measuring: $_status' : _status,
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                    FilledButton(
                      onPressed: _running ? null : _run,
                      child: const Text('Run again'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: SingleChildScrollView(
                    // The whole table narrows to the screen rather than wrap,
                    // so one screenshot keeps its columns.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.topLeft,
                      child: Text(
                        _lines.join('\n'),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: ['Menlo', 'Courier'],
                          fontSize: 12,
                          height: 1.3,
                          color: Colors.black,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
