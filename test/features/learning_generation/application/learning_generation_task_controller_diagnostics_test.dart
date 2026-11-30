import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/generation_diagnostics.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/generated_draft_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';

class _MemoryTaskStore implements LearningGenerationTaskStore {
  LearningGenerationTaskSnapshot? snapshot;
  final Map<String, Uint8List> sourceBytes = {};

  @override
  Future<void> delete() async {
    snapshot = null;
    sourceBytes.clear();
  }

  @override
  Future<void> deleteSourceBytes(String taskId) async {
    sourceBytes.remove(taskId);
  }

  @override
  Future<ExpiredGenerationNotice?> readExpiredNotice() async => null;

  @override
  Future<void> writeExpiredNotice(ExpiredGenerationNotice notice) async {}

  @override
  Future<void> clearExpiredNotice() async {}

  @override
  Future<LearningGenerationTaskSnapshot?> readSnapshot() async => snapshot;

  @override
  Future<Uint8List?> readSourceBytes(String taskId) async =>
      sourceBytes[taskId];

  @override
  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot) async {
    this.snapshot = snapshot;
  }

  @override
  Future<void> writeSourceBytes(String taskId, Uint8List bytes) async {
    sourceBytes[taskId] = bytes;
  }
}

class _FakeBackgroundService implements LearningGenerationBackgroundService {
  final _progressController =
      StreamController<LearningGenerationTaskProgress>.broadcast();
  final _phaseController =
      StreamController<LearningGenerationTaskPhase>.broadcast();
  final _routeController = StreamController<String>.broadcast();
  final _warningController = StreamController<String>.broadcast();
  final startedTaskIds = <String>[];
  int stopCalls = 0;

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

  void emitPhase(LearningGenerationTaskPhase phase) {
    _phaseController.add(phase);
  }

  @override
  Future<void> start(String taskId) async {
    startedTaskIds.add(taskId);
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> stopAutoRetry() async {}

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    await _progressController.close();
    await _phaseController.close();
    await _routeController.close();
    await _warningController.close();
  }
}

class _MemoryDraftStore implements GeneratedDraftStore {
  StoredGeneratedDraft? current;

  @override
  Future<void> delete() async {
    current = null;
  }

  @override
  Future<GeneratedDraftReadResult> read() async =>
      GeneratedDraftReadResult(draft: current);

  @override
  Future<void> write(StoredGeneratedDraft draft) async {
    current = draft;
  }
}

LlmProfile _profile() {
  final now = DateTime.utc(2026, 10, 28);
  return LlmProfile(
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
}

PickedDeviceFile _file(String text) {
  return PickedDeviceFile(
    fileName: 'notes.txt',
    bytes: Uint8List.fromList(utf8.encode(text)),
  );
}

LearningGenerationTaskSnapshot _retryScheduledSnapshot(String taskId) {
  final now = DateTime.utc(2026, 10, 28, 12);
  return LearningGenerationTaskSnapshot(
    taskId: taskId,
    packId: 'generated.test',
    phase: LearningGenerationTaskPhase.retryScheduled,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    sourceFileName: 'notes.txt',
    failureKind: LearningGenerationFailureKind.network,
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 2,
        failure: GenerationFailure(
          kind: LearningGenerationFailureKind.network,
          category: GenerationFailureCategory.networkBeforeSend,
          action: GenerationFailureAction.retryNow,
          stage: LearningGenerationStage.generating,
          chunkIndex: 2,
          requestDefinitelyNotSent: true,
        ),
        // The two-stage pipeline leaves the chunk counter at zero; the retry
        // budget lives on the failing word.
        networkAutoRetriesUsed: 0,
        nextAutoRetryAt: now.add(const Duration(seconds: 8)),
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'commute'),
            networkAutoRetriesUsed: 1,
            failure: GenerationFailure(
              kind: LearningGenerationFailureKind.network,
              category: GenerationFailureCategory.networkBeforeSend,
              action: GenerationFailureAction.retryNow,
              stage: LearningGenerationStage.generating,
              chunkIndex: 2,
              requestDefinitelyNotSent: true,
            ),
            nextAutoRetryAt: now.add(const Duration(seconds: 8)),
          ),
        ],
      ),
    ],
    retryPolicy: const GenerationRetryPolicy(),
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 3,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      currentChunkIndex: 2,
      retryingChunks: {2},
      nextAutoRetryAt: null,
    ),
  );
}

