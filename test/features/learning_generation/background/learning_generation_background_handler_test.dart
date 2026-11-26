import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_handler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/learning_generation_background_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = LearningGenerationTaskMessageCodec();

  test('progress message round-trips without source text', () {
    final progress = LearningGenerationTaskProgress(
      completedChunks: 3,
      totalChunks: 8,
      activeChunks: 2,
      stage: LearningGenerationStage.reviewing,
      currentChunkIndex: 3,
      retryingChunks: {3, 4},
      nextAutoRetryAt: DateTime.utc(2026, 10, 28, 9, 0, 8),
    );
    final encoded = codec.encodeProgress(
      taskId: 'learning.test',
      phase: LearningGenerationTaskPhase.running,
      progress: progress,
    );

    expect(encoded.keys, {
      'type',
      'taskId',
      'phase',
      'completed',
      'total',
      'active',
      'failure',
      'stage',
      'currentChunk',
      'retryingChunks',
      'nextRetryAt',
    });
    expect(jsonEncode(encoded), isNot(contains('绝不进入通知的原文')));

    final decoded = codec.decode(encoded);
    expect(decoded, isA<LearningGenerationProgressMessage>());
    final message = decoded! as LearningGenerationProgressMessage;
    expect(message.taskId, 'learning.test');
    expect(message.phase, LearningGenerationTaskPhase.running);
    expect(message.progress.completedChunks, 3);
    expect(message.progress.totalChunks, 8);
    expect(message.progress.activeChunks, 2);
    expect(message.progress.stage, LearningGenerationStage.reviewing);
    expect(message.progress.currentChunkIndex, 3);
    expect(message.progress.retryingChunks, {3, 4});
    expect(
      message.progress.nextAutoRetryAt,
      DateTime.utc(2026, 10, 28, 9, 0, 8),
    );
    expect(message.failureKind, isNull);
  });

  test('stop auto retry message is recognized', () {
    final encoded = codec.encodeStopAutoRetry('learning.test');
    final decoded = codec.decode(encoded);

    expect(decoded, isA<LearningGenerationStopAutoRetryMessage>());
    expect(
      (decoded! as LearningGenerationStopAutoRetryMessage).taskId,
      'learning.test',
    );
  });

  test('cancel message is recognized', () {
    final encoded = codec.encodeCancel('learning.test');
    final decoded = codec.decode(encoded);

    expect(codec.isCancel(encoded), isTrue);
    expect(decoded, isA<LearningGenerationCancelMessage>());
    expect(
      (decoded! as LearningGenerationCancelMessage).taskId,
      'learning.test',
    );
  });

  test('notification route message is recognized', () {
    final encoded = codec.encodeNotificationRoute(
      taskId: 'learning.test',
      route: LearningGenerationBackgroundRoutes.progress,
    );
    final decoded = codec.decode(encoded);

    expect(decoded, isA<LearningGenerationNotificationRouteMessage>());
    final message = decoded! as LearningGenerationNotificationRouteMessage;
    expect(message.taskId, 'learning.test');
    expect(message.route, '/learning/generate/progress');
  });

  test('unknown message is ignored safely', () {
    expect(codec.decode('unknown'), isNull);
    expect(codec.decode({'type': 'progress'}), isNull);
    expect(
      codec.decode({
        'type': 'progress',
        'taskId': 'learning.test',
        'phase': 'not-a-phase',
        'completed': 1,
        'total': 2,
        'active': 0,
      }),
      isNull,
    );
    expect(codec.isCancel({'type': 'other'}), isFalse);
  });

  test('notification stop pauses without deleting the task', () async {
    final store = FakeLearningGenerationTaskStore();
    final singleChunk = _snapshot().copyWith(
      chunks: const [LearningMaterialChunk(index: 0, text: 'chunk zero')],
      retryPolicy: const GenerationRetryPolicy(),
      failedChunkIndices: const {0},
    );
    store.snapshot = singleChunk;
    final messages = <Object>[];
    final handler = LearningGenerationTaskHandler(
      executor: ScriptedTaskRunnerExecutor(
        store: store,
        generatorFactory: (model, apiKey, outputModes) =>
            _FailingBeforeSendGenerator(),
      ),
      taskIdReader: () async => 'learning.test',
      messageSender: messages.add,
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
    );

    final running = handler.onStart(
      DateTime.utc(2026, 10, 28),
      TaskStarter.developer,
    );
    // Both chunks must have recorded their typed failures and scheduled their
    // single auto retry before the notification stop is exercised.
    for (var i = 0; i < 100; i++) {
      final checkpoints = store.snapshot?.chunkCheckpoints ?? const [];
      if (checkpoints.isNotEmpty &&
          checkpoints.every((c) => c.failure != null)) {
        break;
      }
      await pumpEventQueue();
    }

    handler.onNotificationButtonPressed('pause');
    await running;

    final snapshot = store.snapshot;
    expect(snapshot!.phase, LearningGenerationTaskPhase.paused);
    expect(snapshot.retryPolicy.networkAutoRetryEnabled, isFalse);
    // The failed segment keeps its typed failure; the pending retry deadline
    // is cleared and the auto-retry policy stays disabled after the stop.
    final failedCheckpoint = snapshot.chunkCheckpoints.firstWhere(
      (c) => c.index == 0,
    );
    expect(
      failedCheckpoint.failure?.category,
      GenerationFailureCategory.networkBeforeSend,
    );
    expect(failedCheckpoint.nextAutoRetryAt, isNull);
    expect(
      snapshot.chunkCheckpoints.every((c) => c.nextAutoRetryAt == null),
      isTrue,
    );
  });

  test('stop auto retry command reaches the run control', () async {
    final executor = _FakeExecutor(gate: Completer<void>());
    final handler = LearningGenerationTaskHandler(
      executor: executor,
      taskIdReader: () async => 'learning.test',
      messageSender: (_) {},
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
    );

    final running = handler.onStart(
      DateTime.utc(2026, 10, 28),
      TaskStarter.developer,
    );
    await pumpEventQueue();
    expect(executor.control, isNotNull);
    expect(executor.control!.stopAutoRetryRequested, isFalse);

    handler.onReceiveData(codec.encodeStopAutoRetry('learning.test'));
    expect(executor.control!.stopAutoRetryRequested, isTrue);

    executor.gate!.complete();
    await running;
  });

  test(
    'service destruction interrupts the run instead of cancelling it',
    () async {
      final executor = _FakeExecutor(gate: Completer<void>());
      final handler = LearningGenerationTaskHandler(
        executor: executor,
        taskIdReader: () async => 'learning.test',
        messageSender: (_) {},
        notificationUpdater: (_, _) async {},
        runtimeInitializer: () async {},
      );

      final running = handler.onStart(
        DateTime.utc(2026, 10, 28),
        TaskStarter.developer,
      );
      await pumpEventQueue();

      handler.onDestroy(DateTime.utc(2026, 10, 28), false);

      expect(executor.control!.interruptRequested, isTrue);
      expect(executor.cancelToken!.isCancelled, isTrue);

      executor.gate!.complete();
      await running;
    },
  );

  test('explicit user cancel does not request an interrupt', () async {
    final executor = _FakeExecutor(gate: Completer<void>());
    final handler = LearningGenerationTaskHandler(
      executor: executor,
      taskIdReader: () async => 'learning.test',
      messageSender: (_) {},
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
    );

    final running = handler.onStart(
      DateTime.utc(2026, 10, 28),
      TaskStarter.developer,
    );
    await pumpEventQueue();

    handler.onReceiveData(codec.encodeCancel('learning.test'));
    expect(executor.control!.interruptRequested, isFalse);
    expect(executor.cancelToken!.isCancelled, isTrue);

    executor.gate!.complete();
    await running;
  });
  test(
    'legacy cancel notification button maps to pause compatibility',
    () async {
      final executor = _FakeExecutor(gate: Completer<void>());
      final handler = LearningGenerationTaskHandler(
        executor: executor,
        taskIdReader: () async => 'learning.test',
        messageSender: (_) {},
        notificationUpdater: (_, _) async {},
        runtimeInitializer: () async {},
      );

      final running = handler.onStart(
        DateTime.utc(2026, 10, 28),
        TaskStarter.developer,
      );
      await pumpEventQueue();
      expect(executor.control, isNotNull);
      expect(executor.control!.stopAutoRetryRequested, isFalse);

      // Older notification layouts used the id 'cancel' for the stop button;
      // it must keep pausing the pending auto retry, never cancel the task.
      handler.onNotificationButtonPressed(
        LearningGenerationNotificationButtonIds.legacyCancel,
      );
      expect(executor.control!.stopAutoRetryRequested, isTrue);
      expect(executor.cancelToken!.isCancelled, isFalse);

      executor.gate!.complete();
      await running;
    },
  );

  test('notification permission denial keeps the task usable', () async {
    final gateway = _FakeGateway(permission: NotificationPermission.denied);
    final service = FlutterLearningGenerationBackgroundService(
      gateway: gateway,
    );

    await service.start('learning.test');

    expect(gateway.permissionChecks, 1);
    expect(gateway.startedTaskId, 'learning.test');
    expect(service.notificationWarning, contains('通知权限'));
    expect(service.notificationWarning, contains('仍会继续'));
    await service.dispose();
  });

  test('service stopAutoRetry sends the stop command', () async {
    final gateway = _FakeGateway(permission: NotificationPermission.granted);
    final service = FlutterLearningGenerationBackgroundService(
      gateway: gateway,
    );

    await service.start('learning.test');
    await service.stopAutoRetry();

    expect(gateway.stopAutoRetryCommands, ['learning.test']);
    await service.dispose();
  });

  test('missing task id updates the notification to failure', () async {
    final updates = <String>[];
    final handler = LearningGenerationTaskHandler(
      executor: _FakeExecutor(),
      taskIdReader: () async => null,
      messageSender: (_) {},
      notificationUpdater: (title, text) async {
        updates.add('$title|$text');
      },
      runtimeInitializer: () async {},
    );

    await handler.onStart(DateTime.utc(2026, 10, 28), TaskStarter.developer);

    expect(updates.single, contains('学习资料生成失败'));
  });

  test(
    'handler forwards the persisted retry phase and notification label',
    () async {
      final messages = <Object>[];
      final updates = <String>[];
      final executor = _PhaseEmittingExecutor(
        LearningGenerationTaskPhase.retryScheduled,
      );
      final handler = LearningGenerationTaskHandler(
        executor: executor,
        taskIdReader: () async => 'learning.test',
        messageSender: messages.add,
        notificationUpdater: (title, text) async {
          updates.add('$title|$text');
        },
        runtimeInitializer: () async {},
      );

      await handler.onStart(DateTime.utc(2026, 10, 28), TaskStarter.developer);

      final progressMessage =
          codec.decode(messages.first)! as LearningGenerationProgressMessage;
      expect(progressMessage.phase, LearningGenerationTaskPhase.retryScheduled);
      expect(progressMessage.progress.nextAutoRetryAt, isNotNull);
      expect(updates, contains('学习资料生成等待自动重试|已生成 1/2 段'));
    },
  );
  test('handler stops the service after cancellation', () async {
    final messages = <Object>[];
    var stopCalls = 0;
    final handler = LearningGenerationTaskHandler(
      executor: _FakeExecutor(phase: LearningGenerationTaskPhase.cancelled),
      taskIdReader: () async => 'learning.test',
      messageSender: messages.add,
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
      serviceStopper: () async {
        stopCalls++;
      },
    );

    await handler.onStart(DateTime.utc(2026, 10, 28), TaskStarter.developer);

    final finalMessage =
        codec.decode(messages.last)! as LearningGenerationProgressMessage;
    expect(finalMessage.phase, LearningGenerationTaskPhase.cancelled);
    expect(stopCalls, 1);
  });

  test('handler stops the service after failure', () async {
    final messages = <Object>[];
    var stopCalls = 0;
    final handler = LearningGenerationTaskHandler(
      executor: _FakeExecutor(phase: LearningGenerationTaskPhase.failed),
      taskIdReader: () async => 'learning.test',
      messageSender: messages.add,
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
      serviceStopper: () async {
        stopCalls++;
      },
    );

    await handler.onStart(DateTime.utc(2026, 10, 28), TaskStarter.developer);

    final finalMessage =
        codec.decode(messages.last)! as LearningGenerationProgressMessage;
    expect(finalMessage.phase, LearningGenerationTaskPhase.failed);
    expect(stopCalls, 1);
  });

  test('handler stops the service when the run throws', () async {
    final messages = <Object>[];
    var stopCalls = 0;
    final handler = LearningGenerationTaskHandler(
      executor: const _ThrowingExecutor(),
      taskIdReader: () async => 'learning.test',
      messageSender: messages.add,
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
      serviceStopper: () async {
        stopCalls++;
      },
    );

    await handler.onStart(DateTime.utc(2026, 10, 28), TaskStarter.developer);

    final finalMessage =
        codec.decode(messages.last)! as LearningGenerationProgressMessage;
    expect(finalMessage.phase, LearningGenerationTaskPhase.failed);
    expect(stopCalls, 1);
  });

  test('handler delegates to the executor and sends safe messages', () async {
    final messages = <Object>[];
    final executor = _FakeExecutor();
    final handler = LearningGenerationTaskHandler(
      executor: executor,
      taskIdReader: () async => 'learning.test',
      messageSender: messages.add,
      notificationUpdater: (_, _) async {},
      runtimeInitializer: () async {},
    );

    await handler.onStart(DateTime.utc(2026, 10, 28), TaskStarter.developer);

    expect(executor.taskId, 'learning.test');
    expect(executor.cancelToken, isNotNull);
    expect(messages, hasLength(2));
    final progressMessage =
        codec.decode(messages.first)! as LearningGenerationProgressMessage;
    final finalMessage =
        codec.decode(messages.last)! as LearningGenerationProgressMessage;
    expect(progressMessage.progress.completedChunks, 1);
    expect(progressMessage.phase, LearningGenerationTaskPhase.running);
    expect(finalMessage.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(finalMessage.progress.completedChunks, 2);
  });
}

