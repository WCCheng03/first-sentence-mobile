import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/diagnostics/diagnostics_handlers.dart';

void main() {
  test('global handlers record errors without persisting messages', () async {
    final previousFlutterError = FlutterError.onError;
    final previousPlatformError = PlatformDispatcher.instance.onError;
    FlutterError.onError = (details) {};
    addTearDown(() {
      FlutterError.onError = previousFlutterError;
      PlatformDispatcher.instance.onError = previousPlatformError;
    });

    final diagnostics = AppDiagnostics(store: MemoryDiagnosticLogStore());
    installGlobalDiagnosticsHandlers(diagnostics);

    FlutterError.reportError(
      FlutterErrorDetails(exception: StateError('flutter-secret')),
    );
    final platformHandled = PlatformDispatcher.instance.onError!(
      ArgumentError('platform-secret'),
      StackTrace.fromString('platform frame'),
    );
    expect(platformHandled, isTrue);

    await diagnostics.flush();
    final events = await diagnostics.events();
    expect(events, hasLength(2));
    expect(
      events.map((event) => event.source),
      containsAll(['flutter-error', 'platform-async']),
    );
    final exported = String.fromCharCodes(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(exported, isNot(contains('flutter-secret')));
    expect(exported, isNot(contains('platform-secret')));
  });
}
