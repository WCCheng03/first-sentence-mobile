import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/local_message_bubble.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_providers.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_session_controller.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_evaluator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_generator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_content_resolver.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/harness.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  testWidgets('renders target gloss and three feedback sections', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);

    expect(find.text('be supposed to'), findsOneWidget);
    expect(find.text('本应该'), findsOneWidget);
    expect(find.text('切题'), findsOneWidget);
    expect(find.text('语法'), findsOneWidget);
    expect(find.text('自然度'), findsOneWidget);
    expect(find.text('查看参考表达'), findsOneWidget);
    expect(find.textContaining('分'), findsNothing);
    expect(find.byType(LocalMessageBubble), findsNothing);
  });

  testWidgets(
    'viewing reference is collapsed by default and marks the attempt',
    (tester) async {
      useTallSurface(tester);
      final harness = await _PracticeHarness.create();
      await harness.gradeCurrentAnswer();

      await _pumpPractice(tester, harness);
      expect(find.text('I was supposed to arrive earlier.'), findsNothing);
      expect(harness.controller.state.referenceViewedForNextAttempt, isFalse);

      await tester.tap(find.text('查看参考表达'));
      await tester.pumpAndSettle();

      expect(find.text('I was supposed to arrive earlier.'), findsOneWidget);
      expect(harness.controller.state.referenceViewedForNextAttempt, isTrue);
    },
  );

  testWidgets('voice transcript is editable and submits as voice', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(
      transcript: 'I was supposed to arrive earlier.',
    );
    await _pumpPractice(tester, harness);

    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pump();
    await harness.voice.startRecording();
    await harness.voice.finishRecording(delivery: VoiceInputDelivery.text);
    await tester.pumpAndSettle();

    expect(find.text('I was supposed to arrive earlier.'), findsOneWidget);
    expect(harness.voice.state.result!.audioBytes, isNull);
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'I was supposed to arrive earlier!',
    );
    await tester.tap(find.text('提交评价'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.inputMode, SentencePracticeInputMode.voice);
    expect(
      harness.controller.state.latestAttempt!.inputMode,
      SentencePracticeInputMode.voice,
    );
  });

  testWidgets('non-English/Chinese target shows best-effort ASR notice', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(languageCode: 'fr');

    await _pumpPractice(tester, harness);

    expect(find.textContaining('识别准确率可能有限'), findsOneWidget);
  });

  testWidgets('missing MiMo key disables recording but leaves text available', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(hasVoiceKey: false);

    await _pumpPractice(tester, harness);
    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pumpAndSettle();

    final record = tester.widget<OutlinedButton>(
      find.byKey(const Key('sentence-practice-record-voice')),
    );
    final answer = tester.widget<TextField>(
      find.byKey(const Key('sentence-practice-answer')),
    );
    expect(record.onPressed, isNull);
    expect(answer.enabled, isTrue);
    expect(find.textContaining('仍可文字作答'), findsOneWidget);
  });

  testWidgets('next stays gated until graded or skipped', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(questionCount: 2);

    await _pumpPractice(tester, harness);
    var next = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '下一题'),
    );
    expect(next.onPressed, isNull);

    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();

    next = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '下一题'),
    );
    expect(next.onPressed, isNotNull);
    expect(
      harness.controller.state.currentItem!.status,
      SentencePracticeItemStatus.skipped,
    );

    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    expect(find.text('would rather'), findsOneWidget);
  });

  testWidgets('non-empty draft warns before leaving', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await pumpPushed(
      tester,
      SentencePracticeScreen(sessionId: harness.sessionId),
      overrides: harness.overrides,
    );
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'draft',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('草稿不会保留'), findsOneWidget);
  });

  testWidgets('retry answer clears the editable draft', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('再次作答'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.draftText, isEmpty);
    final field = tester.widget<TextField>(
      find.byKey(const Key('sentence-practice-answer')),
    );
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('replace question renders the replacement prompt', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('换题'));
    await tester.pumpAndSettle();

    expect(find.text('replacement expression 11'), findsOneWidget);
    expect(harness.llm.questionCalls, 1);
  });

  testWidgets('complete ends a fully graded session', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('结束练习'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.isCompleted, isTrue);
    expect(find.text('练习已结束'), findsOneWidget);
  });
}

