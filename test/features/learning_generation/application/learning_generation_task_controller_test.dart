import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/generated_draft_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_fakes.dart';

void main() {
  late _MemoryTaskStore store;
  late _FakeBackgroundService background;
  late _MemoryGeneratedDraftStore draftStore;
  late _FakePackMerger merger;
  late List<_RestoreCall> restores;
  late AppDiagnostics diagnostics;
  late LearningGenerationTaskController controller;
  late StructuredOutputModeCache outputModes;
  final clock = FixedLearningClock(DateTime.utc(2026, 10, 28, 12));

  setUp(() {
    store = _MemoryTaskStore();
    background = _FakeBackgroundService();
    draftStore = _MemoryGeneratedDraftStore();
    merger = _FakePackMerger();
    restores = [];
    diagnostics = AppDiagnostics(
      store: MemoryDiagnosticLogStore(),
      clock: () => clock.nowUtc(),
    );
    outputModes = StructuredOutputModeCache();
    controller = LearningGenerationTaskController(
      store: store,
      draftStore: draftStore,
      backgroundService: background,
      uuid: SequentialUuid(),
      clock: clock,
      merger: merger,
      diagnostics: diagnostics,
      outputModes: outputModes,
      restoreDraft: (draft, choices, {draftRestoredFromBackup = false}) {
        restores.add(
          _RestoreCall(
            draft,
            choices,
            restoredFromBackup: draftRestoredFromBackup,
          ),
        );
      },
    );
  });

  tearDown(() async {
    controller.dispose();
    await background.dispose();
  });

  test('start persists encrypted source and starts the service', () async {
    await controller.start(
      file: _file('hello world'),
      profile: _profile(),
      language: const LearningLanguage(code: 'ja', name: '日语'),
    );

    final snapshot = store.snapshot;
    expect(snapshot, isNotNull);
    expect(snapshot!.taskId, startsWith('learning.'));
    expect(snapshot.packId, startsWith('generated.'));
    expect(snapshot.phase, LearningGenerationTaskPhase.preparing);
    expect(snapshot.model.profileId, 'profile-1');
    expect(snapshot.language?.code, 'ja');
    expect(snapshot.language?.name, '日语');
    expect(snapshot.sourceFileName, 'notes.txt');
    expect(store.sourceBytes[snapshot.taskId], isNotEmpty);
    expect(background.startedTaskIds, [snapshot.taskId]);
    expect(controller.state.snapshot, snapshot);
    expect(controller.state.busy, isFalse);
    expect(controller.state.failure, isNull);
  });

  test('start reports started for a fresh task', () async {
    final result = await controller.start(
      file: _file('fresh task'),
      profile: _profile(),
    );

    expect(result, LearningGenerationStartResult.started);
  });

  test('start never silently succeeds while another task exists', () async {
    final first = await controller.start(
      file: _file('first task'),
      profile: _profile(),
    );
    final second = await controller.start(
      file: _file('second task'),
      profile: _profile(),
    );

    expect(first, LearningGenerationStartResult.started);
    expect(second, LearningGenerationStartResult.alreadyActive);
    expect(store.snapshot, isNotNull);
    expect(store.snapshot!.sourceFileName, 'notes.txt');
  });

  test('start persists the requested retry policy', () async {
    const policy = GenerationRetryPolicy(
      networkAutoRetryEnabled: false,
      retryDelay: Duration(seconds: 3),
    );

    await controller.start(
      file: _file('policy source'),
      profile: _profile(),
      retryPolicy: policy,
    );

    expect(store.snapshot!.retryPolicy.networkAutoRetryEnabled, isFalse);
    expect(store.snapshot!.retryPolicy.retryDelay, const Duration(seconds: 3));
  });

  test('new task starts with a clean foreground mode cache', () async {
    outputModes.remember('learning_word_core', StructuredOutputMode.toolCall);

    await controller.start(file: _file('hello world'), profile: _profile());

    expect(outputModes.modeFor('learning_word_core'), isNull);
    expect(store.snapshot?.structuredOutputModes, isEmpty);
  });

  test(
    'bootstrap hydrates the foreground mode cache from the snapshot',
    () async {
      await store.writeSnapshot(
        _snapshot(phase: LearningGenerationTaskPhase.ready).copyWith(
          structuredOutputModes: const {
            'learning_word_core': StructuredOutputMode.jsonObject,
          },
        ),
      );

      await controller.bootstrap();

      expect(
        outputModes.modeFor('learning_word_core'),
        StructuredOutputMode.jsonObject,
      );
    },
  );

  test('live runner completion hydrates the foreground mode cache before re-review', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.running,
      source: _source(),
      chunks: _chunks(),
      completedChunks: [_completed(0)],
    );
    await controller.bootstrap();
    outputModes.clear();

    store.snapshot = store.snapshot!.copyWith(
      phase: LearningGenerationTaskPhase.awaitingMerge,
      completedChunks: [_completed(0), _completed(1)],
      structuredOutputModes: const {
        'learning_word_core': StructuredOutputMode.textJson,
      },
    );
    background.emitPhase(LearningGenerationTaskPhase.awaitingMerge);
    await _waitUntil(
      () =>
          controller.state.snapshot?.phase == LearningGenerationTaskPhase.ready,
    );

    expect(
      outputModes.modeFor('learning_word_core'),
      StructuredOutputMode.textJson,
    );
  });

  test(
    'start returns failed and leaves no partial task on store failure',
    () async {
      store.failWrites = true;

      final result = await controller.start(
        file: _file('doomed task'),
        profile: _profile(),
      );

      expect(result, LearningGenerationStartResult.failed);
      expect(controller.state.snapshot, isNull);
      expect(
        controller.state.failure?.kind,
        LearningGenerationFailureKind.unknown,
      );
      expect(
        controller.state.failure?.stage,
        LearningGenerationStage.generating,
      );
      expect(background.stopCalls, greaterThanOrEqualTo(1));
    },
  );

  test('discardActiveTask deletes the active task explicitly', () async {
    await controller.start(file: _file('discard me'), profile: _profile());

    final discarded = await controller.discardActiveTask();

    expect(discarded, isTrue);
    expect(store.snapshot, isNull);
    expect(store.sourceBytes, isEmpty);
    expect(controller.state.snapshot, isNull);
  });

  test('discardActiveTask without an active task is a safe no-op', () async {
    expect(await controller.discardActiveTask(), isFalse);
  });

  test('bootstrap expires a task exactly at its deadline', () async {
    final snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.paused,
      updatedAt: clock.nowUtc().subtract(const Duration(days: 30)),
    );
    store.snapshot = snapshot;

    await controller.bootstrap();

    expect(store.snapshot, isNull);
    expect(store.expiredNotice?.taskId, snapshot.taskId);
    expect(store.expiredNotice?.expiredAt, snapshot.expiresAt);
    expect(controller.state.snapshot, isNull);
  });

  test(
    'bootstrap treats an expired-phase snapshot as a one-time notice',
    () async {
      final snapshot = _snapshot(phase: LearningGenerationTaskPhase.expired);
      store.snapshot = snapshot;

      await controller.bootstrap();

      expect(store.snapshot, isNull);
      expect(store.expiredNotice?.taskId, snapshot.taskId);
      expect(store.expiredNotice?.expiredAt, snapshot.expiresAt);
      expect(controller.state.snapshot, isNull);
      expect(background.startedTaskIds, isEmpty);
    },
  );

  test('concurrent starts create only one task', () async {
    await Future.wait([
      controller.start(file: _file('first'), profile: _profile()),
      controller.start(file: _file('second'), profile: _profile()),
    ]);

    expect(background.startedTaskIds, hasLength(1));
    expect(store.snapshot, isNotNull);
    expect(controller.state.snapshot!.taskId, background.startedTaskIds.single);
  });

  test('a second start is rejected while a task is active', () async {
    await controller.start(file: _file('first source'), profile: _profile());
    final firstTaskId = store.snapshot!.taskId;

    await controller.start(file: _file('second source'), profile: _profile());

    expect(background.startedTaskIds, [firstTaskId]);
    expect(store.snapshot!.taskId, firstTaskId);
    expect(
      String.fromCharCodes(store.sourceBytes[firstTaskId]!),
      'first source',
    );
  });

  test(
    'bootstrap restores an active snapshot and resumes the service',
    () async {
      final initial = _snapshot(
        phase: LearningGenerationTaskPhase.running,
        runningChunkIndices: {1},
        completedChunks: [_completed(0)],
        chunks: _chunks(),
      );
      store.snapshot = initial;

      await controller.bootstrap();

      expect(controller.state.snapshot!.taskId, initial.taskId);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.running,
      );
      expect(controller.state.snapshot!.runningChunkIndices, isEmpty);
      expect(controller.state.snapshot!.completedChunks, hasLength(1));
      expect(background.startedTaskIds, [initial.taskId]);
      expect(store.snapshot!.runningChunkIndices, isEmpty);
    },
  );

  test(
    'bootstrap restores retryScheduled, preserves deadline, and starts service',
    () async {
      final deadline = clock.nowUtc().add(const Duration(seconds: 8));
      final retry = GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.reviewing,
        chunkIndex: 0,
        requestDefinitelyNotSent: true,
      );
      final initial =
          _snapshot(
            phase: LearningGenerationTaskPhase.retryScheduled,
            chunks: _chunks(),
            failureKind: LearningGenerationFailureKind.network,
          ).copyWith(
            chunkCheckpoints: [
              GenerationChunkCheckpoint(
                index: 0,
                initialDraft: _completed(0).draft.initial,
                failure: retry,
                networkAutoRetriesUsed: 1,
                nextAutoRetryAt: deadline,
              ),
            ],
            progress: LearningGenerationTaskProgress(
              completedChunks: 0,
              totalChunks: 2,
              activeChunks: 0,
              stage: LearningGenerationStage.reviewing,
              currentChunkIndex: 0,
              retryingChunks: const {0},
              nextAutoRetryAt: deadline,
            ),
          );
      store.snapshot = initial;

      await controller.bootstrap();

      final restored = controller.state.snapshot!;
      expect(restored.phase, LearningGenerationTaskPhase.retryScheduled);
      expect(restored.progress.nextAutoRetryAt, deadline);
      expect(restored.progress.retryingChunks, {0});
      expect(restored.chunkCheckpoints[0].nextAutoRetryAt, deadline);
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.retryScheduled);
      expect(store.snapshot!.progress.nextAutoRetryAt, deadline);
      expect(background.startedTaskIds, [initial.taskId]);
    },
  );

  test(
    'retryScheduled bootstrap failure preserves deadline across resume',
    () async {
      final deadline = clock.nowUtc().add(const Duration(seconds: 8));
      final retry = GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.reviewing,
        chunkIndex: 0,
        requestDefinitelyNotSent: true,
      );
      final initial =
          _snapshot(
            phase: LearningGenerationTaskPhase.retryScheduled,
            chunks: _chunks(),
            failureKind: LearningGenerationFailureKind.network,
          ).copyWith(
            chunkCheckpoints: [
              GenerationChunkCheckpoint(
                index: 0,
                initialDraft: _completed(0).draft.initial,
                failure: retry,
                networkAutoRetriesUsed: 1,
                nextAutoRetryAt: deadline,
              ),
            ],
            progress: LearningGenerationTaskProgress(
              completedChunks: 0,
              totalChunks: 2,
              activeChunks: 0,
              stage: LearningGenerationStage.reviewing,
              currentChunkIndex: 0,
              retryingChunks: const {0},
              nextAutoRetryAt: deadline,
            ),
          );
      store.snapshot = initial;
      background.failStarts = true;

      await controller.bootstrap();

      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.paused,
      );
      expect(controller.state.snapshot!.progress.nextAutoRetryAt, deadline);
      expect(controller.state.snapshot!.progress.retryingChunks, {0});
      expect(store.snapshot!.progress.nextAutoRetryAt, deadline);
      expect(store.snapshot!.chunkCheckpoints[0].nextAutoRetryAt, deadline);

      background.failStarts = false;
      await controller.resume();

      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.retryScheduled,
      );
      expect(controller.state.snapshot!.progress.nextAutoRetryAt, deadline);
      expect(controller.state.snapshot!.progress.retryingChunks, {0});
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.retryScheduled);
      expect(store.snapshot!.progress.nextAutoRetryAt, deadline);
      expect(background.startedTaskIds, hasLength(2));
    },
  );

  test('bootstrap service failure preserves the existing task', () async {
    final initial = _snapshot(
      phase: LearningGenerationTaskPhase.running,
      chunks: _chunks(),
      completedChunks: [_completed(0)],
      runningChunkIndices: const {1},
    );
    store.snapshot = initial;
    background.failStarts = true;

    await controller.bootstrap();

    expect(controller.state.snapshot, isNotNull);
    expect(controller.state.snapshot!.taskId, initial.taskId);
    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.paused,
    );
    expect(
      controller.state.failure?.kind,
      LearningGenerationFailureKind.unknown,
    );

    await controller.start(
      file: _file('must not overwrite'),
      profile: _profile(),
    );
    expect(background.startedTaskIds, hasLength(1));
    expect(store.snapshot!.taskId, initial.taskId);
  });

  test('bootstrap deletes an expired snapshot and writes a notice', () async {
    final expired = _snapshot(
      phase: LearningGenerationTaskPhase.paused,
      updatedAt: clock.nowUtc().subtract(const Duration(days: 31)),
    );
    store.snapshot = expired;

    await controller.bootstrap();

    expect(store.snapshot, isNull);
    expect(store.sourceBytes, isEmpty);
    expect(store.expiredNotice?.taskId, expired.taskId);
    expect(store.expiredNotice?.expiredAt, expired.expiresAt);
    expect(controller.state.snapshot, isNull);
    expect(background.startedTaskIds, isEmpty);
  });

  test('cancel stops the service and deletes the task', () async {
    await controller.start(file: _file('cancel me'), profile: _profile());

    await controller.cancel();

    expect(background.stopCalls, greaterThanOrEqualTo(1));
    expect(store.snapshot, isNull);
    expect(store.sourceBytes, isEmpty);
    expect(
      store.lastDeletedSnapshot?.phase,
      LearningGenerationTaskPhase.cancelled,
    );
    expect(controller.state.snapshot, isNull);
  });

  test('cancel discards a failed task and stops the service', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.failed,
      failureKind: LearningGenerationFailureKind.unknown,
    );
    await controller.bootstrap();
    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.failed,
    );
    expect(background.stopCalls, 0);

    await controller.cancel();

    expect(background.stopCalls, 1);
    expect(store.snapshot, isNull);
    expect(store.sourceBytes, isEmpty);
    expect(
      store.lastDeletedSnapshot?.phase,
      LearningGenerationTaskPhase.cancelled,
    );
    expect(controller.state.snapshot, isNull);
  });

  test(
    'start reports a typed start failure when the service cannot start',
    () async {
      background.failStarts = true;

      final result = await controller.start(
        file: _file('service start fails'),
        profile: _profile(),
      );

      expect(result, LearningGenerationStartResult.failed);
      expect(
        controller.state.failure?.kind,
        LearningGenerationFailureKind.taskStartFailed,
      );
      expect(controller.state.failure?.safeMessage, '任务启动失败，请重试');
      expect(store.snapshot, isNull);
      expect(store.sourceBytes, isEmpty);
      expect(background.stopCalls, greaterThanOrEqualTo(1));
    },
  );

  test('progress updates completed, active and retry counts', () async {
    await controller.start(file: _file('progress source'), profile: _profile());

    final retryAt = DateTime.utc(2026, 10, 28, 12, 0, 8);
    background.emitProgress(
      LearningGenerationTaskProgress(
        completedChunks: 2,
        totalChunks: 5,
        activeChunks: 3,
        stage: LearningGenerationStage.reviewing,
        currentChunkIndex: 3,
        retryingChunks: const {3, 4},
        nextAutoRetryAt: retryAt,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final snapshot = controller.state.snapshot!;
    expect(snapshot.progress.completedChunks, 2);
    expect(snapshot.progress.totalChunks, 5);
    expect(snapshot.progress.activeChunks, 3);
    expect(snapshot.progress.stage, LearningGenerationStage.reviewing);
    expect(snapshot.progress.currentChunkIndex, 3);
    expect(snapshot.progress.retryingChunks, {3, 4});
    expect(snapshot.progress.nextAutoRetryAt, retryAt);
    // Persisted retry state promotes the user-visible phase so the retry
    // countdown/stop/immediate-retry body is reachable.
    expect(snapshot.phase, LearningGenerationTaskPhase.retryScheduled);

    // A plain progress event clears the wait again.
    background.emitProgress(
      const LearningGenerationTaskProgress(
        completedChunks: 3,
        totalChunks: 5,
        activeChunks: 2,
        stage: LearningGenerationStage.generating,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.running,
    );
  });

  test(
    'progress updates do not overwrite background completed chunks',
    () async {
      await controller.start(
        file: _file('progress source'),
        profile: _profile(),
      );
      final started = store.snapshot!;
      store.snapshot = started.copyWith(
        phase: LearningGenerationTaskPhase.running,
        chunks: _chunks(),
        completedChunks: [_completed(0)],
        progress: const LearningGenerationTaskProgress(
          completedChunks: 1,
          totalChunks: 2,
          activeChunks: 1,
          stage: LearningGenerationStage.generating,
        ),
      );

      background.emitProgress(
        const LearningGenerationTaskProgress(
          completedChunks: 1,
          totalChunks: 2,
          activeChunks: 1,
          stage: LearningGenerationStage.reviewing,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(store.snapshot!.completedChunks, hasLength(1));
      expect(store.snapshot!.chunks, hasLength(2));
      expect(
        controller.state.snapshot!.progress.stage,
        LearningGenerationStage.reviewing,
      );
    },
  );

  test('resume restarts a paused task with its stored model', () async {
    final initial = _snapshot(
      phase: LearningGenerationTaskPhase.paused,
      chunks: _chunks(),
      completedChunks: [_completed(0)],
      failureKind: LearningGenerationFailureKind.schemaInvalid,
    );
    store.snapshot = initial;
    await controller.bootstrap();

    await controller.resume();

    final snapshot = controller.state.snapshot!;
    expect(snapshot.model.profileId, initial.model.profileId);
    expect(snapshot.phase, LearningGenerationTaskPhase.running);
    expect(snapshot.failureKind, isNull);
    expect(snapshot.completedChunks, hasLength(1));
    expect(background.stopCalls, 1);
    expect(background.startedTaskIds, [initial.taskId]);
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.running);
  });

  test('resume is a no-op when the task is not paused', () async {
    final initial = _snapshot(
      phase: LearningGenerationTaskPhase.running,
      chunks: _chunks(),
      completedChunks: [_completed(0)],
    );
    store.snapshot = initial;
    await controller.bootstrap();

    expect(background.startedTaskIds, [initial.taskId]); // started by bootstrap
    background.startedTaskIds.clear();

    await controller.resume();

    expect(background.stopCalls, 0);
    expect(background.startedTaskIds, isEmpty);
    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.running,
    );
  });

  test('retrySkippedWords resets only skipped units', () async {
    final readyFile = encodeLearningContent(_contentFile(title: '旧草稿'));
    final initial = _gapSnapshot(
      phase: LearningGenerationTaskPhase.paused,
      readyFileJson: readyFile,
    );
    store.snapshot = initial;
    await controller.bootstrap();
    background.startedTaskIds.clear();
    background.onStart = (_) {
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.running);
      expect(store.snapshot!.skippedWords, isEmpty);
      expect(store.snapshot!.skippedChunks, isEmpty);
    };

    final started = await controller.retrySkippedWords();

    final snapshot = controller.state.snapshot!;
    expect(started, isTrue);
    expect(snapshot.phase, LearningGenerationTaskPhase.running);
    expect(snapshot.taskId, initial.taskId);
    expect(snapshot.skippedWords, isEmpty);
    expect(snapshot.skippedChunks, isEmpty);
    expect(
      snapshot.chunkCheckpoints[0].wordStates[0].status,
      GenerationWordStatus.completed,
    );
    expect(
      snapshot.chunkCheckpoints[0].wordStates[0].reviewed?.headword,
      'word0',
    );
    expect(
      snapshot.chunkCheckpoints[0].wordStates[1].status,
      GenerationWordStatus.pending,
    );
    expect(snapshot.chunkCheckpoints[0].wordStates[1].skipReason, isNull);
    expect(snapshot.chunkCheckpoints[0].wordStates[1].repairContexts, isEmpty);
    expect(
      snapshot.chunkCheckpoints[0].wordStates[1].componentRepairResumeCounts,
      isEmpty,
    );
    expect(snapshot.chunkCheckpoints[0].generationAttempts, 4);
    expect(snapshot.chunkCheckpoints[0].reviewedDraft, isNull);
    expect(snapshot.readyFileJson, readyFile);
    expect(snapshot.callCounts.total, initial.callCounts.total);
    expect(controller.state.busy, isFalse);
    expect(background.startedTaskIds, [initial.taskId]);
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.running);
  });

  test('retrySkippedWords clears synthetic chunk-only extraction', () async {
    final readyFile = encodeLearningContent(_contentFile(title: '旧草稿'));
    store.snapshot = _chunkOnlyGapSnapshot(readyFileJson: readyFile);
    await controller.bootstrap();

    final started = await controller.retrySkippedWords();
    final snapshot = controller.state.snapshot!;

    expect(started, isTrue);
    expect(snapshot.chunkCheckpoints[1].extraction, isNull);
    expect(snapshot.chunkCheckpoints[1].wordStates, isEmpty);
    expect(snapshot.chunkCheckpoints[1].reviewedDraft, isNull);
    expect(
      snapshot
          .chunkCheckpoints[0]
          .reviewedDraft
          ?.reviewed
          .words
          .single
          .headword,
      'word0',
    );
    expect(
      snapshot.chunkCheckpoints[0].extraction?.words.single.headword,
      'word0',
    );
    expect(snapshot.skippedWords, isEmpty);
    expect(snapshot.skippedChunks, isEmpty);
  });

  test('retrySkippedWords returns false when no gaps remain', () async {
    final snapshot = _gapSnapshot(
      phase: LearningGenerationTaskPhase.ready,
      includeGaps: false,
    );
    controller.state = LearningGenerationTaskState(snapshot: snapshot);

    expect(await controller.retrySkippedWords(), isFalse);
    expect(background.startedTaskIds, isEmpty);
    expect(controller.state.snapshot, same(snapshot));
  });

  test('retrySkippedWords returns false without a snapshot', () async {
    expect(await controller.retrySkippedWords(), isFalse);
    expect(background.startedTaskIds, isEmpty);
  });

  test('retrySkippedWords returns false while busy', () async {
    final snapshot = _gapSnapshot();
    controller.state = LearningGenerationTaskState(
      snapshot: snapshot,
      busy: true,
    );

    expect(await controller.retrySkippedWords(), isFalse);
    expect(background.startedTaskIds, isEmpty);
    expect(controller.state.snapshot, same(snapshot));
  });

  test(
    'retrySkippedWords returns false outside ready and paused phases',
    () async {
      final snapshot = _gapSnapshot(phase: LearningGenerationTaskPhase.running);
      controller.state = LearningGenerationTaskState(snapshot: snapshot);

      expect(await controller.retrySkippedWords(), isFalse);
      expect(background.startedTaskIds, isEmpty);
      expect(controller.state.snapshot, same(snapshot));
    },
  );

  test(
    'retrySkippedWords does not start the service when persistence fails',
    () async {
      store.snapshot = _gapSnapshot();
      await controller.bootstrap();
      store.failWrites = true;

      expect(await controller.retrySkippedWords(), isFalse);

      expect(background.startedTaskIds, isEmpty);
      expect(controller.state.busy, isFalse);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.paused,
      );
    },
  );

  test(
    'retrySkippedWords restores skipped state when service start fails',
    () async {
      final initial = _gapSnapshot();
      store.snapshot = initial;
      await controller.bootstrap();
      background.failStarts = true;

      expect(await controller.retrySkippedWords(), isFalse);

      final restored = store.snapshot!;
      expect(restored.phase, LearningGenerationTaskPhase.paused);
      expect(restored.skippedWords, initial.skippedWords);
      expect(restored.skippedChunks, initial.skippedChunks);
      expect(
        restored.chunkCheckpoints[0].wordStates[1].status,
        GenerationWordStatus.skipped,
      );
      expect(restored.chunkCheckpoints[0].reviewedDraft, isNotNull);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.paused,
      );
      expect(controller.state.snapshot!.skippedWords, initial.skippedWords);
      expect(controller.state.busy, isFalse);
      expect(
        controller.state.failureKind,
        LearningGenerationFailureKind.taskStartFailed,
      );
      expect(background.stopCalls, 1);
    },
  );

  test(
    'retrySkippedWords keeps taskStartFailed when the best-effort stop fails',
    () async {
      final initial = _gapSnapshot();
      store.snapshot = initial;
      await controller.bootstrap();
      background.failStarts = true;
      background.failStops = true;

      expect(await controller.retrySkippedWords(), isFalse);

      expect(background.stopCalls, 1);
      expect(
        controller.state.failureKind,
        LearningGenerationFailureKind.taskStartFailed,
      );
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.paused);
      expect(store.snapshot!.skippedWords, initial.skippedWords);
      expect(
        store.snapshot!.chunkCheckpoints[0].wordStates[1].status,
        GenerationWordStatus.skipped,
      );
      final recorded = await diagnostics.events();
      expect(
        recorded.map((event) => event.errorType),
        containsAll(['StateError', 'ArgumentError']),
      );
      expect(
        recorded.any(
          (event) =>
              event.stackTrace.contains('Injected service stop failure.'),
        ),
        isFalse,
      );
    },
  );
  test('stopAutoRetry pauses and clears stale retry state', () async {
    final retryAt = DateTime.utc(2026, 10, 28, 12, 0, 8);
    final snapshot =
        _snapshot(
          phase: LearningGenerationTaskPhase.retryScheduled,
          chunks: _chunks(),
          failureKind: LearningGenerationFailureKind.network,
          runningChunkIndices: const {1},
        ).copyWith(
          retryPolicy: const GenerationRetryPolicy(),
          chunkCheckpoints: [
            const GenerationChunkCheckpoint(index: 0),
            GenerationChunkCheckpoint(
              index: 1,
              failure: GenerationFailure(
                kind: LearningGenerationFailureKind.network,
                category: GenerationFailureCategory.networkBeforeSend,
                action: GenerationFailureAction.retryNow,
                stage: LearningGenerationStage.generating,
                chunkIndex: 1,
                requestDefinitelyNotSent: true,
              ),
              nextAutoRetryAt: retryAt,
            ),
          ],
          progress: LearningGenerationTaskProgress(
            completedChunks: 0,
            totalChunks: 2,
            activeChunks: 1,
            stage: LearningGenerationStage.generating,
            currentChunkIndex: 1,
            retryingChunks: const {1},
            nextAutoRetryAt: retryAt,
          ),
        );
    store.snapshot = snapshot;
    await controller.bootstrap();

    await controller.stopAutoRetry();
    await Future<void>.delayed(Duration.zero);

    expect(background.stopAutoRetryCalls, 1);
    final pausedState = controller.state.snapshot!;
    expect(pausedState.phase, LearningGenerationTaskPhase.paused);
    expect(pausedState.progress.nextAutoRetryAt, isNull);
    expect(pausedState.progress.retryingChunks, isEmpty);
    expect(pausedState.progress.activeChunks, 0);
    expect(pausedState.retryPolicy.networkAutoRetryEnabled, isFalse);
    expect(
      pausedState.chunkCheckpoints.every((c) => c.nextAutoRetryAt == null),
      isTrue,
    );

    // The persisted snapshot is normalized too, so no restart can resurrect
    // the pending wait or the enabled policy.
    final persisted = store.snapshot!;
    expect(persisted.phase, LearningGenerationTaskPhase.paused);
    expect(persisted.progress.nextAutoRetryAt, isNull);
    expect(persisted.progress.retryingChunks, isEmpty);
    expect(persisted.retryPolicy.networkAutoRetryEnabled, isFalse);
    expect(
      persisted.chunkCheckpoints.every((c) => c.nextAutoRetryAt == null),
      isTrue,
    );

    final typedFailure = controller.state.failure ?? pausedState.typedFailure;
    expect(typedFailure, isNotNull);
    expect(typedFailure!.category, GenerationFailureCategory.networkBeforeSend);
  });
  test(
    'retryNow resumes a paused task without re-enabling auto retry',
    () async {
      final snapshot =
          _snapshot(
            phase: LearningGenerationTaskPhase.paused,
            chunks: _chunks(),
            completedChunks: [_completed(0)],
            failureKind: LearningGenerationFailureKind.network,
          ).copyWith(
            retryPolicy: const GenerationRetryPolicy(
              networkAutoRetryEnabled: false,
            ),
            chunkCheckpoints: [
              const GenerationChunkCheckpoint(index: 0),
              GenerationChunkCheckpoint(
                index: 1,
                networkAutoRetriesUsed: 1,
                failure: GenerationFailure(
                  kind: LearningGenerationFailureKind.network,
                  category: GenerationFailureCategory.networkUncertain,
                  action: GenerationFailureAction.retryNow,
                  stage: LearningGenerationStage.generating,
                  chunkIndex: 1,
                ),
              ),
            ],
            failedChunkIndices: const {1},
          );
      store.snapshot = snapshot;
      await controller.bootstrap();
      background.startedTaskIds.clear();

      await controller.retryNow();

      expect(background.startedTaskIds, [snapshot.taskId]);
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.running);
      expect(store.snapshot!.retryPolicy.networkAutoRetryEnabled, isFalse);
    },
  );

  test(
    'retryNow from an active wait retries immediately and never re-arms',
    () async {
      final retryAt = DateTime.utc(2026, 10, 28, 12, 0, 8);
      final snapshot =
          _snapshot(
            phase: LearningGenerationTaskPhase.retryScheduled,
            chunks: _chunks(),
            failureKind: LearningGenerationFailureKind.network,
            runningChunkIndices: const {1},
          ).copyWith(
            retryPolicy: const GenerationRetryPolicy(),
            chunkCheckpoints: [
              const GenerationChunkCheckpoint(index: 0),
              GenerationChunkCheckpoint(
                index: 1,
                // The scheduler records the consumed budget when it schedules
                // the wait; a real persisted wait always carries it.
                networkAutoRetriesUsed: 1,
                failure: GenerationFailure(
                  kind: LearningGenerationFailureKind.network,
                  category: GenerationFailureCategory.networkBeforeSend,
                  action: GenerationFailureAction.retryNow,
                  stage: LearningGenerationStage.generating,
                  chunkIndex: 1,
                  requestDefinitelyNotSent: true,
                ),
                nextAutoRetryAt: retryAt,
              ),
            ],
            progress: LearningGenerationTaskProgress(
              completedChunks: 0,
              totalChunks: 2,
              activeChunks: 1,
              stage: LearningGenerationStage.generating,
              currentChunkIndex: 1,
              retryingChunks: const {1},
              nextAutoRetryAt: retryAt,
            ),
          );
      store.snapshot = snapshot;
      await controller.bootstrap();
      background.startedTaskIds.clear();

      await controller.retryNow();
      await Future<void>.delayed(Duration.zero);

      // The wait is bypassed without stopping the task-level auto-retry
      // policy: only an explicit stop may disable it. The immediate retry
      // consumes the per-chunk budget recorded when the wait was scheduled.
      expect(background.startedTaskIds, [snapshot.taskId]);
      expect(background.stopAutoRetryCalls, 0);
      final restarted = store.snapshot!;
      expect(restarted.phase, LearningGenerationTaskPhase.running);
      expect(restarted.progress.nextAutoRetryAt, isNull);
      expect(restarted.progress.retryingChunks, isEmpty);
      expect(
        restarted.chunkCheckpoints.every((c) => c.nextAutoRetryAt == null),
        isTrue,
      );
      expect(restarted.retryPolicy.networkAutoRetryEnabled, isTrue);
      final retriedCheckpoint = restarted.chunkCheckpoints.firstWhere(
        (checkpoint) => checkpoint.index == 1,
      );
      expect(retriedCheckpoint.networkAutoRetriesUsed, 1);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.running,
      );
      expect(
        controller.state.snapshot!.retryPolicy.networkAutoRetryEnabled,
        isTrue,
      );
    },
  );
  test('setNetworkAutoRetryEnabled persists the retry policy', () async {
    final snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.paused,
      chunks: _chunks(),
      completedChunks: [_completed(0)],
      failureKind: LearningGenerationFailureKind.network,
    );
    store.snapshot = snapshot;
    await controller.bootstrap();

    await controller.setNetworkAutoRetryEnabled(false);

    expect(store.snapshot!.retryPolicy.networkAutoRetryEnabled, isFalse);
    expect(
      controller.state.snapshot!.retryPolicy.networkAutoRetryEnabled,
      isFalse,
    );

    await controller.setNetworkAutoRetryEnabled(true);

    expect(store.snapshot!.retryPolicy.networkAutoRetryEnabled, isTrue);
  });

  test('replaceModelProfile pauses and resumes with the new profile', () async {
    final initial = _snapshot(
      phase: LearningGenerationTaskPhase.paused,
      chunks: _chunks(),
      completedChunks: [_completed(0)],
      failureKind: LearningGenerationFailureKind.unauthorized,
    );
    store.snapshot = initial;
    await controller.bootstrap();
    final replacement = _profile(
      id: 'profile-2',
      displayName: 'New model',
      modelId: 'new-model',
    );

    await controller.replaceModelProfile(replacement);

    final snapshot = controller.state.snapshot!;
    expect(snapshot.model.profileId, 'profile-2');
    expect(snapshot.model.modelId, 'new-model');
    expect(snapshot.phase, LearningGenerationTaskPhase.running);
    expect(snapshot.failureKind, isNull);
    expect(snapshot.chunks, hasLength(2));
    expect(snapshot.completedChunks, hasLength(1));
    expect(background.stopCalls, 1);
    expect(background.startedTaskIds, [initial.taskId]);
    expect(store.snapshot!.model.profileId, 'profile-2');
  });

  test(
    'awaitingMerge merges completed chunks and restores generation ready state',
    () async {
      final file = _contentFile(title: '后台生成结果');
      merger.result = GeneratedPackMergeResult(
        file: file,
        notices: const [
          GeneratedPackNotice(
            kind: GeneratedPackNoticeKind.matchedExistingSense,
            wordId: 'w.0000',
            message: '使用已有义项',
          ),
        ],
        wordChunkIndex: const {'w.0000': 0},
      );
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.awaitingMerge,
        source: _source(),
        chunks: _chunks(),
        completedChunks: [_completed(1), _completed(0)],
      );

      await controller.bootstrap();

      expect(merger.mergeCalls, 1);
      expect(merger.receivedIndices, [0, 1]);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.ready,
      );
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.ready);
      expect(store.snapshot!.readyFileJson, isNotNull);
      expect(store.snapshot!.notices, hasLength(1));
      expect(store.snapshot!.wordChunkIndex, {'w.0000': 0});
      expect(restores, hasLength(1));
      expect(restores.single.draft.file.packs.single.title, '后台生成结果');
      expect(restores.single.draft.notices, hasLength(1));
      expect(background.stopCalls, 1);
    },
  );

  test(
    'ready draft survives bootstrap and restores file plus notices',
    () async {
      final file = _contentFile(title: '恢复的资料包');
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.ready,
        source: _source(),
        readyFileJson: encodeLearningContent(file),
        notices: const [
          GeneratedPackNotice(
            kind: GeneratedPackNoticeKind.possibleDuplicate,
            wordId: 'w.0000',
            message: '可能重复',
          ),
        ],
        wordChunkIndex: const {'w.0000': 0},
        reviewChangedCount: 2,
      );

      await controller.bootstrap();

      expect(background.startedTaskIds, isEmpty);
      expect(restores, hasLength(1));
      final restored = restores.single.draft;
      expect(restored.file.packs.single.title, '恢复的资料包');
      expect(restored.notices.single.message, '可能重复');
      expect(restored.reviewChangedCount, 2);
    },
  );

  test(
    'manual edit writes only the draft and leaves the task snapshot untouched',
    () async {
      final pack = _contentFile(title: '原始标题');
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.ready,
        source: _source(),
        readyFileJson: encodeLearningContent(pack),
      );
      await controller.bootstrap();
      final taskWritesBeforeEdit = store.writeCount;
      final draftWritesBeforeEdit = draftStore.writeCount;
      final restored = restores.single.draft;
      final editedFile = _contentFile(title: '用户编辑后的标题');
      final editedDraft = restored.copyWith(file: editedFile);

      await controller.persistEditedState(
        LearningGenerationState(
          phase: LearningGenerationPhase.ready,
          draft: editedDraft,
          source: editedDraft.source,
          conflictChoices: const {
            'generated.test': PackConflictChoice.keepBoth,
          },
        ),
      );

      expect(draftStore.writeCount, draftWritesBeforeEdit);
      await controller.flushDraft();

      expect(draftStore.writeCount, draftWritesBeforeEdit + 1);
      expect(store.writeCount, taskWritesBeforeEdit);
      expect(draftStore.current!.taskId, 'learning.test');
      expect(draftStore.current!.latestFile.packs.single.title, '用户编辑后的标题');
      expect(draftStore.current!.lastValidFile.packs.single.title, '用户编辑后的标题');
      expect(
        decodeLearningContent(store.snapshot!.readyFileJson!)
            .packs
            .single
            .title,
        '原始标题',
      );
    },
  );

  test('invalid intermediate edit keeps the last valid file', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.ready,
      source: _source(),
      readyFileJson: encodeLearningContent(_contentFile(title: '有效标题')),
    );
    await controller.bootstrap();
    final restored = restores.single.draft;
    final invalidFile = _contentFileWithNoQuestions('中间编辑');
    final invalidDraft = restored.copyWith(file: invalidFile);
    final issue = const LearningValidationError(
      path: 'packs[0].words[0].questions',
      message: 'Must contain at least one question.',
    );

    await controller.persistEditedState(
      LearningGenerationState(
        phase: LearningGenerationPhase.ready,
        draft: invalidDraft,
        source: invalidDraft.source,
        validationIssues: [issue],
      ),
    );
    await controller.flushDraft();

    expect(draftStore.current!.latestFile.packs.single.title, '中间编辑');
    expect(
      draftStore.current!.latestFile.packs.single.words.single.questions,
      isEmpty,
    );
    expect(draftStore.current!.lastValidFile.packs.single.title, '有效标题');
    expect(draftStore.current!.validationIssues.single.path, issue.path);
  });

  test(
    'import transition flushes the draft before reloading and writing phase',
    () async {
      final callCounts = const GenerationCallCounts().increment(
        GenerationCallCategory.manualWordReview,
      );
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.ready,
        source: _source(),
        readyFileJson: encodeLearningContent(_contentFile(title: '原始标题')),
        callCounts: callCounts,
      );
      await controller.bootstrap();
      final restored = restores.single.draft;
      final editedFile = _contentFile(title: '导入前的最新标题');
      final editedDraft = restored.copyWith(file: editedFile);

      await controller.persistEditedState(
        LearningGenerationState(
          phase: LearningGenerationPhase.importing,
          draft: editedDraft,
          source: editedDraft.source,
          conflictChoices: const {
            'generated.test': PackConflictChoice.resetAndReplace,
          },
        ),
      );

      expect(draftStore.current!.latestFile.packs.single.title, '导入前的最新标题');
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.importing);
      expect(
        store.snapshot!.callCounts.countFor(
          GenerationCallCategory.manualWordReview,
        ),
        1,
      );
      expect(
        store.snapshot!.conflictChoices['generated.test'],
        PackConflictChoice.resetAndReplace,
      );
      expect(
        decodeLearningContent(store.snapshot!.readyFileJson!)
            .packs
            .single
            .title,
        '原始标题',
      );
    },
  );

  test(
    'import completion waits for the delayed import write before cleanup',
    () async {
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.ready,
        source: _source(),
        readyFileJson: encodeLearningContent(_contentFile()),
      );
      await controller.bootstrap();
      final restored = restores.single.draft;
      store.blockImportingWrites = true;
      final importPersistence = controller.persistEditedState(
        LearningGenerationState(
          phase: LearningGenerationPhase.importing,
          draft: restored.copyWith(file: _contentFile(title: '导入快照')),
          source: restored.source,
        ),
      );
      await store.importingWriteStarted.future;

      bool? completed;
      final completion = controller.completeImportedTask().then((value) {
        completed = value;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(store.snapshot, isNotNull);
      expect(completed, isNull);

      store.releaseImportingWrite.complete();
      await importPersistence;
      await completion;

      expect(completed, isTrue);
      expect(store.snapshot, isNull);
      expect(controller.state.snapshot, isNull);
    },
  );

  test(
    'cancel then start leaves no late draft write from the old task',
    () async {
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.ready,
        source: _source(),
        readyFileJson: encodeLearningContent(_contentFile()),
      );
      await controller.bootstrap();
      final restored = restores.single.draft;
      await controller.persistEditedState(
        LearningGenerationState(
          phase: LearningGenerationPhase.ready,
          draft: restored.copyWith(file: _contentFile(title: '旧任务草稿')),
          source: restored.source,
        ),
      );

      await controller.cancel();
      await controller.start(file: _file('new source'), profile: _profile());
      await Future<void>.delayed(const Duration(milliseconds: 550));

      expect(store.snapshot, isNotNull);
      expect(controller.state.hasActiveTask, isTrue);
      expect(draftStore.current, isNull);
    },
  );

  test(
    'final draft save failure preserves task state and reports failure',
    () async {
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.ready,
        source: _source(),
        readyFileJson: encodeLearningContent(_contentFile()),
      );
      await controller.bootstrap();
      final restored = restores.single.draft;
      await controller.persistEditedState(
        LearningGenerationState(
          phase: LearningGenerationPhase.ready,
          draft: restored.copyWith(file: _contentFile(title: '最终草稿')),
          source: restored.source,
        ),
      );
      draftStore.failWrites = true;

      final completed = await controller.completeImportedTask();

      expect(completed, isFalse);
      expect(store.snapshot, isNotNull);
      expect(controller.state.snapshot, isNotNull);
      expect(
        controller.state.failure?.kind,
        LearningGenerationFailureKind.unknown,
      );
      expect(controller.state.busy, isFalse);
    },
  );
  test('draft save failure is observable and recorded safely', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.ready,
      source: _source(),
      readyFileJson: encodeLearningContent(_contentFile()),
    );
    await controller.bootstrap();
    final restored = restores.single.draft;
    draftStore.failWrites = true;

    await controller.persistEditedState(
      LearningGenerationState(
        phase: LearningGenerationPhase.ready,
        draft: restored.copyWith(file: _contentFile(title: '无法保存')),
        source: restored.source,
      ),
    );

    await expectLater(controller.flushDraft(), throwsA(isA<StateError>()));
    expect(
      controller.state.failure?.kind,
      LearningGenerationFailureKind.unknown,
    );
  });

  test('bootstrap prefers the latest encrypted draft edit', () async {
    final valid = _contentFile(title: '任务快照中的旧版本');
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.ready,
      source: _source(),
      readyFileJson: encodeLearningContent(valid),
      draftFileId: activeGeneratedDraftFileId,
    );
    draftStore.current = StoredGeneratedDraft(
      taskId: 'learning.test',
      latestFile: _contentFileWithNoQuestions('草稿中的最新编辑'),
      lastValidFile: valid,
      validationIssues: const [
        LearningValidationError(
          path: 'packs[0].words[0].questions',
          message: 'Must contain at least one question.',
        ),
      ],
      updatedAt: DateTime.utc(2026, 10, 28, 12, 1),
      expiresAt: DateTime.utc(2026, 11, 27, 12),
    );

    await controller.bootstrap();

    expect(restores, hasLength(1));
    expect(restores.single.draft.file.packs.single.title, '草稿中的最新编辑');
    expect(
      restores.single.draft.file.packs.single.words.single.questions,
      isEmpty,
    );
  });
  test('corrupt latest draft restore surfaces a backup notice', () async {
    final valid = _contentFile(title: '任务快照中的版本');
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.ready,
      source: _source(),
      readyFileJson: encodeLearningContent(valid),
      draftFileId: activeGeneratedDraftFileId,
    );
    draftStore.corruptOnRead = true;

    await controller.bootstrap();

    expect(restores, hasLength(1));
    expect(restores.single.restoredFromBackup, isTrue);
    // The safe fallback restores the snapshot version instead.
    expect(restores.single.draft.file.packs.single.title, '任务快照中的版本');
  });
  test('conflict choices survive bootstrap', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.ready,
      source: _source(),
      readyFileJson: encodeLearningContent(_contentFile()),
      conflictChoices: const {
        'generated.test': PackConflictChoice.resetAndReplace,
      },
    );

    await controller.bootstrap();

    expect(restores, hasLength(1));
    expect(
      restores.single.conflictChoices['generated.test'],
      PackConflictChoice.resetAndReplace,
    );
  });

  test(
    'import success marks the task imported without deleting it yet',
    () async {
      store.snapshot = _snapshot(
        phase: LearningGenerationTaskPhase.importing,
        source: _source(),
        readyFileJson: encodeLearningContent(_contentFile()),
      );
      await controller.bootstrap();

      await controller.markImportedTask();

      // The success screen keeps the draft and task data until the user leaves.
      expect(store.snapshot, isNotNull);
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.imported);
      expect(store.snapshot!.readyFileJson, isNotNull);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.imported,
      );
    },
  );

  test('import success deletes task files and stops service', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.ready,
      source: _source(),
      readyFileJson: encodeLearningContent(_contentFile()),
    );
    await controller.bootstrap();

    await controller.completeImportedTask();

    expect(background.stopCalls, greaterThanOrEqualTo(1));
    expect(store.snapshot, isNull);
    expect(store.sourceBytes, isEmpty);
    expect(controller.state.snapshot, isNull);
  });

  test('merge failure pauses the task and keeps completed chunks', () async {
    merger.failure = LearningGenerationException(
      LearningGenerationFailureKind.server,
    );
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.awaitingMerge,
      source: _source(),
      chunks: _chunks(),
      completedChunks: [_completed(0), _completed(1)],
    );

    await controller.bootstrap();

    // Finalization failures are recoverable: the task pauses with its typed
    // failure instead of becoming a terminal failed task.
    final state = controller.state.snapshot!;
    expect(state.phase, LearningGenerationTaskPhase.paused);
    expect(state.failureKind, LearningGenerationFailureKind.server);
    expect(state.completedChunks, hasLength(2));
    expect(state.chunks, hasLength(2));
    expect(state.typedFailure?.kind, LearningGenerationFailureKind.server);
    expect(state.typedFailure?.action, GenerationFailureAction.waitAndRetry);
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.paused);
    expect(store.snapshot!.completedChunks, hasLength(2));
    expect(restores, isEmpty);
    expect(background.stopCalls, 1);
  });

  test('merge validation issues persist and restore with the task', () async {
    merger.failure = LearningGenerationException(
      LearningGenerationFailureKind.schemaInvalid,
      issues: const [
        LearningValidationError(
          path: 'packs[0].words[0].questions[0].answers',
          message: '选择题必须恰好一个答案',
        ),
        LearningValidationError(
          path: 'packs[0].words[0].forms',
          message: '必须包含原形',
        ),
      ],
    );
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.awaitingMerge,
      source: _source(),
      chunks: _chunks(),
      completedChunks: [_completed(0), _completed(1)],
    );

    await controller.bootstrap();

    expect(store.snapshot!.phase, LearningGenerationTaskPhase.paused);
    expect(store.snapshot!.failureIssues, hasLength(2));
    expect(
      store.snapshot!.failureIssues.first.path,
      'packs[0].words[0].questions[0].answers',
    );
    expect(controller.state.failure!.issues, hasLength(2));
    expect(controller.state.failure!.issues.last.message, '必须包含原形');

    final restored = LearningGenerationTaskController(
      store: store,
      draftStore: draftStore,
      backgroundService: background,
      uuid: SequentialUuid(),
      clock: clock,
      merger: merger,
      restoreDraft: (draft, choices, {draftRestoredFromBackup = false}) {
        restores.add(
          _RestoreCall(
            draft,
            choices,
            restoredFromBackup: draftRestoredFromBackup,
          ),
        );
      },
    );
    await restored.bootstrap();

    expect(restored.state.snapshot!.typedFailure!.issues, hasLength(2));
    expect(
      restored.state.snapshot!.typedFailure!.issues.first.path,
      'packs[0].words[0].questions[0].answers',
    );
    restored.dispose();
  });

  test('finalization failure can retry into finalizing again', () async {
    merger.failure = LearningGenerationException(
      LearningGenerationFailureKind.server,
    );
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.awaitingMerge,
      source: _source(),
      chunks: _chunks(),
      completedChunks: [_completed(0), _completed(1)],
    );
    await controller.bootstrap();
    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.paused,
    );

    merger.failure = null;
    await controller.retryNow();
    expect(background.startedTaskIds, hasLength(1));
    // The restart keeps both paid chunks; the run only has to finalize.
    expect(store.snapshot!.completedChunks, hasLength(2));

    // Mirror the real scheduler: the awaitingMerge snapshot is persisted
    // before the phase is emitted.
    store.snapshot = store.snapshot!.copyWith(
      phase: LearningGenerationTaskPhase.awaitingMerge,
    );
    background.emitPhase(LearningGenerationTaskPhase.awaitingMerge);
    await _waitUntil(
      () =>
          controller.state.snapshot?.phase == LearningGenerationTaskPhase.ready,
    );

    expect(store.snapshot!.phase, LearningGenerationTaskPhase.ready);
    expect(restores, hasLength(1));
  });

  test('repeated bootstrap does not start the service twice', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.running,
      chunks: _chunks(),
      completedChunks: [_completed(0)],
      runningChunkIndices: const {1},
    );

    await controller.bootstrap();
    await controller.bootstrap();

    expect(background.startedTaskIds, ['learning.test']);
    expect(controller.state.failure, isNull);
    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.running,
    );
  });

  test('importing task recovers into the ready confirmation draft', () async {
    store.snapshot = _snapshot(
      phase: LearningGenerationTaskPhase.importing,
      source: _source(),
      readyFileJson: encodeLearningContent(_contentFile(title: '导入中恢复')),
    );

    await controller.bootstrap();

    expect(controller.state.snapshot!.phase, LearningGenerationTaskPhase.ready);
    expect(restores, hasLength(1));
    expect(restores.single.draft.file.packs.single.title, '导入中恢复');
    expect(background.startedTaskIds, isEmpty);
  });

  test('notification cancellation deletes task files immediately', () async {
    await controller.start(file: _file('cancel source'), profile: _profile());
    final started = store.snapshot!;
    store.snapshot = started.copyWith(
      phase: LearningGenerationTaskPhase.cancelled,
      runningChunkIndices: const {},
      failureKind: LearningGenerationFailureKind.cancelled,
    );

    background.emitPhase(LearningGenerationTaskPhase.cancelled);
    await _waitUntil(() => store.snapshot == null);

    expect(controller.state.snapshot, isNull);
    expect(background.stopCalls, greaterThanOrEqualTo(1));
  });
}

