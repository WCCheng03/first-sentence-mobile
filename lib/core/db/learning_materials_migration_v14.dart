import 'dart:convert';

import 'package:drift/drift.dart';

import '../../features/local_learning/data/learning_mappers.dart';
import '../../features/local_learning/data/local_card_state_store.dart';
import '../../features/local_learning/domain/canonical_words.dart';
import '../../features/local_learning/domain/learning_models.dart';
import '../../features/local_learning/domain/legacy_material_derivation.dart';
import '../../features/local_learning/domain/study_schedule.dart';
import 'app_database.dart';

/// Migrates v13 learning data to the resource-material-only schema.
///
/// The migration snapshots every learning table before dropping and recreating
/// the changed tables. All writes run in one transaction so a failed upgrade
/// leaves the v13 database intact for a retry.
Future<void> migrateLearningMaterialsV14(AppDatabase db, Migrator m) async {
  await db.transaction(() async {
    final tables = await _tableNames(db);
    await _snapshot(db, tables, 'source_words');
    await _snapshot(db, tables, 'canonical_words');
    await _snapshot(db, tables, 'canonical_word_sources');
    await _snapshot(db, tables, 'canonical_questions');
    await _snapshot(db, tables, 'learning_plans');
    await _snapshot(db, tables, 'learning_plan_materials');
    await _snapshot(db, tables, 'review_events');
    await _snapshot(db, tables, 'attempts');
    await _snapshot(db, tables, 'daily_items');
    await _snapshot(db, tables, 'question_progress');

    final materialIdsByPlan = await _resolvePlanMaterials(db, tables: tables);
    final keyMap = await _legacyCanonicalKeyMap(
      db,
      canonicalWords: tables.contains('canonical_words'),
    );

    await _dropLearningTables(db);

    if (!tables.contains('learning_languages')) {
      await m.createTable(db.learningLanguages);
    }
    if (!tables.contains('learning_packs')) {
      await m.createTable(db.learningPacks);
    }

    await m.createTable(db.sourceWords);
    await m.createTable(db.canonicalWords);
    await m.createTable(db.canonicalWordSources);
    await m.createTable(db.canonicalQuestions);
    await m.createTable(db.learningPlans);
    await m.createTable(db.learningPlanMaterials);
    await m.createTable(db.learningCards);
    await m.createTable(db.reviewEvents);
    await m.createTable(db.attempts);
    await m.createTable(db.dailyItems);
    await m.createTable(db.questionProgress);

    await m.createIndex(db.sourceWordsPackSort);
    await m.createIndex(db.canonicalWordsFilter);
    await m.createIndex(db.canonicalWordSourcesSource);
    await m.createIndex(db.canonicalQuestionsWordSort);
    await m.createIndex(db.learningPlansFilter);
    await m.createIndex(db.learningPlanMaterialsPack);
    await m.createIndex(db.learningCardsDue);
    await m.createIndex(db.reviewEventsReviewed);
    await m.createIndex(db.attemptsAnswered);
    await m.createIndex(db.dailyItemsPlanDate);
    await m.createIndex(db.questionProgressPlanDate);

    if (tables.contains('source_words')) {
      await db.customStatement('''
        INSERT INTO source_words (
          pack_id, id, sort_index, headword, reading, part_of_speech,
          sense_key, definitions_json, examples_json, forms_json,
          questions_json
        )
        SELECT
          pack_id, id, sort_index, headword, reading, part_of_speech,
          sense_key, definitions_json, examples_json, forms_json,
          questions_json
        FROM _v14_source_words
      ''');
    }

    await _rebuildCanonicalWords(db);
    await _restoreOrphanCanonicalRows(
      db,
      keyMap: keyMap,
      hasCanonicalWords: tables.contains('canonical_words'),
      hasCanonicalQuestions: tables.contains('canonical_questions'),
    );
    await _restorePlans(
      db,
      materialIdsByPlan: materialIdsByPlan,
      hasPlans: tables.contains('learning_plans'),
    );
    await _restoreReviewEvents(
      db,
      keyMap: keyMap,
      hasReviews: tables.contains('review_events'),
    );
    await _restoreAttempts(
      db,
      keyMap: keyMap,
      hasAttempts: tables.contains('attempts'),
    );
    await _restoreDailyItems(
      db,
      keyMap: keyMap,
      hasDailyItems: tables.contains('daily_items'),
    );
    await _restoreQuestionProgress(
      db,
      keyMap: keyMap,
      hasQuestionProgress: tables.contains('question_progress'),
    );
    await _replayCards(db);
    await _dropSnapshots(db);
  });
}

