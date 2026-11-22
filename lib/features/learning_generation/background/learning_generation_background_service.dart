import 'dart:async';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'learning_generation_background_handler.dart';
import 'learning_generation_task_models.dart';

/// Minimal platform boundary around the foreground-task plugin.
///
/// Keeping this boundary separate lets the task controller exercise permission
/// denial and service lifecycle without starting Android platform channels.
abstract interface class LearningGenerationForegroundTaskGateway {
  void initializeCommunicationPort();

  void addTaskDataCallback(void Function(Object data) callback);

  void removeTaskDataCallback(void Function(Object data) callback);

  Future<NotificationPermission> ensureNotificationPermission();

  Future<void> startTaskService(String taskId);

  Future<void> stopTaskService();

  Future<void> updateNotification({
    required String title,
    required String text,
  });

  void sendCancelCommand(String taskId);

  /// Stops only the pending automatic-retry wait; never cancels the task.
  void sendStopAutoRetryCommand(String taskId);
}

/// Background-generation platform service consumed by the application layer.
abstract interface class LearningGenerationBackgroundService {
  Stream<LearningGenerationTaskProgress> get progress;

  Stream<LearningGenerationTaskPhase> get phases;

  Stream<String> get notificationRoutes;

  Stream<String> get warnings;

  String? get notificationWarning;

  Future<void> start(String taskId);

  Future<void> cancel();

  /// Stops the pending automatic-retry wait. The run pauses itself and
  /// persists networkAutoRetryEnabled = false; manual retries stay possible.
  Future<void> stopAutoRetry();

  Future<void> stop();

  Future<void> dispose();
}

/// Android foreground-service adapter.
///
/// Non-Android platforms and tests use
/// [InProcessLearningGenerationBackgroundService] instead, which implements the
/// same [LearningGenerationBackgroundService] contract without the plugin.
class FlutterLearningGenerationBackgroundService
    implements LearningGenerationBackgroundService {
  FlutterLearningGenerationBackgroundService({
    LearningGenerationForegroundTaskGateway? gateway,
    this.startRetryDelay = const Duration(seconds: 1),
    int startMaxAttempts = 2,
  }) : _gateway =
           gateway ?? const PluginLearningGenerationForegroundTaskGateway(),
       startMaxAttempts = startMaxAttempts < 1 ? 1 : startMaxAttempts {
    _gateway.initializeCommunicationPort();
    _gateway.addTaskDataCallback(_taskDataCallback);
  }

  static const String notificationDeniedWarning =
      '未授予通知权限；学习资料仍会继续生成，可在应用内查看进度。';

  final LearningGenerationForegroundTaskGateway _gateway;

  /// Wait between start attempts after a transient stop/start failure.
  final Duration startRetryDelay;

  /// How many times [start] tries the gateway before giving up. One retry
  /// re-reads the live service state, so a stale stop/start hand-off
  /// (already started / not started / state-change deadline) can recover.
  final int startMaxAttempts;

  final StreamController<LearningGenerationTaskProgress> _progressController =
      StreamController<LearningGenerationTaskProgress>.broadcast();
  final StreamController<LearningGenerationTaskPhase> _phaseController =
      StreamController<LearningGenerationTaskPhase>.broadcast();
  final StreamController<String> _routeController =
      StreamController<String>.broadcast();
  final StreamController<String> _warningController =
      StreamController<String>.broadcast();

  late final void Function(Object data) _taskDataCallback = _onTaskData;
  String? _taskId;
  String? _notificationWarning;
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
  String? get notificationWarning => _notificationWarning;

  @override
  Future<void> start(String taskId) async {
    _ensureNotDisposed();
    _taskId = taskId;

    try {
      final permission = await _gateway.ensureNotificationPermission();
      if (permission != NotificationPermission.granted) {
        _recordNotificationWarning(notificationDeniedWarning);
      }
    } catch (_) {
      _recordNotificationWarning(notificationDeniedWarning);
    }

    // Notification denial is a degraded state, not a task failure. The in-app
    // task surface remains the source of truth for progress.

    // Starting right after a cancelled/failed task must stop the stale
    // service first, and that hand-off can fail transiently (service already
    // started, not started anymore, or the state-change deadline). One
    // bounded retry with the live service state recovers it; a persistent
    // failure is surfaced to the task controller.
    Object? lastError;
    for (var attempt = 1; attempt <= startMaxAttempts; attempt++) {
      try {
        await _gateway.startTaskService(taskId);
        return;
      } catch (error) {
        lastError = error;
        if (attempt >= startMaxAttempts || _disposed) {
          break;
        }
        await Future<void>.delayed(startRetryDelay);
      }
    }
    throw lastError!;
  }

  @override
  Future<void> cancel() async {
    final taskId = _taskId;
    if (taskId == null || taskId.isEmpty || _disposed) {
      return;
    }
    _gateway.sendCancelCommand(taskId);
  }

  @override
  Future<void> stopAutoRetry() async {
    final taskId = _taskId;
    if (taskId == null || taskId.isEmpty || _disposed) {
      return;
    }
    _gateway.sendStopAutoRetryCommand(taskId);
  }

  @override
  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    await _gateway.stopTaskService();
    _taskId = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _gateway.removeTaskDataCallback(_taskDataCallback);
    await Future.wait([
      _progressController.close(),
      _phaseController.close(),
      _routeController.close(),
      _warningController.close(),
    ]);
  }

  void _onTaskData(Object data) {
    if (_disposed) {
      return;
    }
    final message = const LearningGenerationTaskMessageCodec().decode(data);
    switch (message) {
      case LearningGenerationProgressMessage():
        if (_taskId == null || _taskId == message.taskId) {
          _phaseController.add(message.phase);
          _progressController.add(message.progress);
        }
      case LearningGenerationNotificationRouteMessage():
        _routeController.add(message.route);
      case LearningGenerationCancelMessage() ||
          LearningGenerationStopAutoRetryMessage():
        break;
      case null:
        break;
    }
  }

  void _recordNotificationWarning(String warning) {
    _notificationWarning = warning;
    if (!_warningController.isClosed) {
      _warningController.add(warning);
    }
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('LearningGenerationBackgroundService is disposed.');
    }
  }
}

