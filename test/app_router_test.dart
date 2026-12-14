import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:first_sentence_mobile/app_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/diagnostics/performance_tracker.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/conversation_role_editor_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/fish_voice_library_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/voice_library_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/voice_profile_editor_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_home_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/config_transfer_export_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/config_transfer_import_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_data_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_language_management_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_plan_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_session_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/resource_material_import_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_word_detail_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_providers.dart';
import 'package:first_sentence_mobile/features/home/presentation/feature_guide_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_history_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_setup_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_summary_screen.dart';

import 'support/harness.dart';
import 'support/learning_reminder_fakes.dart';
import 'support/local_ai_fakes.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);
const String _planId = 'plan.local';
const String _packId = 'pack.local';
const String _wordId = 'word.study';

LearningPack _pack() {
  return const LearningPack(
    id: _packId,
    version: 1,
    title: '本地英语',
    language: LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
    words: [
      LearningWord(
        id: _wordId,
        headword: 'study',
        senseKey: 'learning',
        forms: [LearningForm(key: 'base', text: 'study')],
        definitions: ['学习'],
        questions: [
          LearningQuestion(
            id: 'question.study',
            wordId: _wordId,
            type: LearningQuestionType.choice,
            stem: 'Choose the meaning of study.',
            options: ['学习', '旅行'],
            answers: ['学习'],
          ),
        ],
      ),
    ],
  );
}

LearningPlan _plan() {
  return LearningPlan(
    id: _planId,
    languageCode: 'en',
    materialIds: const ['pack.sample'],
    dailyNewCount: 10,
    createdAt: _now,
    updatedAt: _now,
  );
}

CanonicalWord _canonical() {
  final pack = _pack();
  return buildCanonicalWords([
    SourceWord(
      packId: pack.id,
      languageCode: pack.language.code,
      word: pack.words.single,
    ),
  ]).single;
}

LearningHomeData _homeData() {
  final plan = _plan();
  final word = _canonical();
  final card = LearningCard(
    cardId: 1,
    cardKey: cardKeyFor(plan.id, word.key),
    planId: plan.id,
    wordId: word.key,
    stability: 0,
    difficulty: 0,
    due: _now,
    elapsedDays: 0,
    scheduledDays: 0,
    reps: 0,
    lapses: 0,
    state: LearningCardState.newCard,
    createdAt: _now,
    updatedAt: _now,
  );
  final item = DailyItem(
    planId: plan.id,
    localDate: '2026-10-22',
    wordId: word.key,
    itemType: DailyItemType.newItem,
    status: DailyItemStatus.pending,
    createdAt: _now,
  );
  final material = ResourceMaterialSummary(
    id: 'pack.sample',
    title: _pack().title,
    languageCode: 'en',
    languageName: '英语',
    wordCount: 1,
    questionCount: 1,
    isBuiltin: true,
    contentHash: 'hash',
    createdAt: _now,
    updatedAt: _now,
  );
  return LearningHomeData(
    plan: plan,
    materials: [material],
    overview: const LearningOverview(
      totalCount: 1,
      learnedCount: 0,
      masteredCount: 0,
      dueCount: 0,
      completedDayCount: 0,
    ),
    today: StudyDay(
      planId: plan.id,
      localDate: '2026-10-22',
      newItems: [DailyStudyItemView(item: item, word: word, card: card)],
      reviewItems: const [],
    ),
  );
}

