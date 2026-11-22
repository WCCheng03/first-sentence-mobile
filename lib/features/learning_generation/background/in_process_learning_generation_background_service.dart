import 'dart:async';

import 'package:dio/dio.dart';

import '../domain/learning_generation_errors.dart';
import 'learning_generation_background_handler.dart';
import 'learning_generation_background_service.dart';
import 'learning_generation_task_models.dart';
import 'learning_generation_task_store.dart';

/// In-process execution adapter for non-Android platforms and tests.
///
/// It implements the same [LearningGenerationBackgroundService] contract as the
/// Android foreground-service adapter, but runs the shared
/// [LearningGenerationBackgroundExecutor] on the current isolate instead of a
/// foreground service. This adapter is deliberately not a second state
/// machine: every run goes through the same task runner, task store, retry
/// policy, call counts and phase reporting as the Android service.
class InProcessLearningGenerationBackgroundService
    implements LearningGenerationBackgroundService {
  InProcessLearningGenerationBackgroundService({
    required this.executor,
    required this.taskStore,
  });

  /// Shared with the Android foreground-service handler; never duplicated.
  final LearningGenerationBackgroundExecutor executor;

  /// Read before every start so a deleted task is never resurrected.
  final LearningGenerationTaskStore taskStore;

  final StreamController<LearningGenerationTaskProgress> _progressController =
      StreamController<LearningGenerationTaskProgress>.broadcast();
  final StreamController<LearningGenerationTaskPhase> _phaseController =
      StreamController<LearningGenerationTaskPhase>.broadcast();
  final StreamController<String> _routeController =
      StreamController<String>.broadcast();
  final StreamController<String> _warningController =
      StreamController<String>.broadcast();

  CancelToken? _cancelToken;
  LearningGenerationTaskControl? _control;
  String? _taskId;
  Future<void>? _runFuture;
  bool _disposed = false;

  @override
  Stream<LearningGenerationTaskProgress> get progress =>
      _progressController.stream;

  @override
  Stream<LearningGenerationTaskPhase> get phases => _phaseController.stream;

  @override
  Stream<String> get notificationRoutes => _routeController.stream;

  @override
  Stream<String> get warnings => _warningController.stream;

  @override
  String? get notificationWarning => null;

  @override
  Future<void> start(String taskId) async {
    _ensureNotDisposed();
    if (_runFuture != null) {
      if (_taskId == taskId) {
        return;
      }
      // Mirror the Android gateway: stop the foreign run before starting a
      // different task on the same service instance.
      _cancelToken?.cancel();
      await _runFuture;
      if (_disposed) {
        return;
      }
    }

    // Never resurrect a task that has already been cleaned up. The Android
    // path gets the same guarantee from the executor's snapshot validation.
    final snapshot = await _readSnapshot();
    if (_disposed) {
      return;
    }
    if (snapshot == null || snapshot.taskId != taskId) {
      _phaseController.add(LearningGenerationTaskPhase.failed);
      return;
    }

    _taskId = taskId;
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    // Kick off the shared executor without awaiting it: the caller must stay
    // responsive while the task runs, exactly like the foreground service.
    final run = _run(taskId, cancelToken);
    _runFuture = run;
    unawaited(
      run.whenComplete(() {
        if (identical(_runFuture, run)) {
          _runFuture = null;
          _cancelToken = null;
          _taskId = null;
        }
      }),
    );
  }

  @override
  Future<void> cancel() async {
    _cancelToken?.cancel();
  }

  @override
  Future<void> stopAutoRetry() async {
    // Mirrors the Android foreground-service stop control: the shared run
    // pauses itself and keeps the task data intact.
    _control?.requestStopAutoRetry();
  }

  @override
  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    _cancelToken?.cancel();
    final runFuture = _runFuture;
    if (runFuture != null) {
      await runFuture;
    }
    _taskId = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    // App teardown mirrors graceful service destruction: the in-flight run
    // must persist a resumable checkpoint, never a user cancellation.
    _control?.requestInterrupt();
    _cancelToken?.cancel();
    final runFuture = _runFuture;
    if (runFuture != null) {
      await runFuture;
    }
    await Future.wait([
      _progressController.close(),
      _phaseController.close(),
      _routeController.close(),
      _warningController.close(),
    ]);
  }

  Future<void> _run(String taskId, CancelToken cancelToken) async {
    final control = LearningGenerationTaskControl();
    _control = control;
    try {
      final result = await executor.run(
        taskId: taskId,
        control: control,
        // Match the Android handler: the persisted/scheduler phase is
        // forwarded on every emit so retry waits stay visible in-app.
        onPhase: _phaseController.add,
        onProgress: _progressController.add,
        cancelToken: cancelToken,
      );
      if (_disposed) {
        return;
      }
      _phaseController.add(result.phase);
    } on LearningGenerationException catch (error) {
      if (_disposed) {
        return;
      }
      _phaseController.add(
        error.kind == LearningGenerationFailureKind.cancelled
            ? LearningGenerationTaskPhase.cancelled
            : LearningGenerationTaskPhase.failed,
      );
    } catch (_) {
      if (_disposed) {
        return;
      }
      _phaseController.add(LearningGenerationTaskPhase.failed);
    }
  }

  Future<LearningGenerationTaskSnapshot?> _readSnapshot() async {
    try {
      return await taskStore.readSnapshot();
    } catch (_) {
      // A storage failure here means the executor could not run either; the
      // failed phase below matches the Android missing-snapshot behavior.
      return null;
    }
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('LearningGenerationBackgroundService is disposed.');
    }
  }
}
