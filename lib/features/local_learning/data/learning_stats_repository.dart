import 'package:drift/drift.dart';

import '../../../core/async/watch_latest_snapshot.dart';
import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import 'learning_library_repository.dart';

/// Progress counters for one plan, limited to its current filter scope.
class LearningOverview {
  const LearningOverview({
    required this.totalCount,
    required this.learnedCount,
    required this.masteredCount,
    required this.dueCount,
    required this.completedDayCount,
  });

  /// Canonical words currently matched by the plan filter.
  final int totalCount;

  /// In-scope words whose card has been reviewed at least once.
  final int learnedCount;

  /// In-scope cards in review with at least 21 scheduled days.
  final int masteredCount;

  /// In-scope cards whose due date is not in the future.
  final int dueCount;

  /// Local dates whose in-scope queue items are all done.
  final int completedDayCount;

  /// Fraction of the current scope that has been learned, between 0 and 1.
  double get completion => totalCount == 0 ? 0 : learnedCount / totalCount;

  /// Whether every word in the current scope has been learned.
  bool get isFinished => totalCount > 0 && learnedCount >= totalCount;
}

/// Local learning statistics.
///
/// Every number is derived from canonical words, card projections, immutable
/// review events and the single plan filter. Out-of-scope cards and daily rows
/// remain stored for history but never contribute to these counters.
class LearningStatsRepository {
  static const Set<String> _overviewWatchTables = <String>{
    'learning_packs',
    'learning_plan_materials',
    'canonical_words',
    'canonical_word_sources',
    'learning_cards',
    'mastered_words',
    'daily_items',
  };

  LearningStatsRepository(
    AppDatabase database, {
    LearningClock? clock,
    LearningLibraryRepository? library,
  }) : _database = database,
       _clock = clock ?? const SystemLearningClock();

  final AppDatabase _database;
  final LearningClock _clock;

  /// Counters for the words currently matched by [plan], including globally
  /// mastered words so a freshly mastered word moves into the mastered count.
  Future<LearningOverview> overviewForPlan(LearningPlan plan) async {
    final now = Variable<DateTime>(_clock.nowUtc());
    final row = await _database
        .customSelect(
          """
WITH plan_scope AS (
  SELECT DISTINCT cw.key AS canonical_word_key
  FROM learning_plan_materials lpm
  JOIN learning_packs lp ON lp.id = lpm.pack_id
  JOIN canonical_word_sources cws ON cws.pack_id = lpm.pack_id
  JOIN canonical_words cw ON cw.key = cws.canonical_word_key
  WHERE lpm.plan_id = ?
    AND cw.language_code = ?
    AND lp.language_code = ?
),
completed_days AS (
  SELECT di.local_date
  FROM daily_items di
  WHERE di.plan_id = ?
    AND di.canonical_word_key IN (
      SELECT canonical_word_key FROM plan_scope
    )
  GROUP BY di.local_date
  HAVING SUM(CASE WHEN di.status = 'done' THEN 0 ELSE 1 END) = 0
)
SELECT
  COUNT(*) AS total_count,
  COALESCE(SUM(
    CASE
      WHEN lc.last_review IS NOT NULL OR mw.canonical_word_key IS NOT NULL
      THEN 1
      ELSE 0
    END
  ), 0) AS learned_count,
  COALESCE(SUM(
    CASE
      WHEN mw.canonical_word_key IS NOT NULL
        OR (
          lc.card_id IS NOT NULL
          AND lc.state = 'review'
          AND lc.scheduled_days >= $_masteredScheduledDays
        )
      THEN 1
      ELSE 0
    END
  ), 0) AS mastered_count,
  COALESCE(SUM(
    CASE
      WHEN lc.last_review IS NOT NULL
        AND mw.canonical_word_key IS NULL
        AND lc.due_date <= ?
      THEN 1
      ELSE 0
    END
  ), 0) AS due_count,
  (SELECT COUNT(*) FROM completed_days) AS completed_day_count
FROM plan_scope ps
LEFT JOIN learning_cards lc
  ON lc.plan_id = ? AND lc.canonical_word_key = ps.canonical_word_key
LEFT JOIN mastered_words mw
  ON mw.canonical_word_key = ps.canonical_word_key
""",
          variables: [
            Variable<String>(plan.id),
            Variable<String>(normalizeLanguageCode(plan.languageCode)),
            Variable<String>(normalizeLanguageCode(plan.languageCode)),
            Variable<String>(plan.id),
            now,
            Variable<String>(plan.id),
          ],
          readsFrom: {
            _database.learningPacks,
            _database.learningPlanMaterials,
            _database.canonicalWords,
            _database.canonicalWordSources,
            _database.learningCards,
            _database.masteredWords,
            _database.dailyItems,
          },
        )
        .getSingle();
    int read(String column) => row.read<int>(column);
    return LearningOverview(
      totalCount: read('total_count'),
      learnedCount: read('learned_count'),
      masteredCount: read('mastered_count'),
      dueCount: read('due_count'),
      completedDayCount: read('completed_day_count'),
    );
  }

  /// Watches the same SQL overview whenever one of its source tables changes.
  Stream<LearningOverview> watchOverview(LearningPlan plan) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_overviewWatchTables),
      load: () => overviewForPlan(plan),
    );
  }

  /// Review events of one plan, newest first.
  ///
  /// Hidden out-of-scope history remains available to detail/history screens;
  /// aggregate counters use [overviewForPlan] instead.
  Future<List<ReviewEvent>> recentReviewEvents(
    String planId, {
    int limit = 100,
  }) async {
    final rows =
        await (_database.select(_database.reviewEvents)
              ..where((row) => row.planId.equals(planId))
              ..orderBy([
                (row) => OrderingTerm.desc(row.reviewedAt),
                (row) => OrderingTerm.desc(row.id),
              ])
              ..limit(limit))
            .get();
    return rows.map(_toEvent).toList(growable: false);
  }

  ReviewEvent _toEvent(ReviewEventRow row) {
    return ReviewEvent(
      id: row.id,
      planId: row.planId,
      wordId: row.canonicalWordKey,
      rating: LearningRating.fromWire(row.rating),
      reviewedAt: row.reviewedAt.toUtc(),
      algorithmVersion: row.algorithmVersion,
      elapsedDays: row.elapsedDays,
      scheduledDays: row.scheduledDays,
      stability: row.stability,
      difficulty: row.difficulty,
      cardPhase: LearningCardState.fromWire(row.cardPhase),
      learningStepIndex: row.learningStepIndex,
      reps: row.reps,
      lapses: row.lapses,
      totalReviews: row.totalReviews,
    );
  }
}

/// Scheduled days at which a review-phase card counts as mastered.
const int _masteredScheduledDays = 21;
