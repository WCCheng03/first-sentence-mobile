import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';

void main() {
  group('AppDatabase.tableChanges', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('tableChanges only emits for subscribed tables', () async {
      final emissions = <void>[];
      final sub = db
          .tableChanges(<String>{'learning_packs'})
          .listen(emissions.add);

      await Future<void>.delayed(Duration.zero);

      await db
          .into(db.learningPacks)
          .insert(
            LearningPacksCompanion.insert(
              id: 'pack-1',
              version: 1,
              title: 'Pack',
              languageCode: 'en',
              languageName: 'English',
              contentHash: 'hash-1',
              createdAt: DateTime(2024),
              updatedAt: DateTime(2024),
            ),
          );
      await Future<void>.delayed(Duration.zero);

      await db
          .into(db.learningPlans)
          .insert(
            LearningPlansCompanion.insert(
              id: 'plan-1',
              languageCode: 'en',
              createdAt: DateTime(2024),
              updatedAt: DateTime(2024),
            ),
          );
      await Future<void>.delayed(Duration.zero);

      expect(emissions.length, 1, reason: 'learningPlans is not subscribed');

      await sub.cancel();
    });
  });
}
