import 'dart:convert';

import 'package:dio/dio.dart';

import '../../local_ai/domain/llm_provider_models.dart';
import '../../local_ai/domain/space_id.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_ai/data/llm_client.dart';
import '../../local_ai/data/pinned_structured_llm_client.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../domain/chunk_draft_decoder.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/chunk_draft_schema.dart';
import '../domain/generation_chunk_checkpoint.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/learning_material_prompts.dart';
import '../domain/reviewed_chunk_draft.dart';
import '../domain/question_batch_decoder.dart';
import '../domain/word_component_repair.dart';
import '../domain/word_component_schemas.dart';
import '../domain/word_core_decoder.dart';
import '../domain/word_extraction_decoder.dart';
import '../domain/word_extraction_models.dart';
import '../domain/word_extraction_schema.dart';
import '../domain/word_generation_contracts.dart';
import '../domain/word_review_decoder.dart';

/// User-visible phases reported while one source chunk is processed.
enum LearningGenerationStage {
  extracting,
  generating,
  repairing,
  reviewing,
  merging,
  validating,
}

/// Generates, repairs and automatically reviews one source chunk.
abstract interface class ChunkDraftGenerator {
  Future<ReviewedChunkDraft> generate({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
  });
}

/// Runs one resumable stage of the per-chunk model workflow.
abstract interface class CheckpointedChunkGenerator {
  Future<ChunkDraft> generateDraft({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  });

  /// Extracts the word list for one source chunk without drafting content.
  Future<WordExtraction> extractWords({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  });

  /// Generates the full v3 draft for exactly one extracted word.
  Future<ChunkWordDraft> generateWordDraft({
    required LearningMaterialChunk chunk,
    required ExtractedWord word,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  });

  Future<ReviewedChunkDraft> reviewDraft({
    required LearningMaterialChunk chunk,
    required ChunkDraft initial,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  });

  Future<ChunkDraft> repairDraft({
    required LearningMaterialChunk chunk,
    required ChunkRepairCheckpoint repair,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  });

  Future<ChunkWordDraft> reviewWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  });
}

/// Component-level generation contract for callers that run the decomposed
/// word pipeline. It deliberately extends, rather than widens, the legacy
/// [CheckpointedChunkGenerator] interface.
abstract interface class ComponentChunkGenerator
    implements CheckpointedChunkGenerator {
  StructuredOutputModeCache get outputModes;

  /// Runs one extraction call, optionally targeting a saved repair context.
  ///
  /// The scheduler owns the full initial -> repair -> clean ladder; this
  /// method deliberately performs exactly one model request.
  Future<WordExtraction> extractWordsOnce({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  });

  Future<WordCoreDraft> generateWordCore({
    required LearningMaterialChunk chunk,
    required ExtractedWord word,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  });

  Future<QuestionBatchDecodeResult> generateQuestions({
    required LearningMaterialChunk chunk,
    required WordCoreDraft core,
    required Set<String> targetFormKeys,
    required List<ChunkQuestionDraft> existingQuestions,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  });

  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  });
}

/// Task-scoped structured-output mode cache attached to each generator.
///
/// An expando stores the cache without adding a public field, while
/// [ComponentChunkGenerator.outputModes] exposes one stable cache per real
/// generator.
final Expando<StructuredOutputModeCache> _generatorOutputModes =
    Expando<StructuredOutputModeCache>();

