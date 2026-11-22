import 'learning_models.dart';

/// The outcome of grading one answer.
class GradeResult {
  const GradeResult({
    required this.correct,
    required this.userAnswer,
    required this.referenceAnswer,
  });

  final bool correct;
  final String userAnswer;
  final String referenceAnswer;
}

/// Normalizes a text answer for comparison.
///
/// Trims and collapses runs of whitespace, and lowercases only when
/// [caseSensitive] is false. Punctuation is preserved.
String normalizeTextAnswer(String value, {required bool caseSensitive}) {
  final collapsed = value.trim().replaceAll(RegExp(r'\s+'), ' ');
  return caseSensitive ? collapsed : collapsed.toLowerCase();
}

/// Normalizes text for answer grading.
///
/// Punctuation is ignored for all text answers; runs of punctuation become a
/// single separator. Letter case is ignored unless the content explicitly
/// marks the question as case-sensitive.
String _gradingText(String value, {required bool caseSensitive}) {
  final withoutPunctuation = normalizeTextAnswer(
    value,
    caseSensitive: true,
  ).replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
  final normalized = withoutPunctuation;
  return caseSensitive ? normalized : normalized.toLowerCase();
}

/// Grades an answer against the accepted answers of [question].
///
/// For text questions ([LearningQuestionType.fillBlank],
/// [LearningQuestionType.dictation]),
/// [answerText] is compared against every accepted answer. For
/// [LearningQuestionType.choice], [optionIndex] selects the option text that
/// is compared against the single accepted answer. Unsupported or missing
/// inputs grade as incorrect.
GradeResult gradeAnswer(
  LearningQuestion question, {
  String? answerText,
  int? optionIndex,
}) {
  final answers = question.answers;
  if (answers.isEmpty) {
    return GradeResult(
      correct: false,
      userAnswer: answerText ?? '',
      referenceAnswer: '',
    );
  }

  switch (question.type) {
    case LearningQuestionType.choice:
      final index = optionIndex;
      if (index == null || index < 0 || index >= question.options.length) {
        return GradeResult(
          correct: false,
          userAnswer: '',
          referenceAnswer: answers.first,
        );
      }
      final userAnswer = question.options[index];
      final referenceAnswer = answers.first;
      final correct =
          normalizeTextAnswer(
            userAnswer,
            caseSensitive: question.caseSensitive,
          ) ==
          normalizeTextAnswer(
            referenceAnswer,
            caseSensitive: question.caseSensitive,
          );
      return GradeResult(
        correct: correct,
        userAnswer: userAnswer,
        referenceAnswer: referenceAnswer,
      );

    case LearningQuestionType.fillBlank:
    case LearningQuestionType.dictation:
      final userAnswer = answerText ?? '';
      final normalizedUserAnswer = _gradingText(
        userAnswer,
        caseSensitive: question.caseSensitive,
      );
      for (final acceptedAnswer in answers) {
        if (_gradingText(
              acceptedAnswer,
              caseSensitive: question.caseSensitive,
            ) ==
            normalizedUserAnswer) {
          return GradeResult(
            correct: true,
            userAnswer: normalizeTextAnswer(userAnswer, caseSensitive: true),
            referenceAnswer: acceptedAnswer,
          );
        }
      }
      return GradeResult(
        correct: false,
        userAnswer: normalizeTextAnswer(userAnswer, caseSensitive: true),
        referenceAnswer: answers.first,
      );
  }
}
