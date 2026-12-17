import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/async/watch_latest_snapshot.dart';
import '../../../core/db/app_database.dart';
import '../domain/backup_codec.dart';
import '../domain/canonical_words.dart';
import '../domain/english_meaning_choice.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import '../domain/question_grading.dart';
import '../domain/study_schedule.dart';
import '../domain/word_history.dart';
import 'learning_library_repository.dart';
import 'mastered_word_store.dart';
import 'learning_mappers.dart';
import 'local_card_state_store.dart';

/// Ordering used when replaying immutable review events into card projections.
enum ReviewReplayOrder {
  /// Replays each card's monotonic sequence before visiting the next card.
  cardSequence,

  /// Replays the whole backup in canonical `reviewedAt`, then `id` order.
  chronological,
}

/// Local FSRS-6 scheduler, canonical daily queue and study history.
///
/// Every rating first appends an immutable [ReviewEvent] and only then rewrites
/// the card projection, so history stays the source of truth and the projection
/// can always be rebuilt with [rebuildCardsFromEvents]. The single plan is the
/// only scheduling filter; pack IDs are never read by this repository.
class StudyRepository {
  static const String _protectedItemScopePrefix =
      'local_learning.protected_item_scopes.';

  static const String _dailyQueueMarkerPrefix =
      'local_learning.daily_queue_generated.';
  static const Set<String> _dayWatchTables = <String>{
    'daily_items',
    'canonical_words',
    'canonical_questions',
    'canonical_word_sources',
    'source_words',
    'learning_cards',
    'mastered_words',
    'learning_packs',
    // Defensive recovery: a signature-only rebuild writes no daily items, so
    // watching the marker row guarantees the day stream reloads anyway.
    'sync_state',
  };

  StudyRepository(
    AppDatabase database, {
    Uuid? uuid,
    LearningClock? clock,
    LearningLibraryRepository? library,
  }) : _database = database,
       _uuid = uuid ?? const Uuid(),
       _clock = clock ?? const SystemLearningClock(),
       _cards = LocalCardStateStore(database),
       _mastered = MasteredWordStore(database),
       _library =
           library ??
           LearningLibraryRepository(
             database,
             clock: clock ?? const SystemLearningClock(),
           );

  final AppDatabase _database;
  final MasteredWordStore _mastered;
  final Uuid _uuid;
  final LearningClock _clock;
  final LocalCardStateStore _cards;
  final LearningLibraryRepository _library;