Future<void> _pumpPractice(
  WidgetTester tester,
  _PracticeHarness harness,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: harness.overrides,
      child: MaterialApp(
        theme: buildAppTheme(),
        home: SentencePracticeScreen(sessionId: harness.sessionId),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _PracticeHarness {
  _PracticeHarness({
    required this.db,
    required this.controller,
    required this.voice,
    required this.llm,
  });

  final AppDatabase db;
  final SentencePracticeSessionController controller;
  final VoiceInputController voice;
  final _ScriptedPracticeLlm llm;

  String get sessionId => controller.state.snapshot!.session.id;

  List<Override> get overrides => <Override>[
    sentencePracticeSessionControllerProvider(sessionId)
        .overrideWith((ref) => controller),
    voiceInputControllerProvider((
      space: SpaceId.guest(),
      languageCode: controller.state.snapshot!.session.languageCode,
    )).overrideWith((ref) => voice),
    mimoVoiceKeyControllerProvider(SpaceId.guest()).overrideWith((ref) {
      return VoiceKeyController(
        hasKey: () async => voice.state.result != null || llm.voiceKeyAvailable,
        readKey: () async => llm.voiceKeyAvailable ? 'voice-key' : null,
        writeKey: (_) async {},
        clearKey: () async {},
      );
    }),
  ];

  Future<void> gradeCurrentAnswer() async {
    await controller.submit('I was supposed to arrive earlier.');
  }

  static Future<_PracticeHarness> create({
    int questionCount = 1,
    String languageCode = 'en',
    bool hasVoiceKey = true,
    String transcript = 'Hello from voice',
  }) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final llm = _ScriptedPracticeLlm(voiceKeyAvailable: hasVoiceKey);
    final repository = SentencePracticeRepository(db);
    final snapshot = await repository.createSession(
      config: SentencePracticeConfig(
        languageCode: languageCode,
        languageName: languageCode == 'fr' ? 'French' : 'English',
        exerciseMode: SentencePracticeExerciseMode.sentence,
        topic: '旅行',
        difficulty: SentencePracticeDifficulty.b1,
        questionCount: questionCount,
      ),
      contentSource: SentencePracticeContentSource.topic,
      sourcePlanId: null,
      prompts: [
        for (var index = 0; index < questionCount; index++) _prompt(index + 1),
      ],
    );
    final controller = SentencePracticeSessionController(
      repository: repository,
      generator: SentencePracticeGenerator(llm: llm),
      evaluator: SentencePracticeEvaluator(llm: llm),
      resolver: SentencePracticeContentResolver(const _EmptyCandidateReader()),
      space: SpaceId.guest(),
    );
    await controller.load(snapshot.session.id);

    final secureValues = MemorySecureValueStore();
    if (hasVoiceKey) {
      await secureValues.write(
        MimoKeyStore.storageKey(SpaceId.guest()),
        'voice-key',
      );
    }
    final voice = VoiceInputController(
      space: SpaceId.guest(),
      languageCode: languageCode,
      keyStore: MimoKeyStore(secureValues),
      recorder: FakeVoiceRecorder(),
      transcriber: FakeSpeechTranscriber(result: transcript),
      minimumDuration: Duration.zero,
    );
    addTearDown(() async {
      await db.close();
    });
    return _PracticeHarness(
      db: db,
      controller: controller,
      voice: voice,
      llm: llm,
    );
  }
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

class _ScriptedPracticeLlm implements StructuredLlmClient {
  _ScriptedPracticeLlm({required this.voiceKeyAvailable});

  final bool voiceKeyAvailable;
  int questionCalls = 0;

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
      final value = <String, Object?>{
        'taskFit': '切题。',
        'grammar': '语法正确。',
        'naturalness': '表达自然。',
        'referenceAnswer': 'I was supposed to arrive earlier.',
      };
      return StructuredLlmResult(value: value, rawText: jsonEncode(value));
    }
    if (schema.name == 'sentence_practice_questions') {
      questionCalls++;
      final value = <String, Object?>{
        'questions': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'sentence',
            'targetExpression': 'replacement expression 11',
            'targetExpressionGloss': '替换释义',
            'situation': '替换情境',
            'sourceText': null,
            'instruction': '请用替换表达写一句英文。',
            'suggestedSentenceCount': 1,
          },
        ],
      };
      return StructuredLlmResult(value: value, rawText: jsonEncode(value));
    }
    throw StateError('Unexpected schema ${schema.name}.');
  }
}
