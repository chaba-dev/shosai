import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/main.dart';
import 'package:shosai_flutter/reader/controller.dart';
import 'package:shosai_flutter/reader/cbz/prep_lab_hooks.dart' as hooks;
import 'priority.dart';
import 'worker.dart';

const buildTag = 'cbr-prep-lab-v4';
late Directory root;
final content = ValueNotifier<Widget>(
  const Center(child: Text('CBR preparation lab')),
);
final events = <Map<String, Object?>>[];
final frames = <Map<String, Object?>>[];
final places = ReaderPlaceRequests();
ReaderController? reader;
Isolate? prep;
PrepPriority? priority;
final replies = ReceivePort();
String? fixture, sourcePath;
String mode = 'off';
int lastPaint = -1, completed = 0;
bool active = false, finished = false, capturing = false;
int runStarted = 0;

void record(String kind, [Map<String, Object?> values = const {}]) {
  if (events.length < 100000)
    events.add({'kind': kind, 'us': Timeline.now, ...values});
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  root = Directory(
    '${(await getApplicationSupportDirectory()).path}/cbr-prep-lab',
  );
  await root.create(recursive: true);
  hooks.event = (kind, values) => record(kind, values);
  hooks.readerCreated = (value) {
    reader = value as ReaderController;
    reader!.addListener(() {
      final m = reader!.model;
      record('model', {
        'page': m.unit,
        'busy': m.busy,
        'relayout': m.relayoutBusy,
        'image': m.pageImage != null,
        'error': m.error,
        'state': m.contentState.name,
      });
    });
  };
  hooks.pagePainted = (image) {
    final m = reader?.model;
    if (m == null || !identical(image, m.pageImage) || lastPaint == m.unit)
      return;
    final page = m.unit;
    lastPaint = page;
    record('paint', {
      'page': page,
      'prepActive': active,
      'prepared': completed,
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      record('frame-submitted', {'page': page, 'prepActive': active});
      priority?.defer();
    });
  };
  WidgetsBinding.instance.addTimingsCallback((batch) {
    if (!capturing) return;
    for (final f in batch) {
      frames.add({
        'vsync': f.timestampInMicroseconds(ui.FramePhase.vsyncStart),
        'buildStart': f.timestampInMicroseconds(ui.FramePhase.buildStart),
        'buildFinish': f.timestampInMicroseconds(ui.FramePhase.buildFinish),
        'rasterFinish': f.timestampInMicroseconds(ui.FramePhase.rasterFinish),
        'buildUs': f.buildDuration.inMicroseconds,
        'rasterUs': f.rasterDuration.inMicroseconds,
        'totalUs': f.totalSpan.inMicroseconds,
      });
    }
  });
  replies.listen((message) {
    if (message == null) {
      record('prep-exit');
      priority?.finish();
      prep = null;
      return;
    }
    final e = (message as Map).cast<String, Object?>();
    if (e['kind'] == 'prep-ready') {
      priority!.ready(e['port'] as SendPort);
      return; // SendPort is a control message, not JSON evidence.
    }
    events.add(e);
    if (e['kind'] == 'prep-start') active = true;
    if (e['kind'] == 'prep-page') completed = e['completed'] as int;
    if (e['kind'] == 'prep-complete') {
      active = false;
      finished = true;
      priority?.finish();
    }
    if (e['kind'] == 'prep-error') {
      active = false;
      priority?.finish();
    }
  });
  runApp(
    ShosaiShell(
      home: Listener(
        onPointerDown: (e) {
          record('pointer-down', {
            'x': e.position.dx,
            'y': e.position.dy,
            'page': reader?.model.unit,
            'prepared': completed,
            'prepActive': active,
          });
          priority?.pointerDown();
        },
        onPointerUp: (e) {
          record('pointer-up', {'x': e.position.dx, 'y': e.position.dy});
          priority?.pointerUp();
        },
        onPointerCancel: (_) => priority?.pointerUp(),
        child: ValueListenableBuilder<Widget>(
          valueListenable: content,
          builder: (_, child, __) => child,
        ),
      ),
    ),
  );
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 38743);
  print('$buildTag port=${server.port}');
  await for (final req in server) {
    unawaited(handle(req));
  }
}

Map<String, Object?> state() => {
  'build': buildTag,
  'fixture': fixture,
  'mode': mode,
  'lastPaint': lastPaint,
  'unit': reader?.model.unit,
  'error': reader?.model.error,
  'busy': reader?.model.busy,
  'relayout': reader?.model.relayoutBusy,
  'image': reader?.model.pageImage != null,
  'prepActive': active,
  'prepDone': finished,
  'prepared': completed,
  'prepWorker': prep != null,
  'prepEntryRunning': priority?.running,
  'prepWaiting': priority?.waiting,
  'foregroundRenders': priority?.readers,
  'heldPointers': priority?.pointers,
  'rss': ProcessInfo.currentRss,
  'peakRss': ProcessInfo.maxRss,
  'nowUs': Timeline.now,
  'runStarted': runStarted,
  'events': events.length,
};

