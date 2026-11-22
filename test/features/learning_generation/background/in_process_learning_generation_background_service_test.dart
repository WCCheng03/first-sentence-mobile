import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/in_process_learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_handler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/learning_generation_background_fakes.dart';

void main() {
  late _ScriptedExecutor executor;
  late FakeLearningGenerationTaskStore store;
  late InProcessLearningGenerationBackgroundService service;

  setUp(() {
    executor = _ScriptedExecutor();
    store = FakeLearningGenerationTaskStore();
    service = InProcessLearningGenerationBackgroundService(
      executor: executor,
      taskStore: store,
    );
  });

  tearDown(() async {
    await service.dispose();
  });

  test(
    'in-process service emits the same phases as the background service',
    () async {
      executor.result = _snapshot(
        phase: LearningGenerationTaskPhase.awaitingMerge,
      );
      store.snapshot = _snapshot();
      final phases = <LearningGenerationTaskPhase>[];
      final sub = service.phases.listen(phases.add);

      await service.start('task-1');
      await pumpEventQueue();

      expect(
        phases,
        containsAllInOrder([
          LearningGenerationTaskPhase.running,
          LearningGenerationTaskPhase.awaitingMerge,
        ]),
      );
      await sub.cancel();
    },
  );

  test('start forwards progress events from the shared executor', () async {
    executor.result = _snapshot(
      phase: LearningGenerationTaskPhase.awaitingMerge,
    );
    store.snapshot = _snapshot();
    final progress = <LearningGenerationTaskProgress>[];
    final sub = service.progress.listen(progress.add);

    await service.start('task-1');
    await pumpEventQueue();

    expect(progress, hasLength(1));
    expect(progress.single.totalChunks, 2);
    expect(progress.single.activeChunks, 1);
    await sub.cancel();
  });

  test('start runs the shared executor with the task id and control', () async {
    executor.result = _snapshot();
    store.snapshot = _snapshot();

    await service.start('task-1');
    await pumpEventQueue();

    expect(executor.taskIds, ['task-1']);
    expect(executor.controls, hasLength(1));
    expect(executor.cancelTokens, hasLength(1));
    expect(executor.cancelTokens.single.isCancelled, isFalse);
  });

  test('start never resurrects a deleted task', () async {
    final phases = <LearningGenerationTaskPhase>[];
    final sub = service.phases.listen(phases.add);

    await service.start('missing-task');
    await pumpEventQueue();

    expect(executor.runs, 0);
    expect(phases, contains(LearningGenerationTaskPhase.failed));
    await sub.cancel();
  });

  test('start is idempotent while the same task is still running', () async {
    store.snapshot = _snapshot();
    executor.gate = Completer<void>();

    await service.start('task-1');
    await service.start('task-1');

    expect(executor.runs, 1);

    executor.gate!.complete();
    await pumpEventQueue();
  });

  test(
    'cancel stops the active in-process run without deleting state',
    () async {
      store.snapshot = _snapshot();
      executor.gate = Completer<void>();

      await service.start('task-1');
      await service.cancel();

      expect(executor.cancelTokens.single.isCancelled, isTrue);
      expect(store.snapshot, isNotNull);

      executor.gate!.complete();
      await pumpEventQueue();
    },
  );

  test('stopAutoRetry signals the active run control only', () async {
    store.snapshot = _snapshot();
    executor.gate = Completer<void>();

    await service.start('task-1');
    await service.stopAutoRetry();

    expect(executor.controls.single.stopAutoRetryRequested, isTrue);
    expect(executor.cancelTokens.single.isCancelled, isFalse);

    executor.gate!.complete();
    await pumpEventQueue();
  });

  test('stop cancels the active run and waits for it to finish', () async {
    store.snapshot = _snapshot();
    executor.gate = Completer<void>();

    await service.start('task-1');
    var stopped = false;
    final stopping = service.stop().then((_) => stopped = true);
    await pumpEventQueue();
    expect(stopped, isFalse);

    executor.gate!.complete();
    await stopping;

    expect(stopped, isTrue);
    expect(executor.cancelTokens.single.isCancelled, isTrue);
  });

  test('infrastructure failure surfaces the failed phase', () async {
    store.snapshot = _snapshot();
    executor.error = LearningGenerationException(
      LearningGenerationFailureKind.unknown,
    );
    final phases = <LearningGenerationTaskPhase>[];
    final sub = service.phases.listen(phases.add);

    await service.start('task-1');
    await pumpEventQueue();

    expect(phases, contains(LearningGenerationTaskPhase.failed));
    await sub.cancel();
  });

  test('dispose cancels the active run and closes the streams', () async {
    store.snapshot = _snapshot();
    executor.gate = Completer<void>();
    await service.start('task-1');

    final disposing = service.dispose();
    executor.gate!.complete();
    await disposing;

    expect(executor.cancelTokens.single.isCancelled, isTrue);
    await expectLater(service.progress, emitsDone);
  });
}

class _ScriptedExecutor implements LearningGenerationBackgroundExecutor {
  LearningGenerationTaskSnapshot? result;
  Object? error;
  Completer<void>? gate;

  int runs = 0;
  final List<String> taskIds = [];
  final List<LearningGenerationTaskControl> controls = [];
  final List<CancelToken> cancelTokens = [];

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    runs++;
    taskIds.add(taskId);
    controls.add(control);
    cancelTokens.add(cancelToken);
    onPhase?.call(LearningGenerationTaskPhase.running);
    onProgress(
      const LearningGenerationTaskProgress(
        completedChunks: 0,
        totalChunks: 2,
        activeChunks: 1,
        stage: LearningGenerationStage.generating,
      ),
    );
    final gate = this.gate;
    if (gate != null) {
      await gate.future;
    }
    final error = this.error;
    if (error != null) {
      throw error;
    }
    return result!;
  }
}

LearningGenerationTaskSnapshot _snapshot({
  String taskId = 'task-1',
  LearningGenerationTaskPhase phase = LearningGenerationTaskPhase.running,
}) {
  final now = DateTime.utc(2026, 11, 2, 9);
  final profile = LlmProfile(
    id: 'profile-1',
    spaceId: SpaceId.guest(),
    displayName: '测试模型',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'http://127.0.0.1:8080',
    endpointPath: '/v1/chat/completions',
    modelId: 'test-model',
    createdAt: now,
    updatedAt: now,
  );
  return LearningGenerationTaskSnapshot(
    taskId: taskId,
    packId: 'generated.test',
    phase: phase,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(profile),
    progress: const LearningGenerationTaskProgress(
      completedChunks: 0,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
  );
}
