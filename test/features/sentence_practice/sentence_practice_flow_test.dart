import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../support/harness.dart';
import '../../support/learning_reminder_fakes.dart';
import '../../support/local_ai_fakes.dart';

const LearningLanguage _english = LearningLanguage(code: 'en', name: '英语');
const String _firstTranscript = 'I would rather stay near the station.';
final DateTime _now = DateTime.utc(2026, 12, 8, 9);

void main() {
  testWidgets(
    'practice flow configures, answers, retries, ends and reopens history',
    (tester) async {
      useTallSurface(tester, size: const Size(1000, 4000));
      final root = Directory.systemTemp.createTempSync(
        'sentence-practice-flow-',
      );
      addTearDown(() {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      });

      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db
          .into(db.learningLanguages)
          .insert(
            LearningLanguagesCompanion.insert(
              code: _english.code,
              name: _english.name,
              createdAt: _now,
              updatedAt: _now,
            ),
          );

      final reminderGateway = FakeLearningReminderGateway();
      addTearDown(reminderGateway.close);
      final apiClient = _AlwaysFailingApiClient();
      final llm = _PracticeLlm();
      final transcriber = FakeSpeechTranscriber(result: _firstTranscript);
      final recorder = FakeVoiceRecorder();
      final secureStore = MemorySecureValueStore();
      await MimoKeyStore(secureStore).write(SpaceId.guest(), 'mimo-test-key');
      final voice = VoiceInputController(
        space: SpaceId.guest(),
        languageCode: _english.code,
        keyStore: MimoKeyStore(secureStore),
        recorder: recorder,
        transcriber: transcriber,
        minimumDuration: Duration.zero,
      );
      final fileStore = LocalAiFileStore(root);
      final probeDio = Dio(BaseOptions(baseUrl: 'https://offline.invalid'))
        ..httpClientAdapter = apiClient;
      addTearDown(() => probeDio.close(force: true));

      final beforeReminder = _reminderSnapshot(reminderGateway);
      await tester.pumpWidget(
        _fullAppWithFakeAi(
          db: db,
          llm: llm,
          transcriber: transcriber,
          recorder: recorder,
          voice: voice,
          reminderGateway: reminderGateway,
          secureStore: secureStore,
          fileStore: fileStore,
          probeDio: probeDio,
        ),
      );
      await tester.pumpAndSettle();

      await _openSentencePractice(tester);
      await _chooseTopic(tester, '旅行');
      await _chooseDifficulty(tester, 'B1');
      await _setQuestionCount(tester, 2);
      await _start(tester);

      await _answerByVoice(tester, _firstTranscript);
      await tester.ensureVisible(find.text('再次作答'));
      await tester.tap(find.text('再次作答'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('sentence-practice-text-mode')),
      );
      await tester.tap(find.byKey(const Key('sentence-practice-text-mode')));
      await tester.pumpAndSettle();
      await _submitAnswer(
        tester,
        'I would rather stay somewhere near the station.',
      );

      await tester.ensureVisible(find.text('下一题'));
      await tester.tap(find.text('下一题'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('跳过'));
      await tester.tap(find.text('跳过'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('结束练习'));
      await tester.tap(find.text('结束练习'));
      await tester.pumpAndSettle();
      expect(find.text('练习已结束'), findsOneWidget);

      GoRouter.of(tester.element(find.text('练习已结束'))).go('/home');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('sentence-practice-history')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('sentence-practice-history')));
      await tester.pumpAndSettle();
      expect(find.text('练习历史'), findsOneWidget);
      expect(find.text('已结束的旅行练习'), findsOneWidget);
      await tester.tap(find.text('已结束的旅行练习'));
      await tester.pumpAndSettle();

      expect(find.text('练习汇总'), findsOneWidget);
      expect(find.text('已作答'), findsWidgets);
      expect(find.text('已跳过'), findsWidgets);
      expect(find.textContaining('100 分'), findsNothing);
      expect(llm.questionCalls, 1);
      expect(llm.feedbackCalls, 2);
      expect(transcriber.calls, 1);
      expect(apiClient.requestCount, 0);
      expect(await db.select(db.dailyItems).get(), isEmpty);
      expect(_reminderSnapshot(reminderGateway), beforeReminder);
      expect(_recordingFiles(root), isEmpty);
    },
  );
}

Widget _fullAppWithFakeAi({
  required AppDatabase db,
  required _PracticeLlm llm,
  required FakeSpeechTranscriber transcriber,
  required FakeVoiceRecorder recorder,
  required VoiceInputController voice,
  required FakeLearningReminderGateway reminderGateway,
  required MemorySecureValueStore secureStore,
  required LocalAiFileStore fileStore,
  required Dio probeDio,
}) {
  return ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      learningBootstrapProvider.overrideWith((ref) async {}),
      localAiBootstrapProvider.overrideWith((ref) async {
        return const LocalRecoveryReport(
          interruptedMessages: 0,
          missingAudioSegments: 0,
          removedOrphanFiles: 0,
        );
      }),
      learningHomeProvider.overrideWithValue(
        const AsyncData<LearningHomeData?>(null),
      ),
      learningHomeReadyProvider.overrideWith((ref) async => null),
      learningCatalogLanguagesProvider.overrideWith(
        (ref) => Stream<List<LearningLanguage>>.value(const [_english]),
      ),
      learningCurrentPlanProvider.overrideWith(
        (ref) => Stream<LearningPlan?>.value(null),
      ),
      learningSetupStatusProvider.overrideWithValue(
        const AsyncData(
          LearningSetupStatus(
            hasLanguage: true,
            hasContent: false,
            hasPlan: false,
          ),
        ),
      ),
      learningReminderGatewayProvider.overrideWithValue(reminderGateway),
      learningReminderIntegrationEnabledProvider.overrideWithValue(false),
      secureValueStoreProvider.overrideWithValue(secureStore),
      localAiFileStoreProvider.overrideWithValue(fileStore),
      structuredLlmClientProvider.overrideWithValue(llm),
      llmTextReadinessProvider(SpaceId.guest())
          .overrideWith((ref) async => LlmTextReadiness.ready),
      mimoAsrClientProvider.overrideWithValue(transcriber),
      voiceRecorderProvider.overrideWithValue(recorder),
      voiceInputControllerProvider((
        space: SpaceId.guest(),
        languageCode: _english.code,
      )).overrideWith((ref) => voice),
      llmDioProvider.overrideWithValue(probeDio),
      mimoDioProvider.overrideWithValue(probeDio),
    ],
    child: const FirstSentenceApp(),
  );
}

