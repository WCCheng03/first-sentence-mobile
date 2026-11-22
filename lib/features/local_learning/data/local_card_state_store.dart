import 'package:drift/drift.dart';
import 'package:fsrs/fsrs.dart';

import '../../../core/db/app_database.dart';
import '../domain/learning_models.dart';
import '../domain/study_schedule.dart';

/// Outcome of applying one rating to a card projection.
class CardReviewOutcome {
  const CardReviewOutcome({
    required this.card,
    required this.elapsedDays,
    required this.scheduledDays,
  });

  /// Card projection after the review.
  final LearningCard card;

  /// Whole days between the previous review and this one.
  final int elapsedDays;

  /// Whole days between this review and the new due date.
  final int scheduledDays;
}

/// Reads and writes the rebuildable FSRS card projection.
///
/// The store owns all FSRS math and all mapping between `fsrs` package cards,
/// the [LearningCard] projection and the `learning_cards` table. Fuzzing is
/// disabled so that replaying the same events always yields the same cards.
class LocalCardStateStore {
  LocalCardStateStore(this._database, {Scheduler? scheduler})
    : _scheduler = scheduler ?? Scheduler(enableFuzzing: false);

  final AppDatabase _database;
  final Scheduler _scheduler;

  /// Card projection for one plan/canonical-word pair, or null when absent.
  Future<LearningCard?> find(String planId, String wordKey) async {
    final row =
        await (_database.select(_database.learningCards)..where(
              (cards) =>
                  cards.planId.equals(planId) &
                  cards.canonicalWordKey.equals(wordKey),
            ))
            .getSingleOrNull();
    return row == null ? null : toDomain(row);
  }

  /// Every card projection of one plan.
  Future<List<LearningCard>> forPlan(String planId) async {
    final rows = await (_database.select(
      _database.learningCards,
    )..where((cards) => cards.planId.equals(planId))).get();
    return rows.map(toDomain).toList(growable: false);
  }

  /// Inserts or replaces one card projection.
  Future<void> save(LearningCard card) async {
    await _database
        .into(_database.learningCards)
        .insertOnConflictUpdate(toRow(card).toCompanion(false));
  }

  /// Drops every card projection of one plan.
  Future<void> deleteForPlan(String planId) async {
    await (_database.delete(
      _database.learningCards,
    )..where((cards) => cards.planId.equals(planId))).go();
  }

  /// A never-reviewed card projection for one plan/canonical-word pair.
  LearningCard newCard({
    required String planId,
    required String wordKey,
    required DateTime now,
  }) {
    final instant = now.toUtc();
    return LearningCard(
      cardId: stableCardId(planId, wordKey),
      cardKey: cardKeyFor(planId, wordKey),
      planId: planId,
      wordId: wordKey,
      stability: 0,
      difficulty: 0,
      due: instant,
      lastReview: null,
      elapsedDays: 0,
      scheduledDays: 0,
      reps: 0,
      lapses: 0,
      state: LearningCardState.newCard,
      createdAt: instant,
      updatedAt: instant,
    );
  }

