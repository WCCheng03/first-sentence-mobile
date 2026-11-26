import 'dart:convert';

import 'package:dio/dio.dart';

import '../../local_learning/domain/learning_errors.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../data/learning_material_generator.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/word_component_repair.dart';
import '../domain/word_draft_assembler.dart';
import '../domain/word_component_recovery.dart';
import '../domain/word_extraction_models.dart';
import '../domain/word_generation_contracts.dart';

/// Result of one explicit user-triggered word re-review.
class WordReReviewOutcome {
  WordReReviewOutcome({
    required this.word,
    required this.verdict,
    required List<WordReviewFinding> findings,
    required this.reviewUnavailable,
    this.correctionFormatFailure = false,
    this.verificationReview,
  }) : findings = List<WordReviewFinding>.unmodifiable(findings);

  /// Corrected word, or the exact input word when no safe correction landed.
  final ChunkWordDraft word;

  /// Verdict from the issue-only review that triggered this outcome.
  final WordReviewVerdict verdict;

  /// Bounded issue summaries from the triggering review.
  final List<WordReviewFinding> findings;

  /// True when a review response was absent or invalid at the format level.
  final bool reviewUnavailable;

  /// True when an attempted component correction still failed to decode.
  /// The caller can surface a warning without discarding a valid word.
  final bool correctionFormatFailure;

  /// Advisory result from the post-correction verification review, when one
  /// valid response was received.
  final WordReviewResult? verificationReview;
}

/// Runs manual re-review through the decomposed word pipeline.
///
/// Provider availability failures propagate to the caller so the controller
/// can surface its existing safe failure path. A format failure in the initial
/// review or correction leaves the input word unchanged; a format failure in
/// verification is a non-blocking warning on the locally valid correction.
class WordReReviewService {
  const WordReReviewService({required this.generator});

  final ComponentChunkGenerator generator;

