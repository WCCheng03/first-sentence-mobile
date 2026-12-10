import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_chat_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/local_chat_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/local_message_bubble.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_message_bubble.dart';

import '../../../support/local_ai_fakes.dart';

LocalMessage _message({
  required String role,
  required String text,
  required LocalMessageStatus status,
}) {
  final now = DateTime.utc(2026, 10, 20);
  return LocalMessage(
    id: 'm',
    sessionId: 's',
    spaceId: SpaceId.guest(),
    seq: 1,
    role: role,
    text: text,
    status: status,
    createdAt: now,
    updatedAt: now,
  );
}

const _assistantFirstScene = StructuredChatScene(
  situation: '你刚到一家咖啡店，想点一杯拿铁。',
  assistantRole: '咖啡店店员',
  userRole: '顾客',
  goal: '完成点单并询问推荐',
  openingParty: StructuredChatOpeningParty.assistant,
);

const _userFirstScene = StructuredChatScene(
  situation: '你刚到一家咖啡店，想点一杯拿铁。',
  assistantRole: '咖啡店店员',
  userRole: '顾客',
  goal: '完成点单并询问推荐',
  openingParty: StructuredChatOpeningParty.user,
  userOpeningHint: '先向店员问好，然后点一杯拿铁。',
);

late _ChatScreenFixture _fixture;

final class _ScreenHarness {
  _ScreenHarness({required this.llm, required this.controller});

  final ControllableLlmClient llm;
  final LocalChatController controller;
}

