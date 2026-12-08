import '../data/learning_stats_repository.dart';
import 'learning_models.dart';
import 'word_history.dart';

enum LearningWordProgressStatus {
  newWord('新词'),
  learned('已学'),
  mastered('已掌握'),
  due('待复习');

  const LearningWordProgressStatus(this.label);

  final String label;
}

/// One local word, its rebuildable card projection, and its global mark.
class LearningWordProgressData {
  const LearningWordProgressData({
    required this.word,
    required this.card,
    this.mastered = false,
  });

  final CanonicalWord word;
  final LearningCard? card;

  /// Whether the word carries a global mastered mark from the study session
  /// or word detail screen.
  final bool mastered;

  LearningWordProgressStatus statusAt(DateTime now) {
    if (mastered) {
      return LearningWordProgressStatus.mastered;
    }
    final card = this.card;
    if (card == null || card.lastReview == null) {
      return LearningWordProgressStatus.newWord;
    }
    if (!card.due.isAfter(now)) {
      return LearningWordProgressStatus.due;
    }
    if (card.state == LearningCardState.review && card.scheduledDays >= 21) {
      return LearningWordProgressStatus.mastered;
    }
    return LearningWordProgressStatus.learned;
  }
}

/// Everything the local statistics screen needs, computed without the network.
class LearningStatsData {
  const LearningStatsData({
    required this.plan,
    required this.overview,
    required this.words,
    this.now,
  });

  final LearningPlan plan;
  final LearningOverview overview;
  final List<LearningWordProgressData> words;

  /// Pinned clock value for deterministic tests.
  final DateTime? now;
}

/// One local word, its card projection, and its review history.
class LearningWordDetailData {
  const LearningWordDetailData({
    required this.planId,
    required this.word,
    required this.card,
    required this.history,
    this.mastered = false,
  });

  final String planId;
  final CanonicalWord word;
  final LearningCard? card;

  /// Ratings and attempts for [word], merged newest first.
  final List<WordHistoryEntry> history;

  /// Whether the word carries a global mastered mark.
  final bool mastered;
}

/// The local-only numbers shown after a study day.
class LearningSettlementData {
  const LearningSettlementData({
    required this.completedCount,
    required this.totalCount,
    required this.newCount,
    required this.reviewCount,
    required this.nextReviewAt,
  });

  final int completedCount;
  final int totalCount;
  final int newCount;
  final int reviewCount;
  final DateTime? nextReviewAt;

  double get completion =>
      totalCount == 0 ? 0 : completedCount.clamp(0, totalCount) / totalCount;
}

/// Monthly learning activity used by the home card and records screen.
class LearningActivityData {
  const LearningActivityData({
    required this.plan,
    required this.month,
    required this.days,
    required this.activeDayCount,
    required this.newWordCount,
    required this.reviewEventCount,
  });

  final LearningPlan plan;

  /// Local first day of the represented month.
  final DateTime month;

  /// Only days with at least one activity, ordered by local date.
  final List<LearningDayActivity> days;

  final int activeDayCount;

  /// Unique newly learned words across the month.
  final int newWordCount;

  /// Valid review events across the month, excluding new-word completion events.
  final int reviewEventCount;
}

/// One local day with its new and reviewed words.
class LearningDayActivity {
  const LearningDayActivity({
    required this.localDate,
    required this.newWords,
    required this.reviewedWords,
  });

  final String localDate;
  final List<LearningActivityWord> newWords;
  final List<LearningActivityWord> reviewedWords;

  bool get hasActivity => newWords.isNotEmpty || reviewedWords.isNotEmpty;

  int get uniqueWordCount => {
    ...newWords.map((word) => word.wordKey),
    ...reviewedWords.map((word) => word.wordKey),
  }.length;
}

/// One word in a daily activity group.
class LearningActivityWord {
  const LearningActivityWord({
    required this.wordKey,
    required this.word,
    this.reviewCount = 1,
  });

  final String wordKey;

  /// Null when the historical canonical word no longer exists.
  final CanonicalWord? word;

  /// Number of valid review events for this word on the represented day.
  final int reviewCount;
}
