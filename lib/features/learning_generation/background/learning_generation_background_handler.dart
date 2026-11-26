import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../local_ai/data/llm_provider_key_store.dart';
import '../../local_ai/data/mimo_key_store.dart';
import '../../local_ai/data/pinned_structured_llm_client.dart';
import '../data/learning_material_generator.dart';
import '../data/learning_material_reader.dart';
import '../domain/chunk_draft_decoder.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/learning_material_prompts.dart';
import 'learning_generation_chunk_scheduler.dart';
import 'learning_generation_task_models.dart';
import 'learning_generation_task_runner.dart';
import 'learning_generation_task_store.dart';

/// Stable routes used by notification taps.
abstract final class LearningGenerationBackgroundRoutes {
  static const String progress = '/learning/generate/progress';
}

/// Notification button ids understood by the task handler.
///
/// Compatibility: early builds shipped the stop button with the legacy id
/// `cancel`. Those notifications must keep pausing the pending auto retry
/// instead of doing nothing; they never cancel the task. Current builds only
/// emit [LearningGenerationNotificationButtonIds.pause].
abstract final class LearningGenerationNotificationButtonIds {
  static const String pause = 'pause';

  /// Legacy id kept only for already-rendered notifications.
  static const String legacyCancel = 'cancel';
}

/// Executes one persisted task without accessing UI or the library database.
///
/// Both the Android foreground-service handler and the in-process adapter
/// drive the same implementation, so retry policy, call counts and phase
/// reporting stay identical across platforms.
abstract interface class LearningGenerationBackgroundExecutor {
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  });
}

@pragma('vm:entry-point')
void learningGenerationTaskCallback() {
  FlutterForegroundTask.setTaskHandler(LearningGenerationTaskHandler());
}

class LearningGenerationTaskHandler extends TaskHandler {
  LearningGenerationTaskHandler({
    LearningGenerationBackgroundExecutor? executor,
    Future<String?> Function()? taskIdReader,
    void Function(Object data)? messageSender,
    Future<void> Function(String title, String text)? notificationUpdater,
    Future<void> Function()? runtimeInitializer,
    Future<void> Function()? serviceStopper,
  }) : _executor =
           executor ?? const EncryptedLearningGenerationBackgroundExecutor(),
       _taskIdReader = taskIdReader ?? _readTaskId,
       _messageSender = messageSender ?? FlutterForegroundTask.sendDataToMain,
       _notificationUpdater =
           notificationUpdater ?? _defaultNotificationUpdater,
       _runtimeInitializer = runtimeInitializer ?? _defaultRuntimeInitializer,
       _serviceStopper = serviceStopper ?? _defaultServiceStopper;

  static const String taskIdStorageKey = 'learning_generation_task_id';

  final LearningGenerationBackgroundExecutor _executor;
  final Future<String?> Function() _taskIdReader;
  final void Function(Object data) _messageSender;
  final Future<void> Function(String title, String text) _notificationUpdater;
  final Future<void> Function() _runtimeInitializer;
  final Future<void> Function() _serviceStopper;

  CancelToken? _cancelToken;
  LearningGenerationTaskControl? _control;
  String? _taskId;
  bool _cancelRequested = false;
  Future<void> _notificationChain = Future<void>.value();

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    await _runtimeInitializer();
    _taskId = await _taskIdReader();
    final taskId = _taskId;
    if (taskId == null || taskId.isEmpty) {
      _sendFailure('', LearningGenerationFailureKind.unknown);
      _queueNotification(
        title: _notificationTitle(LearningGenerationTaskPhase.failed),
        text: '学习资料生成失败，点击查看',
      );
      await _notificationChain;
      return;
    }

    final control = LearningGenerationTaskControl();
    _control = control;
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    if (_cancelRequested) {
      cancelToken.cancel();
    }