LearningGenerationTaskSnapshot _diagnosticSnapshot(String taskId) {
  var counts = const GenerationCallCounts();
  for (final category in [
    GenerationCallCategory.wordCore,
    GenerationCallCategory.wordCoreRepair,
    GenerationCallCategory.wordReviewCorrection,
    GenerationCallCategory.wordCoreFreshRetry,
    GenerationCallCategory.wordQuestionsFreshRetry,
  ]) {
    counts = counts.increment(category);
  }
  return _retryScheduledSnapshot(taskId).copyWith(
    phase: LearningGenerationTaskPhase.paused,
    callCounts: counts,
    outputTruncatedCount: 1,
    repairRecoveredCount: 2,
    freshRetryRecoveredCount: 2,
    structuredOutputModes: const {
      'learning_word_core': StructuredOutputMode.toolCall,
    },
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 3,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      currentChunkIndex: 2,
      completedWords: 7,
      totalWords: 9,
    ),
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 2,
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'completed-without-review'),
            status: GenerationWordStatus.completed,
            reviewUnavailable: true,
          ),
          const GenerationWordCheckpoint(
            word: ExtractedWord(headword: 'legacy-without-review'),
            status: GenerationWordStatus.completed,
          ),
        ],
      ),
    ],
    skippedWords: [
      SkippedGeneratedWord(
        headword: 'private skipped alpha',
        chunkIndex: 2,
        stage: LearningGenerationStage.generating,
        reason: WordSkipReason.questionCoverageInvalid,
      ),
      SkippedGeneratedWord(
        headword: 'private skipped beta',
        chunkIndex: 2,
        stage: LearningGenerationStage.generating,
        reason: WordSkipReason.questionCoverageInvalid,
      ),
      SkippedGeneratedWord(
        headword: 'private skipped gamma',
        chunkIndex: 2,
        stage: LearningGenerationStage.generating,
        reason: WordSkipReason.coreInvalid,
      ),
    ],
  );
}

