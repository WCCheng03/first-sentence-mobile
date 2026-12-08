import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_activity_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);
const String _packId = 'pack.activity.en';

LearningQuestion _question(String id, String headword) {
  return LearningQuestion(
    id: id,
    wordId: id,
    type: LearningQuestionType.choice,
    stem: 'Choose $headword.',
    options: [headword, 'other'],
    answers: [headword],
  );
}

LearningWord _word(String headword) {
  return LearningWord(
    id: 'word.$headword',
    headword: headword,
    senseKey: headword,
    definitions: ['definition of $headword'],
    forms: [LearningForm(key: 'base', text: headword)],
    questions: [
      _question('$headword.general', headword),
      LearningQuestion(
        id: '$headword.base',
        wordId: 'word.$headword',
        type: LearningQuestionType.fillBlank,
        formKey: 'base',
        stem: 'Write ___.',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$headword.dictation',
        wordId: 'word.$headword',
        type: LearningQuestionType.dictation,
        formKey: 'base',
        stem: 'Spell ___.',
        answers: [headword],
      ),
    ],
  );
}

LearningPack _pack() {
  return LearningPack(
    id: _packId,
    version: 1,
    title: 'Activity',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [_word('study'), _word('review')],
  );
}

Future<void> _applyPack(LearningLibraryRepository library) async {
  final preview = await library.previewContentImport(
    LearningContentFile(packs: [_pack()]),
  );
  await library.applyContentImport(ContentImportPlan.fromPreview(preview));
}

DailyItemRow _daily({
  required LearningPlan plan,
  required String wordKey,
  required String localDate,
  required DailyItemType type,
  required DateTime createdAt,
}) {
  return DailyItemRow(
    planId: plan.id,
    localDate: localDate,
    canonicalWordKey: wordKey,
    itemType: type.wire,
    status: DailyItemStatus.done.wire,
    ratedAt: createdAt,
    learningStage: LearningWordStage.card.wire,
    learningCorrectCount: 0,
    learningWrongStreak: 0,
    learningRelearnCount: 0,
    reviewWrongCount: 0,
    createdAt: createdAt,
  );
}

ReviewEventRow _review({
  required String id,
  required LearningPlan plan,
  required String wordKey,
  required DateTime reviewedAt,
}) {
  return ReviewEventRow(
    id: id,
    planId: plan.id,
    canonicalWordKey: wordKey,
    rating: LearningRating.good.wire,
    reviewedAt: reviewedAt,
    algorithmVersion: 'fsrs-2.0.1',
    elapsedDays: 0,
    scheduledDays: 1,
    stability: 2.5,
    difficulty: 4.2,
    cardPhase: 'review',
    reps: 1,
    lapses: 0,
    totalReviews: 1,
  );
}

Future<LearningActivityData?> _firstMonth(
  LearningActivityRepository repository,
  LearningPlan plan,
  DateTime month,
) {
  return repository.watchMonth(plan, month).first;
}