Future<Set<String>> _tableNames(AppDatabase db) async {
  final rows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
      .get();
  return rows.map((row) => row.read<String>('name')).toSet();
}

Future<void> _snapshot(AppDatabase db, Set<String> tables, String name) async {
  await db.customStatement('DROP TABLE IF EXISTS _v14_$name');
  if (!tables.contains(name)) return;
  await db.customStatement(
    'CREATE TEMP TABLE _v14_$name AS SELECT * FROM $name',
  );
}

Future<Map<String, List<String>>> _resolvePlanMaterials(
  AppDatabase db, {
  required Set<String> tables,
}) async {
  final result = <String, List<String>>{};
  if (!tables.contains('learning_plans')) return result;
  final packRows = tables.contains('learning_packs')
      ? await db.select(db.learningPacks).get()
      : const <LearningPackRow>[];
  final packLanguage = {
    for (final pack in packRows)
      pack.id: normalizeLanguageCode(pack.languageCode),
  };

  final existing = <String, List<String>>{};
  if (tables.contains('learning_plan_materials')) {
    final rows = await db
        .customSelect(
          'SELECT plan_id, pack_id FROM _v14_learning_plan_materials '
          'ORDER BY plan_id, pack_id',
        )
        .get();
    for (final row in rows) {
      existing
          .putIfAbsent(row.read<String>('plan_id'), () => <String>[])
          .add(row.read<String>('pack_id'));
    }
  }

  final plans = <Map<String, Object?>>[];
  if (tables.contains('learning_plans')) {
    final rows = await db
        .customSelect('SELECT * FROM _v14_learning_plans')
        .get();
    plans.addAll(rows.map((row) => Map<String, Object?>.from(row.data)));
  }

  final packDomains = <String, Map<String, Set<String>>>{};
  if (tables.contains('source_words') &&
      tables.contains('learning_packs') &&
      await _hasColumn(db, '_v14_source_words', 'domain')) {
    final rows = await db.customSelect('''
          SELECT sw.pack_id, lp.language_code, sw.domain
          FROM _v14_source_words sw
          JOIN learning_packs lp ON lp.id = sw.pack_id
        ''').get();
    for (final row in rows) {
      final language = normalizeLanguageCode(row.read<String>('language_code'));
      final packId = row.read<String>('pack_id');
      final domain = normalizeIdentityText(row.read<String>('domain'));
      // Empty legacy domains are still outside a non-empty plan domain and
      // must make the candidate impure rather than disappear from the check.
      packDomains
          .putIfAbsent(language, () => {})
          .putIfAbsent(packId, () => <String>{})
          .add(domain);
    }
  }

  for (final plan in plans) {
    final planId = plan['id']! as String;
    final language = normalizeLanguageCode(plan['language_code']! as String);
    final selected = existing[planId] ?? const <String>[];
    final validExisting =
        selected.isNotEmpty &&
        selected.every((packId) => packLanguage[packId] == language);
    if (validExisting) {
      result[planId] = [...selected]..sort();
      continue;
    }

    final hasLegacyDomain = plan.containsKey('domain');
    if (!hasLegacyDomain) {
      result[planId] = const <String>[];
      continue;
    }
    final ids = deriveLegacyPlanMaterialIds(
      languageCode: language,
      legacyDomain: plan['domain']! as String,
      packWordDomains: packDomains[language] ?? const <String, Set<String>>{},
    );
    result[planId] = [...ids]..sort();
  }
  return result;
}

