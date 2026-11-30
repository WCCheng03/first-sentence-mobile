import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';
import 'learning_generation_errors.dart';
import 'word_component_repair.dart';
import 'word_generation_contracts.dart';

/// Which step of one component's bounded recovery ladder produced a result.
enum WordComponentAttemptKind { initial, repair, freshRetry }

/// Outcome of one generator call in a component recovery ladder.
class WordComponentCallResult<T> {
  const WordComponentCallResult({
    this.value,
    this.failure,
    required this.result,
  });

  final T? value;
  final LearningGenerationException? failure;
  final StructuredLlmResult result;
}

/// Accepted component result and the ladder step that produced it.
class WordComponentRecovery<T> {
  const WordComponentRecovery(this.value, this.kind);

  final T? value;
  final WordComponentAttemptKind kind;
}

/// Runs initial -> targeted repair -> clean regeneration for one component.
///
/// The ladder owns only the attempt budget and repair context lifecycle.
/// Callers own persistence, metric wiring and provider-failure escalation.
/// Truncated initial output skips the targeted repair because replaying the
/// same oversized request cannot produce a shorter response.
Future<WordComponentRecovery<T>> recoverWordComponent<T>({
  required WordComponentRepair? initialRepair,
  required int resumeCount,
  required int maxResumeRepairAttempts,
  required WordGenerationComponent component,
  required Set<String> repairTargetKeys,
  required Future<void> Function(WordComponentRepair? repair, int resumeCount)
  persistRepair,
  required Future<WordComponentCallResult<T>> Function(
    WordComponentRepair? repair,
    WordComponentAttemptKind kind,
  )
  call,
  void Function(List<LearningValidationError> issues)? onFormatFailure,
  bool allowTargetedRepair = true,
  bool allowFreshRetry = true,
  bool Function(LearningGenerationException error)? isFormatFailure,
}) async {
  final formatFailure = isFormatFailure ?? _isFormatFailure;
  var repair = initialRepair;
  var repairUsed = repair != null;
  var freshUsed = false;
  var kind = repairUsed
      ? WordComponentAttemptKind.repair
      : WordComponentAttemptKind.initial;
  var resume = resumeCount;

  if (repair == null) {
    if (resume != 0) {
      await persistRepair(null, 0);
      resume = 0;
    }
  } else if (resume > 0 && resume >= maxResumeRepairAttempts) {
    await persistRepair(null, 0);
    repair = null;
    freshUsed = true;
    kind = WordComponentAttemptKind.freshRetry;
  } else {
    resume++;
    await persistRepair(repair, resume);
  }

  while (true) {
    final attempt = await call(repair, kind);
    final failure = attempt.failure;
    if (failure == null) {
      if (repair != null) {
        await persistRepair(null, 0);
      }
      return WordComponentRecovery(attempt.value, kind);
    }
    if (!formatFailure(failure)) {
      throw failure;
    }
    onFormatFailure?.call(failure.issues);
    if (repair != null) {
      await persistRepair(null, 0);
      repair = null;
      if (freshUsed || !allowFreshRetry) {
        return const WordComponentRecovery(
          null,
          WordComponentAttemptKind.initial,
        );
      }
      freshUsed = true;
      kind = WordComponentAttemptKind.freshRetry;
      continue;
    }
    if (!repairUsed &&
        allowTargetedRepair &&
        attempt.result.finishReason != StructuredLlmFinishReason.length) {
      repairUsed = true;
      repair = WordComponentRepair(
        component: component,
        invalidRawText: attempt.result.rawText,
        invalidValue: attempt.result.value,
        errors: failure.issues,
        targetFormKeys: Set<String>.of(repairTargetKeys),
      );
      await persistRepair(repair, 0);
      kind = WordComponentAttemptKind.repair;
      continue;
    }
    if (freshUsed || !allowFreshRetry) {
      return const WordComponentRecovery(
        null,
        WordComponentAttemptKind.initial,
      );
    }
    repairUsed = true;
    freshUsed = true;
    kind = WordComponentAttemptKind.freshRetry;
  }
}

bool _isFormatFailure(LearningGenerationException error) {
  return error.kind == LearningGenerationFailureKind.invalidJson ||
      error.kind == LearningGenerationFailureKind.schemaInvalid;
}

/// Decides which components one explicit review-correction cycle may touch.
class WordReviewCorrectionPlan {
  const WordReviewCorrectionPlan._({
    required this.regenerateCore,
    required this.regenerateQuestions,
    required this.fullQuestionBatch,
    required this.targetFormKeys,
    required this.existingQuestions,
  });

  factory WordReviewCorrectionPlan.none() => const WordReviewCorrectionPlan._(
    regenerateCore: false,
    regenerateQuestions: false,
    fullQuestionBatch: false,
    targetFormKeys: <String>{},
    existingQuestions: <ChunkQuestionDraft>[],
  );

  factory WordReviewCorrectionPlan.fullBatch() =>
      const WordReviewCorrectionPlan._(
        regenerateCore: false,
        regenerateQuestions: true,
        fullQuestionBatch: true,
        targetFormKeys: <String>{},
        existingQuestions: <ChunkQuestionDraft>[],
      );

  final bool regenerateCore;
  final bool regenerateQuestions;

  /// True when every question must be replaced instead of narrowed to keys.
  final bool fullQuestionBatch;
  final Set<String> targetFormKeys;
  final List<ChunkQuestionDraft> existingQuestions;
}