PickedDeviceFile _file(String text) {
  return PickedDeviceFile(
    fileName: 'notes.txt',
    bytes: Uint8List.fromList(utf8.encode(text)),
  );
}

LlmProfile _profile({
  String id = 'profile-1',
  String displayName = 'Test model',
  String modelId = 'test-model',
}) {
  final now = DateTime.utc(2026, 10, 1);
  return LlmProfile(
    id: id,
    spaceId: SpaceId.guest(),
    displayName: displayName,
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'http://127.0.0.1:8080',
    endpointPath: '/v1/chat/completions',
    modelId: modelId,
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
    createdAt: now,
    updatedAt: now,
  );
}

LearningGenerationTaskSnapshot _snapshot({
  LearningGenerationTaskPhase phase = LearningGenerationTaskPhase.running,
  DateTime? updatedAt,
  ExtractedLearningMaterial? source,
  String? readyFileJson,
  List<GeneratedPackNotice> notices = const [],
  Map<String, int> wordChunkIndex = const {},
  int reviewChangedCount = 0,
  Map<String, PackConflictChoice> conflictChoices = const {},
  List<LearningMaterialChunk> chunks = const [],
  List<CompletedLearningChunk> completedChunks = const [],
  Set<int> runningChunkIndices = const {},
  LearningGenerationFailureKind? failureKind,
  String? draftFileId,
  GenerationCallCounts callCounts = const GenerationCallCounts(),
}) {
  final now = DateTime.utc(2026, 10, 28, 12);
  final at = updatedAt ?? now;
  final profile = _profile();
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.test',
    packId: 'generated.test',
    phase: phase,
    createdAt: now,
    updatedAt: at,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(profile),
    source: source,
    sourceFileName: 'notes.txt',
    readyFileJson: readyFileJson,
    draftFileId: draftFileId,
    callCounts: callCounts,
    notices: notices,
    wordChunkIndex: wordChunkIndex,
    reviewChangedCount: reviewChangedCount,
    conflictChoices: conflictChoices,
    chunks: chunks,
    completedChunks: completedChunks,
    runningChunkIndices: runningChunkIndices,
    failureKind: failureKind,
    progress: LearningGenerationTaskProgress(
      completedChunks: completedChunks.length,
      totalChunks: chunks.length,
      activeChunks: runningChunkIndices.length,
      stage: LearningGenerationStage.generating,
    ),
  );
}

