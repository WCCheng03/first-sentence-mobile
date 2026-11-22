import 'package:drift/drift.dart';

/// The single device-wide learning reminder setting.
@DataClassName('LearningReminderSettingRow')
class LearningReminderSettings extends Table {
  TextColumn get id => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(false))();
  IntColumn get minuteOfDay => integer().withDefault(const Constant(1200))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    "CHECK (id = 'current')",
    'CHECK (minute_of_day >= 0 AND minute_of_day <= 1439)',
  ];
}
