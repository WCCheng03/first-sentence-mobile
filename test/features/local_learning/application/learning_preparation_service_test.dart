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

  test('ensureBootstrap backfills canonical definitions once', () async {
    await _importDefinitionSources(library);
    await _replaceCanonicalDefinition(db, '["n.银行n.银行（金融机构）"]');

    await preparation.ensureBootstrap();

    expect(await _canonicalDefinitions(db), '["n.银行（金融机构）"]');
    expect(await _definitionBackfillMarkerCount(db), 1);

    await _replaceCanonicalDefinition(db, '["stale"]');
    await preparation.ensureBootstrap();
    expect(await _canonicalDefinitions(db), '["stale"]');
  });

  test(
    'definition backfill rolls back when the marker cannot be written',
    () async {
      await _importDefinitionSources(library);
      await _replaceCanonicalDefinition(db, '["n.银行n.银行（金融机构）"]');
      await db.customStatement('''
      CREATE TRIGGER reject_definition_backfill_marker
      BEFORE INSERT ON sync_state
      WHEN NEW.key = 'learning.canonical_definitions.pos_merge.v1'
      BEGIN
        SELECT RAISE(ABORT, 'marker rejected');
      END;
      ''');

      await expectLater(preparation.ensureBootstrap(), throwsA(anything));

      expect(await _canonicalDefinitions(db), '["n.银行n.银行（金融机构）"]');
      expect(await _definitionBackfillMarkerCount(db), 0);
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

LearningWord _word(
  String headword, {
  List<String> definitions = const ['definition'],
  String? id,
  String? senseKey,
}) {
  final wordId = id ?? 'preparation.${headword.toLowerCase()}';
  return LearningWord(
    id: wordId,
    headword: headword,
    senseKey: senseKey ?? headword.toLowerCase(),
    definitions: definitions,
    forms: [LearningForm(key: 'base', text: headword)],
    questions: [
      LearningQuestion(
        id: '$wordId.general',
        wordId: wordId,
        type: LearningQuestionType.choice,
        stem: 'Choose $headword.',
        options: const ['definition', 'other'],
        answers: const ['definition'],
      ),
      LearningQuestion(
        id: '$wordId.base.fill',
        wordId: wordId,
        type: LearningQuestionType.fillBlank,
        formKey: 'base',
        stem: 'Write the base form: ___',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$wordId.base.dictation',
        wordId: wordId,
        type: LearningQuestionType.dictation,
        formKey: 'base',
        stem: 'Spell the base form.',
        answers: [headword],
      ),
    ],
  );
}

Future<void> _importDefinitionSources(LearningLibraryRepository library) async {
  final preview = await library.previewContentImport(
    LearningContentFile(
      packs: [
        LearningPack(
          id: 'definition.a',
          version: 1,
          title: 'Definition A',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [
            _word(
              'bank',
              definitions: const ['n.银行'],
              id: 'definition.a.bank',
              senseKey: 'financial-institution',
            ),
          ],
        ),
        LearningPack(
          id: 'definition.b',
          version: 1,
          title: 'Definition B',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [
            _word(
              'bank',
              definitions: const ['n.银行（金融机构）'],
              id: 'definition.b.bank',
              senseKey: 'financial-institution',
            ),
          ],
        ),
      ],
    ),
  );
  await library.applyContentImport(ContentImportPlan.fromPreview(preview));
}

Future<void> _replaceCanonicalDefinition(
  AppDatabase db,
  String definitionsJson,
) async {
  await (db.update(db.canonicalWords)
        ..where((row) => row.headword.equals('bank')))
      .write(CanonicalWordsCompanion(definitionsJson: Value(definitionsJson)));
}

Future<String> _canonicalDefinitions(AppDatabase db) async {
  final row = await (db.select(
    db.canonicalWords,
  )..where((row) => row.headword.equals('bank'))).getSingle();
  return row.definitionsJson;
}

Future<int> _definitionBackfillMarkerCount(AppDatabase db) async {
  final rows =
      await (db.select(db.syncState)..where(
            (row) =>
                row.key.equals('learning.canonical_definitions.pos_merge.v1'),
          ))
          .get();
  return rows.length;
}