LearningGenerationTaskSnapshot _gapSnapshot({
  LearningGenerationTaskPhase phase = LearningGenerationTaskPhase.paused,
  bool includeGaps = true,
  String? readyFileJson,
}) {
  final now = DateTime.utc(2026, 10, 28, 12);
  final completedDraft = _completed(0).draft;
  final secondDraft = _completed(1).draft;
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.gaps',
    packId: 'generated.gaps',
    phase: phase,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    source: _source(),
    sourceFileName: 'notes.txt',
    readyFileJson: readyFileJson,
    callCounts: const GenerationCallCounts()
        .increment(GenerationCallCategory.wordGeneration)
        .increment(GenerationCallCategory.review),
    chunks: _chunks(),
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 0,
        reviewedDraft: completedDraft,
        generationAttempts: 4,
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'kept'),
            reviewed: completedDraft.reviewed.words.single,
            status: GenerationWordStatus.completed,
          ),
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'skipped'),
            status: includeGaps
                ? GenerationWordStatus.skipped
                : GenerationWordStatus.completed,
            skipReason: includeGaps ? WordSkipReason.coreInvalid : null,
            repairContexts: includeGaps
                ? const [
                    WordComponentRepair(
                      component: WordGenerationComponent.core,
                      invalidRawText: 'invalid core',
                    ),
                  ]
                : const [],
            componentRepairResumeCounts: includeGaps
                ? const {WordGenerationComponent.core: 1}
                : const {},
          ),
        ],
      ),
      GenerationChunkCheckpoint(
        index: 1,
        reviewedDraft: secondDraft,
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'chunkGap'),
            status: includeGaps
                ? GenerationWordStatus.skipped
                : GenerationWordStatus.completed,
          ),
        ],
      ),
    ],
    skippedWords: includeGaps
        ? const [
            SkippedGeneratedWord(
              headword: 'skipped',
              chunkIndex: 0,
              stage: LearningGenerationStage.generating,
              reason: WordSkipReason.coreInvalid,
            ),
          ]
        : const [],
    skippedChunks: includeGaps
        ? const [
            SkippedGeneratedChunk(
              chunkIndex: 1,
              stage: LearningGenerationStage.generating,
              reason: 'coreInvalid',
            ),
          ]
        : const [],
    progress: const LearningGenerationTaskProgress(
      completedChunks: 2,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
  );
}