    // The scheduler reports the persisted phase right before every progress
    // event; forwarding it keeps the retry countdown reachable in the app.
    var pendingPhase = LearningGenerationTaskPhase.running;
    try {
      final result = await _executor.run(
        taskId: taskId,
        control: control,
        onPhase: (phase) => pendingPhase = phase,
        onProgress: (progress) {
          _sendProgress(
            taskId: taskId,
            phase: pendingPhase,
            progress: progress,
            failureKind: null,
          );
          _queueNotification(
            title: _notificationTitle(pendingPhase),
            text: _notificationText(progress),
          );
        },
        cancelToken: cancelToken,
      );
      _sendProgress(
        taskId: taskId,
        phase: result.phase,
        progress: result.progress,
        failureKind: result.failureKind,
      );
      _queueNotification(
        title: _notificationTitle(result.phase),
        text: _notificationText(result.progress),
      );
      await _notificationChain;
      if (result.phase == LearningGenerationTaskPhase.cancelled ||
          result.phase == LearningGenerationTaskPhase.failed ||
          result.phase == LearningGenerationTaskPhase.expired) {
        // Terminal phases have nothing left to run: keeping the dataSync
        // foreground service (and its stale notification) alive only blocks
        // the next start behind a stop/start hand-off. The in-app task
        // surface stays authoritative for failed and expired tasks.
        await _stopServiceBestEffort();
      }
    } on LearningGenerationException catch (error) {
      _sendFailure(taskId, error.kind);
      _queueNotification(
        title: _notificationTitle(LearningGenerationTaskPhase.failed),
        text: '学习资料生成失败，点击查看',
      );
      await _notificationChain;
      await _stopServiceBestEffort();
    } catch (_) {
      _sendFailure(taskId, LearningGenerationFailureKind.unknown);
      _queueNotification(
        title: _notificationTitle(LearningGenerationTaskPhase.failed),
        text: '学习资料生成失败，点击查看',
      );
      await _notificationChain;
      await _stopServiceBestEffort();
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    // Graceful foreground-service destruction (OS stop, OEM kill) is a
    // resumable interruption. The run persists a paused/retryScheduled
    // checkpoint; only an explicit user cancel may mark the task cancelled,
    // so the user-cancel flag is deliberately not set here.
    _control?.requestInterrupt();
    _cancelToken?.cancel();
  }

  @override
  void onReceiveData(Object data) {
    final message = const LearningGenerationTaskMessageCodec().decode(data);
    switch (message) {
      case LearningGenerationStopAutoRetryMessage():
        _requestStopAutoRetry();
      case LearningGenerationCancelMessage():
        _requestCancel();
      case LearningGenerationProgressMessage() ||
          LearningGenerationNotificationRouteMessage() ||
          null:
        break;
    }
  }

  /// The notification stop button only pauses the pending auto retry.
  /// Destructive cancel stays in-app behind a confirmation. The legacy
  /// `cancel` id maps to the same pause behavior for compatibility; see
  /// [LearningGenerationNotificationButtonIds].
  @override
  void onNotificationButtonPressed(String id) {
    if (id == LearningGenerationNotificationButtonIds.pause ||
        id == LearningGenerationNotificationButtonIds.legacyCancel) {
      _requestStopAutoRetry();
    }
  }

  @override
  void onNotificationPressed() {
    _send(
      const LearningGenerationTaskMessageCodec().encodeNotificationRoute(
        taskId: _taskId ?? '',
        route: LearningGenerationBackgroundRoutes.progress,
      ),
    );
  }

  void _requestCancel() {
    _cancelRequested = true;
    _cancelToken?.cancel();
  }

  void _requestStopAutoRetry() {
    _control?.requestStopAutoRetry();
  }

  void _sendProgress({
    required String taskId,
    required LearningGenerationTaskPhase phase,
    required LearningGenerationTaskProgress progress,
    required LearningGenerationFailureKind? failureKind,
  }) {
    _send(
      const LearningGenerationTaskMessageCodec().encodeProgress(
        taskId: taskId,
        phase: phase,
        progress: progress,
        failureKind: failureKind,
      ),
    );
  }

  void _sendFailure(String taskId, LearningGenerationFailureKind kind) {
    _send(
      const LearningGenerationTaskMessageCodec().encodeProgress(
        taskId: taskId,
        phase: LearningGenerationTaskPhase.failed,
        progress: const LearningGenerationTaskProgress(
          completedChunks: 0,
          totalChunks: 0,
          activeChunks: 0,
          stage: LearningGenerationStage.generating,
        ),
        failureKind: kind,
      ),
    );
  }

  void _send(Object data) {
    try {
      _messageSender(data);
    } catch (_) {
      // Progress delivery is best-effort. The encrypted snapshot is the
      // recovery source of truth.
    }
  }

