import 'backup_codec.dart';
import 'canonical_words.dart';
import 'learning_errors.dart';
import 'learning_models.dart';

const String _builtinSourceId = 'builtin.sample.en.a1';

/// The user-selected strategy for restoring a complete learning backup.
enum RestoreMode { replaceAll, mergeKeepLocal, mergeUseBackup, mergeRecords }

/// Snapshot of every local learning record needed by the restore planner.
class LocalLearningSnapshot {
  const LocalLearningSnapshot({
    required this.sources,
    required this.plan,
    required this.reviewEvents,
    required this.attempts,
    required this.dailyItems,
    required this.questionProgress,
  });

  final List<LearningPack> sources;
  final LearningPlan? plan;
  final List<ReviewEvent> reviewEvents;
  final List<LearningAttempt> attempts;
  final List<DailyItem> dailyItems;
  final List<LearningQuestionProgress> questionProgress;
}

/// Pure, validated output of a restore planning pass.
class RestorePlan {
  RestorePlan({
    required Map<String, String> planIdMapping,
    required List<LearningPack> sources,
    required List<CanonicalWord> canonicalWords,
    required this.finalPlan,
    required List<ReviewEvent> reviewEvents,
    required List<LearningAttempt> attempts,
    required List<DailyItem> dailyItems,
    required List<LearningQuestionProgress> questionProgress,
    List<String> notices = const [],
  }) : planIdMapping = Map<String, String>.unmodifiable(planIdMapping),
       sources = List<LearningPack>.unmodifiable(sources),
       canonicalWords = List<CanonicalWord>.unmodifiable(canonicalWords),
       reviewEvents = List<ReviewEvent>.unmodifiable(reviewEvents),
       attempts = List<LearningAttempt>.unmodifiable(attempts),
       dailyItems = List<DailyItem>.unmodifiable(dailyItems),
       questionProgress = List<LearningQuestionProgress>.unmodifiable(
         questionProgress,
       ),
       notices = List<String>.unmodifiable(notices);

  final Map<String, String> planIdMapping;
  final List<LearningPack> sources;
  final List<CanonicalWord> canonicalWords;
  final LearningPlan? finalPlan;
  final List<ReviewEvent> reviewEvents;
  final List<LearningAttempt> attempts;
  final List<DailyItem> dailyItems;
  final List<LearningQuestionProgress> questionProgress;
  final List<String> notices;

  String? get selectedPlanId => finalPlan?.id;
}

