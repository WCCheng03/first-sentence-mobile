import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_session_controller.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_evaluator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_generator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_content_resolver.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_errors.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 12, 7, 9);

CloudEngineSnapshot _legacySnapshot() => CloudEngineSnapshot.fromConfig(
  CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.llm,
      id: 'practice-legacy-llm',
    ),
    adapterType: CloudAdapterType.openAiChatCompletions,
    displayName: 'Legacy Practice LLM',
    endpoint: const CloudEndpoint(
      baseUrl: 'https://legacy.example.com/v1',
      path: 'chat/completions',
    ),
    modelName: 'legacy-model',
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
  ),
);

void main() {
  late AppDatabase db;
  late SentencePracticeRepository repository;
  late _ScriptedLlmClient llm;
  late SentencePracticeGenerator generator;
  late SentencePracticeEvaluator evaluator;
  late SentencePracticeSessionSnapshot session;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = SentencePracticeRepository(db, clock: () => _now);
    llm = _ScriptedLlmClient();
    generator = SentencePracticeGenerator(llm: llm);
    evaluator = SentencePracticeEvaluator(llm: llm);
    session = await _createSession(repository, count: 1);
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'submit persists attempt before grading and marks item completed',
    () async {
      final statusesSeenByModel = <SentencePracticeAttemptStatus>[];
      llm.onBeforeFeedback = () async {
        final persisted = await repository.loadSession(session.session.id);
        statusesSeenByModel.add(persisted!.attempts.single.status);
      };
      final controller = _controller(
        repository: repository,
        generator: generator,
        evaluator: evaluator,
      );

      await controller.load(session.session.id);
      await controller.submit('  I was supposed to arrive earlier.  ');

      expect(statusesSeenByModel, [SentencePracticeAttemptStatus.pending]);
      expect(llm.feedbackCalls, 1);
      expect(controller.state.draftText, 'I was supposed to arrive earlier.');
      expect(
        controller.state.snapshot!.items.single.status,
        SentencePracticeItemStatus.completed,
      );

      final persisted = await repository.loadSession(session.session.id);
      expect(persisted!.attempts, hasLength(1));
      expect(
        persisted.attempts.single.answerText,
        'I was supposed to arrive earlier.',
      );
      expect(
        persisted.attempts.single.status,
        SentencePracticeAttemptStatus.graded,
      );
    },
  );

  test(
    'identical latest answer is blocked before persistence and model call',
    () async {
      final controller = _controller(
        repository: repository,
        generator: generator,
        evaluator: evaluator,
      );
      await controller.load(session.session.id);
      await controller.submit('I was late.');
      await controller.retryAnswer();

      expect(controller.state.draftText, isEmpty);
      await controller.submit('  I was late.  ');

      final persisted = await repository.loadSession(session.session.id);
      expect(persisted!.attempts, hasLength(1));
      expect(llm.feedbackCalls, 1);
      expect(controller.state.errorMessage, contains('答案和上一次相同'));
    },
  );

  test('grading failure keeps answer and retries the same attempt', () async {
    llm.failNextFeedback = true;
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(session.session.id);

    await controller.submit('I was late.');

    var persisted = await repository.loadSession(session.session.id);
    final attemptId = persisted!.attempts.single.id;
    expect(
      persisted.attempts.single.status,
      SentencePracticeAttemptStatus.failed,
    );
    expect(persisted.attempts.single.answerText, 'I was late.');
    expect(controller.state.draftText, 'I was late.');
    expect(
      controller.state.snapshot!.attempts.single.status,
      SentencePracticeAttemptStatus.failed,
    );

    llm.failNextFeedback = false;
    await controller.retryEvaluation();

    persisted = await repository.loadSession(session.session.id);
    expect(persisted!.attempts, hasLength(1));
    expect(persisted.attempts.single.id, attemptId);
    expect(
      persisted.attempts.single.status,
      SentencePracticeAttemptStatus.graded,
    );
    expect(llm.feedbackCalls, 2);
    expect(
      controller.state.snapshot!.attempts.single.status,
      SentencePracticeAttemptStatus.graded,
    );
  });

  test('retry answer starts blank', () async {
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(session.session.id);

    await controller.submit('I was late.');
    expect(
      controller.state.snapshot!.items.single.status,
      SentencePracticeItemStatus.completed,
    );

    await controller.retryAnswer();
    expect(controller.state.draftText, isEmpty);
    await controller.submit('I arrived later than expected.');

    final persisted = await repository.loadSession(session.session.id);
    expect(persisted!.attempts, hasLength(2));
    expect(persisted.items.single.status, SentencePracticeItemStatus.completed);
  });

  test('complete retains unanswered items in a read-only session', () async {
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(session.session.id);

    expect(controller.state.canComplete, isTrue);
    await controller.complete();

    expect(
      controller.state.snapshot!.session.status,
      SentencePracticeSessionStatus.completed,
    );
    expect(
      controller.state.currentItem!.status,
      SentencePracticeItemStatus.pending,
    );
    await expectLater(
      controller.submit('new answer'),
      throwsA(isA<SentencePracticeStateException>()),
    );
    await expectLater(
      controller.submit(''),
      throwsA(isA<SentencePracticeStateException>()),
    );
    await expectLater(
      controller.complete(),
      throwsA(isA<SentencePracticeStateException>()),
    );
  });

  test(
    'completed item rejects completion while a later attempt is pending',
    () async {
      final controller = _controller(
        repository: repository,
        generator: generator,
        evaluator: evaluator,
      );
      await controller.load(session.session.id);
      await controller.submit('first');
      await repository.createAttempt(
        itemId: session.items.single.id,
        answerText: 'pending retry',
        inputMode: SentencePracticeInputMode.text,
      );
      await controller.load(session.session.id);

      await expectLater(
        controller.complete(),
        throwsA(isA<SentencePracticeStateException>()),
      );
    },
  );

  test('reference viewed belongs only to the immediate next attempt', () async {
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(session.session.id);
    await controller.submit('first');

    controller.markReferenceViewed();
    expect(controller.state.referenceViewedForNextAttempt, isTrue);
    await controller.retryAnswer();
    expect(controller.state.referenceViewedForNextAttempt, isTrue);
    await controller.submit('second');

    var persisted = await repository.loadSession(session.session.id);
    expect(persisted!.attempts.last.referenceViewedBeforeAttempt, isTrue);
    expect(controller.state.referenceViewedForNextAttempt, isFalse);

    await controller.retryAnswer();
    await controller.submit('third');
    persisted = await repository.loadSession(session.session.id);
    expect(persisted!.attempts.last.referenceViewedBeforeAttempt, isFalse);
  });

  test(
    'reference viewed state survives navigation and stays scoped to its item',
    () async {
      final twoItemSession = await _createSession(repository, count: 2);
      final controller = _controller(
        repository: repository,
        generator: generator,
        evaluator: evaluator,
      );
      await controller.load(twoItemSession.session.id);
      await controller.submit('first');

      controller.markReferenceViewed();
      await controller.selectQuestionAt(1);
      expect(controller.state.referenceViewedForNextAttempt, isFalse);

      await controller.selectQuestionAt(0);
      expect(controller.state.referenceViewedForNextAttempt, isTrue);

      await controller.retryAnswer();
      await controller.submit('second');

      final persisted = await repository.loadSession(twoItemSession.session.id);
      final firstItemAttempt = persisted!.attempts
          .where((attempt) => attempt.itemId == twoItemSession.items.first.id)
          .last;
      expect(firstItemAttempt.referenceViewedBeforeAttempt, isTrue);
    },
  );

  test('next advances after grading and appends after the last item', () async {
    final twoItemSession = await _createSession(repository, count: 2);
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(twoItemSession.session.id);

    await expectLater(
      controller.next(),
      throwsA(isA<SentencePracticeStateException>()),
    );

    await controller.submit('first answer');
    await controller.next();
    expect(controller.state.currentItemId, twoItemSession.items.last.id);
    expect(controller.state.draftText, isEmpty);

    await expectLater(
      controller.next(),
      throwsA(isA<SentencePracticeStateException>()),
    );
    await controller.submit('second answer');
    await controller.next();
    final persisted = (await repository.loadSession(
      twoItemSession.session.id,
    ))!;
    expect(persisted.session.questionCount, 3);
    expect(persisted.items.map((item) => item.sortIndex), [0, 1, 2]);
    expect(
      persisted.items.last.prompt.targetExpression,
      'replacement expression 11',
    );
    expect(persisted.attempts.map((attempt) => attempt.answerText), [
      'first answer',
      'second answer',
    ]);
    expect(controller.state.currentItemId, persisted.items.last.id);
    expect(
      llm.questionMessages.single.last.content,
      contains('recentQuestions'),
    );
    expect(llm.questionMessages.single.last.content, contains('would rather'));
    await controller.load(twoItemSession.session.id);
    expect(controller.state.currentItemId, persisted.items.last.id);
    await controller.submit('third answer');
    await controller.next();
    expect(controller.state.snapshot!.session.questionCount, 4);
  });

  test('selects arbitrary and earlier items by index or ID without duplicating state', () async {
    final threeItemSession = await _createSession(repository, count: 3);
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(threeItemSession.session.id);

    await controller.submit('first answer');
    expect(
      controller.state.currentItem!.status,
      SentencePracticeItemStatus.completed,
    );

    await controller.selectQuestionAt(2);
    expect(controller.state.currentItemId, threeItemSession.items[2].id);
    expect(controller.state.snapshot!.items, hasLength(3));

    controller.updateDraft('draft on question three');
    await controller.selectQuestion(threeItemSession.items.first.id);

    expect(controller.state.currentItemId, threeItemSession.items.first.id);
    expect(
      controller.state.currentItem!.status,
      SentencePracticeItemStatus.completed,
    );
    expect(controller.state.draftText, isEmpty);
    expect(controller.state.snapshot!.items, hasLength(3));
  });

  test(
    'replace question clears draft and is rejected after an attempt',
    () async {
      final controller = _controller(
        repository: repository,
        generator: generator,
        evaluator: evaluator,
      );
      await controller.load(session.session.id);
      final originalPrompt = controller.state.currentItem!.prompt;
      controller.updateDraft('draft to discard');

      await controller.replaceQuestion();

      expect(llm.questionCalls, 1);
      expect(controller.state.draftText, isEmpty);
      expect(controller.state.currentItem!.prompt, isNot(originalPrompt));

      await controller.submit('first answer');
      await expectLater(
        controller.replaceQuestion(),
        throwsA(isA<SentencePracticeStateException>()),
      );
    },
  );

  test('replace question resolves current-plan target words', () async {
    final planSession = await _createSession(
      repository,
      count: 1,
      topic: '',
      contentSource: SentencePracticeContentSource.currentPlan,
      sourcePlanId: 'plan.en',
    );
    const planCandidate = SentencePracticeCandidateWord(
      headword: 'plan candidate',
      gloss: '计划词',
      hasLearningActivity: true,
      isDue: true,
    );
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
      resolver: SentencePracticeContentResolver(
        const _ScriptedCandidateReader(
          planId: 'plan.en',
          planWords: [planCandidate],
        ),
      ),
    );
    llm.questionTargetExpression = 'plan candidate';
    await controller.load(planSession.session.id);

    await controller.replaceQuestion();

    final request = llm.questionMessages.single.last.content;
    expect(request, contains('"contentSource":"currentPlan"'));
    expect(request, contains('"sourcePlanId":"plan.en"'));
    expect(request, contains('"headword":"plan candidate"'));
    expect(request, contains('"gloss":"计划词"'));
  });

  test('replace question resolves language-library target words', () async {
    final librarySession = await _createSession(
      repository,
      count: 1,
      topic: '',
      contentSource: SentencePracticeContentSource.languageLibrary,
    );
    const libraryCandidate = SentencePracticeCandidateWord(
      headword: 'library candidate',
      gloss: '词库词',
    );
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
      resolver: SentencePracticeContentResolver(
        const _ScriptedCandidateReader(languageWords: [libraryCandidate]),
      ),
    );
    llm.questionTargetExpression = 'library candidate';
    await controller.load(librarySession.session.id);

    await controller.replaceQuestion();

    final request = llm.questionMessages.single.last.content;
    expect(request, contains('"contentSource":"languageLibrary"'));
    expect(request, contains('"headword":"library candidate"'));
    expect(request, contains('"gloss":"词库词"'));
  });

  test('busy guard prevents overlapping submissions', () async {
    llm.feedbackGate = Completer<void>();
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(session.session.id);

    final first = controller.submit('first answer');
    await llm.feedbackStarted.future;

    await expectLater(
      controller.submit('second answer'),
      throwsA(isA<SentencePracticeStateException>()),
    );
    expect(controller.state.busy, isTrue);

    llm.feedbackGate!.complete();
    await first;

    final persisted = await repository.loadSession(session.session.id);
    expect(persisted!.attempts, hasLength(1));
    expect(llm.feedbackCalls, 1);
    expect(controller.state.busy, isFalse);
  });

  test('missing session is reported without throwing from load', () async {
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
    );

    await controller.load('missing.session');

    expect(controller.state.snapshot, isNull);
    expect(controller.state.loading, isFalse);
    expect(controller.state.errorMessage, contains('不存在'));
  });

  test('repository failure prevents the model call', () async {
    final failingRepository = _FailingAttemptRepository(db);
    final controller = _controller(
      repository: failingRepository,
      generator: generator,
      evaluator: evaluator,
    );
    await controller.load(session.session.id);

    await expectLater(
      controller.submit('I was late.'),
      throwsA(isA<SentencePracticeStateException>()),
    );

    expect(llm.feedbackCalls, 0);
    expect(await db.select(db.sentencePracticeAttempts).get(), isEmpty);
    expect(controller.state.errorMessage, contains('保存作答失败'));
  });

  test('legacy practice llm binding waits for explicit confirmation', () async {
    final controller = _controller(
      repository: repository,
      generator: generator,
      evaluator: evaluator,
      captureLlmSnapshot: () async => _legacySnapshot(),
    );
    await controller.load(session.session.id);
    var confirmations = 0;
    controller.setLegacyLlmConfirmationHandler((snapshot) async {
      confirmations++;
      expect(snapshot.modelName, 'legacy-model');
      return false;
    });

    await controller.submit('I was late.');

    expect(confirmations, 1);
    expect(llm.feedbackCalls, 0);
    expect(controller.state.errorMessage, contains('确认当前文本模型'));
    expect(
      (await repository.loadSession(session.session.id))!.session.llmSnapshot,
      isNull,
    );
  });
}

