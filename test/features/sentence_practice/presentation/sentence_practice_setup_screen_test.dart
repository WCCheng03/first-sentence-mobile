import 'dart:async';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_config_controller.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_providers.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/harness.dart';

const _english = LearningLanguage(code: 'en', name: '英语');
const _french = LearningLanguage(code: 'fr', name: '法语');
const _chinese = LearningLanguage(code: 'zh', name: '中文');

void main() {
  testWidgets(
    'setup removes the intro card and keeps all choices in one compact form',
    (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(_setupScreen());
      await tester.pumpAndSettle();

      expect(find.text('准备一次短练习'), findsNothing);
      final settingsCard = find.byKey(
        const Key('sentence-practice-settings-card'),
      );
      expect(settingsCard, findsOneWidget);
      for (final label in const ['这次练哪一种', '怎么练', '想练什么情境', '控制练习强度']) {
        expect(
          find.descendant(of: settingsCard, matching: find.text(label)),
          findsNothing,
        );
      }
      expect(find.text('题型'), findsOneWidget);
      expect(find.text('场景造题'), findsOneWidget);
      expect(find.text('练习语言 · 英语'), findsOneWidget);
      expect(find.text('管理学习语言'), findsNothing);
      expect(
        find.byKey(const Key('sentence-practice-bottom-actions')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('sentence-practice-start')), findsOneWidget);
    },
  );

  testWidgets('generation uses the plan language without a language selector', (
    tester,
  ) async {
    useTallSurface(tester);
    final starter = _RecordingStart();
    await tester.pumpWidget(
      _setupScreen(
        planLanguage: 'fr',
        installedLanguages: const [_english, _french],
        start: starter,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('练习语言 · 法语'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '法语'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, '英语'), findsNothing);
    await tester.tap(find.text('生成练习'));
    await tester.pumpAndSettle();
    expect(starter.lastConfig?.languageCode, 'fr');
  });

  testWidgets(
    'privacy notice discloses generation, evaluation, ASR and audio retention',
    (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(_setupScreen());
      await tester.pumpAndSettle();

      expect(find.textContaining('题材、难度、语言'), findsOneWidget);
      expect(find.textContaining('评价会把题目和答案发送'), findsOneWidget);
      expect(find.textContaining('当前选择的语音识别服务'), findsOneWidget);
      expect(find.textContaining('原录音不会被保存'), findsOneWidget);
    },
  );

  testWidgets('Chinese disables translation and mixed', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _setupScreen(
        planLanguage: 'zh',
        installedLanguages: const [_english, _chinese],
      ),
    );
    await tester.pumpAndSettle();

    final translation = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '中译'),
    );
    final mixed = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '混合'),
    );
    expect(translation.onSelected, isNull);
    expect(mixed.onSelected, isNull);
    expect(find.textContaining('中文目标语言'), findsOneWidget);
  });

  testWidgets('missing model opens AI settings', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _setupScreen(readiness: LlmTextReadiness.missingProfile),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('配置文本模型'));
    await tester.tap(find.text('配置文本模型'));
    await tester.pumpAndSettle();

    expect(find.text('/local-ai/settings'), findsOneWidget);
  });

  testWidgets('topic suggestion stays editable and start opens session', (
    tester,
  ) async {
    useTallSurface(tester);
    final starter = _RecordingStart();
    await tester.pumpWidget(_setupScreen(start: starter));
    await tester.pumpAndSettle();

    await tester.tap(find.text('旅行'));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('sentence-practice-topic')),
      '旅行住宿',
    );
    await tester.ensureVisible(find.text('生成练习'));
    await tester.tap(find.text('生成练习'));
    await tester.pumpAndSettle();

    expect(starter.lastConfig?.topic, '旅行住宿');
    expect(
      find.textContaining('/learning/sentence-practice/session?sessionId='),
      findsOneWidget,
    );
  });

  testWidgets('missing plan language opens installed-language management', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _setupScreen(planLanguage: 'fr', installedLanguages: const [_english]),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '生成练习'))
          .onPressed,
      isNull,
    );
    await tester.ensureVisible(find.text('管理学习语言'));
    await tester.tap(find.text('管理学习语言'));
    await tester.pumpAndSettle();

    expect(find.text('/learning/data/languages'), findsOneWidget);
  });

  testWidgets(
    'acknowledged privacy notice is hidden and does not block start',
    (tester) async {
      useTallSurface(tester);
      final persistence = _FakePersistence();
      await tester.pumpWidget(_setupScreen(persistence: persistence));
      await tester.pumpAndSettle();

      final startButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '生成练习'),
      );
      expect(startButton.onPressed, isNotNull);
      await tester.ensureVisible(find.text('我知道了'));
      await tester.tap(find.text('我知道了'));
      await tester.pumpAndSettle();

      expect(find.textContaining('发送给'), findsNothing);
      expect(persistence.acknowledgements, 1);
    },
  );

  testWidgets('privacy already acknowledged on device never appears', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _setupScreen(persistence: _FakePersistence(privacyAcknowledged: true)),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('发送给'), findsNothing);
  });

  testWidgets('generation button is disabled during duplicate submission', (
    tester,
  ) async {
    useTallSurface(tester);
    final gate = Completer<SentencePracticeSessionSnapshot>();
    final starter = _RecordingStart(gate: gate);
    await tester.pumpWidget(_setupScreen(start: starter));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('生成练习'));
    await tester.tap(find.text('生成练习'));
    await tester.pump();

    expect(starter.calls, 1);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '生成练习'),
    );
    expect(button.onPressed, isNull);

    gate.complete(_snapshot(starter.lastConfig!, id: 'session.busy'));
    await tester.pumpAndSettle();
  });

  testWidgets('cancel is exposed during generation and prevents navigation', (
    tester,
  ) async {
    useTallSurface(tester);
    final gate = Completer<SentencePracticeSessionSnapshot>();
    final starter = _RecordingStart(gate: gate);
    await tester.pumpWidget(_setupScreen(start: starter));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('生成练习'));
    await tester.tap(find.text('生成练习'));
    await tester.pump();

    expect(find.byKey(const Key('sentence-practice-cancel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sentence-practice-cancel')));
    await tester.pumpAndSettle();

    expect(starter.lastCancelToken, isNotNull);
    expect(starter.lastCancelToken!.isCancelled, isTrue);
    expect(
      find.textContaining('/learning/sentence-practice/session'),
      findsNothing,
    );
    expect(find.text('生成练习'), findsOneWidget);
  });

  testWidgets('leaving setup cancels generation and opens no session', (
    tester,
  ) async {
    useTallSurface(tester);
    final gate = Completer<SentencePracticeSessionSnapshot>();
    final starter = _RecordingStart(gate: gate);
    final controller = SentencePracticeConfigController(
      installedLanguages: const [_english, _french],
      planLanguageCode: 'en',
      persistence: _FakePersistence(privacyAcknowledged: true),
      startSession: starter.call,
    );

    await pumpPushed(
      tester,
      const SentencePracticeSetupScreen(),
      overrides: [
        learningCatalogLanguagesProvider.overrideWith(
          (ref) =>
              Stream<List<LearningLanguage>>.value(const [_english, _french]),
        ),
        learningCurrentPlanProvider.overrideWith(
          (ref) => Stream<LearningPlan?>.value(_planFor('en')),
        ),
        llmTextReadinessProvider(SpaceId.guest())
            .overrideWith((ref) async => LlmTextReadiness.ready),
        sentencePracticeConfigControllerProvider.overrideWith(
          (ref) => controller,
        ),
      ],
    );

    await tester.ensureVisible(find.text('生成练习'));
    await tester.tap(find.text('生成练习'));
    await tester.pump();
    expect(starter.lastCancelToken, isNotNull);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(starter.lastCancelToken!.isCancelled, isTrue);
    expect(
      find.textContaining('/learning/sentence-practice/session'),
      findsNothing,
    );
  });

  testWidgets(
    'production provider reconciles dependency updates without sticking on loading',
    (tester) async {
      useTallSurface(tester);
      final languageUpdates = StreamController<List<LearningLanguage>>();
      final planUpdates = StreamController<LearningPlan?>();
      addTearDown(languageUpdates.close);
      addTearDown(planUpdates.close);

      Stream<List<LearningLanguage>> languages() async* {
        yield const [_english, _french];
        yield* languageUpdates.stream;
      }

      Stream<LearningPlan?> plan() async* {
        yield _planFor('fr');
        yield* planUpdates.stream;
      }

      await tester.pumpWidget(
        _productionSetupScreen(languages: languages(), plan: plan()),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('sentence-practice-topic')),
        '旅行住宿',
      );

      planUpdates.add(_planFor('zh'));
      await tester.pumpAndSettle();
      expect(find.text('正在读取练习配置…'), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('sentence-practice-topic')))
            .controller
            ?.text,
        '旅行住宿',
      );

      languageUpdates.add(const [_english, _chinese]);
      await tester.pumpAndSettle();

      expect(find.text('正在读取练习配置…'), findsNothing);
      expect(find.text('练习语言 · 中文'), findsOneWidget);
      expect(find.textContaining('中文目标语言'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('sentence-practice-topic')))
            .controller
            ?.text,
        '旅行住宿',
      );
    },
  );

  testWidgets('plan read failure shows retry and prevents generation', (
    tester,
  ) async {
    useTallSurface(tester);
    final starter = _RecordingStart();
    await tester.pumpWidget(
      _productionSetupScreen(
        languages: Stream<List<LearningLanguage>>.value(const [
          _english,
          _french,
        ]),
        plan: Stream<LearningPlan?>.error(StateError('plan unavailable')),
        start: starter,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('无法读取当前学习计划'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('生成练习'), findsNothing);
    expect(starter.calls, 0);
  });
}

Widget _setupScreen({
  String? planLanguage = 'en',
  List<LearningLanguage> installedLanguages = const [_english, _french],
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  _FakePersistence? persistence,
  _RecordingStart? start,
}) {
  final controller = SentencePracticeConfigController(
    installedLanguages: installedLanguages,
    planLanguageCode: planLanguage,
    persistence: persistence ?? _FakePersistence(),
    startSession: (start ?? _RecordingStart()).call,
  );
  final router = _testRouter();

  return ProviderScope(
    overrides: [
      learningCatalogLanguagesProvider.overrideWith(
        (ref) => Stream<List<LearningLanguage>>.value(installedLanguages),
      ),
      learningCurrentPlanProvider.overrideWith(
        (ref) => Stream<LearningPlan?>.value(
          planLanguage == null ? null : _planFor(planLanguage),
        ),
      ),
      llmTextReadinessProvider(SpaceId.guest())
          .overrideWith((ref) async => readiness),
      sentencePracticeConfigControllerProvider.overrideWith(
        (ref) => controller,
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

Widget _productionSetupScreen({
  required Stream<List<LearningLanguage>> languages,
  required Stream<LearningPlan?> plan,
  _FakePersistence? persistence,
  _RecordingStart? start,
}) {
  final router = _testRouter();
  return ProviderScope(
    overrides: [
      learningCatalogLanguagesProvider.overrideWith((ref) => languages),
      learningCurrentPlanProvider.overrideWith((ref) => plan),
      sentencePracticeConfigPersistenceProvider.overrideWithValue(
        persistence ?? _FakePersistence(privacyAcknowledged: true),
      ),
      sentencePracticeStartCallbackProvider.overrideWithValue(
        (start ?? _RecordingStart()).call,
      ),
      llmTextReadinessProvider(SpaceId.guest())
          .overrideWith((ref) async => LlmTextReadiness.ready),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

GoRouter _testRouter() {
  final router = GoRouter(
    initialLocation: SentencePracticeSetupScreen.route,
    routes: [
      GoRoute(
        path: SentencePracticeSetupScreen.route,
        builder: (_, __) => const SentencePracticeSetupScreen(),
      ),
      GoRoute(
        path: LlmProviderSettingsScreen.route,
        builder: (_, __) => const Scaffold(
          body: Center(child: Text(LlmProviderSettingsScreen.route)),
        ),
      ),
      GoRoute(
        path: '/learning/data/languages',
        builder: (_, __) => const Scaffold(
          body: Center(child: Text('/learning/data/languages')),
        ),
      ),
      GoRoute(
        path: '/learning/sentence-practice/session',
        builder: (_, state) =>
            Scaffold(body: Center(child: Text(state.uri.toString()))),
      ),
    ],
  );
  addTearDown(router.dispose);
  return router;
}

LearningPlan _planFor(String languageCode) {
  return LearningPlan(
    id: 'plan.current',
    languageCode: languageCode,
    dailyNewCount: 10,
    createdAt: DateTime.utc(2026, 12, 1),
    updatedAt: DateTime.utc(2026, 12, 7),
  );
}

class _FakePersistence implements SentencePracticeConfigPersistence {
  _FakePersistence({this.privacyAcknowledged = false});

  final bool privacyAcknowledged;
  int acknowledgements = 0;

  @override
  Future<void> acknowledgePrivacyNotice() async {
    acknowledgements++;
  }

  @override
  Future<bool> hasAcknowledgedPrivacyNotice() async => privacyAcknowledged;

  @override
  Future<SentencePracticeSettings> readSettings() async =>
      SentencePracticeSettings.defaults;
}

class _RecordingStart {
  _RecordingStart({this.gate});

  final Completer<SentencePracticeSessionSnapshot>? gate;
  SentencePracticeConfig? lastConfig;
  CancelToken? lastCancelToken;
  int calls = 0;

  Future<SentencePracticeSessionSnapshot> call({
    required SentencePracticeConfig config,
    CancelToken? cancelToken,
  }) async {
    calls++;
    lastConfig = config;
    lastCancelToken = cancelToken;
    final pending = gate;
    if (pending != null) {
      cancelToken?.whenCancel.then((_) {
        if (!pending.isCompleted) {
          pending.completeError(StateError('generation cancelled'));
        }
      });
      return pending.future;
    }
    return _snapshot(config, id: 'session.new');
  }
}

SentencePracticeSessionSnapshot _snapshot(
  SentencePracticeConfig config, {
  required String id,
}) {
  final now = DateTime.utc(2026, 12, 7, 9);
  return SentencePracticeSessionSnapshot(
    session: SentencePracticeSession(
      id: id,
      languageCode: config.languageCode,
      languageName: config.languageName,
      exerciseMode: config.exerciseMode,
      difficulty: config.difficulty,
      topic: config.topic,
      contentSource: SentencePracticeContentSource.topic,
      sourcePlanId: null,
      questionCount: config.questionCount,
      status: SentencePracticeSessionStatus.inProgress,
      createdAt: now,
      updatedAt: now,
    ),
    items: const [],
    attempts: const [],
  );
}
