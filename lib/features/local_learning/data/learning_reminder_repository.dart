import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_reminder.dart';

class LearningReminderRepository {
  LearningReminderRepository(this._database, {LearningClock? clock})
    : _clock = clock ?? const SystemLearningClock();

  static const _currentId = 'current';

  final AppDatabase _database;
  final LearningClock _clock;

  Future<LearningReminderConfig> loadConfig() async {
    final row = await (_database.select(
      _database.learningReminderSettings,
    )..where((table) => table.id.equals(_currentId))).getSingleOrNull();
    return _configFromRow(row);
  }

  Stream<LearningReminderConfig> watchConfig() {
    return (_database.select(_database.learningReminderSettings)
          ..where((table) => table.id.equals(_currentId)))
        .watchSingleOrNull()
        .map(_configFromRow);
  }

  Future<void> saveConfig(LearningReminderConfig config) async {
    if (config.minuteOfDay < 0 || config.minuteOfDay > 1439) {
      throw ArgumentError.value(
        config.minuteOfDay,
        'minuteOfDay',
        'must be between 0 and 1439',
      );
    }
    final updatedAt = config.updatedAt ?? _clock.nowUtc();
    await _database
        .into(_database.learningReminderSettings)
        .insertOnConflictUpdate(
          LearningReminderSettingsCompanion.insert(
            id: _currentId,
            enabled: Value(config.enabled),
            minuteOfDay: Value(config.minuteOfDay),
            updatedAt: Value(updatedAt.toUtc()),
          ),
        );
  }

  Future<bool> hasAiConversationOn(String localDate) async {
    final row = await (_database.select(
      _database.localAiActivityDays,
    )..where((table) => table.localDate.equals(localDate))).getSingleOrNull();
    return row != null;
  }

  Stream<bool> watchHasAiConversationOn(String localDate) {
    return (_database.select(_database.localAiActivityDays)
          ..where((table) => table.localDate.equals(localDate)))
        .watchSingleOrNull()
        .map((row) => row != null);
  }

  LearningReminderConfig _configFromRow(LearningReminderSettingRow? row) {
    if (row == null) {
      return LearningReminderConfig.defaults;
    }
    return LearningReminderConfig.fromRow(
      enabled: row.enabled,
      minuteOfDay: row.minuteOfDay,
      updatedAt: row.updatedAt,
    );
  }
}