LearningGenerationTaskSnapshot _snapshot() {
  final now = DateTime.utc(2026, 10, 28);
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.test',
    packId: 'generated.test',
    phase: LearningGenerationTaskPhase.running,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot(
      profileId: 'profile-1',
      spaceId: SpaceId.guest(),
      displayName: '测试模型',
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'http://127.0.0.1:8080',
      endpointPath: '/v1/chat/completions',
      modelId: 'test-model',
      createdAt: now,
      updatedAt: now,
    ),
    progress: const LearningGenerationTaskProgress(
      completedChunks: 2,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
    chunks: const [
      LearningMaterialChunk(index: 0, text: 'chunk zero'),
      LearningMaterialChunk(index: 1, text: 'chunk one'),
    ],
  );
}

class _PhaseEmittingExecutor implements LearningGenerationBackgroundExecutor {
  _PhaseEmittingExecutor(this.phase);

  final LearningGenerationTaskPhase phase;

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    onPhase?.call(phase);
    final retryProgress = LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      currentChunkIndex: 1,
      retryingChunks: {1},
      nextAutoRetryAt: DateTime.utc(2026, 10, 28, 12, 0, 8),
    );
    onProgress(retryProgress);
    return _snapshot().copyWith(phase: phase, progress: retryProgress);
  }
}