void main() {
  late AppDatabase db;
  late FixedLearningClock clock;
  late LearningLibraryRepository library;
  late LearningActivityRepository activity;
  late LearningPlan plan;
  late CanonicalWord study;
  late CanonicalWord review;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedLearningClock(_now);
    library = LearningLibraryRepository(db, clock: clock);
    activity = LearningActivityRepository(db, library: library, clock: clock);
    await _applyPack(library);
    plan = await library.savePlan(
      languageCode: 'en',
      materialIds: const [_packId],
      dailyNewCount: 2,
    );
    final words = await library.matchingWords(plan);
    study = words.firstWhere((word) => word.headword == 'study');
    review = words.firstWhere((word) => word.headword == 'review');
  });

  test(
    'monthly activity excludes new-word completion events from reviews',
    () async {
      await db
          .into(db.dailyItems)
          .insert(
            _daily(
              plan: plan,
              wordKey: study.key,
              localDate: '2026-10-22',
              type: DailyItemType.newItem,
              createdAt: _now,
            ),
          );
      await db
          .into(db.reviewEvents)
          .insert(
            _review(
              id: 'new-completion',
              plan: plan,
              wordKey: study.key,
              reviewedAt: _now,
            ),
          );

      final data = await _firstMonth(activity, plan, DateTime(2026, 10));

      expect(data, isNotNull);
      expect(data!.days.single.newWords.map((word) => word.wordKey), [
        study.key,
      ]);
      expect(data.days.single.reviewedWords, isEmpty);
      expect(data.reviewEventCount, 0);
    },
  );

  test(
    'monthly activity counts later reviews after a new-word completion',
    () async {
      await db
          .into(db.dailyItems)
          .insert(
            _daily(
              plan: plan,
              wordKey: study.key,
              localDate: '2026-10-22',
              type: DailyItemType.newItem,
              createdAt: _now,
            ),
          );
      await db
          .into(db.reviewEvents)
          .insert(
            _review(
              id: 'new-completion',
              plan: plan,
              wordKey: study.key,
              reviewedAt: _now,
            ),
          );
      await db
          .into(db.reviewEvents)
          .insert(
            _review(
              id: 'later-review',
              plan: plan,
              wordKey: study.key,
              reviewedAt: _now.add(const Duration(minutes: 1)),
            ),
          );

      final data = await _firstMonth(activity, plan, DateTime(2026, 10));

      expect(data!.days.single.newWords, hasLength(1));
      expect(data.days.single.reviewedWords, hasLength(1));
      expect(data.days.single.reviewedWords.single.reviewCount, 1);
      expect(data.reviewEventCount, 1);
    },
  );

  test('monthly activity dedupes repeated reviews per day but counts events monthly', () async {
    await db
        .into(db.dailyItems)
        .insert(
          _daily(
            plan: plan,
            wordKey: review.key,
            localDate: '2026-10-22',
            type: DailyItemType.review,
            createdAt: _now,
          ),
        );
    await db
        .into(db.reviewEvents)
        .insert(
          _review(
            id: 'review-1',
            plan: plan,
            wordKey: review.key,
            reviewedAt: _now,
          ),
        );
    await db
        .into(db.reviewEvents)
        .insert(
          _review(
            id: 'review-2',
            plan: plan,
            wordKey: review.key,
            reviewedAt: _now.add(const Duration(minutes: 1)),
          ),
        );

    final data = await _firstMonth(activity, plan, DateTime(2026, 10));

    expect(data!.days.single.reviewedWords, hasLength(1));
    expect(data.days.single.reviewedWords.single.reviewCount, 2);
    expect(data.reviewEventCount, 2);
    expect(data.newWordCount, 0);
  });

  test(
    'monthly activity keeps historical words after language change',
    () async {
      await db
          .into(db.dailyItems)
          .insert(
            _daily(
              plan: plan,
              wordKey: study.key,
              localDate: '2026-10-22',
              type: DailyItemType.newItem,
              createdAt: _now,
            ),
          );
      await db.customStatement(
        'UPDATE learning_plans SET language_code = ? WHERE id = ?',
        ['ja', plan.id],
      );

      final data = await _firstMonth(activity, plan, DateTime(2026, 10));

      expect(data!.days.single.newWords.single.word?.headword, 'study');
    },
  );

  test('monthly activity excludes adjacent months', () async {
    await db
        .into(db.dailyItems)
        .insert(
          _daily(
            plan: plan,
            wordKey: study.key,
            localDate: '2026-09-30',
            type: DailyItemType.newItem,
            createdAt: DateTime.utc(2026, 9, 30, 8),
          ),
        );
    await db
        .into(db.dailyItems)
        .insert(
          _daily(
            plan: plan,
            wordKey: study.key,
            localDate: '2026-10-01',
            type: DailyItemType.newItem,
            createdAt: DateTime.utc(2026, 10, 1, 8),
          ),
        );
    await db
        .into(db.dailyItems)
        .insert(
          _daily(
            plan: plan,
            wordKey: study.key,
            localDate: '2026-11-01',
            type: DailyItemType.newItem,
            createdAt: DateTime.utc(2026, 11, 1, 8),
          ),
        );

    final data = await _firstMonth(activity, plan, DateTime(2026, 10));

    expect(data!.days.map((day) => day.localDate), ['2026-10-01']);
  });

  test('monthly activity returns empty data for an empty month', () async {
    final data = await _firstMonth(activity, plan, DateTime(2026, 11));

    expect(data, isNotNull);
    expect(data!.days, isEmpty);
    expect(data.activeDayCount, 0);
    expect(data.newWordCount, 0);
    expect(data.reviewEventCount, 0);
  });
}
