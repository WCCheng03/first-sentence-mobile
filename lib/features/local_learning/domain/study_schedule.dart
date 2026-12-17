import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'learning_models.dart';

/// Scheduler used by events written before the daily FSRS configuration.
const String fsrsAlgorithmVersion = 'fsrs-2.0.1';

/// Daily sessions already handle short-term practice before recording a rating.
const String dailyFsrsAlgorithmVersion = 'fsrs-2.0.1-daily';

const supportedFsrsAlgorithmVersions = {
  fsrsAlgorithmVersion,
  dailyFsrsAlgorithmVersion,
};

/// Business identity of one card: `<planId>/<wordId>`.
String cardKeyFor(String planId, String wordId) => '$planId/$wordId';

/// Stable integer card id derived from the business card key.
///
/// The FSRS package identifies cards by an `int`, while the database keeps the
/// human-readable [cardKeyFor] as the business identity. Deriving the integer
/// from the first eight SHA-256 bytes of that key, masked to 63 bits, keeps the
/// mapping stable across imports, restores and replays, and stays clear of the
/// sign bit so it is always a valid non-negative Dart integer.
int stableCardId(String planId, String wordId) {
  final digest = sha256.convert(utf8.encode(cardKeyFor(planId, wordId)));
  var value = 0;
  for (var index = 0; index < 8; index++) {
    value = (value << 8) | digest.bytes[index];
  }
  return value & 0x7FFFFFFFFFFFFFFF;
}

/// One frozen study queue for a device-local date.
class StudyDay {
  const StudyDay({
    required this.planId,
    required this.localDate,
    required this.newItems,
    required this.reviewItems,
  });

  final String planId;

  /// Device-local study date in `yyyy-MM-dd` form.
  final String localDate;
  final List<DailyStudyItemView> newItems;
  final List<DailyStudyItemView> reviewItems;

  List<DailyStudyItemView> get items => [...newItems, ...reviewItems];

  int get pendingReviewCount => reviewItems
      .where((view) => view.item.status == DailyItemStatus.pending)
      .length;

  int get completedCount =>
      items.where((item) => item.item.status == DailyItemStatus.done).length;

  bool get isComplete => items.isNotEmpty && completedCount == items.length;
}

/// One item of a day's queue together with the content it points at.
class DailyStudyItemView {
  const DailyStudyItemView({
    required this.item,
    required this.word,
    required this.card,
  });

  final DailyItem item;
  final CanonicalWord word;

  /// Canonical identity stored in the frozen daily item.
  String get wordKey => item.wordId;

  /// Current card projection for [word] in this plan.
  final LearningCard card;
}

/// Result of writing one rating.
class RatingWriteResult {
  const RatingWriteResult({required this.event, required this.card});

  /// The immutable event that was appended.
  final ReviewEvent event;

  /// Card projection after applying the event.
  final LearningCard card;
}

/// Result of writing one answer attempt.
class AnswerWriteResult {
  const AnswerWriteResult({
    required this.attemptId,
    required this.correct,
    required this.userAnswer,
    required this.referenceAnswer,
    required this.questionPassed,
    required this.item,
    this.selectedOptionIndex,
    this.wrongOptionDefinition,
  });

  final String attemptId;
  final bool correct;

  /// Normalized answer the user gave.
  final String userAnswer;

  /// Accepted answer to show the user.
  final String referenceAnswer;

  /// True when this submission passed the question.
  final bool questionPassed;

  /// Complete daily item after the answer transaction committed.
  final DailyItem item;

  /// Canonical index of the submitted choice option, or null for text answers.
  final int? selectedOptionIndex;

  /// The selected distractor's dictionary meaning, when available.
  final String? wrongOptionDefinition;

  /// True when the daily item is done after this submission.
  bool get wordComplete => item.status == DailyItemStatus.done;
}

/// Stable pseudo-random rank of one word inside one plan's learning deck.
///
/// The whole word list of a plan is shuffled once into a fixed random order
/// seeded by the plan id; every day consumes the next unlearned words from
/// that same order instead of drawing again. Uses FNV-1a over the UTF-16 code
/// units because Dart's [String.hashCode] is not guaranteed stable across
/// runs.
int planDeckRank(String planId, String wordKey) {
  var hash = 0xcbf29ce484222325;
  for (final unit in '$planId|$wordKey'.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
  }
  return hash;
}