LearningGenerationTaskSnapshot _chunkOnlyGapSnapshot({
  required String readyFileJson,
}) {
  final now = DateTime.utc(2026, 10, 28, 12);
  final completed = _completed(0).draft;
  final emptyDraft = ChunkDraft(
    title: '',
    description: '',
    language: const LearningLanguage(code: '', name: ''),
    words: const [],
  );
  final emptyExtraction = WordExtraction(
    title: '',
    description: '',
    language: const LearningLanguage(code: '', name: ''),
    words: const [],
  );
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.chunkgaps',
    packId: 'generated.chunkgaps',
    phase: LearningGenerationTaskPhase.ready,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    source: _source(),
    sourceFileName: 'notes.txt',
    readyFileJson: readyFileJson,
    chunks: _chunks(),
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 0,
        extraction: WordExtraction(
          title: '测试',
          description: '测试描述',
          language: const LearningLanguage(code: 'en', name: '英语'),
          words: const [ExtractedWord(headword: 'word0')],
        ),
        reviewedDraft: completed,
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'word0'),
            reviewed: completed.reviewed.words.single,
            status: GenerationWordStatus.completed,
          ),
        ],
      ),
      GenerationChunkCheckpoint(
        index: 1,
        extraction: emptyExtraction,
        reviewedDraft: ReviewedChunkDraft(
          initial: emptyDraft,
          reviewed: emptyDraft,
        ),
        wordStates: const [],
      ),
    ],
    skippedChunks: const [
      SkippedGeneratedChunk(
        chunkIndex: 1,
        stage: LearningGenerationStage.extracting,
        reason: defaultSkippedChunkReason,
      ),
    ],
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      completedWords: 1,
      totalWords: 1,
    ),
  );
}

