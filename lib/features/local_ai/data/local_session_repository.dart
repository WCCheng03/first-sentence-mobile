import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/db/app_database.dart' as app_db;
import '../domain/conversation_role.dart';
import '../domain/fish_voice.dart';
import '../domain/local_ai_models.dart';
import '../domain/structured_chat.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import 'context_summary_repository.dart';
import 'local_ai_file_store.dart';
import 'local_audio_segment_store.dart';
import 'local_chat_message_store.dart';
import 'local_chat_session_store.dart';
import 'local_session_row_support.dart';
import 'voice_asset_repository.dart';

/// Facade over the session, message and audio-segment stores.
///
/// Public signatures are unchanged from the pre-split repository. Row
/// lookups, sequence allocation and mapping live in one shared support
/// object so the collaborators cannot drift apart.
class LocalSessionRepository {
  LocalSessionRepository(
    app_db.AppDatabase database,
    this._files,
    this._assets, {
    Uuid? uuid,
    DateTime Function()? clock,
    String Function(DateTime)? localDate,
    ContextSummaryRepository? summaries,
  }) : _providedSummaries = summaries,
       _support = LocalSessionRowSupport(
         database,
         uuid: uuid,
         clock: clock,
         localDate: localDate,
       );

  final LocalAiFileStore _files;
  final VoiceAssetRepository _assets;
  final LocalSessionRowSupport _support;
  final ContextSummaryRepository? _providedSummaries;

  late final _sessions = LocalChatSessionStore(_support, _files, _assets);
  late final _messages = LocalChatMessageStore(_support, _files);
  late final _audio = LocalAudioSegmentStore(_support, _files);
  late final _summaries =
      _providedSummaries ?? ContextSummaryRepository(_support.database);

  Future<LocalSession> createSession({
    required SpaceId space,
    required LocalChatMode mode,
    required TtsExecutionContext ttsContext,
    required ConversationRoleResolution role,
    VoiceSnapshot? voice,
    FishVoice? fishVoice,
    StructuredChatScene? scene,
    String? languageCode,
    String? languageName,
    String? level,
    String? topic,
    CloudEngineSnapshot? llmSnapshot,
    required bool autoPlay,
  }) => _sessions.createSession(
    space: space,
    mode: mode,
    ttsContext: ttsContext,
    role: role,
    voice: voice,
    fishVoice: fishVoice,
    scene: scene,
    languageCode: languageCode,
    languageName: languageName,
    level: level,
    topic: topic,
    llmSnapshot: llmSnapshot,
    autoPlay: autoPlay,
  );

  Future<CloudEngineSnapshot> bindLlmIfAbsent(
    SpaceId space,
    String sessionId,
    CloudEngineSnapshot snapshot,
  ) {
    if (snapshot.ref.space != space) {
      throw ArgumentError.value(snapshot, 'snapshot', 'space mismatch');
    }
    return _support.database.transaction(() async {
      final row = await _support.findSessionRow(space, sessionId);
      if (row == null) {
        throw ArgumentError.value(sessionId, 'sessionId', 'does not exist');
      }
      final existing = _decodeLlmSnapshot(row.llmSnapshotJson);
      if (existing != null) {
        return existing;
      }
      await (_support.database.update(_support.database.chatSessions)..where(
            (table) =>
                table.id.equals(sessionId) &
                table.spaceId.equals(space.value) &
                table.llmConfigId.isNull(),
          ))
          .write(
            app_db.ChatSessionsCompanion(
              llmSnapshotJson: drift.Value(jsonEncode(snapshot.toJson())),
              llmConfigId: drift.Value(snapshot.ref.id),
            ),
          );
      final updated = await _support.findSessionRow(space, sessionId);
      final saved = _decodeLlmSnapshot(updated?.llmSnapshotJson);
      if (saved == null) {
        throw StateError('LLM session binding did not persist.');
      }
      return saved;
    });
  }

