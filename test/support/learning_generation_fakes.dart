import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide VoiceProfile, ConversationRole;
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:uuid/uuid.dart' as uuid;

/// Extracted material returned by [FakeLearningMaterialReader].

const LearningMaterialChunk generationTestChunk = LearningMaterialChunk(
  index: 0,
  text: 'She commutes by train.',
);

const LearningMaterialChunk chunk = generationTestChunk;

/// Structured-client double that consumes queued results and records requests.
class ScriptedStructuredLlmClient implements StructuredLlmClient {
  ScriptedStructuredLlmClient(List<StructuredLlmResult> results, {this.onCall})
    : _results = [...results];

  final List<StructuredLlmResult> _results;
  final void Function(int call)? onCall;

  int calls = 0;
  final List<List<LlmMessage>> messages = [];
  final List<LlmJsonSchema> schemas = [];
  final List<SpaceId> spaces = [];
  final List<CancelToken?> cancelTokens = [];
  final List<StructuredOutputModeCache?> modeCaches = [];

  /// The stage inferred for the most recent structured request.
  LearningGenerationStage? currentStage;

  /// The most recent stage, retaining [repairing] once a repair occurred.
  ///
  /// This makes `lastStage == repairing` a concise assertion that a completed
  /// generate flow exercised the repair path.
  LearningGenerationStage? lastStage;

  List<LlmMessage> get lastMessages => messages.last;

  LlmJsonSchema? get lastSchema => schemas.isEmpty ? null : schemas.last;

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
    spaces.add(space);
    cancelTokens.add(cancelToken);
    modeCaches.add(modeCache);
    final stage = _stageForSchema(schema.name);
    currentStage = stage;
    if (stage != null && lastStage != LearningGenerationStage.repairing) {
      lastStage = stage;
    }

    if (_results.isEmpty) {
      throw StateError('ScriptedStructuredLlmClient has no queued result.');
    }
    final result = _results.removeAt(0);
    onCall?.call(StructuredLlmCallKind.primary);
    this.onCall?.call(calls);
    return result;
  }

  static LearningGenerationStage? _stageForSchema(String name) {
    return switch (name) {
      'learning_chunk_generation' => LearningGenerationStage.generating,
      'learning_chunk_review' => LearningGenerationStage.reviewing,
      'learning_chunk_word_review' => LearningGenerationStage.reviewing,
      'learning_chunk_repair' => LearningGenerationStage.repairing,
      'learning_chunk_review_repair' => LearningGenerationStage.repairing,
      'learning_chunk_word_review_repair' => LearningGenerationStage.repairing,
      'learning_word_extraction' => LearningGenerationStage.extracting,
      'learning_word_generation' => LearningGenerationStage.generating,
      'learning_word_extraction_repair' => LearningGenerationStage.repairing,
      _ => null,
    };
  }
}

/// A structured-client double that always throws a safe LLM failure.
class ThrowingStructuredLlmClient implements StructuredLlmClient {
  const ThrowingStructuredLlmClient(this.failure);

  final LlmException failure;

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    onCall?.call(StructuredLlmCallKind.primary);
    throw failure;
  }
}

/// A valid two-word v3 chunk fixture. Each call returns fresh mutable objects.
Map<String, Object?> validChunkMap({
  String title = '旅行英语',
  String description = '从旅行资料生成的英语学习包',
  List<Map<String, Object?>>? words,
}) {
  return <String, Object?>{
    'title': title,
    'description': description,
    'language': const {'code': 'en', 'name': '英语', 'nativeName': 'English'},
    'words':
        words ??
        <Map<String, Object?>>[
          validWordMap(
            headword: 'commute',
            definitions: const ['通勤；往返于工作地点'],
            alternateText: 'commutes',
          ),
          validWordMap(
            headword: 'reservation',
            definitions: const ['预订；预约'],
            alternateText: 'reservations',
          ),
        ],
  };
}

Map<String, Object?> reviewedChunkMap() =>
    validChunkMap(description: '经原文核对后的英语学习包');

Map<String, Object?> oneWordChunkMap({String headword = 'commute'}) {
  return validChunkMap(
    words: <Map<String, Object?>>[
      validWordMap(
        headword: headword,
        definitions: const ['通勤；往返于工作地点'],
        alternateText: '${headword}s',
      ),
    ],
  );
}