List<LearningMaterialChunk> _chunks() => const [
  LearningMaterialChunk(index: 0, text: 'first'),
  LearningMaterialChunk(index: 1, text: 'second'),
];

CompletedLearningChunk _completed(int index) {
  final draft = ChunkDraft(
    title: '测试',
    description: '测试描述',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [
      ChunkWordDraft(
        headword: 'word$index',
        definitions: ['释义'],
        senseKey: 'word$index',
        forms: [LearningForm(key: 'base', text: 'word$index', label: '原形')],
        questions: [
          ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: 'word$index 的意思？',
            options: const ['释义', '其他'],
            answers: const ['释义'],
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.fillBlank,
            stem: 'I ___ $index.',
            answers: ['word$index'],
            formKey: 'base',
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.dictation,
            stem: '听写 $index。',
            answers: ['word$index'],
            formKey: 'base',
          ),
        ],
      ),
    ],
  );
  return CompletedLearningChunk(
    index: index,
    draft: ReviewedChunkDraft(initial: draft, reviewed: draft),
  );
}

class _FakeBackgroundService implements LearningGenerationBackgroundService {
  final StreamController<LearningGenerationTaskProgress> progressController =
      StreamController<LearningGenerationTaskProgress>.broadcast();
  final StreamController<LearningGenerationTaskPhase> phaseController =
      StreamController<LearningGenerationTaskPhase>.broadcast();
  final StreamController<String> routeController =
      StreamController<String>.broadcast();
  final StreamController<String> warningController =
      StreamController<String>.broadcast();

