import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart';

import '../../../core/app_info.dart';
import '../../../core/db/app_database.dart';
import '../../../core/io/device_file_gateway.dart';
import '../domain/backup_codec.dart';
import '../domain/canonical_words.dart';
import '../domain/config_transfer.dart';
import '../domain/content_codec.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import '../domain/learning_reminder.dart';
import '../domain/merge_planner.dart';
import 'learning_language_repository.dart';
import 'learning_library_repository.dart';
import 'learning_mappers.dart';
import 'learning_reminder_repository.dart';
import 'study_repository.dart';

/// Source-level outcome of one learning category restore.
class LearningRestoreSummary {
  LearningRestoreSummary({
    required this.importedCount,
    required this.replacedCount,
    required this.skippedCount,
    this.removedCount = 0,
    this.changed = false,
    List<String> warnings = const [],
  }) : warnings = List<String>.unmodifiable(warnings);

  final int importedCount;
  final int replacedCount;
  final int removedCount;
  final int skippedCount;

  /// True when the restore changed any learning state, including sources,
  /// plan, progress, attempts, or the daily queue.
  final bool changed;
  final List<String> warnings;
}

/// Shares complete local learning backups and restores them transactionally.
class LearningBackupService {
  LearningBackupService({
    required AppDatabase database,
    required this._gateway,
    StudyRepository? studyRepository,
    LearningClock? clock,
    this._appVersion = defaultAppVersion,
  }) : _database = database,
       _study = studyRepository ?? StudyRepository(database),
       _clock = clock ?? const SystemLearningClock();

  /// Version written by the current application build.
  static const String defaultAppVersion = appVersion;

  final AppDatabase _database;
  final DeviceFileGateway _gateway;
  final StudyRepository _study;
  final LearningClock _clock;
  final String _appVersion;

  /// Picks and validates one complete backup without writing any local data.
  ///
  /// Returns null when the platform picker is cancelled. Decoding and validation
  /// run in a background isolate; [LearningFormatException] reports the exact
  /// path of the first validation failure.
  Future<LearningBackup?> pickBackup() async {
    final picked = await _gateway.pickJsonFile();
    if (picked == null) {
      return null;
    }
    if (picked.bytes.length > maxLearningBackupBytes) {
      throw const LearningFormatException([
        LearningValidationError(
          path: r'$',
          message: 'The backup file must not exceed 100 MiB.',
        ),
      ]);
    }

    final bytes = picked.bytes;
    return Isolate.run(() {
      final source = _decodeUtf8Backup(bytes);
      return decodeLearningBackup(source);
    });
  }

  /// Captures every v3 learning table, encodes it, and opens the share sheet.
  ///
  /// Card projections are intentionally excluded because they are derived from
  /// review events. Canonical words are derived from the stored sources.
  Future<Uint8List> exportBackup({required DateTime now}) async {
    final source = await buildBackup(now: now, includeFullCatalog: true);
    final bytes = Uint8List.fromList(utf8.encode(source));
    await _gateway.shareFile(
      fileName: _fileName('langrage-learning-backup', now.toUtc()),
      bytes: bytes,
    );
    return bytes;
  }

