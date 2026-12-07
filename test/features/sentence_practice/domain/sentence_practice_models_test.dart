import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_errors.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('settings use confirmed defaults', () {
    const settings = SentencePracticeSettings();
    expect(settings.exerciseMode, SentencePracticeExerciseMode.sentence);
    expect(settings.difficulty, SentencePracticeDifficulty.a1);
    expect(settings.questionCount, 5);
    expect(settings.topic, isEmpty);
  });

  test('rejects out-of-range counts and overlong topics', () {
    expect(
      () => validateSentencePracticeConfig(_config(questionCount: 0)),
      throwsA(isA<SentencePracticeValidationException>()),
    );
    expect(
      () => validateSentencePracticeConfig(_config(questionCount: 11)),
      throwsA(isA<SentencePracticeValidationException>()),
    );
    expect(
      () => validateSentencePracticeConfig(
        _config(topic: List.filled(61, '旅').join()),
      ),
      throwsA(isA<SentencePracticeValidationException>()),
    );
  });

  test('mixed counts are balanced and one question stays sentence', () {
    expect(
      questionTypePlan(SentencePracticeExerciseMode.mixed, 1).sentenceCount,
      1,
    );
    expect(
      questionTypePlan(SentencePracticeExerciseMode.mixed, 1).translationCount,
      0,
    );
    expect(
      questionTypePlan(SentencePracticeExerciseMode.mixed, 5).sentenceCount,
      3,
    );
    expect(
      questionTypePlan(SentencePracticeExerciseMode.mixed, 5).translationCount,
      2,
    );
  });

  test('Chinese rejects translation and mixed', () {
    expect(
      () => validateSentencePracticeConfig(
        _config(
          languageCode: 'zh',
          mode: SentencePracticeExerciseMode.translation,
        ),
      ),
      throwsA(isA<SentencePracticeValidationException>()),
    );
    expect(
      () => validateSentencePracticeConfig(
        _config(languageCode: 'zh', mode: SentencePracticeExerciseMode.mixed),
      ),
      throwsA(isA<SentencePracticeValidationException>()),
    );
  });

  test('prompt JSON round-trips the target gloss', () {
    final prompt = SentencePracticeQuestionPrompt.sentence(
      targetExpression: 'be supposed to',
      targetExpressionGloss: '本应该',
      situation: '朋友迟到了。',
      instruction: '请用该表达说 2 句英文。',
      suggestedSentenceCount: 2,
    );
    expect(SentencePracticeQuestionPrompt.fromJson(prompt.toJson()), prompt);
  });

  test('validation accepts the boundaries and rejects an empty language', () {
    expect(
      () => validateSentencePracticeConfig(
        _config(topic: List.filled(60, '旅').join(), questionCount: 1),
      ),
      returnsNormally,
    );
    expect(
      () => validateSentencePracticeConfig(_config(questionCount: 10)),
      returnsNormally,
    );
    expect(
      () => validateSentencePracticeConfig(_config(languageCode: '  ')),
      throwsA(isA<SentencePracticeValidationException>()),
    );
  });

  test('type plans cover sentence-only and translation-only modes', () {
    expect(
      questionTypePlan(SentencePracticeExerciseMode.sentence, 4),
      const SentencePracticeTypePlan(sentenceCount: 4, translationCount: 0),
    );
    expect(
      questionTypePlan(SentencePracticeExerciseMode.translation, 4),
      const SentencePracticeTypePlan(sentenceCount: 0, translationCount: 4),
    );
  });

  test('settings, config and feedback round-trip JSON by value', () {
    const settings = SentencePracticeSettings(
      exerciseMode: SentencePracticeExerciseMode.mixed,
      topic: '旅行',
      difficulty: SentencePracticeDifficulty.b1,
      questionCount: 7,
    );
    expect(SentencePracticeSettings.fromJson(settings.toJson()), settings);
    expect(settings.toJson().containsKey('languageCode'), isFalse);

    final config = _config(
      languageCode: 'fr',
      languageName: '法语',
      mode: SentencePracticeExerciseMode.mixed,
      topic: '旅行',
      difficulty: SentencePracticeDifficulty.b2,
      questionCount: 8,
    );
    expect(SentencePracticeConfig.fromJson(config.toJson()), config);

    const feedback = SentencePracticeFeedback(
      taskFit: '完成了表达任务。',
      grammar: '应使用 supposed to come。',
      naturalness: '可以更口语化。',
      referenceAnswer: 'I was supposed to arrive earlier.',
    );
    expect(SentencePracticeFeedback.fromJson(feedback.toJson()), feedback);
  });

  test('session snapshot round-trips nested models by value', () {
    final createdAt = DateTime.utc(2026, 12, 7, 8, 30);
    final prompt = SentencePracticeQuestionPrompt.translation(
      sourceText: '我本来想坐地铁。',
      instruction: '请把这句话自然地翻译成英文。',
    );
    const feedback = SentencePracticeFeedback(
      taskFit: '切题。',
      grammar: '语法正确。',
      naturalness: '表达自然。',
      referenceAnswer: 'I meant to take the subway.',
    );
    final session = SentencePracticeSession(
      id: 'session.1',
      languageCode: 'en',
      languageName: '英语',
      exerciseMode: SentencePracticeExerciseMode.translation,
      difficulty: SentencePracticeDifficulty.a2,
      topic: null,
      contentSource: SentencePracticeContentSource.currentPlan,
      sourcePlanId: 'plan.1',
      questionCount: 1,
      status: SentencePracticeSessionStatus.inProgress,
      createdAt: createdAt,
      updatedAt: createdAt,
    );
    final item = SentencePracticeItem(
      id: 'item.1',
      sessionId: session.id,
      sortIndex: 0,
      type: SentencePracticeQuestionType.translation,
      prompt: prompt,
      status: SentencePracticeItemStatus.completed,
      createdAt: createdAt,
      completedAt: createdAt,
    );
    final attempt = SentencePracticeAttempt(
      id: 'attempt.1',
      itemId: item.id,
      attemptNumber: 1,
      inputMode: SentencePracticeInputMode.text,
      answerText: 'I wanted to take the subway.',
      referenceViewedBeforeAttempt: false,
      status: SentencePracticeAttemptStatus.graded,
      feedback: feedback,
      createdAt: createdAt,
      gradedAt: createdAt,
    );
    final snapshot = SentencePracticeSessionSnapshot(
      session: session,
      items: [item],
      attempts: [attempt],
    );

    final restored = SentencePracticeSessionSnapshot.fromJson(
      snapshot.toJson(),
    );
    expect(restored, snapshot);
    expect(() => restored.items.add(item), throwsUnsupportedError);
    expect(() => restored.attempts.add(attempt), throwsUnsupportedError);
  });

  test('session summary round-trips factual counts', () {
    final createdAt = DateTime.utc(2026, 12, 7, 8, 30);
    final summary = SentencePracticeSessionSummary(
      sessionId: 'session.1',
      languageCode: 'en',
      languageName: '英语',
      exerciseMode: SentencePracticeExerciseMode.mixed,
      difficulty: SentencePracticeDifficulty.a1,
      topic: '旅行',
      questionCount: 5,
      status: SentencePracticeSessionStatus.inProgress,
      createdAt: createdAt,
      updatedAt: createdAt,
      answeredItemCount: 2,
      skippedItemCount: 1,
      attemptCount: 4,
      retryCount: 2,
    );
    expect(SentencePracticeSessionSummary.fromJson(summary.toJson()), summary);
  });

  test('settings decoding rejects invalid persisted bounds', () {
    expect(
      () => SentencePracticeSettings.fromJson(<String, Object?>{
        'exerciseMode': 'sentence',
        'topic': '',
        'difficulty': 'A1',
        'questionCount': 999,
      }),
      throwsFormatException,
    );
    expect(
      () => SentencePracticeSettings.fromJson(<String, Object?>{
        'exerciseMode': 'sentence',
        'topic': List.filled(61, '旅').join(),
        'difficulty': 'A1',
        'questionCount': 5,
      }),
      throwsFormatException,
    );
  });

  test('config decoding rejects invalid counts topics and Chinese modes', () {
    for (final questionCount in <int>[0, 11]) {
      final json = _config().toJson()..['questionCount'] = questionCount;
      expect(
        () => SentencePracticeConfig.fromJson(json),
        throwsA(isA<SentencePracticeValidationException>()),
      );
    }

    final overlongTopic = _config().toJson()
      ..['topic'] = List.filled(61, '旅').join();
    expect(
      () => SentencePracticeConfig.fromJson(overlongTopic),
      throwsA(isA<SentencePracticeValidationException>()),
    );

    for (final mode in <SentencePracticeExerciseMode>[
      SentencePracticeExerciseMode.translation,
      SentencePracticeExerciseMode.mixed,
    ]) {
      final json = _config(
        languageCode: 'zh',
        languageName: '中文',
        mode: mode,
      ).toJson();
      expect(
        () => SentencePracticeConfig.fromJson(json),
        throwsA(isA<SentencePracticeValidationException>()),
      );
    }
  });

  test('sentence prompt decoding rejects incomplete variant fields', () {
    final valid = SentencePracticeQuestionPrompt.sentence(
      targetExpression: 'be supposed to',
      targetExpressionGloss: '本应该',
      situation: '朋友迟到了。',
      instruction: '请用该表达说 2 句英文。',
      suggestedSentenceCount: 2,
    ).toJson();

    final invalidVariants = <Map<String, Object?>>[
      Map<String, Object?>.of(valid)..['targetExpression'] = null,
      Map<String, Object?>.of(valid)..['targetExpressionGloss'] = ' ',
      Map<String, Object?>.of(valid)..['situation'] = '',
      Map<String, Object?>.of(valid)..['suggestedSentenceCount'] = null,
      Map<String, Object?>.of(valid)..['suggestedSentenceCount'] = 0,
    ];
    for (final json in invalidVariants) {
      expect(
        () => SentencePracticeQuestionPrompt.fromJson(json),
        throwsFormatException,
      );
    }
  });

  test('translation prompt decoding rejects an empty source text', () {
    final valid = SentencePracticeQuestionPrompt.translation(
      sourceText: '我本来想坐地铁。',
      instruction: '请把这句话自然地翻译成英文。',
    ).toJson();

    for (final sourceText in <Object?>[null, '', '   ']) {
      final json = Map<String, Object?>.of(valid)..['sourceText'] = sourceText;
      expect(
        () => SentencePracticeQuestionPrompt.fromJson(json),
        throwsFormatException,
      );
    }
  });

  test('item decoding rejects a type that differs from its prompt', () {
    final createdAt = DateTime.utc(2026, 12, 7, 8, 30);
    final prompt = SentencePracticeQuestionPrompt.sentence(
      targetExpression: 'be supposed to',
      targetExpressionGloss: '本应该',
      situation: '朋友迟到了。',
      instruction: '请用该表达说 2 句英文。',
      suggestedSentenceCount: 2,
    );
    final item = SentencePracticeItem(
      id: 'item.1',
      sessionId: 'session.1',
      sortIndex: 0,
      type: SentencePracticeQuestionType.sentence,
      prompt: prompt,
      status: SentencePracticeItemStatus.pending,
      createdAt: createdAt,
    );
    final json = item.toJson()..['type'] = 'translation';

    expect(() => SentencePracticeItem.fromJson(json), throwsFormatException);
  });

  test('type plan and session summary support copyWith', () {
    const plan = SentencePracticeTypePlan(
      sentenceCount: 3,
      translationCount: 2,
    );
    expect(
      plan.copyWith(sentenceCount: 4),
      const SentencePracticeTypePlan(sentenceCount: 4, translationCount: 2),
    );

    final createdAt = DateTime.utc(2026, 12, 7, 8, 30);
    final summary = SentencePracticeSessionSummary(
      sessionId: 'session.1',
      languageCode: 'en',
      languageName: '英语',
      exerciseMode: SentencePracticeExerciseMode.mixed,
      difficulty: SentencePracticeDifficulty.a1,
      topic: '旅行',
      questionCount: 5,
      status: SentencePracticeSessionStatus.inProgress,
      createdAt: createdAt,
      updatedAt: createdAt,
      answeredItemCount: 2,
      skippedItemCount: 1,
      attemptCount: 4,
      retryCount: 2,
    );
    expect(summary.copyWith(answeredItemCount: 3).answeredItemCount, 3);
  });

  test('domain exceptions expose their Chinese messages', () {
    const validation = SentencePracticeValidationException('配置无效');
    const state = SentencePracticeStateException('会话已结束');
    expect(validation.toString(), contains('配置无效'));
    expect(state.toString(), contains('会话已结束'));
  });
}

SentencePracticeConfig _config({
  String languageCode = 'en',
  String languageName = '英语',
  SentencePracticeExerciseMode mode = SentencePracticeExerciseMode.sentence,
  String topic = '',
  SentencePracticeDifficulty difficulty = SentencePracticeDifficulty.a1,
  int questionCount = 5,
}) {
  return SentencePracticeConfig(
    languageCode: languageCode,
    languageName: languageName,
    exerciseMode: mode,
    topic: topic,
    difficulty: difficulty,
    questionCount: questionCount,
  );
}
