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

  Future<LocalAudioSegment?> updateAudioSegment({
    required SpaceId space,
    required String segmentId,
    required LocalAudioStatus status,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) async {
    return _database.transaction(() async {
      final current =
          await (_database.select(_database.audioSegments)..where(
                (table) =>
                    table.id.equals(segmentId) &
                    table.spaceId.equals(space.value),
              ))
              .getSingleOrNull();
      if (current == null) {
        return null;
      }
      final updatedAt = _nextUpdatedAt(current.updatedAt);
      await _writeAudioSegment(
        space: space,
        segmentId: segmentId,
        status: status,
        updatedAt: updatedAt,
        relativePath: relativePath,
        errorCode: errorCode,
        errorMessage: errorMessage,
      );
      final updated =
          await (_database.select(_database.audioSegments)..where(
                (table) =>
                    table.id.equals(segmentId) &
                    table.spaceId.equals(space.value),
              ))
              .getSingleOrNull();
      return updated == null ? null : _support.audioFromRow(updated);
    });
  }

  Future<bool> finalizeAudioSegmentIfCurrent({
    required SpaceId space,
    required String segmentId,
    required DateTime expectedUpdatedAt,
    required LocalAudioStatus status,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) async {
    return _database.transaction(() async {
      final current =
          await (_database.select(_database.audioSegments)..where(
                (table) =>
                    table.id.equals(segmentId) &
                    table.spaceId.equals(space.value),
              ))
              .getSingleOrNull();
      if (current == null ||
          current.status != LocalAudioStatus.synthesizing.name ||
          !current.updatedAt.isAtSameMomentAs(expectedUpdatedAt)) {
        return false;
      }
      final updatedAt = _nextUpdatedAt(current.updatedAt);
      final changed =
          await (_database.update(_database.audioSegments)..where(
                (table) =>
                    table.id.equals(segmentId) &
                    table.spaceId.equals(space.value) &
                    table.status.equals(LocalAudioStatus.synthesizing.name) &
                    table.updatedAt.equals(expectedUpdatedAt),
              ))
              .write(
                app_db.AudioSegmentsCompanion(
                  status: drift.Value(status.name),
                  relativePath: drift.Value(relativePath),
                  mimeType: drift.Value(
                    relativePath == null ? null : 'audio/mpeg',
                  ),
                  errorCode: drift.Value(errorCode),
                  errorMessage: drift.Value(errorMessage),
                  updatedAt: drift.Value(updatedAt),
                ),
              );
      return changed > 0;
    });
  }

  Future<void> _writeAudioSegment({
    required SpaceId space,
    required String segmentId,
    required LocalAudioStatus status,
    required DateTime updatedAt,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) {
    return (_database.update(_database.audioSegments)..where(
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
            updatedAt: drift.Value(updatedAt),
          ),
        );
  }

  DateTime _nextUpdatedAt(DateTime current) {
    final now = _support.clock();
    return now.isAfter(current)
        ? now
        : current.add(const Duration(microseconds: 1));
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
