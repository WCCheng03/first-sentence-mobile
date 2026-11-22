import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final DateTime _now = DateTime.utc(2026, 11, 9, 8);
const String _packId = 'reactive.stats.pack';

LearningQuestion _question(
  String id,
  String headword,
  LearningQuestionType type, {
  String? formKey,
}) {
  return LearningQuestion(
    id: id,
    type: type,
    formKey: formKey,
    stem: type == LearningQuestionType.fillBlank
        ? 'Write $headword: ___'
        : '${type.jsonValue} $headword',
    options: type == LearningQuestionType.choice
        ? const ['definition', 'other']
        : const [],
    answers: type == LearningQuestionType.choice
        ? const ['definition']
        : [headword],
  );
}

LearningWord _word(String headword) {
  return LearningWord(
    id: 'stats.$headword',
    headword: headword,
    senseKey: headword,
    definitions: const ['definition'],
    forms: [LearningForm(key: 'base', text: headword)],
    questions: [
      _question(
        'stats.$headword.general',
        headword,
        LearningQuestionType.choice,
      ),
      _question(
        'stats.$headword.base.fill',
        headword,
        LearningQuestionType.fillBlank,
        formKey: 'base',
      ),
      _question(
        'stats.$headword.base.dictation',
        headword,
        LearningQuestionType.dictation,
        formKey: 'base',
      ),
    ],
  );
}

final class _CountingLibrary extends LearningLibraryRepository {
  _CountingLibrary(super.database, {super.clock});

  int matchingWordsIncludingMasteredCalls = 0;
  int matchingWordsCalls = 0;

  @override
  Future<List<CanonicalWord>> matchingWords(LearningPlan plan) {
    matchingWordsCalls++;
    return super.matchingWords(plan);
  }

  @override
  Future<List<CanonicalWord>> matchingWordsIncludingMastered(
    LearningPlan plan,
  ) {
    matchingWordsIncludingMasteredCalls++;
    return super.matchingWordsIncludingMastered(plan);
  }
}