  Future<WordReReviewOutcome> reReview({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
  }) async {
    final WordReviewResult review;
    try {
      review = await generator.reviewAssembledWord(
        chunk: chunk,
        word: word,
        cancelToken: cancelToken,
        onCall: onCall,
      );
    } on LearningGenerationException catch (error) {
      if (_isFormatFailure(error)) {
        return _unavailable(word);
      }
      rethrow;
    }

    if (review.verdict == WordReviewVerdict.ok) {
      return WordReReviewOutcome(
        word: word,
        verdict: review.verdict,
        findings: review.findings,
        reviewUnavailable: false,
      );
    }

    final correctionPlan = planWordReviewCorrection(review, word);
    final coreFindings = review.findings.where(_isCoreFinding).toList();
    final questionFindings = review.findings.where(_isQuestionFinding).toList();
    final originalCore = _coreFrom(word);
    var core = originalCore;
    var correctionFailed = false;
    if (coreFindings.isNotEmpty) {
      final recovery = await recoverWordComponent<WordCoreDraft>(
        initialRepair: WordComponentRepair(
          component: WordGenerationComponent.core,
          invalidRawText: _findingSummary(coreFindings),
          errors: _repairErrors(coreFindings),
        ),
        resumeCount: 0,
        maxResumeRepairAttempts: 0,
        component: WordGenerationComponent.core,
        repairTargetKeys: const {},
        persistRepair: (repair, resumeCount) async {},
        call: (repair, kind) => _coreCall(
          chunk: chunk,
          word: word,
          repair: repair,
          cancelToken: cancelToken,
          onCall: onCall,
        ),
      );
      final correctedCore = recovery.value;
      if (correctedCore == null) {
        return _unavailable(
          word,
          verdict: review.verdict,
          findings: review.findings,
          correctionFormatFailure: true,
        );
      }
      core = correctedCore;
    }

    final coreChanged = !sameWordCoreIdentity(originalCore, core);
    final questionPlan = coreChanged
        ? WordReviewCorrectionPlan.fullBatch()
        : correctionPlan;
    var questions = word.questions;
    if (questionPlan.regenerateQuestions) {
      final recovery = await recoverWordComponent<QuestionBatchDecodeResult>(
        initialRepair: !questionPlan.fullQuestionBatch
            ? WordComponentRepair(
                component: WordGenerationComponent.questions,
                invalidRawText: _findingSummary(questionFindings),
                errors: _repairErrors(questionFindings),
                targetFormKeys: questionPlan.targetFormKeys,
              )
            : null,
        resumeCount: 0,
        maxResumeRepairAttempts: 0,
        component: WordGenerationComponent.questions,
        repairTargetKeys: questionPlan.targetFormKeys,
        persistRepair: (repair, resumeCount) async {},
        call: (repair, kind) => _questionCall(
          chunk: chunk,
          core: core,
          plan: questionPlan,
          repair: repair,
          cancelToken: cancelToken,
          onCall: onCall,
        ),
      );
      final batch = recovery.value;
      if (batch == null) {
        if (coreChanged) {
          // Old questions cannot describe the corrected identity. Never pair
          // them with the new core; leave the original word untouched.
          return _unavailable(
            word,
            verdict: review.verdict,
            findings: review.findings,
            correctionFormatFailure: true,
          );
        }
        // Keep the locally valid original questions and the corrected core.
        correctionFailed = true;
      } else {
        questions = !questionPlan.fullQuestionBatch
            ? deduplicateQuestions([
                ...questionPlan.existingQuestions,
                ...batch.questions,
              ])
            : deduplicateQuestions(batch.questions);
      }
    }

    final assembly = assembleWordDraft(core: core, questions: questions);
    final corrected = assembly.word;
    if (corrected == null ||
        assembly.issues.isNotEmpty ||
        assembly.gaps.isNotEmpty) {
      return _unavailable(
        word,
        verdict: review.verdict,
        findings: review.findings,
        correctionFormatFailure: correctionFailed,
      );
    }

    if (correctionFailed) {
      return WordReReviewOutcome(
        word: corrected,
        verdict: review.verdict,
        findings: review.findings,
        reviewUnavailable: true,
        correctionFormatFailure: true,
      );
    }

    final WordReviewResult verification;
    try {
      // The verification review is advisory: a second fixable verdict does
      // not start another repair cycle, and format failures cannot undo a
      // locally valid correction.
      verification = await generator.reviewAssembledWord(
        chunk: chunk,
        word: corrected,
        cancelToken: cancelToken,
        onCall: onCall,
      );
    } on LearningGenerationException catch (error) {
      if (_isFormatFailure(error)) {
        return WordReReviewOutcome(
          word: corrected,
          verdict: review.verdict,
          findings: review.findings,
          reviewUnavailable: true,
          verificationReview: null,
        );
      }
      rethrow;
    }

    return WordReReviewOutcome(
      word: corrected,
      verdict: review.verdict,
      findings: review.findings,
      reviewUnavailable: false,
      verificationReview: verification,
    );
  }

  static bool _isFormatFailure(LearningGenerationException error) {
    return error.kind == LearningGenerationFailureKind.invalidJson ||
        error.kind == LearningGenerationFailureKind.schemaInvalid;
  }

  Future<WordComponentCallResult<WordCoreDraft>> _coreCall({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    required WordComponentRepair? repair,
    required CancelToken? cancelToken,
    required StructuredLlmCallObserver? onCall,
  }) async {
    var result = const StructuredLlmResult(value: null, rawText: '');
    try {
      final core = await generator.generateWordCore(
        chunk: chunk,
        word: _extractedWord(word),
        cancelToken: cancelToken,
        onCall: onCall,
        repair: repair,
        onResult: (next) => result = next,
      );
      return WordComponentCallResult(value: core, result: result);
    } on LearningGenerationException catch (error) {
      if (!_isFormatFailure(error)) {
        rethrow;
      }
      return WordComponentCallResult(failure: error, result: result);
    }
  }

