import 'dart:convert';

import 'package:drift/drift.dart' as drift;

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/db/app_database.dart' as app_db;
import '../domain/conversation_role.dart';
import '../domain/fish_voice.dart';
import '../domain/local_ai_models.dart';
import '../domain/structured_chat.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import 'local_ai_file_store.dart';
import 'local_session_row_support.dart';
import 'voice_asset_repository.dart';

/// Session lifecycle: creation, rename, scene confirmation and claims,
/// voice-snapshot attachment, autoplay and deletion.
class LocalChatSessionStore {
  LocalChatSessionStore(this._support, this._files, this._assets);

  final LocalSessionRowSupport _support;
  final LocalAiFileStore _files;
  final VoiceAssetRepository _assets;

  app_db.AppDatabase get _database => _support.database;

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
  }) async {
    final snapshot = _resolveSnapshot(
      space: space,
      ttsContext: ttsContext,
      role: role,
      voice: voice,
      fishVoice: fishVoice,
    );
    return _database.transaction(() async {
      final now = _support.clock();
      // Structured topics are optional; blank topics are stored as null.
      final trimmedTopic = topic?.trim();
      final conversationNumber = await _allocateConversationNumber(space, now);
      final title = '对话 $conversationNumber';
      final id = _support.uuid.v4();
      await _database
          .into(_database.chatSessions)
          .insert(
            app_db.ChatSessionsCompanion.insert(
              id: id,
              spaceId: space.value,
              title: title,
              mode: mode.name,
              languageCode: drift.Value(languageCode),
              languageName: drift.Value(languageName),
              level: drift.Value(level),
              topic: drift.Value(trimmedTopic),
              roleSnapshotJson: drift.Value(
                snapshot.roleSnapshot == null
                    ? null
                    : jsonEncode(snapshot.roleSnapshot!.toJson()),
              ),
              voiceSnapshotJson: jsonEncode(snapshot.voiceSnapshot.toJson()),
              snapshotVoiceAssetId: drift.Value(
                snapshot.voiceSnapshot.sampleAssetId,
              ),
              ttsProvider: drift.Value(snapshot.ttsContext.provider.name),
              fishReferenceId: drift.Value(snapshot.fishReferenceId),
              fishModel: drift.Value(snapshot.fishModel?.wireId),
              ttsSnapshotJson: drift.Value(
                ttsContext.engineSnapshot == null
                    ? null
                    : jsonEncode(ttsContext.engineSnapshot!.toJson()),
              ),
              ttsConfigId: drift.Value(ttsContext.engineSnapshot?.ref.id),
              llmSnapshotJson: drift.Value(
                llmSnapshot == null ? null : jsonEncode(llmSnapshot.toJson()),
              ),
              llmConfigId: drift.Value(llmSnapshot?.ref.id),
              conversationNumber: drift.Value(conversationNumber),
              sceneJson: scene == null
                  ? const drift.Value.absent()
                  : drift.Value(jsonEncode(scene.toJson())),
              autoPlay: autoPlay,
              status: 'active',
              createdAt: now,
              updatedAt: now,
            ),
          );
      return LocalSession(
        id: id,
        spaceId: space,
        title: title,
        mode: mode,
        languageCode: languageCode,
        languageName: languageName,
        level: level,
        topic: trimmedTopic,
        roleSnapshot: snapshot.roleSnapshot,
        voiceSnapshot: snapshot.voiceSnapshot,
        ttsContext: snapshot.ttsContext,
        llmSnapshot: llmSnapshot,
        snapshotVoiceAssetId: snapshot.voiceSnapshot.sampleAssetId,
        autoPlay: autoPlay,
        status: 'active',
        createdAt: now,
        updatedAt: now,
        conversationNumber: conversationNumber,
        scene: scene,
      );
    });
  }

  _SessionTtsSnapshot _resolveSnapshot({
    required SpaceId space,
    required TtsExecutionContext ttsContext,
    required ConversationRoleResolution role,
    required VoiceSnapshot? voice,
    required FishVoice? fishVoice,
  }) {
    switch (ttsContext.provider) {
      case TtsProviderKind.mimo:
        if (voice == null) {
          throw ArgumentError.value(
            voice,
            'voice',
            'MiMo sessions require a voice snapshot',
          );
        }
        return _SessionTtsSnapshot(
          ttsContext: const TtsExecutionContext.mimo(),
          roleSnapshot: role.snapshot,
          voiceSnapshot: voice,
        );
      case TtsProviderKind.fish:
        final model = ttsContext.fishModel;
        final referenceId = ttsContext.fishReferenceId?.trim();
        if (model == null) {
          throw ArgumentError.value(
            ttsContext.fishModel,
            'ttsContext',
            'Fish sessions require a model',
          );
        }
        if (referenceId == null || referenceId.isEmpty) {
          throw ArgumentError.value(
            ttsContext.fishReferenceId,
            'ttsContext',
            'Fish sessions require a reference ID',
          );
        }
        if (fishVoice != null) {
          if (fishVoice.spaceId != space) {
            throw ArgumentError.value(
              fishVoice,
              'fishVoice',
              'Fish voice belongs to another space',
            );
          }
          if (fishVoice.referenceId != referenceId) {
            throw ArgumentError.value(
              fishVoice,
              'fishVoice',
              'Fish voice reference ID does not match the session context',
            );
          }
        }
        return _SessionTtsSnapshot(
          ttsContext: TtsExecutionContext.fish(
            model: model,
            referenceId: referenceId,
          ),
          roleSnapshot: role.snapshot,
          voiceSnapshot: VoiceSnapshot.fishAudioCompatibility(
            referenceId,
            profileName: fishVoice?.name ?? 'Fish Audio',
            fishVoiceNameSource: fishVoice == null
                ? FishVoiceNameSource.legacyPlaceholder
                : FishVoiceNameSource.userSelected,
          ),
          fishModel: model,
          fishReferenceId: referenceId,
        );
    }
  }

  /// Allocates the next per-space conversation number inside the caller's
  /// transaction. Invalid or missing counters restart from 1; deleting
  /// sessions never decrements the sequence.
  Future<int> _allocateConversationNumber(SpaceId space, DateTime now) async {
    final key = 'local_ai.conversation_sequence.${space.value}';
    final row = await (_database.select(
      _database.syncState,
    )..where((table) => table.key.equals(key))).getSingleOrNull();
    final next = (int.tryParse(row?.value ?? '') ?? 0) + 1;
    await _database
        .into(_database.syncState)
        .insertOnConflictUpdate(
          app_db.SyncStateCompanion.insert(
            key: key,
            value: drift.Value('$next'),
            updatedAt: drift.Value(now),
          ),
        );
    return next;
  }

  /// Renames a session. Titles are trimmed, must be non-empty, and stay
  /// within 80 characters. Renaming to the current title is a no-op that
  /// leaves updatedAt untouched.
  Future<void> renameSession({
    required SpaceId space,
    required String sessionId,
    required String title,
  }) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        title,
        'title',
        'session title must not be empty',
      );
    }
    if (trimmed.runes.length > 80) {
      throw ArgumentError.value(
        title,
        'title',
        'session title must not exceed 80 characters',
      );
    }
    final row = await _support.findSessionRow(space, sessionId);
    if (row == null) {
      throw ArgumentError.value(
        sessionId,
        'sessionId',
        'session does not belong to this space',
      );
    }
    if (row.title == trimmed) {
      return;
    }
    await (_database.update(_database.chatSessions)..where(
          (table) =>
              table.id.equals(sessionId) & table.spaceId.equals(space.value),
        ))
        .write(
          app_db.ChatSessionsCompanion(
            title: drift.Value(trimmed),
            updatedAt: drift.Value(_support.clock()),
          ),
        );
  }

  /// Marks the session's scene confirmed. Idempotent and concurrency-safe:
  /// the read, validation and write run in one transaction and the write
  /// only applies while the confirmation time is still unset, so
  /// overlapping confirmations preserve the first timestamp. Sessions
  /// without a structured scene cannot be confirmed.
  Future<void> confirmScene({
    required SpaceId space,
    required String sessionId,
    required DateTime confirmedAt,
  }) {
    return _database.transaction(() async {
      final row = await _support.findSessionRow(space, sessionId);
      if (row == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'session does not belong to this space',
        );
      }
      if (row.sceneJson == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'session has no structured scene to confirm',
        );
      }
      if (row.sceneConfirmedAt != null) {
        return;
      }
      await (_database.update(_database.chatSessions)..where(
            (table) =>
                table.id.equals(sessionId) &
                table.spaceId.equals(space.value) &
                table.sceneConfirmedAt.isNull(),
          ))
          .write(
            app_db.ChatSessionsCompanion(
              sceneConfirmedAt: drift.Value(confirmedAt),
              updatedAt: drift.Value(_support.clock()),
            ),
          );
    });
  }

  /// Records the message that opens a confirmed scene. The id can be set
  /// once; repeating the same id is accepted without touching any row, and
  /// a different id is rejected unless the previously claimed message row
  /// no longer exists (an empty failed opening may delete its row, freeing
  /// the claim for its replacement). Validation and the conditional write
  /// share one transaction, and the write only applies while the claim is
  /// still unset or unchanged.
  Future<void> setSceneOpeningMessageId({
    required SpaceId space,
    required String sessionId,
    required String messageId,
  }) {
    return _database.transaction(() async {
      final row = await _support.findSessionRow(space, sessionId);
      if (row == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'session does not belong to this space',
        );
      }
      if (row.sceneJson == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'session has no structured scene',
        );
      }
      if (row.sceneConfirmedAt == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'scene is not confirmed yet',
        );
      }
      final claimed = await _support.findMessageRow(space, messageId);
      if (claimed == null || claimed.sessionId != sessionId) {
        throw ArgumentError.value(
          messageId,
          'messageId',
          'opening message does not belong to this session',
        );
      }
      if (claimed.role != 'assistant') {
        throw ArgumentError.value(
          messageId,
          'messageId',
          'opening message must be an assistant message',
        );
      }
      final existing = row.sceneOpeningMessageId;
      if (existing == messageId) {
        return;
      }
      if (existing != null) {
        final existingMessage = await _support.findMessageRow(space, existing);
        if (existingMessage != null) {
          throw ArgumentError.value(
            messageId,
            'messageId',
            'scene opening message id is already set',
          );
        }
      }
      final updated =
          await (_database.update(_database.chatSessions)..where(
                (table) =>
                    table.id.equals(sessionId) &
                    table.spaceId.equals(space.value) &
                    (table.sceneOpeningMessageId.isNull() |
                        (existing == null
                            ? const drift.Constant<bool>(false)
                            : table.sceneOpeningMessageId.equals(existing))),
              ))
              .write(
                app_db.ChatSessionsCompanion(
                  sceneOpeningMessageId: drift.Value(messageId),
                  updatedAt: drift.Value(_support.clock()),
                ),
              );
      if (updated == 0) {
        throw ArgumentError.value(
          messageId,
          'messageId',
          'scene opening message id is already set',
        );
      }
    });
  }

  Future<List<LocalSession>> listSessions(SpaceId space) async {
    final rows =
        await (_database.select(_database.chatSessions)
              ..where((table) => table.spaceId.equals(space.value))
              ..orderBy([
                (table) => drift.OrderingTerm(
                  expression: table.updatedAt,
                  mode: drift.OrderingMode.desc,
                ),
                (table) => drift.OrderingTerm(expression: table.id),
              ]))
            .get();
    return rows.map(_support.sessionFromRow).toList(growable: false);
  }

  Future<LocalSession?> getSession(SpaceId space, String sessionId) async {
    final row = await _support.findSessionRow(space, sessionId);
    return row == null ? null : _support.sessionFromRow(row);
  }

  /// Freezes a generated design-voice reference on the session so later
  /// replies can reuse the same timbre through voice cloning.
  Future<LocalSession?> attachSnapshotVoiceAsset({
    required SpaceId space,
    required String sessionId,
    required String assetId,
  }) async {
    final trimmed = assetId.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    await (_database.update(_database.chatSessions)..where(
          (table) =>
              table.id.equals(sessionId) &
              table.spaceId.equals(space.value) &
              table.snapshotVoiceAssetId.isNull(),
        ))
        .write(
          app_db.ChatSessionsCompanion(
            snapshotVoiceAssetId: drift.Value(trimmed),
            updatedAt: drift.Value(_support.clock()),
          ),
        );
    final row = await _support.findSessionRow(space, sessionId);
    return row == null ? null : _support.sessionFromRow(row);
  }

  Future<void> setAutoPlay(
    SpaceId space,
    String sessionId,
    bool autoPlay,
  ) async {
    await (_database.update(_database.chatSessions)..where(
          (table) =>
              table.id.equals(sessionId) & table.spaceId.equals(space.value),
        ))
        .write(
          app_db.ChatSessionsCompanion(
            autoPlay: drift.Value(autoPlay),
            updatedAt: drift.Value(_support.clock()),
          ),
        );
  }

  Future<LocalSessionDeletion> deleteSession(
    SpaceId space,
    String sessionId,
  ) async {
    final existing = await _support.findSessionRow(space, sessionId);
    if (existing == null) {
      throw ArgumentError.value(
        sessionId,
        'sessionId',
        'session does not belong to this space',
      );
    }
    await _deleteSessions(space, [sessionId]);
    await _files.deleteSessionFiles(space: space, sessionId: sessionId);
    final assetId = existing.snapshotVoiceAssetId;
    if (assetId != null) {
      await _assets.deleteIfUnreferenced(space, assetId);
    }
    return LocalSessionDeletion(
      sessionId: sessionId,
      orphanedSampleAssetId: assetId,
    );
  }

  /// Deletes many sessions atomically at the database level and cleans their
  /// cached files even if a prior cleanup already failed or was interrupted.
  Future<void> deleteSessions(
    SpaceId space,
    Iterable<String> sessionIds,
  ) async {
    final selected = {...sessionIds};
    if (selected.isEmpty) {
      return;
    }
    await _deleteSessions(space, selected);
    for (final sessionId in selected) {
      await _files.deleteSessionFiles(space: space, sessionId: sessionId);
    }
  }

  Future<void> _deleteSessions(
    SpaceId space,
    Iterable<String> sessionIds,
  ) async {
    final selected = {...sessionIds};
    await _database.transaction(() async {
      for (final sessionId in selected) {
        await (_database.delete(_database.chatSessions)..where(
              (table) =>
                  table.id.equals(sessionId) &
                  table.spaceId.equals(space.value),
            ))
            .go();
      }
    });
  }
}

final class _SessionTtsSnapshot {
  const _SessionTtsSnapshot({
    required this.ttsContext,
    required this.roleSnapshot,
    required this.voiceSnapshot,
    this.fishModel,
    this.fishReferenceId,
  });

  final TtsExecutionContext ttsContext;
  final ConversationRoleSnapshot? roleSnapshot;
  final VoiceSnapshot voiceSnapshot;
  final FishTtsModel? fishModel;
  final String? fishReferenceId;
}
