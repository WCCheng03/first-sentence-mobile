import 'package:flutter/foundation.dart';

import 'app_diagnostics.dart';

/// Installs process-wide handlers that keep uncaught failures visible to the
/// support bundle without persisting user content or error messages.
void installGlobalDiagnosticsHandlers(AppDiagnostics diagnostics) {
  final previousFlutterError = FlutterError.onError;
  FlutterError.onError = (details) {
    diagnostics.record(
      details.exception,
      details.stack,
      source: 'flutter-error',
    );
    if (previousFlutterError != null) {
      previousFlutterError(details);
    } else {
      FlutterError.presentError(details);
    }
  };

  final previousPlatformError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    diagnostics.record(error, stack, source: 'platform-async');
    return previousPlatformError?.call(error, stack) ?? true;
  };
}
