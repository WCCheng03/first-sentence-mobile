import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/theme.dart';

import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_bootstrap.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_snapshot_repairer.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_chat_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/tts_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_voice_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_migration.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_service_config.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart'
    as mimo_tts;
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_prompt_builder.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/local_ai_home_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/local_chat_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/fish_voice_display.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../support/local_ai_fakes.dart';

Future<void> _waitUntil(bool Function() predicate, {int attempts = 400}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('condition was not reached');
}

Future<void> _chooseMimoStarterRole(WidgetTester tester) async {
  await tester.tap(find.textContaining('学习搭子').last);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('new-conversation-next')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('new-conversation-next')));
  await tester.pumpAndSettle();
}

const TtsExecutionContext _mimoContext = TtsExecutionContext.mimo();

const _flowEnPack = LearningPack(
  id: 'flow.en',
  version: 1,
  title: '流程英语',
  language: LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
  words: [
    LearningWord(
      id: 'flow.daily.hello',
      headword: 'hello',
      senseKey: 'greeting',
      forms: [LearningForm(key: 'base', text: 'hello')],
      definitions: ['你好'],
      questions: [
        LearningQuestion(
          id: 'flow.daily.hello.choice',
          type: LearningQuestionType.choice,
          stem: '“hello”最接近哪个意思？',
          options: ['你好', '再见'],
          answers: ['你好'],
        ),
        LearningQuestion(
          id: 'flow.daily.hello.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use hello every day at ___.',
          formKey: 'base',
          answers: ['hello'],
        ),
        LearningQuestion(
          id: 'flow.daily.hello.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：你好',
          formKey: 'base',
          answers: ['hello'],
        ),
      ],
    ),
    LearningWord(
      id: 'flow.travel.trip',
      headword: 'trip',
      senseKey: 'journey',
      forms: [LearningForm(key: 'base', text: 'trip')],
      definitions: ['旅行'],
      questions: [
        LearningQuestion(
          id: 'flow.travel.trip.choice',
          type: LearningQuestionType.choice,
          stem: '“trip”最接近哪个意思？',
          options: ['旅行', '工作'],
          answers: ['旅行'],
        ),
        LearningQuestion(
          id: 'flow.travel.trip.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I use trip every day at ___.',
          formKey: 'base',
          answers: ['trip'],
        ),
        LearningQuestion(
          id: 'flow.travel.trip.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：旅行',
          formKey: 'base',
          answers: ['trip'],
        ),
      ],
    ),
  ],
);

/// Emits one scripted reply per LLM call: scene design, opening, and each
/// assistant turn share the same fake complete-reply client used by real screens.
final class ScriptedLlmClient implements LlmClient {
  ScriptedLlmClient(this.replies);

  final List<String> replies;
  final List<List<LlmMessage>> requests = [];
  int calls = 0;
  SpaceId? lastSpace;

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    final index = calls++;
    lastSpace = space;
    requests.add(List<LlmMessage>.unmodifiable(messages));
    if (index >= replies.length) {
      throw StateError('unexpected LLM call #$index');
    }
    return replies[index];
  }

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    final index = calls++;
    lastSpace = space;
    requests.add(List<LlmMessage>.unmodifiable(messages));
    if (index >= replies.length) {
      throw StateError('unexpected LLM call #$index');
    }
    yield replies[index];
  }
}

/// Counts TTS calls that would carry a user recording; the assistant pipeline
/// must keep this at zero.
final class _RecordingGuardTts implements TtsSynthesizer {
  _RecordingGuardTts(this._inner);

  final TtsSynthesizer _inner;
  int recordingCalls = 0;