Map<String, Object?> validWordMap({
  required String headword,
  required List<String> definitions,
  required String alternateText,
}) {
  return <String, Object?>{
    'headword': headword,
    if (headword == 'commute') 'reading': '/kəˈmjuːt/',
    'partOfSpeech': 'noun',
    'definitions': definitions,
    'examples': <Map<String, Object?>>[
      {
        'text': 'An example uses $headword.',
        'translation': '一个使用 $headword 的例句。',
      },
    ],
    'senseKey': '$headword-sense',
    'baseForm': <String, Object?>{'text': headword, 'label': '原形'},
    'alternateForms': <Map<String, Object?>>[
      {'key': 'alternate', 'text': alternateText, 'label': '其他形式'},
    ],
    'questions': <Map<String, Object?>>[
      {
        'type': 'choice',
        'stem': '“$headword”在这里最接近哪个意思？',
        'options': <String>[definitions.first, '不相关', '错误', '另一个意思'],
        'answers': <String>[definitions.first],
        'explanation': '这是该词的语境释义。',
      },
      {
        'type': 'fill_blank',
        'stem': 'I ___ by train every day.',
        'answers': <String>[headword],
        'formKey': 'base',
      },
      {
        'type': 'dictation',
        'stem': '听写这个单词。',
        'answers': <String>[headword],
        'formKey': 'base',
      },
      {
        'type': 'fill_blank',
        'stem': 'She ___ to work.',
        'answers': <String>[alternateText],
        'formKey': 'alternate',
      },
      {
        'type': 'choice',
        'stem': '“$headword”在这里的词形是哪个？',
        'options': <String>[alternateText, headword, '无关词形', '另一个词形'],
        'answers': <String>[alternateText],
        'formKey': 'alternate',
      },
    ],
  };
}

ExtractedLearningMaterial fakeExtractedMaterial(
  String text, {
  LearningMaterialKind kind = LearningMaterialKind.txt,
  String fileName = 'notes.txt',
  int? pageCount,
  int? textBearingPageCount,
}) {
  final isPdf = kind == LearningMaterialKind.pdf;
  return ExtractedLearningMaterial(
    kind: kind,
    fileName: fileName,
    text: text,
    sha256: 'b' * 64,
    pageCount: pageCount ?? (isPdf ? 1 : 0),
    textBearingPageCount: textBearingPageCount ?? (isPdf ? 1 : 0),
  );
}

/// Reader double that returns one scripted extraction or failure.
class FakeLearningMaterialReader implements LearningMaterialReader {
  FakeLearningMaterialReader({this.extracted, this.failure});

  final ExtractedLearningMaterial? extracted;
  final LearningGenerationException? failure;

  int calls = 0;

  @override
  Future<ExtractedLearningMaterial> read(PickedDeviceFile file) async {
    calls++;
    final failure = this.failure;
    if (failure != null) {
      throw failure;
    }
    final extracted = this.extracted;
    if (extracted == null) {
      throw StateError('FakeLearningMaterialReader has no scripted result.');
    }
    return extracted;
  }
}

/// Generator double that records orchestration inputs and scripts failures.
///
/// Failures are consumed one per [generate] call by call position, so a retry
/// call after a scripted failure succeeds automatically.
class FakeLearningMaterialGenerator implements LearningMaterialGenerator {
  FakeLearningMaterialGenerator({
    Map<int, Object> failures = const {},
    Map<String, Object?>? chunkMap,
  }) : failures = Map<int, Object>.unmodifiable(failures),
       chunkMap = chunkMap ?? validChunkMap();

  /// Scripted failures keyed by generate-call index (0-based); exceptions are
  /// thrown, anything else is a test bug.
  final Map<int, Object> failures;

  /// Chunk draft map decoded for every generate call.
  final Map<String, Object?> chunkMap;

  int generateCalls = 0;
  int reviewCalls = 0;
  int reviewDraftCalls = 0;
  int repairCalls = 0;
  final List<LearningMaterialChunk> generatedChunks = [];
  final List<LearningLanguage?> fixedLanguages = [];
  final List<List<String>> generatedHeadwords = [];

  @override
  StructuredLlmClient get llm => throw UnimplementedError();

  @override
  SpaceId get space => SpaceId.guest();

  @override
  LearningMaterialPrompts get prompts => const LearningMaterialPrompts();

  @override
  ChunkDraftDecoder get decoder => const ChunkDraftDecoder();

  @override
  WordExtractionDecoder get wordDecoder => const WordExtractionDecoder();

  @override
  StructuredOutputModeCache get outputModes => _outputModes;
  final StructuredOutputModeCache _outputModes = StructuredOutputModeCache();