class PluginLearningGenerationForegroundTaskGateway
    implements LearningGenerationForegroundTaskGateway {
  const PluginLearningGenerationForegroundTaskGateway();

  static const int _serviceId = 21003;

  @override
  void initializeCommunicationPort() {
    FlutterForegroundTask.initCommunicationPort();
  }

  @override
  void addTaskDataCallback(void Function(Object data) callback) {
    FlutterForegroundTask.addTaskDataCallback(callback);
  }

  @override
  void removeTaskDataCallback(void Function(Object data) callback) {
    FlutterForegroundTask.removeTaskDataCallback(callback);
  }

  @override
  Future<NotificationPermission> ensureNotificationPermission() async {
    final current = await FlutterForegroundTask.checkNotificationPermission();
    if (current == NotificationPermission.granted) {
      return current;
    }
    return FlutterForegroundTask.requestNotificationPermission();
  }

  @override
  Future<void> startTaskService(String taskId) async {
    final existingTaskId = await FlutterForegroundTask.getData<String>(
      key: LearningGenerationTaskHandler.taskIdStorageKey,
    );
    if (await FlutterForegroundTask.isRunningService) {
      if (existingTaskId == taskId) {
        return;
      }
      final stopResult = await FlutterForegroundTask.stopService();
      _throwIfFailed(stopResult);
    }

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'learning_generation_progress',
        channelName: '学习资料生成',
        channelDescription: '显示学习资料后台生成进度',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        enableVibration: false,
        playSound: false,
        showWhen: false,
        showBadge: false,
        onlyAlertOnce: true,
        visibility: NotificationVisibility.VISIBILITY_PRIVATE,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: true,
        stopWithTask: false,
      ),
    );
    await FlutterForegroundTask.saveData(
      key: LearningGenerationTaskHandler.taskIdStorageKey,
      value: taskId,
    );
    final result = await FlutterForegroundTask.startService(
      serviceId: _serviceId,
      serviceTypes: const [ForegroundServiceTypes.dataSync],
      notificationTitle: '正在生成学习资料',
      notificationText: '准备读取资料…',
      // The notification stop button only pauses the pending auto retry.
      notificationButtons: const [
        NotificationButton(
          id: LearningGenerationNotificationButtonIds.pause,
          text: '停止',
        ),
      ],
      notificationInitialRoute: LearningGenerationBackgroundRoutes.progress,
      callback: learningGenerationTaskCallback,
    );
    _throwIfFailed(result);
  }

  @override
  Future<void> stopTaskService() async {
    if (!await FlutterForegroundTask.isRunningService) {
      return;
    }
    final result = await FlutterForegroundTask.stopService();
    _throwIfFailed(result);
  }

  @override
  Future<void> updateNotification({
    required String title,
    required String text,
  }) async {
    if (!await FlutterForegroundTask.isRunningService) {
      return;
    }
    // A progress update is best-effort. A transient notification failure must
    // never interrupt generation or surface source text.
    await FlutterForegroundTask.updateService(
      notificationTitle: title,
      notificationText: text,
      notificationInitialRoute: LearningGenerationBackgroundRoutes.progress,
    );
  }

  @override
  void sendCancelCommand(String taskId) {
    FlutterForegroundTask.sendDataToTask(
      const LearningGenerationTaskMessageCodec().encodeCancel(taskId),
    );
  }

  @override
  void sendStopAutoRetryCommand(String taskId) {
    FlutterForegroundTask.sendDataToTask(
      const LearningGenerationTaskMessageCodec().encodeStopAutoRetry(taskId),
    );
  }

  static void _throwIfFailed(ServiceRequestResult result) {
    if (result is ServiceRequestFailure) {
      throw result.error;
    }
  }
}