final class _ChatScreenFixture {
  _ChatScreenFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.roles,
    required this.assets,
    required this.sessions,
    required this.session,
  });

  static Future<_ChatScreenFixture> create() async {
    final root = await Directory.systemTemp.createTemp('local-chat-screen-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final roles = ConversationRoleRepository(db);
    final assets = VoiceAssetRepository(db, files);
    final sessions = LocalSessionRepository(db, files, assets);
    final defaultRole = await roles.ensureDefaultRole(SpaceId.guest());
    final resolution = await roles.resolveRole(SpaceId.guest(), defaultRole.id);
    final session = await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
      autoPlay: true,
    );
    return _ChatScreenFixture(
      root: root,
      db: db,
      files: files,
      roles: roles,
      assets: assets,
      sessions: sessions,
      session: session,
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final ConversationRoleRepository roles;
  final VoiceAssetRepository assets;
  final LocalSessionRepository sessions;
  final LocalSession session;

  Future<ConversationRoleResolution> defaultRoleResolution(
    SpaceId space,
  ) async {
    final role = await roles.ensureDefaultRole(space);
    return (await roles.resolveRole(space, role.id))!;
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

final class _FlakyLoadRepository extends LocalSessionRepository {
  _FlakyLoadRepository(super.database, super.files, super.assets);

  bool failGetSession = true;

  @override
  Future<LocalSession?> getSession(SpaceId space, String sessionId) async {
    if (failGetSession) {
      throw StateError('injected session read failure');
    }
    return super.getSession(space, sessionId);
  }
}

Future<LocalSession> _createSceneSession(StructuredChatScene scene) async {
  final space = SpaceId.guest();
  return _fixture.sessions.createSession(
    space: space,
    mode: LocalChatMode.structured,
    ttsContext: const TtsExecutionContext.mimo(),
    role: await _fixture.defaultRoleResolution(space),
    voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
    languageName: '英语',
    level: 'B1',
    topic: '点咖啡',
    scene: scene,
    autoPlay: true,
  );
}

Future<LocalSession> _createFishGeneralSession({
  String referenceId = 'fish-reference',
  String? voiceName,
}) async {
  final space = SpaceId.guest();
  final fishVoice = voiceName == null
      ? null
      : await FishVoiceRepository(
          _fixture.db,
        ).createVoice(space: space, name: voiceName, referenceId: referenceId);
  return _fixture.sessions.createSession(
    space: space,
    mode: LocalChatMode.general,
    ttsContext: TtsExecutionContext.fish(
      model: FishTtsModel.s3Pro,
      referenceId: referenceId,
    ),
    role: await _fixture.defaultRoleResolution(space),
    fishVoice: fishVoice,
    autoPlay: true,
  );
}

/// Voice credentials for the chat and voice-input controllers under test.
final MimoKeyStore voiceKeys = MimoKeyStore(MemorySecureValueStore());

Future<_ScreenHarness> _pumpScreen(
  WidgetTester tester,
  LocalSession session, {
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  LocalSessionRepository? sessions,
  FakeGatewayTtsSynthesizer? tts,
  VoiceInputController? voiceController,
}) async {
  final llm = ControllableLlmClient();
  final output = RecordingAudioOutput();
  final incremental = IncrementalPlaybackQueue(output);
  final replay = AudioPlaybackQueue(output);
  final controller = LocalChatController(
    space: SpaceId.guest(),
    sessionId: session.id,
    sessions: sessions ?? _fixture.sessions,
    llm: llm,
    audioService: SegmentAudioService(
      space: SpaceId.guest(),
      tts:
          tts ??
          FakeGatewayTtsSynthesizer(
            List.filled(4, Uint8List.fromList([1]), growable: false),
          ),
      assets: _fixture.assets,
      files: _fixture.files,
      delay: (_) async {},
    ),
    files: _fixture.files,
    incrementalPlayback: incremental,
    playbackQueue: replay,
  );
  await tester.runAsync(controller.load);
  final args = (space: SpaceId.guest(), sessionId: session.id);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        spaceIdProvider.overrideWithValue(SpaceId.guest()),
        llmTextReadinessProvider(SpaceId.guest())
            .overrideWith((ref) async => readiness),
        localChatControllerProvider(args).overrideWith((ref) => controller),
        incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
        audioPlaybackQueueProvider.overrideWith((ref) => replay),
        voiceRecorderProvider.overrideWith((ref) => FakeVoiceRecorder()),
        mimoAsrClientProvider.overrideWith((ref) => FakeSpeechTranscriber()),
        if (voiceController != null)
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
  return _ScreenHarness(llm: llm, controller: controller);
}

Future<LocalChatController> _pumpWithFailure(
  WidgetTester tester,
  LlmFailureKind kind,
) async {
  final output = RecordingAudioOutput();
  final incremental = IncrementalPlaybackQueue(output);
  final replay = AudioPlaybackQueue(output);
  final controller = LocalChatController(
    space: SpaceId.guest(),
    sessionId: _fixture.session.id,
    sessions: _fixture.sessions,
    llm: ThrowingLlmClient(LlmException(kind)),
    audioService: SegmentAudioService(
      space: SpaceId.guest(),
      tts: FakeGatewayTtsSynthesizer([]),
      assets: _fixture.assets,
      files: _fixture.files,
    ),
    files: _fixture.files,
    incrementalPlayback: incremental,
    playbackQueue: replay,
  );
  await tester.runAsync(controller.load);
  final args = (space: SpaceId.guest(), sessionId: _fixture.session.id);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        spaceIdProvider.overrideWithValue(SpaceId.guest()),
        llmTextReadinessProvider(SpaceId.guest())
            .overrideWith((ref) async => LlmTextReadiness.ready),
        localChatControllerProvider(args).overrideWith((ref) => controller),
        incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
        audioPlaybackQueueProvider.overrideWith((ref) => replay),
        voiceRecorderProvider.overrideWith((ref) => FakeVoiceRecorder()),
        mimoAsrClientProvider.overrideWith((ref) => FakeSpeechTranscriber()),
      ],
      child: MaterialApp(
        theme: buildAppTheme(),
        home: LocalChatScreen(
          sessionId: _fixture.session.id,
          space: SpaceId.guest(),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.enterText(find.byType(TextField), 'Hello');
  await tester.pump();
  await tester.tap(find.byTooltip('发送'));
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pump();
  return controller;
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

TextField _inputField(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField));

void main() {
  testWidgets('chat voice error retries the retained upload', (tester) async {
    final voice = _StatusVoiceInputController(
      const VoiceInputState(
        errorMessage: '网络连接失败，请检查网络后重试',
        failureAction: VoiceInputFailureAction.retryUpload,
      ),
    );
    await _pumpScreen(tester, _fixture.session, voiceController: voice);

    expect(find.byKey(const Key('chat-voice-retry')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-voice-retry')));
    await tester.pump();

    expect(voice.retryCalls, 1);
  });

  testWidgets('chat can cancel a transcribing voice upload', (tester) async {
    final voice = _StatusVoiceInputController(
      const VoiceInputState(status: VoiceInputStatus.transcribing),
    );
    await _pumpScreen(tester, _fixture.session, voiceController: voice);

    expect(find.byKey(const Key('chat-voice-cancel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-voice-cancel')));
    await tester.pump();

    expect(voice.cancelCalls, 1);
  });

  testWidgets('not-ready text model disables composer and shows settings', (
    tester,
  ) async {
    await _pumpScreen(
      tester,
      _fixture.session,
      readiness: LlmTextReadiness.missingProfile,
    );

    expect(find.byKey(const Key('chat-text-model-required')), findsOneWidget);
    expect(find.byKey(const Key('chat-open-settings')), findsOneWidget);
    expect(find.text('配置文本模型后可继续对话'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('chat-text-input')))
          .enabled,
      isFalse,
    );
  });

  testWidgets('ready text model keeps the existing composer', (tester) async {
    await _pumpScreen(tester, _fixture.session);

    expect(find.byKey(const Key('chat-text-model-required')), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('chat-text-input')))
          .enabled,
      isTrue,
    );
  });

  testWidgets('load failure leaves the spinner and retry restores the chat', (
    tester,
  ) async {
    final sessions = _FlakyLoadRepository(
      _fixture.db,
      _fixture.files,
      _fixture.assets,
    );
    final harness = await _pumpScreen(
      tester,
      _fixture.session,
      sessions: sessions,
    );

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('chat-load-error')), findsOneWidget);
    expect(find.text('对话加载失败，请重试'), findsOneWidget);
    expect(harness.controller.state.loading, isFalse);
    expect(harness.controller.state.loadFailed, isTrue);

    sessions.failGetSession = false;
    await tester.tap(find.text('重试'));
    await _pumpUntil(
      tester,
      () =>
          !harness.controller.state.loading &&
          !harness.controller.state.loadFailed,
    );

    expect(find.byKey(const Key('chat-load-error')), findsNothing);
    expect(find.text('开始一段新对话'), findsOneWidget);
  });

  testWidgets('history remains visible while model is not ready', (
    tester,
  ) async {
    await _fixture.sessions.appendUserMessage(
      SpaceId.guest(),
      _fixture.session.id,
      '你好',
    );
    await _pumpScreen(
      tester,
      _fixture.session,
      readiness: LlmTextReadiness.missingProfile,
    );

    expect(find.text('你好'), findsOneWidget);
    expect(find.byKey(const Key('chat-text-model-required')), findsOneWidget);
  });

  testWidgets('long chat list builds rows on demand and keys messages', (
    tester,
  ) async {
    final seededIds = <String>[];
    for (var index = 0; index < 400; index++) {
      final message = await _fixture.sessions.appendUserMessage(
        SpaceId.guest(),
        _fixture.session.id,
        'message $index',
      );
      seededIds.add(message.id);
    }

    await _pumpScreen(tester, _fixture.session);

    expect(find.byType(LocalMessageBubble), findsWidgets);
    expect(
      tester.widgetList(find.byType(LocalMessageBubble)).length,
      lessThan(50),
    );
    final firstKey = ValueKey('chat-message-${seededIds.first}');
    final lastKey = ValueKey('chat-message-${seededIds.last}');
    expect(find.byKey(firstKey), findsOneWidget);
    expect(find.byKey(lastKey), findsNothing);
    await tester.scrollUntilVisible(
      find.byKey(lastKey),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(lastKey), findsOneWidget);
    expect(find.byKey(firstKey), findsNothing);
  });

  setUp(() async {
    _fixture = await _ChatScreenFixture.create();
  });

  tearDown(() async {
    await _fixture.close();
  });

  testWidgets('streaming and interrupted assistant bubbles expose replay', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Column(
            children: [
              LocalMessageBubble(
                message: _message(
                  role: 'assistant',
                  text: 'Hi there.',
                  status: LocalMessageStatus.streaming,
                ),
              ),
              LocalMessageBubble(
                message: _message(
                  role: 'assistant',
                  text: 'Partial',
                  status: LocalMessageStatus.interrupted,
                ),
                onReplay: () {},
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Hi there.'), findsOneWidget);
    expect(find.text('生成中…'), findsOneWidget);
    expect(find.text('已中断'), findsOneWidget);
    expect(find.byTooltip('重新播放'), findsOneWidget);
    expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);
  });

  testWidgets('chat page shows plan controls and text-model guidance', (
    tester,
  ) async {
    final output = RecordingAudioOutput();
    final voiceRecorder = FakeVoiceRecorder();
    final transcriber = FakeSpeechTranscriber();
    final incremental = IncrementalPlaybackQueue(output);
    final replay = AudioPlaybackQueue(output);
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: _fixture.session.id,
      sessions: _fixture.sessions,
      llm: ThrowingLlmClient(const LlmException(LlmFailureKind.configuration)),
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: _fixture.assets,
        files: _fixture.files,
      ),
      files: _fixture.files,
      incrementalPlayback: incremental,
      playbackQueue: replay,
    );
    await tester.runAsync(controller.load);
    final args = (space: SpaceId.guest(), sessionId: _fixture.session.id);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          spaceIdProvider.overrideWithValue(SpaceId.guest()),
          llmTextReadinessProvider(SpaceId.guest())
              .overrideWith((ref) async => LlmTextReadiness.ready),
          localChatControllerProvider(args).overrideWith((ref) => controller),
          incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
          audioPlaybackQueueProvider.overrideWith((ref) => replay),
          voiceRecorderProvider.overrideWith((ref) => voiceRecorder),
          mimoAsrClientProvider.overrideWith((ref) => transcriber),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: LocalChatScreen(
            sessionId: _fixture.session.id,
            space: SpaceId.guest(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('开始一段新对话'), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsNothing);
    expect(find.text('自动播放'), findsNothing);
    expect(find.byType(Switch), findsNothing);

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(find.textContaining('更多 > AI 服务设置'), findsOneWidget);
    expect(find.textContaining('选择并配置文本模型'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    // The turn reached the text layer, so the composer is cleared.
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
  });

  testWidgets('configuration error offers settings and regenerate', (
    tester,
  ) async {
    await voiceKeys.write(SpaceId.guest(), 'key-123');
    final output = RecordingAudioOutput();
    final incremental = IncrementalPlaybackQueue(output);
    final replay = AudioPlaybackQueue(output);
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: _fixture.session.id,
      sessions: _fixture.sessions,
      llm: ThrowingLlmClient(const LlmException(LlmFailureKind.configuration)),
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: _fixture.assets,
        files: _fixture.files,
      ),
      files: _fixture.files,
      incrementalPlayback: incremental,
      playbackQueue: replay,
    );
    // The provider scope owns this controller and disposes it with the tree.
    await tester.runAsync(controller.load);
    final args = (space: SpaceId.guest(), sessionId: _fixture.session.id);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          spaceIdProvider.overrideWithValue(SpaceId.guest()),
          llmTextReadinessProvider(SpaceId.guest())
              .overrideWith((ref) async => LlmTextReadiness.ready),
          localChatControllerProvider(args).overrideWith((ref) => controller),
          incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
          audioPlaybackQueueProvider.overrideWith((ref) => replay),
          voiceRecorderProvider.overrideWith((ref) => FakeVoiceRecorder()),
          mimoAsrClientProvider.overrideWith((ref) => FakeSpeechTranscriber()),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: LocalChatScreen(
            sessionId: _fixture.session.id,
            space: SpaceId.guest(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    // The user row is stored, so the draft stays cleared instead of inviting a
    // duplicate send; the retry action re-sends that stored turn.
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    expect(find.textContaining('更多 > AI 服务设置'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(find.text('重新生成'), findsOneWidget);

    await tester.tap(find.text('重新生成'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(controller.state.errorCode, 'configuration');
    expect(
      controller.state.messages.where((m) => m.role == 'user'),
      hasLength(1),
    );
  });

  testWidgets('network error only offers regenerate', (tester) async {
    await _pumpWithFailure(tester, LlmFailureKind.network);

    expect(find.text('重新生成'), findsOneWidget);
    expect(find.text('去设置'), findsNothing);
  });

  testWidgets(
    'Fish audio failure surfaces safe settings guidance through replay',
    (tester) async {
      const failure = TtsException(
        TtsFailureKind.unauthorized,
        message: 'Fish Audio API Key 无效或无权限',
      );
      final tts = FakeGatewayTtsSynthesizer([failure, failure]);
      final session = await _createFishGeneralSession();
      final harness = await _pumpScreen(tester, session, tts: tts);

      unawaited(harness.controller.send('Hello'));
      await _pumpUntil(tester, () => harness.llm.hasPendingReply);
      harness.llm.complete('Hi there.');
      await harness.llm.close();
      await _pumpUntil(
        tester,
        () => harness.controller.state.audioByMessage.values.any(
          (segments) => segments.any(
            (segment) => segment.status == LocalAudioStatus.failed,
          ),
        ),
      );
      await tester.pump();

      final assistant = harness.controller.state.messages.last;
      final error = find.byKey(Key('chat-audio-error-${assistant.id}'));
      final settings = find.byKey(Key('chat-audio-settings-${assistant.id}'));
      expect(error, findsOneWidget);
      expect(find.text(failure.message), findsOneWidget);
      expect(settings, findsOneWidget);
      expect(find.text('去语音设置'), findsOneWidget);

      await tester.tap(find.byTooltip('重新播放'));
      await _pumpUntil(tester, () => tts.calls == 2);
      await tester.pump();

      expect(error, findsOneWidget);
      expect(find.text(failure.message), findsOneWidget);
      expect(settings, findsOneWidget);
    },
  );

  testWidgets('transient Fish audio failure offers manual retry', (
    tester,
  ) async {
    const failure = TtsException(
      TtsFailureKind.network,
      message: '网络连接失败，请检查网络',
    );
    final tts = FakeGatewayTtsSynthesizer([failure, failure]);
    final session = await _createFishGeneralSession();
    final harness = await _pumpScreen(tester, session, tts: tts);

    unawaited(harness.controller.send('Hello'));
    await _pumpUntil(tester, () => harness.llm.hasPendingReply);
    harness.llm.complete('Hi there.');
    await harness.llm.close();
    await _pumpUntil(
      tester,
      () => harness.controller.state.audioByMessage.values.any(
        (segments) => segments.any(
          (segment) => segment.status == LocalAudioStatus.failed,
        ),
      ),
    );
    await tester.pump();

    final assistant = harness.controller.state.messages.last;
    expect(find.byKey(Key('chat-audio-error-${assistant.id}')), findsOneWidget);
    expect(find.text(failure.message), findsOneWidget);
    expect(find.byKey(Key('chat-audio-retry-${assistant.id}')), findsOneWidget);
    expect(find.text('重试音频'), findsOneWidget);
    expect(find.text('去语音设置'), findsNothing);

    await tester.tap(find.byTooltip('重新播放'));
    await _pumpUntil(tester, () => tts.calls == 2);
    await tester.pump();

    expect(find.text(failure.message), findsOneWidget);
    expect(find.byKey(Key('chat-audio-retry-${assistant.id}')), findsOneWidget);
  });

  testWidgets('failed audio retry is busy and single-flight for rapid taps', (
    tester,
  ) async {
    const failure = TtsException(
      TtsFailureKind.network,
      message: '网络连接失败，请检查网络',
    );
    final gate = Completer<Uint8List>();
    final tts = FakeGatewayTtsSynthesizer([failure, gate.future]);
    final session = await _createFishGeneralSession();
    final harness = await _pumpScreen(tester, session, tts: tts);

    unawaited(harness.controller.send('Hello'));
    await _pumpUntil(tester, () => harness.llm.hasPendingReply);
    harness.llm.complete('Hi there.');
    await harness.llm.close();
    await _pumpUntil(
      tester,
      () => harness.controller.state.audioByMessage.values.any(
        (segments) => segments.any(
          (segment) => segment.status == LocalAudioStatus.failed,
        ),
      ),
    );
    await tester.pump();

    final assistant = harness.controller.state.messages.last;
    final retry = find.byKey(Key('chat-audio-retry-${assistant.id}'));
    await tester.tap(retry);
    await tester.pump();
    final showedBusy = find.text('重试中…').evaluate().isNotEmpty;
    final buttonWasDisabled =
        retry.evaluate().isNotEmpty &&
        tester.widget<TextButton>(retry).onPressed == null;

    if (retry.evaluate().isNotEmpty) {
      await tester.tap(retry);
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
    final callsWhilePending = tts.calls;

    gate.complete(Uint8List.fromList([4, 5, 6]));
    await _pumpUntil(
      tester,
      () => !harness.controller.state.retryingAudioMessageIds.contains(
        assistant.id,
      ),
    );
    await tester.pump();

    expect(showedBusy, isTrue);
    expect(buttonWasDisabled, isTrue);
    expect(callsWhilePending, 2);
    expect(tts.calls, 2);
    expect(find.text('重试中…'), findsNothing);
    expect(retry, findsNothing);
    expect(find.text(failure.message), findsNothing);
    expect(
      harness.controller.state.audioByMessage[assistant.id]!.single.status,
      LocalAudioStatus.ready,
    );
  });

  testWidgets('failed audio retry is disabled while a reply is generating', (
    tester,
  ) async {
    const failure = TtsException(
      TtsFailureKind.network,
      message: '网络连接失败，请检查网络',
    );
    final tts = FakeGatewayTtsSynthesizer([
      failure,
      Uint8List.fromList([4, 5, 6]),
    ]);
    final session = await _createFishGeneralSession();
    final harness = await _pumpScreen(tester, session, tts: tts);

    unawaited(harness.controller.send('Hello'));
    await _pumpUntil(tester, () => harness.llm.hasPendingReply);
    harness.llm.complete('Hi there.');
    await harness.llm.close();
    await _pumpUntil(
      tester,
      () => harness.controller.state.audioByMessage.values.any(
        (segments) => segments.any(
          (segment) => segment.status == LocalAudioStatus.failed,
        ),
      ),
    );
    await tester.pump();

    final failedMessage = harness.controller.state.messages.last;
    unawaited(harness.controller.send('Next turn'));
    await _pumpUntil(
      tester,
      () => harness.llm.hasPendingReply && harness.controller.state.generating,
    );
    await tester.pump();

    final retry = find.byKey(Key('chat-audio-retry-${failedMessage.id}'));
    expect(retry, findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    final callsBeforeTap = tts.calls;

    await tester.tap(retry, warnIfMissed: false);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();

    expect(tts.calls, callsBeforeTap);

    harness.llm.complete('Next reply.');
    await _pumpUntil(tester, () => !harness.controller.state.generating);
  });

  testWidgets('failed audio action retries only the selected segment', (
    tester,
  ) async {
    const failure = TtsException(
      TtsFailureKind.network,
      message: '网络连接失败，请检查网络',
    );
    final tts = FakeGatewayTtsSynthesizer([
      failure,
      failure,
      Uint8List.fromList([4, 5, 6]),
      Uint8List.fromList([7, 8, 9]),
    ]);
    final session = await _createFishGeneralSession();
    final harness = await _pumpScreen(tester, session, tts: tts);

    unawaited(harness.controller.send('Hello'));
    await _pumpUntil(tester, () => harness.llm.hasPendingReply);
    harness.llm.complete('First. Second.');
    await harness.llm.close();
    await _pumpUntil(tester, () {
      final assistant = harness.controller.state.messages.last;
      final segments =
          harness.controller.state.audioByMessage[assistant.id] ??
          const <LocalAudioSegment>[];
      return segments.length == 2 &&
          segments.every(
            (segment) => segment.status == LocalAudioStatus.failed,
          );
    });
    await tester.pump();

    final assistant = harness.controller.state.messages.last;
    final retry = find.byKey(Key('chat-audio-retry-${assistant.id}'));
    await tester.tap(retry);
    await _pumpUntil(tester, () => tts.calls >= 3);
    await _pumpUntil(
      tester,
      () => !harness.controller.state.retryingAudioMessageIds.contains(
        assistant.id,
      ),
    );
    await tester.pump();

    expect(tts.calls, 3);
    expect(
      harness.controller.state.audioByMessage[assistant.id]!.where(
        (segment) => segment.status == LocalAudioStatus.ready,
      ),
      hasLength(1),
    );
  });

  testWidgets('reopened session uses last assistant error code', (
    tester,
  ) async {
    await _pumpWithFailure(tester, LlmFailureKind.configuration);
    await _pumpScreen(tester, _fixture.session);

    expect(find.text('去设置'), findsOneWidget);
    expect(find.text('重新生成'), findsOneWidget);
  });

  testWidgets('an unauthorized reply shows auth-specific copy on the screen', (
    tester,
  ) async {
    final output = RecordingAudioOutput();
    final incremental = IncrementalPlaybackQueue(output);
    final replay = AudioPlaybackQueue(output);
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: _fixture.session.id,
      sessions: _fixture.sessions,
      llm: ThrowingLlmClient(const LlmException(LlmFailureKind.unauthorized)),
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: _fixture.assets,
        files: _fixture.files,
      ),
      files: _fixture.files,
      incrementalPlayback: incremental,
      playbackQueue: AudioPlaybackQueue(output),
    );
    await tester.runAsync(controller.load);
    final args = (space: SpaceId.guest(), sessionId: _fixture.session.id);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          spaceIdProvider.overrideWithValue(SpaceId.guest()),
          llmTextReadinessProvider(SpaceId.guest())
              .overrideWith((ref) async => LlmTextReadiness.ready),
          localChatControllerProvider(args).overrideWith((ref) => controller),
          incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
          audioPlaybackQueueProvider.overrideWith((ref) => replay),
          voiceRecorderProvider.overrideWith((ref) => FakeVoiceRecorder()),
          mimoAsrClientProvider.overrideWith((ref) => FakeSpeechTranscriber()),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: LocalChatScreen(
            sessionId: _fixture.session.id,
            space: SpaceId.guest(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    // The chat says the API Key is the problem instead of one generic
    // sentence, and never shows a settings prompt that would send the user
    // down the wrong path.
    expect(
      find.text(llmSafeMessageForKind(LlmFailureKind.unauthorized)),
      findsOneWidget,
    );
    expect(find.textContaining('更多 > AI 服务设置'), findsNothing);
  });

  testWidgets('voice release sends the transcript as a direct voice message', (
    tester,
  ) async {
    await voiceKeys.write(SpaceId.guest(), 'key-123');
    final output = RecordingAudioOutput();
    final incremental = IncrementalPlaybackQueue(output);
    final replay = AudioPlaybackQueue(output);
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: _fixture.session.id,
      sessions: _fixture.sessions,
      llm: ControllableLlmClient(),
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: _fixture.assets,
        files: _fixture.files,
      ),
      files: _fixture.files,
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
        keyStore: voiceKeys,
        transcriber: transcriber,
      ),
      consentStore: consentedLegacyVoiceConsentStore(space: SpaceId.guest()),
      minimumDuration: Duration.zero,
    );
    final args = (space: SpaceId.guest(), sessionId: _fixture.session.id);
    final voiceArgs = (space: SpaceId.guest(), languageCode: null);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          spaceIdProvider.overrideWithValue(SpaceId.guest()),
          llmTextReadinessProvider(SpaceId.guest())
              .overrideWith((ref) async => LlmTextReadiness.ready),
          localChatControllerProvider(args).overrideWith((ref) => controller),
          voiceInputControllerProvider(voiceArgs)
              .overrideWith((ref) => voiceController),
          incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
          audioPlaybackQueueProvider.overrideWith((ref) => replay),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: LocalChatScreen(
            sessionId: _fixture.session.id,
            space: SpaceId.guest(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Switch to the exclusive voice mode; the draft field disappears.
    await tester.tap(find.byKey(const Key('chat-mode-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('chat-text-input')), findsNothing);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('hold-to-talk'))),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(recorder.startCalls, 1);
    expect(find.byKey(const Key('recording-overlay')), findsOneWidget);

    // Release in the center zone: the ASR result becomes a direct voice
    // message, never a draft insertion.
    await gesture.moveTo(
      tester.getCenter(find.byKey(const Key('recording-voice-zone'))),
    );
    await tester.pump();
    await gesture.up();
    await tester.pump();

    await _pumpUntil(
      tester,
      () => find.byType(VoiceMessageBubble).evaluate().isNotEmpty,
    );

    expect(transcriber.calls, 1);
    expect(find.byType(VoiceMessageBubble), findsOneWidget);
    expect(find.text('Hello by voice'), findsOneWidget);
    // Voice mode stays selected after the delivery.
    expect(find.byKey(const Key('chat-text-input')), findsNothing);
  });

  testWidgets('voice save failures never offer the generic regenerate', (
    tester,
  ) async {
    final harness = await _pumpScreen(tester, _fixture.session);

    // Complete a previous turn so a regenerate action would exist at all.
    // Controller futures must be driven through pump/runAsync loops: the
    // stream callbacks live in the test zone while file IO needs real time.
    unawaited(harness.controller.send('Hello'));
    await _pumpUntil(tester, () => harness.llm.hasPendingReply);
    harness.llm.complete('Hi there.');
    await harness.llm.close();
    await _pumpUntil(
      tester,
      () =>
          find.textContaining('Hi there.').evaluate().isNotEmpty &&
          !harness.controller.state.generating,
    );

    // Now fail the next voice save before any user row is persisted.
    await _fixture.db.customStatement(
      "CREATE TRIGGER fail_voice_message BEFORE INSERT ON chat_messages "
      "WHEN NEW.input_mode = 'voice' "
      "BEGIN SELECT RAISE(ABORT, 'injected voice save failure'); END",
    );
    unawaited(
      harness.controller.sendVoice(
        transcript: '你好',
        audioBytes: Uint8List.fromList([1]),
        mimeType: 'audio/wav',
        duration: 1000,
      ),
    );
    await _pumpUntil(
      tester,
      () => harness.controller.state.errorCode == 'voiceSaveFailed',
    );
    await tester.pump();

    expect(find.text('语音保存失败，请重试'), findsOneWidget);
    // The specific error must never expose a regenerate button that would
    // target the unrelated previous turn.
    expect(find.text('重新生成'), findsNothing);

    await _fixture.db.customStatement('DROP TRIGGER fail_voice_message');
    await harness.controller.stopPlayback();
    await tester.pump();
  });

  group('maximum duration honors the release zone', () {
    Future<
      (
        _ScreenHarness,
        VoiceInputController,
        FakeVoiceRecorder,
        FakeSpeechTranscriber,
      )
    >
    pumpShortMaximumScreen(WidgetTester tester) async {
      await voiceKeys.write(SpaceId.guest(), 'key-123');
      final llm = ControllableLlmClient();
      final output = RecordingAudioOutput();
      final incremental = IncrementalPlaybackQueue(output);
      final replay = AudioPlaybackQueue(output);
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: _fixture.session.id,
        sessions: _fixture.sessions,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: _fixture.assets,
          files: _fixture.files,
          delay: (_) async {},
        ),
        files: _fixture.files,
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
          keyStore: voiceKeys,
          transcriber: transcriber,
        ),
        consentStore: consentedLegacyVoiceConsentStore(space: SpaceId.guest()),
        minimumDuration: Duration.zero,
        maximumDuration: const Duration(milliseconds: 150),
        tickInterval: const Duration(milliseconds: 25),
      );
      final args = (space: SpaceId.guest(), sessionId: _fixture.session.id);
      final voiceArgs = (space: SpaceId.guest(), languageCode: null);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            spaceIdProvider.overrideWithValue(SpaceId.guest()),
            llmTextReadinessProvider(SpaceId.guest())
                .overrideWith((ref) async => LlmTextReadiness.ready),
            localChatControllerProvider(args).overrideWith((ref) => controller),
            voiceInputControllerProvider(voiceArgs)
                .overrideWith((ref) => voiceController),
            incrementalPlaybackQueueProvider.overrideWith((ref) => incremental),
            audioPlaybackQueueProvider.overrideWith((ref) => replay),
          ],
          child: MaterialApp(
            theme: buildAppTheme(),
            home: LocalChatScreen(
              sessionId: _fixture.session.id,
              space: SpaceId.guest(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      return (
        _ScreenHarness(llm: llm, controller: controller),
        voiceController,
        recorder,
        transcriber,
      );
    }

    testWidgets('releasing over the text zone after maximum sends plain text', (
      tester,
    ) async {
      final (harness, voiceController, recorder, transcriber) =
          await pumpShortMaximumScreen(tester);

      await tester.tap(find.byKey(const Key('chat-mode-toggle')));
      await tester.pump();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('hold-to-talk'))),
      );
      await tester.pump();
      await gesture.moveTo(
        tester.getCenter(find.byKey(const Key('recording-text-zone'))),
      );
      await tester.pump();
      // Let the real stopwatch pass the 150 ms limit, then advance the fake
      // clock so the fake-zone tick timer observes the elapsed time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();

      // The capture stopped at the limit, but the pointer is still down over
      // the convert zone: nothing was delivered yet.
      expect(voiceController.state.status, VoiceInputStatus.recording);
      expect(voiceController.state.result, isNull);
      expect(find.byKey(const Key('recording-overlay')), findsOneWidget);
      expect(find.textContaining('已达最长录音时长'), findsWidgets);
      expect(recorder.stopCalls, 1);

      await gesture.up();
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('Hello by voice').evaluate().isNotEmpty,
      );

      // The converted text is a plain message; no voice bubble or extra
      // capture stop happened.
      expect(find.byType(VoiceMessageBubble), findsNothing);
      expect(
        harness.controller.state.messages.where(
          (message) => message.inputMode == LocalMessageInputMode.voice,
        ),
        isEmpty,
      );
      expect(recorder.stopCalls, 1);
      expect(transcriber.calls, 1);

      harness.llm.complete('好的。');
      await harness.llm.close();
      await _pumpUntil(tester, () => !harness.controller.state.generating);
      await harness.controller.stopPlayback();
      await tester.pump();
    });

    testWidgets('releasing over the cancel zone after maximum sends nothing', (
      tester,
    ) async {
      final (harness, voiceController, recorder, transcriber) =
          await pumpShortMaximumScreen(tester);

      await tester.tap(find.byKey(const Key('chat-mode-toggle')));
      await tester.pump();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('hold-to-talk'))),
      );
      await tester.pump();
      await gesture.moveTo(
        tester.getCenter(find.byKey(const Key('recording-cancel-zone'))),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      expect(voiceController.state.maximumReached, isTrue);
      expect(find.byKey(const Key('recording-overlay')), findsOneWidget);

      await gesture.up();
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      expect(harness.controller.state.messages, isEmpty);
      expect(voiceController.state.result, isNull);
      expect(find.byType(VoiceMessageBubble), findsNothing);
      expect(recorder.stopCalls, 1);
      // Cancel intent wins even when ASR already completed at the limit.
      expect(transcriber.calls, inInclusiveRange(0, 1));

      await harness.controller.stopPlayback();
      await tester.pump();
    });
  });

  group('structured scene card', () {
    testWidgets('expands before confirmation and gates inputs', (tester) async {
      final session = await _createSceneSession(_assistantFirstScene);
      await _pumpScreen(tester, session);

      expect(find.byKey(const Key('structured-scene-card')), findsOneWidget);
      expect(find.text('场景设定'), findsOneWidget);
      expect(find.text('你刚到一家咖啡店，想点一杯拿铁。'), findsOneWidget);
      expect(find.text('咖啡店店员'), findsOneWidget);
      expect(find.text('顾客'), findsOneWidget);
      expect(find.text('完成点单并询问推荐'), findsOneWidget);
      expect(find.text('AI 先开口'), findsOneWidget);
      expect(find.text('开场提示'), findsNothing);
      expect(find.byKey(const Key('confirm-scene')), findsOneWidget);
      expect(find.byKey(const Key('retry-opening')), findsNothing);
      expect(find.byKey(const Key('scene-card-toggle')), findsOneWidget);
      expect(_inputField(tester).enabled, isFalse);
    });

    testWidgets(
      'confirming an assistant-first scene collapses the card and streams '
      'the opening',
      (tester) async {
        final session = await _createSceneSession(_assistantFirstScene);
        final harness = await _pumpScreen(tester, session);

        await tester.tap(find.byKey(const Key('confirm-scene')));
        await _pumpUntil(tester, () => harness.llm.hasPendingReply);

        harness.llm.complete('你好，欢迎光临！');
        await harness.llm.close();
        await _pumpUntil(
          tester,
          () =>
              find.textContaining('你好，欢迎光临！').evaluate().isNotEmpty &&
              find.byKey(const Key('confirm-scene')).evaluate().isEmpty,
        );

        expect(find.byKey(const Key('structured-scene-card')), findsOneWidget);
        expect(find.byKey(const Key('scene-card-toggle')), findsOneWidget);
        expect(find.text('你刚到一家咖啡店，想点一杯拿铁。'), findsNothing);
        expect(find.text('AI 先开口'), findsNothing);
        expect(_inputField(tester).enabled, isTrue);

        await tester.tap(find.byKey(const Key('scene-card-toggle')));
        await tester.pump();
        expect(find.text('你刚到一家咖啡店，想点一杯拿铁。'), findsOneWidget);
        expect(find.text('AI 先开口'), findsOneWidget);
        expect(find.byKey(const Key('confirm-scene')), findsNothing);

        await harness.controller.stopPlayback();
        await tester.pump();
      },
    );

    testWidgets('compact scene card scrolls long expanded content', (
      tester,
    ) async {
      final longScene = StructuredChatScene(
        situation: '你刚到一家安静的海边咖啡馆。' * 30,
        assistantRole: '海边咖啡馆店员',
        userRole: '第一次来店的顾客',
        goal: '完成点单并询问推荐' * 20,
        openingParty: StructuredChatOpeningParty.assistant,
      );
      final session = await _createSceneSession(longScene);
      final harness = await _pumpScreen(tester, session);
      final scrollable = find.descendant(
        of: find.byKey(const Key('structured-scene-card')),
        matching: find.byType(Scrollable),
      );
      expect(scrollable, findsOneWidget);

      await tester.drag(
        find.descendant(
          of: find.byKey(const Key('structured-scene-card')),
          matching: find.byType(Scrollable),
        ),
        const Offset(0, -180),
      );
      await tester.pump();
      expect(
        tester.state<ScrollableState>(scrollable.first).position.pixels,
        greaterThan(0),
      );

      await harness.controller.stopPlayback();
      await tester.pump();
    });

    testWidgets(
      're-entering a confirmed user-first scene starts collapsed with the '
      'hint',
      (tester) async {
        final session = await _createSceneSession(_userFirstScene);
        await _fixture.sessions.confirmScene(
          space: SpaceId.guest(),
          sessionId: session.id,
          confirmedAt: DateTime.now().toUtc(),
        );
        await _pumpScreen(tester, session);

        expect(find.byKey(const Key('structured-scene-card')), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('structured-scene-card'))).height,
          lessThan(64),
        );
        expect(find.text('你刚到一家咖啡店，想点一杯拿铁。'), findsNothing);
        expect(find.byKey(const Key('confirm-scene')), findsNothing);
        expect(find.byKey(const Key('retry-opening')), findsNothing);
        expect(find.textContaining('· 文字设计'), findsNothing);
        expect(_inputField(tester).enabled, isTrue);
        // The hint above the composer is shown only before the first message.
        expect(find.byKey(const Key('user-opening-hint')), findsOneWidget);
        expect(find.textContaining('开场提示：先向店员问好'), findsOneWidget);
        expect(find.text('先向店员问好，然后点一杯拿铁。'), findsNothing);

        await tester.tap(find.byKey(const Key('scene-card-toggle')));
        await tester.pump();
        expect(find.text('你先开口'), findsOneWidget);
        // Expanding the card adds the plain field copy next to the persistent
        // above-composer hint.
        expect(find.text('先向店员问好，然后点一杯拿铁。'), findsOneWidget);
        expect(find.textContaining('开场提示：先向店员问好'), findsOneWidget);
      },
    );

    testWidgets('user-first hint stays above the composer after collapsing', (
      tester,
    ) async {
      final session = await _createSceneSession(_userFirstScene);
      final harness = await _pumpScreen(tester, session);
      expect(find.byKey(const Key('confirm-scene')), findsOneWidget);
      // Before confirmation the hint lives inside the expanded card only.
      expect(find.byKey(const Key('user-opening-hint')), findsNothing);
      expect(find.text('先向店员问好，然后点一杯拿铁。'), findsOneWidget);

      await tester.tap(find.byKey(const Key('confirm-scene')));
      await _pumpUntil(
        tester,
        () => find.byKey(const Key('confirm-scene')).evaluate().isEmpty,
      );

      // The card collapses and the hint moves above the composer.
      expect(find.text('你刚到一家咖啡店，想点一杯拿铁。'), findsNothing);
      expect(find.byKey(const Key('user-opening-hint')), findsOneWidget);
      final hintTop = tester.getTopLeft(
        find.byKey(const Key('user-opening-hint')),
      );
      final composerTop = tester.getTopLeft(
        find.byKey(const Key('chat-composer')),
      );
      expect(hintTop.dy, lessThan(composerTop.dy));
      expect(_inputField(tester).enabled, isTrue);

      unawaited(harness.controller.send('Hello'));
      await _pumpUntil(tester, () => harness.llm.hasPendingReply);
      harness.llm.complete('Hi there.');
      await harness.llm.close();
      await _pumpUntil(
        tester,
        () =>
            find.textContaining('Hi there.').evaluate().isNotEmpty &&
            !harness.controller.state.generating,
      );

      // The hint disappears after the first learner turn.
      expect(find.byKey(const Key('user-opening-hint')), findsNothing);

      await harness.controller.stopPlayback();
      await tester.pump();
    });

    testWidgets('missing assistant opening exposes retry and recovers', (
      tester,
    ) async {
      final session = await _createSceneSession(_assistantFirstScene);
      await _fixture.sessions.confirmScene(
        space: SpaceId.guest(),
        sessionId: session.id,
        confirmedAt: DateTime.now().toUtc(),
      );
      final harness = await _pumpScreen(tester, session);

      expect(find.byKey(const Key('retry-opening')), findsOneWidget);
      expect(_inputField(tester).enabled, isFalse);

      await tester.tap(find.byKey(const Key('retry-opening')));
      await _pumpUntil(tester, () => find.text('生成中…').evaluate().isNotEmpty);

      harness.llm.complete('你好，欢迎光临！');
      await harness.llm.close();
      await _pumpUntil(
        tester,
        () =>
            find.textContaining('你好，欢迎光临！').evaluate().isNotEmpty &&
            find.byKey(const Key('retry-opening')).evaluate().isEmpty,
      );

      expect(_inputField(tester).enabled, isTrue);

      await harness.controller.stopPlayback();
      await tester.pump();
    });

    testWidgets('general chats never render the scene card and stay usable', (
      tester,
    ) async {
      await _pumpScreen(tester, _fixture.session);

      expect(find.byKey(const Key('structured-scene-card')), findsNothing);
      expect(find.byKey(const Key('confirm-scene')), findsNothing);
      expect(find.byKey(const Key('retry-opening')), findsNothing);
      expect(_inputField(tester).enabled, isTrue);
    });

    testWidgets(
      'legacy structured sessions without a scene never render the card',
      (tester) async {
        final space = SpaceId.guest();
        final session = await _fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.structured,
          ttsContext: const TtsExecutionContext.mimo(),
          role: await _fixture.defaultRoleResolution(space),
          voice: VoiceSnapshot.forTest(profileName: 'MiMo 默认'),
          languageName: '英语',
          level: 'B1',
          topic: '点咖啡',
          autoPlay: true,
        );
        await _pumpScreen(tester, session);

        expect(find.byKey(const Key('structured-scene-card')), findsNothing);
        expect(find.byKey(const Key('confirm-scene')), findsNothing);
        expect(find.byKey(const Key('retry-opening')), findsNothing);
        expect(_inputField(tester).enabled, isTrue);
      },
    );

    testWidgets('app bar shows the structured tag for scene chats', (
      tester,
    ) async {
      final structured = await _createSceneSession(_assistantFirstScene);
      await _pumpScreen(tester, structured);

      expect(find.text('结构化'), findsOneWidget);
      expect(find.byKey(const Key('chat-mode-tag')), findsOneWidget);
      expect(find.byKey(const Key('chat-provider-badge')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('chat-provider-badge')),
          matching: find.text('MiMo'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('app bar shows the general tag and syncs after rename', (
      tester,
    ) async {
      final general = await _pumpScreen(tester, _fixture.session);
      expect(find.text('普通聊天'), findsOneWidget);
      expect(find.byKey(const Key('chat-mode-tag')), findsOneWidget);
      expect(find.byKey(const Key('chat-provider-badge')), findsOneWidget);

      await _fixture.sessions.renameSession(
        space: SpaceId.guest(),
        sessionId: _fixture.session.id,
        title: '新的对话标题',
      );
      await general.controller.load();
      await tester.pump();
      expect(find.text('新的对话标题'), findsOneWidget);
      expect(find.text('普通聊天'), findsOneWidget);
    });
    testWidgets('app bar shows the frozen role snapshot for new sessions', (
      tester,
    ) async {
      await _pumpScreen(tester, _fixture.session);

      expect(find.textContaining('默认语伴 · 陪你练表达，也把话题聊开'), findsOneWidget);
    });

    testWidgets(
      'Fish chat shows its provider and role snapshot without feature prose',
      (tester) async {
        await _pumpScreen(
          tester,
          await _createFishGeneralSession(voiceName: '聊天测试声音'),
        );

        expect(
          find.descendant(
            of: find.byKey(const Key('chat-provider-badge')),
            matching: find.text('Fish Audio · 聊天测试声音'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('chat-fish-boundary')), findsNothing);
        expect(find.textContaining('Fish Audio 使用已保存的参考音频'), findsNothing);
        expect(find.textContaining('默认语伴 · 陪你练表达，也把话题聊开'), findsOneWidget);
        expect(find.text('参考音频'), findsNothing);
        expect(find.text('旧版音色'), findsNothing);
      },
    );

    testWidgets('legacy Fish chat labels use the truncated reference ID', (
      tester,
    ) async {
      await _pumpScreen(tester, await _createFishGeneralSession());

      expect(
        find.descendant(
          of: find.byKey(const Key('chat-provider-badge')),
          matching: find.text('Fish Audio · fish-ref…'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('long Fish voice label stays bounded in narrow chat header', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final session = await _createFishGeneralSession(
        referenceId: 'fish-reference-long-chat',
        voiceName: List.filled(40, '声').join(),
      );

      await _pumpScreen(tester, session);

      final badge = find.byKey(const Key('chat-provider-badge'));
      final label = tester.widget<Text>(
        find.descendant(of: badge, matching: find.byType(Text)),
      );
      expect(tester.getSize(badge).width, lessThanOrEqualTo(180));
      expect(label.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);
    });
    testWidgets('old sessions without a role snapshot show 旧版音色', (
      tester,
    ) async {
      await (_fixture.db.update(
        _fixture.db.chatSessions,
      )..where((tbl) => tbl.id.equals(_fixture.session.id))).write(
        const app_db.ChatSessionsCompanion(roleSnapshotJson: drift.Value(null)),
      );

      await _pumpScreen(tester, _fixture.session);

      expect(find.text('旧版音色'), findsOneWidget);
    });
  });
}

class _StatusVoiceInputController extends VoiceInputController {
  _StatusVoiceInputController(VoiceInputState initial)
    : super(
        space: SpaceId.guest(),
        languageCode: null,
        resolver: const _MissingVoiceAsrResolver(),
        recorder: FakeVoiceRecorder(),
        consentStore: consentedLegacyVoiceConsentStore(),
        minimumDuration: Duration.zero,
      ) {
    state = initial;
  }

  int retryCalls = 0;
  int cancelCalls = 0;

  @override
  Future<void> retryUpload() async {
    retryCalls++;
    state = state.copyWith(
      status: VoiceInputStatus.transcribing,
      errorCode: null,
      errorMessage: null,
      failureAction: null,
    );
  }

  @override
  Future<void> cancelRecording() async {
    cancelCalls++;
    state = VoiceInputState(resultSerial: state.resultSerial);
  }
}

class _MissingVoiceAsrResolver implements VoiceAsrSessionResolver {
  const _MissingVoiceAsrResolver();

  @override
  Future<VoiceAsrSession?> resolve() async => null;
}