class _FakeExecutor implements LearningGenerationBackgroundExecutor {
  _FakeExecutor({
    this.phase = LearningGenerationTaskPhase.awaitingMerge,
    this.gate,
  });

  final LearningGenerationTaskPhase phase;
  final Completer<void>? gate;
  String? taskId;
  CancelToken? cancelToken;
  LearningGenerationTaskControl? control;

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    this.taskId = taskId;
    this.cancelToken = cancelToken;
    this.control = control;
    final gate = this.gate;
    if (gate != null) {
      await gate.future;
    }
    onProgress(
      const LearningGenerationTaskProgress(
        completedChunks: 1,
        totalChunks: 2,
        activeChunks: 1,
        stage: LearningGenerationStage.generating,
      ),
    );
    return _snapshot().copyWith(
      phase: phase,
      progress: const LearningGenerationTaskProgress(
        completedChunks: 2,
        totalChunks: 2,
        activeChunks: 0,
        stage: LearningGenerationStage.generating,
      ),
    );
  }
}

/// Executor double whose run always fails, so the handler's catch path is
/// exercised (including the terminal service stop).
class _ThrowingExecutor implements LearningGenerationBackgroundExecutor {
  const _ThrowingExecutor();

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    throw LearningGenerationException(LearningGenerationFailureKind.network);
  }
}

