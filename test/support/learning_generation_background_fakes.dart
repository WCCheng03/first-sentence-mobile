import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/generated_draft_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_handler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_chunk_scheduler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_runner.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import 'learning_generation_fakes.dart';

LearningGenerationTaskSnapshot fakeTaskSnapshot({
  LearningGenerationTaskPhase phase = LearningGenerationTaskPhase.running,
  int completedChunks = 2,
  int totalChunks = 8,
  int activeChunks = 2,
  LearningGenerationFailureKind? failureKind,
  String taskId = 'learning.test',
  LearningLanguage? language,
  LearningGenerationTaskProgress? progress,
  List<GenerationChunkCheckpoint> chunkCheckpoints = const [],
  Set<int> failedChunkIndices = const {},
  GenerationRetryPolicy retryPolicy = const GenerationRetryPolicy(),
}) {
  final now = DateTime.utc(2026, 10, 28);
  final profile = fakeTaskProfile();
  return LearningGenerationTaskSnapshot(
    taskId: taskId,
    packId: 'generated.test',
    phase: phase,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(profile),
    language: language,
    sourceFileName: 'notes.txt',
    failureKind: failureKind,
    chunkCheckpoints: chunkCheckpoints,
    failedChunkIndices: failedChunkIndices,
    retryPolicy: retryPolicy,
    progress:
        progress ??
        LearningGenerationTaskProgress(
          completedChunks: completedChunks,
          totalChunks: totalChunks,
          activeChunks: activeChunks,
          stage: LearningGenerationStage.generating,
        ),
  );
}

LlmProfile fakeTaskProfile({
  String id = 'profile-1',
  String displayName = '测试模型',
  String modelId = 'test-model',
}) {
  final now = DateTime.utc(2026, 10, 28);
  return LlmProfile(
    id: id,
    spaceId: SpaceId.guest(),
    displayName: displayName,
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'http://127.0.0.1:8080',
    endpointPath: '/v1/chat/completions',
    modelId: modelId,
    createdAt: now,
    updatedAt: now,
  );
}

class FakeLearningGenerationTaskStore implements LearningGenerationTaskStore {
  LearningGenerationTaskSnapshot? snapshot;
  ExpiredGenerationNotice? expiredNotice;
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
    this.snapshot = snapshot;
  }

  @override
  Future<void> writeSourceBytes(String taskId, Uint8List bytes) async {
    sourceBytes[taskId] = Uint8List.fromList(bytes);
  }
}

