import '../../../core/async/watch_latest_snapshot.dart';
import '../../../core/db/app_database.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import '../domain/learning_progress_models.dart';
import 'learning_library_repository.dart';
import 'learning_stats_repository.dart';
import 'mastered_word_store.dart';
import 'study_repository.dart';

const Set<String> _statsTables = <String>{
  'learning_plans',
  'learning_plan_materials',
  'learning_packs',
  'canonical_words',
  'canonical_questions',
  'canonical_word_sources',
  'source_words',
  'learning_cards',
  'mastered_words',
  'daily_items',
  'review_events',
  'attempts',
};

const Set<String> _wordDetailTables = <String>{
  'learning_plans',
  'learning_plan_materials',
  'learning_packs',
  'canonical_words',
  'canonical_questions',
  'canonical_word_sources',
  'source_words',
  'learning_cards',
  'mastered_words',
  'review_events',
  'attempts',
};

const Set<String> _settlementTables = <String>{
  'learning_plans',
  'daily_items',
  'learning_cards',
};

/// Scoped, latest-wins reads for statistics, word detail and settlement.
class LearningProgressQueries {
  LearningProgressQueries({
    required AppDatabase database,
    required LearningLibraryRepository library,
    required StudyRepository study,
    required LearningStatsRepository stats,
    required MasteredWordStore mastered,
    required LearningClock clock,
  }) : this._(database, library, study, stats, mastered, clock);

  LearningProgressQueries._(
    this._database,
    this._library,
    this._study,
    this._stats,
    this._mastered,
    this._clock,
  );

  final AppDatabase _database;
  final LearningLibraryRepository _library;
  final StudyRepository _study;
  final LearningStatsRepository _stats;
  final MasteredWordStore _mastered;
  final LearningClock _clock;

  Stream<LearningStatsData?> watchStats(LearningPlan plan) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_statsTables),
      load: () async {
        final results = await Future.wait([
          _stats.overviewForPlan(plan),
          _mastered.masteredWordKeys(),
          // The full filter scope is loaded only by statistics. Mastered words
          // remain present so their rows show the mastered status.
          _library.matchingWordsIncludingMastered(plan),
          _study.cardsForPlan(plan.id),
        ]);
        final overview = results[0] as LearningOverview;
        final masteredKeys = results[1] as Set<String>;
        final words = results[2] as List<CanonicalWord>;
        final cards = results[3] as List<LearningCard>;
        final cardsByWord = {for (final card in cards) card.wordId: card};
        return LearningStatsData(
          plan: plan,
          overview: overview,
          words: [
            for (final word in words)
              LearningWordProgressData(
                word: word,
                card: cardsByWord[word.key],
                mastered: masteredKeys.contains(word.key),
              ),
          ],
          now: _clock.nowUtc(),
        );
      },
    );
  }

  Stream<LearningWordDetailData?> watchWordDetail({
    required String planId,
    required String wordId,
  }) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_wordDetailTables),
      load: () async {
        final plan = await _library.currentPlan();
        if (plan == null || plan.id != planId) {
          return null;
        }
        // Membership is evaluated before loading the selected word so a
        // removed pack becomes a clean empty state rather than an error.
        if (!await _library.planContainsWord(plan, wordId)) {
          return null;
        }
        final matches = await _library.findCanonicalWordsByKeys([
          wordId,
        ], materialIds: plan.materialIds.toSet());
        if (matches.isEmpty) {
          return null;
        }
        final word = matches.first;
        final card = await _study.loadCard(planId, wordId);
        final history = await _study.historyForCanonicalWord(wordId);
        final mastered = await _mastered.isMastered(wordId);
        return LearningWordDetailData(
          planId: planId,
          word: word,
          card: card,
          history: history,
          mastered: mastered,
        );
      },
    );
  }

  Stream<LearningSettlementData?> watchSettlement({
    required LearningPlan plan,
    required String localDate,
  }) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_settlementTables),
      load: () async {
        // Settlement is a pure read of an already-prepared frozen day.
        final day = await _study.loadPreparedDay(
          plan: plan,
          localDate: localDate,
        );
        if (day == null) {
          return null;
        }
        final scopeKeys = await _library.scopeKeysForPlan(plan);
        final cards = (await _study.cardsForPlan(plan.id))
            .where((card) => scopeKeys.contains(card.wordId));
        DateTime? nextReviewAt;
        for (final card in cards) {
          if (card.lastReview == null) {
            continue;
          }
          if (nextReviewAt == null || card.due.isBefore(nextReviewAt)) {
            nextReviewAt = card.due;
          }
        }
        return LearningSettlementData(
          completedCount: day.completedCount,
          totalCount: day.items.length,
          newCount: day.newItems.length,
          reviewCount: day.reviewItems.length,
          nextReviewAt: nextReviewAt,
        );
      },
    );
  }
}
