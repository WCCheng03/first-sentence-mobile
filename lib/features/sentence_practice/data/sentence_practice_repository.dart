import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/async/watch_latest_snapshot.dart';
import '../../../core/db/app_database.dart';
import '../../local_ai/domain/space_id.dart';
import '../domain/sentence_practice_content_resolver.dart';
import '../domain/sentence_practice_errors.dart';
import '../domain/sentence_practice_models.dart';

const Set<String> _practiceTables = <String>{
  'sentence_practice_sessions',
  'sentence_practice_items',
  'sentence_practice_attempts',
};

/// Persists sentence-practice sessions, items and attempts.
///
/// Every mutation that can touch more than one row runs inside one Drift
/// transaction. The session's [SentencePracticeSession.sourcePlanId] remains a
/// provenance snapshot only and is never used as a foreign key.
class SentencePracticeRepository {
  SentencePracticeRepository(
    this._database, {
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _uuid = uuid ?? const Uuid(),
       _clock = clock ?? DateTime.now;

  final AppDatabase _database;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<SentencePracticeSessionSnapshot> createSession({
    required SentencePracticeConfig config,
    required SentencePracticeContentSource contentSource,
    String? sourcePlanId,
    CloudEngineSnapshot? llmSnapshot,
    required List<SentencePracticeQuestionPrompt> prompts,
  }) async {
    validateSentencePracticeConfig(config);
    if (prompts.length != config.questionCount) {
      throw const SentencePracticeValidationException('题目数必须与配置一致');
    }
    for (final prompt in prompts) {
      _validatePrompt(prompt);
    }

    final sessionId = _uuid.v4();
    final now = _clock().toUtc();
    final normalizedTopic = config.topic.trim();
    final normalizedSourcePlanId = sourcePlanId?.trim();

    await _database.transaction(() async {
      await _database
          .into(_database.sentencePracticeSessions)
          .insert(
            SentencePracticeSessionsCompanion.insert(
              id: sessionId,
              languageCode: config.languageCode,
              languageName: config.languageName,
              exerciseMode: config.exerciseMode.wireValue,
              difficulty: config.difficulty.wireValue,
              topic: Value(normalizedTopic.isEmpty ? null : normalizedTopic),
              contentSource: contentSource.wireValue,
              sourcePlanId: Value(
                normalizedSourcePlanId == null || normalizedSourcePlanId.isEmpty
                    ? null
                    : normalizedSourcePlanId,
              ),
              questionCount: config.questionCount,
              llmSnapshotJson: Value(
                llmSnapshot == null ? null : jsonEncode(llmSnapshot.toJson()),
              ),
              llmConfigId: Value(llmSnapshot?.ref.id),
              status: Value(SentencePracticeSessionStatus.inProgress.wireValue),
              createdAt: now,
              updatedAt: now,
              completedAt: const Value(null),
            ),
          );

      await _database.batch((batch) {
        batch.insertAll(_database.sentencePracticeItems, [
          for (final (index, prompt) in prompts.indexed)
            _newItem(sessionId, index, prompt, now),
        ]);
      });
    });

    final snapshot = await loadSession(sessionId);
    if (snapshot == null) {
      throw StateError('Created sentence-practice session is missing.');
    }
    return snapshot;
  }

  /// Appends to the same open session and updates its count in one transaction.
  Future<String> appendQuestion({
    required String sessionId,
    required String afterItemId,
    required SentencePracticeQuestionPrompt prompt,
  }) {
    _validatePrompt(prompt);
    return _database.transaction(() async {
      final session = await _findSession(sessionId);
      _requireInProgress(session);
      final last = await _findItem(afterItemId);
      if (last.sessionId != sessionId ||
          last.sortIndex != session.questionCount - 1 ||
          last.status == SentencePracticeItemStatus.pending.wireValue) {
        throw const SentencePracticeStateException('题目已更新，请重新进入后继续');
      }
      final pending =
          await (_database.select(_database.sentencePracticeAttempts)
                ..where(
                  (row) =>
                      row.itemId.equals(last.id) &
                      row.status.equals(
                        SentencePracticeAttemptStatus.pending.wireValue,
                      ),
                )
                ..limit(1))
              .getSingleOrNull();
      if (pending != null) {
        throw const SentencePracticeStateException('当前题仍有待评价作答');
      }
      final now = _clock().toUtc();
      final item = _newItem(sessionId, session.questionCount, prompt, now);
      await _database.into(_database.sentencePracticeItems).insert(item);
      await (_database.update(
        _database.sentencePracticeSessions,
      )..where((row) => row.id.equals(sessionId))).write(
        SentencePracticeSessionsCompanion(
          questionCount: Value(session.questionCount + 1),
          updatedAt: Value(now),
        ),
      );
      return item.id.value;
    });
  }

  SentencePracticeItemsCompanion _newItem(
    String sessionId,
    int index,
    SentencePracticeQuestionPrompt prompt,
    DateTime now,
  ) => SentencePracticeItemsCompanion.insert(
    id: _uuid.v4(),
    sessionId: sessionId,
    sortIndex: index,
    exerciseType: prompt.type.wireValue,
    promptJson: jsonEncode(prompt.toJson()),
    createdAt: now,
  );

  Future<CloudEngineSnapshot> bindLlmIfAbsent(
    SpaceId space,
    String sessionId,
    CloudEngineSnapshot snapshot,
  ) {
    if (snapshot.ref.space != space) {
      throw ArgumentError.value(snapshot, 'snapshot', 'space mismatch');
    }
    return _database.transaction(() async {
      final row = await (_database.select(
        _database.sentencePracticeSessions,
      )..where((row) => row.id.equals(sessionId))).getSingleOrNull();
      if (row == null) {
        throw ArgumentError.value(sessionId, 'sessionId', 'does not exist');
      }
      final existing = _decodeLlmSnapshot(row.llmSnapshotJson);
      if (existing != null) {
        return existing;
      }
      await (_database.update(_database.sentencePracticeSessions)..where(
            (row) => row.id.equals(sessionId) & row.llmConfigId.isNull(),
          ))
          .write(
            SentencePracticeSessionsCompanion(
              llmSnapshotJson: Value(jsonEncode(snapshot.toJson())),
              llmConfigId: Value(snapshot.ref.id),
            ),
          );
      final updated = await (_database.select(
        _database.sentencePracticeSessions,
      )..where((row) => row.id.equals(sessionId))).getSingleOrNull();
      final saved = _decodeLlmSnapshot(updated?.llmSnapshotJson);
      if (saved == null) {
        throw StateError('LLM practice binding did not persist.');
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
      throw const FormatException('Invalid LLM practice snapshot.');
    }
    return CloudEngineSnapshot.fromJson(decoded.cast<String, Object?>());
  }

  Future<SentencePracticeSessionSnapshot?> loadSession(String sessionId) {
    return _database.transaction(() => _readSessionSnapshot(sessionId));
  }

  /// Reads recent prompts from the same scenario, including open sessions.
  Future<List<SentencePracticeQuestionPrompt>> recentScenarioPrompts({
    required SentencePracticeConfig config,
    required SentencePracticeSourceSelection source,
  }) async {
    final sessions = _database.sentencePracticeSessions;
    final items = _database.sentencePracticeItems;
    final topic = config.topic.trim().toLowerCase();
    final scenario = topic.isNotEmpty
        ? sessions.topic.lower().equals(topic)
        : sessions.topic.isNull() &
              sessions.contentSource.equals(source.contentSource.wireValue) &
              (source.sourcePlanId == null
                  ? sessions.sourcePlanId.isNull()
                  : sessions.sourcePlanId.equals(source.sourcePlanId!));
    final query =
        _database.select(items).join([
            innerJoin(sessions, items.sessionId.equalsExp(sessions.id)),
          ])
          ..where(
            sessions.languageCode.lower().equals(
                  config.languageCode.trim().toLowerCase(),
                ) &
                scenario,
          )
          ..orderBy([
            OrderingTerm.desc(items.createdAt),
            OrderingTerm.desc(sessions.createdAt),
            OrderingTerm.desc(items.sortIndex),
            OrderingTerm.desc(items.id),
          ])
          ..limit(30);
    return [
      for (final row in await query.get())
        _decodePrompt(row.readTable(items).promptJson),
    ];
  }

  Future<SentencePracticeSessionSnapshot?> _readSessionSnapshot(
    String sessionId,
  ) async {
    final session = await (_database.select(
      _database.sentencePracticeSessions,
    )..where((row) => row.id.equals(sessionId))).getSingleOrNull();
    if (session == null) {
      return null;
    }

    final itemRows =
        await (_database.select(_database.sentencePracticeItems)
              ..where((row) => row.sessionId.equals(sessionId))
              ..orderBy([
                (row) => OrderingTerm(expression: row.sortIndex),
                (row) => OrderingTerm(expression: row.id),
              ]))
            .get();
    final items = itemRows.map(_mapItem).toList(growable: false);

    final attempts = <SentencePracticeAttempt>[];
    if (itemRows.isNotEmpty) {
      final itemOrder = <String, int>{
        for (final row in itemRows) row.id: row.sortIndex,
      };
      final attemptRows = await (_database.select(
        _database.sentencePracticeAttempts,
      )..where((row) => row.itemId.isInQuery(_itemIds(sessionId)))).get();
      attemptRows.sort((left, right) {
        final byItem = (itemOrder[left.itemId] ?? 0).compareTo(
          itemOrder[right.itemId] ?? 0,
        );
        if (byItem != 0) return byItem;
        final byAttempt = left.attemptNumber.compareTo(right.attemptNumber);
        return byAttempt != 0 ? byAttempt : left.id.compareTo(right.id);
      });
      attempts.addAll(attemptRows.map(_mapAttempt));
    }

    return SentencePracticeSessionSnapshot(
      session: _mapSession(session),
      items: items,
      attempts: attempts,
    );
  }

  Stream<SentencePracticeSessionSnapshot?> watchSession(String sessionId) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_practiceTables),
      load: () => loadSession(sessionId),
    );
  }

  Stream<List<SentencePracticeSessionSummary>> watchSummaries() {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_practiceTables),
      load: _loadSummaries,
    );
  }

  Future<SentencePracticeItem> replacePendingItem({
    required String itemId,
    required SentencePracticeQuestionPrompt prompt,
  }) {
    _validatePrompt(prompt);
    return _database.transaction(() async {
      final item = await _findItem(itemId);
      final session = await _findSession(item.sessionId);
      _requireInProgress(session);

      final attempt =
          await (_database.select(_database.sentencePracticeAttempts)
                ..where((row) => row.itemId.equals(itemId))
                ..limit(1))
              .getSingleOrNull();
      if (attempt != null) {
        throw const SentencePracticeStateException('已有作答记录的题目不能换题');
      }

      final currentType = SentencePracticeQuestionType.fromWireValue(
        item.exerciseType,
      );
      if (prompt.type != currentType) {
        throw const SentencePracticeValidationException('换题必须保持原题型');
      }

      final now = _clock().toUtc();
      await (_database.update(
        _database.sentencePracticeItems,
      )..where((row) => row.id.equals(itemId))).write(
        SentencePracticeItemsCompanion(
          exerciseType: Value(prompt.type.wireValue),
          promptJson: Value(jsonEncode(prompt.toJson())),
          status: Value(SentencePracticeItemStatus.pending.wireValue),
          completedAt: const Value(null),
        ),
      );
      await _touchSession(session.id, now);

      return SentencePracticeItem(
        id: item.id,
        sessionId: item.sessionId,
        sortIndex: item.sortIndex,
        type: prompt.type,
        prompt: prompt,
        status: SentencePracticeItemStatus.pending,
        createdAt: item.createdAt.toUtc(),
        completedAt: null,
      );
    });
  }

  Future<SentencePracticeAttempt> createAttempt({
    required String itemId,
    required String answerText,
    required SentencePracticeInputMode inputMode,
    bool referenceViewedBeforeAttempt = false,
  }) {
    final normalizedAnswer = answerText.trim();
    if (normalizedAnswer.isEmpty) {
      throw const SentencePracticeValidationException('答案不能为空');
    }

    return _database.transaction(() async {
      final item = await _findItem(itemId);
      final session = await _findSession(item.sessionId);
      _requireInProgress(session);

      final pendingAttempt =
          await (_database.select(_database.sentencePracticeAttempts)
                ..where(
                  (row) =>
                      row.itemId.equals(itemId) &
                      row.status.equals(
                        SentencePracticeAttemptStatus.pending.wireValue,
                      ),
                )
                ..limit(1))
              .getSingleOrNull();
      if (pendingAttempt != null) {
        throw const SentencePracticeStateException('当前题目已有待评价作答');
      }

      final maximum = _database.sentencePracticeAttempts.attemptNumber.max();
      final maximumRow =
          await (_database.selectOnly(_database.sentencePracticeAttempts)
                ..addColumns([maximum])
                ..where(
                  _database.sentencePracticeAttempts.itemId.equals(itemId),
                ))
              .getSingle();
      final now = _clock().toUtc();
      final attemptNumber = (maximumRow.read(maximum) ?? 0) + 1;
      final attemptId = _uuid.v4();

      await _database
          .into(_database.sentencePracticeAttempts)
          .insert(
            SentencePracticeAttemptsCompanion.insert(
              id: attemptId,
              itemId: itemId,
              attemptNumber: attemptNumber,
              inputMode: Value(inputMode.wireValue),
              answerText: normalizedAnswer,
              referenceViewedBeforeAttempt: Value(referenceViewedBeforeAttempt),
              status: Value(SentencePracticeAttemptStatus.pending.wireValue),
              feedbackJson: const Value(null),
              createdAt: now,
              gradedAt: const Value(null),
            ),
          );

      if (item.status == SentencePracticeItemStatus.skipped.wireValue) {
        await (_database.update(
          _database.sentencePracticeItems,
        )..where((row) => row.id.equals(itemId))).write(
          SentencePracticeItemsCompanion(
            status: Value(SentencePracticeItemStatus.pending.wireValue),
            completedAt: const Value(null),
          ),
        );
      }
      await _touchSession(session.id, now);

      return SentencePracticeAttempt(
        id: attemptId,
        itemId: itemId,
        attemptNumber: attemptNumber,
        inputMode: inputMode,
        answerText: normalizedAnswer,
        referenceViewedBeforeAttempt: referenceViewedBeforeAttempt,
        status: SentencePracticeAttemptStatus.pending,
        createdAt: now,
      );
    });
  }

  Future<SentencePracticeAttempt> completeAttempt({
    required String attemptId,
    required SentencePracticeFeedback feedback,
  }) {
    return _database.transaction(() async {
      final attempt = await _findAttempt(attemptId);
      final item = await _findItem(attempt.itemId);
      final session = await _findSession(item.sessionId);
      _requireInProgress(session);
      if (attempt.status != SentencePracticeAttemptStatus.pending.wireValue &&
          attempt.status != SentencePracticeAttemptStatus.failed.wireValue) {
        throw const SentencePracticeStateException('只能完成待评价的尝试');
      }

      final now = _clock().toUtc();
      await (_database.update(
        _database.sentencePracticeAttempts,
      )..where((row) => row.id.equals(attemptId))).write(
        SentencePracticeAttemptsCompanion(
          status: Value(SentencePracticeAttemptStatus.graded.wireValue),
          feedbackJson: Value(jsonEncode(feedback.toJson())),
          gradedAt: Value(now),
        ),
      );
      await (_database.update(
        _database.sentencePracticeItems,
      )..where((row) => row.id.equals(item.id))).write(
        SentencePracticeItemsCompanion(
          status: Value(SentencePracticeItemStatus.completed.wireValue),
          completedAt: Value(now),
        ),
      );
      await _touchSession(session.id, now);

      return SentencePracticeAttempt(
        id: attempt.id,
        itemId: attempt.itemId,
        attemptNumber: attempt.attemptNumber,
        inputMode: SentencePracticeInputMode.fromWireValue(attempt.inputMode),
        answerText: attempt.answerText,
        referenceViewedBeforeAttempt: attempt.referenceViewedBeforeAttempt,
        status: SentencePracticeAttemptStatus.graded,
        feedback: feedback,
        createdAt: attempt.createdAt.toUtc(),
        gradedAt: now,
      );
    });
  }

  Future<SentencePracticeAttempt> failAttempt(String attemptId) {
    return _database.transaction(() async {
      final attempt = await _findAttempt(attemptId);
      final item = await _findItem(attempt.itemId);
      final session = await _findSession(item.sessionId);
      _requireInProgress(session);
      if (attempt.status != SentencePracticeAttemptStatus.pending.wireValue &&
          attempt.status != SentencePracticeAttemptStatus.failed.wireValue) {
        throw const SentencePracticeStateException('只能标记待评价尝试为失败');
      }

      final now = _clock().toUtc();
      await (_database.update(
        _database.sentencePracticeAttempts,
      )..where((row) => row.id.equals(attemptId))).write(
        SentencePracticeAttemptsCompanion(
          status: Value(SentencePracticeAttemptStatus.failed.wireValue),
          feedbackJson: const Value(null),
          gradedAt: const Value(null),
        ),
      );
      await _touchSession(session.id, now);

      return SentencePracticeAttempt(
        id: attempt.id,
        itemId: attempt.itemId,
        attemptNumber: attempt.attemptNumber,
        inputMode: SentencePracticeInputMode.fromWireValue(attempt.inputMode),
        answerText: attempt.answerText,
        referenceViewedBeforeAttempt: attempt.referenceViewedBeforeAttempt,
        status: SentencePracticeAttemptStatus.failed,
        createdAt: attempt.createdAt.toUtc(),
      );
    });
  }

  Future<SentencePracticeSession> completeSession(String sessionId) {
    return _database.transaction(() async {
      final session = await _findSession(sessionId);
      if (session.status == SentencePracticeSessionStatus.completed.wireValue) {
        return _mapSession(session);
      }

      final items = _database.sentencePracticeItems;
      final itemCount = items.id.count();
      final countRow =
          await (_database.selectOnly(items)
                ..addColumns([itemCount])
                ..where(items.sessionId.equals(sessionId)))
              .getSingle();
      if (countRow.read(itemCount) != session.questionCount) {
        throw const SentencePracticeStateException('练习题目数量不一致');
      }

      final pendingAttempt =
          await (_database.select(_database.sentencePracticeAttempts)
                ..where(
                  (row) =>
                      row.itemId.isInQuery(_itemIds(sessionId)) &
                      row.status.equals(
                        SentencePracticeAttemptStatus.pending.wireValue,
                      ),
                )
                ..limit(1))
              .getSingleOrNull();
      if (pendingAttempt != null) {
        throw const SentencePracticeStateException('仍有待评价作答');
      }

      final now = _clock().toUtc();
      await (_database.update(
        _database.sentencePracticeSessions,
      )..where((row) => row.id.equals(sessionId))).write(
        SentencePracticeSessionsCompanion(
          status: Value(SentencePracticeSessionStatus.completed.wireValue),
          updatedAt: Value(now),
          completedAt: Value(now),
        ),
      );

      return _mapSession(session).copyWith(
        status: SentencePracticeSessionStatus.completed,
        updatedAt: now,
        completedAt: now,
      );
    });
  }

  Future<void> deleteSession(String sessionId) {
    return _database.transaction(() async {
      await (_database.delete(
        _database.sentencePracticeSessions,
      )..where((row) => row.id.equals(sessionId))).go();
    });
  }

  Future<void> clearAll() {
    return _database.transaction(() async {
      await _database.delete(_database.sentencePracticeSessions).go();
    });
  }

  Future<List<SentencePracticeSessionSummary>> _loadSummaries() {
    return _database.transaction(_readSummaries);
  }

  Future<List<SentencePracticeSessionSummary>> _readSummaries() async {
    final sessions =
        await (_database.select(_database.sentencePracticeSessions)..orderBy([
              (row) => OrderingTerm(
                expression: row.createdAt,
                mode: OrderingMode.desc,
              ),
              (row) => OrderingTerm(expression: row.id),
            ]))
            .get();

    final summaries = <SentencePracticeSessionSummary>[];
    for (final session in sessions) {
      final items = await (_database.select(
        _database.sentencePracticeItems,
      )..where((row) => row.sessionId.equals(session.id))).get();
      final attempts = items.isEmpty
          ? const <SentencePracticeAttemptRow>[]
          : await (_database.select(_database.sentencePracticeAttempts)
                  ..where((row) => row.itemId.isInQuery(_itemIds(session.id))))
                .get();
      final attemptsPerItem = <String, int>{};
      for (final attempt in attempts) {
        attemptsPerItem.update(
          attempt.itemId,
          (count) => count + 1,
          ifAbsent: () => 1,
        );
      }
      final retryCount = attemptsPerItem.values.fold<int>(
        0,
        (total, count) => total + (count > 1 ? count - 1 : 0),
      );

      summaries.add(
        SentencePracticeSessionSummary(
          sessionId: session.id,
          languageCode: session.languageCode,
          languageName: session.languageName,
          exerciseMode: SentencePracticeExerciseMode.fromWireValue(
            session.exerciseMode,
          ),
          difficulty: SentencePracticeDifficulty.fromWireValue(
            session.difficulty,
          ),
          topic: session.topic,
          questionCount: session.questionCount,
          status: SentencePracticeSessionStatus.fromWireValue(session.status),
          createdAt: session.createdAt.toUtc(),
          updatedAt: session.updatedAt.toUtc(),
          answeredItemCount: items
              .where(
                (item) =>
                    item.status ==
                    SentencePracticeItemStatus.completed.wireValue,
              )
              .length,
          skippedItemCount: items
              .where(
                (item) =>
                    item.status == SentencePracticeItemStatus.skipped.wireValue,
              )
              .length,
          attemptCount: attempts.length,
          retryCount: retryCount,
        ),
      );
    }
    return List<SentencePracticeSessionSummary>.unmodifiable(summaries);
  }

  BaseSelectStatement<dynamic> _itemIds(String sessionId) {
    final items = _database.sentencePracticeItems;
    return _database.selectOnly(items)
      ..addColumns([items.id])
      ..where(items.sessionId.equals(sessionId));
  }

  Future<SentencePracticeSessionRow> _findSession(String sessionId) async {
    final row = await (_database.select(
      _database.sentencePracticeSessions,
    )..where((row) => row.id.equals(sessionId))).getSingleOrNull();
    if (row == null) {
      throw const SentencePracticeStateException('练习会话不存在');
    }
    return row;
  }

  Future<SentencePracticeItemRow> _findItem(String itemId) async {
    final row = await (_database.select(
      _database.sentencePracticeItems,
    )..where((row) => row.id.equals(itemId))).getSingleOrNull();
    if (row == null) {
      throw const SentencePracticeStateException('练习题目不存在');
    }
    return row;
  }

  Future<SentencePracticeAttemptRow> _findAttempt(String attemptId) async {
    final row = await (_database.select(
      _database.sentencePracticeAttempts,
    )..where((row) => row.id.equals(attemptId))).getSingleOrNull();
    if (row == null) {
      throw const SentencePracticeStateException('作答尝试不存在');
    }
    return row;
  }

  void _requireInProgress(SentencePracticeSessionRow session) {
    if (session.status != SentencePracticeSessionStatus.inProgress.wireValue) {
      throw const SentencePracticeStateException('已结束的练习只读');
    }
  }

  Future<void> _touchSession(String sessionId, DateTime now) async {
    await (_database.update(_database.sentencePracticeSessions)
          ..where((row) => row.id.equals(sessionId)))
        .write(SentencePracticeSessionsCompanion(updatedAt: Value(now)));
  }

  void _validatePrompt(SentencePracticeQuestionPrompt prompt) {
    SentencePracticeQuestionPrompt.fromJson(prompt.toJson());
  }

  SentencePracticeSession _mapSession(SentencePracticeSessionRow row) {
    return SentencePracticeSession(
      id: row.id,
      languageCode: row.languageCode,
      languageName: row.languageName,
      exerciseMode: SentencePracticeExerciseMode.fromWireValue(
        row.exerciseMode,
      ),
      difficulty: SentencePracticeDifficulty.fromWireValue(row.difficulty),
      topic: row.topic,
      contentSource: SentencePracticeContentSource.fromWireValue(
        row.contentSource,
      ),
      sourcePlanId: row.sourcePlanId,
      questionCount: row.questionCount,
      llmSnapshot: row.llmSnapshotJson == null
          ? null
          : CloudEngineSnapshot.fromJson(
              (jsonDecode(row.llmSnapshotJson!) as Map).cast<String, Object?>(),
            ),
      status: SentencePracticeSessionStatus.fromWireValue(row.status),
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
      completedAt: row.completedAt?.toUtc(),
    );
  }

  SentencePracticeItem _mapItem(SentencePracticeItemRow row) {
    final type = SentencePracticeQuestionType.fromWireValue(row.exerciseType);
    final prompt = _decodePrompt(row.promptJson);
    if (prompt.type != type) {
      throw const FormatException('Item type must match the prompt type.');
    }
    return SentencePracticeItem(
      id: row.id,
      sessionId: row.sessionId,
      sortIndex: row.sortIndex,
      type: type,
      prompt: prompt,
      status: SentencePracticeItemStatus.fromWireValue(row.status),
      createdAt: row.createdAt.toUtc(),
      completedAt: row.completedAt?.toUtc(),
    );
  }

  SentencePracticeAttempt _mapAttempt(SentencePracticeAttemptRow row) {
    return SentencePracticeAttempt(
      id: row.id,
      itemId: row.itemId,
      attemptNumber: row.attemptNumber,
      inputMode: SentencePracticeInputMode.fromWireValue(row.inputMode),
      answerText: row.answerText,
      referenceViewedBeforeAttempt: row.referenceViewedBeforeAttempt,
      status: SentencePracticeAttemptStatus.fromWireValue(row.status),
      feedback: row.feedbackJson == null
          ? null
          : SentencePracticeFeedback.fromJson(
              _decodeObject(row.feedbackJson!, 'feedback'),
            ),
      createdAt: row.createdAt.toUtc(),
      gradedAt: row.gradedAt?.toUtc(),
    );
  }

  SentencePracticeQuestionPrompt _decodePrompt(String source) {
    return SentencePracticeQuestionPrompt.fromJson(
      _decodeObject(source, 'prompt'),
    );
  }

  Map<String, Object?> _decodeObject(String source, String field) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw FormatException('Expected "$field" to be an object.');
    }
    return decoded.cast<String, Object?>();
  }
}