  /// Creates a projection for every canonical word that does not have one yet.
  Future<void> ensureCards({
    required String planId,
    required List<String> wordKeys,
    required DateTime now,
  }) async {
    final existing = await forPlan(planId);
    final present = existing.map((card) => card.wordId).toSet();
    final missing = [
      for (final wordKey in wordKeys)
        if (!present.contains(wordKey)) wordKey,
    ];
    if (missing.isEmpty) {
      return;
    }
    await _database.batch((batch) {
      for (final wordKey in missing) {
        batch.insert(
          _database.learningCards,
          toRow(newCard(planId: planId, wordKey: wordKey, now: now))
              .toCompanion(false),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// Applies one rating to [card] and returns the new projection.
  ///
  /// [reviewedAt] must be UTC; it is the only clock the scheduler reads.
  CardReviewOutcome review({
    required LearningCard card,
    required LearningRating rating,
    required DateTime reviewedAt,
  }) {
    final instant = reviewedAt.toUtc();
    final reviewed = _scheduler.reviewCard(
      _toFsrsCard(card),
      _toFsrsRating(rating),
      reviewDateTime: instant,
    );
    final updated = reviewed.card;
    final previousLastReview = card.lastReview;
    final elapsedDays = previousLastReview == null
        ? 0
        : instant.difference(previousLastReview).inDays;

    return CardReviewOutcome(
      elapsedDays: elapsedDays,
      scheduledDays: updated.due.difference(instant).inDays,
      card: LearningCard(
        cardId: card.cardId,
        cardKey: card.cardKey,
        planId: card.planId,
        wordId: card.wordId,
        stability: updated.stability ?? 0,
        difficulty: updated.difficulty ?? 0,
        due: updated.due,
        lastReview: updated.lastReview ?? instant,
        elapsedDays: elapsedDays,
        scheduledDays: updated.due.difference(instant).inDays,
        reps: card.reps + 1,
        lapses:
            card.lapses +
            (card.state == LearningCardState.review &&
                    rating == LearningRating.again
                ? 1
                : 0),
        state: _toCardState(updated.state),
        learningStepIndex: updated.step,
        createdAt: card.createdAt,
        updatedAt: instant,
      ),
    );
  }

  /// Maps a stored row onto the domain projection.
  LearningCard toDomain(LearningCardRow row) {
    return LearningCard(
      cardId: row.cardId,
      cardKey: row.cardKey,
      planId: row.planId,
      wordId: row.canonicalWordKey,
      stability: row.stability,
      difficulty: row.difficulty,
      due: row.dueDate.toUtc(),
      lastReview: row.lastReview?.toUtc(),
      elapsedDays: row.elapsedDays,
      scheduledDays: row.scheduledDays,
      reps: row.reps,
      lapses: row.lapses,
      state: LearningCardState.fromWire(row.state),
      learningStepIndex: row.learningStepIndex,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  LearningCardRow toRow(LearningCard card) {
    return LearningCardRow(
      cardId: card.cardId,
      cardKey: card.cardKey,
      planId: card.planId,
      canonicalWordKey: card.wordId,
      stability: card.stability,
      difficulty: card.difficulty,
      dueDate: card.due,
      lastReview: card.lastReview,
      elapsedDays: card.elapsedDays,
      scheduledDays: card.scheduledDays,
      reps: card.reps,
      lapses: card.lapses,
      state: card.state.wire,
      learningStepIndex: card.learningStepIndex,
      createdAt: card.createdAt,
      updatedAt: card.updatedAt,
    );
  }

  /// Replays [events] into one final projection per card key.
  ///
  /// Pure compute (no database access): safe to run inside an isolate. Uses a
  /// non-fuzzing scheduler so the same events always yield the same cards.
  static List<LearningCard> replayEvents(List<ReviewEvent> events) {
    final scheduler = Scheduler(enableFuzzing: false);
    final replayed = <String, LearningCard>{};
    for (final event in events) {
      final key = cardKeyFor(event.planId, event.wordId);
      var card = replayed[key];
      card ??= newCardFor(
        planId: event.planId,
        wordKey: event.wordId,
        now: event.reviewedAt,
      );
      final instant = event.reviewedAt.toUtc();
      final reviewed = scheduler.reviewCard(
        _toFsrsCard(card),
        _toFsrsRating(event.rating),
        reviewDateTime: instant,
      );
      final updated = reviewed.card;
      replayed[key] = LearningCard(
        cardId: card.cardId,
        cardKey: card.cardKey,
        planId: card.planId,
        wordId: card.wordId,
        stability: updated.stability ?? 0,
        difficulty: updated.difficulty ?? 0,
        due: updated.due,
        lastReview: updated.lastReview ?? instant,
        elapsedDays: card.lastReview == null
            ? 0
            : instant.difference(card.lastReview!).inDays,
        scheduledDays: updated.due.difference(instant).inDays,
        reps: card.reps + 1,
        lapses:
            card.lapses +
            (card.state == LearningCardState.review &&
                    event.rating == LearningRating.again
                ? 1
                : 0),
        state: _toCardState(updated.state),
        learningStepIndex: updated.step,
        createdAt: card.createdAt,
        updatedAt: instant,
      );
    }
    return replayed.values.toList(growable: false);
  }

  /// A never-reviewed card projection for one plan/canonical-word pair.
  static LearningCard newCardFor({
    required String planId,
    required String wordKey,
    required DateTime now,
  }) {
    final instant = now.toUtc();
    return LearningCard(
      cardId: stableCardId(planId, wordKey),
      cardKey: cardKeyFor(planId, wordKey),
      planId: planId,
      wordId: wordKey,
      stability: 0,
      difficulty: 0,
      due: instant,
      lastReview: null,
      elapsedDays: 0,
      scheduledDays: 0,
      reps: 0,
      lapses: 0,
      state: LearningCardState.newCard,
      createdAt: instant,
      updatedAt: instant,
    );
  }

  static Card _toFsrsCard(LearningCard card) {
    return Card(
      cardId: card.cardId,
      state: _toFsrsState(card.state),
      step: card.state == LearningCardState.review
          ? null
          : (card.learningStepIndex ?? 0),
      // A card that was never reviewed has no stability or difficulty yet; the
      // scheduler then derives both from the rating alone.
      stability: card.isNew ? null : card.stability,
      difficulty: card.isNew ? null : card.difficulty,
      due: card.due,
      lastReview: card.lastReview,
    );
  }

  static State _toFsrsState(LearningCardState state) {
    switch (state) {
      case LearningCardState.newCard:
      case LearningCardState.learning:
        return State.learning;
      case LearningCardState.review:
        return State.review;
      case LearningCardState.relearning:
        return State.relearning;
    }
  }

  static LearningCardState _toCardState(State state) {
    switch (state) {
      case State.learning:
        return LearningCardState.learning;
      case State.review:
        return LearningCardState.review;
      case State.relearning:
        return LearningCardState.relearning;
    }
  }

  static Rating _toFsrsRating(LearningRating rating) {
    switch (rating) {
      case LearningRating.again:
        return Rating.again;
      case LearningRating.hard:
        return Rating.hard;
      case LearningRating.good:
        return Rating.good;
    }
  }
}