class LearningMaterialGenerator
    implements ChunkDraftGenerator, ComponentChunkGenerator {
  LearningMaterialGenerator({
    required this.llm,
    required this.space,
    required this.prompts,
    required this.decoder,
    this.wordDecoder = const WordExtractionDecoder(),
    StructuredOutputModeCache? outputModes,
  }) {
    _generatorOutputModes[this] = outputModes ?? StructuredOutputModeCache();
  }

  final StructuredLlmClient llm;
  final SpaceId space;
  final LearningMaterialPrompts prompts;
  final ChunkDraftDecoder decoder;
  final WordExtractionDecoder wordDecoder;

  @override
  Future<ReviewedChunkDraft> generate({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
  }) async {
    final initial = await generateDraft(
      chunk: chunk,
      fixedLanguage: fixedLanguage,
      generatedHeadwords: generatedHeadwords,
      cancelToken: cancelToken,
      onStage: onStage,
    );
    return reviewDraft(
      chunk: chunk,
      initial: initial,
      fixedLanguage: fixedLanguage,
      cancelToken: cancelToken,
      onStage: onStage,
    );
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
    _checkCancelled(cancelToken);
    onStage?.call(LearningGenerationStage.generating);

    final generation = await _complete(
      messages: prompts.generation(
        chunk: chunk,
        fixedLanguage: fixedLanguage,
        generatedHeadwords: generatedHeadwords,
      ),
      schemaName: 'learning_chunk_generation',
      cancelToken: cancelToken,
      onCall: onCall,
    );
    return _decodeWithRepair(
      generation,
      repairTarget: ChunkRepairTarget.generation,
      cancelToken: cancelToken,
      onStage: onStage,
      chunk: chunk,
      fixedLanguage: fixedLanguage,
      onCall: onCall,
      onRepairCheckpoint: onRepairCheckpoint,
    );
  }

  /// Selection stage of the two-stage word flow: pick words, no content.
  ///
  /// Invalid output is repaired through [ChunkRepairTarget.extraction] with
  /// the standalone extraction-repair prompt and [WordExtractionDecoder].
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
    StructuredLlmResult? firstResult;
    onStage?.call(LearningGenerationStage.extracting);
    try {
      return await extractWordsOnce(
        chunk: chunk,
        fixedLanguage: fixedLanguage,
        generatedHeadwords: generatedHeadwords,
        cancelToken: cancelToken,
        onCall: onCall,
        onResult: (result) => firstResult = result,
      );
    } on LearningGenerationException catch (error) {
      if (!_isComponentFormatFailure(error)) {
        rethrow;
      }
      onStage?.call(LearningGenerationStage.repairing);
      final checkpoint = ChunkRepairCheckpoint(
        target: ChunkRepairTarget.extraction,
        invalidRawText: firstResult?.rawText ?? '',
        invalidValue: firstResult?.value,
        errors: error.issues,
      );
      onRepairCheckpoint?.call(checkpoint);
      return extractWordsOnce(
        chunk: chunk,
        fixedLanguage: fixedLanguage,
        generatedHeadwords: generatedHeadwords,
        cancelToken: cancelToken,
        onCall: onCall,
        repair: WordComponentRepair(
          component: WordGenerationComponent.extraction,
          invalidRawText: firstResult?.rawText ?? '',
          invalidValue: firstResult?.value,
          errors: error.issues,
        ),
      );
    }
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
    _requireRepairComponent(repair, WordGenerationComponent.extraction);
    final output = await _completeComponent(
      this,
      messages: repair == null
          ? prompts.wordExtraction(
              chunk: chunk,
              fixedLanguage: fixedLanguage,
              generatedHeadwords: generatedHeadwords,
            )
          : prompts.extractionRepair(
              invalidOutput: _componentRepairInput(repair),
              errors: repair.errors,
              chunk: chunk,
              fixedLanguage: fixedLanguage,
            ),
      schemaName: repair == null
          ? 'learning_word_extraction'
          : 'learning_word_extraction_repair',
      schema: wordExtractionJsonSchema(),
      cancelToken: cancelToken,
      onCall: onCall,
    );
    onResult?.call(output);
    try {
      return wordDecoder.decode(output.value ?? output.rawText);
    } on LearningFormatException catch (error) {
      throw _componentFormatFailure(error);
    }
  }

  /// Per-word generation stage: full v3 draft for exactly one extracted word.
  ///
  /// Reuses the generation decode/repair chain with `_requireOneWord`; the
  /// repair target stays [ChunkRepairTarget.generation] because the output is
  /// still a v3 chunk JSON.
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
    _checkCancelled(cancelToken);
    onStage?.call(LearningGenerationStage.generating);
    final output = await _complete(
      messages: prompts.wordGeneration(
        chunk: chunk,
        word: word,
        fixedLanguage: fixedLanguage,
      ),
      schemaName: 'learning_word_generation',
      cancelToken: cancelToken,
      onCall: onCall,
    );
    final draft = await _decodeWithRepair(
      output,
      repairTarget: ChunkRepairTarget.generation,
      cancelToken: cancelToken,
      onStage: onStage,
      validate: _requireOneWord,
      chunk: chunk,
      fixedLanguage: fixedLanguage,
      requireSingleWord: true,
      onCall: onCall,
      onRepairCheckpoint: onRepairCheckpoint,
    );
    return draft.words.single;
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
    _checkCancelled(cancelToken);
    onStage?.call(LearningGenerationStage.reviewing);
    final review = await _complete(
      messages: prompts.review(
        chunk: chunk,
        draft: initial,
        fixedLanguage: fixedLanguage,
      ),
      schemaName: 'learning_chunk_review',
      cancelToken: cancelToken,
      onCall: onCall,
    );
    final reviewed = await _decodeWithRepair(
      review,
      repairTarget: ChunkRepairTarget.review,
      cancelToken: cancelToken,
      onStage: onStage,
      chunk: chunk,
      fixedLanguage: fixedLanguage,
      onCall: onCall,
      onRepairCheckpoint: onRepairCheckpoint,
    );

    return ReviewedChunkDraft(initial: initial, reviewed: reviewed);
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
    _checkCancelled(cancelToken);
    if (repair.target == ChunkRepairTarget.extraction) {
      // Extraction repairs are replayed inside [extractWords]; a persisted
      // extraction-target checkpoint must never reach the draft-repair chain,
      // where its WordExtraction result could not satisfy this signature.
      throw LearningGenerationException(
        LearningGenerationFailureKind.unknown,
        issues: const [
          LearningValidationError(
            path: 'repair.target',
            message: '选词修复 checkpoint 不能通过草稿修复链恢复。',
          ),
        ],
      );
    }
    onStage?.call(LearningGenerationStage.repairing);
    return (await _executeRepair(
      chunk: chunk,
      repair: repair,
      fixedLanguage: fixedLanguage,
      cancelToken: cancelToken,
      onCall: onCall,
    )) as ChunkDraft;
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
    _checkCancelled(cancelToken);
    onStage?.call(LearningGenerationStage.reviewing);
    final output = await _complete(
      messages: prompts.wordReview(chunk: chunk, word: word),
      schemaName: 'learning_chunk_word_review',
      cancelToken: cancelToken,
      onCall: onCall,
    );
    final draft = await _decodeWithRepair(
      output,
      repairTarget: ChunkRepairTarget.wordReview,
      cancelToken: cancelToken,
      onStage: onStage,
      validate: _requireOneWord,
      chunk: chunk,
      currentWord: word,
      requireSingleWord: true,
      onCall: onCall,
      onRepairCheckpoint: onRepairCheckpoint,
    );
    return draft.words.single;
  }

  Future<StructuredLlmResult> _complete({
    required List<LlmMessage> messages,
    required String schemaName,
    required CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
  }) async {
    _checkCancelled(cancelToken);
    try {
      final result = await llm.completeStructured(
        space: space,
        messages: messages,
        schema: LlmJsonSchema(
          name: schemaName,
          schema: _schemaFor(schemaName),
          strict: true,
        ),
        cancelToken: cancelToken,
        onCall: onCall,
      );
      _checkCancelled(cancelToken);
      return result;
    } on LlmException catch (error) {
      _checkCancelled(cancelToken);
      throw _mapLlmFailure(error);
    }
  }

  /// Provider schema registry by schema name, mirroring the names this
  /// generator issues to [StructuredLlmClient.completeStructured].
  static Map<String, Object?> _schemaFor(String schemaName) =>
      switch (schemaName) {
        'learning_word_extraction' => wordExtractionJsonSchema(),
        'learning_word_generation' => wordGenerationJsonSchema(),
        'learning_word_extraction_repair' => wordExtractionJsonSchema(),
        _ => chunkDraftJsonSchema(),
      };

  Future<ChunkDraft> _decodeWithRepair(
    StructuredLlmResult output, {
    required ChunkRepairTarget repairTarget,
    required CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    ChunkDraft Function(ChunkDraft draft)? validate,
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    ChunkWordDraft? currentWord,
    bool requireSingleWord = false,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    try {
      return _decode(output, validate);
    } on LearningFormatException catch (error) {
      _checkCancelled(cancelToken);
      onStage?.call(LearningGenerationStage.repairing);
      final checkpoint = ChunkRepairCheckpoint(
        target: repairTarget,
        invalidRawText: output.rawText,
        invalidValue: output.value,
        errors: error.errors,
        currentWord: currentWord,
        requireSingleWord: requireSingleWord,
      );
      onRepairCheckpoint?.call(checkpoint);
      return (await _executeRepair(
        chunk: chunk,
        repair: checkpoint,
        fixedLanguage: fixedLanguage,
        cancelToken: cancelToken,
        onCall: onCall,
      )) as ChunkDraft;
    }
  }

  /// Repairs invalid output for the checkpoint's repair target.
  ///
  /// Returns a [ChunkDraft] for draft targets and a [WordExtraction] for
  /// [ChunkRepairTarget.extraction]; callers cast to the type matching their
  /// target. Extraction repair uses the standalone extraction-repair prompt
  /// and [WordExtractionDecoder]; all other targets keep the v3 repair chain.
  Future<Object> _executeRepair({
    required LearningMaterialChunk chunk,
    required ChunkRepairCheckpoint repair,
    required LearningLanguage? fixedLanguage,
    required CancelToken? cancelToken,
    required StructuredLlmCallObserver? onCall,
  }) async {
    _checkCancelled(cancelToken);
    final isExtraction = repair.target == ChunkRepairTarget.extraction;
    final repaired = await _complete(
      messages: isExtraction
          ? prompts.extractionRepair(
              invalidOutput: _repairCheckpointInput(repair),
              errors: repair.errors,
              chunk: chunk,
              fixedLanguage: fixedLanguage,
            )
          : prompts.repair(
              invalidOutput: _repairCheckpointInput(repair),
              errors: repair.errors,
              chunk: chunk,
              fixedLanguage: fixedLanguage,
              currentWord: repair.currentWord,
              requireSingleWord: repair.requireSingleWord,
            ),
      schemaName: _repairSchemaName(repair.target),
      cancelToken: cancelToken,
      onCall: onCall,
    );

    try {
      return isExtraction
          ? wordDecoder.decode(repaired.value ?? repaired.rawText)
          : _decode(
              repaired,
              repair.requireSingleWord ? _requireOneWord : null,
            );
    } on LearningFormatException catch (error) {
      throw LearningGenerationException(
        _failureKindFor(error),
        issues: error.errors,
      );
    }
  }

  static String _repairSchemaName(ChunkRepairTarget target) {
    return switch (target) {
      ChunkRepairTarget.generation => 'learning_chunk_repair',
      ChunkRepairTarget.review => 'learning_chunk_review_repair',
      ChunkRepairTarget.wordReview => 'learning_chunk_word_review_repair',
      ChunkRepairTarget.extraction => 'learning_word_extraction_repair',
    };
  }

  ChunkDraft _decode(
    StructuredLlmResult output,
    ChunkDraft Function(ChunkDraft draft)? validate,
  ) {
    final draft = decoder.decode(output.value ?? output.rawText);
    return validate == null ? draft : validate(draft);
  }

  static ChunkDraft _requireOneWord(ChunkDraft draft) {
    if (draft.words.length == 1) {
      return draft;
    }
    throw const LearningFormatException([
      LearningValidationError(
        path: 'words',
        message: 'Must contain exactly one word (恰好一个词).',
      ),
    ]);
  }

  static String _repairCheckpointInput(ChunkRepairCheckpoint repair) {
    if (repair.invalidRawText.trim().isNotEmpty) {
      return repair.invalidRawText;
    }
    if (repair.invalidValue != null) {
      return jsonEncode(repair.invalidValue);
    }
    return '';
  }

  static LearningGenerationFailureKind _failureKindFor(
    LearningFormatException error,
  ) {
    return error is InvalidChunkJsonException ||
            error is InvalidWordExtractionJsonException
        ? LearningGenerationFailureKind.invalidJson
        : LearningGenerationFailureKind.schemaInvalid;
  }

  static LearningGenerationException _mapLlmFailure(LlmException error) {
    final kind = switch (error.kind) {
      LlmFailureKind.configuration => LearningGenerationFailureKind.noModel,
      LlmFailureKind.unauthorized => LearningGenerationFailureKind.unauthorized,
      LlmFailureKind.modelOrEndpointNotFound =>
        LearningGenerationFailureKind.modelNotFound,
      LlmFailureKind.rateLimited => LearningGenerationFailureKind.rateLimited,
      LlmFailureKind.server => LearningGenerationFailureKind.server,
      LlmFailureKind.network => LearningGenerationFailureKind.network,
      LlmFailureKind.invalidResponse =>
        LearningGenerationFailureKind.invalidJson,
      LlmFailureKind.cancelled => LearningGenerationFailureKind.cancelled,
    };
    return LearningGenerationException(
      kind,
      requestDefinitelyNotSent: error.requestDefinitelyNotSent,
    );
  }

  static void _checkCancelled(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
  }

  @override
  StructuredOutputModeCache get outputModes {
    final cache = _generatorOutputModes[this];
    if (cache != null) {
      return cache;
    }
    final created = StructuredOutputModeCache();
    _generatorOutputModes[this] = created;
    return created;
  }

  /// Generates or repairs one word core with exactly one model call.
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
    _requireRepairComponent(repair, WordGenerationComponent.core);
    final output = await _completeComponent(
      this,
      messages: repair == null
          ? prompts.wordCore(
              chunk: chunk,
              word: word,
              fixedLanguage: fixedLanguage,
            )
          : prompts.wordCoreRepair(
              invalidOutput: _componentRepairInput(repair),
              errors: repair.errors,
              chunk: chunk,
              word: word,
              fixedLanguage: fixedLanguage,
            ),
      schemaName: 'learning_word_core',
      schema: wordCoreJsonSchema(),
      cancelToken: cancelToken,
      onCall: onCall,
    );
    onResult?.call(output);
    try {
      return const WordCoreDecoder().decode(output.value ?? output.rawText);
    } on LearningFormatException catch (error) {
      throw _componentFormatFailure(error);
    }
  }

  /// Generates, fills or repairs one question batch with exactly one call.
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
    _requireRepairComponent(repair, WordGenerationComponent.questions);
    final messages = repair != null
        ? prompts.questionRepair(
            invalidOutput: _componentRepairInput(repair),
            errors: repair.errors,
            chunk: chunk,
            core: core,
            targetFormKeys: targetFormKeys,
            existingQuestions: existingQuestions,
          )
        : targetFormKeys.isEmpty
        ? prompts.questionBatch(
            chunk: chunk,
            core: core,
            existingQuestions: existingQuestions,
          )
        : prompts.questionGap(
            chunk: chunk,
            core: core,
            targetFormKeys: targetFormKeys,
            existingQuestions: existingQuestions,
          );
    final output = await _completeComponent(
      this,
      messages: messages,
      schemaName: 'learning_word_questions',
      schema: wordQuestionsJsonSchema(),
      cancelToken: cancelToken,
      onCall: onCall,
    );
    onResult?.call(output);
    try {
      return const QuestionBatchDecoder().decode(
        output.value ?? output.rawText,
        allowedFormKeys: <String>{
          core.baseForm.key,
          ...core.alternateForms.map((form) => form.key),
        },
      );
    } on LearningFormatException catch (error) {
      throw _componentFormatFailure(error);
    }
  }

  /// Reviews one assembled word with exactly one model call.
  ///
  /// The result only carries findings; it can never replace [word].
  @override
  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    final output = await _completeComponent(
      this,
      messages: prompts.wordReview(chunk: chunk, word: word),
      schemaName: 'learning_word_review',
      schema: wordReviewJsonSchema(),
      cancelToken: cancelToken,
      onCall: onCall,
    );
    onResult?.call(output);
    try {
      return const WordReviewDecoder().decode(output.value ?? output.rawText);
    } on LearningFormatException catch (error) {
      throw _componentFormatFailure(error);
    }
  }
}