/// Plans a restore without reading or writing the database.
///
/// Canonical words are always rebuilt from the selected sources with the v3
/// three-component identity (language, headword, sense key), and every
/// question signature includes its form key, so merged sources share one card
/// stream per sense and one progress stream per form question.
RestorePlan buildRestorePlan({
  required LearningBackup incoming,
  required LocalLearningSnapshot local,
  required RestoreMode mode,
}) {
  // Validate the entire incoming file before selecting any records.
  encodeLearningBackup(incoming);
  _validateLocalSnapshot(local);

  final sources = _selectSources(
    local: local.sources,
    incoming: incoming.sources,
    mode: mode,
  );
  final canonicalWords = _canonicalWords(sources);
  final incomingCarriesContent = _backupCarriesContent(incoming);
  final preserveLocalStudy = incoming.plan == null && incomingCarriesContent;
  // A plan-less content import keeps the local plan row, but a replace import
  // removes its material links. Preserve the still-existing local selections
  // so the restored content does not silently clear the study scope.
  final finalPlan = _selectPlan(
    local: local,
    incoming: incoming,
    incomingCarriesContent: incomingCarriesContent,
    mode: mode,
  );
  final finalPlanMaterialIds = finalPlan == null
      ? const <String>[]
      : finalPlan.materialIds
            .where({for (final source in sources) source.id}.contains)
            .toList(growable: false);
  final reconciledPlan = finalPlan == null
      ? null
      : LearningPlan(
          id: finalPlan.id,
          languageCode: finalPlan.languageCode,
          materialIds: finalPlanMaterialIds,
          dailyNewCount: finalPlan.dailyNewCount,
          createdAt: finalPlan.createdAt,
          updatedAt: finalPlan.updatedAt,
        );
  final notices = <String>[];

  final planIdMapping = <String, String>{};
  if (reconciledPlan != null) {
    if (local.plan != null &&
        (mode != RestoreMode.replaceAll || preserveLocalStudy)) {
      planIdMapping[local.plan!.id] = reconciledPlan.id;
    }
    if (incoming.plan != null) {
      planIdMapping[incoming.plan!.id] = reconciledPlan.id;
    }
  }

  final includeLocalRecords =
      mode != RestoreMode.replaceAll || preserveLocalStudy;
  final reviewEvents = reconciledPlan == null
      ? const <ReviewEvent>[]
      : _mergeReviewEvents(
          local: includeLocalRecords ? local.reviewEvents : const [],
          incoming: incoming.reviewEvents,
          finalPlanId: reconciledPlan.id,
          mode: mode,
        );
  final attempts = reconciledPlan == null
      ? const <LearningAttempt>[]
      : _mergeAttempts(
          local: includeLocalRecords ? local.attempts : const [],
          incoming: incoming.attempts,
          finalPlanId: reconciledPlan.id,
          mode: mode,
        );
  final mergedDailyItems = reconciledPlan == null
      ? const <DailyItem>[]
      : _mergeDailyItems(
          local: includeLocalRecords ? local.dailyItems : const [],
          incoming: incoming.dailyItems,
          finalPlanId: reconciledPlan.id,
          mode: mode,
        );
  final mergedProgress = reconciledPlan == null
      ? const <LearningQuestionProgress>[]
      : _mergeQuestionProgress(
          local: includeLocalRecords ? local.questionProgress : const [],
          incoming: incoming.questionProgress,
          finalPlanId: reconciledPlan.id,
          mode: mode,
        );
  final dailyItems = _recomputeDailyItemCompletion(
    dailyItems: mergedDailyItems,
    questionProgress: mergedProgress,
    canonicalWords: canonicalWords,
  );

  final validated = LearningBackup(
    createdAt: incoming.createdAt,
    appVersion: incoming.appVersion,
    sources: sources,
    canonicalWords: canonicalWords,
    plan: reconciledPlan,
    reviewEvents: reviewEvents,
    attempts: attempts,
    dailyItems: dailyItems,
    questionProgress: mergedProgress,
  );
  encodeLearningBackup(validated);

  return RestorePlan(
    planIdMapping: planIdMapping,
    sources: sources,
    canonicalWords: canonicalWords,
    finalPlan: reconciledPlan,
    reviewEvents: reviewEvents,
    attempts: attempts,
    dailyItems: dailyItems,
    questionProgress: mergedProgress,
    notices: notices,
  );
}

/// A plan-less backup still carries the caller's intent when it ships
/// content: those imports preserve the local plan. A fully empty backup is
/// an explicit wipe and clears it.
bool _backupCarriesContent(LearningBackup backup) =>
    backup.sources.isNotEmpty ||
    backup.reviewEvents.isNotEmpty ||
    backup.attempts.isNotEmpty ||
    backup.dailyItems.isNotEmpty ||
    backup.questionProgress.isNotEmpty;

LearningPlan? _selectPlan({
  required LocalLearningSnapshot local,
  required LearningBackup incoming,
  required bool incomingCarriesContent,
  required RestoreMode mode,
}) {
  return switch (mode) {
    RestoreMode.replaceAll || RestoreMode.mergeUseBackup =>
      incoming.plan ?? (incomingCarriesContent ? local.plan : null),
    RestoreMode.mergeKeepLocal => local.plan,
    RestoreMode.mergeRecords => local.plan ?? incoming.plan,
  };
}