/// Maps bounded review findings to the smallest safe correction.
WordReviewCorrectionPlan planWordReviewCorrection(
  WordReviewResult review,
  ChunkWordDraft word,
) {
  final coreFindings = <WordReviewFinding>[];
  final questionFindings = <WordReviewFinding>[];
  for (final finding in review.findings) {
    if (_isCoreFinding(finding)) {
      coreFindings.add(finding);
    } else if (_isQuestionFinding(finding)) {
      questionFindings.add(finding);
    }
  }
  if (coreFindings.isNotEmpty) {
    // A core correction can change its identity, which invalidates all
    // existing questions. The caller narrows that after seeing the new core.
    return WordReviewCorrectionPlan._(
      regenerateCore: true,
      // A core-only finding leaves good questions alone. If the review also
      // named a question issue, replace the whole batch after correction.
      regenerateQuestions: questionFindings.isNotEmpty,
      fullQuestionBatch: true,
      targetFormKeys: <String>{},
      existingQuestions: <ChunkQuestionDraft>[],
    );
  }
  if (questionFindings.isEmpty) {
    return WordReviewCorrectionPlan.none();
  }

  final validFormKeys = word.forms.map((form) => form.key).toSet();
  final targetFormKeys = <String>{};
  final replacementIndexes = <int>{};
  for (final finding in questionFindings) {
    switch (finding.code) {
      case WordReviewFindingCode.questionCoverage:
        final formKey = finding.formKey;
        if (formKey == null || !validFormKeys.contains(formKey)) {
          return const WordReviewCorrectionPlan._(
            regenerateCore: false,
            regenerateQuestions: true,
            fullQuestionBatch: true,
            targetFormKeys: <String>{},
            existingQuestions: <ChunkQuestionDraft>[],
          );
        }
        targetFormKeys.add(formKey);
      case WordReviewFindingCode.answerMismatch ||
          WordReviewFindingCode.contextMismatch:
        final indexed = _indexedQuestionTarget(word, finding);
        if (indexed == null || !validFormKeys.contains(indexed.formKey)) {
          return const WordReviewCorrectionPlan._(
            regenerateCore: false,
            regenerateQuestions: true,
            fullQuestionBatch: true,
            targetFormKeys: <String>{},
            existingQuestions: <ChunkQuestionDraft>[],
          );
        }
        if (finding.formKey != null && finding.formKey != indexed.formKey) {
          return const WordReviewCorrectionPlan._(
            regenerateCore: false,
            regenerateQuestions: true,
            fullQuestionBatch: true,
            targetFormKeys: <String>{},
            existingQuestions: <ChunkQuestionDraft>[],
          );
        }
        replacementIndexes.add(indexed.index);
        targetFormKeys.add(indexed.formKey);
      case WordReviewFindingCode.meaningMismatch ||
          WordReviewFindingCode.formMismatch ||
          WordReviewFindingCode.other:
        return const WordReviewCorrectionPlan._(
          regenerateCore: false,
          regenerateQuestions: true,
          fullQuestionBatch: true,
          targetFormKeys: <String>{},
          existingQuestions: <ChunkQuestionDraft>[],
        );
    }
  }
  if (targetFormKeys.isEmpty) {
    return const WordReviewCorrectionPlan._(
      regenerateCore: false,
      regenerateQuestions: true,
      fullQuestionBatch: true,
      targetFormKeys: <String>{},
      existingQuestions: <ChunkQuestionDraft>[],
    );
  }
  return WordReviewCorrectionPlan._(
    regenerateCore: false,
    regenerateQuestions: true,
    fullQuestionBatch: false,
    targetFormKeys: Set<String>.unmodifiable(targetFormKeys),
    existingQuestions: List<ChunkQuestionDraft>.unmodifiable([
      for (var index = 0; index < word.questions.length; index++)
        if (!replacementIndexes.contains(index)) word.questions[index],
    ]),
  );
}

bool _isCoreFinding(WordReviewFinding finding) {
  return switch (finding.code) {
    WordReviewFindingCode.meaningMismatch ||
    WordReviewFindingCode.formMismatch ||
    WordReviewFindingCode.other => true,
    WordReviewFindingCode.contextMismatch => finding.questionIndex == null,
    WordReviewFindingCode.questionCoverage ||
    WordReviewFindingCode.answerMismatch => false,
  };
}

bool _isQuestionFinding(WordReviewFinding finding) {
  return switch (finding.code) {
    WordReviewFindingCode.questionCoverage ||
    WordReviewFindingCode.answerMismatch => true,
    WordReviewFindingCode.contextMismatch => finding.questionIndex != null,
    WordReviewFindingCode.meaningMismatch ||
    WordReviewFindingCode.formMismatch ||
    WordReviewFindingCode.other => false,
  };
}

({int index, String formKey})? _indexedQuestionTarget(
  ChunkWordDraft word,
  WordReviewFinding finding,
) {
  final index = finding.questionIndex;
  if (index == null || index < 0 || index >= word.questions.length) {
    return null;
  }
  final formKey = word.questions[index].formKey;
  if (formKey == null) {
    return null;
  }
  return (index: index, formKey: formKey);
}

/// True when two cores describe the same selected headword and word forms.
bool sameWordCoreIdentity(WordCoreDraft left, WordCoreDraft right) {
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
