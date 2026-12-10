import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/structured_chat_scene_designer.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/tts_usage_defaults_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_usage_defaults.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/local_ai_home_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/new_conversation_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/structured_chat_form.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/local_ai_fakes.dart';

final class _Gateway implements DeviceFileGateway {
  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() async => null;

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _NeverLlmClient implements LlmClient {
  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    throw StateError('the stub designer must be used instead');
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    throw StateError('the stub designer must be used instead');
  }
}

final class _StubDesigner extends StructuredChatSceneDesigner {
  _StubDesigner() : super(llm: _NeverLlmClient());

  int calls = 0;

  @override
  Future<StructuredChatScene> design({
    required SpaceId space,
    required ConversationRoleSnapshot role,
    required String languageCode,
    required String languageName,
    required String level,
    String? topic,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return _scene;
  }
}

const StructuredChatScene _scene = StructuredChatScene(
  situation: '你刚到一家咖啡店。',
  assistantRole: '咖啡店店员',
  userRole: '第一次来这家店的顾客',
  goal: '练习点单、询问饮品和确认价格。',
  openingParty: StructuredChatOpeningParty.assistant,
);

const TtsExecutionContext _mimo = TtsExecutionContext.mimo();

const _enPack = LearningPack(
  id: 'structured.en',
  version: 1,
  title: '结构化英语',
  language: LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
  words: [
    LearningWord(
      id: 'structured.daily',
      headword: 'hello',
      senseKey: 'greeting',
      forms: [LearningForm(key: 'base', text: 'hello')],
      definitions: ['你好'],
      questions: [
        LearningQuestion(
          id: 'structured.daily.choice',
          type: LearningQuestionType.choice,
          stem: '“hello”最接近哪个意思？',
          options: ['你好', '再见'],
          answers: ['你好'],
        ),
        LearningQuestion(
          id: 'structured.daily.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use hello every day at ___.',
          formKey: 'base',
          answers: ['hello'],
        ),
        LearningQuestion(
          id: 'structured.daily.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：你好',
          formKey: 'base',
          answers: ['hello'],
        ),
      ],
    ),
    LearningWord(
      id: 'structured.business',
      headword: 'email',
      senseKey: 'email-message',
      forms: [LearningForm(key: 'base', text: 'email')],
      definitions: ['电子邮件'],
      questions: [
        LearningQuestion(
          id: 'structured.business.choice',
          type: LearningQuestionType.choice,
          stem: '“email”最接近哪个意思？',
          options: ['电子邮件', '包裹'],
          answers: ['电子邮件'],
        ),
        LearningQuestion(
          id: 'structured.business.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use email every day at ___.',
          formKey: 'base',
          answers: ['email'],
        ),
        LearningQuestion(
          id: 'structured.business.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：电子邮件',
          formKey: 'base',
          answers: ['email'],
        ),
      ],
    ),
    LearningWord(
      id: 'structured.travel',
      headword: 'trip',
      senseKey: 'journey',
      forms: [LearningForm(key: 'base', text: 'trip')],
      definitions: ['旅行'],
      questions: [
        LearningQuestion(
          id: 'structured.travel.choice',
          type: LearningQuestionType.choice,
          stem: '“trip”最接近哪个意思？',
          options: ['旅行', '工作'],
          answers: ['旅行'],
        ),
        LearningQuestion(
          id: 'structured.travel.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use trip every day at ___.',
          formKey: 'base',
          answers: ['trip'],
        ),
        LearningQuestion(
          id: 'structured.travel.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：旅行',
          formKey: 'base',
          answers: ['trip'],
        ),
      ],
    ),
    LearningWord(
      id: 'structured.workplace',
      headword: 'meeting',
      senseKey: 'meeting-event',
      forms: [LearningForm(key: 'base', text: 'meeting')],
      definitions: ['会议'],
      questions: [
        LearningQuestion(
          id: 'structured.workplace.fill',
          type: LearningQuestionType.fillBlank,
          stem: 'I attended a ___.',
          answers: ['meeting'],
        ),
        LearningQuestion(
          id: 'structured.workplace.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use meeting every day at ___.',
          formKey: 'base',
          answers: ['meeting'],
        ),
        LearningQuestion(
          id: 'structured.workplace.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：会议',
          formKey: 'base',
          answers: ['meeting'],
        ),
      ],
    ),
  ],
);

const _frPack = LearningPack(
  id: 'structured.fr',
  version: 1,
  title: '结构化法语',
  language: LearningLanguage(code: 'fr', name: '法语'),
  words: [
    LearningWord(
      id: 'structured.daily.fr',
      headword: 'bonjour',
      senseKey: 'greeting',
      forms: [LearningForm(key: 'base', text: 'bonjour')],
      definitions: ['你好'],
      questions: [
        LearningQuestion(
          id: 'structured.daily.fr.choice',
          type: LearningQuestionType.choice,
          stem: '“bonjour”最接近哪个意思？',
          options: ['你好', '再见'],
          answers: ['你好'],
        ),
        LearningQuestion(
          id: 'structured.daily.fr.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use bonjour every day at ___.',
          formKey: 'base',
          answers: ['bonjour'],
        ),
        LearningQuestion(
          id: 'structured.daily.fr.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：你好',
          formKey: 'base',
          answers: ['bonjour'],
        ),
      ],
    ),
  ],
);

StructuredChatDraft _draft({
  String languageCode = 'en',
  String languageName = '英语',
  String level = 'A1',
  String topic = '在咖啡店点单',
}) {
  return StructuredChatDraft(
    languageCode: languageCode,
    languageName: languageName,
    level: level,
    topic: topic,
  );
}

Future<void> _seedLibrary(app_db.AppDatabase db) async {
  final library = LearningLibraryRepository(db);
  await library.applyContentImport(
    ContentImportPlan.unchecked(
      LearningContentFile(
        exportedAt: DateTime.utc(2026, 10, 24, 8),
        packs: const [_enPack, _frPack],
      ),
    ),
  );
}

ConversationRoleDraft _roleDraft(String name, String tagline) {
  return ConversationRoleDraft(
    name: name,
    tagline: tagline,
    templateId: 'peer_roommate',
    directorPrompt: '【角色】\n$name\n你是一位合租的室友。',
    directorFields: const DirectorFields(
      identity: '合租的室友',
      speechHabits: '先回应，再带出自然的说法',
      performance: '语速自然，情绪真实',
      languagePractice: '用目标语言聊天',
    ),
  );
}

Future<void> _pumpHomeWithRouter(
  WidgetTester tester, {
  required app_db.AppDatabase db,
  required LocalAiFileStore files,
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  bool voiceConfigured = true,
  TtsProviderKind chatTtsProvider = TtsProviderKind.mimo,
}) async {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final secureStore = MemorySecureValueStore();
  final chatAdapter = chatTtsProvider == TtsProviderKind.mimo
      ? CloudAdapterType.mimoTts
      : CloudAdapterType.fishTts;
  final chatConfig = chatTtsProvider == TtsProviderKind.mimo
      ? CloudBuiltInConfigs.mimoTts(SpaceId.guest())
      : CloudBuiltInConfigs.fishTts(SpaceId.guest(), modelName: 's3-pro-free');
  if (voiceConfigured) {
    await CloudCredentialStore(
      db,
      secureStore: secureStore,
    ).write(chatConfig, 'voice-key');
  }
  await TtsUsageDefaultsRepository(db)
      .write(SpaceId.guest(), CloudTtsUsage.chat, chatAdapter);

  final router = GoRouter(
    initialLocation: '/local-ai',
    routes: [
      GoRoute(
        path: '/local-ai',
        builder: (_, __) => LocalAiHomeScreen(space: SpaceId.guest()),
      ),
      GoRoute(
        path: '/local-ai/new',
        builder: (_, __) => NewConversationScreen(space: SpaceId.guest()),
      ),
      GoRoute(
        path: '/local-ai/conversation',
        builder: (_, __) => const Scaffold(body: Center(child: Text('会话页'))),
      ),
      GoRoute(
        path: '/local-ai/settings',
        builder: (_, __) => const Scaffold(body: Center(child: Text('设置页'))),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValueStoreProvider.overrideWithValue(secureStore),
        llmTextReadinessProvider(SpaceId.guest())
            .overrideWith((ref) async => readiness),
        cloudTtsConfigsProvider(SpaceId.guest()).overrideWith(
          (ref) async => [
            CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
            CloudBuiltInConfigs.fishTts(
              SpaceId.guest(),
              modelName: 's3-pro-free',
            ),
          ],
        ),
        cloudChatTtsConfigProvider(SpaceId.guest())
            .overrideWith((ref) async => chatConfig),
        cloudChatTtsSnapshotProvider(SpaceId.guest()).overrideWith(
          (ref) async => CloudEngineSnapshot.fromConfig(chatConfig),
        ),
        localAiFileStoreProvider.overrideWithValue(files),
        mimoTtsClientProvider.overrideWithValue(FakeTtsSynthesizer([])),
        audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
        deviceFileGatewayProvider.overrideWithValue(_Gateway()),
        learningBootstrapProvider.overrideWith((ref) async {}),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _wrap(
  Widget child, {
  required app_db.AppDatabase db,
  required LocalAiFileStore files,
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  MemorySecureValueStore? secureStore,
  LocalAiHomeController? controller,
  double textScale = 1,
}) {
  return ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      secureValueStoreProvider.overrideWithValue(
        secureStore ?? MemorySecureValueStore(),
      ),
      llmTextReadinessProvider(SpaceId.guest())
          .overrideWith((ref) async => readiness),
      if (controller != null)
        localAiHomeControllerProvider(SpaceId.guest())
            .overrideWith((ref) => controller),
      localAiFileStoreProvider.overrideWithValue(files),
      mimoTtsClientProvider.overrideWithValue(FakeTtsSynthesizer([])),
      audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
      deviceFileGatewayProvider.overrideWithValue(_Gateway()),
      learningBootstrapProvider.overrideWith((ref) async {}),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      builder: (context, app) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: app!,
      ),
      home: child,
    ),
  );
}

Future<void> _pumpHome(
  WidgetTester tester, {
  required app_db.AppDatabase db,
  required LocalAiFileStore files,
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  bool voiceConfigured = true,
  LocalAiHomeController? controller,
  double textScale = 1,
}) async {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final secureStore = MemorySecureValueStore();
  if (voiceConfigured) {
    await secureStore.write(
      MimoKeyStore.storageKey(SpaceId.guest()),
      'voice-key',
    );
  }

  await tester.pumpWidget(
    _wrap(
      LocalAiHomeScreen(space: SpaceId.guest()),
      db: db,
      files: files,
      controller: controller,
      readiness: readiness,
      secureStore: secureStore,
      textScale: textScale,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late ConversationRoleRepository roles;
  late VoiceAssetRepository assets;
  late LocalSessionRepository sessions;
  late LocalVoiceRepository voices;
  late FishVoiceRepository fishVoices;
  late _StubDesigner designer;
  late LocalAiHomeController controller;
  late ConversationRole defaultRole;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local-home-screen-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    roles = ConversationRoleRepository(db);
    assets = VoiceAssetRepository(db, files);
    sessions = LocalSessionRepository(db, files, assets);
    voices = LocalVoiceRepository(db);
    fishVoices = FishVoiceRepository(db);
    await _seedLibrary(db);
    defaultRole = await roles.ensureDefaultRole(SpaceId.guest());
    designer = _StubDesigner();
    controller = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: fishVoices,
      assets: assets,
      learning: LearningLibraryRepository(db),
      sceneDesigner: designer,
    );
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('general chat creates immediately without language or topic', () async {
    await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    expect(controller.state.sessions.single.mode, LocalChatMode.general);
    expect(controller.state.sessions.single.title, '对话 1');
  });

  test('structured chat accepts an empty optional topic', () async {
    final id = await controller.createStructuredChat(
      _draft(topic: '  '),
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    expect(controller.state.sessions.single.id, id);
    expect(controller.state.sessions.single.mode, LocalChatMode.structured);
    expect(controller.state.sessions.single.title, '对话 1');
    expect(controller.state.sessions.single.topic, isNull);
    expect(controller.state.sessions.single.languageCode, 'en');
  });

  test(
    'structured chat persists the canonical language display name',
    () async {
      await controller.createStructuredChat(
        _draft(languageName: '过时名称'),
        ttsContext: _mimo,
        roleId: defaultRole.id,
      );
      expect(controller.state.sessions.single.languageName, '英语');
    },
  );
  test('rename reloads history with the trimmed title', () async {
    final id = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    await controller.renameSession(id, '  旅行准备  ');
    expect(controller.state.sessions.single.title, '旅行准备');
    await expectLater(
      controller.renameSession(id, '   '),
      throwsA(isA<ArgumentError>()),
    );
    expect(controller.state.sessions.single.title, '旅行准备');
  });

  test('history can delete a local session without reusing numbers', () async {
    await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    expect(controller.state.sessions, hasLength(2));
    await controller.deleteSession(controller.state.sessions.first.id);
    expect(controller.state.sessions, hasLength(1));
    await controller.deleteSession(controller.state.sessions.single.id);
    expect(controller.state.sessions, isEmpty);
    await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    expect(controller.state.sessions.single.title, '对话 3');
  });

  testWidgets('home shows new conversation without role management', (
    tester,
  ) async {
    await roles.ensureDefaultRole(SpaceId.guest());
    await _pumpHome(tester, db: db, files: files);

    expect(find.text('声音偏好'), findsNothing);
    expect(find.text('AI 服务设置'), findsNothing);
    expect(find.text('试听'), findsNothing);
    expect(find.text('调整风格'), findsNothing);
    expect(find.byKey(const Key('ai-home-start-new')), findsOneWidget);
    expect(find.text('对话角色'), findsNothing);
    expect(find.text('管理默认角色和你的角色库'), findsNothing);
    expect(find.byIcon(Icons.groups_2_outlined), findsNothing);
    expect(find.text('开始通用聊天'), findsNothing);
    expect(find.text('结构化新对话'), findsNothing);
    expect(find.byType(StructuredChatForm), findsNothing);
    expect(find.text('本地历史'), findsOneWidget);
  });

  testWidgets('新建对话 opens role, voice and mode without provider choice', (
    tester,
  ) async {
    await roles.ensureDefaultRole(SpaceId.guest());
    await roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpHomeWithRouter(tester, db: db, files: files);

    await tester.tap(find.byKey(const Key('ai-home-start-new')));
    await tester.pumpAndSettle();
    expect(find.text('这次和谁聊？'), findsOneWidget);
    expect(find.text('选择语音服务'), findsNothing);
    await tester.tap(find.text('Mia'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-next')));
    await tester.pumpAndSettle();

    expect(find.text('选择语音服务'), findsNothing);
    expect(find.text('选择声音'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-voice-preset-mimo_default')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('普通聊天'), findsOneWidget);
    expect(find.text('结构化聊天'), findsOneWidget);

    await tester.tap(find.text('结构化聊天'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsNothing);
    expect(find.text('开始聊天'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-start-chat')),
      findsOneWidget,
    );
    expect(find.byType(StructuredChatForm), findsOneWidget);
  });

  testWidgets('Fish enters its voice step before chat mode', (tester) async {
    await _pumpHomeWithRouter(
      tester,
      db: db,
      files: files,
      chatTtsProvider: TtsProviderKind.fish,
    );

    await tester.tap(find.byKey(const Key('ai-home-start-new')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('默认语伴').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-next')));
    await tester.pumpAndSettle();

    expect(find.text('选择声音'), findsOneWidget);
    expect(find.textContaining('当前配置：'), findsOneWidget);
    expect(find.text('参考音频 · Fish 语音'), findsNothing);
    expect(find.text('使用已保存的参考音频聊天。'), findsNothing);
    expect(find.text('和选定的角色自由聊。'), findsNothing);
  });

  testWidgets('missing text model shows setup CTA and keeps history visible', (
    tester,
  ) async {
    await _pumpHome(
      tester,
      db: db,
      files: files,
      readiness: LlmTextReadiness.missingProfile,
    );

    expect(find.byKey(const Key('ai-home-config-cta')), findsOneWidget);
    expect(find.text('本地历史'), findsOneWidget);
  });

  testWidgets('ready model shows a single role-first start button', (
    tester,
  ) async {
    await roles.ensureDefaultRole(SpaceId.guest());
    await _pumpHome(
      tester,
      db: db,
      files: files,
      readiness: LlmTextReadiness.ready,
    );

    expect(find.byKey(const Key('ai-home-start-new')), findsOneWidget);
    expect(find.text('开始新聊天'), findsOneWidget);
    expect(find.text('用默认角色开始普通聊天'), findsNothing);
    expect(find.text('选择角色和模式'), findsNothing);
    expect(find.text('本地历史'), findsOneWidget);
  });

  testWidgets('missing MiMo voice key does not show a global voice hint', (
    tester,
  ) async {
    await roles.ensureDefaultRole(SpaceId.guest());
    await _pumpHome(
      tester,
      db: db,
      files: files,
      readiness: LlmTextReadiness.ready,
      voiceConfigured: false,
    );

    expect(find.byKey(const Key('ai-home-start-new')), findsOneWidget);
    expect(find.byKey(const Key('ai-home-voice-hint')), findsNothing);
    expect(find.text('文字聊天可用，语音回复需配置 MiMo Key'), findsNothing);
    expect(find.text('本地历史'), findsOneWidget);
    expect(find.text('还没有本地对话'), findsOneWidget);
  });

  testWidgets('start stays disabled while learning options are missing', (
    tester,
  ) async {
    // The form reads the unified catalog, so the catalog itself must be
    // empty for the options to be missing.
    await db.delete(db.canonicalWords).go();
    await db.delete(db.learningPacks).go();
    await db.delete(db.learningLanguages).go();
    await tester.pumpWidget(
      _wrap(
        Scaffold(body: StructuredChatForm(onStart: (_) {})),
        db: db,
        files: files,
      ),
    );
    await tester.pumpAndSettle();

    final start = find.byKey(const Key('start-structured-chat'));
    expect(start, findsOneWidget);
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    expect(find.text('话题（可选）'), findsOneWidget);
  });

  testWidgets(
    'start fires with default selections without touching the dropdowns',
    (tester) async {
      StructuredChatDraft? submitted;
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: StructuredChatForm(onStart: (draft) => submitted = draft),
          ),
          db: db,
          files: files,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('start-structured-chat')));
      await tester.pumpAndSettle();

      expect(submitted, isNotNull);
      expect(submitted!.languageCode, 'fr');
      expect(submitted!.languageName, '法语');
      expect(submitted!.level, 'A1');
      expect(submitted!.topic, isEmpty);
    },
  );
  testWidgets('history rows show type tags and rename before delete', (
    tester,
  ) async {
    final generalId = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    await controller.createStructuredChat(
      _draft(),
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    await _pumpHome(tester, db: db, files: files);

    expect(find.text('对话 1'), findsOneWidget);
    expect(find.text('对话 2'), findsOneWidget);
    expect(find.text('普通聊天'), findsOneWidget);
    expect(find.text('结构化'), findsOneWidget);
    expect(find.text('默认语伴'), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byKey(Key('history-provider-badge-$generalId')),
        matching: find.text('MiMo'),
      ),
      findsOneWidget,
    );
    expect(find.byType(CircleAvatar), findsNothing);
    expect(find.byKey(Key('history-more-$generalId')), findsOneWidget);
    expect(find.byKey(Key('history-rename-$generalId')), findsNothing);
    expect(find.byKey(Key('history-delete-$generalId')), findsNothing);

    await tester.tap(find.byKey(Key('history-more-$generalId')));
    await tester.pumpAndSettle();
    expect(find.byKey(Key('history-rename-$generalId')), findsOneWidget);
    expect(find.byKey(Key('history-delete-$generalId')), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('history-rename-$generalId')));
    await tester.pumpAndSettle();
    expect(find.text('重命名对话'), findsOneWidget);
    final dialogField = tester.widget<TextField>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
    );
    expect(dialogField.controller?.text, '对话 1');

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '   ',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('标题不能为空'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('对话 1'), findsOneWidget);
    expect(find.text('对话 2'), findsOneWidget);

    await tester.tap(find.byKey(Key('history-more-$generalId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('history-rename-$generalId')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '旅行准备',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('旅行准备'), findsOneWidget);
    expect(find.text('对话 1'), findsNothing);
    expect(find.text('对话 2'), findsOneWidget);
  });

  testWidgets('history labels Fish sessions with provider and role snapshot', (
    tester,
  ) async {
    final mimoId = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    final fishVoice = await fishVoices.createVoice(
      space: SpaceId.guest(),
      name: '历史测试声音',
      referenceId: 'fish-reference',
    );
    final fishId = await controller.createGeneralChat(
      ttsContext: const TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'fish-reference',
      ),
      roleId: defaultRole.id,
      fishVoiceId: fishVoice.id,
    );
    await _pumpHome(tester, db: db, files: files);

    expect(
      find.descendant(
        of: find.byKey(Key('history-provider-badge-$mimoId')),
        matching: find.text('MiMo'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(Key('history-provider-badge-$fishId')),
        matching: find.text('Fish Audio · 历史测试声音'),
      ),
      findsOneWidget,
    );
    expect(find.text('默认语伴'), findsNWidgets(2));
    expect(find.text('参考音频'), findsNothing);
    expect(find.text('旧版音色'), findsNothing);
  });

  testWidgets('legacy Fish history labels use the truncated reference ID', (
    tester,
  ) async {
    final fishSession = await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'ref_ab12_34567890',
      ),
      role: (await roles.resolveRole(SpaceId.guest(), defaultRole.id))!,
      autoPlay: true,
    );
    final fishId = fishSession.id;
    await _pumpHome(tester, db: db, files: files);

    expect(
      find.descendant(
        of: find.byKey(Key('history-provider-badge-$fishId')),
        matching: find.text('Fish Audio · ref_ab12…'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('malformed legacy Fish snapshots fall back to the reference ID', (
    tester,
  ) async {
    final fishSession = await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'ref_ab12_34567890',
      ),
      role: (await roles.resolveRole(SpaceId.guest(), defaultRole.id))!,
      autoPlay: true,
    );
    await (db.update(
      db.chatSessions,
    )..where((table) => table.id.equals(fishSession.id))).write(
      const app_db.ChatSessionsCompanion(voiceSnapshotJson: drift.Value('{}')),
    );

    await _pumpHome(tester, db: db, files: files);

    expect(
      find.descendant(
        of: find.byKey(Key('history-provider-badge-${fishSession.id}')),
        matching: find.text('Fish Audio · ref_ab12…'),
      ),
      findsOneWidget,
    );
    expect(find.text('Fish Audio · 旧版音色'), findsNothing);
  });
  testWidgets('long Fish voice names stay bounded in history', (tester) async {
    final fishVoice = await fishVoices.createVoice(
      space: SpaceId.guest(),
      name: List.filled(40, '声').join(),
      referenceId: 'fish-reference-long-home',
    );
    final fishId = await controller.createGeneralChat(
      ttsContext: const TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'fish-reference-long-home',
      ),
      roleId: defaultRole.id,
      fishVoiceId: fishVoice.id,
    );
    await _pumpHome(tester, db: db, files: files);

    final badge = find.byKey(Key('history-provider-badge-$fishId'));
    final label = tester.widget<Text>(
      find.descendant(of: badge, matching: find.byType(Text)),
    );
    expect(tester.getSize(badge).width, lessThanOrEqualTo(180));
    expect(label.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });
  testWidgets('history supports selecting and deleting multiple sessions', (
    tester,
  ) async {
    final doomedOne = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    final doomedTwo = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    final keptId = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    await _pumpHome(tester, db: db, files: files);

    await tester.tap(find.byKey(const Key('ai-home-batch-delete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-home-batch-action-bar')), findsOneWidget);

    await tester.tap(find.byKey(Key('history-batch-$doomedOne')));
    await tester.pump();
    await tester.tap(find.byKey(Key('history-batch-$doomedTwo')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('ai-home-delete-selected')));
    await tester.pump();
    final confirmButton = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, '删除'),
    );
    await tester.tap(confirmButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    final stored = await sessions.listSessions(SpaceId.guest());
    expect(stored, hasLength(1));
    expect(stored.single.id, keptId);
    expect(stored.single.title, '对话 3');
    expect(find.text('对话 3'), findsOneWidget);
  });

  for (final scale in <double>[1.3, 2]) {
    testWidgets('history keeps the role label visible at ${scale}x text', (
      tester,
    ) async {
      await controller.createGeneralChat(
        ttsContext: _mimo,
        roleId: defaultRole.id,
      );
      await _pumpHome(tester, db: db, files: files, textScale: scale);

      final roleLabel = find.descendant(
        of: find.byType(ListTile),
        matching: find.text('默认语伴'),
      );
      expect(roleLabel, findsOneWidget);
      final tileRect = tester.getRect(find.byType(ListTile));
      final labelRect = tester.getRect(roleLabel);
      expect(labelRect.width, greaterThan(0));
      expect(labelRect.left, greaterThanOrEqualTo(tileRect.left));
      expect(labelRect.right, lessThanOrEqualTo(tileRect.right));
    });
  }

  testWidgets('history delete confirmation uses destructive style', (
    tester,
  ) async {
    final generalId = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: defaultRole.id,
    );
    await _pumpHome(tester, db: db, files: files);

    await tester.tap(find.byKey(Key('history-more-$generalId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('history-delete-$generalId')));
    await tester.pumpAndSettle();

    expect(find.text('删除对话？'), findsOneWidget);
    final tokens = tester.element(find.byType(AlertDialog)).tokens;
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '删除'),
    );
    expect(
      confirm.style?.backgroundColor?.resolve(<WidgetState>{}),
      tokens.red,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('删除对话？'), findsNothing);
  });
}
