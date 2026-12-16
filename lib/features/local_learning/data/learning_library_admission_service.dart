import 'dart:async';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import 'external_pack_reader.dart';
import 'learning_library_catalog_store.dart';
import 'learning_library_external_store.dart';
import 'learning_library_models.dart';
import 'learning_library_source_store.dart';
import 'learning_mappers.dart';
import 'mastered_word_store.dart';
import '../domain/canonical_words.dart';
import '../domain/generated_questions.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';

/// One external candidate queued for materialization.
class _AdmissionCandidate {
  const _AdmissionCandidate({
    required this.packId,
    required this.relativePath,
    required this.wordId,
    required this.sortIndex,
    required this.canonicalKey,
    required this.languageCode,
  });

  final String packId;
  final String relativePath;
  final String wordId;
  final int sortIndex;
  final String canonicalKey;
  final String languageCode;
}

/// Materializes external-pack words into the main database when they enter the
/// daily queue.
///
/// Admission is the only writer of external pack words. Quota semantics are
/// fixed by the design: the plan's daily new count covers inline + external
/// words combined, inline unlearned words consume quota first, and materialized
/// words freeze into the day like every other new word. Missing or damaged
/// external files are skipped (never thrown) so day generation continues with
/// the remaining materials.
class LearningLibraryAdmissionService {
  LearningLibraryAdmissionService(
    this._database,
    this._sources,
    this._catalog, {
    LearningLibraryExternalStore? externalStore,
    ExternalPackReader? reader,
    LearningClock? clock,
  }) : _readerOverride = reader,
       _external = externalStore ?? LearningLibraryExternalStore(_database),
       _clock = clock ?? const SystemLearningClock();

  final AppDatabase _database;
  final LearningLibrarySourceStore _sources;
  final LearningLibraryCatalogStore _catalog;
  final LearningLibraryExternalStore _external;
  final ExternalPackReader? _readerOverride;
  late final ExternalPackReader _reader =
      _readerOverride ??
      ExternalPackReader(directoryResolver: _external.directoryResolver);
  final LearningClock _clock;

  /// Materializes external words for [plan]; returns how many were admitted.
  Future<int> admitForPlan(LearningPlan plan) async {
    final packs = await _selectedExternalPacks(plan);
    if (packs.isEmpty) return 0;
    final mastered = await MasteredWordStore(_database).masteredWordKeys();
    final scopeKeys = await _catalog.scopeKeysForPlan(plan);
    final inlineAvailable = await _inlineAvailableCount(
      plan,
      mastered: mastered,
      scopeKeys: scopeKeys,
    );
    // Slots already occupied today count against the quota regardless of
    // source; without this, every mid-day admission trigger would materialize
    // another full quota after the day's queue was generated.
    final scheduledNewCount = await _scheduledNewCountToday(plan);
    final remaining = plan.dailyNewCount - scheduledNewCount - inlineAvailable;
    if (remaining <= 0) return 0;

    final candidates = await _collectCandidates(
      packs: packs,
      mastered: mastered,
      scopeKeys: scopeKeys,
      limit: remaining,
    );
    if (candidates.isEmpty) return 0;

    var admitted = 0;
    final affectedKeys = <String>{};
    final newSourcePairs = <(String, String)>{};
    final pools = <String, List<QuestionGenerationWord>>{};
    for (final candidate in candidates) {
      final LearningWord loaded;
      try {
        loaded = await _reader.wordById(
          packId: candidate.packId,
          relativePath: candidate.relativePath,
          wordId: candidate.wordId,
        );
      } on LearningFormatException {
        // The file vanished mid-admission: skip this candidate.
        continue;
      }
      var word = loaded;
      if (word.questions.isEmpty) {
        var pool = pools[candidate.packId];
        if (pool == null) {
          try {
            pool = await _reader.definitionPool(
              packId: candidate.packId,
              relativePath: candidate.relativePath,
            );
          } on LearningFormatException {
            // The file vanished mid-admission: skip this candidate.
            continue;
          }
          pools[candidate.packId] = pool;
        }
        word = generateQuestionsForWord(
          word: loaded,
          languageCode: candidate.languageCode,
          pool: pool,
        );
      }
      await _database
          .into(_database.sourceWords)
          .insert(
            sourceWordToRow(
              word,
              packId: candidate.packId,
              sortIndex: candidate.sortIndex,
            ),
          );
      affectedKeys.add(candidate.canonicalKey);
      newSourcePairs.add((candidate.packId, candidate.wordId));
      admitted++;
    }
    if (affectedKeys.isEmpty) return 0;
    await _catalog.rebuildCanonicalKeys(
      affectedKeys,
      extraSources: newSourcePairs,
    );
    // New languages cannot appear here (registration already seeded the
    // catalog), but the canonical rebuild must not leave stale plan-scope
    // caches; callers refresh read models themselves.
    return admitted;
  }

