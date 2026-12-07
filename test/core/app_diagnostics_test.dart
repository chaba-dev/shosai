import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/core/app_diagnostics.dart';

void main() {
  test('application error handlers emit only fixed diagnostic labels', () {
    final dispatcher = PlatformDispatcher.instance;
    final originalFrameworkHandler = FlutterError.onError;
    final originalUncaughtHandler = dispatcher.onError;
    addTearDown(() {
      FlutterError.onError = originalFrameworkHandler;
      dispatcher.onError = originalUncaughtHandler;
    });

    final lines = <String>[];
    runZoned(
      () {
        installAppDiagnostics();
        final failure = StateError(
          'Private note at /home/reader/document.epub',
        );
        final stack = StackTrace.fromString('oauth_token=private-token');
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: failure,
            stack: stack,
            informationCollector: () => [ErrorDescription('Private quote')],
          ),
        );
        expect(dispatcher.onError!(failure, stack), isTrue);
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );

    expect(lines, [
      '[shosai.app] event=frameworkError',
      '[shosai.app] event=uncaughtError',
    ]);
  });
}
