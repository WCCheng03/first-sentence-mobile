import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;

import '../../../core/db/app_database.dart' as app_db;
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import 'local_ai_file_store.dart';
import 'local_session_row_support.dart';

/// Chat message writes and reads: user/assistant rows, context selection and
/// crash recovery.
class LocalChatMessageStore {
  LocalChatMessageStore(this._support, this._files);

  final LocalSessionRowSupport _support;
  final LocalAiFileStore _files;

  app_db.AppDatabase get _database => _support.database;

  Future<List<LocalMessage>> listMessages(
    SpaceId space,
    String sessionId,
  ) async {
    final rows =
        await (_database.select(_database.chatMessages)
              ..where(
                (table) =>
                    table.spaceId.equals(space.value) &
                    table.sessionId.equals(sessionId),
              )
              ..orderBy([(table) => drift.OrderingTerm(expression: table.seq)]))
            .get();
    return rows.map(_support.messageFromRow).toList(growable: false);
  }

  Future<LocalMessage?> getMessage(SpaceId space, String messageId) async {
    final row = await _support.findMessageRow(space, messageId);
    return row == null ? null : _support.messageFromRow(row);
  }

  Future<LocalMessage> appendUserMessage(
    SpaceId space,
    String sessionId,
    String text,
  ) {
    return _database.transaction(() async {
      final session = await _support.findSessionRow(space, sessionId);
      if (session == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'session does not belong to this space',
        );
      }
      final normalized = text.trim();
      if (normalized.isEmpty) {
        throw ArgumentError.value(text, 'text', 'message must not be empty');
      }
      final now = _support.clock();
      final seq = await _support.nextMessageSeq(space, sessionId);
      final messageId = _support.uuid.v4();
      await _database
          .into(_database.chatMessages)
          .insert(
            app_db.ChatMessagesCompanion.insert(
              id: messageId,
              sessionId: sessionId,
              spaceId: space.value,
              seq: seq,
              role: 'user',
              textValue: normalized,
              status: LocalMessageStatus.complete.name,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await _support.touchSession(space, sessionId, updatedAt: now);
      await _support.recordUserAiConversation(now);
      return LocalMessage(
        id: messageId,
        sessionId: sessionId,
        spaceId: space,
        seq: seq,
        role: 'user',
        text: normalized,
        status: LocalMessageStatus.complete,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  /// Persists one user voice turn: the transcript becomes the message text,
  /// the original recording is written to the managed file store first and
  /// then message + `audioKind=recording` audio row are inserted in one
  /// transaction. A failed transaction rolls both rows back and deletes the
  /// staged recording so no orphan file survives.
  Future<LocalMessage> appendVoiceUserMessage({
    required SpaceId space,
    required String sessionId,
    required String transcript,
    required Uint8List audioBytes,
    required String mimeType,
    required int duration,
  }) async {
    final normalized = transcript.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(
        transcript,
        'transcript',
        'message must not be empty',
      );
    }
    if (duration < 0) {
      throw ArgumentError.value(duration, 'duration', 'must not be negative');
    }
    if (audioBytes.isEmpty) {
      throw ArgumentError.value(
        audioBytes,
        'audioBytes',
        'recording bytes must not be empty',
      );
    }
    final session = await _support.findSessionRow(space, sessionId);
    if (session == null) {
      throw ArgumentError.value(
        sessionId,
        'sessionId',
        'session does not belong to this space',
      );
    }

    final messageId = _support.uuid.v4();
    final relativePath = await _files.writeUserRecording(
      space: space,
      sessionId: sessionId,
      messageId: messageId,
      mimeType: mimeType,
      bytes: audioBytes,
    );
    try {
      return await _database.transaction(() async {
        final stored = await _support.findSessionRow(space, sessionId);
        if (stored == null) {
          throw ArgumentError.value(
            sessionId,
            'sessionId',
            'session does not belong to this space',
          );
        }
        final now = _support.clock();
        final seq = await _support.nextMessageSeq(space, sessionId);
        await _database
            .into(_database.chatMessages)
            .insert(
              app_db.ChatMessagesCompanion.insert(
                id: messageId,
                sessionId: sessionId,
                spaceId: space.value,
                seq: seq,
                role: 'user',
                textValue: normalized,
                status: LocalMessageStatus.complete.name,
                inputMode: const drift.Value('voice'),
                voiceDurationMs: drift.Value(duration),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await _database
            .into(_database.audioSegments)
            .insert(
              app_db.AudioSegmentsCompanion.insert(
                id: _support.uuid.v4(),
                sessionId: sessionId,
                messageId: messageId,
                spaceId: space.value,
                seq: 1,
                textValue: normalized,
                status: LocalAudioStatus.ready.name,
                relativePath: drift.Value(relativePath),
                mimeType: drift.Value(mimeType),
                audioKind: const drift.Value('recording'),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await _support.touchSession(space, sessionId, updatedAt: now);
        await _support.recordUserAiConversation(now);
        return LocalMessage(
          id: messageId,
          sessionId: sessionId,
          spaceId: space,
          seq: seq,
          role: 'user',
          text: normalized,
          status: LocalMessageStatus.complete,
          inputMode: LocalMessageInputMode.voice,
          voiceDurationMs: duration,
          createdAt: now,
          updatedAt: now,
        );
      });
    } catch (_) {
      await _files.deleteRelative(relativePath);
      rethrow;
    }
  }

  Future<LocalMessage> startAssistantMessage(SpaceId space, String sessionId) {
    return _database.transaction(() async {
      final session = await _support.findSessionRow(space, sessionId);
      if (session == null) {
        throw ArgumentError.value(
          sessionId,
          'sessionId',
          'session does not belong to this space',
        );
      }
      final now = _support.clock();
      final seq = await _support.nextMessageSeq(space, sessionId);
      final messageId = _support.uuid.v4();
      await _database
          .into(_database.chatMessages)
          .insert(
            app_db.ChatMessagesCompanion.insert(
              id: messageId,
              sessionId: sessionId,
              spaceId: space.value,
              seq: seq,
              role: 'assistant',
              textValue: '',
              status: LocalMessageStatus.streaming.name,
              createdAt: now,
              updatedAt: now,
            ),
          );
      await _support.touchSession(space, sessionId, updatedAt: now);
      return LocalMessage(
        id: messageId,
        sessionId: sessionId,
        spaceId: space,
        seq: seq,
        role: 'assistant',
        text: '',
        status: LocalMessageStatus.streaming,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  /// Atomically creates and claims the assistant-only opening message of a
  /// confirmed structured scene. Claim validation, the streaming message row
  /// and the sceneOpeningMessageId write share one transaction, so losing
  /// the claim rolls the created row back instead of leaving an unclaimed
  /// opening behind. A claim that still points at a live message row is
  /// rejected; a claim whose row was deleted is taken over.
  Future<LocalMessage> claimAssistantOpening({
    required SpaceId space,
    required String sessionId,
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
      final existing = row.sceneOpeningMessageId;
      if (existing != null) {
        final existingMessage = await _support.findMessageRow(space, existing);
        if (existingMessage != null) {
          throw StateError('scene opening message id is already set');
        }
      }
      final now = _support.clock();
      final seq = await _support.nextMessageSeq(space, sessionId);
      final messageId = _support.uuid.v4();
      await _database
          .into(_database.chatMessages)
          .insert(
            app_db.ChatMessagesCompanion.insert(
              id: messageId,
              sessionId: sessionId,
              spaceId: space.value,
              seq: seq,
              role: 'assistant',
              textValue: '',
              status: LocalMessageStatus.streaming.name,
              createdAt: now,
              updatedAt: now,
            ),
          );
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
                  updatedAt: drift.Value(now),
                ),
              );
      if (updated == 0) {
        // Losing the claim rolls the created message row back with the
        // transaction.
        throw StateError('scene opening claim was taken concurrently');
      }
      return LocalMessage(
        id: messageId,
        sessionId: sessionId,
        spaceId: space,
        seq: seq,
        role: 'assistant',
        text: '',
        status: LocalMessageStatus.streaming,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  Future<void> updateAssistantMessage({
    required SpaceId space,
    required String messageId,
    required String text,
    required LocalMessageStatus status,
    String? errorCode,
    String? errorMessage,
  }) {
    return _database.transaction(() async {
      final existing = await _support.findMessageRow(space, messageId);
      if (existing == null) {
        throw ArgumentError.value(
          messageId,
          'messageId',
          'message does not belong to this space',
        );
      }
      final now = _support.clock();
      await (_database.update(_database.chatMessages)..where(
            (table) =>
                table.id.equals(messageId) & table.spaceId.equals(space.value),
          ))
          .write(
            app_db.ChatMessagesCompanion(
              textValue: drift.Value(text),
              status: drift.Value(status.name),
              errorCode: drift.Value(errorCode),
              errorMessage: drift.Value(errorMessage),
              updatedAt: drift.Value(now),
            ),
          );
      await _support.touchSession(space, existing.sessionId, updatedAt: now);
    });
  }

  /// Persists the on-demand Chinese translation of one message and returns
  /// the updated row, or null when the row no longer exists.
  Future<LocalMessage?> saveTranslation({
    required SpaceId space,
    required String messageId,
    required String translation,
  }) async {
    final normalized = translation.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(
        translation,
        'translation',
        'translation must not be empty',
      );
    }
    final existing = await _support.findMessageRow(space, messageId);
    if (existing == null) {
      return null;
    }
    final now = _support.clock();
    await (_database.update(_database.chatMessages)..where(
          (table) =>
              table.id.equals(messageId) & table.spaceId.equals(space.value),
        ))
        .write(
          app_db.ChatMessagesCompanion(
            translation: drift.Value(normalized),
            updatedAt: drift.Value(now),
          ),
        );
    final updated = await _support.findMessageRow(space, messageId);
    return updated == null ? null : _support.messageFromRow(updated);
  }

  Future<void> deleteEmptyAssistantMessage(
    SpaceId space,
    String messageId,
  ) async {
    final existing = await _support.findMessageRow(space, messageId);
    if (existing == null ||
        existing.role != 'assistant' ||
        existing.textValue.isNotEmpty) {
      return;
    }
    await (_database.delete(_database.chatMessages)..where(
          (table) =>
              table.id.equals(messageId) & table.spaceId.equals(space.value),
        ))
        .go();
    await _support.touchSession(
      space,
      existing.sessionId,
      updatedAt: _support.clock(),
    );
  }

  Future<void> deleteMessageRow(SpaceId space, String messageId) async {
    final existing = await _support.findMessageRow(space, messageId);
    if (existing == null) {
      return;
    }
    await (_database.delete(_database.chatMessages)..where(
          (table) =>
              table.id.equals(messageId) & table.spaceId.equals(space.value),
        ))
        .go();
    await _support.touchSession(
      space,
      existing.sessionId,
      updatedAt: _support.clock(),
    );
  }

  /// Loads only the bounded pending window needed by the summary service.
  ///
  /// Aggregate queries avoid materializing the full conversation. Candidate
  /// rows are capped to [maxCandidates], keeping summary updates constant-size
  /// even when a session contains thousands of messages.
  Future<LocalContextSummarySource> loadSummarySource(
    SpaceId space,
    String sessionId, {
    required int throughSeq,
    required int keepRecentMessages,
    required int maxCandidates,
    int maxPendingMessages = 16,
  }) async {
    if (keepRecentMessages < 0 ||
        maxCandidates <= 0 ||
        maxPendingMessages <= 0) {
      throw ArgumentError('summary window budgets must be positive');
    }
    final table = _database.chatMessages;
    final base =
        table.spaceId.equals(space.value) &
        table.sessionId.equals(sessionId) &
        table.status.isIn([
          LocalMessageStatus.complete.name,
          LocalMessageStatus.interrupted.name,
        ]) &
        table.role.isIn(['user', 'assistant']);
    final pending = base & table.seq.isBiggerThanValue(throughSeq);
    final pendingCountExpr = table.id.count();
    final pendingCharactersExpr = table.textValue.length.sum();
    final aggregate = _database.selectOnly(table)
      ..addColumns([pendingCountExpr, pendingCharactersExpr])
      ..where(pending);
    final aggregateRow = await aggregate.getSingle();
    final pendingCount = aggregateRow.read(pendingCountExpr) ?? 0;
    final pendingCharacters = aggregateRow.read(pendingCharactersExpr) ?? 0;

    final sessionRow = await _support.findSessionRow(space, sessionId);
    final fingerprint = LocalContextSummaryFingerprint(
      maxSeq: 0,
      messageCount: 0,
      lastUpdatedAtMicros: sessionRow?.updatedAt.microsecondsSinceEpoch ?? 0,
    );

    final pendingRows = pendingCount == 0
        ? <app_db.ChatMessage>[]
        : await (_database.select(table)
                ..where((row) => pending)
                ..orderBy([(row) => drift.OrderingTerm(expression: row.seq)])
                ..limit(maxPendingMessages))
              .get();
    final pendingWindow = pendingRows
        .map(_support.messageFromRow)
        .toList(growable: false);
    final candidateCount = math.min(
      maxCandidates,
      math.max(0, pendingCount - keepRecentMessages),
    );
    return LocalContextSummarySource(
      pendingCount: pendingCount,
      pendingCharacters: pendingCharacters,
      candidates: pendingWindow.take(candidateCount).toList(growable: false),
      pendingWindow: pendingWindow,
      fingerprint: fingerprint,
    );
  }

  Future<List<LocalMessage>> loadContext(
    SpaceId space,
    String sessionId, {
    int maxMessages = 20,
    int maxCharacters = 12000,
    String? excludeMessageId,
  }) async {
    if (maxMessages <= 0 || maxCharacters <= 0) {
      throw ArgumentError('context budgets must be positive');
    }
    final rows =
        await (_database.select(_database.chatMessages)
              ..where(
                (table) =>
                    table.spaceId.equals(space.value) &
                    table.sessionId.equals(sessionId) &
                    table.status.isIn([
                      LocalMessageStatus.complete.name,
                      LocalMessageStatus.interrupted.name,
                    ]),
              )
              ..orderBy([
                (table) => drift.OrderingTerm(
                  expression: table.createdAt,
                  mode: drift.OrderingMode.desc,
                ),
                (table) => drift.OrderingTerm(
                  expression: table.seq,
                  mode: drift.OrderingMode.desc,
                ),
              ])
              ..limit(maxMessages + (excludeMessageId == null ? 0 : 1)))
            .get();
    final newestFirst = rows
        .map(_support.messageFromRow)
        .where((message) => message.id != excludeMessageId)
        .toList(growable: false);
    final selected = <LocalMessage>[];
    var characters = 0;
    for (final message in newestFirst) {
      if (selected.isNotEmpty &&
          characters + message.text.length > maxCharacters) {
        break;
      }
      selected.add(message);
      characters += message.text.length;
    }
    return selected.reversed.toList(growable: false);
  }

  Future<LocalRecoveryReport> recoverInterruptedState() {
    return _database.transaction(() async {
      final streamingMessages =
          await (_database.select(_database.chatMessages)..where(
                (table) =>
                    table.role.equals('assistant') &
                    table.status.equals(LocalMessageStatus.streaming.name),
              ))
              .get();
      final sessionIds = streamingMessages.map((row) => row.sessionId).toSet();
      final interruptedMessages = streamingMessages.isEmpty
          ? 0
          : await (_database.update(_database.chatMessages)..where(
                  (table) =>
                      table.role.equals('assistant') &
                      table.status.equals(LocalMessageStatus.streaming.name),
                ))
                .write(
                  app_db.ChatMessagesCompanion(
                    status: drift.Value(LocalMessageStatus.interrupted.name),
                    updatedAt: drift.Value(_support.clock()),
                  ),
                );
      if (sessionIds.isNotEmpty) {
        await (_database.update(_database.chatSessions)..where(
              (table) =>
                  table.id.isIn(sessionIds) & table.status.equals('active'),
            ))
            .write(
              app_db.ChatSessionsCompanion(
                status: const drift.Value('interrupted'),
                updatedAt: drift.Value(_support.clock()),
              ),
            );
      }
      final missingAudioSegments =
          await (_database.update(_database.audioSegments)..where(
                (table) => table.status.isIn([
                  LocalAudioStatus.pending.name,
                  LocalAudioStatus.synthesizing.name,
                ]),
              ))
              .write(
                app_db.AudioSegmentsCompanion(
                  status: drift.Value(LocalAudioStatus.missing.name),
                  updatedAt: drift.Value(_support.clock()),
                ),
              );
      return LocalRecoveryReport(
        interruptedMessages: interruptedMessages,
        missingAudioSegments: missingAudioSegments,
        removedOrphanFiles: 0,
      );
    });
  }
}