Future<void> handle(HttpRequest req) async {
  try {
    Object? result;
    final q = req.uri.queryParameters;
    switch (req.uri.path) {
      case '/state':
        result = state();
      case '/upload':
        if (reader != null) throw StateError('upload before run only');
        final name = q['name']!;
        if (!RegExp(
          r'^(unique200|big500)-(solid\.cbr|stored\.cbz)$',
        ).hasMatch(name))
          throw StateError('fixture name');
        final f = File('${root.path}/$name');
        final out = f.openWrite();
        var size = 0;
        try {
          await for (final bytes in req) {
            size += bytes.length;
            if (size > 512 * 1024 * 1024) throw StateError('fixture too large');
            out.add(bytes);
          }
        } finally {
          await out.close();
        }
        result = {
          'bytes': size,
          'sha256': (await sha256.bind(f.openRead()).first).toString(),
        };
      case '/run':
        if (reader != null || fixture != null)
          throw StateError('one run per process; restart app');
        fixture = q['fixture']!;
        mode = q['mode'] ?? 'off';
        if (!['unique200', 'big500'].contains(fixture) ||
            !['off', 'on', 'load-only', 'paced', 'priority'].contains(mode))
          throw StateError('case');
        if (mode == 'priority') {
          priority = PrepPriority(record);
          hooks.beforeRender = priority!.beginRead;
          hooks.afterRender = priority!.endRead;
        }
        hooks.fixturePages = fixture == 'big500' ? 190 : 200;
        hooks.fixtureWidth = fixture == 'big500' ? 2400 : 1600;
        hooks.fixtureHeight = fixture == 'big500' ? 3600 : 2400;
        final format = q['format'] ?? 'cbr';
        if (!['cbr', 'cbz'].contains(format)) throw StateError('format');
        sourcePath = '${root.path}/$fixture-solid.cbr';
        final path = format == 'cbr'
            ? sourcePath!
            : '${root.path}/$fixture-stored.cbz';
        if (!File(path).existsSync() || !File(sourcePath!).existsSync())
          throw StateError('missing fixture');
        final cache = Directory('${root.path}/prepared');
        if (await cache.exists()) await cache.delete(recursive: true);
        await cache.create();
        hooks.cachePath = cache.path;
        hooks.readCache = format == 'cbr' && mode != 'load-only';
        final private = Directory('${root.path}/session');
        if (await private.exists()) await private.delete(recursive: true);
        await private.create();
        final bridge = await createApplicationBridge(
          applicationSupportDirectory: () async => private,
        );
        events.clear();
        frames.clear();
        runStarted = Timeline.now;
        capturing = true;
        record('run', {
          'fixture': fixture,
          'mode': mode,
          'format': format,
          'knownFixtureGeometry': true,
        });
        content.value = ReaderScreen(
          bridge: bridge,
          initialPath: path,
          placeRequests: places,
          initialSettings: const FlutterReaderSettings(
            continuous: false,
            theme: 'light',
            epubFontSize: 18,
            epubLineSpacing: 1.5,
            pdfZoom: 0,
            twoPages: false,
            zonesHintDismissed: true,
            animations: true,
          ),
        );
        result = state();
      case '/begin':
        if (lastPaint < 0 || active || finished || prep != null)
          throw StateError('not ready');
        record('begin-interactions', {'mode': mode});
        if (mode != 'off') {
          prep = await Isolate.spawn(prepare, (
            sourcePath!,
            hooks.cachePath!,
            mode == 'paced' ? 20 : 0,
            mode == 'priority',
            replies.sendPort,
          ), onExit: replies.sendPort);
        }
        result = state();
      case '/mark':
        record('driver-mark', {'label': q['label']});
        result = state();
      case '/results':
        result = {'state': state(), 'events': events, 'frames': frames};
      case '/stop-capture':
        capturing = false;
        record('capture-stop');
        result = state();
      case '/verify':
        if (prep != null || active || !finished)
          throw StateError('prep not finished');
        final cache = hooks.cachePath!, count = hooks.fixturePages;
        result = await Isolate.run(() {
          final hashes = <String, String>{};
          for (var i = 0; i < count; i++) {
            hashes['page${i + 1}.jpg'] = sha256
                .convert(File('$cache/$i.jpg').readAsBytesSync())
                .toString();
          }
          return hashes;
        });
      case '/cleanup':
        if (prep != null || active) throw StateError('wait for worker');
        content.value = const Center(child: Text('Test complete'));
        // The lab stops the process before deleting its sandbox, never any library.
        result = {'stopAppThenRemove': '${root.path}'};
      default:
        throw StateError('unknown endpoint');
    }
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(result));
  } catch (e, st) {
    record('host-error', {'error': '$e', 'stack': '$st'});
    req.response.statusCode = 500;
    req.response.write('$e\n$st');
  } finally {
    await req.response.close();
  }
}