  CloudEngineSnapshot? _decodeLlmSnapshot(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Invalid LLM session snapshot.');
    }
    return CloudEngineSnapshot.fromJson(decoded.cast<String, Object?>());
  }

  /// Renames a session. Titles are trimmed, must be non-empty, and stay
  /// within 80 characters.
  Future<void> renameSession({
    required SpaceId space,
    required String sessionId,
    required String title,
  }) =>
      _sessions.renameSession(space: space, sessionId: sessionId, title: title);

  /// Marks the session's scene confirmed. Idempotent and concurrency-safe.
  Future<void> confirmScene({
    required SpaceId space,
    required String sessionId,
    required DateTime confirmedAt,
  }) => _sessions.confirmScene(
    space: space,
    sessionId: sessionId,
    confirmedAt: confirmedAt,
  );

  /// Records the message that opens a confirmed scene. The id can be set once.
  Future<void> setSceneOpeningMessageId({
    required SpaceId space,
    required String sessionId,
    required String messageId,
  }) => _sessions.setSceneOpeningMessageId(
    space: space,
    sessionId: sessionId,
    messageId: messageId,
  );

  /// Atomically creates and claims the assistant-only opening message of a
  /// confirmed structured scene.
  Future<LocalMessage> claimAssistantOpening({
    required SpaceId space,
    required String sessionId,
  }) => _messages.claimAssistantOpening(space: space, sessionId: sessionId);

  Future<List<LocalSession>> listSessions(SpaceId space) =>
      _sessions.listSessions(space);

  Future<LocalSession?> getSession(SpaceId space, String sessionId) =>
      _sessions.getSession(space, sessionId);

  Future<List<LocalMessage>> listMessages(SpaceId space, String sessionId) =>
      _messages.listMessages(space, sessionId);

  /// Persists the on-demand Chinese translation of one message.
  Future<LocalMessage?> saveTranslation({
    required SpaceId space,
    required String messageId,
    required String translation,
  }) => _messages.saveTranslation(
    space: space,
    messageId: messageId,
    translation: translation,
  );

  Future<LocalMessage> appendUserMessage(
    SpaceId space,
    String sessionId,
    String text,
  ) => _messages.appendUserMessage(space, sessionId, text);

  /// Persists one user voice turn together with its original recording.
  Future<LocalMessage> appendVoiceUserMessage({
    required SpaceId space,
    required String sessionId,
    required String transcript,
    required Uint8List audioBytes,
    required String mimeType,
    required int duration,
  }) => _messages.appendVoiceUserMessage(
    space: space,
    sessionId: sessionId,
    transcript: transcript,
    audioBytes: audioBytes,
    mimeType: mimeType,
    duration: duration,
  );

  Future<LocalMessage> startAssistantMessage(SpaceId space, String sessionId) =>
      _messages.startAssistantMessage(space, sessionId);

  Future<void> updateAssistantMessage({
    required SpaceId space,
    required String messageId,
    required String text,
    required LocalMessageStatus status,
    String? errorCode,
    String? errorMessage,
  }) => _messages.updateAssistantMessage(
    space: space,
    messageId: messageId,
    text: text,
    status: status,
    errorCode: errorCode,
    errorMessage: errorMessage,
  );

  Future<void> deleteEmptyAssistantMessage(SpaceId space, String messageId) =>
      _messages.deleteEmptyAssistantMessage(space, messageId);

  Future<void> deleteMessage(SpaceId space, String messageId) async {
    final message = await _messages.getMessage(space, messageId);
    if (message == null) {
      return;
    }
    // Managed audio files are removed before the DB transaction. The message
    // row and summary invalidation then commit or roll back together.
    await _audio.deleteMessageAudio(space: space, messageId: messageId);
    await _support.database.transaction(() async {
      final current = await _messages.getMessage(space, messageId);
      if (current == null) {
        return;
      }
      final summary = await _summaries.get(space, current.sessionId);
      if (summary != null && summary.throughSeq >= current.seq) {
        await _summaries.delete(space, current.sessionId);
      }
      await _messages.deleteMessageRow(space, messageId);
    });
  }

  /// Removes every audio segment of one message together with its cached
  /// file, without touching the message row.
  Future<int> deleteMessageAudio({
    required SpaceId space,
    required String messageId,
  }) => _audio.deleteMessageAudio(space: space, messageId: messageId);

  Future<LocalAudioSegment> ensureAudioSegment({
    required SpaceId space,
    required String sessionId,
    required String messageId,
    required int seq,
    required String text,
  }) => _audio.ensureAudioSegment(
    space: space,
    sessionId: sessionId,
    messageId: messageId,
    seq: seq,
    text: text,
  );

  Future<LocalAudioSegment?> updateAudioSegment({
    required SpaceId space,
    required String segmentId,
    required LocalAudioStatus status,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) => _audio.updateAudioSegment(
    space: space,
    segmentId: segmentId,
    status: status,
    relativePath: relativePath,
    errorCode: errorCode,
    errorMessage: errorMessage,
  );

  Future<bool> finalizeAudioSegmentIfCurrent({
    required SpaceId space,
    required String segmentId,
    required DateTime expectedUpdatedAt,
    required LocalAudioStatus status,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) => _audio.finalizeAudioSegmentIfCurrent(
    space: space,
    segmentId: segmentId,
    expectedUpdatedAt: expectedUpdatedAt,
    status: status,
    relativePath: relativePath,
    errorCode: errorCode,
    errorMessage: errorMessage,
  );

  Future<List<LocalAudioSegment>> listAudioSegments(
    SpaceId space,
    String messageId,
  ) => _audio.listAudioSegments(space, messageId);

  Future<Map<String, List<LocalAudioSegment>>> listAudioSegmentsByMessage(
    SpaceId space,
    Iterable<String> messageIds,
  ) => _audio.listAudioSegmentsByMessage(space, messageIds);

  Future<LocalContextSummarySource> loadSummarySource(
    SpaceId space,
    String sessionId, {
    required int throughSeq,
    required int keepRecentMessages,
    required int maxCandidates,
  }) => _messages.loadSummarySource(
    space,
    sessionId,
    throughSeq: throughSeq,
    keepRecentMessages: keepRecentMessages,
    maxCandidates: maxCandidates,
  );

  Future<List<LocalMessage>> loadContext(
    SpaceId space,
    String sessionId, {
    int maxMessages = 20,
    int maxCharacters = 12000,
    String? excludeMessageId,
  }) => _messages.loadContext(
    space,
    sessionId,
    maxMessages: maxMessages,
    maxCharacters: maxCharacters,
    excludeMessageId: excludeMessageId,
  );

  /// Freezes a generated design-voice reference on the session.
  Future<LocalSession?> attachSnapshotVoiceAsset({
    required SpaceId space,
    required String sessionId,
    required String assetId,
  }) => _sessions.attachSnapshotVoiceAsset(
    space: space,
    sessionId: sessionId,
    assetId: assetId,
  );

  Future<void> setAutoPlay(SpaceId space, String sessionId, bool autoPlay) =>
      _sessions.setAutoPlay(space, sessionId, autoPlay);

  Future<LocalSessionDeletion> deleteSession(SpaceId space, String sessionId) =>
      _sessions.deleteSession(space, sessionId);

  Future<void> deleteSessions(SpaceId space, Iterable<String> sessionIds) =>
      _sessions.deleteSessions(space, sessionIds);

  Future<LocalRecoveryReport> recoverInterruptedState() =>
      _messages.recoverInterruptedState();

  Future<Set<String>> listReferencedRelativePaths() =>
      _audio.listReferencedRelativePaths();
}
