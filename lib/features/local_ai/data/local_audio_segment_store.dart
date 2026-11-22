import 'package:drift/drift.dart' as drift;

import '../../../core/db/app_database.dart' as app_db;
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import 'local_ai_file_store.dart';
import 'local_session_row_support.dart';

/// Audio-segment rows and the managed files they reference.
class LocalAudioSegmentStore {
  LocalAudioSegmentStore(this._support, this._files);

  final LocalSessionRowSupport _support;
  final LocalAiFileStore _files;

  app_db.AppDatabase get _database => _support.database;

  Future<LocalAudioSegment> ensureAudioSegment({
    required SpaceId space,
    required String sessionId,
    required String messageId,
    required int seq,
    required String text,
  }) {
    return _database.transaction(() async {
      final message = await _support.findMessageRow(space, messageId);
      if (message == null || message.sessionId != sessionId) {
        throw ArgumentError.value(
          messageId,
          'messageId',
          'message does not belong to this session and space',
        );
      }
      final existing =
          await (_database.select(_database.audioSegments)..where(
                (table) =>
                    table.messageId.equals(messageId) &
                    table.seq.equals(seq) &
                    table.spaceId.equals(space.value),
              ))
              .getSingleOrNull();
      if (existing != null) {
        return _support.audioFromRow(existing);
      }
      final now = _support.clock();
      final id = _support.uuid.v4();
      await _database
          .into(_database.audioSegments)
          .insert(
            app_db.AudioSegmentsCompanion.insert(
              id: id,
              sessionId: sessionId,
              messageId: messageId,
              spaceId: space.value,
              seq: seq,
              textValue: text,
              status: LocalAudioStatus.pending.name,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return LocalAudioSegment(
        id: id,
        sessionId: sessionId,
        messageId: messageId,
        spaceId: space,
        seq: seq,
        text: text,
        status: LocalAudioStatus.pending,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  Future<void> updateAudioSegment({
    required SpaceId space,
    required String segmentId,
    required LocalAudioStatus status,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) async {
    await (_database.update(_database.audioSegments)..where(
          (table) =>
              table.id.equals(segmentId) & table.spaceId.equals(space.value),
        ))
        .write(
          app_db.AudioSegmentsCompanion(
            status: drift.Value(status.name),
            relativePath: drift.Value(relativePath),
            mimeType: drift.Value(relativePath == null ? null : 'audio/mpeg'),
            errorCode: drift.Value(errorCode),
            errorMessage: drift.Value(errorMessage),
            updatedAt: drift.Value(_support.clock()),
          ),
        );
  }

  Future<List<LocalAudioSegment>> listAudioSegments(
    SpaceId space,
    String messageId,
  ) async {
    final rows =
        await (_database.select(_database.audioSegments)
              ..where(
                (table) =>
                    table.spaceId.equals(space.value) &
                    table.messageId.equals(messageId),
              )
              ..orderBy([(table) => drift.OrderingTerm(expression: table.seq)]))
            .get();
    return rows.map(_support.audioFromRow).toList(growable: false);
  }

  Future<Map<String, List<LocalAudioSegment>>> listAudioSegmentsByMessage(
    SpaceId space,
    Iterable<String> messageIds,
  ) async {
    final ids = messageIds.toSet().toList(growable: false);
    if (ids.isEmpty) {
      return const {};
    }
    final rows =
        await (_database.select(_database.audioSegments)
              ..where(
                (table) =>
                    table.spaceId.equals(space.value) &
                    table.messageId.isIn(ids),
              )
              ..orderBy([
                (table) => drift.OrderingTerm(expression: table.messageId),
                (table) => drift.OrderingTerm(expression: table.seq),
              ]))
            .get();
    final grouped = <String, List<LocalAudioSegment>>{
      for (final id in ids) id: <LocalAudioSegment>[],
    };
    for (final row in rows) {
      final segment = _support.audioFromRow(row);
      grouped[segment.messageId]!.add(segment);
    }
    return grouped;
  }

  /// Removes every audio segment of one message together with its cached
  /// file. Used before regenerating an interrupted opening row in place so
  /// the new opening text can never replay stale audio from the previous
  /// attempt.
  Future<int> deleteMessageAudio({
    required SpaceId space,
    required String messageId,
  }) async {
    final segments = await listAudioSegments(space, messageId);
    for (final segment in segments) {
      final path = segment.relativePath;
      if (path != null) {
        await _files.deleteRelative(path);
      }
    }
    await (_database.delete(_database.audioSegments)..where(
          (table) =>
              table.messageId.equals(messageId) &
              table.spaceId.equals(space.value),
        ))
        .go();
    return segments.length;
  }

  Future<Set<String>> listReferencedRelativePaths() async {
    final paths = <String>{};
    final voiceRows = await _database.select(_database.voiceAssets).get();
    for (final row in voiceRows) {
      paths.add(row.relativePath);
    }
    final audioRows = await _database.select(_database.audioSegments).get();
    for (final row in audioRows) {
      final path = row.relativePath;
      if (path != null) {
        paths.add(path);
      }
    }
    return paths;
  }
}
