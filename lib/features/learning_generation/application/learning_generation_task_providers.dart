import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/state/app_data_change.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../background/in_process_learning_generation_background_service.dart';
import '../background/learning_generation_background_handler.dart';
import '../background/learning_generation_background_service.dart';
import '../background/learning_generation_task_models.dart';
import '../domain/generated_pack_merger.dart';
import 'learning_generation_controller.dart';
import 'learning_generation_providers.dart';
import 'learning_generation_task_controller.dart';
import '../../../core/diagnostics/diagnostics_providers.dart';
import 'learning_generation_task_store_provider.dart';

export 'learning_generation_task_store_provider.dart';

/// Whether this device runs the Android foreground-service path.
///
/// Kept as an injectable provider so tests can regression-test the
/// background-service selection directly instead of depending on the host
/// platform of the test runner.
final learningGenerationAndroidForegroundPlatformProvider = Provider<bool>(
  (ref) => Platform.isAndroid,
);

/// Enables the Android foreground-service path without affecting desktop and
/// iOS widget tests or the in-process flow.
final learningGenerationBackgroundEnabledProvider = Provider<bool>(
  (ref) => ref.watch(learningGenerationAndroidForegroundPlatformProvider),
);

/// Factory for the Android foreground-service adapter. Injectable for tests.
final learningGenerationForegroundServiceFactoryProvider =
    Provider<LearningGenerationBackgroundService Function()>(
      (ref) => FlutterLearningGenerationBackgroundService.new,
    );

/// Android uses the foreground-service adapter; every other platform and
/// widget test runs the same task lifecycle through the in-process adapter.
final learningGenerationBackgroundServiceProvider =
    Provider<LearningGenerationBackgroundService>((ref) {
      final LearningGenerationBackgroundService service;
      if (ref.watch(learningGenerationAndroidForegroundPlatformProvider)) {
        service = ref.watch(
          learningGenerationForegroundServiceFactoryProvider,
        )();
      } else {
        service = InProcessLearningGenerationBackgroundService(
          executor: const EncryptedLearningGenerationBackgroundExecutor(),
          taskStore: ref.watch(learningGenerationTaskStoreProvider),
        );
      }
      ref.onDispose(() => unawaited(service.dispose()));
      return service;
    });

/// One notification-tap navigation event.
///
/// A monotonically increasing sequence deliberately makes each event distinct,
/// so tapping the same notification twice still navigates twice.
class LearningGenerationNotificationRouteEvent {
  const LearningGenerationNotificationRouteEvent({
    required this.route,
    required this.sequence,
  });

  final String route;
  final int sequence;
}

/// Live notification taps forwarded by the foreground service.
final learningGenerationNotificationRoutesProvider =
    StreamProvider<LearningGenerationNotificationRouteEvent>((ref) async* {
      var sequence = 0;
      await for (final route
          in ref
              .watch(learningGenerationBackgroundServiceProvider)
              .notificationRoutes) {
        yield LearningGenerationNotificationRouteEvent(
          route: route,
          sequence: sequence++,
        );
      }
    });

final StateNotifierProvider<
  LearningGenerationTaskController,
  LearningGenerationTaskState