void main() {
  late AppDatabase db;
  late FixedLearningClock clock;
  late LearningLibraryRepository library;
  late StudyRepository study;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedLearningClock(_now);
    library = LearningLibraryRepository(db, clock: clock);
    study = StudyRepository(db, clock: clock, library: library);
  });

  test(
    'overviewForPlan does not call matchingWordsIncludingMastered',
    () async {
      final pack = LearningPack(
        id: _packId,
        version: 1,
        title: 'Stats pack',
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: [_word('alpha'), _word('beta')],
      );
      final preview = await library.previewContentImport(
        LearningContentFile(packs: [pack]),
      );
      await library.applyContentImport(ContentImportPlan.fromPreview(preview));
      final plan = await library.savePlan(
        languageCode: 'en',
        materialIds: const [_packId],
        dailyNewCount: 2,
      );
      await study.loadOrCreateDay(plan: plan, clock: clock);
      final beta = (await library.matchingWordsIncludingMastered(plan))
          .singleWhere((word) => word.headword == 'beta');
      await MasteredWordStore(db).markMastered(
        canonicalWordKey: beta.key,
        languageCode: beta.languageCode,
        masteredAt: _now,
      );
      await study.removePendingItemsForWord(beta.key);
      await (db.delete(db.learningCards)..where(
            (row) =>
                row.planId.equals(plan.id) &
                row.canonicalWordKey.equals(beta.key),
          ))
          .go();

      final counting = _CountingLibrary(db, clock: clock);
      final stats = LearningStatsRepository(
        db,
        clock: clock,
        library: counting,
      );

      final overview = await stats.overviewForPlan(plan);

      expect(counting.matchingWordsIncludingMasteredCalls, 0);
      expect(counting.matchingWordsCalls, 0);
      expect(overview.totalCount, 2);
      expect(overview.learnedCount, 1);
      expect(overview.masteredCount, 1);
      expect(overview.dueCount, 1);
    },
  );

  test('overviewForPlan handles a large plan scope', () async {
    const wordCount = 2000;
    const planId = 'large.stats.plan';
    const packId = 'large.stats.pack';
    final plan = LearningPlan(
      id: planId,
      languageCode: 'en',
      materialIds: const [packId],
      dailyNewCount: 20,
      createdAt: _now,
      updatedAt: _now,
    );

    await db.transaction(() async {
      await db
          .into(db.learningPacks)
          .insert(
            LearningPacksCompanion.insert(
              id: packId,
              version: 1,
              title: 'Large stats pack',
              languageCode: 'en',
              languageName: 'English',
              contentHash: 'large-stats',
              createdAt: _now,
              updatedAt: _now,
            ),
          );
      await db
          .into(db.learningPlans)
          .insert(
            LearningPlansCompanion.insert(
              id: planId,
              languageCode: 'en',
              createdAt: _now,
              updatedAt: _now,
            ),
          );
      await db
          .into(db.learningPlanMaterials)
          .insert(
            LearningPlanMaterialsCompanion.insert(
              planId: planId,
              packId: packId,
            ),
          );

      await db.batch((batch) {
        batch.insertAll(db.sourceWords, [
          for (var index = 0; index < wordCount; index++)
            SourceWordsCompanion.insert(
              packId: packId,
              id: 'source-$index',
              sortIndex: index,
              headword: 'word-$index',
              senseKey: 'sense-$index',
              definitionsJson: '["definition"]',
            ),
        ]);
        batch.insertAll(db.canonicalWords, [
          for (var index = 0; index < wordCount; index++)
            CanonicalWordsCompanion.insert(
              key: 'word-key-$index',
              languageCode: 'en',
              headword: 'word-$index',
              senseKey: 'sense-$index',
              definitionsJson: '["definition"]',
            ),
        ]);
        batch.insertAll(db.canonicalWordSources, [
          for (var index = 0; index < wordCount; index++)
            CanonicalWordSourcesCompanion.insert(
              canonicalWordKey: 'word-key-$index',
              packId: packId,
              sourceWordId: 'source-$index',
            ),
        ]);
        batch.insertAll(db.learningCards, [
          for (var index = 0; index < wordCount - 1; index++)
            LearningCardsCompanion.insert(
              cardKey: '$planId:word-key-$index',
              planId: planId,
              canonicalWordKey: 'word-key-$index',
              stability: 1,
              difficulty: 1,
              dueDate: index >= 1000 && index < 1500
                  ? _now.subtract(const Duration(days: 1))
                  : _now.add(const Duration(days: 1)),
              lastReview: index < 1000
                  ? Value<DateTime?>(_now.subtract(const Duration(days: 1)))
                  : const Value.absent(),
              scheduledDays: Value(index < 500 ? 30 : 10),
              state: Value(index < 1000 ? 'review' : 'newCard'),
              createdAt: _now,
              updatedAt: _now,
            ),
        ]);
        batch.insertAll(db.dailyItems, [
          for (var index = 0; index < 1000; index++)
            DailyItemsCompanion.insert(
              planId: planId,
              localDate: index < 500 ? '2026-11-01' : '2026-11-02',
              canonicalWordKey: 'word-key-$index',
              itemType: 'new',
              status: Value(index < 500 ? 'done' : 'pending'),
              createdAt: _now,
            ),
        ]);
      });

      await db
          .into(db.masteredWords)
          .insert(
            MasteredWordsCompanion.insert(
              canonicalWordKey: 'word-key-${wordCount - 1}',
              languageCode: 'en',
              masteredAt: _now,
            ),
          );
    });

    final overview = await LearningStatsRepository(
      db,
      clock: clock,
    ).overviewForPlan(plan);

    expect(overview.totalCount, wordCount);
    expect(overview.learnedCount, 1001);
    expect(overview.masteredCount, 501);
    expect(overview.dueCount, 500);
    expect(overview.completedDayCount, 1);
  });
}
