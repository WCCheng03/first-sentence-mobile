import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';

class ContextSummaryRepository {
  ContextSummaryRepository(
    this._database, {
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _uuid = uuid ?? const Uuid(),
       _clock = clock ?? (() => DateTime.now().toUtc());

  final AppDatabase _database;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<LocalContextSummary?> get(SpaceId space, String sessionId) async {
    final row =
        await (_database.select(_database.contextSummaries)..where(
              (table) =>
                  table.spaceId.equals(space.value) &
                  table.sessionId.equals(sessionId),
            ))
            .getSingleOrNull();
    if (row == null) {
      return null;
    }
    return LocalContextSummary(
      spaceId: space,
      sessionId: row.sessionId,
      throughSeq: row.throughSeq,
      summary: row.summary,
      updatedAt: row.updatedAt,
    );
  }

  Future<void> delete(SpaceId space, String sessionId) async {
    await (_database.delete(_database.contextSummaries)..where(
          (table) =>
              table.spaceId.equals(space.value) &
              table.sessionId.equals(sessionId),
        ))
        .go();
  }

  Future<void> upsert({
    required SpaceId space,
    required String sessionId,
    required int throughSeq,
    required String summary,
  }) => _writeSummary(
    space: space,
    sessionId: sessionId,
    throughSeq: throughSeq,
    summary: summary,
  );

  Future<bool> upsertIfCurrent({
    required SpaceId space,
    required String sessionId,
    required int throughSeq,
    required String summary,
    required LocalContextSummaryFingerprint expectedFingerprint,
  }) async {
    return _database.transaction(() async {
      final current = await _currentFingerprint(space, sessionId);
      if (current != expectedFingerprint) {
        return false;
      }
      await _writeSummary(
        space: space,
        sessionId: sessionId,
        throughSeq: throughSeq,
        summary: summary,
      );
      return true;
    });
  }

  Future<void> _writeSummary({
    required SpaceId space,
    required String sessionId,
    required int throughSeq,
    required String summary,
  }) async {
    final existing =
        await (_database.select(_database.contextSummaries)..where(
              (table) =>
                  table.spaceId.equals(space.value) &
                  table.sessionId.equals(sessionId),
            ))
            .getSingleOrNull();
    final now = _clock();
    if (existing == null) {
      await _database
          .into(_database.contextSummaries)
          .insert(
            ContextSummariesCompanion.insert(
              id: _uuid.v4(),
              spaceId: space.value,
              sessionId: sessionId,
              throughSeq: throughSeq,
              summary: summary,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return;
    }
    await (_database.update(
      _database.contextSummaries,
    )..where((table) => table.id.equals(existing.id))).write(
      ContextSummariesCompanion(
        throughSeq: Value(throughSeq),
        summary: Value(summary),
        updatedAt: Value(now),
      ),
    );
  }

  Future<LocalContextSummaryFingerprint> _currentFingerprint(
    SpaceId space,
    String sessionId,
  ) async {
    final table = _database.chatSessions;
    final row =
        await (_database.select(table)..where(
              (row) =>
                  row.id.equals(sessionId) & row.spaceId.equals(space.value),
            ))
            .getSingleOrNull();
    return LocalContextSummaryFingerprint(
      maxSeq: 0,
      messageCount: 0,
      lastUpdatedAtMicros: row?.updatedAt.microsecondsSinceEpoch ?? 0,
    );
  }
}