>
learningGenerationTaskControllerProvider =
    StateNotifierProvider<
      LearningGenerationTaskController,
      LearningGenerationTaskState
    >((ref) {
      final controller = LearningGenerationTaskController(
        store: ref.watch(learningGenerationTaskStoreProvider),
        draftStore: ref.watch(learningGenerationDraftStoreProvider),
        backgroundService: ref.watch(
          learningGenerationBackgroundServiceProvider,
        ),
        uuid: const Uuid(),
        clock: ref.watch(learningClockProvider),
        merger: GeneratedPackMerger(
          library: ref.watch(libraryRepositoryProvider),
        ),
        outputModes: ref.watch(learningGenerationOutputModesProvider),
        diagnostics: ref.watch(appDiagnosticsProvider),
        restoreDraft:
            (draft, conflictChoices, {draftRestoredFromBackup = false}) {
              ref
                  .read(learningGenerationControllerProvider.notifier)
                  .restoreDraft(
                    draft,
                    conflictChoices: conflictChoices,
                    draftRestoredFromBackup: draftRestoredFromBackup,
                  );
            },
      );

      ref.listen<LearningGenerationState>(
        learningGenerationControllerProvider,
        (previous, next) {
          switch (next.phase) {
            case LearningGenerationPhase.ready:
            case LearningGenerationPhase.awaitingImportConflicts:
            case LearningGenerationPhase.importing:
              unawaited(_persistEditedStateBestEffort(controller, next));
            case LearningGenerationPhase.success:
              // The success screen owns the cleanup: only mark the imported
              // phase here so a restart after a crash still cleans up safely.
              unawaited(_markImportedTaskBestEffort(controller));
            default:
              break;
          }
        },
      );
      // Keep this provider alive while the task controller is active. It
      // observes app lifecycle changes directly instead of relying on a route
      // or screen that may already be disposed during backgrounding.
      ref.watch(learningGenerationAppLifecycleDraftFlusherProvider);
      return controller;
    });

/// Latest persisted task snapshot used by duplicate-source checks.
final learningGenerationActiveTaskSnapshotProvider =
    Provider<LearningGenerationTaskSnapshot?>(
      (ref) => ref.watch(learningGenerationTaskControllerProvider).snapshot,
    );

/// Flushes pending drafts when the app loses visibility or is suspended.
///
/// The future is retained so repeated lifecycle events do not create competing
/// flushes. `flushDraft` serializes with the autosave barrier and exposes save
/// failures through the task controller's safe failure state.
class LearningGenerationAppLifecycleDraftFlusher with WidgetsBindingObserver {
  LearningGenerationAppLifecycleDraftFlusher({
    required this.flush,
    this.onResume,
  });

  final Future<void> Function() flush;
  final Future<void> Function()? onResume;

  Future<void>? _lastFlush;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
        final previous = _lastFlush ?? Future<void>.value();
        _lastFlush = previous.then((_) => _flush());
      case AppLifecycleState.resumed:
        final resume = onResume;
        if (resume != null) {
          final previous = _lastFlush ?? Future<void>.value();
          _lastFlush = previous.then((_) => _runOnResume(resume));
        }
        break;
    }
  }

  /// Completes after the latest lifecycle-triggered flush has settled.
  Future<void> get lastFlush => _lastFlush ?? Future<void>.value();

  Future<void> _runOnResume(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // A resume refresh must never leak an unhandled lifecycle error.
    }
  }

  Future<void> _flush() async {
    try {
      await flush();
    } catch (_) {
      // flushDraft records the safe task failure before rethrowing. An app
      // lifecycle callback cannot await this future, so the observer prevents
      // an unhandled async exception while preserving the observable failure.
    }
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
  }
}

final learningGenerationAppLifecycleDraftFlusherProvider =
    Provider<LearningGenerationAppLifecycleDraftFlusher>((ref) {
      final flusher = LearningGenerationAppLifecycleDraftFlusher(
        flush: () => ref
            .read(learningGenerationTaskControllerProvider.notifier)
            .flushDraft(),
        onResume: () async {
          await ref
              .read(learningGenerationTaskControllerProvider.notifier)
              .bootstrap();
          ref.notifyAppDataChanged();
        },
      );
      WidgetsBinding.instance.addObserver(flusher);
      ref.onDispose(flusher.dispose);
      return flusher;
    });

Future<void> _persistEditedStateBestEffort(
  LearningGenerationTaskController controller,
  LearningGenerationState state,
) async {
  try {
    await controller.persistEditedState(state);
  } catch (_) {
    // The controller exposes the safe failure state; do not leak exceptions
    // from this fire-and-forget Riverpod listener.
  }
}

Future<void> _markImportedTaskBestEffort(
  LearningGenerationTaskController controller,
) async {
  await controller.markImportedTask();
}