Future<StructuredLlmResult> _completeComponent(
  LearningMaterialGenerator generator, {
  required List<LlmMessage> messages,
  required String schemaName,
  required Map<String, Object?> schema,
  required CancelToken? cancelToken,
  StructuredLlmCallObserver? onCall,
}) async {
  LearningMaterialGenerator._checkCancelled(cancelToken);
  final requestSchema = LlmJsonSchema(
    name: schemaName,
    schema: schema,
    strict: true,
  );
  try {
    final result = await _callStructuredClient(
      generator,
      messages: messages,
      schema: requestSchema,
      cancelToken: cancelToken,
      onCall: onCall,
    );
    LearningMaterialGenerator._checkCancelled(cancelToken);
    return result;
  } on LlmException catch (error) {
    LearningMaterialGenerator._checkCancelled(cancelToken);
    throw LearningMaterialGenerator._mapLlmFailure(error);
  }
}

Future<StructuredLlmResult> _callStructuredClient(
  LearningMaterialGenerator generator, {
  required List<LlmMessage> messages,
  required LlmJsonSchema schema,
  required CancelToken? cancelToken,
  StructuredLlmCallObserver? onCall,
}) {
  final llm = generator.llm;
  if (llm is DefaultLlmClient) {
    return llm.completeStructured(
      space: generator.space,
      messages: messages,
      schema: schema,
      cancelToken: cancelToken,
      onCall: onCall,
      modeCache: generator.outputModes,
    );
  }
  if (llm is PinnedStructuredLlmClient) {
    return llm.completeStructured(
      space: generator.space,
      messages: messages,
      schema: schema,
      cancelToken: cancelToken,
      onCall: onCall,
      modeCache: generator.outputModes,
    );
  }
  return llm.completeStructured(
    space: generator.space,
    messages: messages,
    schema: schema,
    cancelToken: cancelToken,
    onCall: onCall,
  );
}