List<LearningPack> _selectSources({
  required List<LearningPack> local,
  required List<LearningPack> incoming,
  required RestoreMode mode,
}) {
  final selected = <String, LearningPack>{};
  void addAll(Iterable<LearningPack> sources, {bool overwrite = false}) {
    for (final source in sources) {
      if (overwrite) {
        selected[source.id] = source;
      } else {
        selected.putIfAbsent(source.id, () => source);
      }
    }
  }

  switch (mode) {
    case RestoreMode.replaceAll:
      addAll(incoming, overwrite: true);
    case RestoreMode.mergeKeepLocal:
      addAll(local);
      addAll(incoming);
    case RestoreMode.mergeUseBackup:
      addAll(incoming);
      addAll(local);
    case RestoreMode.mergeRecords:
      addAll(local);
      addAll(incoming);
  }
  final values = selected.values.toList(growable: false);
  return [
    ...values.where((source) => source.id == _builtinSourceId),
    ...values.where((source) => source.id != _builtinSourceId),
  ];
}

List<CanonicalWord> _canonicalWords(List<LearningPack> sources) {
  return buildCanonicalWords([
    for (final source in sources)
      for (final word in source.words)
        SourceWord(
          packId: source.id,
          languageCode: source.language.code,
          word: word,
        ),
  ]);
}

List<ReviewEvent> _mergeReviewEvents({
  required List<ReviewEvent> local,
  required List<ReviewEvent> incoming,
  required String finalPlanId,
  required RestoreMode mode,
}) {
  final ordered = mode == RestoreMode.mergeUseBackup
      ? [...incoming, ...local]
      : [...local, ...incoming];
  final byId = <String, ReviewEvent>{};
  for (final event in ordered) {
    byId.putIfAbsent(
      event.id,
      () => ReviewEvent(
        id: event.id,
        planId: finalPlanId,
        canonicalWordKey: event.canonicalWordKey,
        rating: event.rating,
        reviewedAt: event.reviewedAt,
        algorithmVersion: event.algorithmVersion,
        elapsedDays: event.elapsedDays,
        scheduledDays: event.scheduledDays,
        stability: event.stability,
        difficulty: event.difficulty,
        cardPhase: event.cardPhase,
        learningStepIndex: event.learningStepIndex,
        reps: event.reps,
        lapses: event.lapses,
        totalReviews: event.totalReviews,
      ),
    );
  }
  final events = byId.values.toList(growable: false);
  events.sort((left, right) {
    final byTime = left.reviewedAt.toUtc().compareTo(right.reviewedAt.toUtc());
    return byTime != 0 ? byTime : left.id.compareTo(right.id);
  });
  return events;
}

List<LearningAttempt> _mergeAttempts({
  required List<LearningAttempt> local,
  required List<LearningAttempt> incoming,
  required String finalPlanId,
  required RestoreMode mode,
}) {
  final ordered = mode == RestoreMode.mergeUseBackup
      ? [...incoming, ...local]
      : [...local, ...incoming];
  final byId = <String, LearningAttempt>{};
  for (final attempt in ordered) {
    byId.putIfAbsent(
      attempt.id,
      () => LearningAttempt(
        id: attempt.id,
        planId: finalPlanId,
        canonicalWordKey: attempt.canonicalWordKey,
        canonicalQuestionKey: attempt.canonicalQuestionKey,
        answeredAt: attempt.answeredAt,
        answer: attempt.answer,
        correct: attempt.correct,
      ),
    );
  }
  final attempts = byId.values.toList(growable: false);
  attempts.sort((left, right) {
    final byTime = left.answeredAt.toUtc().compareTo(right.answeredAt.toUtc());
    return byTime != 0 ? byTime : left.id.compareTo(right.id);
  });
  return attempts;
}

