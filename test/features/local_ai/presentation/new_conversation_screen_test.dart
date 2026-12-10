import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/structured_chat_scene_designer.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_library_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/tts_usage_defaults_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_voice.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_usage_defaults.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/new_conversation_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_cards.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/structured_chat_form.dart';
import 'package:first_sentence_mobile/features/local_ai/application/fish_voice_preview_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/local_ai_fakes.dart';

final class _FixedVoiceKeyController extends VoiceKeyController {
  _FixedVoiceKeyController(VoiceKeyAvailability availability)
    : super(
        hasKey: () async {
          if (availability == VoiceKeyAvailability.unreadable) {
            throw StateError('unreadable');
          }
          return availability == VoiceKeyAvailability.ready;
        },
        readKey: () async => null,
        writeKey: (_) async {},
        clearKey: () async {},
      ) {
    state = VoiceKeyState(availability: availability);
  }
}

final class _FailingVoiceLibraryController extends VoiceLibraryController {
  _FailingVoiceLibraryController({
    required super.space,
    required super.repository,
    super.assets,
    super.bus,
  });

  @override
  Future<void> load() async {
    state = const VoiceLibraryState(
      loading: false,
      errorMessage: '读取 MiMo 声音库失败，请重试',
    );
  }
}

final class _LoadingVoiceLibraryController extends VoiceLibraryController {
  _LoadingVoiceLibraryController({
    required super.space,
    required super.repository,
    super.assets,
    super.bus,
  });

  @override
  Future<void> load() async {
    state = const VoiceLibraryState();
  }
}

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

  Completer<StructuredChatScene>? gate;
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
    if (gate != null) {
      return gate!.future;
    }
    return _scene;
  }

  @override
  Future<StructuredChatScene> designBase({
    required SpaceId space,
    required String languageCode,
    required String languageName,
    required String level,
    String? topic,
    CancelToken? cancelToken,
  }) async {
    calls++;
    if (gate != null) {
      return gate!.future;
    }
    return _scene;
  }
}

final class _RecordingFishVoicePreviewController
    extends FishVoicePreviewController {
  _RecordingFishVoicePreviewController({
    required super.space,
    required super.settings,
    required super.keyStore,
    required super.client,
    required super.audioOutput,
  });

  String? lastReferenceId;

  @override
  Future<bool> preview(
    String referenceId, {
    CloudEngineSnapshot? engineSnapshot,
  }) async {
    lastReferenceId = referenceId;
    state = FishVoicePreviewState(succeededReferenceId: referenceId);
    return true;
  }
}

const StructuredChatScene _scene = StructuredChatScene(
  situation: '你刚到一家咖啡店。',
  assistantRole: '咖啡店店员',
  userRole: '顾客',
  goal: '练习点单。',
  openingParty: StructuredChatOpeningParty.assistant,
);

const _enPack = LearningPack(
  id: 'new.en',
  version: 1,
  title: '结构化英语',
  language: LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
  words: [
    LearningWord(
      id: 'new.daily',
      headword: 'hello',
      senseKey: 'greeting',
      forms: [LearningForm(key: 'base', text: 'hello')],
      definitions: ['你好'],
      questions: [
        LearningQuestion(
          id: 'new.daily.choice',
          type: LearningQuestionType.choice,
          stem: '“hello”最接近哪个意思？',
          options: ['你好', '再见'],
          answers: ['你好'],
        ),
        LearningQuestion(
          id: 'new.daily.fill',
          type: LearningQuestionType.fillBlank,
          stem: 'I say hello every day at ___.',
          formKey: 'base',
          answers: ['hello'],
        ),
        LearningQuestion(
          id: 'new.daily.dictation',
          type: LearningQuestionType.dictation,
          stem: '听写：你好',
          formKey: 'base',
          answers: ['hello'],
        ),
      ],
    ),
  ],
);

final class _Fixture {
  _Fixture({
    required this.root,
    required this.db,
    required this.files,
    required this.roles,
    required this.voices,
    required this.sessions,
    required this.secure,
    required this.fishSettings,
    required this.fishVoices,
    required this.fishKeys,
    required this.controller,
    required this.designer,
  });

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final ConversationRoleRepository roles;
  final LocalVoiceRepository voices;
  final LocalSessionRepository sessions;
  final MemorySecureValueStore secure;
  final FishTtsSettingsRepository fishSettings;
  final FishVoiceRepository fishVoices;
  final FishTtsKeyStore fishKeys;
  final LocalAiHomeController controller;
  final _StubDesigner designer;
  TtsProviderKind preferredChatProvider = TtsProviderKind.mimo;
}

