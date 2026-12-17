import 'dart:async';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_errors.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 12, 7, 9);

void main() {
  late AppDatabase db;
  late SentencePracticeRepository repo;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SentencePracticeRepository(db, clock: () => _now);
  });

  tearDown(() async {
    await db.close();
  });

  test('createSession stores prompts in stable order', () async {
    final snapshot = await repo.createSession(
      config: _config(
        exerciseMode: SentencePracticeExerciseMode.mixed,
        questionCount: 2,
      ),
      contentSource: SentencePracticeContentSource.currentPlan,
      sourcePlanId: 'plan.1',
      prompts: [_sentencePrompt(), _translationPrompt()],
    );

    expect(snapshot.items.map((item) => item.sortIndex), [0, 1]);
    expect(snapshot.items.map((item) => item.prompt), [
      _sentencePrompt(),
      _translationPrompt(),
    ]);
    expect(snapshot.session.sourcePlanId, 'plan.1');
    expect(snapshot.session.questionCount, 2);
    expect(await repo.loadSession(snapshot.session.id), snapshot);
  });

  test('attempt numbers stay monotonic after grading and replace rejects any attempt', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;

    final first = await repo.createAttempt(
      itemId: item.id,
      answerText: 'I was late.',
      inputMode: SentencePracticeInputMode.text,
    );
    await repo.completeAttempt(attemptId: first.id, feedback: _feedback());
    final second = await repo.createAttempt(
      itemId: item.id,
      answerText: 'I arrived late.',
      inputMode: SentencePracticeInputMode.voice,
      referenceViewedBeforeAttempt: true,
    );

    expect([first.attemptNumber, second.attemptNumber], [1, 2]);
    expect(second.referenceViewedBeforeAttempt, isTrue);
    await expectLater(
      repo.replacePendingItem(itemId: item.id, prompt: _sentencePrompt()),
      throwsA(isA<SentencePracticeStateException>()),
    );
  });

  test('a second pending attempt for the same item is rejected across repository instances', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    final otherInstance = SentencePracticeRepository(db, clock: () => _now);

    final first = await repo.createAttempt(
      itemId: item.id,
      answerText: 'first pending answer',
      inputMode: SentencePracticeInputMode.text,
    );

    await expectLater(
      otherInstance.createAttempt(
        itemId: item.id,
        answerText: 'second pending answer',
        inputMode: SentencePracticeInputMode.text,
      ),
      throwsA(isA<SentencePracticeStateException>()),
    );

    final loaded = (await repo.loadSession(created.session.id))!;
    expect(loaded.attempts, hasLength(1));
    expect(loaded.attempts.single.id, first.id);
    expect(loaded.attempts.single.attemptNumber, 1);
  });

  test('a retry is allowed after the previous attempt was graded', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    final first = await repo.createAttempt(
      itemId: item.id,
      answerText: 'first answer',
      inputMode: SentencePracticeInputMode.text,
    );
    await repo.completeAttempt(attemptId: first.id, feedback: _feedback());

    final retry = await repo.createAttempt(
      itemId: item.id,
      answerText: 'retry answer',
      inputMode: SentencePracticeInputMode.text,
    );

    expect(retry.attemptNumber, 2);
    final loaded = (await repo.loadSession(created.session.id))!;
    expect(loaded.attempts.map((attempt) => attempt.status), [
      SentencePracticeAttemptStatus.graded,
      SentencePracticeAttemptStatus.pending,
    ]);
  });

  test(
    'createAttempt promotes a legacy skipped item back to pending',
    () async {
      final created = await _singleItemSession(repo);
      final item = created.items.single;

      await (db.update(
        db.sentencePracticeItems,
      )..where((row) => row.id.equals(item.id))).write(
        const SentencePracticeItemsCompanion(status: drift.Value('skipped')),
      );
      expect(
        (await repo.loadSession(created.session.id))!.items.single.status,
        SentencePracticeItemStatus.skipped,
      );

      await repo.createAttempt(
        itemId: item.id,
        answerText: 'I was late.',
        inputMode: SentencePracticeInputMode.text,
      );

      expect(
        (await repo.loadSession(created.session.id))!.items.single.status,
        SentencePracticeItemStatus.pending,
      );
    },
  );

  test('replacePendingItem persists the new prompt as pending', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    final replacementPrompt = _replacementPrompt();

    final replaced = await repo.replacePendingItem(
      itemId: item.id,
      prompt: replacementPrompt,
    );
    final loaded = (await repo.loadSession(created.session.id))!;

    expect(replaced.id, item.id);
    expect(replaced.sortIndex, item.sortIndex);
    expect(loaded.items.single.prompt, replacementPrompt);
    expect(loaded.items.single.status, SentencePracticeItemStatus.pending);
    expect(loaded.items.single.completedAt, isNull);
  });

  test('completeAttempt persists grading and item completion', () async {
    final created = await _singleItemSession(repo);
    final attempt = await repo.createAttempt(
      itemId: created.items.single.id,
      answerText: 'I was supposed to arrive earlier.',
      inputMode: SentencePracticeInputMode.text,
    );

    await repo.completeAttempt(attemptId: attempt.id, feedback: _feedback());
    final loaded = (await repo.loadSession(created.session.id))!;
    final loadedAttempt = loaded.attempts.single;

    expect(loadedAttempt.status, SentencePracticeAttemptStatus.graded);
    expect(loadedAttempt.feedback, _feedback());
    expect(loadedAttempt.gradedAt, _now);
    expect(loaded.items.single.status, SentencePracticeItemStatus.completed);
    expect(loaded.items.single.completedAt, _now);
  });

  test('failAttempt persists failed status and submitted answer', () async {
    final created = await _singleItemSession(repo);
    final attempt = await repo.createAttempt(
      itemId: created.items.single.id,
      answerText: 'I arrived late.',
      inputMode: SentencePracticeInputMode.voice,
    );

    await repo.failAttempt(attempt.id);
    final loaded = (await repo.loadSession(created.session.id))!;
    final loadedAttempt = loaded.attempts.single;

    expect(loadedAttempt.status, SentencePracticeAttemptStatus.failed);
    expect(loadedAttempt.answerText, 'I arrived late.');
    expect(loadedAttempt.gradedAt, isNull);
    expect(loaded.items.single.status, SentencePracticeItemStatus.pending);
  });

  test('completeSession preserves unanswered items', () async {
    final created = await _singleItemSession(repo);
    final completed = await repo.completeSession(created.session.id);

    expect(completed.status, SentencePracticeSessionStatus.completed);
    expect(completed.completedAt, _now);
    final loaded = (await repo.loadSession(created.session.id))!;
    expect(loaded.items.single.status, SentencePracticeItemStatus.pending);
    expect(loaded.attempts, isEmpty);
  });

  test('completeSession rejects a pending first attempt', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    await repo.createAttempt(
      itemId: item.id,
      answerText: 'I was late.',
      inputMode: SentencePracticeInputMode.text,
    );

    await expectLater(
      repo.completeSession(created.session.id),
      throwsA(isA<SentencePracticeStateException>()),
    );

    final loaded = (await repo.loadSession(created.session.id))!;
    expect(loaded.items.single.status, SentencePracticeItemStatus.pending);
    expect(
      loaded.attempts.single.status,
      SentencePracticeAttemptStatus.pending,
    );
  });

  test('completeSession rejects a pending retry on a completed item', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    final firstAttempt = await repo.createAttempt(
      itemId: item.id,
      answerText: 'first answer',
      inputMode: SentencePracticeInputMode.text,
    );
    await repo.completeAttempt(
      attemptId: firstAttempt.id,
      feedback: _feedback(),
    );
    await repo.createAttempt(
      itemId: item.id,
      answerText: 'retry answer',
      inputMode: SentencePracticeInputMode.text,
    );

    await expectLater(
      repo.completeSession(created.session.id),
      throwsA(isA<SentencePracticeStateException>()),
    );

    final loaded = (await repo.loadSession(created.session.id))!;
    expect(loaded.session.status, SentencePracticeSessionStatus.inProgress);
    expect(loaded.items.single.status, SentencePracticeItemStatus.completed);
    expect(loaded.attempts.last.status, SentencePracticeAttemptStatus.pending);
  });

  test('watchSummaries reports factual item and attempt counts', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    await repo.createAttempt(
      itemId: item.id,
      answerText: 'first',
      inputMode: SentencePracticeInputMode.text,
    );
    final first = (await repo.loadSession(created.session.id))!.attempts.single;
    await repo.completeAttempt(attemptId: first.id, feedback: _feedback());
    final attempt = await repo.createAttempt(
      itemId: item.id,
      answerText: 'second',
      inputMode: SentencePracticeInputMode.text,
    );
    await repo.completeAttempt(attemptId: attempt.id, feedback: _feedback());

    final summaries = await repo.watchSummaries().first;

    expect(summaries, hasLength(1));
    expect(summaries.single.answeredItemCount, 1);
    expect(summaries.single.skippedItemCount, 0);
    expect(summaries.single.attemptCount, 2);
    expect(summaries.single.retryCount, 1);
  });

  test('watchSession emits the updated snapshot', () async {
    final created = await _singleItemSession(repo);
    final completedSnapshot = Completer<SentencePracticeSessionSnapshot>();
    final subscription = repo.watchSession(created.session.id).listen((
      snapshot,
    ) {
      if (snapshot?.session.isCompleted == true &&
          !completedSnapshot.isCompleted) {
        completedSnapshot.complete(snapshot!);
      }
    });

    await Future<void>.delayed(Duration.zero);
    await repo.completeSession(created.session.id);

    final updated = await completedSnapshot.future.timeout(
      const Duration(seconds: 2),
    );
    expect(updated.session.isCompleted, isTrue);
    await subscription.cancel();
  });

  test(
    'loadSession returns one consistent snapshot during a concurrent delete',
    () async {
      final interceptor = _PauseSessionReadInterceptor();
      await db.close();
      db = AppDatabase.forTesting(
        NativeDatabase.memory().interceptWith(interceptor),
      );
      repo = SentencePracticeRepository(db, clock: () => _now);

      final created = await _singleItemSession(repo);
      await repo.createAttempt(
        itemId: created.items.single.id,
        answerText: 'I was late.',
        inputMode: SentencePracticeInputMode.text,
      );

      interceptor.arm();
      final loading = repo.loadSession(created.session.id);
      await interceptor.paused.future.timeout(const Duration(seconds: 2));

      final deleting = repo.deleteSession(created.session.id);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      interceptor.release();

      final snapshot = await loading.timeout(const Duration(seconds: 2));
      await deleting.timeout(const Duration(seconds: 2));

      expect(snapshot, isNotNull);
      expect(snapshot!.session.id, created.session.id);
      expect(snapshot.items, hasLength(1));
      expect(snapshot.attempts, hasLength(1));
      expect(await repo.loadSession(created.session.id), isNull);
    },
  );
  test('deleteSession cascades items and attempts', () async {
    final created = await _singleItemSession(repo);
    await repo.createAttempt(
      itemId: created.items.single.id,
      answerText: 'I was late.',
      inputMode: SentencePracticeInputMode.text,
    );

    await repo.deleteSession(created.session.id);

    expect(await repo.loadSession(created.session.id), isNull);
    expect(await db.select(db.sentencePracticeItems).get(), isEmpty);
    expect(await db.select(db.sentencePracticeAttempts).get(), isEmpty);
  });

  test('deleting plan does not delete practice history', () async {
    await db
        .into(db.learningPlans)
        .insert(
          LearningPlansCompanion.insert(
            id: 'plan.1',
            languageCode: 'en',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    final created = await repo.createSession(
      config: _config(),
      contentSource: SentencePracticeContentSource.currentPlan,
      sourcePlanId: 'plan.1',
      prompts: [_sentencePrompt()],
    );

    await db.delete(db.learningPlans).go();

    expect(await repo.loadSession(created.session.id), isNotNull);
    expect(
      (await repo.loadSession(created.session.id))!.session.sourcePlanId,
      'plan.1',
    );
  });

  test('clearAll removes every practice record', () async {
    await _singleItemSession(repo);
    await _singleItemSession(repo);

    await repo.clearAll();

    expect(await repo.watchSummaries().first, isEmpty);
    expect(await db.select(db.sentencePracticeItems).get(), isEmpty);
    expect(await db.select(db.sentencePracticeAttempts).get(), isEmpty);
  });
}

Future<SentencePracticeSessionSnapshot> _singleItemSession(
  SentencePracticeRepository repo,
) {
  return repo.createSession(
    config: _config(),
    contentSource: SentencePracticeContentSource.aiFallback,
    prompts: [_sentencePrompt()],
  );
}

SentencePracticeConfig _config({
  SentencePracticeExerciseMode exerciseMode =
      SentencePracticeExerciseMode.sentence,
  int questionCount = 1,
}) {
  return SentencePracticeConfig(
    languageCode: 'en',
    languageName: 'English',
    exerciseMode: exerciseMode,
    topic: '',
    difficulty: SentencePracticeDifficulty.a1,
    questionCount: questionCount,
  );
}

SentencePracticeQuestionPrompt _sentencePrompt() {
  return SentencePracticeQuestionPrompt.sentence(
    targetExpression: 'be supposed to',
    targetExpressionGloss: '本应该',
    situation: '朋友迟到了。',
    instruction: '请用该表达写一句英文。',
    suggestedSentenceCount: 1,
  );
}

class _PauseSessionReadInterceptor extends drift.QueryInterceptor {
  final paused = Completer<void>();
  final _released = Completer<void>();
  var _armed = false;

  void arm() {
    _armed = true;
  }

  void release() {
    if (!_released.isCompleted) {
      _released.complete();
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    drift.QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (_armed && statement.contains('sentence_practice_sessions')) {
      _armed = false;
      paused.complete();
      await _released.future;
    }
    return rows;
  }
}

SentencePracticeQuestionPrompt _replacementPrompt() {
  return SentencePracticeQuestionPrompt.sentence(
    targetExpression: 'turn out',
    targetExpressionGloss: '结果是',
    situation: '原计划改变。',
    instruction: '请用该表达写一句英文。',
    suggestedSentenceCount: 1,
  );
}

SentencePracticeQuestionPrompt _translationPrompt() {
  return SentencePracticeQuestionPrompt.translation(
    sourceText: '我本来想坐地铁。',
    instruction: '请翻译成英文。',
  );
}

SentencePracticeFeedback _feedback() {
  return const SentencePracticeFeedback(
    taskFit: '切题',
    grammar: '语法清楚',
    naturalness: '表达自然',
    referenceAnswer: 'I was supposed to arrive earlier.',
  );
}