  void _queueNotification({required String title, required String text}) {
    final previous = _notificationChain;
    _notificationChain = () async {
      await previous;
      try {
        await _notificationUpdater(title, text);
      } catch (_) {
        // Notification permission or platform failure must not stop the task.
      }
    }();
  }

  static String _notificationTitle(LearningGenerationTaskPhase phase) {
    return switch (phase) {
      LearningGenerationTaskPhase.awaitingMerge ||
      LearningGenerationTaskPhase.ready => '学习资料已生成，点击确认',
      LearningGenerationTaskPhase.merging ||
      LearningGenerationTaskPhase.validating => '正在合并学习资料',
      LearningGenerationTaskPhase.paused => '学习资料生成已暂停',
      LearningGenerationTaskPhase.retryScheduled => '学习资料生成等待自动重试',
      LearningGenerationTaskPhase.failed => '学习资料生成失败',
      LearningGenerationTaskPhase.cancelled => '学习资料生成已取消',
      LearningGenerationTaskPhase.expired => '生成草稿已过期',
      LearningGenerationTaskPhase.imported => '学习资料已导入',
      _ => '正在生成学习资料',
    };
  }

  static String _notificationText(LearningGenerationTaskProgress progress) {
    final total = progress.totalChunks;
    if (total <= 0) {
      return '正在准备学习资料…';
    }
    final completed = progress.completedChunks.clamp(0, total);
    return '已生成 $completed/$total 段';
  }

  static Future<String?> _readTaskId() {
    return FlutterForegroundTask.getData<String>(key: taskIdStorageKey);
  }

  static Future<void> _defaultNotificationUpdater(
    String title,
    String text,
  ) async {
    if (!await FlutterForegroundTask.isRunningService) {
      return;
    }
    await FlutterForegroundTask.updateService(
      notificationTitle: title,
      notificationText: text,
      notificationInitialRoute: LearningGenerationBackgroundRoutes.progress,
    );
  }

  Future<void> _stopServiceBestEffort() async {
    try {
      await _serviceStopper();
    } catch (_) {
      // The cancelled task is already deleted; service cleanup is best-effort.
    }
  }

  static Future<void> _defaultServiceStopper() async {
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }

  static Future<void> _defaultRuntimeInitializer() async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
  }
}

/// Reusable encrypted-task executor shared by the Android foreground-service
/// handler and the in-process adapter.
///
/// It rebuilds the [LearningGenerationTaskRunner] from secure storage and the
/// encrypted task store on every run, so callers never duplicate runner setup
/// and both platforms execute identical task code.
class EncryptedLearningGenerationBackgroundExecutor
    implements LearningGenerationBackgroundExecutor {
  const EncryptedLearningGenerationBackgroundExecutor();

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    final secure = FlutterSecureValueStore();
    final store = EncryptedLearningGenerationTaskStore(
      files: FileLearningGenerationTaskFileStore(),
      cipher: AesGcmLearningGenerationTaskCipher(
        keys: SecureLearningGenerationTaskKeyStore(secure),
      ),
    );
    final snapshot = await store.readSnapshot();
    if (snapshot == null || snapshot.taskId != taskId) {
      throw LearningGenerationException(LearningGenerationFailureKind.unknown);
    }

    final keyStore = LlmProviderKeyStore(secure);
    final runner = LearningGenerationTaskRunner(
      store: store,
      reader: DefaultLearningMaterialReader(),
      chunker: const LearningMaterialChunker(),
      scheduler: const LearningGenerationChunkScheduler(),
      generatorFactory: (model, apiKey, outputModes) {
        return LearningMaterialGenerator(
          llm: PinnedStructuredLlmClient(
            profile: model.toProfile(),
            apiKey: apiKey,
          ),
          space: model.spaceId,
          prompts: const LearningMaterialPrompts(),
          decoder: const ChunkDraftDecoder(),
          outputModes: outputModes,
        );
      },
      apiKeyReader: (model) => keyStore.read(model.spaceId, model.profileId),
    );
    final result = await runner.run(
      snapshot: snapshot,
      control: control,
      onProgress: onProgress,
      onPhase: onPhase,
      cancelToken: cancelToken,
    );
    if (result.phase == LearningGenerationTaskPhase.cancelled) {
      try {
        await store.delete();
      } catch (_) {
        // The foreground controller will retry cleanup if it is alive.
      }
    }
    return result;
  }
}

