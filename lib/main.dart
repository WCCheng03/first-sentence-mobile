import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'core/diagnostics/diagnostics_handlers.dart';
import 'core/diagnostics/app_diagnostics.dart';
import 'core/diagnostics/diagnostics_providers.dart';
import 'core/diagnostics/performance_tracker.dart';
import 'core/state/app_theme_mode.dart';
import 'features/local_ai/application/local_ai_providers.dart';
import 'features/local_ai/domain/space_id.dart';
import 'features/local_learning/application/word_pronouncer.dart';
import 'features/local_learning/application/learning_reminder_providers.dart';
import 'features/local_learning/data/android_learning_reminder_gateway.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  final support = await getApplicationSupportDirectory();
  final pronunciationRoot = Directory(p.join(support.path, 'learning_audio'));
  final diagnostics = AppDiagnostics();
  final tracker = PerformanceTracker(diagnostics);
  final startupTrace = tracker.startTrace('startup');
  final reminderGateway = AndroidLearningReminderGateway();
  String? reminderInitialRoute;
  try {
    await reminderGateway.initialize();
    reminderInitialRoute = reminderGateway.takeInitialClick()?.route;
  } catch (error, stackTrace) {
    diagnostics.record(error, stackTrace, source: 'learning-reminder-init');
  }
  final container = ProviderContainer(
    overrides: [
      pronunciationFileRootProvider.overrideWithValue(pronunciationRoot),
      pronunciationTtsProvider.overrideWith(
        (ref) => ref.watch(ttsGatewayProvider(SpaceId.guest())),
      ),
      appDiagnosticsProvider.overrideWithValue(diagnostics),
      performanceTrackerProvider.overrideWithValue(tracker),
      learningReminderGatewayProvider.overrideWithValue(reminderGateway),
      learningReminderIntegrationEnabledProvider.overrideWithValue(true),
      learningReminderInitialRouteProvider.overrideWithValue(
        reminderInitialRoute,
      ),
    ],
  );
  installGlobalDiagnosticsHandlers(diagnostics);
  await container.read(appThemeModeProvider.future);
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: FirstSentenceApp(startupTrace: startupTrace),
    ),
  );
}