void _requireRepairComponent(
  WordComponentRepair? repair,
  WordGenerationComponent expected,
) {
  if (repair == null || repair.component == expected) {
    return;
  }
  throw LearningGenerationException(
    LearningGenerationFailureKind.schemaInvalid,
    issues: const [
      LearningValidationError(
        path: 'repair.component',
        message: 'Repair context targets a different component.',
      ),
    ],
  );
}

String _componentRepairInput(WordComponentRepair repair) {
  if (repair.invalidRawText.trim().isNotEmpty) {
    return repair.invalidRawText;
  }
  if (repair.invalidValue != null) {
    return jsonEncode(repair.invalidValue);
  }
  return '';
}

LearningGenerationException _componentFormatFailure(
  LearningFormatException error,
) {
  return LearningGenerationException(
    _componentFailureKind(error),
    issues: error.errors,
  );
}

bool _isComponentFormatFailure(LearningGenerationException error) {
  return error.kind == LearningGenerationFailureKind.invalidJson ||
      error.kind == LearningGenerationFailureKind.schemaInvalid;
}

LearningGenerationFailureKind _componentFailureKind(
  LearningFormatException error,
) {
  for (final issue in error.errors) {
    if (issue.path == r'$' && _isComponentJsonParseIssue(issue.message)) {
      return LearningGenerationFailureKind.invalidJson;
    }
  }
  return LearningGenerationFailureKind.schemaInvalid;
}

bool _isComponentJsonParseIssue(String message) {
  return message.endsWith('is not valid JSON.') ||
      message.endsWith('must be a JSON object or JSON string.') ||
      message.endsWith('root must be a JSON object.');
}