SentencePracticeSessionController _controller({
  required SentencePracticeRepository repository,
  required SentencePracticeGenerator generator,
  required SentencePracticeEvaluator evaluator,
  SentencePracticeContentResolver? resolver,
  Future<CloudEngineSnapshot?> Function()? captureLlmSnapshot,
}) {
  return SentencePracticeSessionController(
    repository: repository,
    generator: generator,
    evaluator: evaluator,
    resolver:
        resolver ??
        SentencePracticeContentResolver(const _EmptyCandidateReader()),
    space: SpaceId.guest(),
    captureLlmSnapshot: captureLlmSnapshot,
  );
}

Future<SentencePracticeSessionSnapshot> _createSession(
  SentencePracticeRepository repository, {
  required int count,
  String topic = '旅行',
  SentencePracticeContentSource contentSource =
      SentencePracticeContentSource.topic,
  String? sourcePlanId,
}) {
  return repository.createSession(
    config: SentencePracticeConfig(
      languageCode: 'en',
      languageName: 'English',
      exerciseMode: SentencePracticeExerciseMode.sentence,
      topic: topic,
      difficulty: SentencePracticeDifficulty.b1,
      questionCount: count,
    ),
    contentSource: contentSource,
    sourcePlanId: sourcePlanId,
    prompts: [for (var index = 0; index < count; index++) _prompt(index + 1)],
  );
}