LearningWordDetailData _wordDetail() {
  return LearningWordDetailData(
    planId: _planId,
    word: _canonical(),
    card: null,
    history: const [],
  );
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late LocalAiHomeController localHome;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('app-router-test-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    final roles = ConversationRoleRepository(db);
    final voices = LocalVoiceRepository(db);
    final assets = VoiceAssetRepository(db, files);
    final sessions = LocalSessionRepository(db, files, assets);
    localHome = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: FishVoiceRepository(db),
      assets: assets,
    );
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('initial app location prefers supported reminder routes', () {
    expect(
      initialAppLocation(
        defaultRouteName: '/',
        backgroundGenerationEnabled: false,
        reminderRoute: '/local-ai',
      ),
      '/home?tab=ai',
    );
    expect(
      initialAppLocation(
        defaultRouteName: '/',
        backgroundGenerationEnabled: false,
        reminderRoute: '/session',
      ),
      '/home?tab=learning',
    );
    expect(
      initialAppLocation(
        defaultRouteName: '/',
        backgroundGenerationEnabled: false,
        reminderRoute: '/home',
      ),
      '/home?tab=learning',
    );
    expect(
      initialAppLocation(
        defaultRouteName: '/',
        backgroundGenerationEnabled: false,
        reminderRoute: '/home?tab=ai',
      ),
      '/home?tab=ai',
    );
    expect(
      initialAppLocation(
        defaultRouteName: '/learning/generate/progress',
        backgroundGenerationEnabled: true,
        reminderRoute: '/unknown',
      ),
      '/home',
    );
    expect(
      initialAppLocation(
        defaultRouteName: '/',
        backgroundGenerationEnabled: false,
        reminderRoute: '/unknown',
      ),
      '/home',
    );
  });

  testWidgets('reminder notification clicks navigate or fall back home', (
    tester,
  ) async {
    final gateway = FakeLearningReminderGateway();
    addTearDown(gateway.close);
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, state) =>
              Scaffold(body: Center(child: Text(state.uri.toString()))),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningReminderClicksProvider.overrideWith((ref) => gateway.clicks),
        ],
        child: LearningReminderNotificationRouteListener(
          router: router,
          child: MaterialApp.router(routerConfig: router),
        ),
      ),
    );
    await tester.pumpAndSettle();

    gateway.emitClick('/local-ai');
    await tester.pumpAndSettle();
    expect(find.text('/home?tab=ai'), findsOneWidget);

    gateway.emitClick('/session');
    await tester.pumpAndSettle();
    expect(find.text('/home?tab=learning'), findsOneWidget);

    gateway.emitClick('/unknown');
    await tester.pumpAndSettle();
    expect(find.text('/home'), findsOneWidget);
  });

  Future<void> bootstrapWithoutBundledResources(Ref ref) async {
    await ref.read(libraryRepositoryProvider).backfillCanonicalDefinitions();
    await ref.read(learningLanguageRepositoryProvider).seedFromLibrary();
  }

  Widget appWithLocalOverrides({
    LearningWordDetailData? wordDetail,
    bool failBootstrap = false,
    Future<LearningHomeData?>? homeFuture,
    PerformanceTraceHandle? startupTrace,
  }) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        // App-shell tests stub the bootstrap: real startup wiring (including
        // the legacy migration) is covered by the migration integration test.
        localAiBootstrapProvider.overrideWith((ref) async {
          if (failBootstrap) {
            throw StateError('bootstrap failed');
          }
          return const LocalRecoveryReport(
            interruptedMessages: 0,
            missingAudioSegments: 0,
            removedOrphanFiles: 0,
          );
        }),
        learningBootstrapProvider.overrideWith(
          bootstrapWithoutBundledResources,
        ),
        learningHomeProvider.overrideWithValue(
          AsyncData<LearningHomeData?>(_homeData()),
        ),
        learningHomeReadyProvider.overrideWith(
          (ref) => homeFuture ?? Future<LearningHomeData?>.value(_homeData()),
        ),
        localAiHomeControllerProvider(SpaceId.guest())
            .overrideWith((ref) => localHome),
        secureValueStoreProvider.overrideWithValue(MemorySecureValueStore()),
        if (wordDetail != null)
          // The screen resolves the word by its canonical key, so the
          // override key must use the same identity the URI carries.
          learningWordDetailProvider((_planId, _canonical().key))
              .overrideWith((ref) => Stream.value(wordDetail)),
      ],
      child: FirstSentenceApp(startupTrace: startupTrace),
    );
  }

  Future<void> openEditorUriAndPump(WidgetTester tester, Uri uri) async {
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go(uri.toString());
    await tester.pumpAndSettle();
  }

  testWidgets(
    'startup trace finishes on the frame that can render ready home data',
    (tester) async {
      final home = Completer<LearningHomeData?>();
      final trace = _RecordingTraceHandle();

      await tester.pumpWidget(
        appWithLocalOverrides(homeFuture: home.future, startupTrace: trace),
      );
      await tester.pump();
      expect(trace.finishPhases, isEmpty);

      home.complete(_homeData());
      await tester.pump();
      await tester.pump();

      expect(trace.finishCalls, 1);
      expect(trace.finishPhases.single, SchedulerPhase.postFrameCallbacks);
    },
  );

  testWidgets('startup trace cancels when home data fails', (tester) async {
    final home = Completer<LearningHomeData?>();
    final trace = _RecordingTraceHandle();

    await tester.pumpWidget(
      appWithLocalOverrides(homeFuture: home.future, startupTrace: trace),
    );
    await tester.pump();
    home.completeError(StateError('home failed'));
    await tester.pump();
    await tester.pump();

    expect(trace.finishCalls, 0);
    expect(trace.cancelCalls, 1);
  });

  test('startup bootstrap runs the conversation role migration', () async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        localAiFileStoreProvider.overrideWithValue(files),
        secureValueStoreProvider.overrideWithValue(MemorySecureValueStore()),
      ],
    );
    addTearDown(container.dispose);

    await container.read(localAiBootstrapProvider.future);

    final marker =
        await (db.select(db.syncState)..where(
              (table) => table.key.equals(
                ConversationRoleMigrationService.migrationKey,
              ),
            ))
            .getSingleOrNull();
    expect(marker?.value, 'true');
    final settings = await db.select(db.conversationRoleSettings).get();
    expect(settings, hasLength(1));
    expect(settings.single.defaultRoleId, isNotNull);
  });

  testWidgets('startup recovery failure is visible without blocking learning', (
    tester,
  ) async {
    await tester.pumpWidget(appWithLocalOverrides(failBootstrap: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('startup-recovery-banner')), findsOneWidget);
    expect(find.text('学习'), findsWidgets);
  });

  test(
    'route table is login-free and no longer exposes legacy transfer pages',
    () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      final paths = router.configuration.routes.whereType<GoRoute>().map(
        (route) => route.path,
      );

      expect(router.routeInformationProvider.value.uri.path, '/home');
      expect(
        paths,
        containsAll(const [
          '/home',
          '/features',
          '/plan',
          '/session',
          '/study/settlement',
          '/stats',
          '/word',
          '/learning/data',
          '/learning/transfer/export',
          '/learning/transfer/import',
          '/local-ai',
          '/local-ai/conversation',
          '/local-ai/conversation-roles',
          '/local-ai/fish-voices',
          '/local-ai/voices',
          '/local-ai/voice-editor',
          '/local-ai/voice',
          '/local-ai/settings',
        ]),
      );
      expect(paths, isNot(contains('/library')));
      expect(paths, isNot(contains('/learning/import')));
      expect(paths, isNot(contains('/local-ai/import-export')));
      expect(paths, isNot(contains('/login')));
      expect(paths, isNot(contains('/register')));
      expect(paths, isNot(contains('/ai')));
      expect(paths, isNot(contains('/legacy-ai')));
      expect(paths, isNot(contains('/legacy-ai/conversation')));
      expect(paths, isNot(contains('/legacy-ai/voice')));
    },
  );

  test('router mounts setup, session, summary and history routes', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final router = container.read(routerProvider);
    final paths = router.configuration.routes.whereType<GoRoute>().map(
      (route) => route.path,
    );

    expect(
      paths,
      containsAll(const <String>[
        '/learning/sentence-practice',
        '/learning/sentence-practice/session',
        '/learning/sentence-practice/summary',
        '/learning/sentence-practice/history',
      ]),
    );
  });

  testWidgets('session route without sessionId redirects to setup', (
    tester,
  ) async {
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );

    container.read(routerProvider).go(SentencePracticeScreen.route);
    await tester.pumpAndSettle();

    expect(find.byType(SentencePracticeSetupScreen), findsOneWidget);
    expect(
      container.read(routerProvider).routeInformationProvider.value.uri.path,
      SentencePracticeSetupScreen.route,
    );
  });

  testWidgets('summary route without sessionId redirects to history', (
    tester,
  ) async {
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );

    container.read(routerProvider).go(SentencePracticeSummaryScreen.route);
    await tester.pumpAndSettle();

    expect(find.byType(SentencePracticeHistoryScreen), findsOneWidget);
    expect(
      container.read(routerProvider).routeInformationProvider.value.uri.path,
      SentencePracticeHistoryScreen.route,
    );
  });

  testWidgets(
    'fish voice library route parses returnSelection without changing MiMo voices',
    (tester) async {
      useTallSurface(tester, size: const Size(1000, 2200));
      await tester.pumpWidget(appWithLocalOverrides());
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(FirstSentenceApp)),
      );

      container
          .read(routerProvider)
          .go('/local-ai/fish-voices?returnSelection=true');
      await tester.pumpAndSettle();

      final fishScreen = tester.widget<FishVoiceLibraryScreen>(
        find.byType(FishVoiceLibraryScreen),
      );
      expect(fishScreen.returnSelection, isTrue);

      container.read(routerProvider).go(VoiceLibraryScreen.route);
      await tester.pumpAndSettle();

      expect(find.byType(VoiceLibraryScreen), findsOneWidget);
      expect(find.byType(FishVoiceLibraryScreen), findsNothing);
    },
  );

  testWidgets('learning transfer export route renders the export screen', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/learning/transfer/export');
    await tester.pumpAndSettle();

    expect(find.byType(ConfigTransferExportScreen), findsOneWidget);
  });

  testWidgets('AI settings route opens text models by default', (tester) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );

    container.read(routerProvider).go('/local-ai/settings');
    await tester.pumpAndSettle();

    expect(find.byType(LlmProviderSettingsScreen), findsOneWidget);
    expect(find.text('添加模型'), findsOneWidget);
    expect(find.byKey(const Key('settings-text-add')), findsOneWidget);
  });

  testWidgets('legacy voice settings link opens TTS configuration', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );

    container.read(routerProvider).go('/local-ai/settings?tab=voice');
    await tester.pumpAndSettle();

    expect(find.byType(CloudVoiceProviderSettingsScreen), findsOneWidget);
    expect(find.byKey(const Key('cloud-voice-settings-tts')), findsOneWidget);
    expect(
      find.byKey(const Key('voice-library-builtin-mimo-tts')),
      findsOneWidget,
    );
  });

  testWidgets('ASR recovery route opens speech recognition configuration', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );

    container
        .read(routerProvider)
        .go(CloudVoiceProviderSettingsScreen.asrRoute);
    await tester.pumpAndSettle();

    expect(find.byType(CloudVoiceProviderSettingsScreen), findsOneWidget);
    expect(find.byKey(const Key('cloud-voice-settings-asr')), findsOneWidget);
    expect(find.byKey(const Key('voice-provider-fish_asr')), findsOneWidget);
  });

  testWidgets('feature guide route renders the capability overview', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/features');
    await tester.pumpAndSettle();

    expect(find.byType(FeatureGuideScreen), findsOneWidget);
    expect(find.text('本地学习'), findsOneWidget);
    expect(find.text('AI 对话'), findsOneWidget);
    expect(find.text('数据与隐私'), findsOneWidget);
  });

  testWidgets('learning transfer import route renders the import screen', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/learning/transfer/import');
    await tester.pumpAndSettle();

    expect(find.byType(ConfigTransferImportScreen), findsOneWidget);
  });

  testWidgets('resource material import route renders the import screen', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/learning/data/materials/import');
    await tester.pumpAndSettle();

    expect(find.byType(ResourceMaterialImportScreen), findsOneWidget);
  });
  testWidgets('legacy import data action opens the material import screen', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/learning/data?action=import');
    await tester.pumpAndSettle();

    expect(find.byType(ResourceMaterialImportScreen), findsOneWidget);
    expect(find.byType(LearningDataScreen), findsNothing);
  });

  testWidgets('legacy restore data action opens unified import', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/learning/data?action=restore');
    await tester.pumpAndSettle();

    expect(find.byType(ConfigTransferImportScreen), findsOneWidget);
    expect(find.byType(LearningDataScreen), findsNothing);
  });

  testWidgets('/local-ai/voice opens the MiMo voice library', (tester) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/local-ai/voice');
    await tester.pumpAndSettle();

    expect(find.text('声音库'), findsOneWidget);
    expect(find.text('新建声音'), findsOneWidget);
    expect(find.text('新建对话角色'), findsNothing);
  });

  testWidgets('voice editor route forwards the profile id', (tester) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container
        .read(routerProvider)
        .go('/local-ai/voice-editor?profileId=voice-1');
    await tester.pumpAndSettle();

    final screen = tester.widget<VoiceProfileEditorScreen>(
      find.byType(VoiceProfileEditorScreen),
    );
    expect(screen.profileId, 'voice-1');
  });

  testWidgets(
    'legacy route preserves brief, styleFields, tagline, and audition tab',
    (tester) async {
      useTallSurface(tester, size: const Size(1000, 2200));
      final styleFieldsJson = jsonEncode(
        const DirectorFields(
          identity: '',
          stylePresetId: customStyleTemplateId,
          expressionStyle: '像老朋友一样直接',
        ).toJson(),
      );
      final uri = Uri(
        path: '/local-ai/conversation-role-editor',
        queryParameters: {
          'templateId': 'peer_roommate',
          'styleId': customStyleTemplateId,
          'styleFields': styleFieldsJson,
          'name': 'Mia',
          'customIdentity': '书店老板',
          'customStyle': '偶尔冷幽默',
          'brief': '在伦敦读设计',
          'tagline': '伦敦设计学生',
          'tab': 'audition',
          'returnRoleId': 'true',
        },
      );

      await openEditorUriAndPump(tester, uri);
      final screen = tester.widget<ConversationRoleEditorScreen>(
        find.byType(ConversationRoleEditorScreen),
      );
      expect(screen.startInAudition, isTrue);
      expect(screen.name, 'Mia');
      expect(screen.brief, '在伦敦读设计');
      expect(screen.tagline, '伦敦设计学生');
      expect(screen.styleId, customStyleTemplateId);
      expect(screen.styleFieldsJson, styleFieldsJson);
      expect(screen.customIdentity, '书店老板');
      expect(screen.customStyle, '偶尔冷幽默');
      expect(screen.returnRoleId, isTrue);
    },
  );

  testWidgets('home opens local learning and starts the local session', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();

    expect(find.byType(LearningHomeScreen), findsOneWidget);
    expect(find.text('学习'), findsWidgets);
    expect(find.text('AI 对话'), findsWidgets);
    expect(find.text('更多'), findsWidgets);
    expect(find.textContaining('登录'), findsNothing);

    await tester.tap(find.text('开始今日任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(LearningSessionScreen), findsOneWidget);
  });

  testWidgets('legacy language-domain route is a pure redirect', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/learning/data/language-domains');
    await tester.pumpAndSettle();

    expect(find.byType(LearningLanguageManagementScreen), findsOneWidget);
    expect(find.textContaining('领域'), findsNothing);
  });

  testWidgets('session deep link with a material-less plan shows the prompt', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 2200));
    await db
        .into(db.learningPlans)
        .insert(
          app_db.LearningPlansCompanion.insert(
            id: 'plan.materialless',
            languageCode: 'en',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    await tester.pumpWidget(appWithLocalOverrides());
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    container.read(routerProvider).go('/session');
    await tester.pumpAndSettle();

    expect(find.byType(LearningSessionScreen), findsOneWidget);
    expect(find.text('当前计划需要重新选择资源素材'), findsOneWidget);
    expect(await db.select(db.dailyItems).get(), isEmpty);

    await tester.tap(find.text('重新选择资源素材'));
    await tester.pumpAndSettle();

    expect(find.byType(LearningPlanScreen), findsOneWidget);
    expect(container.read(routerProvider).canPop(), isFalse);
  });

  testWidgets('word detail route accepts planId and wordId', (tester) async {
    final data = _homeData();
    await tester.pumpWidget(appWithLocalOverrides(wordDetail: _wordDetail()));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstSentenceApp)),
    );
    final wordUri = Uri(
      path: '/word',
      queryParameters: {'planId': data.plan.id, 'wordId': _canonical().key},
    );
    container.read(routerProvider).go(wordUri.toString());
    await tester.pumpAndSettle();

    expect(find.byType(LearningWordDetailScreen), findsOneWidget);
    expect(find.text('study'), findsWidgets);
    expect(find.text('学习历史'), findsOneWidget);
  });
}

final class _RecordingTraceHandle implements PerformanceTraceHandle {
  int finishCalls = 0;
  int cancelCalls = 0;
  final List<SchedulerPhase> finishPhases = <SchedulerPhase>[];

  @override
  void finish({Map<String, Object?> context = const {}}) {
    finishCalls++;
    finishPhases.add(SchedulerBinding.instance.schedulerPhase);
  }

  @override
  void cancel({Map<String, Object?> context = const {}}) {
    cancelCalls++;
  }
}