  @override
  Future<ReviewedChunkDraft> generate({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
  }) async {
    generateCalls++;
    generatedChunks.add(chunk);
    fixedLanguages.add(fixedLanguage);
    this.generatedHeadwords.add(List<String>.of(generatedHeadwords));
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    final failure = failures[generateCalls - 1];
    if (failure != null) {
      if (failure is Exception) {
        throw failure;
      }
      throw StateError('Unsupported scripted failure: $failure');
    }
    onStage?.call(LearningGenerationStage.generating);
    onStage?.call(LearningGenerationStage.reviewing);
    final draft = _decodedDraft();
    return ReviewedChunkDraft(initial: draft, reviewed: draft);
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
    generateCalls++;
    generatedChunks.add(chunk);
    fixedLanguages.add(fixedLanguage);
    this.generatedHeadwords.add(List<String>.of(generatedHeadwords));
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    final failure = failures[generateCalls - 1];
    if (failure != null) {
      if (failure is Exception) {
        throw failure;
      }
      throw StateError('Unsupported scripted failure: $failure');
    }
    onStage?.call(LearningGenerationStage.generating);
    onCall?.call(StructuredLlmCallKind.primary);
    return _decodedDraft();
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
    reviewCalls++;
    reviewDraftCalls++;
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onStage?.call(LearningGenerationStage.reviewing);
    onCall?.call(StructuredLlmCallKind.primary);
    return ReviewedChunkDraft(initial: initial, reviewed: _decodedDraft());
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
    repairCalls++;
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onStage?.call(LearningGenerationStage.repairing);
    onCall?.call(StructuredLlmCallKind.primary);
    return _decodedDraft();
  }

  /// Optional scripted handler for [reviewWord]; when null, reviewWord
  /// fails the test with a state error.
  ChunkWordDraft Function(LearningMaterialChunk chunk, ChunkWordDraft word)?
  onReviewWord;

  /// Chunks and input drafts passed to [reviewWord], in call order.
  final List<LearningMaterialChunk> reviewWordChunks = [];
  final List<ChunkWordDraft> reviewWordInputs = [];

  @override
  Future<ChunkWordDraft> reviewWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    reviewCalls++;
    reviewWordChunks.add(chunk);
    reviewWordInputs.add(word);
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onStage?.call(LearningGenerationStage.reviewing);
    onCall?.call(StructuredLlmCallKind.primary);
    final handler = onReviewWord;
    if (handler == null) {
      throw StateError(
        'FakeLearningMaterialGenerator.onReviewWord is not set.',
      );
    }
    return handler(chunk, word);
  }

  /// Optional scripted handler for [extractWords]; when null, extractWords
  /// fails the test with a state error.
  WordExtraction Function(LearningMaterialChunk chunk)? onExtractWords;

  /// Chunks passed to [extractWords], in call order.
  final List<LearningMaterialChunk> extractChunks = [];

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
    extractChunks.add(chunk);
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    final handler = onExtractWords;
    if (handler == null) {
      throw StateError(
        'FakeLearningMaterialGenerator.onExtractWords is not set.',
      );
    }
    return handler(chunk);
  }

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
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onCall?.call(StructuredLlmCallKind.primary);
    final handler = onExtractWords;
    final extraction = handler == null
        ? WordExtraction(
            title: '测试',
            description: '测试描述',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: const [ExtractedWord(headword: 'word0')],
          )
        : handler(chunk);
    onResult?.call(
      const StructuredLlmResult(
        value: {'words': []},
        rawText: '{"words":[]}',
      ),
    );
    return extraction;
  }

  /// Optional scripted handler for [generateWordDraft]; when null,
  /// generateWordDraft fails the test with a state error.
  ChunkWordDraft Function(LearningMaterialChunk chunk, ExtractedWord word)?
  onGenerateWordDraft;

  /// Chunks and input words passed to [generateWordDraft], in call order.
  final List<LearningMaterialChunk> generateWordChunks = [];
  final List<ExtractedWord> generateWordInputs = [];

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
    generateWordChunks.add(chunk);
    generateWordInputs.add(word);
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onStage?.call(LearningGenerationStage.generating);
    onCall?.call(StructuredLlmCallKind.primary);
    final handler = onGenerateWordDraft;
    if (handler == null) {
      throw StateError(
        'FakeLearningMaterialGenerator.onGenerateWordDraft is not set.',
      );
    }
    return handler(chunk, word);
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
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onCall?.call(StructuredLlmCallKind.primary);
    final handler = onGenerateWordDraft;
    final draft = handler == null
        ? _decodedDraft().words.firstWhere(
            (candidate) => candidate.headword == word.headword,
            orElse: () => _decodedDraft().words.first,
          )
        : handler(chunk, word);
    _questionsByHeadword[draft.headword] = draft.questions;
    onResult?.call(
      const StructuredLlmResult(
        value: {'headword': 'component'},
        rawText: '{"headword":"component"}',
      ),
    );
    return WordCoreDraft(
      headword: draft.headword,
      reading: draft.reading,
      partOfSpeech: draft.partOfSpeech,
      definitions: draft.definitions,
      examples: draft.examples,
      senseKey: draft.senseKey,
      baseForm: draft.forms.isEmpty
          ? LearningForm(key: 'base', text: draft.headword)
          : draft.forms.first,
      alternateForms: draft.forms.length <= 1
          ? const []
          : draft.forms.skip(1).toList(growable: false),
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
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onCall?.call(StructuredLlmCallKind.primary);
    final all = _questionsByHeadword[core.headword] ?? const [];
    final questions = targetFormKeys.isEmpty
        ? all
        : [
            for (final question in all)
              if (question.formKey != null &&
                  targetFormKeys.contains(question.formKey))
                question,
          ];
    onResult?.call(
      const StructuredLlmResult(
        value: {'questions': []},
        rawText: '{"questions":[]}',
      ),
    );
    return QuestionBatchDecodeResult(questions: questions, rejected: const []);
  }

  @override
  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
    onCall?.call(StructuredLlmCallKind.primary);
    onResult?.call(
      const StructuredLlmResult(
        value: {'verdict': 'ok'},
        rawText: '{"verdict":"ok","findings":[]}',
      ),
    );
    return const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []);
  }

  final Map<String, List<ChunkQuestionDraft>> _questionsByHeadword = {};

  ChunkDraft _decodedDraft() {
    return const ChunkDraftDecoder().decode(chunkMap);
  }
}