SentencePracticeQuestionPrompt _prompt(int index) {
  return SentencePracticeQuestionPrompt.sentence(
    targetExpression: index == 1 ? 'be supposed to' : 'would rather',
    targetExpressionGloss: index == 1 ? '本应该' : '宁愿',
    situation: '情境 $index',
    instruction: '请用该表达写一句英文。',
    suggestedSentenceCount: 1,
  );
}

class _EmptyCandidateReader implements SentencePracticeCandidateReader {
  const _EmptyCandidateReader();

  @override
  Future<List<SentencePracticeCandidateWord>> readLanguageWords(
    String languageCode,
  ) async => const [];

  @override
  Future<String?> readPlanId(String languageCode) async => null;

  @override
  Future<List<SentencePracticeCandidateWord>> readPlanWords(
    String languageCode,
  ) async => const [];
}

class _ScriptedCandidateReader implements SentencePracticeCandidateReader {
  const _ScriptedCandidateReader({
    this.planId,
    this.planWords = const [],
    this.languageWords = const [],
  });

  final String? planId;
  final List<SentencePracticeCandidateWord> planWords;
  final List<SentencePracticeCandidateWord> languageWords;

  @override
  Future<List<SentencePracticeCandidateWord>> readLanguageWords(
    String languageCode,
  ) async => languageWords;

