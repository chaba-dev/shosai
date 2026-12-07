import 'package:flutter/foundation.dart';

enum AppDiagnostic {
  frameworkError,
  uncaughtError,
  readerNavigationFailed,
  readerListenerFailed,
  readerSelectionAnnouncementFailed,
  readerNoteEditorCancellationFailed,
  readerAssociationPickerCancellationFailed,
}

/// Install before starting app effects. Never forward exception text, stack
/// traces or Flutter's diagnostic context to the default console handlers.
void installAppDiagnostics() {
  FlutterError.onError = (details) {
    final exception = details.exception;
    _printDiagnostic(
      exception is AppDiagnostic ? exception : AppDiagnostic.frameworkError,
    );
  };
  PlatformDispatcher.instance.onError = (_, _) {
    _printDiagnostic(AppDiagnostic.uncaughtError);
    return true; // Do not let the embedder log the original error.
  };
}

/// Report a caught failure through Flutter without exposing the original error.
void reportAppDiagnostic(AppDiagnostic diagnostic) {
  FlutterError.reportError(FlutterErrorDetails(exception: diagnostic));
}

void _printDiagnostic(AppDiagnostic diagnostic) {
  try {
    debugPrintSynchronously('[shosai.app] event=${diagnostic.name}');
  } catch (_) {
    // Diagnostic output should not interfere with handling the failure.
  }
}