class _FakeGateway implements LearningGenerationForegroundTaskGateway {
  _FakeGateway({required this.permission});

  final NotificationPermission permission;
  int permissionChecks = 0;
  String? startedTaskId;
  final List<String> stopAutoRetryCommands = [];
  void Function(Object data)? callback;

  @override
  void addTaskDataCallback(void Function(Object data) callback) {
    this.callback = callback;
  }

  @override
  Future<NotificationPermission> ensureNotificationPermission() async {
    permissionChecks++;
    return permission;
  }

  @override
  void initializeCommunicationPort() {}

  @override
  void removeTaskDataCallback(void Function(Object data) callback) {
    if (this.callback == callback) {
      this.callback = null;
    }
  }

  @override
  void sendCancelCommand(String taskId) {}

  @override
  void sendStopAutoRetryCommand(String taskId) {
    stopAutoRetryCommands.add(taskId);
  }

  @override
  Future<void> startTaskService(String taskId) async {
    startedTaskId = taskId;
  }

  @override
  Future<void> stopTaskService() async {}

  @override
  Future<void> updateNotification({
    required String title,
    required String text,
  }) async {}
}

/// Generator double whose every word request fails before the request was
/// sent, so the shared scheduler schedules exactly one auto retry per word.
class _FailingBeforeSendGenerator implements LearningMaterialGenerator {
  @override
  StructuredLlmClient get llm => throw UnimplementedError();