  final List<String> startedTaskIds = [];
  void Function(String taskId)? onStart;
  int stopCalls = 0;
  int cancelCalls = 0;
  int stopAutoRetryCalls = 0;
  bool disposed = false;
  bool failStarts = false;
  bool failStops = false;

  @override
  Stream<String> get notificationRoutes => routeController.stream;

  @override
  String? get notificationWarning => null;

  @override
  Stream<LearningGenerationTaskPhase> get phases => phaseController.stream;

  @override
  Stream<LearningGenerationTaskProgress> get progress =>
      progressController.stream;

  @override
  Stream<String> get warnings => warningController.stream;

  void emitPhase(LearningGenerationTaskPhase phase) {
    phaseController.add(phase);
  }

  void emitProgress(LearningGenerationTaskProgress progress) {
    progressController.add(progress);
  }

  @override
  Future<void> start(String taskId) async {
    startedTaskIds.add(taskId);
    onStart?.call(taskId);
    if (failStarts) {
      throw StateError('Injected service start failure.');
    }
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    if (failStops) {
      throw ArgumentError('Injected service stop failure.');
    }
  }

  @override
  Future<void> stopAutoRetry() async {
    stopAutoRetryCalls++;
    phaseController.add(LearningGenerationTaskPhase.paused);
  }

