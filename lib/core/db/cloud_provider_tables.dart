import 'package:drift/drift.dart';

/// Non-secret ASR and TTS provider configurations.
///
/// Text-model profiles continue to use the legacy [LlmProfiles] table so all
/// existing callers and exported payloads remain compatible. Voice profiles
/// are keyed by both modality and id because adapter ids are only required to
/// be unique within one modality.
@TableIndex(
  name: 'voice_provider_profiles_space_modality_updated',
  columns: {#spaceId, #modality, #updatedAt},
)
@DataClassName('VoiceProviderProfileRow')
class VoiceProviderProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get modality => text()();
  TextColumn get adapterType => text()();
  TextColumn get displayName => text()();
  TextColumn get baseUrl => text()();
  TextColumn get endpointPath => text()();
  TextColumn get modelName => text()();
  TextColumn get authMode => text().withDefault(const Constant('header'))();
  TextColumn get authHeaderName => text().nullable()();
  TextColumn get authValueTemplate => text().nullable()();
  TextColumn get extraParamsJson => text().withDefault(const Constant('{}'))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  BoolColumn get isReady => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {spaceId, modality, id};
}

/// One nullable active pointer per space and non-text modality.
///
/// Keeping the pointer nullable expresses "cleared by the user" explicitly,
/// so a later restart never silently restores a supposedly default provider.
class CloudActiveProviders extends Table {
  TextColumn get spaceId => text()();
  TextColumn get modality => text()();
  TextColumn get providerId => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {spaceId, modality};
}
