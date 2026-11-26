import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';

/// [QuestionGap.formKey] value used for the word-wide general question gap.
///
/// A general question has no form key in the content contract, so the empty
/// string is the only form-key-shaped sentinel that cannot collide with a
/// valid form key.
const String generalQuestionGapKey = '';

const int _minimumPlayableQuestionsPerForm = 2;
const int _minimumPlayableGeneralQuestions = 1;

/// One locally computed shortfall of playable questions.
class QuestionGap {
  const QuestionGap({
    required this.formKey,
    required this.missingCount,
    required this.presentCount,
  });

  /// Form key needing more questions, or [generalQuestionGapKey].
  final String formKey;

  /// Number of additional playable questions still needed.
  final int missingCount;

  /// Number of distinct playable questions already present.
  final int presentCount;

  /// Whether this gap needs word-wide general questions rather than a
  /// form-bound question-batch repair.
  bool get isGeneralGap => formKey == generalQuestionGapKey;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is QuestionGap &&
          other.formKey == formKey &&
          other.missingCount == missingCount &&
          other.presentCount == presentCount;

  @override
  int get hashCode => Object.hash(formKey, missingCount, presentCount);

  @override
  String toString() =>
      'QuestionGap($formKey, present=$presentCount, missing=$missingCount)';
}

/// Indexes of the first repeated canonical signature for one form.
class QuestionDuplicateLocation {
  const QuestionDuplicateLocation({
    required this.duplicateIndex,
    required this.firstIndex,
  });

  final int duplicateIndex;
  final int firstIndex;
}

/// Coverage facts shared by local assembly and strict chunk validation.
class QuestionCoverage {
  const QuestionCoverage({
    required this.gaps,
    required this.hasPlayableGeneralQuestion,
    required this.generalPresentCount,
    required this.firstDuplicateByFormKey,
  });

  final List<QuestionGap> gaps;
  final bool hasPlayableGeneralQuestion;
  final int generalPresentCount;
  final Map<String, QuestionDuplicateLocation> firstDuplicateByFormKey;

  QuestionGap? gapFor(String formKey) {
    for (final gap in gaps) {
      if (gap.formKey == formKey) {
        return gap;
      }
    }
    return null;
  }

  QuestionDuplicateLocation? duplicateFor(String formKey) =>
      firstDuplicateByFormKey[formKey];
}

/// Whether [question] can be played by the study flow.
///
/// This mirrors the canonical playability rule: dictation questions bound to
/// a non-base form are excluded from both study and coverage counts.
bool isPlayableQuestion(ChunkQuestionDraft question) =>
    !isExcludedStudyQuestionType(question.type, formKey: question.formKey);

/// Computes coverage without rejecting or modifying any question.
QuestionCoverage inspectQuestionCoverage({
  required List<LearningForm> forms,
  required List<ChunkQuestionDraft> questions,
}) {
  final generalSignatures = <String>{};
  for (final question in questions) {
    if (question.formKey == null && isPlayableQuestion(question)) {
      generalSignatures.add(_canonicalSignature(question));
    }
  }

  final gaps = <QuestionGap>[];
  final firstDuplicateByFormKey = <String, QuestionDuplicateLocation>{};
  for (final form in forms) {
    final signatures = <String>{};
    final firstIndexBySignature = <String, int>{};
    QuestionDuplicateLocation? duplicate;

    for (var index = 0; index < questions.length; index++) {
      final question = questions[index];
      if (question.formKey != form.key || !isPlayableQuestion(question)) {
        continue;
      }
      final signature = _canonicalSignature(question);
      final firstIndex = firstIndexBySignature[signature];
      if (firstIndex == null) {
        firstIndexBySignature[signature] = index;
      } else {
        duplicate ??= QuestionDuplicateLocation(
          duplicateIndex: index,
          firstIndex: firstIndex,
        );
      }
      signatures.add(signature);
    }

    if (duplicate != null) {
      firstDuplicateByFormKey[form.key] = duplicate;
    }
    final presentCount = signatures.length;
    final missingCount = _minimumPlayableQuestionsPerForm - presentCount;
    if (missingCount > 0) {
      gaps.add(
        QuestionGap(
          formKey: form.key,
          presentCount: presentCount,
          missingCount: missingCount,
        ),
      );
    }
  }

  if (generalSignatures.length < _minimumPlayableGeneralQuestions) {
    gaps.add(
      const QuestionGap(
        formKey: generalQuestionGapKey,
        presentCount: 0,
        missingCount: _minimumPlayableGeneralQuestions,
      ),
    );
  }

  return QuestionCoverage(
    gaps: List<QuestionGap>.unmodifiable(gaps),
    hasPlayableGeneralQuestion:
        generalSignatures.length >= _minimumPlayableGeneralQuestions,
    generalPresentCount: generalSignatures.length,
    firstDuplicateByFormKey:
        Map<String, QuestionDuplicateLocation>.unmodifiable(
          firstDuplicateByFormKey,
        ),
  );
}

/// Returns the locally computable shortfalls in playable question coverage.
List<QuestionGap> questionGaps({
  required List<LearningForm> forms,
  required List<ChunkQuestionDraft> questions,
}) => inspectQuestionCoverage(forms: forms, questions: questions).gaps;

/// Drops later questions that share an earlier canonical question signature.
///
/// First-seen order is preserved; explanations and IDs do not affect identity.
List<ChunkQuestionDraft> deduplicateQuestions(
  List<ChunkQuestionDraft> questions,
) {
  final seen = <String>{};
  final result = <ChunkQuestionDraft>[];
  for (final question in questions) {
    if (seen.add(_canonicalSignature(question))) {
      result.add(question);
    }
  }
  return List<ChunkQuestionDraft>.unmodifiable(result);
}

String _canonicalSignature(ChunkQuestionDraft question) => canonicalQuestionKey(
  LearningQuestion(
    id: '',
    type: question.type,
    stem: question.stem,
    answers: question.answers,
    options: question.options,
    explanation: question.explanation,
    caseSensitive: question.caseSensitive,
    formKey: question.formKey,
  ),
);