  @override
  Future<String?> readPlanId(String languageCode) async => planId;

  @override
  Future<List<SentencePracticeCandidateWord>> readPlanWords(
    String languageCode,
  ) async => planWords;
}

class _FailingAttemptRepository extends SentencePracticeRepository {
  _FailingAttemptRepository(super.database);

  @override
  Future<SentencePracticeAttempt> createAttempt({
    required String itemId,
    required String answerText,
    required SentencePracticeInputMode inputMode,
    bool referenceViewedBeforeAttempt = false,
  }) {
    throw const SentencePracticeStateException('仓储写入失败');
  }
}

class _ScriptedLlmClient implements StructuredLlmClient {
  bool failNextFeedback = false;
  Completer<void>? feedbackGate;
  Future<void> Function()? onBeforeFeedback;
  final Completer<void> feedbackStarted = Completer<void>();

  int feedbackCalls = 0;
  int questionCalls = 0;
  String questionTargetExpression = 'replacement expression 11';
  final List<List<LlmMessage>> questionMessages = [];

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    onCall?.call(StructuredLlmCallKind.primary);
    if (schema.name == 'sentence_practice_feedback') {
      feedbackCalls++;
      if (!feedbackStarted.isCompleted) {
        feedbackStarted.complete();
      }
      await onBeforeFeedback?.call();
      final gate = feedbackGate;
      if (gate != null) {
        await gate.future;
      }
      if (failNextFeedback) {
        failNextFeedback = false;
        throw const SentencePracticeEvaluationException();
      }
      return _result(_feedbackPayload());
    }
    if (schema.name == 'sentence_practice_questions') {
      questionCalls++;
      questionMessages.add(List<LlmMessage>.unmodifiable(messages));
      return _result(
        _questionPayload(
          index: questionCalls + 10,
          targetExpression: questionTargetExpression,
        ),
      );
    }
    throw StateError('Unexpected schema ${schema.name}.');
  }
}

StructuredLlmResult _result(Map<String, Object?> value) {
  return StructuredLlmResult(value: value, rawText: jsonEncode(value));
}

Map<String, Object?> _feedbackPayload() {
  return <String, Object?>{
    'taskFit': '切题。',
    'grammar': '语法正确。',
    'naturalness': '表达自然。',
    'referenceAnswer': 'I was supposed to arrive earlier.',
  };
}

Map<String, Object?> _questionPayload({
  required int index,
  String? targetExpression,
}) {
  return <String, Object?>{
    'questions': <Map<String, Object?>>[
      <String, Object?>{
        'type': 'sentence',
        'targetExpression': targetExpression ?? 'replacement expression $index',
        'targetExpressionGloss': '替换释义 $index',
        'situation': '替换情境 $index',
        'sourceText': null,
        'instruction': '请用替换表达写一句英文。',
        'suggestedSentenceCount': 2,
      },
    ],
  };
}