  Future<List<LearningPackRow>> _selectedExternalPacks(
    LearningPlan plan,
  ) async {
    final materialIds = plan.materialIds.toSet();
    if (materialIds.isEmpty) return const [];
    final rows = await _sources.orderedPackRows();
    final language = normalizeLanguageCode(plan.languageCode);
    return rows
        .where(
          (row) =>
              row.storageKind == externalPackStorageKind &&
              materialIds.contains(row.id) &&
              normalizeLanguageCode(row.languageCode) == language,
        )
        .toList(growable: false);
  }

  /// Unlearned inline words in the plan scope that could still take a daily
  /// new-word slot today: not started, not mastered, not already scheduled.
  Future<int> _inlineAvailableCount(
    LearningPlan plan, {
    required Set<String> mastered,
    required Set<String> scopeKeys,
  }) async {
    final candidates = scopeKeys.difference(mastered);
    if (candidates.isEmpty) return 0;
    final started =
        await (_database.select(_database.learningCards)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.canonicalWordKey.isIn(candidates) &
                  row.lastReview.isNotNull(),
            ))
            .get();
    final startedKeys = started.map((row) => row.canonicalWordKey).toSet();
    final localDate = _clock.localDate(_clock.nowUtc());
    final scheduled =
        await (_database.select(_database.dailyItems)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.localDate.equals(localDate) &
                  row.itemType.equals(DailyItemType.newItem.wire),
            ))
            .get();
    final scheduledKeys = scheduled.map((row) => row.canonicalWordKey).toSet();
    return candidates.difference(startedKeys).difference(scheduledKeys).length;
  }

  /// Distinct new-word rows already scheduled for the plan's current day.
  Future<int> _scheduledNewCountToday(LearningPlan plan) async {
    final localDate = _clock.localDate(_clock.nowUtc());
    final rows =
        await (_database.select(_database.dailyItems)..where(
              (row) =>
                  row.planId.equals(plan.id) &
                  row.localDate.equals(localDate) &
                  row.itemType.equals(DailyItemType.newItem.wire),
            ))
            .get();
    return rows.map((row) => row.canonicalWordKey).toSet().length;
  }

  Future<List<_AdmissionCandidate>> _collectCandidates({
    required List<LearningPackRow> packs,
    required Set<String> mastered,
    required Set<String> scopeKeys,
    required int limit,
  }) async {
    final accepted = <_AdmissionCandidate>[];
    final batch = <_AdmissionCandidate>[];
    final seenKeys = <String>{};

    // Drops identities that already exist in the canonical catalog (possibly
    // from unselected packs) before they consume a quota slot.
    Future<void> flushBatch() async {
      if (batch.isEmpty) return;
      final keys = batch.map((candidate) => candidate.canonicalKey).toSet();
      final existing = await (_database.select(
        _database.canonicalWords,
      )..where((row) => row.key.isIn(keys))).get();
      final existingKeys = existing.map((row) => row.key).toSet();
      for (final candidate in batch) {
        if (existingKeys.contains(candidate.canonicalKey)) continue;
        accepted.add(candidate);
        if (accepted.length >= limit) break;
      }
      batch.clear();
    }

    outer:
    for (final pack in packs) {
      final relativePath = pack.relativePath;
      if (relativePath == null) continue;
      if (!await _external.externalFileExists(relativePath)) {
        continue;
      }
      List<ExternalHeadword> headwords;
      try {
        headwords = await _reader.orderedHeadwords(
          packId: pack.id,
          relativePath: relativePath,
        );
      } on LearningFormatException {
        continue;
      }
      for (final headword in headwords) {
        final key = canonicalWordKey(
          languageCode: pack.languageCode,
          headword: headword.headword,
          senseKey: headword.senseKey,
        );
        if (mastered.contains(key) || scopeKeys.contains(key)) {
          continue;
        }
        // Two selected packs may declare the same identity in one day; only
        // the first source is admitted.
        if (!seenKeys.add(key)) continue;
        batch.add(
          _AdmissionCandidate(
            packId: pack.id,
            relativePath: relativePath,
            wordId: headword.id,
            sortIndex: headword.sortIndex,
            canonicalKey: key,
            languageCode: pack.languageCode,
          ),
        );
        if (batch.length >= limit) {
          await flushBatch();
          if (accepted.length >= limit) break outer;
        }
      }
      await flushBatch();
      if (accepted.length >= limit) break;
    }
    await flushBatch();
    return accepted.take(limit).toList(growable: false);
  }
}
