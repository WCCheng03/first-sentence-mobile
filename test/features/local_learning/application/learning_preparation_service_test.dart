import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_preparation_service.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_catalog_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_source_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_mappers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final DateTime _now = DateTime.utc(2026, 11, 9, 8);
const String _localDate = '2026-11-09';
const String _packId = 'preparation.pack';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LearningLibraryRepository library;
  late LearningLanguageRepository languages;
  late StudyRepository study;
  late LearningPreparationService preparation;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedLearningClock(_now);
    library = LearningLibraryRepository(db, clock: clock);
    languages = LearningLanguageRepository(db, clock: clock);
    study = StudyRepository(db, clock: clock, library: library);
    preparation = LearningPreparationService(
      library: library,
      languages: languages,
      study: study,
      clock: clock,
    );
  });

  Future<LearningPlan> importPlan(
    List<String> headwords, {
    required int dailyNewCount,
  }) async {
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [_pack(headwords)]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    return library.savePlan(
      languageCode: 'en',
      materialIds: const [_packId],
      dailyNewCount: dailyNewCount,
    );
  }

  Future<List<String>> pendingNewKeys(String planId) async {
    final rows =
        await (db.select(db.dailyItems)..where(
              (row) =>
                  row.planId.equals(planId) &
                  row.localDate.equals(_localDate) &
                  row.itemType.equals(DailyItemType.newItem.wire) &
                  row.status.equals(DailyItemStatus.pending.wire),
            ))
            .get();
    return [for (final row in rows) row.canonicalWordKey]..sort();
  }

  Future<int> dailyItemCount(String planId) async {
    final count = countAll();
    final query = db.selectOnly(db.dailyItems)
      ..addColumns([count])
      ..where(
        db.dailyItems.planId.equals(planId) &
            db.dailyItems.localDate.equals(_localDate),
      );
    return (await query.getSingle()).read(count) ?? 0;
  }

  Future<void> appendSourceWord(String packId, LearningWord word) async {
    final existing = await (db.select(
      db.sourceWords,
    )..where((row) => row.packId.equals(packId))).get();
    await db
        .into(db.sourceWords)
        .insert(
          sourceWordToRow(word, packId: packId, sortIndex: existing.length),
        );
    final sources = LearningLibrarySourceStore(db);
    await LearningLibraryCatalogStore(
      db,
      sources,
      clock: FixedLearningClock(_now),
    ).rebuildCatalog();
  }

  test(
    'ensureBootstrap seeds the language catalog from imported packs',
    () async {
      await db
          .into(db.learningPacks)
          .insert(
            LearningPacksCompanion.insert(
              id: _packId,
              version: 1,
              title: 'Preparation pack',
              languageCode: 'en',
              languageName: 'English',
              contentHash: 'preparation-hash',
              createdAt: _now,
              updatedAt: _now,
            ),
          );
      expect(await languages.listLanguages(), isEmpty);

      await preparation.ensureBootstrap();

      expect(
        (await languages.listLanguages()).map((language) => language.code),
        contains('en'),
      );
    },
  );

  test(
    'prepareCurrentDay is idempotent for an unchanged plan signature',
    () async {
      final plan = await importPlan([
        'alpha',
        'beta',
        'gamma',
      ], dailyNewCount: 2);

      await preparation.prepareCurrentDay(plan, now: _now);
      final beforeKeys = await pendingNewKeys(plan.id);
      final beforeCount = await dailyItemCount(plan.id);

      await preparation.prepareCurrentDay(plan, now: _now);
      final afterKeys = await pendingNewKeys(plan.id);
      final afterCount = await dailyItemCount(plan.id);

      expect(beforeKeys, hasLength(2));
      expect(afterKeys, beforeKeys);
      expect(afterCount, beforeCount);
    },
  );

  test(
    'same-plan material content changes do not alter today new items',
    () async {
      final plan = await importPlan([
        'alpha',
        'beta',
        'gamma',
      ], dailyNewCount: 1);
      await preparation.prepareCurrentDay(plan, now: _now);
      final beforeKeys = await pendingNewKeys(plan.id);
      expect(beforeKeys, hasLength(1));

      await appendSourceWord(plan.materialIds.single, _word('delta'));
      expect(await library.matchingWords(plan), hasLength(4));

      await preparation.prepareCurrentDay(plan, now: _now);
      final afterKeys = await pendingNewKeys(plan.id);

      expect(afterKeys, beforeKeys);
      expect(afterKeys, hasLength(1));
    },
  );

  test('dailyNewCount change rebalances unstarted pending new items', () async {
    final plan = await importPlan([
      'alpha',
      'beta',
      'gamma',
      'delta',
    ], dailyNewCount: 1);
    await preparation.prepareCurrentDay(plan, now: _now);
    expect(await pendingNewKeys(plan.id), hasLength(1));

    final updatedPlan = await library.savePlan(
      languageCode: plan.languageCode,
      materialIds: plan.materialIds,
      dailyNewCount: 2,
    );
    await preparation.prepareCurrentDay(updatedPlan, now: _now);

    final rebalancedKeys = await pendingNewKeys(updatedPlan.id);
    expect(rebalancedKeys, hasLength(2));

    await preparation.prepareCurrentDay(updatedPlan, now: _now);
    expect(await pendingNewKeys(updatedPlan.id), rebalancedKeys);
  });
}

LearningPack _pack(List<String> headwords) {
  return LearningPack(
    id: _packId,
    version: 1,
    title: 'Preparation pack',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [for (final headword in headwords) _word(headword)],
  );
}

LearningWord _word(String headword) {
  final id = 'preparation.${headword.toLowerCase()}';
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: headword.toLowerCase(),
    definitions: const ['definition'],
    forms: [LearningForm(key: 'base', text: headword)],
    questions: [
      LearningQuestion(
        id: '$id.general',
        wordId: id,
        type: LearningQuestionType.choice,
        stem: 'Choose $headword.',
        options: const ['definition', 'other'],
        answers: const ['definition'],
      ),
      LearningQuestion(
        id: '$id.base.fill',
        wordId: id,
        type: LearningQuestionType.fillBlank,
        formKey: 'base',
        stem: 'Write the base form: ___',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$id.base.dictation',
        wordId: id,
        type: LearningQuestionType.dictation,
        formKey: 'base',
        stem: 'Spell the base form.',
        answers: [headword],
      ),
    ],
  );
}