  /// Builds backup JSON without opening the share sheet.
  ///
  /// A null [packIds] selects every source. Otherwise only the listed sources
  /// are exported, and progress is retained only for canonical words that at
  /// least one selected source contributes. The current plan is configuration
  /// rather than progress, so it is retained whenever a selected source covers
  /// the plan's language even when [includeProgress] is false.
  ///
  /// [includeFullCatalog] is enabled by the standalone complete backup. Unified
  /// transfer exports leave it false because language catalog data is a separate
  /// transfer category.
  Future<String> buildBackup({
    required DateTime now,
    Set<String>? packIds,
    bool includeProgress = true,
    bool includeFullCatalog = false,
  }) async {
    final createdAt = now.toUtc();
    final snapshot = await _database.transaction(_readLocalSnapshot);
    final selectedSources = packIds == null
        ? snapshot.sources
        : [
            for (final source in snapshot.sources)
              if (packIds.contains(source.id)) source,
          ];
    final canonicalWords = _canonicalWords(selectedSources);
    final selectedWordKeys = {for (final word in canonicalWords) word.key};
    final allWordKeys = {
      for (final word in _canonicalWords(snapshot.sources)) word.key,
    };
    final completeBackup = packIds == null;
    bool includeHistoryWord(String wordKey) =>
        selectedWordKeys.contains(wordKey) ||
        (completeBackup && !allWordKeys.contains(wordKey));
    final selectedLanguages = {
      for (final source in selectedSources)
        normalizeLanguageCode(source.language.code),
    };
    final currentPlan = snapshot.plan;
    final selectedMaterialIds = {
      for (final source in selectedSources) source.id,
    };
    final plan = currentPlan == null
        ? null
        : completeBackup
        ? currentPlan.copyWith(
            materialIds: [
              for (final materialId in currentPlan.materialIds)
                if (selectedMaterialIds.contains(materialId)) materialId,
            ],
          )
        : selectedLanguages.contains(
                normalizeLanguageCode(currentPlan.languageCode),
              ) &&
              currentPlan.materialIds.every(selectedMaterialIds.contains)
        ? currentPlan
        : null;
    final includeRecords = includeProgress && plan != null;
    final reviewEvents = includeRecords
        ? [
            for (final event in snapshot.reviewEvents)
              if (event.planId == plan.id &&
                  includeHistoryWord(event.canonicalWordKey))
                event,
          ]
        : const <ReviewEvent>[];
    final attempts = includeRecords
        ? [
            for (final attempt in snapshot.attempts)
              if (attempt.planId == plan.id &&
                  selectedWordKeys.contains(attempt.canonicalWordKey))
                attempt,
          ]
        : const <LearningAttempt>[];
    final dailyItems = includeRecords
        ? [
            for (final item in snapshot.dailyItems)
              if (item.planId == plan.id &&
                  includeHistoryWord(item.canonicalWordKey))
                item,
          ]
        : const <DailyItem>[];
    final questionProgress = includeRecords
        ? [
            for (final progress in snapshot.questionProgress)
              if (progress.planId == plan.id &&
                  selectedWordKeys.contains(progress.canonicalWordKey))
                progress,
          ]
        : const <LearningQuestionProgress>[];

    final masteredRows = await _database.select(_database.masteredWords).get();
    final masteredWords = [
      for (final row in masteredRows)
        if (selectedWordKeys.contains(row.canonicalWordKey))
          MasteredWordEntry(
            canonicalWordKey: row.canonicalWordKey,
            languageCode: row.languageCode,
            masteredAt: row.masteredAt.toUtc(),
          ),
    ];
    final catalog = LearningLanguageRepository(_database, clock: _clock);
    final catalogLanguages = includeFullCatalog
        ? await catalog.listLanguages()
        : const <LearningLanguage>[];
    final reminderConfig = await LearningReminderRepository(
      _database,
      clock: _clock,
    ).loadConfig();

    final backup = LearningBackup(
      createdAt: createdAt,
      appVersion: _appVersion,
      sources: selectedSources,
      canonicalWords: canonicalWords,
      plan: plan,
      reviewEvents: reviewEvents,
      attempts: attempts,
      dailyItems: dailyItems,
      questionProgress: questionProgress,
      languages: catalogLanguages,
      masteredWords: masteredWords,
      reminder: LearningReminderConfig(
        enabled: reminderConfig.enabled,
        minuteOfDay: reminderConfig.minuteOfDay,
        updatedAt: reminderConfig.updatedAt ?? createdAt,
      ),
    );
    return await Isolate.run(() => encodeLearningBackup(backup));
  }

  /// Applies a learning category using the unified transfer conflict mode.
  ///
  /// Returns source-level counts for the category result card. The underlying
  /// restore still commits planning, writes, canonical rebuild, and card replay
  /// as one learning-category transaction.
  Future<LearningRestoreSummary> restoreLearning({
    required LearningBackup backup,
    required TransferConflictMode mode,
  }) async {
    final outcome = await _restore(
      backup: backup,
      mode: switch (mode) {
        TransferConflictMode.mergeKeepLocal => RestoreMode.mergeKeepLocal,
        TransferConflictMode.mergeUseImport => RestoreMode.mergeUseBackup,
        TransferConflictMode.replaceCategory => RestoreMode.replaceAll,
      },
    );
    return outcome.summary;
  }

