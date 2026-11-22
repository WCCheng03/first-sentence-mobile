import 'package:drift/drift.dart';

/// One user-managed learning language in the unified catalog.
///
/// The normalized [code] is the immutable identity: renames only change the
/// display [name], never the code, so canonical word keys and learning
/// progress keep their identity across renames.
@DataClassName('LearningLanguageRow')
class LearningLanguages extends Table {
  TextColumn get code => text()();
  TextColumn get name => text()();
  TextColumn get nativeName => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {code};
}