class FakeLearningGenerationBackgroundService
    implements LearningGenerationBackgroundService {
  final StreamController<LearningGenerationTaskProgress> _progressController =
      StreamController<LearningGenerationTaskProgress>.broadcast();
  final StreamController<LearningGenerationTaskPhase> _phaseController =
      StreamController<LearningGenerationTaskPhase>.broadcast();
  final StreamController<String> _routeController =
      StreamController<String>.broadcast();
  final StreamController<String> _warningController =
      StreamController<String>.broadcast();

  final List<String> startedTaskIds = [];
  int stopCalls = 0;
  int cancelCalls = 0;
  int stopAutoRetryCalls = 0;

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

  void emitProgress(LearningGenerationTaskProgress progress) {
    _progressController.add(progress);
  }

  void emitPhase(LearningGenerationTaskPhase phase) {
    _phaseController.add(phase);
  }

  void emitNotificationRoute(String route) {
    _routeController.add(route);
  }

  @override
  Future<void> start(String taskId) async {
    startedTaskIds.add(taskId);
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> stopAutoRetry() async {
    stopAutoRetryCalls++;
    // Mirror the real adapters: the run settles into the paused phase after
    // the stop signal, once the scheduler has persisted the pause.
    _phaseController.add(LearningGenerationTaskPhase.paused);
  }

  @override
  Future<void> dispose() async {
    await Future.wait([
      _progressController.close(),
      _phaseController.close(),
      _routeController.close(),
      _warningController.close(),
    ]);
  }
}

GenerationFailure _unknownFailure() {
  return GenerationFailure.fromKind(
    LearningGenerationFailureKind.unknown,
    stage: LearningGenerationStage.generating,
  );
}

class FakeLearningGenerationTaskController
    extends LearningGenerationTaskController {
  factory FakeLearningGenerationTaskController({
    FakeLearningGenerationBackgroundService? backgroundService,
    LearningGenerationTaskSnapshot? initialSnapshot,
  }) {
    return FakeLearningGenerationTaskController._(
      backgroundService ?? FakeLearningGenerationBackgroundService(),
      initialSnapshot,
    );
  }

  FakeLearningGenerationTaskController._(
    this.background,
    LearningGenerationTaskSnapshot? initialSnapshot,
  ) : super(
        store: FakeLearningGenerationTaskStore(),
        backgroundService: background,
      ) {
    if (initialSnapshot != null) {
      state = LearningGenerationTaskState(snapshot: initialSnapshot);
    }
  }

  final FakeLearningGenerationBackgroundService background;
  int bootstrapCalls = 0;
  int cancelCalls = 0;
  int stopAutoRetryCalls = 0;
  int retryNowCalls = 0;
  int setNetworkAutoRetryCalls = 0;
  bool? lastNetworkAutoRetryEnabled;
  LearningGenerationStartResult nextStartResult =
      LearningGenerationStartResult.started;
  GenerationRetryPolicy? startedRetryPolicy;
  bool discardResult = true;
  int startCalls = 0;
  Completer<void>? startGate;
  int replaceCalls = 0;
  int discardCalls = 0;
  int prepareCalls = 0;
  bool prepareResult = true;
  int completeCalls = 0;
  bool completeResult = true;
  int markImportedCalls = 0;
  bool pendingImportPersistence = false;
  PickedDeviceFile? startedFile;
  LlmProfile? startedProfile;
  LearningLanguage? startedLanguage;
  LlmProfile? replacementProfile;

  void setSnapshot(LearningGenerationTaskSnapshot? snapshot) {
    state = LearningGenerationTaskState(snapshot: snapshot);
  }

  @override
  Future<void> bootstrap() async {
    bootstrapCalls++;
  }

  @override
  Future<LearningGenerationStartResult> start({
    required PickedDeviceFile file,
    required LlmProfile profile,
    LearningLanguage? language,
    GenerationRetryPolicy retryPolicy = const GenerationRetryPolicy(),
  }) async {
    startCalls++;
    startedFile = file;
    startedProfile = profile;
    startedLanguage = language;
    startedRetryPolicy = retryPolicy;
    final gate = startGate;
    if (gate != null) {
      await gate.future;
    }
    return nextStartResult;
  }

  @override
  Future<bool> discardActiveTask() async {
    discardCalls++;
    if (discardResult) {
      state = const LearningGenerationTaskState();
    }
    return discardResult;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
    state = const LearningGenerationTaskState();
  }

  @override
  bool get hasPendingImportPersistence => pendingImportPersistence;

  @override
  Future<bool> prepareImportPersistence() async {
    prepareCalls++;
    if (!prepareResult) {
      state = state.copyWith(busy: false, failure: _unknownFailure());
    }
    return prepareResult;
  }

  @override
  Future<bool> completeImportedTask() async {
    completeCalls++;
    if (!completeResult) {
      state = state.copyWith(busy: false, failure: _unknownFailure());
    }
    return completeResult;
  }

  @override
  Future<void> markImportedTask() async {
    markImportedCalls++;
    await super.markImportedTask();
  }

  @override
  Future<void> replaceModelProfile(LlmProfile profile) async {
    replaceCalls++;
    replacementProfile = profile;
  }

  @override
  Future<void> stopAutoRetry() async {
    stopAutoRetryCalls++;
    await super.stopAutoRetry();
  }

  @override
  Future<void> retryNow() async {
    retryNowCalls++;
    await super.retryNow();
  }

  @override
  Future<void> setNetworkAutoRetryEnabled(bool enabled) async {
    setNetworkAutoRetryCalls++;
    lastNetworkAutoRetryEnabled = enabled;
    await super.setNetworkAutoRetryEnabled(enabled);
  }
}

/// Executor double that drives the real [LearningGenerationTaskRunner] against
/// an in-memory store, so widget tests exercise the unified in-process path
/// with scripted generators instead of the network.
class ScriptedTaskRunnerExecutor
    implements LearningGenerationBackgroundExecutor {
  ScriptedTaskRunnerExecutor({
    required this.store,
    required this.generatorFactory,
    this.reader = const _NoopReader(),
    this.chunker = const LearningMaterialChunker(),
  });

  final LearningGenerationTaskStore store;

  /// Defaults to a reader that refuses to parse; tests with scripted bytes
  /// inject [FakeLearningMaterialReader] instead.
  final LearningMaterialReader reader;
  final LearningMaterialGenerator Function(
    LearningGenerationTaskModelSnapshot model,
    String? apiKey,
    StructuredOutputModeCache outputModes,
  )
  generatorFactory;
  final LearningMaterialChunker chunker;

  @override
  Future<LearningGenerationTaskSnapshot> run({
    required String taskId,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    final snapshot = await store.readSnapshot();
    if (snapshot == null || snapshot.taskId != taskId) {
      throw LearningGenerationException(LearningGenerationFailureKind.unknown);
    }
    final runner = LearningGenerationTaskRunner(
      store: store,
      reader: reader,
      chunker: chunker,
      scheduler: const LearningGenerationChunkScheduler(),
      generatorFactory: generatorFactory,
      apiKeyReader: (model) async => 'unused-test-key',
    );
    return runner.run(
      snapshot: snapshot,
      control: control,
      onProgress: onProgress,
      onPhase: onPhase,
      cancelToken: cancelToken,
    );
  }
}

/// In-memory [GeneratedDraftStore] for widget tests of the unified flow.
class InMemoryGeneratedDraftStore implements GeneratedDraftStore {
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

/// Reader double used by [ScriptedTaskRunnerExecutor] when a test provides
/// scripted extraction results instead of real file bytes.
class _NoopReader implements LearningMaterialReader {
  const _NoopReader();

  @override
  Future<ExtractedLearningMaterial> read(PickedDeviceFile file) async {
    throw LearningGenerationException(
      LearningGenerationFailureKind.unsupportedFile,
    );
  }
}

/// Scripted structured client whose queue can be extended for backfill runs.
class ResilientScriptedLlmClient implements StructuredLlmClient {
  ResilientScriptedLlmClient(this._results);

  final List<StructuredLlmResult> _results;

  int calls = 0;
  final List<List<LlmMessage>> messages = [];
  final List<LlmJsonSchema> schemas = [];

  List<LlmMessage> get lastMessages => messages.last;

  void enqueue(List<StructuredLlmResult> next) => _results.addAll(next);

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    calls++;
    this.messages.add(List<LlmMessage>.unmodifiable(messages));
    schemas.add(schema);
    if (_results.isEmpty) {
      throw StateError('ResilientScriptedLlmClient has no queued result.');
    }
    onCall?.call(StructuredLlmCallKind.primary);
    return _results.removeAt(0);
  }
}

/// Small-contract outcome for one component attempt in an end-to-end script.
enum ResilientOutputFormat { valid, invalidJson, schemaInvalid }

/// Per-word failure script consumed by [resilientComponentResults].
class ResilientWordScript {
  const ResilientWordScript(
    this.headword, {
    this.core = const [],
    this.questions = const [],
  });

  final String headword;
  final List<ResilientOutputFormat> core;
  final List<ResilientOutputFormat> questions;

  bool get coreSkipped =>
      core.isNotEmpty && core.last != ResilientOutputFormat.valid;
  bool get questionsSkipped =>
      questions.isNotEmpty && questions.last != ResilientOutputFormat.valid;
}

/// Builds ordered model responses for the real component scheduler.
///
/// A word runs core attempts, question attempts and a final review. A
/// `[invalidJson, invalidJson, schemaInvalid]` ladder is consumed as
/// initial -> targeted repair -> fresh retry and ends in a skip.
List<StructuredLlmResult> resilientComponentResults({
  required List<ResilientWordScript> words,
  bool includeExtraction = true,
}) {
  final results = <StructuredLlmResult>[];
  if (includeExtraction) {
    results.add(
      StructuredLlmResult(
        value: <String, Object?>{
          'title': '旅行选词',
          'description': '从资料提取的学习词表',
          'language': const <String, Object?>{
            'code': 'en',
            'name': '英语',
            'nativeName': 'English',
          },
          'words': [
            for (final word in words)
              <String, Object?>{
                'headword': word.headword,
                'senseHint': null,
                'formHint': null,
              },
          ],
        },
        rawText: '{}',
      ),
    );
  }

  for (final word in words) {
    final coreFormats = word.core.isEmpty
        ? const <ResilientOutputFormat>[ResilientOutputFormat.valid]
        : word.core;
    for (final format in coreFormats) {
      results.add(_coreResult(word.headword, format));
    }
    if (word.coreSkipped) {
      continue;
    }

    final questionFormats = word.questions.isEmpty
        ? const <ResilientOutputFormat>[ResilientOutputFormat.valid]
        : word.questions;
    for (final format in questionFormats) {
      results.add(_questionResult(word.headword, format));
    }
    if (word.questionsSkipped) {
      continue;
    }

    results.add(
      StructuredLlmResult(
        value: <String, Object?>{'verdict': 'ok', 'findings': const []},
        rawText: '{}',
      ),
    );
  }
  return results;
}

StructuredLlmResult _coreResult(String headword, ResilientOutputFormat format) {
  final validWord =
      (oneWordChunkMap(headword: headword)['words']! as List).single
          as Map<String, Object?>;
  final core = <String, Object?>{
    for (final entry in validWord.entries)
      if (entry.key != 'questions') entry.key: entry.value,
  };
  return _resultFor(
    core,
    format,
    invalidValue: <String, Object?>{'headword': headword},
  );
}

StructuredLlmResult _questionResult(
  String headword,
  ResilientOutputFormat format,
) {
  final validWord =
      (oneWordChunkMap(headword: headword)['words']! as List).single
          as Map<String, Object?>;
  return _resultFor(
    <String, Object?>{'questions': validWord['questions']},
    format,
    invalidValue: <String, Object?>{'questions': const <String>[]},
  );
}

StructuredLlmResult _resultFor(
  Map<String, Object?> valid,
  ResilientOutputFormat format, {
  required Map<String, Object?> invalidValue,
}) {
  switch (format) {
    case ResilientOutputFormat.valid:
      return StructuredLlmResult(value: valid, rawText: '{}');
    case ResilientOutputFormat.invalidJson:
      return const StructuredLlmResult(value: null, rawText: '{"unclosed":');
    case ResilientOutputFormat.schemaInvalid:
      return StructuredLlmResult(
        value: invalidValue,
        rawText: jsonEncode(invalidValue),
      );
  }
}