  @override
  SpaceId get space => SpaceId.guest();

  @override
  LearningMaterialPrompts get prompts => throw UnimplementedError();

  @override
  ChunkDraftDecoder get decoder => throw UnimplementedError();

  @override
  WordExtractionDecoder get wordDecoder => throw UnimplementedError();

  @override
  StructuredOutputModeCache get outputModes => StructuredOutputModeCache();

  @override
  Future<WordExtraction> extractWordsOnce({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    throw LearningGenerationException(
      LearningGenerationFailureKind.network,
      requestDefinitelyNotSent: true,
    );
  }

  @override
  Future<ReviewedChunkDraft> generate({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<ChunkDraft> generateDraft({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    throw LearningGenerationException(
      LearningGenerationFailureKind.network,
      requestDefinitelyNotSent: true,
    );
  }

  @override
  Future<ChunkDraft> repairDraft({
    required LearningMaterialChunk chunk,
    required ChunkRepairCheckpoint repair,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<ReviewedChunkDraft> reviewDraft({
    required LearningMaterialChunk chunk,
    required ChunkDraft initial,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<ChunkWordDraft> reviewWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<WordExtraction> extractWords({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    return WordExtraction(
      title: '测试',
      description: '测试描述',
      language: const LearningLanguage(code: 'en', name: '英语'),
      words: const [ExtractedWord(headword: 'word')],
    );
  }

  @override
  Future<ChunkWordDraft> generateWordDraft({
    required LearningMaterialChunk chunk,
    required ExtractedWord word,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    throw LearningGenerationException(
      LearningGenerationFailureKind.network,
      requestDefinitelyNotSent: true,
    );
  }

  @override
  Future<WordCoreDraft> generateWordCore({
    required LearningMaterialChunk chunk,
    required ExtractedWord word,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    throw LearningGenerationException(
      LearningGenerationFailureKind.network,
      requestDefinitelyNotSent: true,
    );
  }

  @override
  Future<QuestionBatchDecodeResult> generateQuestions({
    required LearningMaterialChunk chunk,
    required WordCoreDraft core,
    required Set<String> targetFormKeys,
    required List<ChunkQuestionDraft> existingQuestions,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    throw UnimplementedError();
  }
}
