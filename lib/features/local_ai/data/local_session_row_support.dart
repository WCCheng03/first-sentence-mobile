import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/db/app_database.dart' as app_db;
import '../domain/conversation_role.dart';
import '../domain/local_ai_models.dart';
import '../domain/structured_chat.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';

/// Shared row lookup, sequence and mapping helpers for the session, message
/// and audio-segment stores. One instance per repository so sequence
/// allocation and row mappers never diverge between collaborators.
class LocalSessionRowSupport {
  LocalSessionRowSupport(
    this.database, {
    Uuid? uuid,
    DateTime Function()? clock,
    String Function(DateTime)? localDate,
  }) : uuid = uuid ?? Uuid(),
       clock = clock ?? (() => DateTime.now().toUtc()),
       localDate = localDate ?? _systemLocalDate;

  final app_db.AppDatabase database;
  final Uuid uuid;
  final DateTime Function() clock;
  final String Function(DateTime) localDate;

  Future<app_db.ChatSession?> findSessionRow(SpaceId space, String sessionId) {
    return (database.select(database.chatSessions)..where(
          (table) =>
              table.id.equals(sessionId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
  }

  Future<app_db.ChatMessage?> findMessageRow(SpaceId space, String messageId) {
    return (database.select(database.chatMessages)..where(
          (table) =>
              table.id.equals(messageId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
  }

  Future<int> nextMessageSeq(SpaceId space, String sessionId) async {
    final last =
        await (database.select(database.chatMessages)
              ..where(
                (table) =>
                    table.spaceId.equals(space.value) &
                    table.sessionId.equals(sessionId),
              )
              ..orderBy([
                (table) => drift.OrderingTerm(
                  expression: table.seq,
                  mode: drift.OrderingMode.desc,
                ),
              ])
              ..limit(1))
            .getSingleOrNull();
    return (last?.seq ?? 0) + 1;
  }

  Future<void> touchSession(
    SpaceId space,
    String sessionId, {
    required DateTime updatedAt,
  }) async {
    final current = await findSessionRow(space, sessionId);
    final updatedAtSecond = updatedAt.millisecondsSinceEpoch ~/ 1000;
    final currentSecond = current?.updatedAt.millisecondsSinceEpoch ?? 0;
    final revised = current != null && updatedAtSecond <= currentSecond
        ? current.updatedAt.add(const Duration(seconds: 1))
        : updatedAt;
    await (database.update(database.chatSessions)..where(
          (table) =>
              table.id.equals(sessionId) & table.spaceId.equals(space.value),
        ))
        .write(app_db.ChatSessionsCompanion(updatedAt: drift.Value(revised)));
  }

  Future<void> recordUserAiConversation(DateTime at) async {
    final localDateValue = localDate(at);
    await database
        .into(database.localAiActivityDays)
        .insert(
          app_db.LocalAiActivityDaysCompanion.insert(
            localDate: localDateValue,
            firstUserMessageAt: at.toUtc(),
          ),
          mode: drift.InsertMode.insertOrIgnore,
        );
  }

  LocalSession sessionFromRow(app_db.ChatSession row) {
    return LocalSession(
      id: row.id,
      spaceId: SpaceId.parse(row.spaceId),
      title: row.title,
      mode: LocalChatMode.values.byName(row.mode),
      languageCode: row.languageCode,
      languageName: row.languageName,
      level: row.level,
      topic: row.topic,
      roleSnapshot: row.roleSnapshotJson == null
          ? null
          : ConversationRoleSnapshot.fromJson(
              jsonDecode(row.roleSnapshotJson!) as Map<String, dynamic>,
            ),
      voiceSnapshot: _voiceSnapshotFromRow(row.voiceSnapshotJson),
      ttsContext: TtsExecutionContext.fromStored(
        provider: row.ttsProvider,
        fishModel: row.fishModel,
        fishReferenceId: row.fishReferenceId,
        engineSnapshot: _ttsSnapshotFromJson(row.ttsSnapshotJson),
      ),
      llmSnapshot: _llmSnapshotFromJson(row.llmSnapshotJson),
      snapshotVoiceAssetId: row.snapshotVoiceAssetId,
      autoPlay: row.autoPlay,
      status: row.status,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      conversationNumber: row.conversationNumber,
      scene: row.sceneJson == null
          ? null
          : StructuredChatScene.fromJson(
              jsonDecode(row.sceneJson!) as Map<String, dynamic>,
            ),
      sceneConfirmedAt: row.sceneConfirmedAt,
      sceneOpeningMessageId: row.sceneOpeningMessageId,
    );
  }

  CloudEngineSnapshot? _ttsSnapshotFromJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Invalid TTS session snapshot.');
    }
    return CloudEngineSnapshot.fromJson(decoded.cast<String, Object?>());
  }

  CloudEngineSnapshot? _llmSnapshotFromJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Invalid LLM session snapshot.');
    }
    return CloudEngineSnapshot.fromJson(decoded.cast<String, Object?>());
  }

  /// Older schema rows stored an empty `{}` voice snapshot before the current
  /// voice fields existed. A malformed legacy snapshot must not make every
  /// read of the session throw (which used to leave the chat spinner stuck).
  VoiceSnapshot _voiceSnapshotFromRow(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return VoiceSnapshot.fromJson(decoded);
      }
    } catch (_) {
      // Fall through to the legacy preset snapshot below.
    }
    return const VoiceSnapshot(
      profileName: '旧版音色',
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: 'mimo_default',
    );
  }

  LocalMessage messageFromRow(app_db.ChatMessage row) {
    return LocalMessage(
      id: row.id,
      sessionId: row.sessionId,
      spaceId: SpaceId.parse(row.spaceId),
      seq: row.seq,
      role: row.role,
      text: row.textValue,
      status: LocalMessageStatus.values.byName(row.status),
      errorCode: row.errorCode,
      errorMessage: row.errorMessage,
      inputMode: LocalMessageInputMode.values.byName(row.inputMode),
      voiceDurationMs: row.voiceDurationMs,
      translation: row.translation,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }

  LocalAudioSegment audioFromRow(app_db.AudioSegment row) {
    return LocalAudioSegment(
      id: row.id,
      sessionId: row.sessionId,
      messageId: row.messageId,
      spaceId: SpaceId.parse(row.spaceId),
      seq: row.seq,
      text: row.textValue,
      status: LocalAudioStatus.values.byName(row.status),
      relativePath: row.relativePath,
      mimeType: row.mimeType,
      errorCode: row.errorCode,
      errorMessage: row.errorMessage,
      kind: LocalAudioKind.values.byName(row.audioKind),
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }
}

String _systemLocalDate(DateTime instant) {
  final local = instant.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}
