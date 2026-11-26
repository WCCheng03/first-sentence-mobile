import 'dart:convert';

import 'package:dio/dio.dart';

import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../data/learning_material_generator.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/word_component_repair.dart';
import '../domain/word_draft_assembler.dart';
import '../domain/word_extraction_models.dart';
import '../domain/word_generation_contracts.dart';

/// Result of one explicit user-triggered word re-review.
class WordReReviewOutcome {
  WordReReviewOutcome({
    required this.word,
    required this.verdict,
    required List<WordReviewFinding> findings,
    required this.reviewUnavailable,
  }) : findings = List<WordReviewFinding>.unmodifiable(findings);

  /// Corrected word, or the exact input word when no safe correction landed.
  final ChunkWordDraft word;

  /// Verdict from the issue-only review that triggered this outcome.
  final WordReviewVerdict verdict;

  /// Bounded issue summaries from the triggering review.
  final List<WordReviewFinding> findings;

  /// True when a review response was absent or invalid at the format level.
  final bool reviewUnavailable;
}

/// Runs manual re-review through the decomposed word pipeline.
///
/// Provider availability failures propagate to the caller so the controller
/// can surface its existing safe failure path. Format failures never replace
/// the reviewed word; they are reported through [WordReReviewOutcome].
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

    final coreFindings = <WordReviewFinding>[];
    final questionFindings = <WordReviewFinding>[];
    for (final finding in review.findings) {
      if (_isCoreFinding(finding)) {
        coreFindings.add(finding);
      } else {
        questionFindings.add(finding);
      }
    }

    final originalCore = _coreFrom(word);
    var core = originalCore;
    if (coreFindings.isNotEmpty) {
      try {
        core = await generator.generateWordCore(
          chunk: chunk,
          word: _extractedWord(word),
          cancelToken: cancelToken,
          onCall: onCall,
          repair: WordComponentRepair(
            component: WordGenerationComponent.core,
            invalidRawText: _findingSummary(coreFindings),
            errors: _repairErrors(coreFindings),
          ),
        );
      } on LearningGenerationException catch (error) {
        if (_isFormatFailure(error)) {
          return _unavailable(
            word,
            verdict: review.verdict,
            findings: review.findings,
          );
        }
        rethrow;
      }
    }

    final coreChanged = !_sameCoreIdentity(originalCore, core);
    var questions = word.questions;
    if (coreChanged || questionFindings.isNotEmpty) {
      final fullBatch =
          coreChanged || _requiresFullQuestionBatch(questionFindings, word);
      final targetFormKeys = fullBatch
          ? const <String>{}
          : _targetFormKeys(questionFindings, word);
      final existingQuestions = fullBatch
          ? const <ChunkQuestionDraft>[]
          : word.questions;
      final QuestionBatchDecodeResult batch;
      try {
        batch = await generator.generateQuestions(
          chunk: chunk,
          core: core,
          targetFormKeys: targetFormKeys,
          existingQuestions: existingQuestions,
          cancelToken: cancelToken,
          onCall: onCall,
          repair: questionFindings.isEmpty
              ? null
              : WordComponentRepair(
                  component: WordGenerationComponent.questions,
                  invalidRawText: _findingSummary(questionFindings),
                  errors: _repairErrors(questionFindings),
                  targetFormKeys: targetFormKeys,
                ),
        );
      } on LearningGenerationException catch (error) {
        if (_isFormatFailure(error)) {
          return _unavailable(
            word,
            verdict: review.verdict,
            findings: review.findings,
          );
        }
        rethrow;
      }
      questions = deduplicateQuestions([
        ...existingQuestions,
        ...batch.questions,
      ]);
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
      );
    }

    try {
      // The verification review is advisory: a second fixable verdict does
      // not start another repair cycle, and format failures cannot undo a
      // locally valid correction.
      await generator.reviewAssembledWord(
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
        );
      }
      rethrow;
    }

    return WordReReviewOutcome(
      word: corrected,
      verdict: review.verdict,
      findings: review.findings,
      reviewUnavailable: false,
    );
  }

  static bool _isFormatFailure(LearningGenerationException error) {
    return error.kind == LearningGenerationFailureKind.invalidJson ||
        error.kind == LearningGenerationFailureKind.schemaInvalid;
  }

  static WordReReviewOutcome _unavailable(
    ChunkWordDraft word, {
    WordReviewVerdict verdict = WordReviewVerdict.ok,
    List<WordReviewFinding> findings = const [],
  }) {
    return WordReReviewOutcome(
      word: word,
      verdict: verdict,
      findings: findings,
      reviewUnavailable: true,
    );
  }

  static bool _isCoreFinding(WordReviewFinding finding) {
    return switch (finding.code) {
      WordReviewFindingCode.meaningMismatch ||
      WordReviewFindingCode.formMismatch ||
      WordReviewFindingCode.contextMismatch ||
      WordReviewFindingCode.other => true,
      WordReviewFindingCode.questionCoverage ||
      WordReviewFindingCode.answerMismatch => false,
    };
  }

  static bool _requiresFullQuestionBatch(
    List<WordReviewFinding> findings,
    ChunkWordDraft word,
  ) {
    for (final finding in findings) {
      if (finding.formKey != null) {
        continue;
      }
      if (finding.code == WordReviewFindingCode.questionCoverage) {
        return true;
      }
      if (finding.code == WordReviewFindingCode.answerMismatch &&
          (finding.questionIndex == null ||
              finding.questionIndex! >= word.questions.length)) {
        return true;
      }
    }
    return false;
  }

  static Set<String> _targetFormKeys(
    List<WordReviewFinding> findings,
    ChunkWordDraft word,
  ) {
    final forms = word.forms.map((form) => form.key).toSet();
    final keys = <String>{};
    for (final finding in findings) {
      final formKey = finding.formKey;
      if (formKey != null && forms.contains(formKey)) {
        keys.add(formKey);
      }
      if (finding.code == WordReviewFindingCode.questionCoverage &&
          formKey == null) {
        for (final gap in questionGaps(
          forms: word.forms,
          questions: word.questions,
        )) {
          if (!gap.isGeneralGap) {
            keys.add(gap.formKey);
          }
        }
      }
    }
    return keys;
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

  static bool _sameCoreIdentity(WordCoreDraft left, WordCoreDraft right) {
    if (left.headword != right.headword || left.senseKey != right.senseKey) {
      return false;
    }
    List<LearningForm> forms(WordCoreDraft core) => [
      core.baseForm,
      ...core.alternateForms,
    ];
    final leftForms = forms(left);
    final rightForms = forms(right);
    if (leftForms.length != rightForms.length) {
      return false;
    }
    for (var index = 0; index < leftForms.length; index++) {
      if (leftForms[index].key != rightForms[index].key ||
          leftForms[index].text != rightForms[index].text) {
        return false;
      }
    }
    return true;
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