  Future<WordComponentCallResult<QuestionBatchDecodeResult>> _questionCall({
    required LearningMaterialChunk chunk,
    required WordCoreDraft core,
    required WordReviewCorrectionPlan plan,
    required WordComponentRepair? repair,
    required CancelToken? cancelToken,
    required StructuredLlmCallObserver? onCall,
  }) async {
    var result = const StructuredLlmResult(value: null, rawText: '');
    try {
      final batch = await generator.generateQuestions(
        chunk: chunk,
        core: core,
        targetFormKeys: plan.targetFormKeys,
        existingQuestions: plan.existingQuestions,
        cancelToken: cancelToken,
        onCall: onCall,
        repair: repair,
        onResult: (next) => result = next,
      );
      return WordComponentCallResult(value: batch, result: result);
    } on LearningGenerationException catch (error) {
      if (!_isFormatFailure(error)) {
        rethrow;
      }
      return WordComponentCallResult(failure: error, result: result);
    }
  }

  static WordReReviewOutcome _unavailable(
    ChunkWordDraft word, {
    WordReviewVerdict verdict = WordReviewVerdict.ok,
    List<WordReviewFinding> findings = const [],
    bool correctionFormatFailure = false,
  }) {
    return WordReReviewOutcome(
      word: word,
      verdict: verdict,
      findings: findings,
      reviewUnavailable: true,
      correctionFormatFailure: correctionFormatFailure,
    );
  }

  static bool _isCoreFinding(WordReviewFinding finding) {
    return switch (finding.code) {
      WordReviewFindingCode.meaningMismatch ||
      WordReviewFindingCode.formMismatch ||
      WordReviewFindingCode.other => true,
      WordReviewFindingCode.contextMismatch => finding.questionIndex == null,
      WordReviewFindingCode.questionCoverage ||
      WordReviewFindingCode.answerMismatch => false,
    };
  }

  static bool _isQuestionFinding(WordReviewFinding finding) {
    return switch (finding.code) {
      WordReviewFindingCode.questionCoverage ||
      WordReviewFindingCode.answerMismatch => true,
      WordReviewFindingCode.contextMismatch => finding.questionIndex != null,
      WordReviewFindingCode.meaningMismatch ||
      WordReviewFindingCode.formMismatch ||
      WordReviewFindingCode.other => false,
    };
  }

  static ExtractedWord _extractedWord(ChunkWordDraft word) {
    return ExtractedWord(
      headword: word.headword,
      senseHint: word.senseKey,
      formHint: word.forms.map((form) => form.text).join(', '),
    );
  }

  static WordCoreDraft _coreFrom(ChunkWordDraft word) {
    return WordCoreDraft(
      headword: word.headword,
      reading: word.reading,
      partOfSpeech: word.partOfSpeech,
      definitions: word.definitions,
      examples: word.examples,
      senseKey: word.senseKey,
      baseForm: word.forms.firstWhere(
        (form) => form.key == 'base',
        orElse: () => word.forms.first,
      ),
      alternateForms: word.forms.where((form) => form.key != 'base').toList(),
    );
  }

  static String _findingSummary(List<WordReviewFinding> findings) {
    return jsonEncode(<Object?>[
      for (final finding in findings)
        <String, Object?>{
          'code': finding.code.name,
          if (finding.formKey != null) 'formKey': finding.formKey,
          if (finding.questionIndex != null)
            'questionIndex': finding.questionIndex,
        },
    ]);
  }

  static List<LearningValidationError> _repairErrors(
    List<WordReviewFinding> findings,
  ) {
    return <LearningValidationError>[
      for (var index = 0; index < findings.length; index++)
        LearningValidationError(
          path: 'review.findings[$index].${findings[index].code.name}',
          message: _findingMessage(findings[index].code),
        ),
    ];
  }

  static String _findingMessage(WordReviewFindingCode code) {
    return switch (code) {
      WordReviewFindingCode.meaningMismatch =>
        'Review reported a meaning mismatch.',
      WordReviewFindingCode.formMismatch => 'Review reported a form mismatch.',
      WordReviewFindingCode.questionCoverage =>
        'Review reported a question coverage issue.',
      WordReviewFindingCode.answerMismatch =>
        'Review reported an answer mismatch.',
      WordReviewFindingCode.contextMismatch =>
        'Review reported a context mismatch.',
      WordReviewFindingCode.other => 'Review reported an unclassified issue.',
    };
  }
}