Future<_Fixture> _createFixture({_StubDesigner? designer}) async {
  final root = await Directory.systemTemp.createTemp('new-conversation-');
  final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
  final files = LocalAiFileStore(root);
  final roles = ConversationRoleRepository(db);
  final voices = LocalVoiceRepository(db);
  final fishVoices = FishVoiceRepository(db);
  final secure = MemorySecureValueStore();
  final assets = VoiceAssetRepository(db, files);
  final sessions = LocalSessionRepository(db, files, assets);
  await LearningLibraryRepository(db).applyContentImport(
    ContentImportPlan.unchecked(
      LearningContentFile(
        exportedAt: DateTime.utc(2026, 10, 24, 8),
        packs: const [_enPack],
      ),
    ),
  );
  final stub = designer ?? _StubDesigner();
  final controller = LocalAiHomeController(
    space: SpaceId.guest(),
    sessions: sessions,
    sceneDesigner: stub,
    roles: roles,
    voices: voices,
    fishVoices: fishVoices,
    assets: assets,
    learning: LearningLibraryRepository(db),
  );
  return _Fixture(
    root: root,
    db: db,
    files: files,
    roles: roles,
    voices: voices,
    sessions: sessions,
    secure: secure,
    fishSettings: FishTtsSettingsRepository(db),
    fishVoices: fishVoices,
    fishKeys: FishTtsKeyStore(secure),
    controller: controller,
    designer: stub,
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

Future<FishVoice> _configureFish(
  _Fixture fixture, {
  String name = 'Fish 测试声音',
  String referenceId = 'fish-reference-1',
}) async {
  await fixture.fishSettings.save(
    SpaceId.guest(),
    const FishTtsSettings(model: FishTtsModel.s3ProFree),
  );
  final voice = await fixture.fishVoices.createVoice(
    space: SpaceId.guest(),
    name: name,
    referenceId: referenceId,
  );
  await fixture.fishKeys.write(SpaceId.guest(), 'fish-secret');
  fixture.preferredChatProvider = TtsProviderKind.fish;
  return voice;
}

Future<VoiceProfile> _createVoice(_Fixture fixture, {String name = '低沉旁白'}) {
  return fixture.voices.createProfile(
    space: SpaceId.guest(),
    name: name,
    sourceKind: VoiceSourceKind.design,
    designPrompt: '低沉、克制的旁白声音',
    style: const VoiceStyle(emotion: '克制'),
  );
}

Future<ProviderContainer> _pumpScreen(
  WidgetTester tester, {
  required _Fixture fixture,
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  VoiceKeyAvailability mimoKeyState = VoiceKeyAvailability.ready,
  VoiceKeyAvailability fishKeyState = VoiceKeyAvailability.ready,
  RecordingAudioOutput? audioOutput,
  bool failMimoVoiceLibrary = false,
  bool keepMimoVoiceLibraryLoading = false,
  List<CloudProviderConfig>? ttsConfigs,
  TtsProviderKind? chatDefaultProvider,
  List<Object> auditionTtsResponses = const [
    <int>[1, 2, 3],
  ],
  ValueChanged<String>? onSessionOpened,
  ValueChanged<Uri>? onSettingsOpened,
  ValueChanged<Uri>? onFishVoiceLibraryOpened,
  Future<String?> Function()? createRoleFromManager,
  Future<String?> Function()? fishVoiceLibraryResult,
}) async {
  final provider = chatDefaultProvider ?? fixture.preferredChatProvider;
  final configs =
      ttsConfigs ??
      [
        CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
        CloudBuiltInConfigs.fishTts(
          SpaceId.guest(),
          modelName: FishTtsModel.s3ProFree.wireId,
        ),
      ];
  final adapter = provider == TtsProviderKind.mimo
      ? CloudAdapterType.mimoTts
      : CloudAdapterType.fishTts;
  final chatConfig = configs
      .where((config) => config.adapterType == adapter)
      .firstOrNull;
  if (chatConfig != null) {
    await TtsUsageDefaultsRepository(fixture.db)
        .write(SpaceId.guest(), CloudTtsUsage.chat, adapter);
  }
  if (mimoKeyState == VoiceKeyAvailability.ready) {
    await fixture.secure.write(
      MimoKeyStore.storageKey(SpaceId.guest()),
      'mimo-voice-key',
    );
  }
  final output = audioOutput ?? RecordingAudioOutput();
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final router = GoRouter(
    initialLocation: '/local-ai/new',
    routes: [
      GoRoute(
        path: '/local-ai/new',
        builder: (_, __) => NewConversationScreen(space: SpaceId.guest()),
      ),
      GoRoute(
        path: '/local-ai/conversation',
        builder: (_, state) {
          final sessionId = state.uri.queryParameters['sessionId'] ?? '';
          onSessionOpened?.call(sessionId);
          return Scaffold(
            appBar: AppBar(title: const Text('会话占位')),
            body: Text('session:$sessionId'),
          );
        },
      ),
      GoRoute(
        path: '/local-ai/settings',
        builder: (_, state) {
          onSettingsOpened?.call(state.uri);
          return const Scaffold(body: Center(child: Text('设置页')));
        },
      ),
      GoRoute(
        path: '/local-ai/settings/voice',
        builder: (_, state) {
          onSettingsOpened?.call(state.uri);
          return const Scaffold(body: Center(child: Text('设置页')));
        },
      ),
      GoRoute(
        path: '/local-ai/fish-voices',
        builder: (context, state) {
          onFishVoiceLibraryOpened?.call(state.uri);
          return Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('stub-return-fish-voice-selection'),
                onPressed: fishVoiceLibraryResult == null
                    ? null
                    : () async {
                        final voiceId = await fishVoiceLibraryResult();
                        if (context.mounted) {
                          Navigator.of(context).pop<String?>(voiceId);
                        }
                      },
                child: const Text('返回 Fish 声音选择'),
              ),
            ),
          );
        },
      ),
      GoRoute(
        path: '/local-ai/conversation-roles',
        builder: (context, __) => Scaffold(
          body: Center(
            child: createRoleFromManager == null
                ? const Text('角色管理页')
                : TextButton(
                    key: const Key('stub-create-role-and-return'),
                    onPressed: () async {
                      final roleId = await createRoleFromManager();
                      if (context.mounted) {
                        context.pop(roleId);
                      }
                    },
                    child: const Text('创建角色并返回'),
                  ),
          ),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);

  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(fixture.db),
      localAiFileStoreProvider.overrideWithValue(fixture.files),
      localAiHomeControllerProvider(SpaceId.guest())
          .overrideWith((ref) => fixture.controller),
      llmTextReadinessProvider(SpaceId.guest())
          .overrideWith((ref) async => readiness),
      cloudTtsConfigsProvider(SpaceId.guest())
          .overrideWith((ref) async => configs),
      cloudChatTtsConfigProvider(SpaceId.guest())
          .overrideWith((ref) async => chatConfig),
      cloudChatTtsSnapshotProvider(SpaceId.guest()).overrideWith(
        (ref) async => chatConfig == null
            ? null
            : CloudEngineSnapshot.fromConfig(chatConfig),
      ),

      mimoTtsClientProvider.overrideWithValue(FakeTtsSynthesizer([])),
      ttsGatewayProvider(SpaceId.guest()).overrideWithValue(
        FakeGatewayTtsSynthesizer([
          for (final response in auditionTtsResponses)
            if (response is List<int>)
              Uint8List.fromList(response)
            else
              response,
        ]),
      ),
      mimoVoiceKeyControllerProvider(SpaceId.guest())
          .overrideWith((ref) => _FixedVoiceKeyController(mimoKeyState)),
      fishVoiceKeyControllerProvider(SpaceId.guest())
          .overrideWith((ref) => _FixedVoiceKeyController(fishKeyState)),
      if (failMimoVoiceLibrary)
        voiceLibraryControllerProvider(SpaceId.guest()).overrideWith(
          (ref) => _FailingVoiceLibraryController(
            space: SpaceId.guest(),
            repository: fixture.voices,
            assets: VoiceAssetRepository(fixture.db, fixture.files),
            bus: AppDataChangeBus.instance,
          ),
        ),
      if (keepMimoVoiceLibraryLoading)
        voiceLibraryControllerProvider(SpaceId.guest()).overrideWith(
          (ref) => _LoadingVoiceLibraryController(
            space: SpaceId.guest(),
            repository: fixture.voices,
            assets: VoiceAssetRepository(fixture.db, fixture.files),
            bus: AppDataChangeBus.instance,
          ),
        ),
      audioOutputProvider.overrideWithValue(output),
      fishVoicePreviewControllerProvider(SpaceId.guest()).overrideWith(
        (ref) => _RecordingFishVoicePreviewController(
          space: SpaceId.guest(),
          settings: fixture.fishSettings,
          keyStore: fixture.fishKeys,
          client: FishTtsClient(Dio()),
          audioOutput: RecordingAudioOutput(),
        ),
      ),
      deviceFileGatewayProvider.overrideWithValue(_Gateway()),
      secureValueStoreProvider.overrideWithValue(fixture.secure),
      learningBootstrapProvider.overrideWith((ref) async {}),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _selectRoleAndContinue(
  WidgetTester tester, {
  String roleName = 'Mia',
}) async {
  await tester.tap(find.textContaining(roleName).last);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('new-conversation-next')));
  await tester.pumpAndSettle();
}

Future<void> _selectProviderAndContinue(
  WidgetTester tester, {
  required TtsProviderKind provider,
}) async {
  // The provider is now chosen by the chat default, not by this screen.
  expect(
    find.byKey(Key('new-conversation-provider-${provider.name}')),
    findsNothing,
  );
}

Future<void> _continueFromVoice(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('new-conversation-next')));
  await tester.pumpAndSettle();
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 80,
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (condition()) {
      return;
    }
  }
}