void main() {
  late _MemoryTaskStore store;
  late _FakeBackgroundService background;
  late _MemoryDraftStore draftStore;
  late AppDiagnostics diagnostics;
  late LearningGenerationTaskController controller;
  final clock = FixedLearningClock(DateTime.utc(2026, 10, 28, 12));

  setUp(() {
    store = _MemoryTaskStore();
    background = _FakeBackgroundService();
    draftStore = _MemoryDraftStore();
    diagnostics = AppDiagnostics(
      store: MemoryDiagnosticLogStore(),
      clock: () => DateTime.utc(2026, 10, 29, 12, 30),
    );
    controller = LearningGenerationTaskController(
      store: store,
      draftStore: draftStore,
      backgroundService: background,
      clock: clock,
      diagnostics: diagnostics,
    );
  });

  tearDown(() async {
    controller.dispose();
    await background.dispose();
  });

  test('taskImported reports persisted manual word review counts', () async {
    final start = await controller.start(
      file: _file('private source text'),
      profile: _profile(),
    );
    expect(start, LearningGenerationStartResult.started);

    // The editing flow persists call counts through the task store after the
    // task controller's in-memory snapshot was taken.
    var counts = const GenerationCallCounts();
    counts = counts.increment(GenerationCallCategory.manualWordReview);
    counts = counts.increment(GenerationCallCategory.manualWordReview);
    store.snapshot = store.snapshot!.copyWith(callCounts: counts);

    final completed = await controller.completeImportedTask();
    expect(completed, isTrue);
    expect(store.snapshot, isNull);

    final bundle = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(bundle, contains('taskImported'));
    expect(bundle, contains('"manualWordReview": 2'));
  });

  test('diagnostic context stays redacted and allow-listed', () {
    final map = GenerationDiagnosticContext(
      structuredOutputMode: 'toolCall',
      wordCompletedCount: 7,
      wordSkippedCount: 2,
      skipReasonTop: 'questionCoverageInvalid',
    ).toMap();

    expect(map['structuredOutputMode'], 'toolCall');
    expect(map['wordCompletedCount'], 7);
    expect(map['wordSkippedCount'], 2);
    expect(map['skipReasonTop'], 'questionCoverageInvalid');
    expect(
      map.values,
      everyElement(anyOf(isA<int>(), isA<bool>(), isA<String>())),
    );
    for (final value in map.values.whereType<String>()) {
      expect(value, isNot(contains('{"headword"')));
    }

    final unsafe = GenerationDiagnosticContext(
      structuredOutputMode: '{"headword":"secret"}',
      skipReasonTop: 'validator said invalid {"headword"}',
    ).toMap();
    expect(unsafe.containsKey('structuredOutputMode'), isFalse);
    expect(unsafe.containsKey('skipReasonTop'), isFalse);
  });

  test('phase events report safe recovery and skip counters', () async {
    final start = await controller.start(
      file: _file('private source text'),
      profile: _profile(),
    );
    expect(start, LearningGenerationStartResult.started);

    final snapshot = _diagnosticSnapshot(store.snapshot!.taskId);
    store.snapshot = snapshot;
    controller.state = controller.state.copyWith(snapshot: snapshot);
    background.emitPhase(LearningGenerationTaskPhase.paused);
    await pumpEventQueue();

    final bundle = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(bundle, contains('"structuredOutputMode": "toolCall"'));
    expect(bundle, contains('"structuredOutputFallbackFrom": "jsonSchema"'));
    expect(bundle, contains('"structuredOutputFallbackTo": "toolCall"'));
    expect(bundle, contains('"outputTruncated": true'));
    expect(bundle, contains('"wordCompletedCount": 7'));
    expect(bundle, contains('"wordSkippedCount": 3'));
    expect(bundle, contains('"skipReasonTop": "questionCoverageInvalid"'));
    expect(bundle, contains('"reviewUnavailableCount": 1'));
    expect(bundle, contains('"repairRecoveredCount": 2'));
    expect(bundle, contains('"freshRetryRecoveredCount": 2'));
    expect(bundle, contains('"wordCoreRepairCalls": 1'));
    expect(bundle, contains('"wordReviewCorrectionCalls": 1'));
    expect(bundle, contains('"wordCoreFreshRetryCalls": 1'));
    expect(bundle, contains('"wordQuestionsFreshRetryCalls": 1'));
    expect(bundle, isNot(contains('private skipped alpha')));
    expect(bundle, isNot(contains('private source text')));
  });

  test('fresh retry calls alone do not imply truncation or recovery', () async {
    final start = await controller.start(
      file: _file('private source text'),
      profile: _profile(),
    );
    expect(start, LearningGenerationStartResult.started);

    final snapshot = _diagnosticSnapshot(store.snapshot!.taskId).copyWith(
      outputTruncatedCount: 0,
      repairRecoveredCount: 0,
      freshRetryRecoveredCount: 0,
    );
    store.snapshot = snapshot;
    controller.state = controller.state.copyWith(snapshot: snapshot);
    background.emitPhase(LearningGenerationTaskPhase.paused);
    await pumpEventQueue();

    final bundle = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(bundle, contains('"wordCoreFreshRetryCalls": 1'));
    expect(bundle, contains('"outputTruncated": false'));
    expect(bundle, contains('"repairRecoveredCount": 0'));
    expect(bundle, contains('"freshRetryRecoveredCount": 0'));
  });

  test('phase events use the latest persisted call counts', () async {
    await controller.start(
      file: _file('private source text'),
      profile: _profile(),
    );
    final taskId = store.snapshot!.taskId;
    final latest = _diagnosticSnapshot(taskId).copyWith(
      callCounts: const GenerationCallCounts().increment(
        GenerationCallCategory.wordCoreFreshRetry,
      ),
    );
    store.snapshot = latest;
    // The in-memory snapshot is deliberately stale: production refreshes it
    // from encrypted store right after a phase transition.
    controller.state = controller.state.copyWith(
      snapshot: latest.copyWith(callCounts: const GenerationCallCounts()),
    );

    background.emitPhase(LearningGenerationTaskPhase.paused);
    await pumpEventQueue();

    final bundle = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(bundle, contains('"wordCoreFreshRetryCalls": 1'));
  });

  test(
    'mode summary is deterministic when no priority schema is cached',
    () async {
      final start = await controller.start(
        file: _file('private source text'),
        profile: _profile(),
      );
      expect(start, LearningGenerationStartResult.started);

      final snapshot = _retryScheduledSnapshot(store.snapshot!.taskId).copyWith(
        structuredOutputModes: const {
          'learning_zeta': StructuredOutputMode.jsonSchema,
          'learning_alpha': StructuredOutputMode.toolCall,
        },
      );
      store.snapshot = snapshot;
      controller.state = controller.state.copyWith(snapshot: snapshot);
      background.emitPhase(LearningGenerationTaskPhase.paused);
      await pumpEventQueue();

      final bundle = utf8.decode(
        await diagnostics.exportBundle(appVersion: 'test'),
      );
      expect(bundle, contains('"structuredOutputMode": "toolCall"'));
      expect(bundle, contains('"structuredOutputFallbackFrom": "jsonSchema"'));
      expect(bundle, contains('"structuredOutputFallbackTo": "toolCall"'));
    },
  );

  test('native cached mode has no task-level fallback summary', () async {
    final start = await controller.start(
      file: _file('private source text'),
      profile: _profile(),
    );
    expect(start, LearningGenerationStartResult.started);

    final snapshot = _retryScheduledSnapshot(store.snapshot!.taskId).copyWith(
      structuredOutputModes: const {
        'learning_word_core': StructuredOutputMode.jsonSchema,
      },
    );
    store.snapshot = snapshot;
    controller.state = controller.state.copyWith(snapshot: snapshot);
    background.emitPhase(LearningGenerationTaskPhase.paused);
    await pumpEventQueue();

    final bundle = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(bundle, contains('"structuredOutputMode": "jsonSchema"'));
    expect(bundle, isNot(contains('structuredOutputFallbackFrom')));
    expect(bundle, isNot(contains('structuredOutputFallbackTo')));
  });

  test('records phase, retry and terminal events without content', () async {
    final start = await controller.start(
      file: _file('private source text'),
      profile: _profile(),
    );
    expect(start, LearningGenerationStartResult.started);

    final taskId = store.snapshot!.taskId;
    final retrySnapshot = _retryScheduledSnapshot(taskId);
    store.snapshot = retrySnapshot;
    // The controller reads its in-memory snapshot when a phase event fires,
    // mirroring production where the progress stream keeps it current.
    controller.state = controller.state.copyWith(snapshot: retrySnapshot);
    background.emitPhase(LearningGenerationTaskPhase.retryScheduled);
    await pumpEventQueue();

    final stopping = controller.stopAutoRetry();
    await pumpEventQueue();
    background.emitPhase(LearningGenerationTaskPhase.paused);
    await stopping;
    await pumpEventQueue();

    await controller.cancel();
    await pumpEventQueue();

    final bundle = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(bundle, contains('taskStarted'));
    expect(bundle, contains('retryScheduled'));
    expect(bundle, contains('retryStopped'));
    expect(bundle, contains('taskCancelled'));
    expect(bundle, contains('"failureKind": "network"'));
    expect(bundle, contains('"chunkIndex": 2'));
    // The scheduled attempt is derived from the word-level retry budget:
    // one consumed retry means the next attempt is number two.
    expect(bundle, contains('"attempt": 2'));
    expect(bundle, isNot(contains('private source text')));
    expect(bundle, isNot(contains('notes.txt')));
    expect(bundle, isNot(contains('test-model')));
    expect(bundle, isNot(contains('127.0.0.1')));
  });
}