Future<bool> _hasColumn(AppDatabase db, String table, String column) async {
  final rows = await db.customSelect('PRAGMA table_info($table)').get();
  return rows.any((row) => row.read<String>('name') == column);
}

Future<Map<String, String>> _legacyCanonicalKeyMap(
  AppDatabase db, {
  required bool canonicalWords,
}) async {
  final result = <String, String>{};
  if (!canonicalWords) return result;
  final rows = await db
      .customSelect(
        'SELECT key, language_code, headword, sense_key '
        'FROM _v14_canonical_words',
      )
      .get();
  for (final row in rows) {
    final oldKey = row.read<String>('key');
    result[oldKey] = canonicalWordKey(
      languageCode: row.read<String>('language_code'),
      headword: row.read<String>('headword'),
      senseKey: row.read<String>('sense_key'),
    );
  }
  return result;
}

Future<void> _dropLearningTables(AppDatabase db) async {
  for (final table in const [
    'question_progress',
    'daily_items',
    'attempts',
    'review_events',
    'learning_cards',
    'learning_plan_materials',
    'learning_plans',
    'canonical_questions',
    'canonical_word_sources',
    'source_words',
    'canonical_words',
    'learning_domains',
  ]) {
    await db.customStatement('DROP TABLE IF EXISTS $table');
  }
}

Future<void> _rebuildCanonicalWords(AppDatabase db) async {
  final packs = await db.select(db.learningPacks).get();
  final packById = {for (final pack in packs) pack.id: pack};
  final sourceRows =
      await (db.select(db.sourceWords)..orderBy([
            (row) => OrderingTerm.asc(row.packId),
            (row) => OrderingTerm.asc(row.sortIndex),
            (row) => OrderingTerm.asc(row.id),
          ]))
          .get();
  final sources = <SourceWord>[];
  for (final row in sourceRows) {
    final pack = packById[row.packId];
    if (pack == null) continue;
    sources.add(sourceWordFromRow(row, languageCode: pack.languageCode));
  }

  for (final word in buildCanonicalWords(sources)) {
    await db.into(db.canonicalWords).insert(canonicalWordToRow(word));
    for (var index = 0; index < word.questions.length; index++) {
      await db
          .into(db.canonicalQuestions)
          .insert(
            canonicalQuestionToRow(
              canonicalWordKey: word.key,
              question: word.questions[index],
              sortIndex: index,
            ),
          );
    }
    for (final source in word.sources) {
      await db
          .into(db.canonicalWordSources)
          .insert(
            canonicalWordSourceToRow(
              canonicalWordKey: word.key,
              source: source,
            ),
          );
    }
  }
}