  /// Applies [backup] with [mode] as one database transaction.
  ///
  /// The planning pass, all writes, canonical rebuild, and deterministic card
  /// replay happen in the same transaction. Any validation or write/replay
  /// failure rolls back the entire restore and leaves the prior library
  /// untouched.
  Future<List<String>> restore({
    required LearningBackup backup,
    required RestoreMode mode,
  }) async {
    final outcome = await _restore(backup: backup, mode: mode);
    return outcome.notices;
  }

  Future<_LearningRestoreOutcome> _restore({
    required LearningBackup backup,
    required RestoreMode mode,
  }) async {
    final normalized = await _normalizeBackupInIsolate(backup);
    final now = _clock.nowUtc();

    return _database.transaction(() async {
      final local = await _readLocalSnapshot();
      final plan = await _buildRestorePlanInIsolate(
        incoming: normalized,
        local: local,
        mode: mode,
      );
      final summary = _summarizeRestoreSources(
        local: local.sources,
        incoming: normalized.sources,
        mode: mode,
        warnings: plan.notices,
        stateChanged: _restorePlanChangesState(local, plan),
      );
      final existingSources = await _database
          .select(_database.learningPacks)
          .get();

      await _clearLearningData();
      await _writeRestorePlan(
        plan,
        existingSources: existingSources,
        now: now,
        backup: normalized,
      );
      await _database
          .into(_database.learningReminderSettings)
          .insertOnConflictUpdate(
            LearningReminderSettingsCompanion.insert(
              id: 'current',
              enabled: Value(normalized.reminder.enabled),
              minuteOfDay: Value(normalized.reminder.minuteOfDay),
              updatedAt: Value(normalized.reminder.updatedAt ?? now),
            ),
          );
      // Mastered marks: merge modes keep local marks and add the backup's;
      // a full replace adopts the backup's set exclusively.
      if (mode == RestoreMode.replaceAll) {
        await _database.delete(_database.masteredWords).go();
      }
      for (final entry in normalized.masteredWords) {
        await _database
            .into(_database.masteredWords)
            .insert(
              MasteredWordsCompanion.insert(
                canonicalWordKey: entry.canonicalWordKey,
                languageCode: entry.languageCode,
                masteredAt: entry.masteredAt,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
      await _study.rebuildCardsFromEvents(
        ensureAllCardsAt: now,
        order: ReviewReplayOrder.chronological,
      );
      return _LearningRestoreOutcome(summary: summary, notices: plan.notices);
    });
  }

  Future<LocalLearningSnapshot> _readLocalSnapshot() async {
    final sourceRows = await _orderedSourceRows();
    final sourceWordRows =
        await (_database.select(_database.sourceWords)..orderBy([
              (row) => OrderingTerm.asc(row.packId),
              (row) => OrderingTerm.asc(row.sortIndex),
            ]))
            .get();
    final wordsBySource = <String, List<SourceWordRow>>{};
    for (final row in sourceWordRows) {
      wordsBySource.putIfAbsent(row.packId, () => []).add(row);
    }
    final sources = <LearningPack>[
      for (final row in sourceRows)
        packFromRows(pack: row, words: wordsBySource[row.id] ?? const []),
    ];

    final planRows = await (_database.select(
      _database.learningPlans,
    )..limit(1)).get();
    final planMaterialRows = await _database
        .select(_database.learningPlanMaterials)
        .get();
    final materialIdsByPlan = <String, List<String>>{};
    for (final row in planMaterialRows) {
      materialIdsByPlan.putIfAbsent(row.planId, () => []).add(row.packId);
    }
    final eventRows =
        await (_database.select(_database.reviewEvents)..orderBy([
              (row) => OrderingTerm.asc(row.reviewedAt),
              (row) => OrderingTerm.asc(row.id),
            ]))
            .get();
    final attemptRows =
        await (_database.select(_database.attempts)..orderBy([
              (row) => OrderingTerm.asc(row.answeredAt),
              (row) => OrderingTerm.asc(row.id),
            ]))
            .get();
    final dailyRows =
        await (_database.select(_database.dailyItems)..orderBy([
              (row) => OrderingTerm.asc(row.localDate),
              (row) => OrderingTerm.asc(row.canonicalWordKey),
            ]))
            .get();
    final progressRows =
        await (_database.select(_database.questionProgress)..orderBy([
              (row) => OrderingTerm.asc(row.localDate),
              (row) => OrderingTerm.asc(row.canonicalWordKey),
              (row) => OrderingTerm.asc(row.canonicalQuestionKey),
            ]))
            .get();

    return _mapSnapshotInIsolate(
      sources: sources,
      plan: planRows.isEmpty
          ? null
          : planFromRow(
              planRows.single,
              materialIds: materialIdsByPlan[planRows.single.id] ?? const [],
            ),
      eventRows: eventRows,
      attemptRows: attemptRows,
      dailyRows: dailyRows,
      progressRows: progressRows,
    );
  }

  Future<void> _clearLearningData() async {
    await _database.delete(_database.questionProgress).go();
    await _database.delete(_database.dailyItems).go();
    await _database.delete(_database.attempts).go();
    await _database.delete(_database.reviewEvents).go();
    await _database.delete(_database.learningCards).go();
    await _database.delete(_database.learningPlanMaterials).go();
    await _database.delete(_database.learningPlans).go();
    await _database.delete(_database.canonicalWordSources).go();
    await _database.delete(_database.canonicalQuestions).go();
    await _database.delete(_database.canonicalWords).go();
    await _database.delete(_database.sourceWords).go();
    await _database.delete(_database.learningPacks).go();
    await (_database.delete(_database.syncState)..where(
          (row) => row.key.like('local_learning.daily_queue_generated.%'),
        ))
        .go();
  }

  Future<void> _writeRestorePlan(
    RestorePlan plan, {
    required List<LearningPackRow> existingSources,
    required DateTime now,
    required LearningBackup backup,
  }) async {
    // Building tens of thousands of row objects (plus per-attempt JSON) is
    // pure compute: do it beside the planner, not on the UI isolate.
    final rows = await _buildRestoreRowsInIsolate(
      plan: plan,
      existingSources: existingSources,
      now: now,
    );
    // One batch write per table group, in the same order as the previous
    // row-by-row inserts, so foreign-key order and row semantics are
    // unchanged while large restores stop paying a round trip per row.
    await _database.batch((batch) {
      batch.insertAll(_database.learningPacks, rows.packRows);
      batch.insertAll(_database.sourceWords, rows.wordRows);
      batch.insertAll(_database.canonicalWords, rows.canonicalWordRows);
      batch.insertAll(_database.canonicalQuestions, rows.canonicalQuestionRows);
      batch.insertAll(_database.canonicalWordSources, rows.canonicalSourceRows);
      final finalPlan = plan.finalPlan;
      if (finalPlan != null) {
        batch.insert(
          _database.learningPlans,
          LearningPlanRow(
            id: finalPlan.id,
            languageCode: finalPlan.languageCode,
            dailyNewCount: finalPlan.dailyNewCount,
            singleton: 1,
            createdAt: finalPlan.createdAt.toUtc(),
            updatedAt: finalPlan.updatedAt.toUtc(),
          ),
        );
        batch.insertAll(_database.learningPlanMaterials, [
          for (final packId in finalPlan.materialIds)
            LearningPlanMaterialRow(planId: finalPlan.id, packId: packId),
        ]);
      }
      batch.insertAll(_database.reviewEvents, rows.eventRows);
      batch.insertAll(_database.attempts, rows.attemptRows);
      batch.insertAll(_database.dailyItems, rows.dailyRows);
      batch.insertAll(_database.questionProgress, rows.progressRows);
    });

    // Restore the unified catalog, then top it up from the restored words
    // so old v3 backups (without directory fields) still get a complete
    // catalog.
    await _upsertCatalog(backup.languages);
    await LearningLanguageRepository(
      _database,
      clock: _clock,
    ).seedFromLibrary();
  }

  Future<void> _upsertCatalog(List<LearningLanguage> languages) async {
    final now = _clock.nowUtc();
    for (final language in languages) {
      await _database
          .into(_database.learningLanguages)
          .insertOnConflictUpdate(
            LearningLanguagesCompanion.insert(
              code: normalizeLanguageCode(language.code),
              name: language.name,
              nativeName: Value(language.nativeName),
              createdAt: now,
              updatedAt: now,
            ),
          );
    }
  }

  Future<List<LearningPackRow>> _orderedSourceRows() async {
    final rows = await _database.select(_database.learningPacks).get();
    final byId = {for (final row in rows) row.id: row};
    final ordered = await _database
        .customSelect(
          'SELECT id FROM learning_packs '
          'ORDER BY is_builtin DESC, created_at ASC, rowid ASC',
        )
        .get();
    return [
      for (final row in ordered)
        if (byId[row.read<String>('id')] case final source?) source,
    ];
  }
}

class _LearningRestoreOutcome {
  const _LearningRestoreOutcome({required this.summary, required this.notices});

  final LearningRestoreSummary summary;
  final List<String> notices;
}

LearningRestoreSummary _summarizeRestoreSources({
  required List<LearningPack> local,
  required List<LearningPack> incoming,
  required RestoreMode mode,
  required List<String> warnings,
  required bool stateChanged,
}) {
  final localById = {for (final source in local) source.id: source};
  var imported = 0;
  var replaced = 0;
  var skipped = 0;
  for (final source in incoming) {
    final existing = localById[source.id];
    if (existing == null) {
      imported++;
      continue;
    }
    if (_sameSourceContent(existing, source)) continue;
    if (mode == RestoreMode.replaceAll || mode == RestoreMode.mergeUseBackup) {
      replaced++;
    } else {
      skipped++;
    }
  }
  final incomingIds = {for (final source in incoming) source.id};
  final removed = mode == RestoreMode.replaceAll
      ? local.where((source) => !incomingIds.contains(source.id)).length
      : 0;
  return LearningRestoreSummary(
    importedCount: imported,
    replacedCount: replaced,
    removedCount: removed,
    skippedCount: skipped,
    changed: stateChanged || imported > 0 || replaced > 0 || removed > 0,
    warnings: warnings,
  );
}

bool _restorePlanChangesState(LocalLearningSnapshot local, RestorePlan plan) {
  return !_sameSources(local.sources, plan.sources) ||
      !_samePlan(local.plan, plan.finalPlan) ||
      !_sameReviewEvents(local.reviewEvents, plan.reviewEvents) ||
      !_sameAttempts(local.attempts, plan.attempts) ||
      !_sameDailyItems(local.dailyItems, plan.dailyItems) ||
      !_sameQuestionProgress(local.questionProgress, plan.questionProgress);
}

bool _sameSources(List<LearningPack> left, List<LearningPack> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (!_sameSource(left[index], right[index])) return false;
  }
  return true;
}

bool _sameSource(LearningPack left, LearningPack right) {
  if (left.id != right.id ||
      left.version != right.version ||
      left.title != right.title ||
      left.description != right.description ||
      left.language.code != right.language.code ||
      left.language.name != right.language.name ||
      left.language.nativeName != right.language.nativeName ||
      !_sameSourceMetadata(left.source, right.source) ||
      !_sameSourceContent(left, right)) {
    return false;
  }
  return true;
}

bool _sameSourceMetadata(
  LearningSourceMetadata? left,
  LearningSourceMetadata? right,
) {
  if (identical(left, right)) return true;
  if (left == null || right == null) return false;
  return left.kind == right.kind &&
      left.fileName == right.fileName &&
      left.sha256 == right.sha256 &&
      left.pageCount == right.pageCount;
}

bool _samePlan(LearningPlan? left, LearningPlan? right) {
  if (identical(left, right)) return true;
  if (left == null || right == null) return false;
  return left.id == right.id &&
      left.languageCode == right.languageCode &&
      left.dailyNewCount == right.dailyNewCount &&
      _sameInstant(left.createdAt, right.createdAt) &&
      _sameInstant(left.updatedAt, right.updatedAt) &&
      _sameStrings(left.materialIds, right.materialIds);
}

bool _sameReviewEvents(List<ReviewEvent> left, List<ReviewEvent> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final a = left[index];
    final b = right[index];
    if (a.id != b.id ||
        a.planId != b.planId ||
        a.canonicalWordKey != b.canonicalWordKey ||
        a.rating != b.rating ||
        !_sameInstant(a.reviewedAt, b.reviewedAt) ||
        a.algorithmVersion != b.algorithmVersion ||
        a.elapsedDays != b.elapsedDays ||
        a.scheduledDays != b.scheduledDays ||
        a.stability != b.stability ||
        a.difficulty != b.difficulty ||
        a.cardPhase != b.cardPhase ||
        a.learningStepIndex != b.learningStepIndex ||
        a.reps != b.reps ||
        a.lapses != b.lapses ||
        a.totalReviews != b.totalReviews) {
      return false;
    }
  }
  return true;
}

bool _sameAttempts(List<LearningAttempt> left, List<LearningAttempt> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final a = left[index];
    final b = right[index];
    if (a.id != b.id ||
        a.planId != b.planId ||
        a.canonicalWordKey != b.canonicalWordKey ||
        a.canonicalQuestionKey != b.canonicalQuestionKey ||
        !_sameInstant(a.answeredAt, b.answeredAt) ||
        a.correct != b.correct ||
        !_sameJsonValue(a.answer, b.answer)) {
      return false;
    }
  }
  return true;
}