Future<void> _openSentencePractice(WidgetTester tester) async {
  final start = find.byKey(const Key('sentence-practice-start'));
  await tester.ensureVisible(start);
  await tester.tap(start);
  await tester.pumpAndSettle();
  expect(find.text('这次练哪一种'), findsOneWidget);
}

Future<void> _chooseTopic(WidgetTester tester, String topic) async {
  final chip = find.widgetWithText(ActionChip, topic);
  await tester.ensureVisible(chip);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

Future<void> _chooseDifficulty(WidgetTester tester, String difficulty) async {
  final chip = find.widgetWithText(ChoiceChip, difficulty);
  await tester.ensureVisible(chip);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

Future<void> _setQuestionCount(WidgetTester tester, int count) async {
  final chip = find.widgetWithText(ChoiceChip, '$count');
  await tester.ensureVisible(chip);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

Future<void> _start(WidgetTester tester) async {
  final start = find.byKey(const Key('sentence-practice-start'));
  await tester.ensureVisible(start);
  await tester.tap(start);
  await tester.pumpAndSettle();
  expect(find.text('第 1 / 2 题'), findsOneWidget);
}

Future<void> _answerByVoice(WidgetTester tester, String transcript) async {
  final voiceMode = find.byKey(const Key('sentence-practice-voice-mode'));
  await tester.ensureVisible(voiceMode);
  await tester.tap(voiceMode);
  await tester.pumpAndSettle();
  final record = find.byKey(const Key('sentence-practice-record-voice'));
  await tester.ensureVisible(record);
  await tester.tap(record);
  await tester.pump();
  expect(find.text('完成并转写'), findsOneWidget);
  await tester.tap(record);
  await tester.pumpAndSettle();

  final answer = tester.widget<TextField>(
    find.byKey(const Key('sentence-practice-answer')),
  );
  expect(answer.controller?.text, transcript);
  await _submitCurrentAnswer(tester);
}

Future<void> _submitAnswer(WidgetTester tester, String answer) async {
  final field = find.byKey(const Key('sentence-practice-answer'));
  await tester.ensureVisible(field);
  await tester.enterText(field, answer);
  await tester.pump();
  await _submitCurrentAnswer(tester);
}

Future<void> _submitCurrentAnswer(WidgetTester tester) async {
  final submit = find.text('提交评价');
  await tester.ensureVisible(submit);
  await tester.tap(submit);
  await tester.pumpAndSettle();
}

String _reminderSnapshot(FakeLearningReminderGateway gateway) {
  final cancelled = gateway.cancelledSlots.map((slot) => slot.name).toList()
    ..sort();
  final scheduled = gateway.scheduledSlots.map((slot) => slot.name).toList()
    ..sort();
  return [
    gateway.initializeCalls,
    gateway.refreshTimeZoneCalls,
    gateway.notificationPermissionRequests,
    gateway.batteryOptimizationSettingsOpened,
    gateway.readCapabilityCalls,
    gateway.scheduleCalls,
    gateway.cancelCalls,
    cancelled,
    scheduled,
  ].join('|');
}

List<String> _recordingFiles(Directory root) {
  if (!root.existsSync()) {
    return const [];
  }
  return root
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .map((file) => file.path)
      .toList();
}

final class _PracticeLlm implements StructuredLlmClient {
  int questionCalls = 0;
  int feedbackCalls = 0;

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
    if (schema.name == 'sentence_practice_questions') {
      questionCalls++;
      final value = <String, Object?>{
        'questions': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'sentence',
            'targetExpression': 'would rather',
            'targetExpressionGloss': '宁愿',
            'situation': '在车站附近选择住宿。',
            'sourceText': null,
            'instruction': '请用 would rather 写一句英语。',
            'suggestedSentenceCount': 1,
          },
          <String, Object?>{
            'type': 'sentence',
            'targetExpression': 'near the station',
            'targetExpressionGloss': '在车站附近',
            'situation': '说明住宿位置。',
            'sourceText': null,
            'instruction': '请用 near the station 写一句英语。',
            'suggestedSentenceCount': 1,
          },
        ],
      };
      return StructuredLlmResult(value: value, rawText: jsonEncode(value));
    }
    if (schema.name == 'sentence_practice_feedback') {
      feedbackCalls++;
      final value = <String, Object?>{
        'taskFit': '切题。',
        'grammar': '语法正确。',
        'naturalness': '表达自然。',
        'referenceAnswer': _firstTranscript,
      };
      return StructuredLlmResult(value: value, rawText: jsonEncode(value));
    }
    throw StateError('Unexpected schema ${schema.name}.');
  }
}

final class _AlwaysFailingApiClient implements HttpClientAdapter {
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    throw StateError('Business API is unavailable in offline acceptance.');
  }

  @override
  void close({bool force = false}) {}
}
