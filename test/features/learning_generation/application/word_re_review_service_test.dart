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
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_fakes.dart';

void main() {
  test(
    'general question coverage uses one full batch without repair context',
    () async {
      final original = _fixtureWord();
      final withoutGeneral = _copyWord(
        original,
        questions: original.questions.skip(1).toList(),
      );
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.questionCoverage),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _coreFrom(withoutGeneral),
        fullBatchQuestions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(
        chunk: chunk,
        word: withoutGeneral,
      );

      final call = generator.questionCalls.single;
      expect(call.mode, _QuestionMode.fullBatch);
      expect(call.repair, isNull);
      expect(call.targetFormKeys, isEmpty);
      expect(call.existingQuestions, isEmpty);
      expect(outcome.reviewUnavailable, isFalse);
      expect(
        outcome.word.questions.any((question) => question.formKey == null),
        isTrue,
      );
    },
  );

  test(
    'answer mismatch replaces the indexed question using its inferred form',
    () async {
      final original = _fixtureWord();
      final wrong = ChunkQuestionDraft(
        type: original.questions[1].type,
        stem: original.questions[1].stem,
        answers: const ['known wrong answer'],
        formKey: original.questions[1].formKey,
      );
      final word = _copyWord(
        original,
        questions: [
          original.questions[0],
          wrong,
          ...original.questions.skip(2),
        ],
      );
      final corrected = original.questions[1];
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(
                code: WordReviewFindingCode.answerMismatch,
                questionIndex: 1,
              ),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _coreFrom(word),
        fullBatchQuestions: original.questions,
        repairQuestions: [corrected],
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: word);

      final call = generator.questionCalls.single;
      expect(call.mode, _QuestionMode.repair);
      expect(call.targetFormKeys, {'base'});
      expect(
        call.existingQuestions.any(
          (question) => question.answers.contains('known wrong answer'),
        ),
        isFalse,
      );
      expect(outcome.reviewUnavailable, isFalse);
      expect(outcome.word.questions, hasLength(word.questions.length));
      expect(
        outcome.word.questions.any(
          (question) => question.answers.contains('known wrong answer'),
        ),
        isFalse,
      );
      expect(
        outcome.word.questions.any(
          (question) =>
              question.formKey == 'base' &&
              question.answers.contains(original.headword),
        ),
        isTrue,
      );
    },
  );

  test('unresolvable supplied index forces full batch without removing a form match', () async {
    final original = _fixtureWord();
    final general = original.questions[0];
    final unrelatedBase = original.questions[1];
    final word = _copyWord(
      original,
      questions: [general, unrelatedBase, ...original.questions.skip(3)],
    );
    final generator = _ReReviewGenerator(
      reviewResponses: [
        const WordReviewResult(
          verdict: WordReviewVerdict.fixable,
          findings: [
            WordReviewFinding(
              code: WordReviewFindingCode.answerMismatch,
              formKey: 'base',
              questionIndex: 0,
            ),
          ],
        ),
        const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
      ],
      core: _coreFrom(word),
      fullBatchQuestions: original.questions,
      repairQuestions: [unrelatedBase],
    );
    final service = WordReReviewService(generator: generator);

    final outcome = await service.reReview(chunk: chunk, word: word);

    final call = generator.questionCalls.single;
    expect(general.formKey, isNull);
    expect(call.mode, _QuestionMode.fullBatch);
    expect(call.repair, isNull);
    expect(call.existingQuestions, isEmpty);
    expect(
      outcome.word.questions.where(
        (question) =>
            question.formKey == 'base' && question.stem == unrelatedBase.stem,
      ),
      hasLength(1),
    );
  });

  test(
    'answer mismatch without a safe index uses full-batch regeneration',
    () async {
      final original = _fixtureWord();
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.answerMismatch),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _coreFrom(original),
        fullBatchQuestions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      final call = generator.questionCalls.single;
      expect(call.mode, _QuestionMode.fullBatch);
      expect(call.repair, isNull);
      expect(call.targetFormKeys, isEmpty);
      expect(call.existingQuestions, isEmpty);
      expect(outcome.reviewUnavailable, isFalse);
    },
  );

  test(
    'fixable review regenerates affected core and returns changed word',
    () async {
      final original = _fixtureWord();
      final corrected = _copyWord(
        original,
        definitions: const ['corrected definition'],
      );
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _coreFrom(corrected),
        fullBatchQuestions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      expect(outcome.verdict, WordReviewVerdict.fixable);
      expect(outcome.word.definitions.first, 'corrected definition');
      expect(outcome.reviewUnavailable, isFalse);
      expect(generator.coreCalls, 1);
      expect(generator.questionCalls, isEmpty);
      expect(generator.reviewCalls, 2);
      expect(generator.fullWordReviewCalls, 0);
    },
  );

  test(
    'second fixable verification keeps the local correction as warning',
    () async {
      final original = _fixtureWord();
      final corrected = _copyWord(
        original,
        definitions: const ['corrected definition'],
      );
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
            ],
          ),
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
            ],
          ),
        ],
        core: _coreFrom(corrected),
        fullBatchQuestions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      expect(outcome.word.definitions.first, 'corrected definition');
      expect(outcome.reviewUnavailable, isFalse);
      expect(outcome.verificationReview?.verdict, WordReviewVerdict.fixable);
      expect(generator.coreCalls, 1);
      expect(generator.reviewCalls, 2);
    },
  );

  test(
    'verification format failure keeps the locally valid correction',
    () async {
      final original = _fixtureWord();
      final corrected = _copyWord(
        original,
        definitions: const ['corrected definition'],
      );
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
            ],
          ),
          LearningGenerationException(
            LearningGenerationFailureKind.invalidJson,
          ),
        ],
        core: _coreFrom(corrected),
        fullBatchQuestions: original.questions,
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      expect(outcome.word.definitions.first, 'corrected definition');
      expect(outcome.reviewUnavailable, isTrue);
      expect(outcome.verificationReview, isNull);
      expect(generator.coreCalls, 1);
      expect(generator.reviewCalls, 2);
    },
  );

  test('review JSON failure leaves the word unchanged', () async {
    final original = _fixtureWord();
    final generator = _ReReviewGenerator(
      reviewResponses: [
        LearningGenerationException(LearningGenerationFailureKind.invalidJson),
      ],
      core: _coreFrom(original),
      fullBatchQuestions: original.questions,
    );
    final service = WordReReviewService(generator: generator);

    final outcome = await service.reReview(chunk: chunk, word: original);

    expect(outcome.word, same(original));
    expect(outcome.verdict, WordReviewVerdict.ok);
    expect(outcome.findings, isEmpty);
    expect(outcome.reviewUnavailable, isTrue);
    expect(generator.coreCalls, 0);
    expect(generator.questionCalls, isEmpty);
  });

  test(
    'manual correction retries cleanly after a targeted repair fails',
    () async {
      final original = _fixtureWord();
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _copyCore(
          _coreFrom(original),
          definitions: ['clean retry result'],
        ),
        fullBatchQuestions: original.questions,
        coreErrors: [
          LearningGenerationException(
            LearningGenerationFailureKind.invalidJson,
          ),
        ],
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      expect(outcome.reviewUnavailable, isFalse);
      expect(outcome.word.definitions.first, 'clean retry result');
      expect(generator.coreCalls, 2);
      expect(generator.coreRepairFlags, [true, false]);
    },
  );

  test(
    'continued question format failure keeps the corrected core and warns',
    () async {
      final original = _fixtureWord();
      final generator = _ReReviewGenerator(
        reviewResponses: [
          const WordReviewResult(
            verdict: WordReviewVerdict.fixable,
            findings: [
              WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
              WordReviewFinding(
                code: WordReviewFindingCode.answerMismatch,
                questionIndex: 1,
              ),
            ],
          ),
          const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []),
        ],
        core: _copyCore(
          _coreFrom(original),
          definitions: ['corrected meaning'],
        ),
        fullBatchQuestions: original.questions,
        repairQuestions: [original.questions[1]],
        questionErrors: [
          LearningGenerationException(
            LearningGenerationFailureKind.invalidJson,
          ),
          LearningGenerationException(
            LearningGenerationFailureKind.schemaInvalid,
          ),
          LearningGenerationException(
            LearningGenerationFailureKind.invalidJson,
          ),
        ],
      );
      final service = WordReReviewService(generator: generator);

      final outcome = await service.reReview(chunk: chunk, word: original);

      expect(outcome.word.definitions.first, 'corrected meaning');
      expect(outcome.word.questions, original.questions);
      expect(
        generator.questionCalls,
        hasLength(3),
        reason: 'repairFlags=${generator.questionRepairFlags}',
      );
      expect(outcome.reviewUnavailable, isTrue);
      expect(outcome.correctionFormatFailure, isTrue);
      expect(generator.questionRepairFlags, [false, true, false]);
    },
  );

  test('failed questions after core identity change leaves the original word unchanged', () async {
    final original = _fixtureWord();
    final changedIdentity = _copyCore(
      _coreFrom(original),
      definitions: const ['corrected definition'],
      headword: 'changed',
      senseKey: 'changed.sense',
    );
    final generator = _ReReviewGenerator(
      reviewResponses: [
        const WordReviewResult(
          verdict: WordReviewVerdict.fixable,
          findings: [
            WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
          ],
        ),
      ],
      core: changedIdentity,
      fullBatchQuestions: original.questions,
      questionErrors: [
        LearningGenerationException(LearningGenerationFailureKind.invalidJson),
        LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
        LearningGenerationException(LearningGenerationFailureKind.invalidJson),
      ],
    );
    final service = WordReReviewService(generator: generator);

    final outcome = await service.reReview(chunk: chunk, word: original);

    expect(outcome.word.headword, original.headword);
    expect(outcome.word.senseKey, original.senseKey);
    expect(outcome.reviewUnavailable, isTrue);
    expect(outcome.correctionFormatFailure, isTrue);
    expect(generator.questionCalls, hasLength(3));
    expect(generator.reviewCalls, 1);
  });

  test('provider availability failure during correction is rethrown', () async {
    final original = _fixtureWord();
    final generator = _ReReviewGenerator(
      reviewResponses: [
        const WordReviewResult(
          verdict: WordReviewVerdict.fixable,
          findings: [
            WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
          ],
        ),
      ],
      core: _coreFrom(original),
      fullBatchQuestions: original.questions,
      coreError: LearningGenerationException(
        LearningGenerationFailureKind.network,
      ),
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
    expect(generator.reviewCalls, 1);
    expect(generator.questionCalls, isEmpty);
  });

  test(
    'provider availability failure during initial review is rethrown',
    () async {
      final original = _fixtureWord();
      final generator = _ReReviewGenerator(
        reviewResponses: [
          LearningGenerationException(LearningGenerationFailureKind.network),
        ],
        core: _coreFrom(original),
        fullBatchQuestions: original.questions,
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

ChunkWordDraft _copyWord(
  ChunkWordDraft word, {
  List<String>? definitions,
  List<ChunkQuestionDraft>? questions,
}) {
  return ChunkWordDraft(
    headword: word.headword,
    definitions: definitions ?? word.definitions,
    senseKey: word.senseKey,
    forms: word.forms,
    questions: questions ?? word.questions,
    reading: word.reading,
    partOfSpeech: word.partOfSpeech,
    examples: word.examples,
  );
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

WordCoreDraft _copyCore(
  WordCoreDraft core, {
  required List<String> definitions,
  String? headword,
  String? senseKey,
}) {
  final effectiveHeadword = headword ?? core.headword;
  return WordCoreDraft(
    headword: effectiveHeadword,
    reading: core.reading,
    partOfSpeech: core.partOfSpeech,
    definitions: definitions,
    examples: core.examples,
    senseKey: senseKey ?? core.senseKey,
    baseForm: LearningForm(key: 'base', text: effectiveHeadword),
    alternateForms: core.alternateForms,
  );
}

enum _QuestionMode { repair, fullBatch, gap }

class _QuestionCall {
  _QuestionCall({
    required this.repair,
    required this.targetFormKeys,
    required this.existingQuestions,
  });

  final WordComponentRepair? repair;
  final Set<String> targetFormKeys;
  final List<ChunkQuestionDraft> existingQuestions;

  _QuestionMode get mode {
    if (repair != null) {
      return _QuestionMode.repair;
    }
    return targetFormKeys.isEmpty ? _QuestionMode.fullBatch : _QuestionMode.gap;
  }
}

class _ReReviewGenerator extends FakeLearningMaterialGenerator {
  _ReReviewGenerator({
    required this.reviewResponses,
    required this.core,
    required this.fullBatchQuestions,
    this.repairQuestions = const [],
    this.coreError,
    List<Object>? coreErrors,
    List<Object>? questionErrors,
  }) : coreErrors = coreErrors == null ? const [] : List<Object>.of(coreErrors),
       questionErrors = questionErrors == null
           ? const []
           : List<Object>.of(questionErrors),
       super();

  final List<Object> reviewResponses;
  final WordCoreDraft core;
  final List<ChunkQuestionDraft> fullBatchQuestions;
  final List<ChunkQuestionDraft> repairQuestions;
  Object? coreError;
  final List<Object> coreErrors;
  final List<Object> questionErrors;

  int coreCalls = 0;
  final List<bool> coreRepairFlags = [];
  final List<bool> questionRepairFlags = [];
  int fullWordReviewCalls = 0;
  final List<_QuestionCall> questionCalls = [];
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
    coreRepairFlags.add(repair != null);
    onCall?.call(StructuredLlmCallKind.primary);
    if (coreErrors.isNotEmpty) {
      final failure = coreErrors.removeAt(0);
      onResult?.call(
        const StructuredLlmResult(value: null, rawText: '{"headword":'),
      );
      if (failure is LearningGenerationException) {
        throw failure;
      }
      throw failure;
    }
    final singleFailure = coreError;
    if (singleFailure != null) {
      coreError = null;
      throw singleFailure;
    }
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
    final call = _QuestionCall(
      repair: repair,
      targetFormKeys: Set<String>.unmodifiable(targetFormKeys),
      existingQuestions: List<ChunkQuestionDraft>.unmodifiable(
        existingQuestions,
      ),
    );
    questionCalls.add(call);
    questionRepairFlags.add(repair != null);
    onCall?.call(StructuredLlmCallKind.primary);
    if (questionErrors.isNotEmpty) {
      final failure = questionErrors.removeAt(0);
      onResult?.call(
        const StructuredLlmResult(value: null, rawText: '{"questions":'),
      );
      if (failure is LearningGenerationException) {
        throw failure;
      }
      throw failure;
    }
    final questions = switch (call.mode) {
      _QuestionMode.repair => repairQuestions,
      _QuestionMode.fullBatch => fullBatchQuestions,
      _QuestionMode.gap => [
        for (final question in fullBatchQuestions)
          if (question.formKey != null &&
              targetFormKeys.contains(question.formKey))
            question,
      ],
    };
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