bool _sameDailyItems(List<DailyItem> left, List<DailyItem> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final a = left[index];
    final b = right[index];
    if (a.planId != b.planId ||
        a.localDate != b.localDate ||
        a.canonicalWordKey != b.canonicalWordKey ||
        a.itemType != b.itemType ||
        a.status != b.status ||
        !_sameInstant(a.ratedAt, b.ratedAt) ||
        a.learningStage != b.learningStage ||
        a.learningCorrectCount != b.learningCorrectCount ||
        a.learningWrongStreak != b.learningWrongStreak ||
        a.learningRelearnCount != b.learningRelearnCount ||
        !_sameInstant(
          a.learningDictationPassedAt,
          b.learningDictationPassedAt,
        ) ||
        a.reviewDictationQuestionKey != b.reviewDictationQuestionKey ||
        a.reviewOtherQuestionKey != b.reviewOtherQuestionKey ||
        !_sameInstant(a.reviewDictationPassedAt, b.reviewDictationPassedAt) ||
        !_sameInstant(a.reviewOtherPassedAt, b.reviewOtherPassedAt) ||
        a.reviewWrongCount != b.reviewWrongCount ||
        !_sameInstant(a.createdAt, b.createdAt)) {
      return false;
    }
  }
  return true;
}

bool _sameQuestionProgress(
  List<LearningQuestionProgress> left,
  List<LearningQuestionProgress> right,
) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final a = left[index];
    final b = right[index];
    if (a.planId != b.planId ||
        a.localDate != b.localDate ||
        a.canonicalWordKey != b.canonicalWordKey ||
        a.canonicalQuestionKey != b.canonicalQuestionKey ||
        !_sameInstant(a.passedAt, b.passedAt)) {
      return false;
    }
  }
  return true;
}

