import 'package:drift/drift.dart';

@TableIndex(
  name: 'voice_profiles_space_updated',
  columns: {#spaceId, #updatedAt},
)
class VoiceProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get name => text()();
  TextColumn get sourceKind => text()();
  TextColumn get presetVoiceId => text().nullable()();
  TextColumn get designPrompt => text().nullable()();
  TextColumn get sampleAssetId => text().nullable()();
  RealColumn get playbackRate => real()();
  TextColumn get pace => text().withDefault(const Constant('natural'))();
  TextColumn get emotion => text()();
  TextColumn get accent => text()();
  TextColumn get role => text().withDefault(const Constant(''))();
  TextColumn get customInstruction => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@TableIndex(
  name: 'conversation_roles_space_updated',
  columns: {#spaceId, #updatedAt},
)
class ConversationRoles extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get name => text()();
  TextColumn get tagline => text().withDefault(const Constant(''))();
  TextColumn get templateId => text()();
  TextColumn get directorPrompt => text()();
  TextColumn get directorFieldsJson =>
      text().withDefault(const Constant('{}'))();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  TextColumn get sourceKind => text()();
  TextColumn get presetVoiceId => text().nullable()();
  TextColumn get designPrompt => text().nullable()();
  TextColumn get sampleAssetId => text().nullable()();
  RealColumn get playbackRate => real().withDefault(const Constant(1.0))();
  TextColumn get pace => text().withDefault(const Constant('natural'))();
  TextColumn get emotion => text().withDefault(const Constant(''))();
  TextColumn get accent => text().withDefault(const Constant(''))();
  TextColumn get role => text().withDefault(const Constant(''))();
  TextColumn get customInstruction => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class ConversationRoleSettings extends Table {
  TextColumn get spaceId => text()();
  TextColumn get defaultRoleId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {spaceId};
}

class VoiceSettings extends Table {
  TextColumn get spaceId => text()();
  TextColumn get enabledKind => text()();
  TextColumn get enabledPresetVoiceId => text().nullable()();
  TextColumn get enabledProfileId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {spaceId};
}

class TtsSettings extends Table {
  TextColumn get spaceId => text()();
  TextColumn get fishReferenceId => text().nullable()();
  TextColumn get fishModel => text().nullable()();
  TextColumn get chatAdapterType => text().nullable()();
  TextColumn get pronunciationAdapterType => text().nullable()();
  BoolColumn get ttsDefaultsInitialized =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {spaceId};
}

@TableIndex(name: 'fish_voices_space_updated', columns: {#spaceId, #updatedAt})
@DataClassName('FishVoiceRow')
class FishVoices extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get name => text()();
  TextColumn get referenceId => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {spaceId, referenceId},
  ];
}

/// Per-space style customization the user applied directly to a system
/// preset. A missing row means the preset is at its factory default; the row
/// is deleted (never zeroed) when the user restores the default.
class VoicePresetSettings extends Table {
  TextColumn get spaceId => text()();
  TextColumn get presetVoiceId => text()();
  RealColumn get playbackRate => real()();
  TextColumn get pace => text().withDefault(const Constant('natural'))();
  TextColumn get emotion => text()();
  TextColumn get accent => text()();
  TextColumn get role => text().withDefault(const Constant(''))();
  TextColumn get customInstruction => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {spaceId, presetVoiceId};
}

class VoiceAssets extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get kind => text()();
  TextColumn get relativePath => text()();
  TextColumn get mimeType => text()();
  TextColumn get sha256 => text()();
  IntColumn get byteSize => integer()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@TableIndex(
  name: 'chat_sessions_space_updated',
  columns: {#spaceId, #updatedAt},
)
class ChatSessions extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get title => text()();
  TextColumn get mode => text()();
  TextColumn get languageCode => text().nullable()();
  TextColumn get languageName => text().nullable()();
  TextColumn get level => text().nullable()();
  TextColumn get domainCode => text().nullable()();
  TextColumn get domainName => text().nullable()();
  TextColumn get topic => text().nullable()();
  TextColumn get voiceSnapshotJson => text()();
  TextColumn get roleSnapshotJson => text().nullable()();
  TextColumn get snapshotVoiceAssetId => text().nullable()();
  BoolColumn get autoPlay => boolean()();
  IntColumn get conversationNumber => integer().nullable()();
  TextColumn get sceneJson => text().nullable()();
  DateTimeColumn get sceneConfirmedAt => dateTime().nullable()();
  TextColumn get sceneOpeningMessageId => text().nullable()();
  TextColumn get ttsProvider => text().withDefault(const Constant('mimo'))();
  TextColumn get fishReferenceId => text().nullable()();
  TextColumn get fishModel => text().nullable()();

  /// Immutable cloud targets used by this conversation. Only credential
  /// references are persisted; secrets stay in secure storage.
  TextColumn get llmSnapshotJson => text().nullable()();
  TextColumn get llmConfigId => text().nullable()();
  TextColumn get ttsSnapshotJson => text().nullable()();
  TextColumn get ttsConfigId => text().nullable()();
  TextColumn get status => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@TableIndex(name: 'chat_messages_session_seq', columns: {#sessionId, #seq})
class ChatMessages extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId =>
      text().references(ChatSessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get spaceId => text()();
  IntColumn get seq => integer()();
  TextColumn get role => text()();
  TextColumn get textValue => text().named('text')();
  TextColumn get status => text()();
  TextColumn get errorCode => text().nullable()();
  TextColumn get errorMessage => text().nullable()();
  TextColumn get inputMode => text().withDefault(const Constant('text'))();
  IntColumn get voiceDurationMs => integer().nullable()();

  /// Simplified-Chinese translation of the message text, produced on
  /// demand from the bubble translate button.
  TextColumn get translation => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {sessionId, seq},
  ];
}

/// One row per local calendar day on which the user sent an AI message.
///
/// This is deliberately independent of chat sessions so deleting the
/// conversation later does not make the day look inactive again.
@DataClassName('LocalAiActivityDayRow')
class LocalAiActivityDays extends Table {
  TextColumn get localDate => text()();
  DateTimeColumn get firstUserMessageAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {localDate};
}

@TableIndex(name: 'audio_segments_message_seq', columns: {#messageId, #seq})
class AudioSegments extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId =>
      text().references(ChatSessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get messageId =>
      text().references(ChatMessages, #id, onDelete: KeyAction.cascade)();
  TextColumn get spaceId => text()();
  IntColumn get seq => integer()();
  TextColumn get textValue => text().named('text')();
  TextColumn get status => text()();
  TextColumn get relativePath => text().nullable()();
  TextColumn get mimeType => text().nullable()();
  TextColumn get errorCode => text().nullable()();
  TextColumn get errorMessage => text().nullable()();
  TextColumn get audioKind => text().withDefault(const Constant('tts'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {messageId, seq},
  ];
}

@TableIndex(name: 'context_summaries_session', columns: {#spaceId, #sessionId})
class ContextSummaries extends Table {
  TextColumn get id => text()();
  TextColumn get spaceId => text()();
  TextColumn get sessionId =>
      text().references(ChatSessions, #id, onDelete: KeyAction.cascade)();
  IntColumn get throughSeq => integer()();
  TextColumn get summary => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {spaceId, sessionId},
  ];
}
