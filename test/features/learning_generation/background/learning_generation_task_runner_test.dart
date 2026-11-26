import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_chunk_scheduler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_runner.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  const chunker = LearningMaterialChunker(
    targetChars: 10,
    maxChars: 20,
    overlapChars: 0,
  );

  test('reads a persisted TXT source and persists chunks', () async {
    final store = _MemoryTaskStore(snapshot: _snapshot());
    store.sourceBytes['learning.test'] = Uint8List.fromList(
      utf8.encode('Alpha paragraph.\n\nBravo paragraph.'),
    );
    final scheduler = _FakeScheduler();
    final keys = _KeyCapture();
    final progress = <LearningGenerationTaskProgress>[];

    final result =
        await _runner(
          store: store,
          scheduler: scheduler,
          keys: keys,
          chunker: chunker,
        ).run(
          snapshot: _snapshot(),
          control: LearningGenerationTaskControl(),
          onProgress: progress.add,
          cancelToken: CancelToken(),
        );

    expect(store.readSourceCalls, 1);
    expect(store.snapshot!.source!.text, contains('Alpha paragraph.'));
    expect(store.snapshot!.chunks.length, greaterThan(1));
    expect(
      scheduler.receivedSnapshot!.chunks,
      hasLength(store.snapshot!.chunks.length),
    );
    expect(progress, isNotEmpty);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
  });

  test('deletes encrypted source bytes after chunks are persisted', () async {
    final store = _MemoryTaskStore(snapshot: _snapshot());
    store.sourceBytes['learning.test'] = Uint8List.fromList(
      utf8.encode('Alpha paragraph.\n\nBravo paragraph.'),
    );

    await _runner(
      store: store,
      scheduler: _FakeScheduler(),
      keys: _KeyCapture(),
      chunker: chunker,
    ).run(
      snapshot: _snapshot(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(store.deletedSourceTaskIds, ['learning.test']);
    expect(await store.readSourceBytes('learning.test'), isNull);
    expect(store.snapshot, isNotNull);
    expect(store.snapshot!.chunks, isNotEmpty);
  });

  test('resumes from persisted chunks without rereading source', () async {
    final initial = _snapshot(
      chunks: const [
        LearningMaterialChunk(index: 0, text: 'saved chunk zero'),
        LearningMaterialChunk(index: 1, text: 'saved chunk one'),
      ],
    );
    final store = _MemoryTaskStore(snapshot: initial);
    final scheduler = _FakeScheduler();

    final result =
        await _runner(
          store: store,
          scheduler: scheduler,
          keys: _KeyCapture(),
          chunker: chunker,
        ).run(
          snapshot: initial,
          control: LearningGenerationTaskControl(),
          onProgress: (_) {},
          cancelToken: CancelToken(),
        );

    expect(store.readSourceCalls, 0);
    expect(scheduler.receivedSnapshot!.chunks, hasLength(2));
    expect(scheduler.receivedSnapshot!.chunks.last.text, 'saved chunk one');
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
  });

  test('uses the pinned model key reader only during generation', () async {
    final cancelledStore = _MemoryTaskStore(
      snapshot: _snapshot(chunks: _chunks()),
    );
    final cancelledScheduler = _FakeScheduler();
    final cancelledKeys = _KeyCapture();
    final cancelled =
        await _runner(
          store: cancelledStore,
          scheduler: cancelledScheduler,
          keys: cancelledKeys,
          chunker: chunker,
        ).run(
          snapshot: _snapshot(chunks: _chunks()),
          control: LearningGenerationTaskControl(),
          onProgress: (_) {},
          cancelToken: CancelToken()..cancel(),
        );

    expect(cancelled.phase, LearningGenerationTaskPhase.cancelled);
    expect(cancelledKeys.reads, 0);
    expect(cancelledKeys.factoryCalls, 0);
    expect(cancelledScheduler.calls, 0);

    final store = _MemoryTaskStore(snapshot: _snapshot(chunks: _chunks()));
    final keys = _KeyCapture();
    await _runner(
      store: store,
      scheduler: _FakeScheduler(),
      keys: keys,
      chunker: chunker,
    ).run(
      snapshot: _snapshot(chunks: _chunks()),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(keys.reads, 1);
    expect(keys.factoryCalls, 1);
    expect(keys.modelProfileId, 'profile-1');
    expect(keys.apiKey, 'secret-key');
  });

  test('interrupted runner pauses instead of cancelling the task', () async {
    final store = _MemoryTaskStore(snapshot: _snapshot(chunks: _chunks()));
    final control = LearningGenerationTaskControl()..requestInterrupt();
    final token = CancelToken()..cancel();

    final result =
        await _runner(
          store: store,
          scheduler: _FakeScheduler(),
          keys: _KeyCapture(),
          chunker: chunker,
        ).run(
          snapshot: store.snapshot!,
          control: control,
          onProgress: (_) {},
          cancelToken: token,
        );

    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(result.failureKind, isNot(LearningGenerationFailureKind.cancelled));
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.paused);
    expect(store.snapshot!.chunks, hasLength(2));
  });

  test('factory receives the persisted structured-output cache', () async {
    final keys = _KeyCapture();
    final snapshot = _snapshot(
      chunks: _chunks(),
      structuredOutputModes: {
        'learning_word_core': StructuredOutputMode.toolCall,
      },
    );
    final store = _MemoryTaskStore(snapshot: snapshot);

    await _runner(
      store: store,
      scheduler: _FakeScheduler(),
      keys: keys,
      chunker: chunker,
    ).run(
      snapshot: snapshot,
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(
      keys.outputModes?.modeFor('learning_word_core'),
      StructuredOutputMode.toolCall,
    );
  });

  test('forwards the in-memory stop control to the scheduler', () async {
    final scheduler = _FakeScheduler();
    final control = LearningGenerationTaskControl();

    await _runner(
      store: _MemoryTaskStore(snapshot: _snapshot(chunks: _chunks())),
      scheduler: scheduler,
      keys: _KeyCapture(),
      chunker: chunker,
    ).run(
      snapshot: _snapshot(chunks: _chunks()),
      control: control,
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(scheduler.receivedControl, same(control));
  });

  test('cancelled runner leaves a cancelled snapshot', () async {
    final initial = _snapshot(
      chunks: _chunks(),
      completedChunks: _completed(0),
    );
    final store = _MemoryTaskStore(snapshot: initial);

    final result =
        await _runner(
          store: store,
          scheduler: _FakeScheduler(),
          keys: _KeyCapture(),
          chunker: chunker,
        ).run(
          snapshot: initial,
          control: LearningGenerationTaskControl(),
          onProgress: (_) {},
          cancelToken: CancelToken()..cancel(),
        );

    expect(result.phase, LearningGenerationTaskPhase.cancelled);
    expect(result.failureKind, LearningGenerationFailureKind.cancelled);
    expect(result.completedChunks, hasLength(1));
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.cancelled);
    expect(store.snapshot!.completedChunks, hasLength(1));
  });
}

LearningGenerationTaskRunner _runner({
  required _MemoryTaskStore store,
  required _FakeScheduler scheduler,
  required _KeyCapture keys,
  required LearningMaterialChunker chunker,
}) {
  return LearningGenerationTaskRunner(
    store: store,
    reader: DefaultLearningMaterialReader(),
    chunker: chunker,
    scheduler: scheduler,
    generatorFactory: (model, apiKey, outputModes) {
      keys.factoryCalls++;
      keys.modelProfileId = model.profileId;
      keys.apiKey = apiKey;
      keys.outputModes = outputModes;
      return LearningMaterialGenerator(
        llm: const _UnusedStructuredLlmClient(),
        space: SpaceId.guest(),
        prompts: const LearningMaterialPrompts(),
        decoder: const ChunkDraftDecoder(),
      );
    },
    apiKeyReader: (model) async {
      keys.reads++;
      keys.modelProfileId = model.profileId;
      return 'secret-key';
    },
  );
}

LearningGenerationTaskSnapshot _snapshot({
  List<LearningMaterialChunk> chunks = const [],
  List<CompletedLearningChunk> completedChunks = const [],
  Map<String, StructuredOutputMode> structuredOutputModes = const {},
}) {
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
    progress: LearningGenerationTaskProgress(
      completedChunks: completedChunks.length,
      totalChunks: chunks.length,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
    sourceFileName: 'notes.txt',
    chunks: chunks,
    completedChunks: completedChunks,
    structuredOutputModes: structuredOutputModes,
  );
}

List<LearningMaterialChunk> _chunks() => const [
  LearningMaterialChunk(index: 0, text: 'saved chunk zero'),
  LearningMaterialChunk(index: 1, text: 'saved chunk one'),
];

List<CompletedLearningChunk> _completed(int index) => [
  CompletedLearningChunk(index: index, draft: _reviewed(index)),
];

ReviewedChunkDraft _reviewed(int index) {
  final draft = ChunkDraft(
    title: '测试',
    description: '测试描述',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [
      ChunkWordDraft(
        headword: 'word$index',
        definitions: ['释义$index'],
        senseKey: 'word$index',
        forms: [LearningForm(key: 'base', text: 'word$index', label: '原形')],
        questions: [
          ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: 'word$index 的意思？',
            options: ['释义$index', '其他'],
            answers: ['释义$index'],
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.fillBlank,
            stem: 'I ___ $index.',
            answers: ['word$index'],
            formKey: 'base',
          ),
        ],
      ),
    ],
  );
  return ReviewedChunkDraft(initial: draft, reviewed: draft);
}

class _KeyCapture {
  int reads = 0;
  int factoryCalls = 0;
  String? modelProfileId;
  String? apiKey;
  StructuredOutputModeCache? outputModes;
}

class _FakeScheduler extends LearningGenerationChunkScheduler {
  _FakeScheduler();

  int calls = 0;
  LearningGenerationTaskSnapshot? receivedSnapshot;
  LearningGenerationTaskControl? receivedControl;

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required LearningGenerationTaskSnapshot snapshot,
    required CheckpointedChunkGenerator generator,
    required LearningGenerationTaskStore store,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    calls++;
    receivedSnapshot = snapshot;
    receivedControl = control;
    final progress = LearningGenerationTaskProgress(
      completedChunks: snapshot.chunks.length,
      totalChunks: snapshot.chunks.length,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    );
    onProgress(progress);
    return snapshot.copyWith(
      phase: LearningGenerationTaskPhase.awaitingMerge,
      runningChunkIndices: const {},
      clearFailure: true,
      progress: progress,
    );
  }
}

class _MemoryTaskStore implements LearningGenerationTaskStore {
  _MemoryTaskStore({this.snapshot});

  LearningGenerationTaskSnapshot? snapshot;
  final Map<String, Uint8List> sourceBytes = {};
  ExpiredGenerationNotice? expiredNotice;
  final List<String> deletedSourceTaskIds = [];
  int readSourceCalls = 0;

  @override
  Future<void> delete() async {
    snapshot = null;
    sourceBytes.clear();
  }

  @override
  Future<void> deleteSourceBytes(String taskId) async {
    deletedSourceTaskIds.add(taskId);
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
  Future<Uint8List?> readSourceBytes(String taskId) async {
    readSourceCalls++;
    return sourceBytes[taskId];
  }

  @override
  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot) async {
    this.snapshot = snapshot;
  }

  @override
  Future<void> writeSourceBytes(String taskId, Uint8List bytes) async {
    sourceBytes[taskId] = bytes;
  }
}

class _UnusedStructuredLlmClient implements StructuredLlmClient {
  const _UnusedStructuredLlmClient();

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) {
    throw StateError('The fake scheduler should not call the model.');
  }
}