  @override
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) {
    if (cloneSampleBase64 != null) {
      recordingCalls++;
    }
    return _inner.synthesize(
      context: context,
      voice: voice,
      text: text,
      cloneSampleBase64: cloneSampleBase64,
      cancelToken: cancelToken,
    );
  }
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 600; i++) {
    await tester.pump();
    if (condition()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail('condition was not reached');
}

Future<List<LocalMessage>> _waitForSettledMessages(
  WidgetTester tester,
  LocalSessionRepository sessions, {
  required String sessionId,
  required int count,
}) async {
  for (var i = 0; i < 600; i++) {
    final messages = await sessions.listMessages(SpaceId.guest(), sessionId);
    final settled =
        messages.length >= count &&
        messages.every(
          (message) => message.status == LocalMessageStatus.complete,
        );
    if (settled) {
      return messages;
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  final messages = await sessions.listMessages(SpaceId.guest(), sessionId);
  final statusNames = messages.map((message) => message.status.name).toList();
  fail(
    'messages were not settled: expected $count, got ${messages.length}, '
    'statuses $statusNames',
  );
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late LocalVoiceRepository voices;
  late ConversationRoleRepository roles;
  late VoiceAssetRepository assets;
  late LocalSessionRepository sessions;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local-ai-flow-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    voices = LocalVoiceRepository(db);
    roles = ConversationRoleRepository(db);
    assets = VoiceAssetRepository(db, files);
    sessions = LocalSessionRepository(db, files, assets);
  });

  Future<ConversationRoleResolution> defaultRoleResolution(
    SpaceId space,
  ) async {
    final role = await roles.ensureDefaultRole(space);
    return (await roles.resolveRole(space, role.id))!;
  }

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('same role runs on MiMo and Fish with different audio paths', () async {
    final space = SpaceId.guest();
    const sharedPersona = '你是独立书店老板，先接住对方，再给一个具体表达。';
    const audioDirectionMarker = '句尾放轻，不抢话。';
    final role = await roles.createRole(
      space,
      ConversationRoleDraft(
        name: '书店老板',
        tagline: '克制但愿意接话',
        templateId: 'patient_tutor',
        directorPrompt: '【角色】\n书店老板\n$sharedPersona',
        directorFields: const DirectorFields(
          identity: sharedPersona,
          speechHabits: '先回应对方，再给一个具体表达。',
          performance: '保持克制。',
          languagePractice: '用目标语言交流。',
        ),
      ),
    );
    final resolution = (await roles.resolveRole(space, role.id))!;
    final profile = await voices.createProfile(
      space: space,
      name: '克制书店声线',
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: 'mimo_default',
      style: const VoiceStyle(
        emotion: '克制',
        pace: VoicePace.slow,
        customInstruction: '句尾放轻，不抢话。',
      ),
    );
    final mimoVoice = await voices.resolveSelection(
      space,
      VoiceSelection.custom(profile.id),
    );
    final mimoSession = await sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution,
      voice: mimoVoice,
      autoPlay: false,
    );
    final fishSession = await sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'shared-fish-reference',
      ),
      role: resolution,
      autoPlay: false,
    );

    expect(
      mimoSession.roleSnapshot!.toJson(),
      fishSession.roleSnapshot!.toJson(),
    );
    expect(fishSession.voiceSnapshot.profileName, 'Fish Audio');
    expect(fishSession.voiceSnapshot.style.instruction, isNot(contains('克制')));

    final promptBuilder = LocalAiPromptBuilder();
    final mimoMessages = promptBuilder.build(
      session: mimoSession,
      recent: const [],
      currentUserText: '你好。',
    );
    final fishMessages = promptBuilder.build(
      session: fishSession,
      recent: const [],
      currentUserText: '你好。',
    );
    String roleContext(List<LlmMessage> messages) => messages
        .singleWhere((message) => message.content.contains('<role_context>'))
        .content;

    expect(roleContext(mimoMessages), roleContext(fishMessages));
    expect(roleContext(mimoMessages), contains(sharedPersona));

    final secureStore = MemorySecureValueStore({
      MimoKeyStore.storageKey(space): 'mimo-key',
      FishTtsKeyStore.storageKey(space): 'fish-key',
    });
    final mimoAdapter = RecordingAdapter(
      (_) async => ResponseBody.fromString(
        jsonEncode({
          'choices': [
            {
              'message': {
                'audio': {
                  'data': base64Encode([1, 2, 3]),
                },
              },
            },
          ],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      ),
    );
    final fishAudio = Uint8List(417)..setRange(0, 4, [0xff, 0xfb, 0x90, 0x64]);
    final fishAdapter = RecordingAdapter(
      (_) async => ResponseBody.fromBytes(
        fishAudio,
        200,
        headers: {
          Headers.contentTypeHeader: ['audio/mpeg'],
        },
      ),
    );
    final gateway = TtsGateway(
      space: space,
      mimoTts: mimo_tts.MimoTtsClient(Dio()..httpClientAdapter = mimoAdapter),
      fishTts: FishTtsClient(Dio()..httpClientAdapter = fishAdapter),
      mimoKeys: MimoKeyStore(secureStore),
      fishKeys: FishTtsKeyStore(secureStore),
    );
    final audioService = SegmentAudioService(
      space: space,
      tts: gateway,
      assets: assets,
      files: files,
      delay: (_) async {},
    );

    final mimoAudioPath = await audioService.synthesizeAndStore(
      voice: mimoSession.voiceSnapshot,
      sessionId: mimoSession.id,
      messageId: 'mimo-message',
      seq: 1,
      text: '[表演:克制]你好。',
      context: mimoSession.ttsContext,
    );
    final fishAudioPath = await audioService.synthesizeAndStore(
      voice: fishSession.voiceSnapshot,
      sessionId: fishSession.id,
      messageId: 'fish-message',
      seq: 1,
      text: '[happy]你好。',
      context: fishSession.ttsContext,
    );

    expect(await files.resolveRelative(mimoAudioPath), isNotNull);
    expect(await files.resolveRelative(fishAudioPath), isNotNull);
    expect(mimoAdapter.requests, hasLength(1));
    expect(fishAdapter.requests, hasLength(1));

    final mimoBody = mimoAdapter.lastJsonBody;
    final mimoDirectionMessages = (mimoBody['messages'] as List)
        .cast<Map<String, dynamic>>()
        .where((message) => message['role'] == 'user')
        .toList();
    expect(
      mimoDirectionMessages.single['content'],
      allOf(contains('克制'), contains(audioDirectionMarker)),
    );
    expect(jsonEncode(mimoBody), isNot(contains(sharedPersona)));

    final fishRequest = fishAdapter.lastOptions;
    final fishBody = fishAdapter.lastJsonBody;
    expect(fishRequest.headers['model'], FishTtsModel.s3ProFree.wireId);
    expect(fishBody['reference_id'], 'shared-fish-reference');
    expect(fishBody['text'], '[happy]你好。');
    expect(fishBody, isNot(contains('messages')));
    expect(fishBody, isNot(contains('voice')));
    expect(fishBody, isNot(contains('audioDirection')));
    expect(jsonEncode(fishBody), isNot(contains(audioDirectionMarker)));
    expect(jsonEncode(fishBody), isNot(contains(sharedPersona)));
  });

  test('snapshot repair seeds a legacy Fish voice only once', () async {
    final space = SpaceId.guest();
    await db
        .into(db.ttsSettings)
        .insert(
          app_db.TtsSettingsCompanion.insert(
            spaceId: space.value,
            fishReferenceId: const Value('legacy-ref'),
            updatedAt: DateTime.utc(2026, 12, 5),
          ),
        );
    final fishVoices = FishVoiceRepository(db);
    final repairer = LocalAiSnapshotRepairer(
      voices: voices,
      roles: roles,
      fishVoices: fishVoices,
      fishSettings: FishTtsSettingsRepository(db),
    );

    await repairer.repairAfterImport({
      SnapshotSection.aiServices,
    }, sourceLackedFishVoicesTable: true);
    await repairer.repairAfterImport({
      SnapshotSection.aiServices,
    }, sourceLackedFishVoicesTable: true);

    final repaired = await fishVoices.listVoices(space);
    expect(repaired, hasLength(1));
    expect(repaired.single.name, '默认 Fish 声音');
    expect(repaired.single.referenceId, 'legacy-ref');
  });

  testWidgets('local AI home is fixed to the guest space', (tester) async {
    await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.structured,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await defaultRoleResolution(SpaceId.guest()),
      voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
      languageCode: 'en',
      languageName: 'English',
      level: 'A1',
      topic: 'Guest topic',
      autoPlay: true,
    );
    await sessions.createSession(
      space: SpaceId.forUser(7),
      mode: LocalChatMode.structured,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await defaultRoleResolution(SpaceId.forUser(7)),
      voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
      languageCode: 'en',
      languageName: 'English',
      level: 'A1',
      topic: 'Account topic',
      autoPlay: true,
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        localAiFileStoreProvider.overrideWithValue(files),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(spaceIdProvider), SpaceId.guest());

    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const LocalAiHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('对话 1'), findsOneWidget);
    expect(find.text('Account topic'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'persisted MiMo and Fish history opens chats with provider indicators',
    (tester) async {
      final role = await defaultRoleResolution(SpaceId.guest());
      final mimo = await sessions.createSession(
        space: SpaceId.guest(),
        mode: LocalChatMode.general,
        ttsContext: const TtsExecutionContext.mimo(),
        role: role,
        voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
        autoPlay: true,
      );
      final fish = await sessions.createSession(
        space: SpaceId.guest(),
        mode: LocalChatMode.general,
        ttsContext: const TtsExecutionContext.fish(
          model: FishTtsModel.s3ProFree,
          referenceId: 'fish-reference',
        ),
        role: role,
        autoPlay: true,
      );
      final router = GoRouter(
        initialLocation: '/local-ai',
        routes: [
          GoRoute(
            path: '/local-ai',
            builder: (_, __) => const LocalAiHomeScreen(),
          ),
          GoRoute(
            path: '/local-ai/conversation',
            builder: (_, state) => LocalChatScreen(
              sessionId: state.uri.queryParameters['sessionId']!,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      tester.view.physicalSize = const Size(1000, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final secure = MemorySecureValueStore();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          localAiFileStoreProvider.overrideWithValue(files),
          secureValueStoreProvider.overrideWithValue(secure),
          llmTextReadinessProvider(SpaceId.guest())
              .overrideWith((ref) async => LlmTextReadiness.ready),
          mimoTtsClientProvider.overrideWithValue(FakeTtsSynthesizer([])),
          audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
          mimoAsrClientProvider.overrideWithValue(FakeSpeechTranscriber()),
          voiceRecorderProvider.overrideWithValue(FakeVoiceRecorder()),
          learningBootstrapProvider.overrideWith((ref) async {}),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            theme: buildAppTheme(),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(Key('history-provider-badge-${mimo.id}')),
          matching: find.text('MiMo'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(Key('history-provider-badge-${fish.id}')),
          matching: find.text('Fish Audio · fish-ref…'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text(fish.title));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('chat-provider-badge')),
          matching: find.text('Fish Audio · fish-ref…'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('chat-fish-boundary')), findsNothing);
      expect(find.textContaining('Fish Audio 使用已保存的参考音频'), findsNothing);
      expect(find.textContaining('默认语伴 · 陪你练表达，也把话题聊开'), findsOneWidget);
    },
  );

  test(
    'named Fish voices keep two session histories after rename and delete',
    () async {
      final space = SpaceId.guest();
      final fishVoices = FishVoiceRepository(db);
      final home = LocalAiHomeController(
        space: space,
        sessions: sessions,
        roles: roles,
        voices: voices,
        fishVoices: fishVoices,
        assets: assets,
      );
      addTearDown(home.dispose);
      await home.load();
      final role = await roles.ensureDefaultRole(space);
      final morning = await fishVoices.createVoice(
        space: space,
        name: '清晨英语',
        referenceId: 'fish-ref-morning',
      );
      final evening = await fishVoices.createVoice(
        space: space,
        name: '晚间英语',
        referenceId: 'fish-ref-evening',
      );

      final morningSessionId = await home.createGeneralChat(
        ttsContext: const TtsExecutionContext.fish(
          model: FishTtsModel.s3ProFree,
          referenceId: 'fish-ref-morning',
        ),
        roleId: role.id,
        fishVoiceId: morning.id,
      );
      final eveningSessionId = await home.createGeneralChat(
        ttsContext: const TtsExecutionContext.fish(
          model: FishTtsModel.s3ProFree,
          referenceId: 'fish-ref-evening',
        ),
        roleId: role.id,
        fishVoiceId: evening.id,
      );

      expect(morningSessionId, isNot(eveningSessionId));
      final originalMorning = await sessions.getSession(
        space,
        morningSessionId,
      );
      final originalEvening = await sessions.getSession(
        space,
        eveningSessionId,
      );
      expect(originalMorning!.ttsContext.fishReferenceId, morning.referenceId);
      expect(originalMorning.voiceSnapshot.profileName, '清晨英语');
      expect(originalEvening!.ttsContext.fishReferenceId, evening.referenceId);
      expect(originalEvening.voiceSnapshot.profileName, '晚间英语');
      final morningLabel = fishProviderDisplayLabel(originalMorning);
      final eveningLabel = fishProviderDisplayLabel(originalEvening);

      await fishVoices.deleteVoice(space: space, voiceId: morning.id);
      await fishVoices.renameVoice(
        space: space,
        voiceId: evening.id,
        name: '商务英语',
      );
      await home.load();

      final persistedMorning = await sessions.getSession(
        space,
        morningSessionId,
      );
      final persistedEvening = await sessions.getSession(
        space,
        eveningSessionId,
      );
      expect(persistedMorning!.ttsContext.fishReferenceId, 'fish-ref-morning');
      expect(persistedMorning.voiceSnapshot.profileName, '清晨英语');
      expect(persistedEvening!.ttsContext.fishReferenceId, 'fish-ref-evening');
      expect(persistedEvening.voiceSnapshot.profileName, '晚间英语');
      expect(fishProviderDisplayLabel(persistedMorning), morningLabel);
      expect(fishProviderDisplayLabel(persistedEvening), eveningLabel);
      expect(morningLabel, 'Fish Audio · 清晨英语');
      expect(eveningLabel, 'Fish Audio · 晚间英语');
      expect(
        home.state.sessions.map((session) => session.id),
        containsAll([morningSessionId, eveningSessionId]),
      );
      expect(await fishVoices.listVoices(space), hasLength(1));
    },
  );
  test('guest chats, caches audio and reopens persistent history', () async {
    final home = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: FishVoiceRepository(db),
      assets: assets,
    );
    addTearDown(home.dispose);
    await home.load();
    final sessionId = await home.createGeneralChat(
      ttsContext: _mimoContext,
      roleId: (await defaultRoleResolution(SpaceId.guest())).role.id,
    );

    final llm = ControllableLlmClient();
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([1, 2, 3]),
      Uint8List.fromList([4, 5, 6]),
    ]);
    final output = RecordingAudioOutput();
    final chat = LocalChatController(
      space: SpaceId.guest(),
      sessionId: sessionId,
      sessions: sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: tts,
        assets: assets,
        files: files,
        delay: (_) async {},
      ),
      files: files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    addTearDown(chat.dispose);
    await chat.load();

    final sending = chat.send('你好');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('你好。很高兴认识你。');
    await sending;

    expect(chat.state.messages.last.text, '你好。很高兴认识你。');
    expect(chat.state.messages.last.status, LocalMessageStatus.complete);
    expect(tts.texts, ['你好。', '很高兴认识你。']);
    await _waitUntil(() => output.paths.length == 2);

    final assistantId = chat.state.messages.last.id;
    final cached = await sessions.listAudioSegments(
      SpaceId.guest(),
      assistantId,
    );
    expect(cached, hasLength(2));
    expect(
      cached.map((segment) => segment.status),
      everyElement(LocalAudioStatus.ready),
    );
    expect(await files.listFilesUnder('spaces/guest/sessions'), hasLength(2));

    final reopened = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: FishVoiceRepository(db),
      assets: assets,
    );
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.state.sessions.single.id, sessionId);
    expect(reopened.state.sessions.single.title, '对话 1');
    final storedMessages = await sessions.listMessages(
      SpaceId.guest(),
      sessionId,
    );
    expect(storedMessages.last.status, LocalMessageStatus.complete);
    expect(storedMessages.last.text, contains('很高兴认识你'));
  });

  test('missing text model points the chat back to service settings', () async {
    final home = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: FishVoiceRepository(db),
      assets: assets,
    );
    addTearDown(home.dispose);
    await home.load();
    final sessionId = await home.createGeneralChat(
      ttsContext: _mimoContext,
      roleId: (await defaultRoleResolution(SpaceId.guest())).role.id,
    );
    final llm = ThrowingLlmClient(
      const LlmException(LlmFailureKind.configuration),
    );
    final chat = LocalChatController(
      space: SpaceId.guest(),
      sessionId: sessionId,
      sessions: sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: assets,
        files: files,
      ),
      files: files,
      incrementalPlayback: IncrementalPlaybackQueue(RecordingAudioOutput()),
      playbackQueue: AudioPlaybackQueue(RecordingAudioOutput()),
    );
    addTearDown(chat.dispose);
    await chat.load();

    await chat.send('Hello');

    expect(chat.state.errorCode, 'configuration');
    expect(chat.state.errorMessage, contains('AI 服务设置'));
    expect(
      chat.state.messages.where((message) => message.role == 'assistant'),
      isEmpty,
    );
    expect(llm.calls, 1);
  });

  test('auto-play caches, replay plays, and deletion removes audio', () async {
    final keyStore = MimoKeyStore(MemorySecureValueStore());
    await keyStore.write(SpaceId.guest(), 'test-key');
    final home = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: FishVoiceRepository(db),
      assets: assets,
    );
    addTearDown(home.dispose);
    await home.load();
    final sessionId = await home.createGeneralChat(
      ttsContext: _mimoContext,
      roleId: (await defaultRoleResolution(SpaceId.guest())).role.id,
    );

    final llm = ControllableLlmClient();
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([7, 8, 9]),
    ]);
    final output = RecordingAudioOutput();
    final chat = LocalChatController(
      space: SpaceId.guest(),
      sessionId: sessionId,
      sessions: sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: tts,
        assets: assets,
        files: files,
        delay: (_) async {},
      ),
      files: files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    addTearDown(chat.dispose);
    await chat.load();

    final sending = chat.send('Cache this.');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Cached reply.');
    await llm.close();
    await sending;

    expect(output.paths, hasLength(1));
    expect(tts.calls, 1);
    expect(await files.listFilesUnder('spaces/guest/sessions'), hasLength(1));

    final assistantId = chat.state.messages.last.id;
    await chat.replayMessage(assistantId);
    expect(output.paths, hasLength(2));
    expect(tts.calls, 1);

    await home.deleteSession(sessionId);
    expect(home.state.sessions, isEmpty);
    expect(await files.listFilesUnder('spaces/guest/sessions'), isEmpty);
  });

  test(
    'structured scene confirmation persists and title syncs on reopen',
    () async {
      final keyStore = MimoKeyStore(MemorySecureValueStore());
      await keyStore.write(SpaceId.guest(), 'test-key');
      const scene = StructuredChatScene(
        situation: '你刚到一家咖啡店，想点一杯拿铁。',
        assistantRole: '咖啡店店员',
        userRole: '顾客',
        goal: '完成点单并询问推荐',
        openingParty: StructuredChatOpeningParty.user,
        userOpeningHint: '先向店员问好，然后点一杯拿铁。',
      );
      final session = await sessions.createSession(
        space: SpaceId.guest(),
        mode: LocalChatMode.structured,
        ttsContext: const TtsExecutionContext.mimo(),
        role: await defaultRoleResolution(SpaceId.guest()),
        voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
        languageName: '英语',
        level: 'B1',
        topic: '点咖啡',
        scene: scene,
        autoPlay: true,
      );
      LocalChatController buildChat() => LocalChatController(
        space: SpaceId.guest(),
        sessionId: session.id,
        sessions: sessions,
        llm: ControllableLlmClient(),
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: assets,
          files: files,
          delay: (_) async {},
        ),
        files: files,
        incrementalPlayback: IncrementalPlaybackQueue(RecordingAudioOutput()),
        playbackQueue: AudioPlaybackQueue(RecordingAudioOutput()),
      );
      final chat = buildChat();
      addTearDown(chat.dispose);
      await chat.load();
      expect(chat.state.canCompose, isFalse);

      await chat.confirmSceneAndStart();

      expect(chat.state.canCompose, isTrue);
      final confirmed = await sessions.getSession(SpaceId.guest(), session.id);
      expect(confirmed!.sceneConfirmedAt, isNotNull);

      await sessions.renameSession(
        space: SpaceId.guest(),
        sessionId: session.id,
        title: '咖啡店练习',
      );
      final reopened = buildChat();
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.state.session!.title, '咖啡店练习');
      expect(reopened.state.canCompose, isTrue);
    },
  );
  test(
    'bootstrap recovers streaming text and missing audio before history',
    () async {
      final session = await sessions.createSession(
        space: SpaceId.guest(),
        mode: LocalChatMode.general,
        ttsContext: const TtsExecutionContext.mimo(),
        role: await defaultRoleResolution(SpaceId.guest()),
        voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
        autoPlay: true,
      );
      final assistant = await sessions.startAssistantMessage(
        SpaceId.guest(),
        session.id,
      );
      await sessions.updateAssistantMessage(
        space: SpaceId.guest(),
        messageId: assistant.id,
        text: 'Partial answer',
        status: LocalMessageStatus.streaming,
      );
      await sessions.ensureAudioSegment(
        space: SpaceId.guest(),
        sessionId: session.id,
        messageId: assistant.id,
        seq: 1,
        text: 'Partial answer',
      );
      final bootstrap = LocalAiBootstrap(
        database: db,
        sessions: sessions,
        files: files,
        migration: ConversationRoleMigrationService(
          database: db,
          roles: ConversationRoleRepository(db),
        ),
        voiceMigration: ConversationRoleVoiceMigrationService(
          database: db,
          files: files,
        ),
      );

      final report = await bootstrap.run();

      expect(report.interruptedMessages, 1);
      expect(report.missingAudioSegments, 1);
      final messages = await sessions.listMessages(SpaceId.guest(), session.id);
      final audio = await sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      );
      expect(messages.single.status, LocalMessageStatus.interrupted);
      expect(audio.single.status, LocalAudioStatus.missing);
      final second = await bootstrap.run();
      expect(second.interruptedMessages, 0);
      expect(second.missingAudioSegments, 0);
    },
  );
  test(
    'bootstrap migrates the legacy mimo key and chat keeps working',
    () async {
      final secure = MemorySecureValueStore()
        ..values['mimo_api_key:guest'] = 'legacy-key';
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          localAiFileStoreProvider.overrideWithValue(files),
          secureValueStoreProvider.overrideWithValue(secure),
        ],
      );
      addTearDown(container.dispose);

      await container.read(localAiBootstrapProvider.future);

      final repository = LlmProviderRepository(db);
      final profiles = await repository.listProfiles(SpaceId.guest());
      expect(profiles.map((profile) => profile.id), [
        migrationProfileId(SpaceId.guest()),
      ]);
      expect(profiles.single.displayName, 'MiMo（迁移）');
      expect(profiles.single.modelId, mimoLegacyModel);
      expect(
        (await repository.activeProfile(SpaceId.guest()))?.id,
        profiles.single.id,
      );
      expect(secure.values['mimo_voice_api_key:guest'], 'legacy-key');
      expect(secure.values.containsKey('mimo_api_key:guest'), isFalse);

      // The existing text controllers still read the voice key location, so the
      // migrated key keeps the current chat usable until they switch providers.
      final home = LocalAiHomeController(
        space: SpaceId.guest(),
        sessions: sessions,
        roles: roles,
        voices: voices,
        fishVoices: FishVoiceRepository(db),
        assets: assets,
      );
      addTearDown(home.dispose);
      await home.load();
      final sessionId = await home.createGeneralChat(
        ttsContext: _mimoContext,
        roleId: (await defaultRoleResolution(SpaceId.guest())).role.id,
      );
      final llm = ControllableLlmClient();
      final chat = LocalChatController(
        space: SpaceId.guest(),
        sessionId: sessionId,
        sessions: sessions,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: assets,
          files: files,
        ),
        files: files,
        incrementalPlayback: IncrementalPlaybackQueue(RecordingAudioOutput()),
        playbackQueue: AudioPlaybackQueue(RecordingAudioOutput()),
      );
      addTearDown(chat.dispose);
      await chat.load();

      final sending = chat.send('你好');
      await _waitUntil(() => llm.hasPendingReply);
      // The migrated key is no longer handed to the text client: it lives in
      // the provider profile and the client resolves it per request.
      expect(llm.lastSpace, SpaceId.guest());
      llm.complete('你好。');
      await llm.close();
      await sending;

      expect(chat.state.messages.last.text, '你好。');
      expect(chat.state.messages.last.status, LocalMessageStatus.complete);
    },
  );
  testWidgets('convert-to-text delivery sends a plain typed message without '
      'recording artifacts', (tester) async {
    final keyStore = MimoKeyStore(MemorySecureValueStore());
    await keyStore.write(SpaceId.guest(), 'key-123');
    final session = await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await defaultRoleResolution(SpaceId.guest()),
      voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
      autoPlay: true,
    );
    final llm = ControllableLlmClient();
    final output = RecordingAudioOutput();
    final incremental = IncrementalPlaybackQueue(output);
    final replay = AudioPlaybackQueue(output);
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: session.id,
      sessions: sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer(
          List.filled(4, Uint8List.fromList([1]), growable: false),
        ),
        assets: assets,
        files: files,
        delay: (_) async {},
      ),
      files: files,
      incrementalPlayback: incremental,
      playbackQueue: replay,
    );
    await tester.runAsync(controller.load);
    final recorder = FakeVoiceRecorder();
    final transcriber = FakeSpeechTranscriber(result: 'Hello by voice');
    final voiceController = VoiceInputController(
      space: SpaceId.guest(),
      languageCode: null,
      recorder: recorder,
      resolver: legacyVoiceAsrResolver(
        space: SpaceId.guest(),
        keyStore: keyStore,
        transcriber: transcriber,
      ),
      consentStore: consentedLegacyVoiceConsentStore(space: SpaceId.guest()),
      minimumDuration: Duration.zero,
    );

    final args = (space: SpaceId.guest(), sessionId: session.id);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          spaceIdProvider.overrideWithValue(SpaceId.guest()),
          llmTextReadinessProvider.overrideWith(
            (ref, space) async => LlmTextReadiness.ready,
          ),
          localChatControllerProvider(args).overrideWith((ref) => controller),
          incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
          audioPlaybackQueueProvider.overrideWith((ref) => replay),
          voiceInputControllerProvider((
            space: SpaceId.guest(),
            languageCode: null,
          )).overrideWith((ref) => voiceController),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: LocalChatScreen(sessionId: session.id, space: SpaceId.guest()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Switch to voice mode, then drag to the convert-to-text zone.
    await tester.tap(find.byKey(const Key('chat-mode-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('chat-text-input')), findsNothing);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('hold-to-talk'))),
    );
    await tester.pump();
    await gesture.moveTo(
      tester.getCenter(find.byKey(const Key('recording-text-zone'))),
    );
    await tester.pump();
    await gesture.up();
    await tester.pump();

    for (var i = 0; i < 200; i++) {
      await tester.pump();
      if (controller.state.messages.any((message) => message.role == 'user')) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(
      controller.state.messages.any((message) => message.role == 'user'),
      isTrue,
    );

    final messages = await sessions.listMessages(SpaceId.guest(), session.id);
    final user = messages.singleWhere((message) => message.role == 'user');
    expect(user.inputMode, LocalMessageInputMode.text);
    expect(user.voiceDurationMs, isNull);
    expect(user.text, 'Hello by voice');
    expect(await sessions.listAudioSegments(SpaceId.guest(), user.id), isEmpty);
    final assistant = messages.singleWhere(
      (message) => message.role == 'assistant',
    );
    expect(
      await sessions.listAudioSegments(SpaceId.guest(), assistant.id),
      isEmpty,
    );
    final recordingFiles = await tester.runAsync(() async {
      final found = <File>[];
      await for (final entity in root.list(recursive: true)) {
        if (entity is File &&
            entity.uri.pathSegments.last.startsWith('recording')) {
          found.add(entity);
        }
      }
      return found;
    });
    expect(recordingFiles, isEmpty);
    expect(llm.hasPendingReply, isTrue);
  });

  testWidgets(
    'structured learning flow covers scene, voice zones, replay, rename '
    'and shared numbering',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final keyStore = MimoKeyStore(MemorySecureValueStore());
      await keyStore.write(SpaceId.guest(), 'test-key');
      final secureStore = MemorySecureValueStore();
      final llmKeys = LlmProviderKeyStore(secureStore);
      final textProfile = await LlmProviderRepository(db).createProfile(
        SpaceId.guest(),
        const LlmProfileInput(
          displayName: 'OpenAI',
          protocol: LlmProtocol.openAiChatCompletions,
          baseUrl: 'https://api.openai.com/v1',
          endpointPath: 'chat/completions',
          modelId: 'gpt-4o-mini',
        ),
      );
      await llmKeys.write(SpaceId.guest(), textProfile.id, 'test-key');
      await LearningLibraryRepository(db).applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(
            exportedAt: DateTime.utc(2026, 10, 24, 8),
            packs: const [_flowEnPack],
          ),
        ),
      );

      const sceneJson = <String, dynamic>{
        'situation': '你刚到一家咖啡店，想点一杯拿铁。',
        'assistantRole': '咖啡店店员',
        'userRole': '顾客',
        'goal': '完成点单并询问推荐',
        'openingParty': 'assistant',
        'userOpeningHint': null,
      };
      final llm = ScriptedLlmClient([
        jsonEncode(sceneJson),
        '您好，欢迎光临！请问想喝点什么？',
        '是的，今天阳光很好。',
        '好的，一杯拿铁马上来。',
        '好的，这是菜单。',
      ]);
      final tts = FakeGatewayTtsSynthesizer(
        List.filled(16, Uint8List.fromList([1, 2, 3]), growable: false),
      );
      final guardTts = _RecordingGuardTts(tts);
      final output = RecordingAudioOutput();
      final recorder = FakeVoiceRecorder();
      final transcriber = FakeSpeechTranscriber(result: '你好，我想点咖啡。');

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          localAiFileStoreProvider.overrideWithValue(files),
          secureValueStoreProvider.overrideWithValue(secureStore),
          mimoKeyStoreProvider.overrideWithValue(keyStore),
          llmClientProvider.overrideWithValue(llm),
          cloudLlmSnapshotProvider(SpaceId.guest())
              .overrideWith((ref) async => null),
          cloudTtsConfigsProvider(SpaceId.guest()).overrideWith(
            (ref) async => [CloudBuiltInConfigs.mimoTts(SpaceId.guest())],
          ),
          cloudChatTtsConfigProvider(SpaceId.guest()).overrideWith(
            (ref) async => CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
          ),
          cloudChatTtsSnapshotProvider(SpaceId.guest()).overrideWith(
            (ref) async => CloudEngineSnapshot.fromConfig(
              CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
            ),
          ),
          ttsGatewayProvider(SpaceId.guest()).overrideWithValue(guardTts),
          mimoAsrClientProvider.overrideWithValue(transcriber),
          voiceRecorderProvider.overrideWithValue(recorder),
          audioOutputProvider.overrideWithValue(output),
          voiceInputControllerProvider.overrideWith((ref, args) {
            return VoiceInputController(
              space: args.space,
              languageCode: args.languageCode,
              recorder: recorder,
              resolver: legacyVoiceAsrResolver(
                space: args.space,
                keyStore: ref.watch(mimoKeyStoreProvider),
                transcriber: transcriber,
              ),
              consentStore: consentedLegacyVoiceConsentStore(space: args.space),
              minimumDuration: Duration.zero,
            );
          }),
          learningBootstrapProvider.overrideWith((ref) async {}),
          localAiBootstrapProvider.overrideWith(
            (ref) async => const LocalRecoveryReport(
              interruptedMessages: 0,
              missingAudioSegments: 0,
              removedOrphanFiles: 0,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await CloudCredentialStore(
        db,
        secureStore: secureStore,
      ).write(CloudBuiltInConfigs.mimoTts(SpaceId.guest()), 'test-key');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const FirstSentenceApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Learning-backed structured options come from the imported library.
      await tester.tap(find.text('AI 对话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ai-home-start-new')));
      await tester.pumpAndSettle();
      expect(find.text('这次和谁聊？'), findsOneWidget);
      await _chooseMimoStarterRole(tester);
      await tester.tap(find.text('结构化聊天'));
      await tester.pumpAndSettle();
      expect(find.text('下一步'), findsNothing);
      expect(find.text('英语'), findsWidgets);
      await tester.enterText(
        find.byKey(const Key('structured-topic')),
        '在咖啡店点单',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();

      final listed = await sessions.listSessions(SpaceId.guest());
      expect(listed, hasLength(1));
      final structured = listed.single;
      expect(structured.title, '对话 1');
      expect(structured.mode, LocalChatMode.structured);
      expect(
        structured.scene!.openingParty,
        StructuredChatOpeningParty.assistant,
      );
      expect(
        structured.scene!.assistantRole,
        '${structured.roleSnapshot!.name}（场景身份：咖啡店店员）',
      );
      expect(llm.requests.first, hasLength(2));
      expect(
        llm.requests.first.last.content,
        contains(structured.roleSnapshot!.name),
      );
      expect(
        llm.requests.first.last.content,
        contains(structured.roleSnapshot!.directorPrompt),
      );

      // Scene card confirms and the assistant opens the conversation.
      expect(find.byKey(const Key('structured-scene-card')), findsOneWidget);
      expect(find.text('你刚到一家咖啡店，想点一杯拿铁。'), findsOneWidget);
      expect(
        find.text('${structured.roleSnapshot!.name}（场景身份：咖啡店店员）'),
        findsOneWidget,
      );
      expect(find.text('AI 先开口'), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-scene')));
      await _pumpUntil(
        tester,
        () => find.textContaining('您好，欢迎光临').evaluate().isNotEmpty,
      );

      var messages = await _waitForSettledMessages(
        tester,
        sessions,
        sessionId: structured.id,
        count: 1,
      );
      expect(messages.single.role, 'assistant');
      expect(messages.single.status, LocalMessageStatus.complete);
      expect(llm.calls, 2);
      expect(tts.calls, greaterThan(0));

      // A typed message runs through the same streaming + TTS pipeline.
      await tester.enterText(
        find.byKey(const Key('chat-text-input')),
        '今天天气不错。',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('chat-send')));
      messages = await _waitForSettledMessages(
        tester,
        sessions,
        sessionId: structured.id,
        count: 3,
      );
      expect(messages[1].role, 'user');
      expect(messages[1].inputMode, LocalMessageInputMode.text);
      expect(messages[2].text, '是的，今天阳光很好。');

      // Voice-zone release sends a replayable voice bubble.
      await tester.tap(find.byKey(const Key('chat-mode-toggle')));
      await tester.pump();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('hold-to-talk'))),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      await gesture.up();
      messages = await _waitForSettledMessages(
        tester,
        sessions,
        sessionId: structured.id,
        count: 5,
      );
      final voiceMessage = messages[3];
      expect(voiceMessage.role, 'user');
      expect(voiceMessage.inputMode, LocalMessageInputMode.voice);
      expect(voiceMessage.text, '你好，我想点咖啡。');
      expect(voiceMessage.voiceDurationMs, greaterThan(0));
      expect(messages[4].text, '好的，一杯拿铁马上来。');
      expect(transcriber.calls, 1);

      // Replaying the bubble plays the original recording, never TTS.
      final ttsCallsBeforeReplay = tts.calls;
      final pathsBeforeReplay = output.paths.length;
      await tester.tap(find.byTooltip('播放录音'));
      await _pumpUntil(tester, () => output.paths.length > pathsBeforeReplay);
      expect(tts.calls, ttsCallsBeforeReplay);

      // Cancel zone discards the capture without ASR or a message row.
      final cancelGesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('hold-to-talk'))),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      await cancelGesture.moveTo(
        tester.getCenter(find.byKey(const Key('recording-cancel-zone'))),
      );
      await tester.pump();
      await cancelGesture.up();
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      // The null-language voice controller instance is disposed once the
      // session's language loads, which also cancels the shared fake recorder.
      expect(recorder.cancelCalls, greaterThanOrEqualTo(1));
      expect(transcriber.calls, 1);
      expect(
        await sessions.listMessages(SpaceId.guest(), structured.id),
        hasLength(5),
      );

      // Convert-to-text zone sends a plain typed message with no recording.
      transcriber.result = '请先给我看看菜单。';
      final convertGesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('hold-to-talk'))),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      await convertGesture.moveTo(
        tester.getCenter(find.byKey(const Key('recording-text-zone'))),
      );
      await tester.pump();
      await convertGesture.up();
      messages = await _waitForSettledMessages(
        tester,
        sessions,
        sessionId: structured.id,
        count: 7,
      );
      final convertMessage = messages[5];
      expect(convertMessage.inputMode, LocalMessageInputMode.text);
      expect(convertMessage.voiceDurationMs, isNull);
      expect(convertMessage.text, '请先给我看看菜单。');
      expect(messages[6].text, '好的，这是菜单。');
      expect(
        await sessions.listAudioSegments(SpaceId.guest(), convertMessage.id),
        isEmpty,
      );

      expect(llm.calls, 5);
      expect(transcriber.calls, 2);
      expect(tts.texts, isNotEmpty);
      expect(tts.texts, everyElement(isNot('你好，我想点咖啡。')));
      // expect(recordingCalls, 0): the user recording never reaches TTS.
      expect(guardTts.recordingCalls, 0);

      // Rename from history, then verify shared numbering across modes.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('对话 1'), findsOneWidget);

      await tester.tap(find.byKey(Key('history-more-${structured.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('history-rename-${structured.id}')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '咖啡店练习',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('咖啡店练习'), findsOneWidget);

      await tester.tap(find.byKey(const Key('ai-home-start-new')));
      await tester.pumpAndSettle();
      expect(find.text('这次和谁聊？'), findsOneWidget);
      await _chooseMimoStarterRole(tester);
      await tester.tap(find.text('普通聊天'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pumpAndSettle();
      expect(find.text('对话 2'), findsOneWidget);
      expect(find.text('普通聊天'), findsOneWidget);
      final general = (await sessions.listSessions(SpaceId.guest()))
          .singleWhere((session) => session.mode == LocalChatMode.general);
      expect(general.title, '对话 2');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('咖啡店练习'), findsOneWidget);
      expect(find.text('对话 2'), findsOneWidget);
      expect(find.text('结构化'), findsOneWidget);
      expect(find.text('普通聊天'), findsOneWidget);
    },
  );

  test('voice remains on MimoKeyStore after text switch', () async {
    final voiceKeys = MimoKeyStore(MemorySecureValueStore());
    final llmKeys = LlmProviderKeyStore(MemorySecureValueStore());
    final repo = LlmProviderRepository(db);

    await voiceKeys.write(SpaceId.guest(), 'voice-secret');
    await repo.createProfile(
      SpaceId.guest(),
      const LlmProfileInput(
        displayName: 'OpenAI',
        protocol: LlmProtocol.openAiChatCompletions,
        baseUrl: 'https://api.openai.com/v1',
        endpointPath: 'chat/completions',
        modelId: 'gpt-4o-mini',
      ),
    );

    expect(await voiceKeys.read(SpaceId.guest()), 'voice-secret');
    expect(
      await llmKeys.read(
        SpaceId.guest(),
        (await repo.activeProfile(SpaceId.guest()))!.id,
      ),
      isNull,
    );
  });
}