  /// Reads a prepared day without creating, pruning or rebalancing anything.
  ///
  /// A missing or stale queue signature means the day is not prepared. A
  /// matching signature with no rows is still a valid, empty prepared day.
  /// Current content comes from the plan's selected sources; protected started
  /// or rated rows retain global content so they can finish after a plan edit.
  Future<StudyDay?> loadPreparedDay({
    required LearningPlan plan,
    required String localDate,
  }) async {
    final signature = _planQueueSignature(plan);
    final storedSignature = await _readDailyQueueSignature(
      planId: plan.id,
      localDate: localDate,
    );
    if (storedSignature != signature) {
      return null;
    }

    final rows = await _selectDayItems(plan.id, localDate);
    if (rows.isEmpty) {
      return StudyDay(
        planId: plan.id,
        localDate: localDate,
        newItems: const [],
        reviewItems: const [],
      );
    }

    final wordKeys = {for (final row in rows) row.canonicalWordKey};
    final protectedScopes = await _readProtectedItemScopes(
      planId: plan.id,
      localDate: localDate,
    );
    final protectedKeys = wordKeys.intersection(protectedScopes.keys.toSet());
    final currentKeys = wordKeys.difference(protectedKeys);
    final words = <CanonicalWord>[
      ...await _library.findCanonicalWordsByKeys(
        currentKeys,
        materialIds: plan.materialIds.toSet(),
      ),
    ];
    final keysByScope = <String, Set<String>>{};
    for (final key in protectedKeys) {
      final materialIds = protectedScopes[key]!;
      final scopeKey = jsonEncode(materialIds);
      keysByScope.putIfAbsent(scopeKey, () => <String>{}).add(key);
    }
    for (final entry in keysByScope.entries) {
      final materialIds = (jsonDecode(entry.key) as List)
          .whereType<String>()
          .toSet();
      words.addAll(
        await _library.findCanonicalWordsByKeys(
          entry.value,
          materialIds: materialIds,
        ),
      );
    }
    final loadedKeys = words.map((word) => word.key).toSet();
    final missingCurrentKeys = currentKeys.difference(loadedKeys);
    if (missingCurrentKeys.isNotEmpty) {
      words.addAll(await _library.findCanonicalWordsByKeys(missingCurrentKeys));
    }
    final cardRows =
        await (_database.select(_database.learningCards)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.canonicalWordKey.isIn(wordKeys),
            ))
            .get();
    final wordsByKey = {for (final word in words) word.key: word};
    final cardsByKey = {
      for (final row in cardRows) row.canonicalWordKey: _cards.toDomain(row),
    };
    return _toStudyDay(
      planId: plan.id,
      localDate: localDate,
      rows: _sortDayItems(rows, words, planId: plan.id),
      wordsByKey: wordsByKey,
      cardsByKey: cardsByKey,
    );
  }

  /// Watches the prepared day and re-reads it when its dependent tables change.
  Stream<StudyDay?> watchDay({
    required LearningPlan plan,
    required String localDate,
  }) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_dayWatchTables),
      load: () => loadPreparedDay(plan: plan, localDate: localDate),
    );
  }

  /// Loads the frozen queue for the plan's current local date.
  ///
  /// New-word candidates and due reviews follow the single plan filter. The day
  /// is generated once, then rebalanced only when the plan's semantic signature
  /// changes. Newly matching or newly due words otherwise wait until the next
  /// local day.
  Future<StudyDay> loadOrCreateDay({
    required LearningPlan plan,
    required LearningClock clock,
  }) async {
    await _library.admitExternalWords(plan);
    final words = _studyWords(await _library.matchingWords(plan));
    return _loadOrCreateDay(plan: plan, clock: clock, orderedWords: words);
  }

  /// Loads the frozen queue using an already-loaded canonical word scope.
  ///
  /// Home needs the same words for its progress counters, so passing them here
  /// avoids repeating the canonical-word query on every refresh.
  Future<StudyDay> loadOrCreateDayWithWords({
    required LearningPlan plan,
    required LearningClock clock,
    required Iterable<CanonicalWord> words,
  }) {
    return _loadOrCreateDay(
      plan: plan,
      clock: clock,
      orderedWords: _studyWords(words),
    );
  }

  Future<StudyDay> _loadOrCreateDay({
    required LearningPlan plan,
    required LearningClock clock,
    required List<CanonicalWord> orderedWords,
  }) async {
    final now = clock.nowUtc();
    final localDate = clock.localDate(now);

    return _database.transaction(() async {
      await _prepareDayRows(
        plan: plan,
        localDate: localDate,
        orderedWords: orderedWords,
        now: now,
      );
      final day = await loadPreparedDay(plan: plan, localDate: localDate);
      if (day == null) {
        throw StateError('Prepared day did not retain its queue signature.');
      }
      return day;
    });
  }

  /// Applies the current plan to the local day containing [now].
  ///
  /// A semantic plan change immediately rebalances today's pending work while
  /// retaining completed, rated and started rows. Repeating this call with an
  /// unchanged plan is a no-op beyond pruning unstarted out-of-scope new words.
  Future<void> reconcileTodayForPlan(LearningPlan plan, DateTime now) async {
    await _library.admitExternalWords(plan);
    final localDate = _clock.localDate(now);
    final words = _studyWords(await _library.matchingWords(plan));
    await _database.transaction(() async {
      await _prepareDayRows(
        plan: plan,
        localDate: localDate,
        orderedWords: words,
        now: now,
      );
    });
  }

  /// Atomically drops and rebuilds today's frozen queue signature for [plan].
  ///
  /// Used after unmarking a mastered word: the word returns to the plan scope
  /// and the quota-aware rebalance can give it back a free new-word slot
  /// today instead of waiting for the next day. The signature drop and the
  /// rebalance share one Drift transaction, so a reactive day-stream load can
  /// never observe the window where the signature is missing while the old
  /// day is still frozen.
  Future<void> rebuildTodayQueueForPlan({
    required LearningPlan plan,
    required DateTime now,
  }) async {
    await _library.admitExternalWords(plan);
    final localDate = _clock.localDate(now);
    final words = _studyWords(await _library.matchingWords(plan));
    final key = _dailyQueueMarkerKey(plan.id, localDate);
    await _database.transaction(() async {
      await (_database.delete(
        _database.syncState,
      )..where((row) => row.key.equals(key))).go();
      await _prepareDayRows(
        plan: plan,
        localDate: localDate,
        orderedWords: words,
        now: now,
      );
    });
  }

  /// Removes this word's unstarted daily items across every plan and date.
  ///
  /// Used when a word is marked mastered: started, rated and otherwise
  /// protected items stay, so an in-flight session is never interrupted.
  Future<void> removePendingItemsForWord(String canonicalWordKey) async {
    final rows = await (_database.select(
      _database.dailyItems,
    )..where((row) => row.canonicalWordKey.equals(canonicalWordKey))).get();
    final deleteKeys = <String>{
      for (final row in rows)
        if (!_isProtectedDailyItem(row)) row.canonicalWordKey,
    };
    for (final row in rows) {
      if (deleteKeys.contains(row.canonicalWordKey)) {
        await (_database.delete(_database.dailyItems)..where(
              (item) =>
                  item.planId.equals(row.planId) &
                  item.localDate.equals(row.localDate) &
                  item.canonicalWordKey.equals(canonicalWordKey),
            ))
            .go();
      }
    }
  }

  /// Starts the learning-card flow for one pending new-word item.
  Future<DailyItem> beginLearningWord({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
    required DateTime changedAt,
  }) {
    return _database.transaction(() async {
      final item = dailyItemFromRow(
        await _loadDailyItemRow(
          planId: planId,
          localDate: localDate,
          canonicalWordKey: canonicalWordKey,
        ),
      );
      if (item.itemType != DailyItemType.newItem ||
          item.status != DailyItemStatus.pending) {
        throw StateError(
          'Only pending new-word items can begin learning: '
          '$planId/$localDate/$canonicalWordKey',
        );
      }

      switch (item.learningStage) {
        case LearningWordStage.card:
          return _writeDailyItemState(
            planId: planId,
            localDate: localDate,
            canonicalWordKey: canonicalWordKey,
            changes: DailyItemsCompanion(
              learningStage: Value(LearningWordStage.initialCheck.wire),
              learningDictationPassedAt: const Value(null),
            ),
          );
        case LearningWordStage.relearn:
          return _writeDailyItemState(
            planId: planId,
            localDate: localDate,
            canonicalWordKey: canonicalWordKey,
            changes: DailyItemsCompanion(
              learningStage: Value(LearningWordStage.initialCheck.wire),
              learningCorrectCount: const Value(0),
              learningWrongStreak: const Value(0),
              learningRelearnCount: Value(item.learningRelearnCount + 1),
              learningDictationPassedAt: const Value(null),
            ),
          );
        case LearningWordStage.initialCheck:
          return item;
        case LearningWordStage.afterInitialCheck:
        case LearningWordStage.practice:
          throw StateError(
            'Cannot begin learning from ${item.learningStage.wire}: '
            '$planId/$localDate/$canonicalWordKey',
          );
      }
    });
  }

  /// Marks the first interleaved check complete and moves the word to practice.
  Future<DailyItem> completeInitialInterleave({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
    required DateTime changedAt,
  }) {
    return _database.transaction(() async {
      final item = dailyItemFromRow(
        await _loadDailyItemRow(
          planId: planId,
          localDate: localDate,
          canonicalWordKey: canonicalWordKey,
        ),
      );
      if (item.itemType != DailyItemType.newItem ||
          item.status != DailyItemStatus.pending ||
          item.learningStage != LearningWordStage.afterInitialCheck) {
        return item;
      }
      return _writeDailyItemState(
        planId: planId,
        localDate: localDate,
        canonicalWordKey: canonicalWordKey,
        changes: DailyItemsCompanion(
          learningStage: Value(LearningWordStage.practice.wire),
        ),
      );
    });
  }

  /// Grades and records one answer in the new-word learning phase.
  ///
  /// Three correct non-dictation answers plus one successful base dictation
  /// complete the word. Two consecutive incorrect answers reset its counters
  /// and return it to the relearn card. Mastery appends exactly one FSRS event
  /// unless the item already has a legacy `ratedAt`.
  Future<AnswerWriteResult> submitLearningAnswer({
    required LearningPlan plan,
    required String canonicalWordKey,
    required String canonicalQuestionKey,
    LearningQuestion? presentedQuestion,
    required String localDate,
    String? answerText,
    int? optionIndex,
    required DateTime answeredAt,
  }) async {
    final instant = answeredAt.toUtc();
    final question =
        presentedQuestion ??
        await _loadCanonicalQuestion(canonicalWordKey, canonicalQuestionKey);
    if (question == null || question.id != canonicalQuestionKey) {
      throw ArgumentError.value(
        canonicalQuestionKey,
        'canonicalQuestionKey',
        'No such question for $canonicalWordKey',
      );
    }
    final grade = gradeAnswer(
      question,
      answerText: answerText,
      optionIndex: optionIndex,
    );
    final wrongOptionDefinition = await _wrongOptionDefinition(
      question,
      grade,
      languageCode: plan.languageCode,
      optionIndex: optionIndex,
    );

    return _database.transaction(() async {
      final item = dailyItemFromRow(
        await _loadDailyItemRow(
          planId: plan.id,
          localDate: localDate,
          canonicalWordKey: canonicalWordKey,
        ),
      );
      if (item.itemType != DailyItemType.newItem ||
          item.status != DailyItemStatus.pending) {
        throw StateError(
          'Only pending new-word items accept learning answers: '
          '${plan.id}/$localDate/$canonicalWordKey',
        );
      }
      if (item.learningStage == LearningWordStage.card ||
          item.learningStage == LearningWordStage.relearn) {
        throw StateError(
          'Word $canonicalWordKey must begin learning before answers: '
          '${item.learningStage.wire}',
        );
      }

      final attemptId = _uuid.v4();
      await _database
          .into(_database.attempts)
          .insert(
            AttemptRow(
              id: attemptId,
              planId: plan.id,
              canonicalWordKey: canonicalWordKey,
              canonicalQuestionKey: canonicalQuestionKey,
              answeredAt: instant,
              answerJson: _answerJson(question, answerText, optionIndex),
              correct: grade.correct,
            ),
          );
      if (grade.correct) {
        await _database
            .into(_database.questionProgress)
            .insert(
              QuestionProgressRow(
                planId: plan.id,
                localDate: localDate,
                canonicalWordKey: canonicalWordKey,
                canonicalQuestionKey: canonicalQuestionKey,
                passedAt: instant,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }

      final wasInitialCheck =
          item.learningStage == LearningWordStage.initialCheck;
      var correctCount = item.learningCorrectCount;
      var wrongStreak = item.learningWrongStreak;
      var stage = item.learningStage;
      var status = item.status;
      var dictationPassedAt = item.learningDictationPassedAt;
      var resetToRelearn = false;

      if (grade.correct) {
        if (isBaseFormDictationQuestion(question)) {
          dictationPassedAt ??= instant;
        } else {
          correctCount += 1;
        }
        wrongStreak = 0;
      } else {
        wrongStreak += 1;
        if (wrongStreak >= 2) {
          correctCount = 0;
          wrongStreak = 0;
          dictationPassedAt = null;
          stage = LearningWordStage.relearn;
          resetToRelearn = true;
        }
      }

      if (correctCount >= 3 && dictationPassedAt != null) {
        status = DailyItemStatus.done;
      } else if (!resetToRelearn) {
        stage = wasInitialCheck
            ? LearningWordStage.afterInitialCheck
            : LearningWordStage.practice;
      }

      var ratedAt = item.ratedAt;
      if (status == DailyItemStatus.done && ratedAt == null) {
        final missedAnswer =
            item.learningRelearnCount > 0 ||
            await _hasLearningMistake(item, instant);
        await _appendReviewEventLocked(
          planId: plan.id,
          canonicalWordKey: canonicalWordKey,
          rating: missedAnswer ? LearningRating.hard : LearningRating.good,
          reviewedAt: instant,
        );
        ratedAt = instant;
      }

      final updated = await _writeDailyItemState(
        planId: plan.id,
        localDate: localDate,
        canonicalWordKey: canonicalWordKey,
        changes: DailyItemsCompanion(
          status: Value(status.wire),
          ratedAt: Value(ratedAt),
          learningStage: Value(stage.wire),
          learningCorrectCount: Value(correctCount),
          learningWrongStreak: Value(wrongStreak),
          learningDictationPassedAt: Value(dictationPassedAt),
        ),
      );

      return AnswerWriteResult(
        attemptId: attemptId,
        correct: grade.correct,
        userAnswer: grade.userAnswer,
        referenceAnswer: grade.referenceAnswer,
        questionPassed: grade.correct,
        item: updated,
        selectedOptionIndex: optionIndex,
        wrongOptionDefinition: wrongOptionDefinition,
      );
    });
  }

  /// Persists the fixed question for one reinforcement slot.
  ///
  /// Only pending review items accept slot selections. A slot stays fixed:
  /// saving the same key again is idempotent, while a different key requires
  /// [replace], which also clears that slot's pass time. The other slot is
  /// never touched.
  Future<DailyItem> saveReviewQuestion({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
    required ReviewQuestionSlot slot,
    required String canonicalQuestionKey,
    EnglishMeaningChoice? meaningChoice,
    bool replace = false,
    required DateTime selectedAt,
  }) async {
    final question =
        meaningChoice ??
        await _loadCanonicalQuestion(canonicalWordKey, canonicalQuestionKey);
    if (question == null ||
        question.wordId != canonicalWordKey ||
        question.id != canonicalQuestionKey) {
      throw ArgumentError.value(
        canonicalQuestionKey,
        'canonicalQuestionKey',
        'No such question for $canonicalWordKey',
      );
    }

    return _database.transaction(() async {
      final item = dailyItemFromRow(
        await _loadDailyItemRow(
          planId: planId,
          localDate: localDate,
          canonicalWordKey: canonicalWordKey,
        ),
      );
      if (item.itemType != DailyItemType.review ||
          item.status != DailyItemStatus.pending) {
        throw StateError(
          'Only pending review items accept review questions: '
          '$planId/$localDate/$canonicalWordKey',
        );
      }

      final existing = item.reviewQuestionKey(slot);
      if (item.reviewPassedAt(slot) != null) {
        if (existing == canonicalQuestionKey) {
          return item;
        }
        throw StateError(
          'Review slot ${slot.wire} already passed for '
          '$planId/$localDate/$canonicalWordKey',
        );
      }
      if (existing != null && !replace) {
        if (existing == canonicalQuestionKey) {
          return item;
        }
        throw StateError(
          'Review slot ${slot.wire} is already fixed to $existing for '
          '$planId/$localDate/$canonicalWordKey',
        );
      }

      final changes = slot == ReviewQuestionSlot.dictation
          ? DailyItemsCompanion(
              reviewDictationQuestionKey: Value(canonicalQuestionKey),
              reviewDictationPassedAt: const Value(null),
            )
          : DailyItemsCompanion(
              reviewOtherQuestionKey: Value(canonicalQuestionKey),
              reviewOtherPassedAt: const Value(null),
            );
      return _writeDailyItemState(
        planId: planId,
        localDate: localDate,
        canonicalWordKey: canonicalWordKey,
        changes: changes,
      );
    });
  }

  /// Grades one fixed reinforcement question.
  ///
  /// Every accepted submission writes an immutable attempt, and correct
  /// answers also record question progress. Wrong answers increment the
  /// review wrong count without touching pass times. A correct answer passes
  /// only its own slot; the item completes once both slots have passed,
  /// appending exactly one FSRS event (Good with no wrong answers, Hard
  /// otherwise) unless the item already carries a legacy `ratedAt`.
  Future<AnswerWriteResult> submitReviewAnswer({
    required LearningPlan plan,
    required String canonicalWordKey,
    required ReviewQuestionSlot slot,
    required String canonicalQuestionKey,
    EnglishMeaningChoice? meaningChoice,
    required String localDate,
    String? answerText,
    int? optionIndex,
    required DateTime answeredAt,
  }) async {
    final instant = answeredAt.toUtc();
    final question =
        meaningChoice ??
        await _loadCanonicalQuestion(canonicalWordKey, canonicalQuestionKey);
    if (question == null ||
        question.wordId != canonicalWordKey ||
        question.id != canonicalQuestionKey) {
      throw ArgumentError.value(
        canonicalQuestionKey,
        'canonicalQuestionKey',
        'No such question for $canonicalWordKey',
      );
    }
    final grade = gradeAnswer(
      question,
      answerText: answerText,
      optionIndex: optionIndex,
    );
    final wrongOptionDefinition = await _wrongOptionDefinition(
      question,
      grade,
      languageCode: plan.languageCode,
      optionIndex: optionIndex,
    );

    return _database.transaction(() async {
      final attemptId = _uuid.v4();
      await _database
          .into(_database.attempts)
          .insert(
            AttemptRow(
              id: attemptId,
              planId: plan.id,
              canonicalWordKey: canonicalWordKey,
              canonicalQuestionKey: canonicalQuestionKey,
              answeredAt: instant,
              answerJson: _answerJson(question, answerText, optionIndex),
              correct: grade.correct,
            ),
          );
      if (grade.correct) {
        await _database
            .into(_database.questionProgress)
            .insert(
              QuestionProgressRow(
                planId: plan.id,
                localDate: localDate,
                canonicalWordKey: canonicalWordKey,
                canonicalQuestionKey: canonicalQuestionKey,
                passedAt: instant,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }

      final item = dailyItemFromRow(
        await _loadDailyItemRow(
          planId: plan.id,
          localDate: localDate,
          canonicalWordKey: canonicalWordKey,
        ),
      );
      if (item.itemType != DailyItemType.review ||
          item.status != DailyItemStatus.pending) {
        throw StateError(
          'Only pending review items accept review answers: '
          '${plan.id}/$localDate/$canonicalWordKey',
        );
      }
      final savedKey = item.reviewQuestionKey(slot);
      if (savedKey != canonicalQuestionKey) {
        throw StateError(
          'Review slot ${slot.wire} is not fixed to $canonicalQuestionKey '
          'for ${plan.id}/$localDate/$canonicalWordKey',
        );
      }
      if (item.reviewPassedAt(slot) != null) {
        throw StateError(
          'Review slot ${slot.wire} already passed for '
          '${plan.id}/$localDate/$canonicalWordKey',
        );
      }

      var wrongCount = item.reviewWrongCount;
      var status = item.status;
      var dictationPassedAt = item.reviewDictationPassedAt;
      var otherPassedAt = item.reviewOtherPassedAt;
      if (grade.correct) {
        if (slot == ReviewQuestionSlot.dictation) {
          dictationPassedAt = instant;
        } else {
          otherPassedAt = instant;
        }
        final otherSlotPassed = slot == ReviewQuestionSlot.dictation
            ? item.reviewOtherPassedAt != null
            : item.reviewDictationPassedAt != null;
        if (otherSlotPassed) {
          status = DailyItemStatus.done;
        }
      } else {
        wrongCount += 1;
      }

      var ratedAt = item.ratedAt;
      if (status == DailyItemStatus.done && ratedAt == null) {
        final rating = switch (wrongCount) {
          0 => LearningRating.good,
          1 => LearningRating.hard,
          _ => LearningRating.again,
        };
        await _appendReviewEventLocked(
          planId: plan.id,
          canonicalWordKey: canonicalWordKey,
          rating: rating,
          reviewedAt: instant,
        );
        ratedAt = instant;
      }

      final changes = slot == ReviewQuestionSlot.dictation
          ? DailyItemsCompanion(
              status: Value(status.wire),
              ratedAt: Value(ratedAt),
              reviewDictationPassedAt: Value(dictationPassedAt),
              reviewWrongCount: Value(wrongCount),
            )
          : DailyItemsCompanion(
              status: Value(status.wire),
              ratedAt: Value(ratedAt),
              reviewOtherPassedAt: Value(otherPassedAt),
              reviewWrongCount: Value(wrongCount),
            );

      final updated = await _writeDailyItemState(
        planId: plan.id,
        localDate: localDate,
        canonicalWordKey: canonicalWordKey,
        changes: changes,
      );

      return AnswerWriteResult(
        attemptId: attemptId,
        correct: grade.correct,
        userAnswer: grade.userAnswer,
        referenceAnswer: grade.referenceAnswer,
        questionPassed: grade.correct,
        item: updated,
        selectedOptionIndex: optionIndex,
        wrongOptionDefinition: wrongOptionDefinition,
      );
    });
  }

  /// Appends one canonical-word rating event and rewrites its card projection.
  /// Direct ratings retain the original scheduler configuration.
  Future<RatingWriteResult> rate({
    required LearningPlan plan,
    required String canonicalWordKey,
    required LearningRating rating,
    required DateTime reviewedAt,
    String? localDate,
  }) async {
    final instant = reviewedAt.toUtc();

    return _database.transaction(() async {
      if (localDate != null) {
        final item =
            await (_database.select(_database.dailyItems)..where(
                  (row) =>
                      row.planId.equals(plan.id) &
                      row.localDate.equals(localDate) &
                      row.canonicalWordKey.equals(canonicalWordKey),
                ))
                .getSingleOrNull();
        if (item?.ratedAt != null) {
          final existingCard = await _cards.find(plan.id, canonicalWordKey);
          final existingEvent = await _latestReviewEvent(
            plan.id,
            canonicalWordKey,
          );
          if (existingCard != null && existingEvent != null) {
            return RatingWriteResult(event: existingEvent, card: existingCard);
          }
        }
      }

      final result = await _appendReviewEventLocked(
        planId: plan.id,
        canonicalWordKey: canonicalWordKey,
        rating: rating,
        reviewedAt: instant,
        algorithmVersion: fsrsAlgorithmVersion,
      );

      if (localDate != null) {
        await (_database.update(_database.dailyItems)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.localDate.equals(localDate) &
                  row.canonicalWordKey.equals(canonicalWordKey) &
                  row.ratedAt.isNull(),
            ))
            .write(DailyItemsCompanion(ratedAt: Value(instant)));
      }

      return result;
    });
  }

  /// Grades one canonical question and records its canonical-key pass.
  ///
  /// Every submission writes an immutable attempt. Correct answers insert a
  /// question-progress row by `(canonicalWordKey, canonicalQuestionKey)` without
  /// overwriting the first pass time. The daily item becomes done only after all
  /// canonical questions for the word have passed.
  Future<AnswerWriteResult> submitAnswer({
    required LearningPlan plan,
    required String canonicalWordKey,
    required String canonicalQuestionKey,
    required String localDate,
    String? answerText,
    int? optionIndex,
    required DateTime answeredAt,
  }) async {
    final instant = answeredAt.toUtc();
    final question = await _loadCanonicalQuestion(
      canonicalWordKey,
      canonicalQuestionKey,
    );
    if (question == null) {
      throw ArgumentError.value(
        canonicalQuestionKey,
        'canonicalQuestionKey',
        'No such question for $canonicalWordKey',
      );
    }
    final grade = gradeAnswer(
      question,
      answerText: answerText,
      optionIndex: optionIndex,
    );

    return _database.transaction(() async {
      final attemptId = _uuid.v4();
      await _database
          .into(_database.attempts)
          .insert(
            AttemptRow(
              id: attemptId,
              planId: plan.id,
              canonicalWordKey: canonicalWordKey,
              canonicalQuestionKey: canonicalQuestionKey,
              answeredAt: instant,
              answerJson: _answerJson(question, answerText, optionIndex),
              correct: grade.correct,
            ),
          );

      var questionPassed = false;
      if (grade.correct) {
        await _database
            .into(_database.questionProgress)
            .insert(
              QuestionProgressRow(
                planId: plan.id,
                localDate: localDate,
                canonicalWordKey: canonicalWordKey,
                canonicalQuestionKey: canonicalQuestionKey,
                passedAt: instant,
              ),
              mode: InsertMode.insertOrIgnore,
            );
        questionPassed = true;
      }

      final wordComplete =
          grade.correct &&
          await _isWordComplete(
            plan.id,
            localDate,
            canonicalWordKey,
            plan.materialIds.toSet(),
          );
      if (wordComplete) {
        await (_database.update(_database.dailyItems)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.localDate.equals(localDate) &
                  row.canonicalWordKey.equals(canonicalWordKey) &
                  row.status.equals(DailyItemStatus.pending.wire),
            ))
            .write(
              DailyItemsCompanion(status: Value(DailyItemStatus.done.wire)),
            );
        await (_database.update(_database.dailyItems)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.localDate.equals(localDate) &
                  row.canonicalWordKey.equals(canonicalWordKey) &
                  row.ratedAt.isNull(),
            ))
            .write(DailyItemsCompanion(ratedAt: Value(instant)));
      }

      final item = dailyItemFromRow(
        await _loadDailyItemRow(
          planId: plan.id,
          localDate: localDate,
          canonicalWordKey: canonicalWordKey,
        ),
      );
      return AnswerWriteResult(
        attemptId: attemptId,
        correct: grade.correct,
        userAnswer: grade.userAnswer,
        referenceAnswer: grade.referenceAnswer,
        questionPassed: questionPassed,
        item: item,
        selectedOptionIndex: optionIndex,
      );
    });
  }

  /// Replays every review event to rebuild the card projections.
  ///
  /// Live replay is ordered by card and then by the monotonic `totalReviews`
  /// sequence stored on each event. Backup restore instead uses
  /// [ReviewReplayOrder.chronological], matching the canonical order persisted
  /// by merge records.
  ///
  /// When [ensureAllCardsAt] is provided, a never-reviewed card is recreated
  /// for every current-plan/canonical-word pair that does not have one.
  Future<void> rebuildCardsFromEvents({
    DateTime? ensureAllCardsAt,
    ReviewReplayOrder order = ReviewReplayOrder.cardSequence,
  }) async {
    final events = await reviewEventsForReplay(order: order);

    // FSRS replay over every event is pure compute: run it off the UI
    // isolate, then persist one row per card key.
    final replayed = await _replayCardsInIsolate(events);

    await _database.transaction(() async {
      await _database.batch((batch) {
        for (final card in replayed) {
          batch.insert(
            _database.learningCards,
            _cards.toRow(card).toCompanion(false),
            mode: InsertMode.insertOrReplace,
          );
        }
      });

      final anchor = ensureAllCardsAt?.toUtc();
      if (anchor == null) {
        return;
      }
      final plans = await _database.select(_database.learningPlans).get();
      for (final row in plans) {
        final plan = await _planFromRow(row);
        final words = await _library.matchingWords(plan);
        await _cards.ensureCards(
          planId: plan.id,
          wordKeys: words.map((word) => word.key).toList(growable: false),
          now: anchor,
        );
      }
    });
  }

  /// Review events in the requested replay order.
  Future<List<ReviewEvent>> reviewEventsForReplay({
    ReviewReplayOrder order = ReviewReplayOrder.cardSequence,
  }) async {
    final query = _database.select(_database.reviewEvents);
    if (order == ReviewReplayOrder.chronological) {
      query.orderBy([
        (row) => OrderingTerm.asc(row.reviewedAt),
        (row) => OrderingTerm.asc(row.id),
      ]);
    } else {
      query.orderBy([
        (row) => OrderingTerm.asc(row.planId),
        (row) => OrderingTerm.asc(row.canonicalWordKey),
        (row) => OrderingTerm.asc(row.totalReviews),
        (row) => OrderingTerm.asc(row.reviewedAt),
        (row) => OrderingTerm.asc(row.id),
      ]);
    }
    final rows = await query.get();
    return rows.map(_toEvent).toList(growable: false);
  }

  /// Card projection for one plan/canonical-word pair.
  Future<LearningCard?> loadCard(String planId, String canonicalWordKey) {
    return _cards.find(planId, canonicalWordKey);
  }

  /// Ratings and attempts for one canonical word, newest first.
  Future<List<WordHistoryEntry>> historyForCanonicalWord(
    String canonicalWordKey,
  ) async {
    final reviews = await (_database.select(
      _database.reviewEvents,
    )..where((row) => row.canonicalWordKey.equals(canonicalWordKey))).get();
    final attempts = await (_database.select(
      _database.attempts,
    )..where((row) => row.canonicalWordKey.equals(canonicalWordKey))).get();
    final entries =
        <WordHistoryEntry>[
          for (final row in reviews) ReviewHistoryEntry(_toEvent(row)),
          for (final row in attempts) AttemptHistoryEntry(_attemptFromRow(row)),
        ]..sort((left, right) {
          final byTime = right.occurredAt.compareTo(left.occurredAt);
          return byTime != 0 ? byTime : right.id.compareTo(left.id);
        });
    return entries;
  }

  /// Most recently inserted answer attempt among [canonicalWordKeys].
  ///
  /// The controller uses this only to avoid repeating the last learning word
  /// when a new provider/controller resumes an active practice round. Ordering
  /// by SQLite rowid keeps the result deterministic when the learning clock
  /// returns the same timestamp for several attempts.
  Future<String?> latestAttemptWordKey({
    required String planId,
    required Iterable<String> canonicalWordKeys,
  }) async {
    final wordKeys = canonicalWordKeys.toSet().toList(growable: false);
    if (wordKeys.isEmpty) {
      return null;
    }
    final placeholders = List.filled(wordKeys.length, '?').join(', ');
    final row = await _database
        .customSelect(
          'SELECT canonical_word_key AS word_key FROM attempts '
          'WHERE plan_id = ? AND canonical_word_key IN ($placeholders) '
          'ORDER BY answered_at DESC, rowid DESC LIMIT 1',
          variables: [
            Variable<String>(planId),
            for (final wordKey in wordKeys) Variable<String>(wordKey),
          ],
          readsFrom: {_database.attempts},
        )
        .getSingleOrNull();
    return row?.read<String>('word_key');
  }

  /// Every card projection of one plan, including out-of-scope history.
  Future<List<LearningCard>> cardsForPlan(String planId) {
    return _cards.forPlan(planId);
  }

  /// Review events of one canonical word, newest first.
  Future<List<ReviewEvent>> eventsForWord(
    String planId,
    String canonicalWordKey,
  ) async {
    final rows =
        await (_database.select(_database.reviewEvents)
              ..where(
                (row) =>
                    row.planId.equals(planId) &
                    row.canonicalWordKey.equals(canonicalWordKey),
              )
              ..orderBy([
                (row) => OrderingTerm.desc(row.reviewedAt),
                (row) => OrderingTerm.desc(row.totalReviews),
                (row) => OrderingTerm.desc(row.id),
              ]))
            .get();
    return rows.map(_toEvent).toList(growable: false);
  }

  /// Canonical question keys already passed for a word in one frozen day.
  Future<Set<String>> passedQuestionKeys({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
  }) async {
    final rows =
        await (_database.select(_database.questionProgress)..where(
              (row) =>
                  row.planId.equals(planId) &
                  row.localDate.equals(localDate) &
                  row.canonicalWordKey.equals(canonicalWordKey),
            ))
            .get();
    return rows.map((row) => row.canonicalQuestionKey).toSet();
  }

  Future<List<DailyItemRow>> _prepareDayRows({
    required LearningPlan plan,
    required String localDate,
    required List<CanonicalWord> orderedWords,
    required DateTime now,
  }) async {
    final newWordKeys = orderedWords.map((word) => word.key).toSet();
    await _cards.ensureCards(
      planId: plan.id,
      wordKeys: newWordKeys.toList(growable: false),
      now: now,
    );
    final signature = _planQueueSignature(plan);
    final storedSignature = await _readDailyQueueSignature(
      planId: plan.id,
      localDate: localDate,
    );
    if (storedSignature != signature) {
      await _rememberProtectedItemScopes(
        planId: plan.id,
        localDate: localDate,
        previousSignature: storedSignature,
      );
      await _pruneUnstartedOutOfScopeItems(
        planId: plan.id,
        localDate: localDate,
        newWordKeys: newWordKeys,
      );
      final cards = await _cards.forPlan(plan.id);
      await _rebalanceToday(
        plan: plan,
        localDate: localDate,
        orderedWords: orderedWords,
        cards: cards,
        now: now,
      );
      await _writeDailyQueueSignature(
        planId: plan.id,
        localDate: localDate,
        signature: signature,
        now: now,
      );
    }

    return _selectDayItems(plan.id, localDate);
  }

  Future<void> _pruneUnstartedOutOfScopeItems({
    required String planId,
    required String localDate,
    required Set<String> newWordKeys,
  }) async {
    final rows = await _selectDayItems(planId, localDate);
    final deleteKeys = <String>{
      for (final row in rows)
        if (row.status == DailyItemStatus.pending.wire &&
            !_isProtectedDailyItem(row) &&
            !newWordKeys.contains(row.canonicalWordKey))
          row.canonicalWordKey,
    };
    await _deleteDayItems(
      planId: planId,
      localDate: localDate,
      canonicalWordKeys: deleteKeys,
    );
  }

  String _protectedItemScopeKey(String planId, String localDate) {
    return '$_protectedItemScopePrefix${jsonEncode([planId, localDate])}';
  }

  Future<Map<String, List<String>>> _readProtectedItemScopes({
    required String planId,
    required String localDate,
  }) async {
    final row =
        await (_database.select(_database.syncState)..where(
              (candidate) => candidate.key.equals(
                _protectedItemScopeKey(planId, localDate),
              ),
            ))
            .getSingleOrNull();
    final value = row?.value;
    if (value == null) return const {};
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is List)
            entry.key as String: [
              for (final materialId in entry.value as List)
                if (materialId is String) materialId,
            ],
      };
    } on FormatException {
      return const {};
    }
  }

  Future<void> _rememberProtectedItemScopes({
    required String planId,
    required String localDate,
    required String? previousSignature,
  }) async {
    final materialIds = _materialIdsFromQueueSignature(previousSignature);
    if (materialIds.isEmpty) return;
    final rows = await _selectDayItems(planId, localDate);
    final protectedKeys = {
      for (final row in rows)
        if (_isProtectedDailyItem(row)) row.canonicalWordKey,
    };
    if (protectedKeys.isEmpty) return;
    final scopes = Map<String, List<String>>.from(
      await _readProtectedItemScopes(planId: planId, localDate: localDate),
    );
    for (final key in protectedKeys) {
      scopes.putIfAbsent(key, () => materialIds);
    }
    await _database
        .into(_database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: _protectedItemScopeKey(planId, localDate),
            value: Value(jsonEncode(scopes)),
            updatedAt: Value(_clock.nowUtc()),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  List<String> _materialIdsFromQueueSignature(String? signature) {
    if (signature == null || !signature.startsWith('v3:')) {
      return const [];
    }
    try {
      final decoded = jsonDecode(signature.substring(3));
      if (decoded is! Map) return const [];
      final materialIds = decoded['materialIds'];
      if (materialIds is! List) return const [];
      return [
        for (final materialId in materialIds)
          if (materialId is String) materialId,
      ];
    } on FormatException {
      return const [];
    }
  }

  Future<void> _rebalanceToday({
    required LearningPlan plan,
    required String localDate,
    required List<CanonicalWord> orderedWords,
    required List<LearningCard> cards,
    required DateTime now,
  }) async {
    final newWordScopeKeys = orderedWords.map((word) => word.key).toSet();
    final cardsByKey = {for (final card in cards) card.wordId: card};
    final rows = await _selectDayItems(plan.id, localDate);
    final rowsByKey = {for (final row in rows) row.canonicalWordKey: row};

    final currentNewRows = rows
        .where(
          (row) =>
              row.itemType == DailyItemType.newItem.wire &&
              newWordScopeKeys.contains(row.canonicalWordKey),
        )
        .toList(growable: false);
    final protectedNewRows = currentNewRows
        .where(_isProtectedDailyItem)
        .toList(growable: false);
    final unstartedNewRows = currentNewRows
        .where((row) => !_isProtectedDailyItem(row))
        .toList(growable: true);
    _sortDayItems(unstartedNewRows, orderedWords, planId: plan.id);

    final remainingSlots = plan.dailyNewCount - protectedNewRows.length;
    final keptUnstartedCount = remainingSlots <= 0
        ? 0
        : remainingSlots.clamp(0, unstartedNewRows.length);
    final deleteKeys = unstartedNewRows
        .skip(keptUnstartedCount)
        .map((row) => row.canonicalWordKey)
        .toSet();
    await _deleteDayItems(
      planId: plan.id,
      localDate: localDate,
      canonicalWordKeys: deleteKeys,
    );

    var allocatedNewCount = protectedNewRows.length + keptUnstartedCount;
    final remainingKeys = rowsByKey.keys.toSet()..removeAll(deleteKeys);
    // Walk the plan's stable random deck (drawn once for the whole word
    // list) and take the next unlearned words, so each day consumes the
    // deck in order instead of re-drawing after every finished word.
    final rankedWords = _rankWordsForPlan(orderedWords, plan.id);
    for (final word in rankedWords) {
      if (allocatedNewCount >= plan.dailyNewCount) {
        break;
      }
      final card = cardsByKey[word.key];
      if (card == null || card.lastReview != null) {
        continue;
      }
      if (remainingKeys.contains(word.key)) {
        continue;
      }
      await _database
          .into(_database.dailyItems)
          .insert(
            _dayItem(
              planId: plan.id,
              localDate: localDate,
              canonicalWordKey: word.key,
              itemType: DailyItemType.newItem,
              now: now,
            ),
            mode: InsertMode.insertOrIgnore,
          );
      remainingKeys.add(word.key);
      allocatedNewCount++;
    }

    final masteredKeys = await _mastered.masteredWordKeys();
    final dueReviewCards =
        cards
            .where(
              (card) =>
                  card.lastReview != null &&
                  !card.due.isAfter(now) &&
                  !masteredKeys.contains(card.wordId) &&
                  newWordScopeKeys.contains(card.wordId),
            )
            .toList(growable: true)
          ..sort((left, right) {
            final byDue = left.due.compareTo(right.due);
            return byDue != 0 ? byDue : left.wordId.compareTo(right.wordId);
          });
    for (final card in dueReviewCards) {
      if (remainingKeys.contains(card.wordId)) {
        continue;
      }
      await _database
          .into(_database.dailyItems)
          .insert(
            _dayItem(
              planId: plan.id,
              localDate: localDate,
              canonicalWordKey: card.wordId,
              itemType: DailyItemType.review,
              now: now,
            ),
            mode: InsertMode.insertOrIgnore,
          );
      remainingKeys.add(card.wordId);
    }
  }

  Future<void> _deleteDayItems({
    required String planId,
    required String localDate,
    required Set<String> canonicalWordKeys,
  }) async {
    if (canonicalWordKeys.isEmpty) return;
    await (_database.delete(_database.dailyItems)..where(
          (row) =>
              row.planId.equals(planId) &
              row.localDate.equals(localDate) &
              row.canonicalWordKey.isIn(canonicalWordKeys),
        ))
        .go();
  }

  bool _isProtectedDailyItem(DailyItemRow row) {
    if (row.status == DailyItemStatus.done.wire || row.ratedAt != null) {
      return true;
    }
    if (row.itemType == DailyItemType.newItem.wire) {
      return row.learningStage != LearningWordStage.card.wire ||
          row.learningCorrectCount != 0 ||
          row.learningWrongStreak != 0 ||
          row.learningRelearnCount != 0;
    }
    return row.reviewDictationQuestionKey != null ||
        row.reviewOtherQuestionKey != null ||
        row.reviewDictationPassedAt != null ||
        row.reviewOtherPassedAt != null ||
        row.reviewWrongCount != 0;
  }

  /// Appends an event and saves its card projection inside the caller's
  /// transaction. This method must never open a transaction itself.
  Future<RatingWriteResult> _appendReviewEventLocked({
    required String planId,
    required String canonicalWordKey,
    required LearningRating rating,
    required DateTime reviewedAt,
    String algorithmVersion = dailyFsrsAlgorithmVersion,
  }) async {
    final instant = reviewedAt.toUtc();
    final existing = await _cards.find(planId, canonicalWordKey);
    final card =
        existing ??
        _cards.newCard(planId: planId, wordKey: canonicalWordKey, now: instant);
    final outcome = LocalCardStateStore.review(
      card: card,
      rating: rating,
      reviewedAt: instant,
      algorithmVersion: algorithmVersion,
    );
    final event = ReviewEvent(
      id: _uuid.v4(),
      planId: planId,
      wordId: canonicalWordKey,
      rating: rating,
      reviewedAt: instant,
      algorithmVersion: algorithmVersion,
      elapsedDays: outcome.elapsedDays,
      scheduledDays: outcome.scheduledDays,
      stability: outcome.card.stability,
      difficulty: outcome.card.difficulty,
      cardPhase: outcome.card.state,
      learningStepIndex: outcome.card.learningStepIndex,
      reps: outcome.card.reps,
      lapses: outcome.card.lapses,
      totalReviews: await _countReviews(planId, canonicalWordKey) + 1,
    );

    await _database.into(_database.reviewEvents).insert(_toRow(event));
    await _cards.save(outcome.card);
    return RatingWriteResult(event: event, card: outcome.card);
  }

  Future<ReviewEvent?> _latestReviewEvent(
    String planId,
    String canonicalWordKey,
  ) async {
    final row =
        await (_database.select(_database.reviewEvents)
              ..where(
                (event) =>
                    event.planId.equals(planId) &
                    event.canonicalWordKey.equals(canonicalWordKey),
              )
              ..orderBy([
                (row) => OrderingTerm.desc(row.reviewedAt),
                (row) => OrderingTerm.desc(row.totalReviews),
                (row) => OrderingTerm.desc(row.id),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _toEvent(row);
  }

  String _dailyQueueMarkerKey(String planId, String localDate) {
    return '$_dailyQueueMarkerPrefix${jsonEncode([planId, localDate])}';
  }

  String _planQueueSignature(LearningPlan plan) {
    // Material IDs are case-sensitive database keys, so the signature must
    // sort the exact deduplicated IDs instead of identity-normalizing them.
    final materialIds = plan.materialIds.toSet().toList()..sort();
    return 'v3:${jsonEncode({'languageCode': normalizeLanguageCode(plan.languageCode), 'materialIds': materialIds, 'dailyNewCount': plan.dailyNewCount})}';
  }

  Future<String?> _readDailyQueueSignature({
    required String planId,
    required String localDate,
  }) async {
    final key = _dailyQueueMarkerKey(planId, localDate);
    final row = await (_database.select(
      _database.syncState,
    )..where((row) => row.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> _writeDailyQueueSignature({
    required String planId,
    required String localDate,
    required String signature,
    required DateTime now,
  }) async {
    await _database
        .into(_database.syncState)
        .insertOnConflictUpdate(
          SyncStateData(
            key: _dailyQueueMarkerKey(planId, localDate),
            value: signature,
            updatedAt: now.toUtc(),
          ),
        );
  }

  /// Orders one day's queue: new items first, then reviews, each following
  /// the plan's fixed random deck order.
  ///
  /// The order is derived from a stable hash instead of [Random.shuffle] so it
  /// survives app restarts and partial completion without reshuffling the
  /// remaining items.
  List<DailyItemRow> _sortDayItems(
    List<DailyItemRow> rows,
    List<CanonicalWord> orderedWords, {
    required String planId,
  }) {
    final ranks = <String, int>{
      for (final word in orderedWords) word.key: planDeckRank(planId, word.key),
    };
    rows.sort((left, right) {
      final byType = left.itemType.compareTo(right.itemType);
      if (byType != 0) {
        return byType;
      }
      return _rankFor(
        left.canonicalWordKey,
        ranks,
        planId,
      ).compareTo(_rankFor(right.canonicalWordKey, ranks, planId));
    });
    return rows;
  }

  int _rankFor(String wordKey, Map<String, int> ranks, String planId) {
    return ranks[wordKey] ?? planDeckRank(planId, wordKey);
  }

  /// Words of [orderedWords] in this plan's fixed random deck order.
  List<CanonicalWord> _rankWordsForPlan(
    List<CanonicalWord> words,
    String planId,
  ) {
    final ranked = List<CanonicalWord>.of(words)
      ..sort(
        (left, right) => planDeckRank(
          planId,
          left.key,
        ).compareTo(planDeckRank(planId, right.key)),
      );
    return ranked;
  }

  Future<List<DailyItemRow>> _selectDayItems(
    String planId,
    String localDate,
  ) async {
    return (_database.select(_database.dailyItems)..where(
          (row) => row.planId.equals(planId) & row.localDate.equals(localDate),
        ))
        .get();
  }

  Future<DailyItemRow> _loadDailyItemRow({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
  }) async {
    final row =
        await (_database.select(_database.dailyItems)..where(
              (item) =>
                  item.planId.equals(planId) &
                  item.localDate.equals(localDate) &
                  item.canonicalWordKey.equals(canonicalWordKey),
            ))
            .getSingleOrNull();
    if (row == null) {
      throw StateError(
        'Daily item not found: $planId/$localDate/$canonicalWordKey',
      );
    }
    return row;
  }

  Future<DailyItem> _writeDailyItemState({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
    required DailyItemsCompanion changes,
  }) async {
    await (_database.update(_database.dailyItems)..where(
          (item) =>
              item.planId.equals(planId) &
              item.localDate.equals(localDate) &
              item.canonicalWordKey.equals(canonicalWordKey),
        ))
        .write(changes);
    return dailyItemFromRow(
      await _loadDailyItemRow(
        planId: planId,
        localDate: localDate,
        canonicalWordKey: canonicalWordKey,
      ),
    );
  }

  Future<int> _countReviews(String planId, String canonicalWordKey) async {
    final count = countAll();
    final query = _database.selectOnly(_database.reviewEvents)
      ..addColumns([count])
      ..where(
        _database.reviewEvents.planId.equals(planId) &
            _database.reviewEvents.canonicalWordKey.equals(canonicalWordKey),
      );
    final row = await query.getSingle();
    return row.read(count) ?? 0;
  }

  Future<bool> _hasLearningMistake(DailyItem item, DateTime answeredAt) async {
    final startOfDay = _clock.startOfLocalDay(item.localDate);
    final query = _database.select(_database.attempts)
      ..where(
        (row) =>
            row.planId.equals(item.planId) &
            row.canonicalWordKey.equals(item.wordId) &
            row.correct.equals(false) &
            row.answeredAt.isBetweenValues(startOfDay, answeredAt),
      )
      ..limit(1);
    return await query.getSingleOrNull() != null;
  }

  List<CanonicalWord> _studyWords(Iterable<CanonicalWord> words) {
    final result = <CanonicalWord>[];
    for (final word in words) {
      final filtered = filterStudyQuestions(word);
      if (filtered.questions.isNotEmpty) {
        result.add(filtered);
      }
    }
    return result;
  }

  Future<bool> _isWordComplete(
    String planId,
    String localDate,
    String canonicalWordKey,
    Set<String> materialIds,
  ) async {
    final words = await _library.findCanonicalWordsByKeys([
      canonicalWordKey,
    ], materialIds: materialIds);
    if (words.isEmpty) {
      return false;
    }
    final studyQuestions = filterStudyQuestions(words.single).questions;
    if (studyQuestions.isEmpty) return false;
    final progress =
        await (_database.select(_database.questionProgress)..where(
              (row) =>
                  row.planId.equals(planId) &
                  row.localDate.equals(localDate) &
                  row.canonicalWordKey.equals(canonicalWordKey),
            ))
            .get();
    final passed = progress.map((row) => row.canonicalQuestionKey).toSet();
    return studyQuestions.every((question) => passed.contains(question.id));
  }

  LearningQuestionType? _supportedQuestionType(String value) {
    const supported = {
      LearningQuestionType.choice,
      LearningQuestionType.fillBlank,
      LearningQuestionType.dictation,
    };
    for (final type in supported) {
      if (type.jsonValue == value) return type;
    }
    return null;
  }

  Future<LearningQuestion?> _loadCanonicalQuestion(
    String canonicalWordKey,
    String canonicalQuestionKey,
  ) async {
    final row =
        await (_database.select(_database.canonicalQuestions)..where(
              (question) =>
                  question.canonicalWordKey.equals(canonicalWordKey) &
                  question.key.equals(canonicalQuestionKey),
            ))
            .getSingleOrNull();
    if (row == null) {
      return null;
    }
    final type = _supportedQuestionType(row.type);
    if (type == null) {
      return null;
    }
    final options = _stringList(row.optionsJson);
    return LearningQuestion(
      id: row.key,
      wordId: row.canonicalWordKey,
      type: type,
      formKey: row.formKey,
      stem: row.stem,
      options: options,
      optionWords: optionWordsFromJson(
        row.optionWordsJson,
        optionsLength: options.length,
      ),
      answers: _stringList(row.answersJson),
      explanation: row.explanation,
      caseSensitive: row.caseSensitive,
    );
  }

  DailyItemRow _dayItem({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
    required DailyItemType itemType,
    required DateTime now,
  }) {
    return dailyItemToRow(
      DailyItem(
        planId: planId,
        localDate: localDate,
        canonicalWordKey: canonicalWordKey,
        itemType: itemType,
        status: DailyItemStatus.pending,
        createdAt: now,
      ),
    );
  }

  StudyDay _toStudyDay({
    required String planId,
    required String localDate,
    required List<DailyItemRow> rows,
    required Map<String, CanonicalWord> wordsByKey,
    required Map<String, LearningCard> cardsByKey,
  }) {
    final newItems = <DailyStudyItemView>[];
    final reviewItems = <DailyStudyItemView>[];

    for (final row in rows) {
      final word = wordsByKey[row.canonicalWordKey];
      final card = cardsByKey[row.canonicalWordKey];
      if (word == null || card == null) {
        continue;
      }
      final view = DailyStudyItemView(
        item: dailyItemFromRow(row),
        word: word,
        card: card,
      );
      if (view.item.itemType == DailyItemType.newItem) {
        newItems.add(view);
      } else {
        reviewItems.add(view);
      }
    }

    return StudyDay(
      planId: planId,
      localDate: localDate,
      newItems: newItems,
      reviewItems: reviewItems,
    );
  }

  ReviewEventRow _toRow(ReviewEvent event) {
    return ReviewEventRow(
      id: event.id,
      planId: event.planId,
      canonicalWordKey: event.wordId,
      rating: event.rating.wire,
      reviewedAt: event.reviewedAt,
      algorithmVersion: event.algorithmVersion,
      elapsedDays: event.elapsedDays,
      scheduledDays: event.scheduledDays,
      stability: event.stability,
      difficulty: event.difficulty,
      cardPhase: event.cardPhase.wire,
      learningStepIndex: event.learningStepIndex,
      reps: event.reps,
      lapses: event.lapses,
      totalReviews: event.totalReviews,
    );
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

  LearningAttempt _attemptFromRow(AttemptRow row) {
    final decoded = jsonDecode(row.answerJson);
    if (decoded is! Map) {
      throw StateError('Persisted answer is not a JSON object.');
    }
    return LearningAttempt(
      id: row.id,
      planId: row.planId,
      canonicalWordKey: row.canonicalWordKey,
      canonicalQuestionKey: row.canonicalQuestionKey,
      answeredAt: row.answeredAt.toUtc(),
      answer: Map<String, Object?>.from(decoded),
      correct: row.correct,
    );
  }

  Future<LearningPlan> _planFromRow(LearningPlanRow row) async {
    return LearningPlan(
      id: row.id,
      languageCode: normalizeLanguageCode(row.languageCode),
      materialIds: await _library.materialIdsForPlan(row.id),
      dailyNewCount: row.dailyNewCount,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  List<String> _stringList(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! List || decoded.any((value) => value is! String)) {
      throw StateError('Expected a persisted JSON string array.');
    }
    return decoded.cast<String>().toList(growable: false);
  }

  Future<String?> _wrongOptionDefinition(
    LearningQuestion question,
    GradeResult grade, {
    required String languageCode,
    required int? optionIndex,
  }) async {
    if (grade.correct ||
        question.type != LearningQuestionType.choice ||
        optionIndex == null ||
        !isEnglishOption(grade.userAnswer)) {
      return null;
    }
    if (question is EnglishMeaningChoice) {
      return question.optionDefinitions[optionIndex];
    }

    final matches = await _library.findCanonicalWordsByHeadwords(
      languageCode: languageCode,
      headwords: [grade.userAnswer],
    );
    final definitions = {
      for (final word in matches)
        ...word.definitions.map((definition) => definition.trim()),
    }..remove('');
    return definitions.isEmpty ? null : definitions.take(3).join('；');
  }

  String _answerJson(
    LearningQuestion question,
    String? answerText,
    int? optionIndex,
  ) {
    final index = optionIndex;
    if (question.type == LearningQuestionType.choice && index != null) {
      return jsonEncode({'optionIndex': index});
    }
    return jsonEncode({'text': answerText ?? ''});
  }
}

/// Top-level so the isolate closure cannot capture the repository (and its
/// database) through the enclosing context chain.
Future<List<LearningCard>> _replayCardsInIsolate(List<ReviewEvent> events) {
  return Isolate.run(() => LocalCardStateStore.replayEvents(events));
}
