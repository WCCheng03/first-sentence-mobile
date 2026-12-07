import 'dart:async';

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

  test(
    'attempt numbers are monotonic and replace rejects any attempt',
    () async {
      final created = await _singleItemSession(repo);
      final item = created.items.single;

      final first = await repo.createAttempt(
        itemId: item.id,
        answerText: 'I was late.',
        inputMode: SentencePracticeInputMode.text,
      );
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
    },
  );

  test('createAttempt promotes a skipped item back to pending', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;

    await repo.skipItem(item.id);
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
  });

  test(
    'replacePendingItem resets a skipped item without losing its order',
    () async {
      final created = await _singleItemSession(repo);
      final item = created.items.single;
      await repo.skipItem(item.id);

      final replaced = await repo.replacePendingItem(
        itemId: item.id,
        prompt: _sentencePrompt(),
      );

      expect(replaced.id, item.id);
      expect(replaced.sortIndex, item.sortIndex);
      expect(replaced.status, SentencePracticeItemStatus.pending);
      expect(replaced.completedAt, isNull);
    },
  );

  test('completeAttempt grades attempt and completes item', () async {
    final created = await _singleItemSession(repo);
    final attempt = await repo.createAttempt(
      itemId: created.items.single.id,
      answerText: 'I was supposed to arrive earlier.',
      inputMode: SentencePracticeInputMode.text,
    );

    final graded = await repo.completeAttempt(
      attemptId: attempt.id,
      feedback: _feedback(),
    );
    final loaded = (await repo.loadSession(created.session.id))!;

    expect(graded.status, SentencePracticeAttemptStatus.graded);
    expect(graded.feedback, _feedback());
    expect(graded.gradedAt, _now);
    expect(loaded.items.single.status, SentencePracticeItemStatus.completed);
    expect(loaded.items.single.completedAt, _now);
  });

  test('failAttempt preserves the submitted answer', () async {
    final created = await _singleItemSession(repo);
    final attempt = await repo.createAttempt(
      itemId: created.items.single.id,
      answerText: 'I arrived late.',
      inputMode: SentencePracticeInputMode.voice,
    );

    final failed = await repo.failAttempt(attempt.id);
    final loaded = (await repo.loadSession(created.session.id))!;

    expect(failed.status, SentencePracticeAttemptStatus.failed);
    expect(failed.answerText, 'I arrived late.');
    expect(loaded.items.single.status, SentencePracticeItemStatus.pending);
  });

  test('completeSession requires every item completed or skipped', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;

    await expectLater(
      repo.completeSession(created.session.id),
      throwsA(isA<SentencePracticeStateException>()),
    );
    await repo.skipItem(item.id);
    final completed = await repo.completeSession(created.session.id);

    expect(completed.status, SentencePracticeSessionStatus.completed);
    expect(completed.completedAt, _now);
  });

  test('watchSummaries reports factual item and attempt counts', () async {
    final created = await _singleItemSession(repo);
    final item = created.items.single;
    await repo.createAttempt(
      itemId: item.id,
      answerText: 'first',
      inputMode: SentencePracticeInputMode.text,
    );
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
    final skippedSnapshot = Completer<SentencePracticeSessionSnapshot>();
    final subscription = repo.watchSession(created.session.id).listen((
      snapshot,
    ) {
      if (snapshot?.items.single.status == SentencePracticeItemStatus.skipped &&
          !skippedSnapshot.isCompleted) {
        skippedSnapshot.complete(snapshot!);
      }
    });

    await Future<void>.delayed(Duration.zero);
    await repo.skipItem(created.items.single.id);

    final updated = await skippedSnapshot.future.timeout(
      const Duration(seconds: 2),
    );
    expect(updated.items.single.status, SentencePracticeItemStatus.skipped);
    await subscription.cancel();
  });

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