  @override
  Future<void> dispose() async {
    if (disposed) {
      return;
    }
    disposed = true;
    await Future.wait([
      progressController.close(),
      phaseController.close(),
      routeController.close(),
      warningController.close(),
    ]);
  }
}

class _MemoryGeneratedDraftStore implements GeneratedDraftStore {
  StoredGeneratedDraft? current;
  int writeCount = 0;
  bool failWrites = false;

  /// Simulates unreadable stored bytes: the read removes the draft and
  /// reports the corrupt fallback.
  bool corruptOnRead = false;

  @override
  Future<void> delete() async {
    current = null;
  }

  @override
  Future<GeneratedDraftReadResult> read() async {
    if (corruptOnRead) {
      current = null;
      return const GeneratedDraftReadResult(corruptDraftRemoved: true);
    }
    return GeneratedDraftReadResult(draft: current);
  }

  @override
  Future<void> write(StoredGeneratedDraft draft) async {
    writeCount++;
    if (failWrites) {
      throw StateError('Injected draft save failure.');
    }
    current = draft;
  }
}

class _MemoryTaskStore implements LearningGenerationTaskStore {
  LearningGenerationTaskSnapshot? snapshot;
  ExpiredGenerationNotice? expiredNotice;
  LearningGenerationTaskSnapshot? lastDeletedSnapshot;
  final Map<String, Uint8List> sourceBytes = {};
  int writeCount = 0;
  bool failWrites = false;
  bool blockImportingWrites = false;
  final Completer<void> importingWriteStarted = Completer<void>();
  final Completer<void> releaseImportingWrite = Completer<void>();

