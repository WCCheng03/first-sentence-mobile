import 'package:drift/drift.dart';

/// Text model configurations. API keys are never stored here: they live in
/// secure storage under space + profile id.
class LlmProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get displayName => text()();
  TextColumn get protocol => text()();
  TextColumn get baseUrl => text()();
  TextColumn get endpointPath => text()();
  TextColumn get modelId => text()();
  TextColumn get authHeaderName => text().nullable()();
  TextColumn get authValueTemplate => text().nullable()();
  TextColumn get anthropicVersion => text().nullable()();
  IntColumn get maxOutputTokens =>
      integer().withDefault(const Constant(4096))();
  TextColumn get extraHeadersJson => text().withDefault(const Constant('{}'))();
  TextColumn get extraQueryJson => text().withDefault(const Constant('{}'))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  BoolColumn get isReady => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// The single active text model configuration per user space.
///
/// A null profile id means "no active configuration". Deleting a profile
/// clears the reference instead of falling back to another profile.
class LlmActiveProfiles extends Table {
  TextColumn get spaceId => text()();
  TextColumn get profileId => text().nullable().references(
    LlmProfiles,
    #id,
    onDelete: KeyAction.setNull,
  )();

  @override
  Set<Column<Object>> get primaryKey => {spaceId};
}
