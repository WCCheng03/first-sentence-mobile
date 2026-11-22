import 'dart:math';

import 'canonical_words.dart';
import 'learning_models.dart';

/// A dictation question plus one additional question for a review round.
class ReviewQuestionPair {
  const ReviewQuestionPair({required this.dictation, required this.other});

  final LearningQuestion dictation;
  final LearningQuestion other;
}

/// Picks study questions for the two-phase daily learning session.
///
/// The scheduler is pure Dart: it never touches storage and only consumes the
/// study projection of a [CanonicalWord] (see [filterStudyQuestions]). Content
/// that lacks a required question type degrades gracefully instead of getting
/// the session stuck. Inject a seeded [Random] for repeatable tests.
class DailyLearningScheduler {
  DailyLearningScheduler({Random? random}) : _random = random ?? Random();

  final Random _random;

  /// First dictation shown right after a new word card is dismissed.
  ///
  /// Only base-form dictation participates. Falls back to any available
  /// question when the word has no base-form dictation.
  LearningQuestion pickInitialCheck(CanonicalWord word) {
    final questions = _studyQuestions(word);
    final dictations = _baseDictations(questions);
    return _pick(dictations.isNotEmpty ? dictations : questions);
  }

  /// Practice question inserted before moving to the next new word.
  ///
  /// Prefers base-form dictation and choice questions; other types are only
  /// used when neither is available.
  LearningQuestion pickLearningPractice(CanonicalWord word) {
    final questions = _studyQuestions(word);
    final candidates = [
      ..._baseDictations(questions),
      ..._ofType(questions, LearningQuestionType.choice),
    ];
    return _pick(candidates.isNotEmpty ? candidates : questions);
  }

  /// The fixed two-question set for one review item: dictation + other.
  ///
  /// Only base-form dictation fills the dictation slot, then falls back to any
  /// question without dictation content.
  /// When the word has no non-dictation question, the other slot reuses a
  /// dictation (or any) question instead of deadlocking.
  ReviewQuestionPair pickReviewQuestions(CanonicalWord word) {
    final questions = _studyQuestions(word);
    final dictations = _baseDictations(questions);
    final others = questions
        .where((question) => question.type != LearningQuestionType.dictation)
        .toList(growable: false);
    return ReviewQuestionPair(
      dictation: _pick(dictations.isNotEmpty ? dictations : questions),
      other: _pick(others.isNotEmpty ? others : questions),
    );
  }

  /// Returns a shuffled copy of [values]; the input list is not modified.
  ///
  /// Throws [StateError] for empty input because callers always shuffle a
  /// non-empty candidate queue.
  List<T> shuffled<T>(List<T> values) {
    if (values.isEmpty) {
      throw StateError('Cannot shuffle an empty list.');
    }
    return List<T>.of(values)..shuffle(_random);
  }

  List<LearningQuestion> _studyQuestions(CanonicalWord word) {
    final questions = filterStudyQuestions(word).questions;
    if (questions.isEmpty) {
      throw StateError('Word ${word.key} has no study questions.');
    }
    return questions;
  }

  List<LearningQuestion> _ofType(
    List<LearningQuestion> questions,
    LearningQuestionType type,
  ) {
    return questions.where((question) => question.type == type).toList();
  }

  List<LearningQuestion> _baseDictations(List<LearningQuestion> questions) {
    final result = <LearningQuestion>[];
    for (final question in questions) {
      if (isBaseFormDictationQuestion(question)) {
        result.add(question);
      }
    }
    return result;
  }

  LearningQuestion _pick(List<LearningQuestion> candidates) {
    return candidates[_random.nextInt(candidates.length)];
  }
}