  @override
  Future<void> delete() async {
    lastDeletedSnapshot = snapshot;
    snapshot = null;
    sourceBytes.clear();
  }

  @override
  Future<void> deleteSourceBytes(String taskId) async {
    sourceBytes.remove(taskId);
  }

  @override
  Future<ExpiredGenerationNotice?> readExpiredNotice() async => expiredNotice;

  @override
  Future<void> writeExpiredNotice(ExpiredGenerationNotice notice) async {
    expiredNotice = notice;
  }

  @override
  Future<void> clearExpiredNotice() async {
    expiredNotice = null;
  }

  @override
  Future<LearningGenerationTaskSnapshot?> readSnapshot() async => snapshot;

  @override
  Future<Uint8List?> readSourceBytes(String taskId) async =>
      sourceBytes[taskId];

  @override
  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot) async {
    if (blockImportingWrites &&
        snapshot.phase == LearningGenerationTaskPhase.importing) {
      blockImportingWrites = false;
      if (!importingWriteStarted.isCompleted) {
        importingWriteStarted.complete();
      }
      await releaseImportingWrite.future;
    }
    writeCount++;
    if (failWrites) {
      throw StateError('Injected snapshot write failure.');
    }
    this.snapshot = snapshot;
  }

  @override
  Future<void> writeSourceBytes(String taskId, Uint8List bytes) async {
    sourceBytes[taskId] = Uint8List.fromList(bytes);
  }
}

ExtractedLearningMaterial _source() {
  return const ExtractedLearningMaterial(
    kind: LearningMaterialKind.txt,
    fileName: 'notes.txt',
    text: 'first second',
    sha256: 'source-hash',
    pageCount: 0,
    textBearingPageCount: 0,
  );
}

LearningContentFile _contentFile({String title = '生成资料包'}) {
  return LearningContentFile(
    exportedAt: DateTime.utc(2026, 10, 28, 12),
    packs: [
      LearningPack(
        id: 'generated.test',
        version: 1,
        title: title,
        description: '测试资料包',
        language: const LearningLanguage(code: 'en', name: '英语'),
        words: const [
          LearningWord(
            id: 'w.0000',
            headword: 'commute',
            definitions: ['通勤'],
            senseKey: 'commute',
            forms: [LearningForm(key: 'base', text: 'commute', label: '原形')],
            questions: [
              LearningQuestion(
                id: 'w.0000.q.0',
                wordId: 'w.0000',
                type: LearningQuestionType.choice,
                stem: 'commute 的意思？',
                options: ['通勤', '住宿'],
                answers: ['通勤'],
              ),
              LearningQuestion(
                id: 'w.0000.q.1',
                wordId: 'w.0000',
                type: LearningQuestionType.fillBlank,
                stem: 'I ___ by train.',
                answers: ['commute'],
                formKey: 'base',
              ),
              LearningQuestion(
                id: 'w.0000.q.2',
                wordId: 'w.0000',
                type: LearningQuestionType.dictation,
                stem: '听写 commute。',
                answers: ['commute'],
                formKey: 'base',
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

LearningContentFile _contentFileWithNoQuestions(String title) {
  final file = _contentFile(title: title);
  final pack = file.packs.single;
  final word = pack.words.single;
  return LearningContentFile(
    exportedAt: file.exportedAt,
    packs: [
      LearningPack(
        id: pack.id,
        version: pack.version,
        title: pack.title,
        description: pack.description,
        language: pack.language,
        words: [
          LearningWord(
            id: word.id,
            headword: word.headword,
            definitions: word.definitions,
            senseKey: word.senseKey,
            forms: word.forms,
            questions: const [],
          ),
        ],
      ),
    ],
  );
}

class _RestoreCall {
  _RestoreCall(
    this.draft,
    this.conflictChoices, {
    this.restoredFromBackup = false,
  });

  final LearningGenerationDraft draft;
  final Map<String, PackConflictChoice> conflictChoices;
  final bool restoredFromBackup;
}

class _FakePackMerger implements LearningPackMerger {
  GeneratedPackMergeResult result = GeneratedPackMergeResult(
    file: _contentFile(),
    notices: const [],
    wordChunkIndex: const {'w.0000': 0},
  );
  LearningGenerationException? failure;
  int mergeCalls = 0;
  List<int> receivedIndices = const [];

  @override
  Future<GeneratedPackMergeResult> merge({
    required ExtractedLearningMaterial source,
    required List<ReviewedChunkDraft> chunks,
    required String packId,
    required DateTime exportedAt,
    LearningLanguage? language,
  }) async {
    mergeCalls++;
    receivedIndices = [
      for (final chunk in chunks)
        int.parse(chunk.reviewed.words.first.headword.substring(4)),
    ];
    final error = failure;
    if (error != null) {
      throw error;
    }
    return result;
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not met before timeout.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
