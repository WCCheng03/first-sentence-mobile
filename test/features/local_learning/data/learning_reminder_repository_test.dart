import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_reminder_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';

void main() {
  late AppDatabase db;
  late LearningReminderRepository repository;
  final now = DateTime.utc(2026, 11, 19, 12);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = LearningReminderRepository(db, clock: FixedLearningClock(now));
  });

  tearDown(() => db.close());

  test('missing row reads defaults without writing', () async {
    expect(await repository.loadConfig(), LearningReminderConfig.defaults);
    expect(await db.select(db.learningReminderSettings).get(), isEmpty);
  });

  test('save upserts one current row and watch emits it', () async {
    final watched = repository.watchConfig().take(2).toList();
    await Future<void>.delayed(Duration.zero);

    await repository.saveConfig(
      const LearningReminderConfig(enabled: true, minuteOfDay: 7 * 60 + 15),
    );

    final configs = await watched;
    expect(configs.last.enabled, isTrue);
    expect(configs.last.minuteOfDay, 435);
    expect(await db.select(db.learningReminderSettings).get(), hasLength(1));

    await repository.saveConfig(
      const LearningReminderConfig(enabled: false, minuteOfDay: 8 * 60),
    );
    final rows = await db.select(db.learningReminderSettings).get();
    expect(rows, hasLength(1));
    expect(rows.single.minuteOfDay, 480);
  });
}
