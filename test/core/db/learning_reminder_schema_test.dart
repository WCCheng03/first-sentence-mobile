import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';

void main() {
  test('schema v21 creates reminder and AI activity tables', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    expect(db.schemaVersion, 30);
    expect(await db.select(db.learningReminderSettings).get(), isEmpty);
    expect(await db.select(db.localAiActivityDays).get(), isEmpty);
  });

  test('v19 upgrade creates only the additive tables', () async {
    final db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (database) {
          database.execute('PRAGMA user_version = 19');
        },
      ),
    );
    addTearDown(db.close);

    await db.customSelect('SELECT 1').get();
    expect(db.schemaVersion, 30);
    final rows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name IN ('learning_reminder_settings', 'local_ai_activity_days')",
        )
        .get();
    expect(rows.map((row) => row.read<String>('name')).toSet(), {
      'learning_reminder_settings',
      'local_ai_activity_days',
    });
  });

  test('reminder minute range is enforced by the database', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await expectLater(
      db.customStatement(
        "INSERT INTO learning_reminder_settings "
        "(id, enabled, minute_of_day, updated_at) "
        "VALUES ('current', 1, 1440, 0)",
      ),
      throwsA(anything),
    );
  });
}