Future<void> _openVoiceStep(
  WidgetTester tester, {
  required TtsProviderKind provider,
  String roleName = 'Mia',
}) async {
  await _selectRoleAndContinue(tester, roleName: roleName);
  await _selectProviderAndContinue(tester, provider: provider);
}

Future<void> _openModeStep(
  WidgetTester tester, {
  String roleName = 'Mia',
  TtsProviderKind provider = TtsProviderKind.mimo,
}) async {
  await _selectRoleAndContinue(tester, roleName: roleName);
  await _selectProviderAndContinue(tester, provider: provider);
  if (provider == TtsProviderKind.fish) {
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'new-conversation-fish-voice-',
            ),
      ),
    );
    await tester.pumpAndSettle();
  }
  await _continueFromVoice(tester);
}

Future<void> _openStructuredStep(
  WidgetTester tester, {
  required String roleName,
}) async {
  await _openModeStep(tester, roleName: roleName);
  await tester.tap(find.text('结构化聊天'));
  await tester.pumpAndSettle();
}

void main() {
  late _Fixture fixture;
  late _Fixture designing;
  setUp(() async {
    fixture = await _createFixture();
    designing = await _createFixture();
  });

  tearDown(() async {
    if (fixture.controller.mounted) {
      fixture.controller.dispose();
    }
    await fixture.db.close();
    if (await fixture.root.exists()) {
      await fixture.root.delete(recursive: true);
    }
    if (designing.controller.mounted) {
      designing.controller.dispose();
    }
    await designing.db.close();
    if (await designing.root.exists()) {
      await designing.root.delete(recursive: true);
    }
  });

  testWidgets('not-ready model blocks provider selection', (tester) async {
    await _pumpScreen(
      tester,
      fixture: fixture,
      readiness: LlmTextReadiness.missingProfile,
    );

    expect(
      find.byKey(const Key('new-conversation-model-required')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('new-conversation-open-settings')),
      findsOneWidget,
    );
    expect(find.text('选择语音服务'), findsNothing);
    expect(find.text('这次和谁聊？'), findsNothing);
  });

  testWidgets('ready model starts with role selection', (tester) async {
    await fixture.roles.ensureDefaultRole(SpaceId.guest());
    await _pumpScreen(tester, fixture: fixture);

    expect(find.text('这次和谁聊？'), findsOneWidget);
    expect(find.text('选择语音服务'), findsNothing);
    expect(find.text('每个新对话会固定使用这里选择的服务。'), findsNothing);
    expect(
      find.byKey(const Key('new-conversation-model-required')),
      findsNothing,
    );
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('role advances directly to voice without provider controls', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    await _selectRoleAndContinue(tester);

    expect(find.text('选择声音'), findsOneWidget);
    expect(find.text('选择语音服务'), findsNothing);
    expect(find.byKey(const Key('new-conversation-tts-config')), findsNothing);
    expect(
      find.byKey(const Key('new-conversation-provider-mimo')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('new-conversation-provider-fish')),
      findsNothing,
    );
  });

  testWidgets(
    'role-first step requires an explicit role and exposes role management',
    (tester) async {
      await fixture.roles.ensureAtLeastOneRole(SpaceId.guest());
      await fixture.roles.createRole(
        SpaceId.guest(),
        _roleDraft('Mia', '留学生室友'),
      );
      await _pumpScreen(tester, fixture: fixture);

      expect(find.text('这次和谁聊？'), findsOneWidget);
      expect(find.text('Mia'), findsOneWidget);
      expect(find.text('留学生室友'), findsNothing);
      expect(find.byType(CircleAvatar), findsNothing);
      expect(find.text('选择语音服务'), findsNothing);
      expect(
        tester
            .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
            .groupValue,
        isNull,
      );
      expect(
        find.byKey(const Key('new-conversation-role-manage')),
        findsOneWidget,
      );
      final nextButton = tester.widget<FilledButton>(
        find.byKey(const Key('new-conversation-next')),
      );
      expect(nextButton.onPressed, isNull);
    },
  );

  testWidgets('role management shortcut opens the role library', (
    tester,
  ) async {
    await fixture.roles.ensureDefaultRole(SpaceId.guest());
    await _pumpScreen(tester, fixture: fixture);

    await tester.tap(find.byKey(const Key('new-conversation-role-manage')));
    await tester.pumpAndSettle();

    expect(find.text('角色管理页'), findsOneWidget);
  });

  testWidgets('new role from management is refreshed and auto-selected', (
    tester,
  ) async {
    await fixture.roles.ensureAtLeastOneRole(SpaceId.guest());
    late ConversationRole created;
    await _pumpScreen(
      tester,
      fixture: fixture,
      createRoleFromManager: () async {
        created = await fixture.roles.createRole(
          SpaceId.guest(),
          _roleDraft('新角色', '刚创建的角色'),
        );
        return created.id;
      },
    );

    await tester.tap(find.byKey(const Key('new-conversation-role-manage')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stub-create-role-and-return')));
    await tester.pumpAndSettle();

    expect(find.text('新角色'), findsOneWidget);
    expect(find.text('刚创建的角色'), findsNothing);
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      created.id,
    );
  });

  testWidgets('selecting a role only changes the current picker selection', (
    tester,
  ) async {
    await fixture.roles.ensureAtLeastOneRole(SpaceId.guest());
    final mia = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('Mia', '留学生室友'),
    );
    await _pumpScreen(tester, fixture: fixture);

    await tester.tap(find.text('Mia'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      mia.id,
    );
  });

  testWidgets('MiMo general chat persists the explicit role provider', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final opened = <String>[];
    await _pumpScreen(tester, fixture: fixture, onSessionOpened: opened.add);

    await _openModeStep(tester);
    await tester.tap(find.text('普通聊天'));
    await tester.pumpAndSettle();
    expect(find.text('开始聊天'), findsOneWidget);
    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(opened, [session.id]);
    expect(session.mode, LocalChatMode.general);
    expect(session.roleSnapshot!.name, 'Mia');
    expect(session.roleSnapshot!.tagline, '留学生室友');
    expect(session.ttsContext.provider, TtsProviderKind.mimo);
  });

  testWidgets('MiMo session uses a temporary voice without changing default', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final profile = await _createVoice(fixture);
    final before = await fixture.voices.getSelection(SpaceId.guest());
    await _pumpScreen(tester, fixture: fixture);

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.mimo);
    await tester.tap(
      find.byKey(Key('new-conversation-voice-profile-${profile.id}')),
    );
    await tester.pumpAndSettle();
    await _continueFromVoice(tester);
    await tester.tap(find.text('普通聊天'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(session.voiceSnapshot.profileName, '低沉旁白');
    expect(await fixture.voices.getSelection(SpaceId.guest()), before);
  });

  testWidgets(
    'a deleted role returns the shared reselection error and keeps the flow',
    (tester) async {
      await fixture.roles.ensureDefaultRole(SpaceId.guest());
      final role = await fixture.roles.createRole(
        SpaceId.guest(),
        _roleDraft('Mia', '留学生室友'),
      );
      await _pumpScreen(tester, fixture: fixture);
      await _openModeStep(tester);
      await tester.tap(find.text('普通聊天'));
      await tester.pumpAndSettle();

      await fixture.roles.deleteRole(SpaceId.guest(), role.id);
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pumpAndSettle();

      expect(find.text('所选角色或声音已更新，请重新选择'), findsOneWidget);
      expect(find.text('选择聊天方式'), findsOneWidget);
      expect(await fixture.sessions.listSessions(SpaceId.guest()), isEmpty);
    },
  );

  testWidgets(
    'a deleted voice returns the shared reselection error and keeps the flow',
    (tester) async {
      await fixture.roles.createRole(
        SpaceId.guest(),
        _roleDraft('Mia', '留学生室友'),
      );
      final profile = await _createVoice(fixture);
      await _pumpScreen(tester, fixture: fixture);

      await _selectRoleAndContinue(tester);
      await _selectProviderAndContinue(tester, provider: TtsProviderKind.mimo);
      await tester.tap(
        find.byKey(Key('new-conversation-voice-profile-${profile.id}')),
      );
      await tester.pumpAndSettle();
      await _continueFromVoice(tester);
      await tester.tap(find.text('普通聊天'));
      await tester.pumpAndSettle();

      await fixture.voices.deleteProfile(SpaceId.guest(), profile.id);
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pumpAndSettle();

      expect(find.text('所选角色或声音已更新，请重新选择'), findsOneWidget);
      expect(find.text('选择聊天方式'), findsOneWidget);
      expect(await fixture.sessions.listSessions(SpaceId.guest()), isEmpty);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('上一步'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('new-conversation-voice-preset-mimo_default')),
      );
      await tester.pumpAndSettle();
      await _continueFromVoice(tester);
      await tester.tap(find.text('普通聊天'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pumpAndSettle();

      final recovered = (await fixture.sessions.listSessions(SpaceId.guest()))
          .single;
      expect(recovered.voiceSnapshot.profileName, 'MiMo 默认');
    },
  );

  testWidgets('Fish default still requires a role and voice selection', (
    tester,
  ) async {
    final fishVoice = await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    expect(find.text('这次和谁聊？'), findsOneWidget);
    expect(find.text('Mia'), findsOneWidget);
    expect(find.text('留学生室友'), findsNothing);
    expect(find.byType(CircleAvatar), findsNothing);
    expect(find.text('选择语音服务'), findsNothing);

    await _selectRoleAndContinue(tester);

    expect(find.text('Fish 测试声音'), findsOneWidget);
    expect(find.text('选择语音服务'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
    await tester.tap(
      find.byKey(
        ValueKey<String>('new-conversation-fish-voice-${fishVoice.id}'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNotNull,
    );
    expect(find.text('选择聊天方式'), findsNothing);
    expect(await fixture.sessions.listSessions(SpaceId.guest()), isEmpty);
  });

  testWidgets('voice step contains no provider or profile selector', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      chatDefaultProvider: TtsProviderKind.mimo,
    );

    await _selectRoleAndContinue(tester);
    expect(find.byType(VoiceOptionCard<VoiceSelection>), findsWidgets);
    expect(find.text('选择语音服务'), findsNothing);
    expect(find.byKey(const Key('new-conversation-tts-config')), findsNothing);
  });

  testWidgets('MiMo preview changes neither selection nor default', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final container = await _pumpScreen(tester, fixture: fixture);
    await _openVoiceStep(tester, provider: TtsProviderKind.mimo);
    final beforeSelection = tester
        .widget<RadioGroup<VoiceSelection>>(
          find.byType(RadioGroup<VoiceSelection>),
        )
        .groupValue;
    final beforeDefault = await fixture.voices.getSelection(SpaceId.guest());

    await tester.tap(find.byTooltip('试听').first);
    await tester.pump();
    await pumpUntil(
      tester,
      () =>
          container
              .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
              .succeededSelection !=
          null,
    );

    expect(
      container
          .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
          .succeededSelection,
      isNotNull,
    );
    expect(
      tester
          .widget<RadioGroup<VoiceSelection>>(
            find.byType(RadioGroup<VoiceSelection>),
          )
          .groupValue,
      beforeSelection,
    );
    expect(await fixture.voices.getSelection(SpaceId.guest()), beforeDefault);
  });

  testWidgets('missing chat TTS default shows setup without voice choices', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      ttsConfigs: const <CloudProviderConfig>[],
    );
    await _selectRoleAndContinue(tester);

    expect(find.textContaining('请先在语音合成设置中选择'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-chat-tts-settings')),
      findsOneWidget,
    );
    expect(find.text('选择声音'), findsOneWidget);
    expect(find.byType(VoiceOptionCard<VoiceSelection>), findsNothing);
  });

  testWidgets('missing default credential blocks voice choices', (
    tester,
  ) async {
    final fishVoice = await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      chatDefaultProvider: TtsProviderKind.fish,
      fishKeyState: VoiceKeyAvailability.missing,
    );

    await _selectRoleAndContinue(tester);

    expect(find.textContaining('缺少 Fish Audio API Key'), findsOneWidget);
    expect(
      find.byKey(
        ValueKey<String>('new-conversation-fish-voice-${fishVoice.id}'),
      ),
      findsNothing,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('MiMo load failure keeps presets without a default selection', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture, failMimoVoiceLibrary: true);
    await _openVoiceStep(tester, provider: TtsProviderKind.mimo);

    expect(find.text('读取 MiMo 声音库失败，请重试'), findsOneWidget);
    expect(find.byType(VoiceOptionCard<VoiceSelection>), findsWidgets);
    expect(
      tester
          .widget<RadioGroup<VoiceSelection>>(
            find.byType(RadioGroup<VoiceSelection>),
          )
          .groupValue,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('MiMo does not preselect the fallback while library is loading', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      keepMimoVoiceLibraryLoading: true,
    );
    await tester.tap(find.textContaining('Mia').last);
    await tester.pump();
    await tester.tap(find.byKey(const Key('new-conversation-next')));
    await tester.pump();

    expect(
      tester
          .widget<RadioGroup<VoiceSelection>>(
            find.byType(RadioGroup<VoiceSelection>),
          )
          .groupValue,
      isNull,
    );
  });

  testWidgets('leaving the voice step stops preview', (tester) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final output = RecordingAudioOutput();
    final container = await _pumpScreen(
      tester,
      fixture: fixture,
      audioOutput: output,
    );
    await _openVoiceStep(tester, provider: TtsProviderKind.mimo);

    await tester.tap(find.byTooltip('试听').first);
    await tester.pump();
    await pumpUntil(
      tester,
      () =>
          container
              .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
              .succeededSelection !=
          null,
    );
    expect(
      container
          .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
          .succeededSelection,
      isNotNull,
    );
    final beforeBack = output.stopCount;
    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();

    expect(output.stopCount, greaterThan(beforeBack));
  });

  testWidgets('backgrounding the app stops the current preview', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final output = RecordingAudioOutput();
    final container = await _pumpScreen(
      tester,
      fixture: fixture,
      audioOutput: output,
    );
    await _openVoiceStep(tester, provider: TtsProviderKind.mimo);
    await tester.tap(find.byTooltip('试听').first);
    await tester.pump();
    await pumpUntil(
      tester,
      () =>
          container
              .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
              .succeededSelection !=
          null,
    );
    final beforePause = output.stopCount;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    expect(output.stopCount, greaterThan(beforePause));
  });

  testWidgets('configured Fish with an empty library blocks next', (
    tester,
  ) async {
    await fixture.fishSettings.save(
      SpaceId.guest(),
      const FishTtsSettings(model: FishTtsModel.s3ProFree),
    );
    await fixture.fishKeys.write(SpaceId.guest(), 'fish-secret');
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      chatDefaultProvider: TtsProviderKind.fish,
    );

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.fish);

    expect(
      find.byKey(const Key('new-conversation-fish-empty')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('multiple Fish voices have no default selection', (tester) async {
    final first = await _configureFish(
      fixture,
      name: '温柔旁白',
      referenceId: 'fish-reference-1',
    );
    final second = await _configureFish(
      fixture,
      name: '低沉旁白',
      referenceId: 'fish-reference-2',
    );
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.fish);

    expect(
      find.byKey(ValueKey<String>('new-conversation-fish-voice-${first.id}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey<String>('new-conversation-fish-voice-${second.id}')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<RadioGroup<FishVoice>>(find.byType(RadioGroup<FishVoice>))
          .groupValue,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('Fish preview does not change the selected voice', (
    tester,
  ) async {
    final voice = await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.fish);
    await tester.tap(
      find.byKey(ValueKey<String>('new-conversation-fish-voice-${voice.id}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('new-conversation-fish-preview-${voice.id}')),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<RadioGroup<FishVoice>>(find.byType(RadioGroup<FishVoice>))
          .groupValue
          ?.id,
      voice.id,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('new voice returned from the library is auto-selected', (
    tester,
  ) async {
    await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    late FishVoice created;
    await _pumpScreen(
      tester,
      fixture: fixture,
      fishVoiceLibraryResult: () async {
        created = await fixture.fishVoices.createVoice(
          space: SpaceId.guest(),
          name: '新添加的声音',
          referenceId: 'fish-reference-new',
        );
        return created.id;
      },
    );

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.fish);
    await tester.tap(find.byKey(const Key('new-conversation-fish-manage')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stub-return-fish-voice-selection')));
    await tester.pumpAndSettle();

    expect(find.text('新添加的声音'), findsOneWidget);
    expect(
      tester
          .widget<RadioGroup<FishVoice>>(find.byType(RadioGroup<FishVoice>))
          .groupValue
          ?.id,
      created.id,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('renaming the selected Fish voice preserves its selection', (
    tester,
  ) async {
    final voice = await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      fishVoiceLibraryResult: () async {
        await fixture.fishVoices.renameVoice(
          space: SpaceId.guest(),
          voiceId: voice.id,
          name: '重命名后的声音',
        );
        return voice.id;
      },
    );

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.fish);
    await tester.tap(
      find.byKey(ValueKey<String>('new-conversation-fish-voice-${voice.id}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-fish-manage')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stub-return-fish-voice-selection')));
    await tester.pumpAndSettle();

    expect(find.text('重命名后的声音'), findsOneWidget);
    expect(
      tester
          .widget<RadioGroup<FishVoice>>(find.byType(RadioGroup<FishVoice>))
          .groupValue
          ?.id,
      voice.id,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('deleting the selected Fish voice clears it and blocks next', (
    tester,
  ) async {
    final voice = await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      fishVoiceLibraryResult: () async {
        await fixture.fishVoices.deleteVoice(
          space: SpaceId.guest(),
          voiceId: voice.id,
        );
        return null;
      },
    );

    await _selectRoleAndContinue(tester);
    await _selectProviderAndContinue(tester, provider: TtsProviderKind.fish);
    await tester.tap(
      find.byKey(ValueKey<String>('new-conversation-fish-voice-${voice.id}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-fish-manage')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stub-return-fish-voice-selection')));
    await tester.pumpAndSettle();

    expect(find.text('还没有 Fish 声音'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('new-conversation-next')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('missing Fish chat default blocks voice selection', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(
      tester,
      fixture: fixture,
      ttsConfigs: const <CloudProviderConfig>[],
      chatDefaultProvider: TtsProviderKind.fish,
    );

    await _selectRoleAndContinue(tester);

    expect(find.textContaining('请先在语音合成设置中选择'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-chat-tts-settings')),
      findsOneWidget,
    );
    expect(await fixture.sessions.listSessions(SpaceId.guest()), isEmpty);
  });

  testWidgets('missing default setup deep-links to voice settings', (
    tester,
  ) async {
    final opened = <Uri>[];
    await fixture.roles.ensureDefaultRole(SpaceId.guest());
    await _pumpScreen(
      tester,
      fixture: fixture,
      ttsConfigs: const <CloudProviderConfig>[],
      chatDefaultProvider: TtsProviderKind.fish,
      onSettingsOpened: opened.add,
    );

    await _selectRoleAndContinue(tester, roleName: '默认语伴');
    await tester.tap(
      find.byKey(const Key('new-conversation-chat-tts-settings')),
    );
    await tester.pumpAndSettle();

    expect(find.text('设置页'), findsOneWidget);
    expect(opened, hasLength(1));
    expect(opened.single.path, '/local-ai/settings/voice');
    expect(opened.single.queryParameters['modality'], 'tts');
  });

  testWidgets('back from voice keeps the selected role', (tester) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    await _selectRoleAndContinue(tester);
    expect(find.text('选择声音'), findsOneWidget);
    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();
    expect(find.text('Mia'), findsOneWidget);
    expect(find.text('留学生室友'), findsNothing);
    expect(find.byType(CircleAvatar), findsNothing);
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      isNotNull,
    );
  });

  testWidgets('configured Fish general chat persists the Fish snapshot', (
    tester,
  ) async {
    await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final opened = <String>[];
    await _pumpScreen(tester, fixture: fixture, onSessionOpened: opened.add);

    await _openModeStep(tester, provider: TtsProviderKind.fish);
    await tester.tap(find.text('普通聊天'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(opened, [session.id]);
    expect(session.mode, LocalChatMode.general);
    expect(session.ttsContext.provider, TtsProviderKind.fish);
    expect(session.ttsContext.fishModel, FishTtsModel.s3ProFree);
    expect(session.ttsContext.fishReferenceId, 'fish-reference-1');
    expect(session.roleSnapshot!.name, 'Mia');
    expect(session.voiceSnapshot.profileName, 'Fish 测试声音');
    expect(session.voiceSnapshot.presetVoiceId, 'fish-reference-1');
  });

  testWidgets('MiMo structured mode expands its form and persists a role', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final opened = <String>[];
    await _pumpScreen(tester, fixture: fixture, onSessionOpened: opened.add);

    await _openModeStep(tester);
    await tester.tap(find.text('结构化聊天'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsNothing);
    expect(find.text('设置结构化对话'), findsOneWidget);
    expect(find.byType(StructuredChatForm), findsOneWidget);
    expect(find.text('开始聊天'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-start-chat')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('start-structured-chat')), findsNothing);

    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(opened, [session.id]);
    expect(session.mode, LocalChatMode.structured);
    expect(session.roleSnapshot!.name, 'Mia');
    expect(session.ttsContext.provider, TtsProviderKind.mimo);
  });

  testWidgets('configured Fish structured chat persists the Fish snapshot', (
    tester,
  ) async {
    await _configureFish(fixture);
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    await _openModeStep(tester, provider: TtsProviderKind.fish);
    await tester.tap(find.text('结构化聊天'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(session.mode, LocalChatMode.structured);
    expect(session.ttsContext.provider, TtsProviderKind.fish);
    expect(session.ttsContext.fishModel, FishTtsModel.s3ProFree);
    expect(session.ttsContext.fishReferenceId, 'fish-reference-1');
    expect(session.roleSnapshot!.name, 'Mia');
    expect(session.voiceSnapshot.profileName, 'Fish 测试声音');
    expect(session.voiceSnapshot.presetVoiceId, 'fish-reference-1');
  });

  testWidgets(
    'structured start shows designing state and keeps the form on failure',
    (tester) async {
      final gate = Completer<StructuredChatScene>();
      designing.designer.gate = gate;
      await designing.roles.createRole(
        SpaceId.guest(),
        _roleDraft('Mia', '留学生室友'),
      );
      // The provider scope disposes this controller when the test ends.
      await _pumpScreen(tester, fixture: designing);
      await _openStructuredStep(tester, roleName: 'Mia');

      await tester.enterText(
        find.byKey(const Key('structured-topic')),
        '在咖啡店点单',
      );
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pump();

      expect(find.text('正在设计场景…'), findsOneWidget);

      // Taps while designing are ignored: no second scene design may start.
      await tester.tap(
        find.byKey(const Key('new-conversation-start-chat')),
        warnIfMissed: false,
      );
      await tester.pump();

      // The synchronous guard stops the second tap before any rebuild can.
      expect(designing.designer.calls, 1);

      gate.completeError(
        const StructuredChatSceneDesignException('场景生成失败，请重试'),
      );
      await tester.pumpAndSettle();

      expect(find.text('场景生成失败，请重试'), findsOneWidget);
      expect(find.text('正在设计场景…'), findsNothing);
      final topicField = tester.widget<TextField>(
        find.byKey(const Key('structured-topic')),
      );
      expect(topicField.controller?.text, '在咖啡店点单');
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('new-conversation-start-chat')),
            )
            .onPressed,
        isNotNull,
      );
      expect(designing.controller.state.sessions, isEmpty);
    },
  );
}