Future<void> _restoreOrphanCanonicalRows(
  AppDatabase db, {
  required Map<String, String> keyMap,
  required bool hasCanonicalWords,
  required bool hasCanonicalQuestions,
}) async {
  if (hasCanonicalWords) {
    final rows = await db
        .customSelect('SELECT * FROM _v14_canonical_words')
        .get();
    for (final row in rows) {
      final oldKey = row.read<String>('key');
      final newKey = keyMap[oldKey] ?? _remapLegacyCanonicalKey(oldKey);
      await db.customStatement(
        '''
        INSERT OR IGNORE INTO canonical_words (
          key, language_code, headword, reading, part_of_speech, sense_key,
          definitions_json, examples_json, forms_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
        [
          newKey,
          row.read<String>('language_code'),
          row.read<String>('headword'),
          row.data['reading'],
          row.data['part_of_speech'],
          row.read<String>('sense_key'),
          row.read<String>('definitions_json'),
          row.read<String>('examples_json'),
          row.read<String>('forms_json'),
        ],
      );
    }
  }

  if (hasCanonicalQuestions) {
    final rows = await db
        .customSelect('SELECT * FROM _v14_canonical_questions')
        .get();
    for (final row in rows) {
      final oldKey = row.read<String>('canonical_word_key');
      final newKey = keyMap[oldKey] ?? _remapLegacyCanonicalKey(oldKey);
      await db.customStatement(
        '''
        INSERT OR IGNORE INTO canonical_questions (
          canonical_word_key, key, sort_index, type, form_key, stem,
          options_json, answers_json, explanation, case_sensitive
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
        [
          newKey,
          row.read<String>('key'),
          row.read<int>('sort_index'),
          row.read<String>('type'),
          row.data['form_key'],
          row.read<String>('stem'),
          row.read<String>('options_json'),
          row.read<String>('answers_json'),
          row.data['explanation'],
          row.read<int>('case_sensitive'),
        ],
      );
    }
  }
}

Future<void> _restorePlans(
  AppDatabase db, {
  required Map<String, List<String>> materialIdsByPlan,
  required bool hasPlans,
}) async {
  if (!hasPlans) return;
  final rows = await db.customSelect('SELECT * FROM _v14_learning_plans').get();
  final planIds = <String>{};
  for (final row in rows) {
    final id = row.read<String>('id');
    planIds.add(id);
    await db.customStatement(
      '''
      INSERT INTO learning_plans (
        id, language_code, daily_new_count, singleton, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?)
    ''',
      [
        id,
        row.read<String>('language_code'),
        row.read<int>('daily_new_count'),
        row.read<int>('singleton'),
        row.read<int>('created_at'),
        row.read<int>('updated_at'),
      ],
    );
  }

  final packs = await db.select(db.learningPacks).get();
  final packIds = packs.map((pack) => pack.id).toSet();
  for (final entry in materialIdsByPlan.entries) {
    if (!planIds.contains(entry.key)) continue;
    for (final packId in entry.value) {
      if (!packIds.contains(packId)) continue;
      await db.customStatement(
        'INSERT INTO learning_plan_materials (plan_id, pack_id) VALUES (?, ?)',
        [entry.key, packId],
      );
    }
  }
}

Future<void> _restoreReviewEvents(
  AppDatabase db, {
  required Map<String, String> keyMap,
  required bool hasReviews,
}) async {
  if (!hasReviews) return;
  final planIds = await _currentPlanIds(db);
  final rows = await db.customSelect('SELECT * FROM _v14_review_events').get();
  final records = <_ReviewRestore>[];
  for (final row in rows) {
    final planId = row.read<String>('plan_id');
    if (!planIds.contains(planId)) continue;
    final wordKey = row.read<String>('canonical_word_key');
    records.add(
      _ReviewRestore(
        id: row.read<String>('id'),
        planId: planId,
        canonicalWordKey: keyMap[wordKey] ?? _remapLegacyCanonicalKey(wordKey),
        rating: row.read<String>('rating'),
        reviewedAt: row.read<int>('reviewed_at'),
        algorithmVersion: row.read<String>('algorithm_version'),
        elapsedDays: row.read<int>('elapsed_days'),
        scheduledDays: row.read<int>('scheduled_days'),
        stability: row.read<double>('stability'),
        difficulty: row.read<double>('difficulty'),
        cardPhase: row.read<String>('card_phase'),
        learningStepIndex: row.data['learning_step_index'] as int?,
        reps: row.read<int>('reps'),
        lapses: row.read<int>('lapses'),
      ),
    );
  }
  records.sort((left, right) {
    var result = left.planId.compareTo(right.planId);
    if (result != 0) return result;
    result = left.canonicalWordKey.compareTo(right.canonicalWordKey);
    if (result != 0) return result;
    result = left.reviewedAt.compareTo(right.reviewedAt);
    if (result != 0) return result;
    return left.id.compareTo(right.id);
  });

  final counters = <String, int>{};
  for (final record in records) {
    final counterKey = '${record.planId}\u0000${record.canonicalWordKey}';
    final totalReviews = (counters[counterKey] ?? 0) + 1;
    counters[counterKey] = totalReviews;
    await db.customStatement(
      '''
      INSERT INTO review_events (
        id, plan_id, canonical_word_key, rating, reviewed_at,
        algorithm_version, elapsed_days, scheduled_days, stability,
        difficulty, card_phase, learning_step_index, reps, lapses,
        total_reviews
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
      [
        record.id,
        record.planId,
        record.canonicalWordKey,
        record.rating,
        record.reviewedAt,
        record.algorithmVersion,
        record.elapsedDays,
        record.scheduledDays,
        record.stability,
        record.difficulty,
        record.cardPhase,
        record.learningStepIndex,
        record.reps,
        record.lapses,
        totalReviews,
      ],
    );
  }
}

Future<void> _restoreAttempts(
  AppDatabase db, {
  required Map<String, String> keyMap,
  required bool hasAttempts,
}) async {
  if (!hasAttempts) return;
  final planIds = await _currentPlanIds(db);
  final rows = await db.customSelect('SELECT * FROM _v14_attempts').get();
  for (final row in rows) {
    final planId = row.read<String>('plan_id');
    if (!planIds.contains(planId)) continue;
    final wordKey = row.read<String>('canonical_word_key');
    await db.customStatement(
      '''
      INSERT INTO attempts (
        id, plan_id, canonical_word_key, canonical_question_key, answered_at,
        answer_json, correct
      ) VALUES (?, ?, ?, ?, ?, ?, ?)
    ''',
      [
        row.read<String>('id'),
        planId,
        keyMap[wordKey] ?? _remapLegacyCanonicalKey(wordKey),
        row.read<String>('canonical_question_key'),
        row.read<int>('answered_at'),
        row.read<String>('answer_json'),
        row.read<int>('correct'),
      ],
    );
  }
}

Future<void> _restoreDailyItems(
  AppDatabase db, {
  required Map<String, String> keyMap,
  required bool hasDailyItems,
}) async {
  if (!hasDailyItems) return;
  final planIds = await _currentPlanIds(db);
  final rows = await db
      .customSelect(
        'SELECT * FROM _v14_daily_items '
        'ORDER BY plan_id, local_date, canonical_word_key',
      )
      .get();
  final merged = <String, _DailyMerge>{};
  for (final row in rows) {
    final planId = row.read<String>('plan_id');
    if (!planIds.contains(planId)) continue;
    final wordKey = row.read<String>('canonical_word_key');
    final newKey = keyMap[wordKey] ?? _remapLegacyCanonicalKey(wordKey);
    final localDate = row.read<String>('local_date');
    final mergeKey = '$planId\u0000$localDate\u0000$newKey';
    final current = _DailyMerge.fromRow(row, newKey);
    merged.update(
      mergeKey,
      (existing) => existing.merge(current),
      ifAbsent: () => current,
    );
  }

  for (final item in merged.values) {
    await db.customStatement(
      '''
      INSERT INTO daily_items (
        plan_id, local_date, canonical_word_key, item_type, status, rated_at,
        learning_stage, learning_correct_count, learning_wrong_streak,
        learning_relearn_count, review_dictation_question_key,
        review_other_question_key, review_dictation_passed_at,
        review_other_passed_at, review_wrong_count, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
      [
        item.planId,
        item.localDate,
        item.canonicalWordKey,
        item.itemType,
        item.status,
        item.ratedAt,
        item.learningStage,
        item.learningCorrectCount,
        item.learningWrongStreak,
        item.learningRelearnCount,
        item.reviewDictationQuestionKey,
        item.reviewOtherQuestionKey,
        item.reviewDictationPassedAt,
        item.reviewOtherPassedAt,
        item.reviewWrongCount,
        item.createdAt,
      ],
    );
  }
}

Future<void> _restoreQuestionProgress(
  AppDatabase db, {
  required Map<String, String> keyMap,
  required bool hasQuestionProgress,
}) async {
  if (!hasQuestionProgress) return;
  final planIds = await _currentPlanIds(db);
  final rows = await db
      .customSelect('SELECT * FROM _v14_question_progress')
      .get();
  final merged = <String, _ProgressMerge>{};
  for (final row in rows) {
    final planId = row.read<String>('plan_id');
    if (!planIds.contains(planId)) continue;
    final wordKey = row.read<String>('canonical_word_key');
    final newKey = keyMap[wordKey] ?? _remapLegacyCanonicalKey(wordKey);
    final localDate = row.read<String>('local_date');
    final questionKey = row.read<String>('canonical_question_key');
    final mergeKey = '$planId\u0000$localDate\u0000$newKey\u0000$questionKey';
    final current = _ProgressMerge(
      planId: planId,
      localDate: localDate,
      canonicalWordKey: newKey,
      canonicalQuestionKey: questionKey,
      passedAt: row.read<int>('passed_at'),
    );
    merged.update(
      mergeKey,
      (existing) => existing.merge(current),
      ifAbsent: () => current,
    );
  }

  for (final item in merged.values) {
    await db.customStatement(
      '''
      INSERT INTO question_progress (
        plan_id, local_date, canonical_word_key, canonical_question_key,
        passed_at
      ) VALUES (?, ?, ?, ?, ?)
    ''',
      [
        item.planId,
        item.localDate,
        item.canonicalWordKey,
        item.canonicalQuestionKey,
        item.passedAt,
      ],
    );
  }
}

Future<void> _replayCards(AppDatabase db) async {
  final cards = LocalCardStateStore(db);
  final rows =
      await (db.select(db.reviewEvents)..orderBy([
            (row) => OrderingTerm.asc(row.planId),
            (row) => OrderingTerm.asc(row.canonicalWordKey),
            // Merged rows keep independent counters, so chronological replay
            // must never be driven by totalReviews.
            (row) => OrderingTerm.asc(row.reviewedAt),
            (row) => OrderingTerm.asc(row.totalReviews),
            (row) => OrderingTerm.asc(row.id),
          ]))
          .get();
  final replayed = <String, LearningCard>{};
  for (final row in rows) {
    final key = cardKeyFor(row.planId, row.canonicalWordKey);
    final card =
        replayed[key] ??
        cards.newCard(
          planId: row.planId,
          wordKey: row.canonicalWordKey,
          now: row.reviewedAt.toUtc(),
        );
    final outcome = LocalCardStateStore.review(
      card: card,
      rating: LearningRating.fromWire(row.rating),
      reviewedAt: row.reviewedAt.toUtc(),
      algorithmVersion: row.algorithmVersion,
    );
    replayed[key] = outcome.card;
    await cards.save(outcome.card);
  }
}

Future<Set<String>> _currentPlanIds(AppDatabase db) async {
  final rows = await db.select(db.learningPlans).get();
  return rows.map((row) => row.id).toSet();
}

Future<void> _dropSnapshots(AppDatabase db) async {
  for (final table in const [
    'source_words',
    'canonical_words',
    'canonical_word_sources',
    'canonical_questions',
    'learning_plans',
    'learning_plan_materials',
    'review_events',
    'attempts',
    'daily_items',
    'question_progress',
  ]) {
    await db.customStatement('DROP TABLE IF EXISTS _v14_$table');
  }
}

String _remapLegacyCanonicalKey(String key) {
  Object? decoded;
  try {
    decoded = jsonDecode(key);
  } on FormatException {
    return key;
  }
  if (decoded is! List || decoded.any((part) => part is! String)) {
    return key;
  }
  if (decoded.length == 4) {
    return canonicalWordKey(
      languageCode: decoded[0] as String,
      headword: decoded[2] as String,
      senseKey: decoded[3] as String,
    );
  }
  if (decoded.length == 3) {
    return canonicalWordKey(
      languageCode: decoded[0] as String,
      headword: decoded[1] as String,
      senseKey: decoded[2] as String,
    );
  }
  return key;
}

class _DailyMerge {
  _DailyMerge({
    required this.planId,
    required this.localDate,
    required this.canonicalWordKey,
    required this.itemType,
    required this.status,
    required this.ratedAt,
    required this.learningStage,
    required this.learningCorrectCount,
    required this.learningWrongStreak,
    required this.learningRelearnCount,
    required this.reviewDictationQuestionKey,
    required this.reviewOtherQuestionKey,
    required this.reviewDictationPassedAt,
    required this.reviewOtherPassedAt,
    required this.reviewWrongCount,
    required this.createdAt,
  });

  factory _DailyMerge.fromRow(QueryRow row, String newKey) {
    return _DailyMerge(
      planId: row.read<String>('plan_id'),
      localDate: row.read<String>('local_date'),
      canonicalWordKey: newKey,
      itemType: row.read<String>('item_type'),
      status: row.read<String>('status'),
      ratedAt: row.data['rated_at'] as int?,
      learningStage: row.read<String>('learning_stage'),
      learningCorrectCount: row.read<int>('learning_correct_count'),
      learningWrongStreak: row.read<int>('learning_wrong_streak'),
      learningRelearnCount: row.read<int>('learning_relearn_count'),
      reviewDictationQuestionKey:
          row.data['review_dictation_question_key'] as String?,
      reviewOtherQuestionKey: row.data['review_other_question_key'] as String?,
      reviewDictationPassedAt: row.data['review_dictation_passed_at'] as int?,
      reviewOtherPassedAt: row.data['review_other_passed_at'] as int?,
      reviewWrongCount: row.read<int>('review_wrong_count'),
      createdAt: row.read<int>('created_at'),
    );
  }

  final String planId;
  final String localDate;
  final String canonicalWordKey;
  final String itemType;
  final String status;
  final int? ratedAt;
  final String learningStage;
  final int learningCorrectCount;
  final int learningWrongStreak;
  final int learningRelearnCount;
  final String? reviewDictationQuestionKey;
  final String? reviewOtherQuestionKey;
  final int? reviewDictationPassedAt;
  final int? reviewOtherPassedAt;
  final int reviewWrongCount;
  final int createdAt;

  _DailyMerge merge(_DailyMerge other) {
    final rightIsLater = _isLaterDaily(other, this);
    final dictation = _mergeReviewSlot(
      leftKey: reviewDictationQuestionKey,
      leftPassedAt: reviewDictationPassedAt,
      rightKey: other.reviewDictationQuestionKey,
      rightPassedAt: other.reviewDictationPassedAt,
      rightIsLater: rightIsLater,
    );
    final otherSlot = _mergeReviewSlot(
      leftKey: reviewOtherQuestionKey,
      leftPassedAt: reviewOtherPassedAt,
      rightKey: other.reviewOtherQuestionKey,
      rightPassedAt: other.reviewOtherPassedAt,
      rightIsLater: rightIsLater,
    );
    return _DailyMerge(
      planId: planId,
      localDate: localDate,
      canonicalWordKey: canonicalWordKey,
      itemType: itemType == 'review'
          ? itemType
          : other.itemType == 'review'
          ? other.itemType
          : itemType,
      status: status == 'done' || other.status == 'done' ? 'done' : status,
      ratedAt: _earliestInt(ratedAt, other.ratedAt),
      learningStage: _laterStage(learningStage, other.learningStage),
      learningCorrectCount: _max(
        learningCorrectCount,
        other.learningCorrectCount,
      ),
      learningWrongStreak: _max(learningWrongStreak, other.learningWrongStreak),
      learningRelearnCount: _max(
        learningRelearnCount,
        other.learningRelearnCount,
      ),
      reviewDictationQuestionKey: dictation.key,
      reviewOtherQuestionKey: otherSlot.key,
      reviewDictationPassedAt: dictation.passedAt,
      reviewOtherPassedAt: otherSlot.passedAt,
      reviewWrongCount: _max(reviewWrongCount, other.reviewWrongCount),
      createdAt: _earliestInt(createdAt, other.createdAt)!,
    );
  }
}

class _ReviewSlot {
  const _ReviewSlot({required this.key, required this.passedAt});

  final String? key;
  final int? passedAt;
}

_ReviewSlot _mergeReviewSlot({
  required String? leftKey,
  required int? leftPassedAt,
  required String? rightKey,
  required int? rightPassedAt,
  required bool rightIsLater,
}) {
  if (leftKey == null) {
    return _ReviewSlot(key: rightKey, passedAt: rightPassedAt);
  }
  if (rightKey == null) {
    return _ReviewSlot(key: leftKey, passedAt: leftPassedAt);
  }
  if (leftKey == rightKey) {
    return _ReviewSlot(
      key: leftKey,
      passedAt: _earliestInt(leftPassedAt, rightPassedAt),
    );
  }
  return rightIsLater
      ? _ReviewSlot(key: rightKey, passedAt: rightPassedAt)
      : _ReviewSlot(key: leftKey, passedAt: leftPassedAt);
}

bool _isLaterDaily(_DailyMerge candidate, _DailyMerge current) {
  final candidateStage = _stageOrder.indexOf(candidate.learningStage);
  final currentStage = _stageOrder.indexOf(current.learningStage);
  if (candidateStage != currentStage) {
    return candidateStage > currentStage;
  }
  final candidateDone = candidate.status == 'done';
  final currentDone = current.status == 'done';
  if (candidateDone != currentDone) {
    return candidateDone;
  }
  final candidateRatedAt = candidate.ratedAt;
  final currentRatedAt = current.ratedAt;
  if (candidateRatedAt != currentRatedAt) {
    if (candidateRatedAt == null) return false;
    if (currentRatedAt == null) return true;
    return candidateRatedAt > currentRatedAt;
  }
  if (candidate.learningCorrectCount != current.learningCorrectCount) {
    return candidate.learningCorrectCount > current.learningCorrectCount;
  }
  if (candidate.reviewWrongCount != current.reviewWrongCount) {
    return candidate.reviewWrongCount > current.reviewWrongCount;
  }
  return candidate.createdAt > current.createdAt;
}

class _ReviewRestore {
  const _ReviewRestore({
    required this.id,
    required this.planId,
    required this.canonicalWordKey,
    required this.rating,
    required this.reviewedAt,
    required this.algorithmVersion,
    required this.elapsedDays,
    required this.scheduledDays,
    required this.stability,
    required this.difficulty,
    required this.cardPhase,
    required this.learningStepIndex,
    required this.reps,
    required this.lapses,
  });

  final String id;
  final String planId;
  final String canonicalWordKey;
  final String rating;
  final int reviewedAt;
  final String algorithmVersion;
  final int elapsedDays;
  final int scheduledDays;
  final double stability;
  final double difficulty;
  final String cardPhase;
  final int? learningStepIndex;
  final int reps;
  final int lapses;
}

class _ProgressMerge {
  const _ProgressMerge({
    required this.planId,
    required this.localDate,
    required this.canonicalWordKey,
    required this.canonicalQuestionKey,
    required this.passedAt,
  });

  final String planId;
  final String localDate;
  final String canonicalWordKey;
  final String canonicalQuestionKey;
  final int passedAt;

  _ProgressMerge merge(_ProgressMerge other) => _ProgressMerge(
    planId: planId,
    localDate: localDate,
    canonicalWordKey: canonicalWordKey,
    canonicalQuestionKey: canonicalQuestionKey,
    passedAt: _earliestInt(passedAt, other.passedAt)!,
  );
}

const List<String> _stageOrder = [
  'card',
  'initial_check',
  'after_initial_check',
  'practice',
  'relearn',
];

String _laterStage(String left, String right) {
  final leftIndex = _stageOrder.indexOf(left);
  final rightIndex = _stageOrder.indexOf(right);
  return rightIndex > leftIndex ? right : left;
}

int? _earliestInt(int? left, int? right) {
  if (left == null) return right;
  if (right == null) return left;
  return left <= right ? left : right;
}

int _max(int left, int right) => left >= right ? left : right;