sealed class LearningGenerationBackgroundMessage {
  const LearningGenerationBackgroundMessage();
}

final class LearningGenerationProgressMessage
    extends LearningGenerationBackgroundMessage {
  const LearningGenerationProgressMessage({
    required this.taskId,
    required this.phase,
    required this.progress,
    required this.failureKind,
  });

  final String taskId;
  final LearningGenerationTaskPhase phase;
  final LearningGenerationTaskProgress progress;
  final LearningGenerationFailureKind? failureKind;
}

final class LearningGenerationCancelMessage
    extends LearningGenerationBackgroundMessage {
  const LearningGenerationCancelMessage({required this.taskId});

  final String taskId;
}

/// Requests stopping only the pending automatic-retry wait.
///
/// Unlike [LearningGenerationCancelMessage] this never cancels or deletes the
/// task; the run pauses with its failures preserved.
final class LearningGenerationStopAutoRetryMessage
    extends LearningGenerationBackgroundMessage {
  const LearningGenerationStopAutoRetryMessage({required this.taskId});

  final String taskId;
}

final class LearningGenerationNotificationRouteMessage
    extends LearningGenerationBackgroundMessage {
  const LearningGenerationNotificationRouteMessage({
    required this.taskId,
    required this.route,
  });

  final String taskId;
  final String route;
}

/// Primitive-only message contract shared by the background and UI isolates.
class LearningGenerationTaskMessageCodec {
  const LearningGenerationTaskMessageCodec();

  static const String typeKey = 'type';
  static const String taskIdKey = 'taskId';
  static const String phaseKey = 'phase';
  static const String completedKey = 'completed';
  static const String totalKey = 'total';
  static const String activeKey = 'active';
  static const String failureKey = 'failure';
  static const String stageKey = 'stage';
  static const String currentChunkKey = 'currentChunk';
  static const String retryingChunksKey = 'retryingChunks';
  static const String nextRetryAtKey = 'nextRetryAt';
  static const String routeKey = 'route';

  static const String progressType = 'learningGenerationProgress';
  static const String cancelType = 'learningGenerationCancel';
  static const String stopAutoRetryType = 'learningGenerationStopAutoRetry';
  static const String notificationRouteType =
      'learningGenerationNotificationRoute';

  Map<String, Object?> encodeProgress({
    required String taskId,
    required LearningGenerationTaskPhase phase,
    required LearningGenerationTaskProgress progress,
    LearningGenerationFailureKind? failureKind,
  }) {
    return <String, Object?>{
      typeKey: progressType,
      taskIdKey: taskId,
      phaseKey: phase.name,
      completedKey: progress.completedChunks,
      totalKey: progress.totalChunks,
      activeKey: progress.activeChunks,
      stageKey: progress.stage.name,
      currentChunkKey: progress.currentChunkIndex,
      retryingChunksKey: progress.retryingChunks.toList(growable: false)
        ..sort(),
      nextRetryAtKey: progress.nextAutoRetryAt?.toIso8601String(),
      failureKey: failureKind?.name,
    };
  }

  Map<String, Object?> encodeCancel(String taskId) {
    return <String, Object?>{typeKey: cancelType, taskIdKey: taskId};
  }

  /// Pauses only the pending automatic-retry wait; never cancels the task.
  Map<String, Object?> encodeStopAutoRetry(String taskId) {
    return <String, Object?>{typeKey: stopAutoRetryType, taskIdKey: taskId};
  }

  Map<String, Object?> encodeNotificationRoute({
    required String taskId,
    required String route,
  }) {
    return <String, Object?>{
      typeKey: notificationRouteType,
      taskIdKey: taskId,
      routeKey: route,
    };
  }

  LearningGenerationBackgroundMessage? decode(Object? raw) {
    final map = _stringKeyedMap(raw);
    if (map == null) {
      return null;
    }
    return switch (map[typeKey]) {
      progressType => _decodeProgress(map),
      cancelType => _decodeCancel(map),
      stopAutoRetryType => _decodeStopAutoRetry(map),
      notificationRouteType => _decodeNotificationRoute(map),
      _ => null,
    };
  }

