import 'package:drift/drift.dart';

@DataClassName('SentencePracticeSessionRow')
@TableIndex(name: 'sentence_practice_sessions_created', columns: {#createdAt})
class SentencePracticeSessions extends Table {
  TextColumn get id => text()();
  TextColumn get languageCode => text()();
  TextColumn get languageName => text()();
  TextColumn get exerciseMode => text()();
  TextColumn get difficulty => text()();
  TextColumn get topic => text().nullable()();
  TextColumn get contentSource => text()();

  /// Provenance-only snapshot. This deliberately has no foreign key so
  /// deleting or replacing the learning plan never removes practice history.
  TextColumn get sourcePlanId => text().nullable()();
  IntColumn get questionCount => integer()();

  /// LLM target captured before the first questions are generated.
  /// Secrets are referenced from secure storage and never persisted here.
  TextColumn get llmSnapshotJson => text().nullable()();
  TextColumn get llmConfigId => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('inProgress'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get completedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DataClassName('SentencePracticeItemRow')
@TableIndex(
  name: 'sentence_practice_items_session_sort',
  columns: {#sessionId, #sortIndex},
  unique: true,
)
class SentencePracticeItems extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId => text().references(
    SentencePracticeSessions,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get sortIndex => integer()();
  TextColumn get exerciseType => text()();
  TextColumn get promptJson => text()();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get completedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DataClassName('SentencePracticeAttemptRow')
@TableIndex(
  name: 'sentence_practice_attempts_item_attempt',
  columns: {#itemId, #attemptNumber},
  unique: true,
)
class SentencePracticeAttempts extends Table {
  TextColumn get id => text()();
  TextColumn get itemId => text().references(
    SentencePracticeItems,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get attemptNumber => integer()();
  TextColumn get inputMode => text().withDefault(const Constant('text'))();
  TextColumn get answerText => text()();
  BoolColumn get referenceViewedBeforeAttempt =>
      boolean().withDefault(const Constant(false))();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  TextColumn get feedbackJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get gradedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