/// Uuid double handing out deterministic sequential v4-shaped values.
class SequentialUuid implements uuid.Uuid {
  SequentialUuid({this.prefix = '00000000-0000-4000-8000'});

  final String prefix;
  int counter = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #v4) {
      return '$prefix-${(counter++).toString().padLeft(12, '0')}';
    }
    return super.noSuchMethod(invocation);
  }
}

/// AppDatabase test double that can fail the next transaction after its
/// action body completes, so everything written inside it is rolled back.
/// Used to inject failures inside the real repository apply path.
class RollbackTestDatabase extends AppDatabase {
  RollbackTestDatabase.forTesting(super.executor) : super.forTesting();

  bool failNextTransaction = false;

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) {
    if (!failNextTransaction) {
      return super.transaction(action, requireNew: requireNew);
    }
    failNextTransaction = false;
    return super.transaction<T>(() async {
      await action();
      throw _InjectedTransactionFailure();
    }, requireNew: requireNew);
  }
}

class _InjectedTransactionFailure implements Exception {}

/// Library double that records import entry points and applies imports
/// through the production repository, so flow tests exercise the real
/// transaction, canonical merge and progress sharing.
class FakeLearningLibraryRepository extends LearningLibraryRepository {
  // ignore: use_super_parameters
  FakeLearningLibraryRepository(AppDatabase database)
    : _database = database,
      _real = LearningLibraryRepository(database),
      super(database);

  final LearningLibraryRepository _real;
  final AppDatabase _database;

  int previewCalls = 0;
  int applyCalls = 0;

  /// Fails [applyContentImport] before the real repository opens its
  /// transaction. Limitation: this covers the controller/UI failure handling
  /// only; the real transaction rollback path is exercised by
  /// [failApplyInsideTransaction] instead.
  bool failApply = false;

  /// Arms a [RollbackTestDatabase] so the real repository's own transaction
  /// fails after its writes, exercising the production rollback path.
  bool failApplyInsideTransaction = false;
  ContentImportPreview? preview;
  Map<String, PackConflictChoice> lastChoices = const {};

  /// Packs actually written by successful [applyContentImport] calls, in order.
  final List<LearningPack> appliedPacks = [];

  int get packCount => appliedPacks.length;

  @override
  Future<ContentImportPreview> previewContentImport(
    LearningContentFile file, {
    bool enforceLibraryLimits = true,
  }) async {
    previewCalls++;
    final preview = this.preview;
    if (preview != null) {
      return preview;
    }
    return _real.previewContentImport(file);
  }

  @override
  Future<ContentImportResult> applyContentImport(
    ContentImportPlan plan, {
    bool enforceLibraryLimits = true,
  }) async {
    applyCalls++;
    lastChoices = plan.choices;
    if (failApply) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.importFailed,
      );
    }
    if (failApplyInsideTransaction) {
      final db = _database;
      if (db is! RollbackTestDatabase) {
        throw StateError(
          'failApplyInsideTransaction requires a RollbackTestDatabase.',
        );
      }
      db.failNextTransaction = true;
    }
    final result = await _real.applyContentImport(plan);
    appliedPacks.addAll(
      plan.file.packs.where((pack) => result.appliedPackIds.contains(pack.id)),
    );
    return result;
  }

  /// Full content export of everything applied so far, through the
  /// production content codec: source metadata only, never raw material text.
  Future<String> exportAllJson() async {
    final packs = <LearningPack>[];
    for (final pack in appliedPacks) {
      final stored = await _real.loadPack(pack.id);
      if (stored != null) {
        packs.add(stored);
      }
    }
    return encodeLearningContent(
      LearningContentFile(exportedAt: DateTime.utc(2026, 10, 27), packs: packs),
    );
  }
}