  bool isCancel(Object? raw) => decode(raw) is LearningGenerationCancelMessage;

  static LearningGenerationProgressMessage? _decodeProgress(
    Map<String, Object?> map,
  ) {
    final taskId = map[taskIdKey];
    final phaseName = map[phaseKey];
    final completed = _asInt(map[completedKey]);
    final total = _asInt(map[totalKey]);
    final active = _asInt(map[activeKey]);
    if (taskId is! String ||
        taskId.isEmpty ||
        phaseName is! String ||
        completed == null ||
        total == null ||
        active == null ||
        completed < 0 ||
        total < 0 ||
        active < 0) {
      return null;
    }
    final phase = _phaseByName(phaseName);
    if (phase == null) {
      return null;
    }
    final failureName = map[failureKey];
    final failureKind = failureName == null
        ? null
        : failureName is String
        ? _failureByName(failureName)
        : null;
    if (failureName != null && failureKind == null) {
      return null;
    }
    final stageName = map[stageKey];
    final stage = stageName is String
        ? _stageByName(stageName)
        : LearningGenerationStage.generating;
    if (stageName is String && stage == null) {
      return null;
    }
    final currentChunk = _asInt(map[currentChunkKey]);
    final retryingRaw = map[retryingChunksKey];
    if (retryingRaw != null && retryingRaw is! List) {
      return null;
    }
    final retrying = <int>{
      if (retryingRaw is List)
        for (final value in retryingRaw)
          if (_asInt(value) case final index?) index,
    };
    final nextRetryRaw = map[nextRetryAtKey];
    if (nextRetryRaw != null && nextRetryRaw is! String) {
      return null;
    }
    DateTime? nextRetryAt;
    if (nextRetryRaw is String) {
      try {
        nextRetryAt = DateTime.parse(nextRetryRaw);
      } on FormatException {
        return null;
      }
    }
    return LearningGenerationProgressMessage(
      taskId: taskId,
      phase: phase,
      progress: LearningGenerationTaskProgress(
        completedChunks: completed,
        totalChunks: total,
        activeChunks: active,
        stage: stage ?? LearningGenerationStage.generating,
        currentChunkIndex: currentChunk,
        retryingChunks: retrying,
        nextAutoRetryAt: nextRetryAt,
      ),
      failureKind: failureKind,
    );
  }

  static LearningGenerationStopAutoRetryMessage? _decodeStopAutoRetry(
    Map<String, Object?> map,
  ) {
    final taskId = map[taskIdKey];
    if (taskId is! String || taskId.isEmpty) {
      return null;
    }
    return LearningGenerationStopAutoRetryMessage(taskId: taskId);
  }

  static LearningGenerationCancelMessage? _decodeCancel(
    Map<String, Object?> map,
  ) {
    final taskId = map[taskIdKey];
    if (taskId is! String || taskId.isEmpty) {
      return null;
    }
    return LearningGenerationCancelMessage(taskId: taskId);
  }

  static LearningGenerationNotificationRouteMessage? _decodeNotificationRoute(
    Map<String, Object?> map,
  ) {
    final taskId = map[taskIdKey];
    final route = map[routeKey];
    if (taskId is! String || route is! String || route.isEmpty) {
      return null;
    }
    return LearningGenerationNotificationRouteMessage(
      taskId: taskId,
      route: route,
    );
  }

  static Map<String, Object?>? _stringKeyedMap(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    return <String, Object?>{
      for (final entry in raw.entries) entry.key.toString(): entry.value,
    };
  }

  static int? _asInt(Object? value) {
    return switch (value) {
      int() => value,
      num() => value.toInt(),
      _ => null,
    };
  }

  static LearningGenerationStage? _stageByName(String name) {
    for (final stage in LearningGenerationStage.values) {
      if (stage.name == name) {
        return stage;
      }
    }
    return null;
  }

  static LearningGenerationTaskPhase? _phaseByName(String name) {
    for (final phase in LearningGenerationTaskPhase.values) {
      if (phase.name == name) {
        return phase;
      }
    }
    return null;
  }

  static LearningGenerationFailureKind? _failureByName(String name) {
    for (final kind in LearningGenerationFailureKind.values) {
      if (kind.name == name) {
        return kind;
      }
    }
    return null;
  }
}
