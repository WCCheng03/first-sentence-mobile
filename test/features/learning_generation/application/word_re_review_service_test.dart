import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/word_re_review_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_fakes.dart';

void main() {
  test(
    'fixable review regenerates affected components and returns changed word',
    () async {
      final original = _fixtureWord();
      final corrected = original.copyWithDefinitions(const [
        'corrected definition',
      ]);
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
              WordReviewFinding(code: WordReviewFindingCode.questionCoverage),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _coreFrom(corrected),
        questions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      expect(outcome.verdict, WordReviewVerdict.fixable);
      expect(outcome.word.definitions.first, 'corrected definition');
      expect(outcome.reviewUnavailable, isFalse);
      expect(generator.coreCalls, 1);
      expect(generator.questionCalls, 1);
      expect(generator.reviewCalls, 2);
      expect(generator.fullWordReviewCalls, 0);
    },
  );

  test('review JSON failure leaves the word unchanged', () async {
    final original = _fixtureWord();
    final generator = _ReReviewGenerator(
      reviewResponses: [
        LearningGenerationException(LearningGenerationFailureKind.invalidJson),
      ],
      core: _coreFrom(original),
      questions: original.questions,
    );
    final service = WordReReviewService(generator: generator);

    final outcome = await service.reReview(chunk: chunk, word: original);

    expect(outcome.word, same(original));
    expect(outcome.verdict, WordReviewVerdict.ok);
    expect(outcome.findings, isEmpty);
    expect(outcome.reviewUnavailable, isTrue);
    expect(generator.coreCalls, 0);
    expect(generator.questionCalls, 0);
  });

  test(
    'provider availability failure is not converted to a review warning',
    () async {
      final original = _fixtureWord();
      final generator = _ReReviewGenerator(
        reviewResponses: [
          LearningGenerationException(LearningGenerationFailureKind.network),
        ],
        core: _coreFrom(original),
        questions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      await expectLater(
        service.reReview(chunk: chunk, word: original),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.network,
          ),
        ),
      );
      expect(generator.coreCalls, 0);
    },
  );
}

ChunkWordDraft _fixtureWord() =>
    const ChunkDraftDecoder().decode(oneWordChunkMap()).words.single;

extension _ChunkWordDraftCopy on ChunkWordDraft {
  ChunkWordDraft copyWithDefinitions(List<String> definitions) {
    return ChunkWordDraft(
      headword: headword,
      definitions: definitions,
      senseKey: senseKey,
      forms: forms,
      questions: questions,
      reading: reading,
      partOfSpeech: partOfSpeech,
      examples: examples,
    );
  }
}

WordCoreDraft _coreFrom(ChunkWordDraft word) {
  return WordCoreDraft(
    headword: word.headword,
    reading: word.reading,
    partOfSpeech: word.partOfSpeech,
    definitions: word.definitions,
    examples: word.examples,
    senseKey: word.senseKey,
    baseForm: word.forms.firstWhere((form) => form.key == 'base'),
    alternateForms: word.forms.where((form) => form.key != 'base').toList(),
  );
}

class _ReReviewGenerator extends FakeLearningMaterialGenerator {
  _ReReviewGenerator({
    required this.reviewResponses,
    required this.core,
    required this.questions,
  }) : super();

  final List<Object> reviewResponses;
  final WordCoreDraft core;
  final List<ChunkQuestionDraft> questions;

  int coreCalls = 0;
  int questionCalls = 0;
  int fullWordReviewCalls = 0;
  var _reviewIndex = 0;

  @override
  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    reviewCalls++;
    onCall?.call(StructuredLlmCallKind.primary);
    final response = reviewResponses[_reviewIndex++];
    if (response is LearningGenerationException) {
      throw response;
    }
    return response as WordReviewResult;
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
    coreCalls++;
    onCall?.call(StructuredLlmCallKind.primary);
    return core;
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
    questionCalls++;
    onCall?.call(StructuredLlmCallKind.primary);
    return QuestionBatchDecodeResult(questions: questions, rejected: const []);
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
    fullWordReviewCalls++;
    throw StateError('Legacy full-word review must not be used.');
  }
}