List<DailyItem> _mergeDailyItems({
  required List<DailyItem> local,
  required List<DailyItem> incoming,
  required String finalPlanId,
  required RestoreMode mode,
}) {
  final ordered = mode == RestoreMode.mergeUseBackup
      ? [...incoming, ...local]
      : [...local, ...incoming];
  final byKey = <String, DailyItem>{};
  for (final item in ordered) {
    final rewritten = DailyItem(
      planId: finalPlanId,
      localDate: item.localDate,
      canonicalWordKey: item.canonicalWordKey,
      itemType: item.itemType,
      status: item.status,
      ratedAt: item.ratedAt,
      learningStage: item.learningStage,
      learningCorrectCount: item.learningCorrectCount,
      learningWrongStreak: item.learningWrongStreak,
      learningRelearnCount: item.learningRelearnCount,
      learningDictationPassedAt: item.learningDictationPassedAt,
      reviewDictationQuestionKey: item.reviewDictationQuestionKey,
      reviewOtherQuestionKey: item.reviewOtherQuestionKey,
      reviewDictationPassedAt: item.reviewDictationPassedAt,
      reviewOtherPassedAt: item.reviewOtherPassedAt,
      reviewWrongCount: item.reviewWrongCount,
      createdAt: item.createdAt,
    );
    final key =
        '$finalPlanId\u0000${item.localDate}\u0000${item.canonicalWordKey}';
    final existing = byKey[key];
    byKey[key] = existing == null
        ? rewritten
        : mode == RestoreMode.mergeRecords
        ? _mergeDailyItem(existing, rewritten)
        : existing;
  }
  final items = byKey.values.toList(growable: false);
  items.sort((left, right) {
    final byDate = left.localDate.compareTo(right.localDate);
    if (byDate != 0) return byDate;
    return left.canonicalWordKey.compareTo(right.canonicalWordKey);
  });
  return items;
}

DailyItem _mergeDailyItem(DailyItem left, DailyItem right) {
  // Keep one source record intact. Field-wise max/coalesce can create a state
  // that no device ever observed, such as a question key paired with another
  // source's pass time. The legacy ratedAt marker is not structural state: it
  // must survive whichever record wins so completion never appends a second
  // review event. Ties retain the existing record for deterministic precedence.
  final winner = _dailyItemOutranks(right, left) ? right : left;
  final ratedAt = _earliestDateTime(left.ratedAt, right.ratedAt);
  if (winner.ratedAt?.toUtc() == ratedAt?.toUtc()) {
    return winner;
  }
  return DailyItem(
    planId: winner.planId,
    localDate: winner.localDate,
    canonicalWordKey: winner.canonicalWordKey,
    itemType: winner.itemType,
    status: winner.status,
    ratedAt: ratedAt,
    learningStage: winner.learningStage,
    learningCorrectCount: winner.learningCorrectCount,
    learningWrongStreak: winner.learningWrongStreak,
    learningRelearnCount: winner.learningRelearnCount,
    learningDictationPassedAt: winner.learningDictationPassedAt,
    reviewDictationQuestionKey: winner.reviewDictationQuestionKey,
    reviewOtherQuestionKey: winner.reviewOtherQuestionKey,
    reviewDictationPassedAt: winner.reviewDictationPassedAt,
    reviewOtherPassedAt: winner.reviewOtherPassedAt,
    reviewWrongCount: winner.reviewWrongCount,
    createdAt: winner.createdAt,
  );
}

bool _dailyItemOutranks(DailyItem candidate, DailyItem current) {
  final candidateDone = candidate.status == DailyItemStatus.done;
  final currentDone = current.status == DailyItemStatus.done;
  if (candidateDone != currentDone) return candidateDone;

  final candidateProgress = _dailyItemProgress(candidate);
  final currentProgress = _dailyItemProgress(current);
  if (candidateProgress != currentProgress) {
    return candidateProgress > currentProgress;
  }

  final candidateStage = _learningStageProgress(candidate.learningStage);
  final currentStage = _learningStageProgress(current.learningStage);
  if (candidateStage != currentStage) return candidateStage > currentStage;

  final candidateKeys = _selectedReviewKeyCount(candidate);
  final currentKeys = _selectedReviewKeyCount(current);
  return candidateKeys > currentKeys;
}

int _dailyItemProgress(DailyItem item) => switch (item.itemType) {
  DailyItemType.newItem =>
    item.learningCorrectCount * 2 +
        (item.learningDictationPassedAt == null ? 0 : 1),
  DailyItemType.review =>
    (item.reviewDictationPassedAt == null ? 0 : 1) +
        (item.reviewOtherPassedAt == null ? 0 : 1),
};

