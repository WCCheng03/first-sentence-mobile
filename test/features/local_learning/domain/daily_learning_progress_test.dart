import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_mappers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  group('two-phase daily learning progress', () {
    test('wire values round-trip', () {
      expect(LearningWordStage.values.map((stage) => stage.wire), [
        'card',
        'initial_check',
        'after_initial_check',
        'practice',
        'relearn',
      ]);
      expect(ReviewQuestionSlot.values.map((slot) => slot.wire), [
        'dictation',
        'other',
      ]);
      for (final stage in LearningWordStage.values) {
        expect(LearningWordStage.fromWire(stage.wire), stage);
      }
      for (final slot in ReviewQuestionSlot.values) {
        expect(ReviewQuestionSlot.fromWire(slot.wire), slot);
      }

      expect(
        LearningWordStage.fromWire('after_initial_check'),
        LearningWordStage.afterInitialCheck,
      );
      expect(ReviewQuestionSlot.fromWire('other'), ReviewQuestionSlot.other);
    });

    test('daily item defaults to the learning-card phase', () {
      final item = DailyItem(
        planId: 'plan',
        localDate: '2026-10-30',
        canonicalWordKey: 'word',
        itemType: DailyItemType.newItem,
        status: DailyItemStatus.pending,
        createdAt: DateTime.utc(2026, 10, 30),
      );

      expect(item.learningStage, LearningWordStage.card);
      expect(item.learningCorrectCount, 0);
      expect(item.learningWrongStreak, 0);
      expect(item.learningRelearnCount, 0);
      expect(item.learningDictationPassedAt, isNull);
      expect(item.reviewDictationQuestionKey, isNull);
      expect(item.reviewOtherQuestionKey, isNull);
      expect(item.reviewDictationPassedAt, isNull);
      expect(item.reviewOtherPassedAt, isNull);
      expect(item.reviewWrongCount, 0);
    });

    test('daily item exposes slot readers and completion flags', () {
      final dictationPassedAt = DateTime.utc(2026, 10, 30, 8);
      final otherPassedAt = DateTime.utc(2026, 10, 30, 9);
      final item = DailyItem(
        planId: 'plan',
        localDate: '2026-10-30',
        canonicalWordKey: 'word',
        itemType: DailyItemType.review,
        status: DailyItemStatus.done,
        createdAt: DateTime.utc(2026, 10, 30),
        learningCorrectCount: 3,
        learningDictationPassedAt: DateTime.utc(2026, 10, 30, 7),
        reviewDictationQuestionKey: 'dictation-key',
        reviewOtherQuestionKey: 'other-key',
        reviewDictationPassedAt: dictationPassedAt,
        reviewOtherPassedAt: otherPassedAt,
      );

      expect(
        item.reviewQuestionKey(ReviewQuestionSlot.dictation),
        'dictation-key',
      );
      expect(item.reviewQuestionKey(ReviewQuestionSlot.other), 'other-key');
      expect(
        item.reviewPassedAt(ReviewQuestionSlot.dictation),
        dictationPassedAt,
      );
      expect(item.reviewPassedAt(ReviewQuestionSlot.other), otherPassedAt);
      expect(item.learningComplete, isTrue);
      expect(item.reviewComplete, isTrue);
    });

    test('daily item row mapping preserves two-phase progress', () {
      final dictationPassedAt = DateTime.utc(2026, 10, 30, 8);
      final otherPassedAt = DateTime.utc(2026, 10, 30, 9);
      final item = DailyItem(
        planId: 'plan',
        localDate: '2026-10-30',
        canonicalWordKey: 'word',
        itemType: DailyItemType.review,
        status: DailyItemStatus.pending,
        createdAt: DateTime.utc(2026, 10, 30),
        learningStage: LearningWordStage.practice,
        learningCorrectCount: 2,
        learningWrongStreak: 1,
        learningRelearnCount: 1,
        learningDictationPassedAt: DateTime.utc(2026, 10, 30, 7),
        reviewDictationQuestionKey: 'dictation-key',
        reviewOtherQuestionKey: 'other-key',
        reviewDictationPassedAt: dictationPassedAt,
        reviewOtherPassedAt: otherPassedAt,
        reviewWrongCount: 3,
      );

      final roundTrip = dailyItemFromRow(dailyItemToRow(item));

      expect(roundTrip.learningStage, LearningWordStage.practice);
      expect(roundTrip.learningCorrectCount, 2);
      expect(roundTrip.learningWrongStreak, 1);
      expect(roundTrip.learningRelearnCount, 1);
      expect(
        roundTrip.learningDictationPassedAt,
        DateTime.utc(2026, 10, 30, 7),
      );
      expect(roundTrip.reviewDictationQuestionKey, 'dictation-key');
      expect(roundTrip.reviewOtherQuestionKey, 'other-key');
      expect(roundTrip.reviewDictationPassedAt, dictationPassedAt);
      expect(roundTrip.reviewOtherPassedAt, otherPassedAt);
      expect(roundTrip.reviewWrongCount, 3);
    });

    test('daily item stores two-phase progress', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      expect(db.schemaVersion, 24);
      final now = DateTime.utc(2026, 10, 30);
      await db
          .into(db.learningPlans)
          .insert(
            LearningPlansCompanion.insert(
              id: 'plan',
              languageCode: 'en',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db
          .into(db.dailyItems)
          .insert(
            DailyItemsCompanion.insert(
              planId: 'plan',
              localDate: '2026-10-30',
              canonicalWordKey: 'word',
              itemType: DailyItemType.newItem.wire,
              createdAt: now,
              learningStage: const Value('after_initial_check'),
              learningCorrectCount: const Value(2),
              learningWrongStreak: const Value(1),
              learningRelearnCount: const Value(1),
              learningDictationPassedAt: Value(DateTime.utc(2026, 10, 30, 7)),
              reviewWrongCount: const Value(2),
            ),
          );
      final row = await db.select(db.dailyItems).getSingle();
      expect(row.learningStage, 'after_initial_check');
      expect(row.learningCorrectCount, 2);
      expect(row.learningWrongStreak, 1);
      expect(row.learningRelearnCount, 1);
      expect(
        row.learningDictationPassedAt?.toUtc(),
        DateTime.utc(2026, 10, 30, 7),
      );
      expect(row.reviewWrongCount, 2);
    });
  });
}