bool _sameStrings(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

bool _sameInstant(DateTime? left, DateTime? right) {
  if (left == null || right == null) return left == null && right == null;
  return left.isAtSameMomentAs(right);
}

bool _sameJsonValue(Object? left, Object? right) {
  if (identical(left, right)) return true;
  if (left is Map && right is Map) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (!right.containsKey(entry.key) ||
          !_sameJsonValue(entry.value, right[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!_sameJsonValue(left[index], right[index])) return false;
    }
    return true;
  }
  return left == right;
}

bool _sameSourceContent(LearningPack left, LearningPack right) {
  if (left.contentHash.isNotEmpty && right.contentHash.isNotEmpty) {
    return left.contentHash == right.contentHash;
  }
  return computeContentHash(left) == computeContentHash(right);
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

ReviewEvent _eventFromRow(ReviewEventRow row) {
  return ReviewEvent(
    id: row.id,
    planId: row.planId,
    canonicalWordKey: row.canonicalWordKey,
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

ReviewEventRow _eventToRow(ReviewEvent event) {
  return ReviewEventRow(
    id: event.id,
    planId: event.planId,
    canonicalWordKey: event.canonicalWordKey,
    rating: event.rating.wire,
    reviewedAt: event.reviewedAt.toUtc(),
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

DailyItem _dailyItemFromRow(DailyItemRow row) => dailyItemFromRow(row);

LearningQuestionProgress _progressFromRow(QuestionProgressRow row) {
  return LearningQuestionProgress(
    planId: row.planId,
    localDate: row.localDate,
    canonicalWordKey: row.canonicalWordKey,
    canonicalQuestionKey: row.canonicalQuestionKey,
    passedAt: row.passedAt.toUtc(),
  );
}

/// All rows one restore writes, built off the UI isolate.
final class _RestoreRows {
  const _RestoreRows({
    required this.packRows,
    required this.wordRows,
    required this.canonicalWordRows,
    required this.canonicalQuestionRows,
    required this.canonicalSourceRows,
    required this.eventRows,
    required this.attemptRows,
    required this.dailyRows,
    required this.progressRows,
  });

  final List<LearningPackRow> packRows;
  final List<SourceWordRow> wordRows;
  final List<CanonicalWordRow> canonicalWordRows;
  final List<CanonicalQuestionRow> canonicalQuestionRows;
  final List<CanonicalWordSourceRow> canonicalSourceRows;
  final List<ReviewEventRow> eventRows;
  final List<AttemptRow> attemptRows;
  final List<DailyItemRow> dailyRows;
  final List<QuestionProgressRow> progressRows;
}

/// Top-level so the isolate closure cannot capture the database instance.
Future<_RestoreRows> _buildRestoreRowsInIsolate({
  required RestorePlan plan,
  required List<LearningPackRow> existingSources,
  required DateTime now,
}) {
  return Isolate.run(() => _buildRestoreRows(plan, existingSources, now));
}

_RestoreRows _buildRestoreRows(
  RestorePlan plan,
  List<LearningPackRow> existingSources,
  DateTime now,
) {
  final existingById = {
    for (final source in existingSources) source.id: source,
  };
  final packRows = <LearningPackRow>[];
  final wordRows = <SourceWordRow>[];
  for (var sourceIndex = 0; sourceIndex < plan.sources.length; sourceIndex++) {
    final source = plan.sources[sourceIndex];
    final existing = existingById[source.id];
    // The restored timestamp is part of the explicit persisted source order.
    // Keeping an older timestamp here can move a source ahead of the planner
    // order and change first-win canonical fields after a catalog rebuild.
    final createdAt = now.add(Duration(seconds: sourceIndex));
    final updatedAt =
        existing != null && existing.contentHash == source.contentHash
        ? existing.updatedAt
        : now;
    packRows.add(
      packToRow(
        source,
        isBuiltin: existing?.isBuiltin ?? source.id == builtinSamplePackId,
        createdAt: createdAt,
        updatedAt: updatedAt,
      ),
    );
    for (var index = 0; index < source.words.length; index++) {
      wordRows.add(
        sourceWordToRow(
          source.words[index],
          packId: source.id,
          sortIndex: index,
        ),
      );
    }
  }

  final canonicalWordRows = <CanonicalWordRow>[];
  final canonicalQuestionRows = <CanonicalQuestionRow>[];
  final canonicalSourceRows = <CanonicalWordSourceRow>[];
  for (final word in plan.canonicalWords) {
    canonicalWordRows.add(canonicalWordToRow(word));
    for (var index = 0; index < word.questions.length; index++) {
      canonicalQuestionRows.add(
        canonicalQuestionToRow(
          canonicalWordKey: word.key,
          question: word.questions[index],
          sortIndex: index,
        ),
      );
    }
    for (final source in word.sources) {
      canonicalSourceRows.add(
        canonicalWordSourceToRow(canonicalWordKey: word.key, source: source),
      );
    }
  }

  final eventRows = <ReviewEventRow>[
    for (final event in plan.reviewEvents) _eventToRow(event),
  ];
  final attemptRows = <AttemptRow>[
    for (final attempt in plan.attempts)
      AttemptRow(
        id: attempt.id,
        planId: attempt.planId,
        canonicalWordKey: attempt.canonicalWordKey,
        canonicalQuestionKey: attempt.canonicalQuestionKey,
        answeredAt: attempt.answeredAt.toUtc(),
        answerJson: jsonEncode(attempt.answer),
        correct: attempt.correct,
      ),
  ];
  final dailyRows = <DailyItemRow>[
    for (final item in plan.dailyItems) dailyItemToRow(item),
  ];
  final progressRows = <QuestionProgressRow>[
    for (final progress in plan.questionProgress)
      QuestionProgressRow(
        planId: progress.planId,
        localDate: progress.localDate,
        canonicalWordKey: progress.canonicalWordKey,
        canonicalQuestionKey: progress.canonicalQuestionKey,
        passedAt: progress.passedAt.toUtc(),
      ),
  ];

  return _RestoreRows(
    packRows: packRows,
    wordRows: wordRows,
    canonicalWordRows: canonicalWordRows,
    canonicalQuestionRows: canonicalQuestionRows,
    canonicalSourceRows: canonicalSourceRows,
    eventRows: eventRows,
    attemptRows: attemptRows,
    dailyRows: dailyRows,
    progressRows: progressRows,
  );
}

/// Runs the restore planner on a background isolate. The planner validates
/// via full JSON encodes and rebuilds canonical words with one hash per
/// word: keep that off the UI isolate. Top-level so the isolate closure
/// cannot capture the database instance.
Future<RestorePlan> _buildRestorePlanInIsolate({
  required LearningBackup incoming,
  required LocalLearningSnapshot local,
  required RestoreMode mode,
}) {
  return Isolate.run(
    () => buildRestorePlan(incoming: incoming, local: local, mode: mode),
  );
}

/// Mapping tens of thousands of rows into domain objects is pure compute:
/// run it beside the planner instead of on the UI isolate.
Future<LocalLearningSnapshot> _mapSnapshotInIsolate({
  required List<LearningPack> sources,
  required LearningPlan? plan,
  required List<ReviewEventRow> eventRows,
  required List<AttemptRow> attemptRows,
  required List<DailyItemRow> dailyRows,
  required List<QuestionProgressRow> progressRows,
}) {
  return Isolate.run(() {
    return LocalLearningSnapshot(
      sources: sources,
      plan: plan,
      reviewEvents: eventRows.map(_eventFromRow).toList(growable: false),
      attempts: attemptRows.map(_attemptFromRow).toList(growable: false),
      dailyItems: dailyRows.map(_dailyItemFromRow).toList(growable: false),
      questionProgress: progressRows
          .map(_progressFromRow)
          .toList(growable: false),
    );
  });
}

Future<LearningBackup> _normalizeBackupInIsolate(LearningBackup backup) {
  if (backup.schemaVersion < 3 ||
      backup.schemaVersion > LearningBackup.currentSchemaVersion) {
    throw const LearningFormatException([
      LearningValidationError(
        path: 'schemaVersion',
        message: 'Unsupported learning backup schema version.',
      ),
    ]);
  }
  return Isolate.run(() {
    final upgraded = LearningBackup(
      schemaVersion: LearningBackup.currentSchemaVersion,
      createdAt: backup.createdAt,
      appVersion: backup.appVersion,
      sources: backup.sources,
      canonicalWords: backup.canonicalWords,
      plan: backup.plan,
      reviewEvents: backup.reviewEvents,
      attempts: backup.attempts,
      dailyItems: backup.dailyItems,
      questionProgress: backup.questionProgress,
      languages: backup.schemaVersion >= 4
          ? backup.languages
          : const <LearningLanguage>[],
      masteredWords: backup.masteredWords,
      reminder: backup.reminder,
    );
    return decodeLearningBackup(encodeLearningBackup(upgraded));
  });
}

String _decodeUtf8Backup(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The backup contains invalid UTF-8 text.',
      ),
    ]);
  }
}

String _fileName(String prefix, DateTime at) {
  final utc = at.toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  return '$prefix-${utc.year}${two(utc.month)}${two(utc.day)}-'
      '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}.json';
}