int _learningStageProgress(LearningWordStage stage) => switch (stage) {
  LearningWordStage.card => 0,
  LearningWordStage.initialCheck => 1,
  LearningWordStage.afterInitialCheck => 2,
  LearningWordStage.practice => 3,
  LearningWordStage.relearn => 4,
};

int _selectedReviewKeyCount(DailyItem item) =>
    (item.reviewDictationQuestionKey == null ? 0 : 1) +
    (item.reviewOtherQuestionKey == null ? 0 : 1);

List<LearningQuestionProgress> _mergeQuestionProgress({
  required List<LearningQuestionProgress> local,
  required List<LearningQuestionProgress> incoming,
  required String finalPlanId,
  required RestoreMode mode,
}) {
  final ordered = mode == RestoreMode.mergeUseBackup
      ? [...incoming, ...local]
      : [...local, ...incoming];
  final byKey = <String, LearningQuestionProgress>{};
  for (final progress in ordered) {
    final key =
        '$finalPlanId\u0000${progress.localDate}\u0000'
        '${progress.canonicalWordKey}\u0000${progress.canonicalQuestionKey}';
    final rewritten = LearningQuestionProgress(
      planId: finalPlanId,
      localDate: progress.localDate,
      canonicalWordKey: progress.canonicalWordKey,
      canonicalQuestionKey: progress.canonicalQuestionKey,
      passedAt: progress.passedAt,
    );
    final existing = byKey[key];
    if (existing == null) {
      byKey[key] = rewritten;
    } else if (mode == RestoreMode.mergeRecords &&
        rewritten.passedAt.toUtc().isBefore(existing.passedAt.toUtc())) {
      byKey[key] = rewritten;
    }
  }
  final progress = byKey.values.toList(growable: false);
  progress.sort((left, right) {
    final byDate = left.localDate.compareTo(right.localDate);
    if (byDate != 0) return byDate;
    final byWord = left.canonicalWordKey.compareTo(right.canonicalWordKey);
    return byWord != 0
        ? byWord
        : left.canonicalQuestionKey.compareTo(right.canonicalQuestionKey);
  });
  return progress;
}

List<DailyItem> _recomputeDailyItemCompletion({
  required List<DailyItem> dailyItems,
  required List<LearningQuestionProgress> questionProgress,
  required List<CanonicalWord> canonicalWords,
}) {
  final questionsByWord = <String, Set<String>>{
    for (final word in canonicalWords)
      word.key: word.questions.map((question) => question.id).toSet(),
  };
  final passedByItem = <String, Map<String, DateTime>>{};
  for (final progress in questionProgress) {
    final key =
        '${progress.planId}\u0000${progress.localDate}\u0000'
        '${progress.canonicalWordKey}';
    final passed = passedByItem.putIfAbsent(key, () => <String, DateTime>{});
    final existing = passed[progress.canonicalQuestionKey];
    if (existing == null || progress.passedAt.isBefore(existing)) {
      passed[progress.canonicalQuestionKey] = progress.passedAt;
    }
  }

  return dailyItems
      .map((item) {
        final required = questionsByWord[item.canonicalWordKey];
        if (required == null || required.isEmpty) {
          return item;
        }
        if (_hasTwoPhaseState(item)) {
          return item;
        }
        final key =
            '${item.planId}\u0000${item.localDate}\u0000'
            '${item.canonicalWordKey}';
        final passed = passedByItem[key] ?? const <String, DateTime>{};
        final complete = required.every(passed.containsKey);
        if (!complete) {
          return DailyItem(
            planId: item.planId,
            localDate: item.localDate,
            canonicalWordKey: item.canonicalWordKey,
            itemType: item.itemType,
            status: DailyItemStatus.pending,
            ratedAt: item.ratedAt,
            learningStage: item.learningStage,
            learningCorrectCount: item.learningCorrectCount,
            learningWrongStreak: item.learningWrongStreak,
            learningRelearnCount: item.learningRelearnCount,
            learningDictationPassedAt: item.learningDictationPassedAt,
            reviewDictationQuestionKey: item.reviewDictationQuestionKey,
            reviewOtherQuestionKey: item.reviewOtherQuestionKey,
            reviewDictationPassedAt: item.reviewDictationPassedAt,
            reviewOtherPassedAt: item.reviewOtherPassedAt,
            reviewWrongCount: item.reviewWrongCount,
            createdAt: item.createdAt,
          );
        }
        final passedAt = [for (final question in required) passed[question]!]
          ..sort();
        return DailyItem(
          planId: item.planId,
          localDate: item.localDate,
          canonicalWordKey: item.canonicalWordKey,
          itemType: item.itemType,
          status: DailyItemStatus.done,
          ratedAt: _earliestDateTime(item.ratedAt, passedAt.first),
          learningStage: item.learningStage,
          learningCorrectCount: item.learningCorrectCount,
          learningWrongStreak: item.learningWrongStreak,
          learningRelearnCount: item.learningRelearnCount,
          learningDictationPassedAt: item.learningDictationPassedAt,
          reviewDictationQuestionKey: item.reviewDictationQuestionKey,
          reviewOtherQuestionKey: item.reviewOtherQuestionKey,
          reviewDictationPassedAt: item.reviewDictationPassedAt,
          reviewOtherPassedAt: item.reviewOtherPassedAt,
          reviewWrongCount: item.reviewWrongCount,
          createdAt: item.createdAt,
        );
      })
      .toList(growable: false);
}

bool _hasTwoPhaseState(DailyItem item) =>
    item.status == DailyItemStatus.done ||
    item.ratedAt != null ||
    item.learningStage != LearningWordStage.card ||
    item.learningCorrectCount != 0 ||
    item.learningWrongStreak != 0 ||
    item.learningRelearnCount != 0 ||
    item.learningDictationPassedAt != null ||
    item.reviewDictationQuestionKey != null ||
    item.reviewOtherQuestionKey != null ||
    item.reviewDictationPassedAt != null ||
    item.reviewOtherPassedAt != null ||
    item.reviewWrongCount != 0;

DateTime? _earliestDateTime(DateTime? left, DateTime? right) {
  if (left == null) return right;
  if (right == null) return left;
  return left.toUtc().isBefore(right.toUtc()) ? left : right;
}

void _validateLocalSnapshot(LocalLearningSnapshot local) {
  final sourceIds = <String>{};
  for (var index = 0; index < local.sources.length; index++) {
    if (!sourceIds.add(local.sources[index].id)) {
      throw LearningFormatException([
        LearningValidationError(
          path: 'local.sources[$index].id',
          message: 'Duplicate local source ID.',
        ),
      ]);
    }
  }

  final plan = local.plan;
  void validateRecordPlan(String planId, String path) {
    if (plan == null) {
      throw LearningFormatException([
        LearningValidationError(
          path: path,
          message: 'Local record references a missing plan.',
        ),
      ]);
    }
    if (plan.id != planId) {
      throw LearningFormatException([
        LearningValidationError(
          path: path,
          message: 'Local record must reference the single local plan.',
        ),
      ]);
    }
  }

  for (var index = 0; index < local.reviewEvents.length; index++) {
    validateRecordPlan(
      local.reviewEvents[index].planId,
      'local.reviewEvents[$index].planId',
    );
  }
  for (var index = 0; index < local.attempts.length; index++) {
    validateRecordPlan(
      local.attempts[index].planId,
      'local.attempts[$index].planId',
    );
  }
  for (var index = 0; index < local.dailyItems.length; index++) {
    validateRecordPlan(
      local.dailyItems[index].planId,
      'local.dailyItems[$index].planId',
    );
  }
  for (var index = 0; index < local.questionProgress.length; index++) {
    validateRecordPlan(
      local.questionProgress[index].planId,
      'local.questionProgress[$index].planId',
    );
  }
}
