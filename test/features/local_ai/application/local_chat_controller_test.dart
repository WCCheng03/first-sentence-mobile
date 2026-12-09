import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_chat_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';

import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_failure_code.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_context_policy.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_scope_guard.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../support/local_ai_fakes.dart';

CloudEngineSnapshot _legacySnapshot() => CloudEngineSnapshot.fromConfig(
  CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.llm,
      id: 'legacy-llm',
    ),
    adapterType: CloudAdapterType.openAiChatCompletions,
    displayName: 'Legacy LLM',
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

Future<void> _waitUntil(bool Function() predicate) async {
  for (var i = 0; i < 1000; i++) {
    if (predicate()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('condition was not reached');
}

class _CountingLlmClient implements LlmClient {
  _CountingLlmClient(this._inner);

  final ControllableLlmClient _inner;
  int calls = 0;
  final List<List<LlmMessage>> prompts = [];

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) {
    calls++;
    prompts.add(messages);
    return _inner.completeReply(
      space: space,
      messages: messages,
      cancelToken: cancelToken,
    );
  }

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) {
    throw UnimplementedError();
  }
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

class _RecordingSessionRepository extends LocalSessionRepository {
  _RecordingSessionRepository(super.database, super.files, super.assets);

  int streamingWrites = 0;
  int writesAfterDispose = 0;
  bool disposed = false;
  LocalMessageStatus? lastStatus;

  @override
  Future<void> updateAssistantMessage({
    required SpaceId space,
    required String messageId,
    required String text,
    required LocalMessageStatus status,
    String? errorCode,
    String? errorMessage,
  }) {
    if (disposed) {
      writesAfterDispose++;
    }
    if (status == LocalMessageStatus.streaming) {
      streamingWrites++;
    }
    lastStatus = status;
    return super.updateAssistantMessage(
      space: space,
      messageId: messageId,
      text: text,
      status: status,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }
}

final class _CountingAudioRepository extends LocalSessionRepository {
  _CountingAudioRepository(super.database, super.files, super.assets);

  int batchAudioCalls = 0;
  int singleMessageAudioCalls = 0;

  @override
  Future<Map<String, List<LocalAudioSegment>>> listAudioSegmentsByMessage(
    SpaceId space,
    Iterable<String> messageIds,
  ) {
    batchAudioCalls++;
    return super.listAudioSegmentsByMessage(space, messageIds);
  }

  @override
  Future<List<LocalAudioSegment>> listAudioSegments(
    SpaceId space,
    String messageId,
  ) {
    singleMessageAudioCalls++;
    return super.listAudioSegments(space, messageId);
  }
}

final class _GatedSessionRepository extends LocalSessionRepository {
  _GatedSessionRepository(super.database, super.files, super.assets);

  final Completer<void> deleteAudioGate = Completer<void>();
  int deleteAudioCalls = 0;

  @override
  Future<int> deleteMessageAudio({
    required SpaceId space,
    required String messageId,
  }) async {
    deleteAudioCalls++;
    await deleteAudioGate.future;
    return super.deleteMessageAudio(space: space, messageId: messageId);
  }
}

final class _GatedSynthesizingRepository extends LocalSessionRepository {
  _GatedSynthesizingRepository(
    super.database,
    super.files,
    super.assets, {
    this.gateSynthesizing = true,
    this.sessionOverride,
  });

  final Completer<void> synthesizingStarted = Completer<void>();
  final Completer<void> releaseSynthesizing = Completer<void>();
  final LocalSession? sessionOverride;
  bool _gated = false;
  bool gateSynthesizing;

  void armSynthesizingGate() {
    gateSynthesizing = true;
  }

  @override
  Future<LocalSession?> getSession(SpaceId space, String sessionId) async {
    final override = sessionOverride;
    if (override != null && sessionId == override.id) {
      return override;
    }
    return super.getSession(space, sessionId);
  }

  @override
  Future<LocalAudioSegment?> updateAudioSegment({
    required SpaceId space,
    required String segmentId,
    required LocalAudioStatus status,
    String? relativePath,
    String? errorCode,
    String? errorMessage,
  }) async {
    final updated = await super.updateAudioSegment(
      space: space,
      segmentId: segmentId,
      status: status,
      relativePath: relativePath,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    if (status == LocalAudioStatus.synthesizing &&
        gateSynthesizing &&
        !_gated) {
      _gated = true;
      synthesizingStarted.complete();
      await releaseSynthesizing.future;
    }
    return updated;
  }
}

final class _FailingAudioSegmentRepository extends LocalSessionRepository {
  _FailingAudioSegmentRepository(super.database, super.files, super.assets);

  int ensureAudioCalls = 0;

  @override
  Future<LocalAudioSegment> ensureAudioSegment({
    required SpaceId space,
    required String sessionId,
    required String messageId,
    required int seq,
    required String text,
  }) async {
    ensureAudioCalls++;
    throw StateError('injected audio row failure');
  }
}

final class _FailingLoadRepository extends LocalSessionRepository {
  _FailingLoadRepository(super.database, super.files, super.assets);

  bool failGetSession = true;

  @override
  Future<LocalSession?> getSession(SpaceId space, String sessionId) async {
    if (failGetSession) {
      throw StateError('injected session read failure');
    }
    return super.getSession(space, sessionId);
  }
}

final class _OverriddenSessionRepository extends LocalSessionRepository {
  _OverriddenSessionRepository(
    super.database,
    super.files,
    super.assets, {
    required this.session,
  });

  final LocalSession session;

  @override
  Future<LocalSession?> getSession(SpaceId space, String sessionId) async {
    if (sessionId == session.id) {
      return session;
    }
    return super.getSession(space, sessionId);
  }
}

final class _ThrowingResolveFileStore extends LocalAiFileStore {
  _ThrowingResolveFileStore(super.root);

  @override
  Future<File?> resolveRelative(String relativePath) async {
    throw StateError('injected recording check failure');
  }
}

final class _ChatFixture {
  _ChatFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.voices,
    required this.roles,
    required this.assets,
    required this.sessions,
    required this.session,
  });

  static Future<_ChatFixture> create() async {
    final root = await Directory.systemTemp.createTemp('local-chat-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final voices = LocalVoiceRepository(db);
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
      voice: VoiceSnapshot.forTest(),
      autoPlay: true,
    );
    return _ChatFixture(
      root: root,
      db: db,
      files: files,
      voices: voices,
      roles: roles,
      assets: assets,
      sessions: sessions,
      session: session,
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final LocalVoiceRepository voices;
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

void main() {
  late _ChatFixture fixture;

  Future<LocalSession> createSceneSession(StructuredChatScene scene) async {
    final space = SpaceId.guest();
    return fixture.sessions.createSession(
      space: space,
      mode: LocalChatMode.structured,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await fixture.defaultRoleResolution(space),
      voice: VoiceSnapshot.forTest(),
      languageName: '英语',
      level: 'B1',
      topic: '点咖啡',
      scene: scene,
      autoPlay: true,
    );
  }

  LocalChatController sceneChatController(
    LocalSession session,
    LlmClient llm, [
    FakeGatewayTtsSynthesizer? tts,
  ]) {
    final output = RecordingAudioOutput();
    return LocalChatController(
      space: SpaceId.guest(),
      sessionId: session.id,
      sessions: fixture.sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts:
            tts ??
            FakeGatewayTtsSynthesizer(
              List.filled(4, Uint8List.fromList([1]), growable: true),
            ),
        assets: fixture.assets,
        files: fixture.files,
        delay: (_) async {},
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
  }

  LocalChatController generalChatController({
    required LlmClient llm,
    LocalSessionRepository? sessionsOverride,
    FakeGatewayTtsSynthesizer? tts,
    RecordingAudioOutput? output,
    String? sessionId,
    Future<CloudEngineSnapshot?> Function()? captureLlmSnapshot,
  }) {
    final audio = output ?? RecordingAudioOutput();
    return LocalChatController(
      space: SpaceId.guest(),
      sessionId: sessionId ?? fixture.session.id,
      sessions: sessionsOverride ?? fixture.sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: tts ?? FakeGatewayTtsSynthesizer([]),
        assets: fixture.assets,
        files: fixture.files,
        delay: (_) async {},
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(audio),
      playbackQueue: AudioPlaybackQueue(audio),
      captureLlmSnapshot: captureLlmSnapshot,
    );
  }

  Future<LocalSession> createDesignSession() async {
    final space = SpaceId.guest();
    final role = await fixture.roles.createRole(
      space,
      const ConversationRoleDraft(
        name: 'Mia',
        tagline: '在伦敦读设计的学生',
        templateId: 'peer_roommate',
        directorPrompt: '【角色】Mia\n【表演】自然、松弛，句尾轻。',
        directorFields: DirectorFields(
          identity: '在伦敦读设计的学生',
          speechHabits: '像同龄朋友一样自然回应。',
          performance: '自然、松弛，句尾轻。',
          languagePractice: '用目标语言聊天。',
        ),
      ),
    );
    final resolution = await fixture.roles.resolveRole(space, role.id);
    return fixture.sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      voice: const VoiceSnapshot(
        profileName: 'Mia 的设计音色',
        sourceKind: VoiceSourceKind.design,
        designPrompt: '二十岁出头，音色自然松弛，像刚下课的年轻人。',
      ),
      autoPlay: true,
    );
  }

  Future<LocalSession> createFishSessionWithRoleShapedVoice() async {
    final space = SpaceId.guest();
    final stored = await fixture.sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: TtsExecutionContext.fish(
        model: FishTtsModel.s3Pro,
        referenceId: 'fish-reference',
      ),
      role: await fixture.defaultRoleResolution(space),
      autoPlay: true,
    );
    return LocalSession(
      id: stored.id,
      spaceId: stored.spaceId,
      title: stored.title,
      mode: stored.mode,
      languageCode: stored.languageCode,
      languageName: stored.languageName,
      level: stored.level,
      topic: stored.topic,
      roleSnapshot: const ConversationRoleSnapshot(
        roleId: 'role-shaped',
        name: 'Mia',
        tagline: '测试角色',
        directorPrompt: 'Fish 会话不得使用导演提示词。',
        templateId: 'peer_roommate',
        revision: 1,
      ),
      voiceSnapshot: const VoiceSnapshot(
        profileName: 'Mia 的声音',
        sourceKind: VoiceSourceKind.design,
        designPrompt: 'Fish 会话不得使用这个设计音色。',
      ),
      ttsContext: stored.ttsContext,
      autoPlay: stored.autoPlay,
      status: stored.status,
      createdAt: stored.createdAt,
      updatedAt: stored.updatedAt,
      conversationNumber: stored.conversationNumber,
      scene: stored.scene,
      sceneConfirmedAt: stored.sceneConfirmedAt,
      sceneOpeningMessageId: stored.sceneOpeningMessageId,
    );
  }

  setUp(() async {
    fixture = await _ChatFixture.create();
  });

  tearDown(() async {
    await fixture.close();
  });

  test('load batches audio segments once', () async {
    final space = SpaceId.guest();
    final sessions = _CountingAudioRepository(
      fixture.db,
      fixture.files,
      fixture.assets,
    );
    await sessions.appendUserMessage(space, fixture.session.id, 'Hello');
    final controller = generalChatController(
      llm: ControllableLlmClient(),
      sessionsOverride: sessions,
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(sessions.batchAudioCalls, 1);
    expect(sessions.singleMessageAudioCalls, 0);
    expect(controller.state.audioByMessage, isNotEmpty);
  });

  test('load checks every voice message for a missing recording', () async {
    final space = SpaceId.guest();
    final kept = await fixture.sessions.appendVoiceUserMessage(
      space: space,
      sessionId: fixture.session.id,
      transcript: 'kept',
      audioBytes: Uint8List.fromList([1, 2]),
      mimeType: 'audio/mp4',
      duration: 1000,
    );
    final broken = await fixture.sessions.appendVoiceUserMessage(
      space: space,
      sessionId: fixture.session.id,
      transcript: 'broken',
      audioBytes: Uint8List.fromList([3, 4]),
      mimeType: 'audio/mp4',
      duration: 1000,
    );
    final segments = await fixture.sessions.listAudioSegments(space, broken.id);
    final recording = segments.firstWhere(
      (segment) => segment.kind == LocalAudioKind.recording,
    );
    await fixture.files.deleteRelative(recording.relativePath!);
    final controller = generalChatController(llm: ControllableLlmClient());
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.state.missingRecordingIds, {broken.id});
    expect(controller.state.missingRecordingIds, isNot(contains(kept.id)));
  });

  test('load failure leaves loading and exposes a retryable state', () async {
    final sessions = _FailingLoadRepository(
      fixture.db,
      fixture.files,
      fixture.assets,
    );
    final controller = generalChatController(
      llm: ControllableLlmClient(),
      sessionsOverride: sessions,
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.state.loading, isFalse);
    expect(controller.state.loadFailed, isTrue);
    expect(controller.state.loadErrorMessage, '对话加载失败，请重试');

    sessions.failGetSession = false;
    await controller.load();

    expect(controller.state.loading, isFalse);
    expect(controller.state.loadFailed, isFalse);
    expect(controller.state.session?.id, fixture.session.id);
  });

  test(
    'recording check failure only marks that voice message missing',
    () async {
      final space = SpaceId.guest();
      final voice = await fixture.sessions.appendVoiceUserMessage(
        space: space,
        sessionId: fixture.session.id,
        transcript: 'hello',
        audioBytes: Uint8List.fromList([1, 2]),
        mimeType: 'audio/mp4',
        duration: 1000,
      );
      final controller = LocalChatController(
        space: space,
        sessionId: fixture.session.id,
        sessions: fixture.sessions,
        llm: ControllableLlmClient(),
        audioService: SegmentAudioService(
          space: space,
          tts: FakeGatewayTtsSynthesizer([]),
          assets: fixture.assets,
          files: fixture.files,
          delay: (_) async {},
        ),
        files: _ThrowingResolveFileStore(fixture.root),
        incrementalPlayback: IncrementalPlaybackQueue(RecordingAudioOutput()),
        playbackQueue: AudioPlaybackQueue(RecordingAudioOutput()),
      );
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.state.loading, isFalse);
      expect(controller.state.loadFailed, isFalse);
      expect(controller.state.messages, hasLength(1));
      expect(controller.state.missingRecordingIds, {voice.id});
    },
  );
  test('generated speech completion reveals its matching text', () async {
    final llm = ControllableLlmClient();
    final speech = Completer<Uint8List>();
    final tts = FakeGatewayTtsSynthesizer([speech.future]);
    final output = RecordingAudioOutput();
    await fixture.sessions.setAutoPlay(
      SpaceId.guest(),
      fixture.session.id,
      false,
    );
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: fixture.session.id,
      sessions: fixture.sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: tts,
        assets: fixture.assets,
        files: fixture.files,
        delay: (_) async {},
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    addTearDown(controller.dispose);
    await controller.load();

    final sending = controller.send('Say hello');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('你好。');
    await _waitUntil(() => tts.calls == 1);
    expect(tts.voices.single.style.instruction, isNotEmpty);
    expect(controller.state.messages.last.text, isEmpty);

    speech.complete(Uint8List.fromList([1]));
    await _waitUntil(() => controller.state.messages.last.text == '你好。');
    await llm.close();
    await sending;
  });

  test(
    'Fish chat synthesis uses its session context despite role voice',
    () async {
      final session = await createFishSessionWithRoleShapedVoice();
      final sessions = _OverriddenSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        session: session,
      );
      await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1, 2, 3]),
      ]);
      final controller = generalChatController(
        llm: llm,
        sessionsOverride: sessions,
        sessionId: session.id,
        tts: tts,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await sending;

      expect(tts.contexts.single.provider, TtsProviderKind.fish);
      expect(tts.contexts.single.fishReferenceId, 'fish-reference');
      expect(tts.cloneSamples.single, isNull);
    },
  );

  test('MiMo chat synthesis uses its session context', () async {
    await fixture.sessions.setAutoPlay(
      SpaceId.guest(),
      fixture.session.id,
      false,
    );
    final llm = ControllableLlmClient();
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([1, 2, 3]),
    ]);
    final controller = generalChatController(llm: llm, tts: tts);
    addTearDown(controller.dispose);
    await controller.load();

    final sending = controller.send('Say hello');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Hello.');
    await sending;

    expect(tts.contexts.single.provider, TtsProviderKind.mimo);
  });

  test(
    'Fish chat persists provider-specific TTS failure and retry recovers',
    () async {
      final session = await createFishSessionWithRoleShapedVoice();
      final sessions = _OverriddenSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        session: session,
      );
      await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(
          TtsFailureKind.invalidResponse,
          message: 'Fish Audio 返回了无法识别的音频响应',
        ),
      ]);
      final controller = generalChatController(
        llm: llm,
        sessionsOverride: sessions,
        sessionId: session.id,
        tts: tts,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await sending;

      final assistant = controller.state.messages.last;
      final failed = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      expect(tts.contexts.single.provider, TtsProviderKind.fish);
      expect(failed.status, LocalAudioStatus.failed);
      expect(failed.errorCode, LocalAiFailureCode.invalidResponse.name);
      expect(failed.errorMessage, 'Fish Audio 返回了无法识别的音频响应');
      final failedState = controller.state.audioByMessage[assistant.id]!.single;
      expect(failedState.status, LocalAudioStatus.failed);
      expect(failedState.errorCode, LocalAiFailureCode.invalidResponse.name);
      expect(failedState.errorMessage, 'Fish Audio 返回了无法识别的音频响应');

      tts.responses.add(Uint8List.fromList([4, 5, 6]));
      await controller.retryFailedAudio(assistant.id, failed.seq);

      final retried = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      expect(tts.contexts.last.provider, TtsProviderKind.fish);
      expect(retried.status, LocalAudioStatus.ready);
      expect(retried.relativePath, isNotNull);
      expect(
        controller.state.audioByMessage[assistant.id]!.single.status,
        LocalAudioStatus.ready,
      );
    },
  );

  test('failed audio retry persists an unexpected failure', () async {
    final session = await createFishSessionWithRoleShapedVoice();
    final sessions = _OverriddenSessionRepository(
      fixture.db,
      fixture.files,
      fixture.assets,
      session: session,
    );
    await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
    final llm = ControllableLlmClient();
    final tts = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.invalidResponse),
    ]);
    final controller = generalChatController(
      llm: llm,
      sessionsOverride: sessions,
      sessionId: session.id,
      tts: tts,
    );
    addTearDown(controller.dispose);
    await controller.load();

    final sending = controller.send('Say hello');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Hello.');
    await sending;

    final assistant = controller.state.messages.last;
    final failed = (await fixture.sessions.listAudioSegments(
      SpaceId.guest(),
      assistant.id,
    )).single;
    tts.responses.add(Exception('unexpected synthesis failure'));
    await controller.retryFailedAudio(assistant.id, failed.seq);

    final retried = (await fixture.sessions.listAudioSegments(
      SpaceId.guest(),
      assistant.id,
    )).single;
    expect(retried.status, LocalAudioStatus.failed);
    expect(retried.errorCode, LocalAiFailureCode.unknown.name);
    expect(retried.errorMessage, '音频生成失败，可稍后重试');
    final failedState = controller.state.audioByMessage[assistant.id]!.single;
    expect(failedState.status, LocalAudioStatus.failed);
    expect(failedState.errorCode, LocalAiFailureCode.unknown.name);
    expect(failedState.errorMessage, '音频生成失败，可稍后重试');
    expect(
      controller.state.retryingAudioMessageIds,
      isNot(contains(assistant.id)),
    );
  });

  test(
    'failed audio retry is single-flight and exposes busy until success',
    () async {
      final session = await createFishSessionWithRoleShapedVoice();
      final sessions = _OverriddenSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        session: session,
      );
      await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(TtsFailureKind.network, message: '网络连接失败，请检查网络'),
      ]);
      final controller = generalChatController(
        llm: llm,
        sessionsOverride: sessions,
        sessionId: session.id,
        tts: tts,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await sending;

      final assistant = controller.state.messages.last;
      final failed = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      final gate = Completer<Uint8List>();
      tts.responses.add(gate.future);

      final first = controller.retryFailedAudio(assistant.id, failed.seq);
      final second = controller.retryFailedAudio(assistant.id, failed.seq);
      await _waitUntil(() => tts.calls >= 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final callsWhilePending = tts.calls;
      final segmentWhilePending =
          controller.state.audioByMessage[assistant.id]!.single;

      gate.complete(Uint8List.fromList([4, 5, 6]));
      await Future.wait([first, second]);

      expect(callsWhilePending, 2);
      expect(segmentWhilePending.status, LocalAudioStatus.synthesizing);
      expect(segmentWhilePending.errorCode, isNull);
      expect(segmentWhilePending.errorMessage, isNull);
      expect(
        controller.state.audioByMessage[assistant.id]!.single.status,
        LocalAudioStatus.ready,
      );
      expect(
        controller.state.retryingAudioMessageIds,
        isNot(contains(assistant.id)),
      );
    },
  );

  test(
    'manual replay cannot synthesize while failed audio retry is busy',
    () async {
      final session = await createFishSessionWithRoleShapedVoice();
      final sessions = _OverriddenSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        session: session,
      );
      await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(TtsFailureKind.network),
      ]);
      final controller = generalChatController(
        llm: llm,
        sessionsOverride: sessions,
        sessionId: session.id,
        tts: tts,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await sending;

      final assistant = controller.state.messages.last;
      final failed = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      final gate = Completer<Uint8List>();
      tts.responses.add(gate.future);

      final retrying = controller.retryFailedAudio(assistant.id, failed.seq);
      await _waitUntil(() => tts.calls == 2);
      await controller.replayMessage(assistant.id);
      final callsWhilePending = tts.calls;

      gate.complete(Uint8List.fromList([7, 8, 9]));
      await retrying;

      expect(callsWhilePending, 2);
      expect(
        controller.state.audioByMessage[assistant.id]!.single.status,
        LocalAudioStatus.ready,
      );
    },
  );

  test(
    'failed audio retry cannot synthesize while manual replay is busy',
    () async {
      final session = await createFishSessionWithRoleShapedVoice();
      final sessions = _OverriddenSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        session: session,
      );
      await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(TtsFailureKind.network),
      ]);
      final controller = generalChatController(
        llm: llm,
        sessionsOverride: sessions,
        sessionId: session.id,
        tts: tts,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await sending;

      final assistant = controller.state.messages.last;
      final failed = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      final gate = Completer<Uint8List>();
      tts.responses.add(gate.future);

      final replaying = controller.replayMessage(assistant.id);
      await _waitUntil(() => tts.calls == 2);
      final retrying = controller.retryFailedAudio(assistant.id, failed.seq);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final callsWhilePending = tts.calls;

      gate.complete(Uint8List.fromList([13, 14, 15]));
      await Future.wait([replaying, retrying]);

      expect(callsWhilePending, 2);
      expect(
        controller.state.audioByMessage[assistant.id]!.single.status,
        LocalAudioStatus.ready,
      );
    },
  );

  test('failed audio retry and replay are blocked while generating', () async {
    final session = await createFishSessionWithRoleShapedVoice();
    final sessions = _OverriddenSessionRepository(
      fixture.db,
      fixture.files,
      fixture.assets,
      session: session,
    );
    await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
    final llm = ControllableLlmClient();
    final tts = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.network),
      Uint8List.fromList([10, 11, 12]),
    ]);
    final controller = generalChatController(
      llm: llm,
      sessionsOverride: sessions,
      sessionId: session.id,
      tts: tts,
    );
    addTearDown(controller.dispose);
    await controller.load();

    final firstSend = controller.send('Say hello');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Hello.');
    await firstSend;

    final assistant = controller.state.messages.last;
    final failed = (await fixture.sessions.listAudioSegments(
      SpaceId.guest(),
      assistant.id,
    )).single;
    final nextSend = controller.send('Say something else');
    await _waitUntil(() => llm.hasPendingReply && controller.state.generating);
    final callsBeforeActions = tts.calls;

    await controller.retryFailedAudio(assistant.id, failed.seq);
    await controller.replayMessage(assistant.id);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(tts.calls, callsBeforeActions);

    llm.complete('Next reply.');
    await nextSend;
  });

  test(
    'generation transition after synth status write aborts billable retry',
    () async {
      final session = await createFishSessionWithRoleShapedVoice();
      final sessions = _GatedSynthesizingRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        gateSynthesizing: false,
        sessionOverride: session,
      );
      await sessions.setAutoPlay(SpaceId.guest(), session.id, false);
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(TtsFailureKind.network, message: '网络连接失败，请检查网络'),
        Uint8List.fromList([1, 2, 3]),
        Uint8List.fromList([4, 5, 6]),
      ]);
      final controller = generalChatController(
        llm: llm,
        sessionsOverride: sessions,
        sessionId: session.id,
        tts: tts,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final firstSend = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await firstSend;

      final assistant = controller.state.messages.last;
      final failed = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      expect(failed.status, LocalAudioStatus.failed);
      expect(tts.calls, 1);

      sessions.armSynthesizingGate();
      final retrying = controller.retryFailedAudio(assistant.id, failed.seq);
      await sessions.synthesizingStarted.future;

      final nextSend = controller.send('Trigger another reply');
      await _waitUntil(
        () => controller.state.generating && llm.hasPendingReply,
      );
      sessions.releaseSynthesizing.complete();
      await retrying;

      final callsAfterAbort = tts.calls;
      final persistedAfterAbort = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      final stateAfterAbort =
          controller.state.audioByMessage[assistant.id]!.single;
      final busyAfterAbort = controller.state.retryingAudioMessageIds.contains(
        assistant.id,
      );

      llm.complete('Next reply.');
      await nextSend;

      expect(callsAfterAbort, 1);
      expect(persistedAfterAbort.status, LocalAudioStatus.failed);
      expect(persistedAfterAbort.errorCode, failed.errorCode);
      expect(persistedAfterAbort.errorMessage, failed.errorMessage);
      expect(stateAfterAbort.status, LocalAudioStatus.failed);
      expect(stateAfterAbort.errorCode, failed.errorCode);
      expect(stateAfterAbort.errorMessage, failed.errorMessage);
      expect(busyAfterAbort, isFalse);
    },
  );

  test(
    'bubble inserts a display space after punctuation hidden by a tag',
    () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
      ]);
      final output = RecordingAudioOutput();
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello,[表演:轻声]world.');
      await llm.close();
      await sending;

      final assistant = controller.state.messages.last;
      expect(assistant.text, 'Hello, world.');
      expect(tts.texts, ['Hello,[轻声]world.']);
    },
  );
  test(
    'bubble inserts a display space across tagged sentence segments',
    () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
        Uint8List.fromList([2]),
      ]);
      final output = RecordingAudioOutput();
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Continue.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello![表演:轻声]Next.');
      await llm.close();
      await sending;

      final assistant = controller.state.messages.last;
      expect(assistant.text, 'Hello! Next.');
      expect(tts.texts, ['Hello!', '[轻声]Next.']);
    },
  );
  test(
    'bubble keeps spaces when a sentence has more than two TTS tags',
    () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
      ]);
      final output = RecordingAudioOutput();
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Continue.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete(
        'what[表演:好奇]do you like[表演:轻松]to do '
        'when[表演:温和]you are[表演:愉快]free.',
      );
      await llm.close();
      await sending;

      final assistant = controller.state.messages.last;
      expect(assistant.text, 'what do you like to do when you are free.');
      expect(tts.texts, ['what[好奇]do you like[轻松]to do when you are free.']);
    },
  );
  test('trims trailing whitespace after removed performance tags', () async {
    final llm = ControllableLlmClient();
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([1]),
    ]);
    final output = RecordingAudioOutput();
    final controller = generalChatController(
      llm: llm,
      tts: tts,
      output: output,
    );
    addTearDown(controller.dispose);
    await controller.load();

    final sending = controller.send('Continue.');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Hello! [表演:轻声]   ');
    await llm.close();
    await sending;

    expect(controller.state.messages.last.text, 'Hello!');
  });

  test(
    'performance tags stay hidden while speech keeps converted labels',
    () async {
      final llm = RecordingLlmClient(
        '[表演:低声]I am[表演:轻声]tired. [表演:轻笑]But okay.',
      );
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
        Uint8List.fromList([2]),
      ]);
      final output = RecordingAudioOutput();
      await fixture.sessions.setAutoPlay(
        SpaceId.guest(),
        fixture.session.id,
        false,
      );
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(controller.dispose);
      await controller.load();

      await controller.send('How are you?');

      final assistant = controller.state.messages.last;
      expect(assistant.text, 'I am tired. But okay.');
      expect(assistant.status, LocalMessageStatus.complete);
      expect(tts.texts, ['[低声]I am[轻声]tired.', '[轻笑]But okay.']);
    },
  );

  test(
    'audio row failure preserves all sentences drained by the splitter',
    () async {
      final repository = _FailingAudioSegmentRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
      );
      final llm = RecordingLlmClient(
        '[表演:低声]First sentence. Second sentence. Third sentence.',
      );
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: repository,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: fixture.assets,
          files: fixture.files,
          delay: (_) async {},
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      addTearDown(controller.dispose);
      await controller.load();

      await controller.send('Tell me what happened.');

      const expected = 'First sentence. Second sentence. Third sentence.';
      final assistant = controller.state.messages.last;
      expect(assistant.text, expected);
      expect(assistant.text, isNot(contains('[表演:')));
      expect(assistant.status, LocalMessageStatus.interrupted);
      expect(repository.ensureAudioCalls, 1);

      final persisted = await fixture.sessions.listMessages(
        SpaceId.guest(),
        fixture.session.id,
      );
      expect(persisted.last.text, expected);
      expect(persisted.last.status, LocalMessageStatus.interrupted);
    },
  );

  test(
    'legacy session without a role snapshot still streams and voices text',
    () async {
      await (fixture.db.update(
        fixture.db.chatSessions,
      )..where((table) => table.id.equals(fixture.session.id))).write(
        app_db.ChatSessionsCompanion(
          roleSnapshotJson: const Value<String?>(null),
        ),
      );
      final legacy = await fixture.sessions.getSession(
        SpaceId.guest(),
        fixture.session.id,
      );
      expect(legacy?.roleSnapshot, isNull);

      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([3]),
      ]);
      final output = RecordingAudioOutput();
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
        sessionId: legacy!.id,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('[表演:低声]Hello.');
      await llm.close();
      await sending;

      expect(controller.state.messages.last.text, 'Hello.');
      expect(tts.texts, ['[低声]Hello.']);
      expect(output.paths, hasLength(1));
    },
  );

  test('complete reply is split into sentence audio segments', () async {
    final llm = RecordingLlmClient('Once upon a time. The end.');
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([1]),
      Uint8List.fromList([2]),
    ]);
    final output = RecordingAudioOutput();
    await fixture.sessions.setAutoPlay(
      SpaceId.guest(),
      fixture.session.id,
      false,
    );
    final controller = generalChatController(
      llm: llm,
      tts: tts,
      output: output,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await controller.send('Tell me a short story.');

    expect(controller.state.messages.last.status, LocalMessageStatus.complete);
    expect(tts.texts, ['Once upon a time.', 'The end.']);
  });

  test('code generation is refused without calling the model', () async {
    final llm = ControllableLlmClient();
    final output = RecordingAudioOutput();
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: fixture.session.id,
      sessions: fixture.sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: fixture.assets,
        files: fixture.files,
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    addTearDown(controller.dispose);
    await controller.load();

    await controller.send('帮我生成一段 Python 代码');

    expect(llm.hasPendingReply, isFalse);
    expect(controller.state.messages.last.role, 'assistant');
    expect(controller.state.messages.last.text, LocalAiScopeGuard.codeRefusal);
    expect(controller.state.messages.last.status, LocalMessageStatus.complete);
    expect(controller.state.generating, isFalse);
  });

  test('overlong input is rejected locally', () async {
    final llm = ControllableLlmClient();
    final output = RecordingAudioOutput();
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: fixture.session.id,
      sessions: fixture.sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: fixture.assets,
        files: fixture.files,
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    addTearDown(controller.dispose);
    await controller.load();

    await controller.send(
      'x' * (LocalAiContextPolicy.maxCurrentInputChars + 1),
    );

    expect(llm.hasPendingReply, isFalse);
    expect(controller.state.errorCode, 'inputTooLong');
    expect(controller.state.messages, isEmpty);
  });

  test(
    'failure before visible content removes the assistant message',
    () async {
      final llm = ControllableLlmClient();
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: fixture.sessions,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: fixture.assets,
          files: fixture.files,
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.emitError(const LlmException(LlmFailureKind.unauthorized));
      await llm.close();
      await sending;

      expect(
        controller.state.messages.where(
          (message) => message.role == 'assistant',
        ),
        isEmpty,
      );
      expect(controller.state.errorCode, 'unauthorized');
    },
  );

  test(
    'an unauthorized reply names the API Key, not a generic failure',
    () async {
      final llm = ControllableLlmClient();
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: fixture.sessions,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: fixture.assets,
          files: fixture.files,
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.emitError(const LlmException(LlmFailureKind.unauthorized));
      await llm.close();
      await sending;

      expect(controller.state.errorCode, 'unauthorized');
      // The chat keeps the kind-specific copy, so an auth problem stays
      // distinguishable from a wrong address, a missing model or the network.
      expect(
        controller.state.errorMessage,
        llmSafeMessageForKind(LlmFailureKind.unauthorized),
      );
      expect(controller.state.errorMessage, contains('API Key'));
      expect(controller.state.errorMessage, isNot(contains('LLM 请求失败')));
    },
  );

  test(
    'failure after a pending request removes empty assistant content',
    () async {
      final llm = ControllableLlmClient();
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: fixture.sessions,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([
            Uint8List.fromList([1]),
          ]),
          assets: fixture.assets,
          files: fixture.files,
          delay: (_) async {},
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.emitError(const LlmException(LlmFailureKind.network));
      await llm.close();
      await sending;

      expect(
        controller.state.messages.where(
          (message) => message.role == 'assistant',
        ),
        isEmpty,
      );
      expect(controller.state.errorCode, 'network');
    },
  );

  test(
    'legacy auto-play off still plays and replay uses cached audio',
    () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
        Uint8List.fromList([2]),
      ]);
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: fixture.sessions,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: tts,
          assets: fixture.assets,
          files: fixture.files,
          delay: (_) async {},
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      addTearDown(controller.dispose);
      await fixture.sessions.setAutoPlay(
        SpaceId.guest(),
        fixture.session.id,
        false,
      );
      await controller.load();

      final sending = controller.send('Hello. Next sentence.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello. Next sentence.');
      await llm.close();
      await sending;

      expect(output.paths, isNotEmpty);
      final assistant = controller.state.messages.last;
      final segments = controller.state.audioByMessage[assistant.id]!;
      expect(
        segments.every((segment) => segment.status == LocalAudioStatus.ready),
        isTrue,
      );
      final callsAfterGeneration = tts.calls;

      await controller.replayMessage(assistant.id);
      expect(output.paths.length, greaterThan(1));
      expect(tts.calls, callsAfterGeneration);
    },
  );
  test('stopping a pending request removes the empty assistant row', () async {
    final repository = _RecordingSessionRepository(
      fixture.db,
      fixture.files,
      fixture.assets,
    );
    final llm = ControllableLlmClient();
    final output = RecordingAudioOutput();
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: fixture.session.id,
      sessions: repository,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeGatewayTtsSynthesizer([]),
        assets: fixture.assets,
        files: fixture.files,
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    await controller.load();

    final sending = controller.send('Hello');
    await _waitUntil(() => llm.hasPendingReply);
    final aborted = controller.send('Stop.');
    llm.emitError(const LlmException(LlmFailureKind.network));
    await llm.close();
    await sending;
    await aborted;

    expect(controller.state.errorCode, 'network');

    expect(
      controller.state.messages.where((message) => message.role == 'assistant'),
      isEmpty,
    );
    expect(controller.state.generating, isFalse);
    controller.dispose();
  });

  test(
    'stopping in-flight synthesis persists a terminal audio failure',
    () async {
      await fixture.sessions.setAutoPlay(
        SpaceId.guest(),
        fixture.session.id,
        false,
      );
      final speech = Completer<Uint8List>();
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([speech.future]);
      final controller = generalChatController(llm: llm, tts: tts);
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.send('Say hello.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await _waitUntil(() => tts.calls == 1);

      final assistant = controller.state.messages.last;
      final beforeStop = await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      );
      expect(beforeStop.single.status, LocalAudioStatus.synthesizing);

      await controller.stopGeneration();
      speech.complete(Uint8List.fromList([1, 2, 3]));
      await sending;

      final reloadedSession = await fixture.sessions.getSession(
        SpaceId.guest(),
        fixture.session.id,
      );
      final reloaded = await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      );
      expect(reloadedSession, isNotNull);
      expect(reloaded.single.status, LocalAudioStatus.failed);
      expect(reloaded.single.errorCode, LocalAiFailureCode.cancelled.name);
      expect(reloaded.single.relativePath, isNull);
    },
  );

  test(
    'dispose during synthesizing transition finalizes the leased segment',
    () async {
      await fixture.sessions.setAutoPlay(
        SpaceId.guest(),
        fixture.session.id,
        false,
      );
      final repository = _GatedSynthesizingRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
      );
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer(const []);
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: repository,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: tts,
          assets: fixture.assets,
          files: fixture.files,
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(RecordingAudioOutput()),
        playbackQueue: AudioPlaybackQueue(RecordingAudioOutput()),
      );
      await controller.load();

      final sending = controller.send('Say hello.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await repository.synthesizingStarted.future;
      final assistant = controller.state.messages.last;

      final beforeDispose = await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      );
      expect(beforeDispose.single.status, LocalAudioStatus.synthesizing);

      controller.dispose();
      repository.releaseSynthesizing.complete();
      await sending;

      final reloaded = await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      );
      expect(reloaded.single.status, LocalAudioStatus.failed);
      expect(reloaded.single.errorCode, LocalAiFailureCode.cancelled.name);
      expect(tts.calls, 0);
    },
  );

  test(
    'disposed synthesizing attempt cannot clobber a newer ready lease',
    () async {
      await fixture.sessions.setAutoPlay(
        SpaceId.guest(),
        fixture.session.id,
        false,
      );
      final repository = _GatedSynthesizingRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
      );
      final llm = ControllableLlmClient();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: repository,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer(const []),
          assets: fixture.assets,
          files: fixture.files,
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(RecordingAudioOutput()),
        playbackQueue: AudioPlaybackQueue(RecordingAudioOutput()),
      );
      await controller.load();

      final sending = controller.send('Say hello.');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello.');
      await repository.synthesizingStarted.future;
      final assistant = controller.state.messages.last;
      final segment = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;

      controller.dispose();

      final newerLease = await fixture.sessions.updateAudioSegment(
        space: SpaceId.guest(),
        segmentId: segment.id,
        status: LocalAudioStatus.synthesizing,
      );
      final newerPath = await fixture.files.writeAudioSegment(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        messageId: assistant.id,
        seq: segment.seq,
        bytes: Uint8List.fromList([9, 8, 7]),
      );
      final finalized = await fixture.sessions.finalizeAudioSegmentIfCurrent(
        space: SpaceId.guest(),
        segmentId: segment.id,
        expectedUpdatedAt: newerLease!.updatedAt,
        status: LocalAudioStatus.ready,
        relativePath: newerPath,
      );
      expect(finalized, isTrue);

      repository.releaseSynthesizing.complete();
      await sending;

      final reloaded = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        assistant.id,
      )).single;
      expect(reloaded.status, LocalAudioStatus.ready);
      expect(reloaded.relativePath, newerPath);
      expect(reloaded.errorCode, isNull);
    },
  );

  test(
    'dispose before a reply completes does not write assistant content',
    () async {
      final repository = _RecordingSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
      );
      final llm = ControllableLlmClient();
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        sessions: repository,
        llm: llm,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([
            Uint8List.fromList([1]),
          ]),
          assets: fixture.assets,
          files: fixture.files,
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      await controller.load();

      final sending = controller.send('Hello');
      await _waitUntil(() => llm.hasPendingReply);
      controller.dispose();
      repository.disposed = true;
      llm.complete('A complete reply.');
      await llm.close();
      await sending;

      expect(repository.writesAfterDispose, 0);
    },
  );
  test('sentence TTS jobs may run concurrently in playback order', () async {
    final llm = RecordingLlmClient('One. Two. ');
    final first = Completer<Uint8List>();
    final second = Completer<Uint8List>();
    final tts = FakeGatewayTtsSynthesizer([first.future, second.future]);
    final output = RecordingAudioOutput();
    await fixture.sessions.setAutoPlay(
      SpaceId.guest(),
      fixture.session.id,
      false,
    );
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: fixture.session.id,
      sessions: fixture.sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: tts,
        assets: fixture.assets,
        files: fixture.files,
        delay: (_) async {},
      ),
      files: fixture.files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
    addTearDown(controller.dispose);
    await controller.load();

    final sending = controller.send('Two sentences');
    await _waitUntil(() => tts.calls == 2);
    expect(tts.peak, 2);

    second.complete(Uint8List.fromList([2]));
    first.complete(Uint8List.fromList([1]));
    await sending;

    expect(tts.texts, ['One.', 'Two.']);
  });

  test('design voice reuses one anchor across replies', () async {
    final session = await createDesignSession();
    final llm = RecordingLlmClient('[表演:低声]第一句。 [表演:轻笑]第二句。');
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([7, 8, 9]),
      Uint8List.fromList([10, 11, 12]),
    ]);
    final output = RecordingAudioOutput();
    final controller = generalChatController(
      llm: llm,
      tts: tts,
      output: output,
      sessionId: session.id,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await controller.send('继续');

    expect(tts.calls, 1);
    expect(tts.texts.single, '[低声]第一句。 [轻笑]第二句。');
    expect(output.paths, hasLength(1));
    final assistant = controller.state.messages.last;
    expect(assistant.text, '第一句。 第二句。');
    final audio = await fixture.sessions.listAudioSegments(
      SpaceId.guest(),
      assistant.id,
    );
    expect(audio, hasLength(1));
    expect(audio.single.text, tts.texts.first);
    expect(tts.voices.first.sourceKind, VoiceSourceKind.design);

    final anchored = await fixture.sessions.getSession(
      SpaceId.guest(),
      session.id,
    );
    expect(anchored!.snapshotVoiceAssetId, isNotNull);

    await controller.send('再说一次');

    expect(tts.calls, 2);
    expect(tts.voices[1].sourceKind, VoiceSourceKind.clone);
    expect(tts.voices[1].sampleAssetId, anchored.snapshotVoiceAssetId);
    expect(tts.cloneSamples[1], base64Encode(<int>[7, 8, 9]));
    expect(output.paths, hasLength(2));
  });

  test(
    'user-first confirmation stores confirmation and enables compose',
    () async {
      final session = await createSceneSession(_userFirstScene);
      final llm = ControllableLlmClient();
      final counting = _CountingLlmClient(llm);
      final controller = sceneChatController(session, counting);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.canCompose, isFalse);

      await controller.confirmSceneAndStart();

      expect(counting.calls, 0);
      expect(controller.state.canCompose, isTrue);
      expect(
        controller.state.messages.where(
          (message) => message.role == 'assistant',
        ),
        isEmpty,
      );
      final reloaded = await fixture.sessions.getSession(
        SpaceId.guest(),
        session.id,
      );
      expect(reloaded!.sceneConfirmedAt, isNotNull);
      expect(reloaded.sceneOpeningMessageId, isNull);
    },
  );

  test(
    'assistant-first confirmation generates exactly one claimed opening',
    () async {
      final session = await createSceneSession(_assistantFirstScene);
      final llm = ControllableLlmClient();
      final counting = _CountingLlmClient(llm);
      final controller = sceneChatController(session, counting);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.canCompose, isFalse);

      final confirming = controller.confirmSceneAndStart();
      await _waitUntil(() => llm.hasPendingReply);
      expect(counting.calls, 1);
      expect(controller.state.canCompose, isFalse);
      final prompt = counting.prompts.single;
      expect(prompt.any((message) => message.role == LlmRole.user), isFalse);
      expect(prompt.last.role, LlmRole.system);
      expect(prompt.last.content, contains('先开口'));

      llm.complete('Hello there.');
      await confirming;

      expect(counting.calls, 1);
      final openings = controller.state.messages
          .where((message) => message.role == 'assistant')
          .toList();
      expect(openings, hasLength(1));
      expect(openings.single.status, LocalMessageStatus.complete);
      final reloaded = await fixture.sessions.getSession(
        SpaceId.guest(),
        session.id,
      );
      expect(reloaded!.sceneOpeningMessageId, openings.single.id);
      expect(controller.state.canCompose, isTrue);
    },
  );

  test('double confirmation does not call the LLM twice', () async {
    final session = await createSceneSession(_assistantFirstScene);
    final llm = ControllableLlmClient();
    final counting = _CountingLlmClient(llm);
    final controller = sceneChatController(session, counting);
    addTearDown(controller.dispose);
    await controller.load();

    final confirming = controller.confirmSceneAndStart();
    await _waitUntil(() => llm.hasPendingReply);
    await controller.confirmSceneAndStart();
    llm.complete('Hello there. ');
    await llm.close();
    await confirming;

    expect(counting.calls, 1);
    expect(
      controller.state.messages.where((message) => message.role == 'assistant'),
      hasLength(1),
    );
  });

  test(
    're-entry after a completed opening never calls the LLM again',
    () async {
      final session = await createSceneSession(_assistantFirstScene);
      final llm = ControllableLlmClient();
      final counting = _CountingLlmClient(llm);
      final first = sceneChatController(session, counting);
      await first.load();
      final confirming = first.confirmSceneAndStart();
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello there.');
      await confirming;
      first.dispose();

      final second = sceneChatController(session, counting);
      addTearDown(second.dispose);
      await second.load();
      expect(second.state.canCompose, isTrue);
      expect(counting.calls, 1);

      await second.confirmSceneAndStart();

      expect(counting.calls, 1);
    },
  );

  test(
    'reopened confirmed scene without an opening exposes retry only',
    () async {
      final session = await createSceneSession(_assistantFirstScene);
      await fixture.sessions.confirmScene(
        space: SpaceId.guest(),
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );
      final llm = ControllableLlmClient();
      final counting = _CountingLlmClient(llm);
      final controller = sceneChatController(session, counting);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.canCompose, isFalse);
      expect(counting.calls, 0);
      expect(llm.hasPendingReply, isFalse);

      final retrying = controller.retryAssistantOpening();
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('Hello there. ');
      await llm.close();
      await retrying;

      expect(counting.calls, 1);
      final openings = controller.state.messages
          .where((message) => message.role == 'assistant')
          .toList();
      expect(openings, hasLength(1));
      final reloaded = await fixture.sessions.getSession(
        SpaceId.guest(),
        session.id,
      );
      expect(reloaded!.sceneOpeningMessageId, openings.single.id);
      expect(controller.state.canCompose, isTrue);
    },
  );

  test('interrupted opening retries the same message id', () async {
    final session = await createSceneSession(_assistantFirstScene);
    await fixture.sessions.confirmScene(
      space: SpaceId.guest(),
      sessionId: session.id,
      confirmedAt: DateTime.utc(2026, 1, 1),
    );
    final opening = await fixture.sessions.startAssistantMessage(
      SpaceId.guest(),
      session.id,
    );
    await fixture.sessions.setSceneOpeningMessageId(
      space: SpaceId.guest(),
      sessionId: session.id,
      messageId: opening.id,
    );
    await fixture.sessions.updateAssistantMessage(
      space: SpaceId.guest(),
      messageId: opening.id,
      text: 'Wel',
      status: LocalMessageStatus.interrupted,
    );

    final llm = ControllableLlmClient();
    final counting = _CountingLlmClient(llm);
    final controller = sceneChatController(session, counting);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.state.canCompose, isFalse);
    expect(
      controller.state.messages
          .where((message) => message.role == 'assistant')
          .single
          .id,
      opening.id,
    );

    final retrying = controller.retryAssistantOpening();
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Hello there.');
    await retrying;

    final openings = controller.state.messages
        .where((message) => message.role == 'assistant')
        .toList();
    expect(openings, hasLength(1));
    expect(openings.single.id, opening.id);
    expect(openings.single.status, LocalMessageStatus.complete);
    expect(controller.state.canCompose, isTrue);
  });

  test('retry refuses to take over a live streaming opening', () async {
    final session = await createSceneSession(_assistantFirstScene);
    await fixture.sessions.confirmScene(
      space: SpaceId.guest(),
      sessionId: session.id,
      confirmedAt: DateTime.utc(2026, 1, 1),
    );
    final opening = await fixture.sessions.startAssistantMessage(
      SpaceId.guest(),
      session.id,
    );
    await fixture.sessions.setSceneOpeningMessageId(
      space: SpaceId.guest(),
      sessionId: session.id,
      messageId: opening.id,
    );
    await fixture.sessions.updateAssistantMessage(
      space: SpaceId.guest(),
      messageId: opening.id,
      text: 'Wel',
      status: LocalMessageStatus.streaming,
    );

    final llm = ControllableLlmClient();
    final counting = _CountingLlmClient(llm);
    final controller = sceneChatController(session, counting);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.state.canCompose, isFalse);

    await controller.retryAssistantOpening();

    expect(counting.calls, 0);
    final openings = controller.state.messages
        .where((message) => message.role == 'assistant')
        .toList();
    expect(openings, hasLength(1));
    expect(openings.single.id, opening.id);
    expect(openings.single.status, LocalMessageStatus.streaming);
    expect(openings.single.text, 'Wel');
  });

  test('regenerated opening text never replays stale audio', () async {
    final session = await createSceneSession(_assistantFirstScene);
    await fixture.sessions.confirmScene(
      space: SpaceId.guest(),
      sessionId: session.id,
      confirmedAt: DateTime.utc(2026, 1, 1),
    );
    final opening = await fixture.sessions.startAssistantMessage(
      SpaceId.guest(),
      session.id,
    );
    await fixture.sessions.setSceneOpeningMessageId(
      space: SpaceId.guest(),
      sessionId: session.id,
      messageId: opening.id,
    );
    await fixture.sessions.updateAssistantMessage(
      space: SpaceId.guest(),
      messageId: opening.id,
      text: 'Old opening.',
      status: LocalMessageStatus.interrupted,
    );
    final staleSegment = await fixture.sessions.ensureAudioSegment(
      space: SpaceId.guest(),
      sessionId: session.id,
      messageId: opening.id,
      seq: 1,
      text: 'Old opening.',
    );
    final stalePath = await fixture.files.writeAudioSegment(
      space: SpaceId.guest(),
      sessionId: session.id,
      messageId: opening.id,
      seq: 1,
      bytes: Uint8List.fromList([9]),
    );
    await fixture.sessions.updateAudioSegment(
      space: SpaceId.guest(),
      segmentId: staleSegment.id,
      status: LocalAudioStatus.ready,
      relativePath: stalePath,
    );

    final llm = ControllableLlmClient();
    final counting = _CountingLlmClient(llm);
    final tts = FakeGatewayTtsSynthesizer(
      List.filled(4, Uint8List.fromList([1]), growable: true),
    );
    final controller = sceneChatController(session, counting, tts);
    addTearDown(controller.dispose);
    await controller.load();

    final retrying = controller.retryAssistantOpening();
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('Fresh opening.');
    await retrying;

    expect(tts.texts, isNot(contains('Old opening.')));
    expect(tts.texts, contains('Fresh opening.'));
    final stored = await fixture.sessions.listAudioSegments(
      SpaceId.guest(),
      opening.id,
    );
    expect(stored, hasLength(1));
    expect(stored.single.text, 'Fresh opening.');
    expect(stored.single.status, LocalAudioStatus.ready);
  });

  test(
    'composing stays blocked before confirmation and before the opening',
    () async {
      final session = await createSceneSession(_assistantFirstScene);
      final llm = ControllableLlmClient();
      final counting = _CountingLlmClient(llm);
      final controller = sceneChatController(session, counting);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.canCompose, isFalse);

      await controller.send('Hello');

      expect(controller.state.messages, isEmpty);
      expect(counting.calls, 0);

      await fixture.sessions.confirmScene(
        space: SpaceId.guest(),
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );
      await controller.load();
      expect(controller.state.canCompose, isFalse);

      await controller.send('Hello again');

      expect(controller.state.messages, isEmpty);
      expect(counting.calls, 0);
    },
  );

  test('legacy structured sessions without a scene keep composing', () async {
    final space = SpaceId.guest();
    final session = await fixture.sessions.createSession(
      space: space,
      mode: LocalChatMode.structured,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await fixture.defaultRoleResolution(space),
      voice: VoiceSnapshot.forTest(),
      topic: 'Guest topic',
      autoPlay: true,
    );
    final controller = sceneChatController(
      session,
      _CountingLlmClient(ControllableLlmClient()),
    );
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.state.canCompose, isTrue);
  });

  group('voice messages', () {
    test(
      'sendVoice stores one voice message and starts exactly one reply',
      () async {
        final llm = ControllableLlmClient();
        final tts = FakeGatewayTtsSynthesizer([
          Uint8List.fromList([1]),
        ]);
        final output = RecordingAudioOutput();
        final controller = generalChatController(
          llm: llm,
          tts: tts,
          output: output,
        );
        addTearDown(controller.dispose);
        await controller.load();

        final sending = controller.sendVoice(
          transcript: '你好，我想练习点咖啡。',
          audioBytes: Uint8List.fromList([1, 2, 3]),
          mimeType: 'audio/wav',
          duration: 3200,
        );
        await _waitUntil(() => llm.hasPendingReply);

        expect(controller.state.messages, hasLength(2));
        final user = controller.state.messages.first;
        expect(user.role, 'user');
        expect(user.text, '你好，我想练习点咖啡。');
        expect(user.inputMode, LocalMessageInputMode.voice);
        expect(user.voiceDurationMs, 3200);
        expect(controller.state.messages.last.role, 'assistant');
        expect(
          controller.state.messages.last.status,
          LocalMessageStatus.streaming,
        );

        llm.complete('好的。');
        await llm.close();
        await sending;

        expect(tts.calls, 1);
        expect(controller.state.messages, hasLength(2));
        expect(
          controller.state.messages.last.status,
          LocalMessageStatus.complete,
        );

        final segments = await fixture.sessions.listAudioSegments(
          SpaceId.guest(),
          user.id,
        );
        expect(segments, hasLength(1));
        expect(segments.single.kind, LocalAudioKind.recording);
        expect(segments.single.mimeType, 'audio/wav');
        expect(
          await fixture.files.resolveRelative(segments.single.relativePath!),
          isNotNull,
        );
      },
    );

    test(
      'user recording replay uses the recording file and never calls TTS',
      () async {
        final llm = ControllableLlmClient();
        final tts = FakeGatewayTtsSynthesizer([
          Uint8List.fromList([1]),
        ]);
        final output = RecordingAudioOutput();
        final controller = generalChatController(
          llm: llm,
          tts: tts,
          output: output,
        );
        addTearDown(controller.dispose);
        await controller.load();

        final sending = controller.sendVoice(
          transcript: '你好',
          audioBytes: Uint8List.fromList([1, 2, 3]),
          mimeType: 'audio/wav',
          duration: 3200,
        );
        await _waitUntil(() => llm.hasPendingReply);
        llm.complete('好的。');
        await llm.close();
        await sending;

        final user = controller.state.messages.first;
        final segment = (await fixture.sessions.listAudioSegments(
          SpaceId.guest(),
          user.id,
        )).single;
        final recordingFile = await fixture.files.resolveRelative(
          segment.relativePath!,
        );
        expect(recordingFile, isNotNull);
        final ttsCallsBefore = tts.calls;
        output.paths.clear();

        await controller.toggleUserRecording(user.id);

        expect(output.paths, [recordingFile!.path]);
        expect(tts.calls, ttsCallsBefore);
      },
    );

    test('missing recording file surfaces a non-fatal error', () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
      ]);
      final output = RecordingAudioOutput();
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.sendVoice(
        transcript: '你好',
        audioBytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        duration: 3200,
      );
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('好的。');
      await llm.close();
      await sending;

      final user = controller.state.messages.first;
      final segment = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        user.id,
      )).single;
      await fixture.files.deleteRelative(segment.relativePath!);
      output.paths.clear();

      await controller.toggleUserRecording(user.id);

      expect(controller.state.errorCode, 'recordingMissing');
      expect(controller.state.errorMessage, isNotNull);
      expect(controller.state.generating, isFalse);
      expect(controller.state.messages, hasLength(2));
      expect(controller.state.messages.first.text, '你好');
      expect(controller.state.messages.first.voiceDurationMs, 3200);
      expect(output.paths, isEmpty);
    });

    test('starting user replay stops incremental playback', () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
      ]);
      final output = RecordingAudioOutput(gateFirst: true);
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(output.releaseFirst);
      addTearDown(controller.dispose);
      await controller.load();

      final voice = await fixture.sessions.appendVoiceUserMessage(
        space: SpaceId.guest(),
        sessionId: fixture.session.id,
        transcript: '用语音提问',
        audioBytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        duration: 3200,
      );
      await controller.load();

      final sending = controller.send('Say hello');
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('你好。');
      await _waitUntil(() => output.firstStarted.isCompleted);
      await llm.close();
      await sending;

      expect(output.paths, hasLength(1));

      await controller.toggleUserRecording(voice.id);

      expect(output.stopCount, greaterThanOrEqualTo(1));
      expect(output.paths, hasLength(2));
      final recordingSegment = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        voice.id,
      )).single;
      final recordingFile = await fixture.files.resolveRelative(
        recordingSegment.relativePath!,
      );
      expect(output.paths.last, recordingFile!.path);
    });

    test(
      'voice save failure restores composing and allows another attempt',
      () async {
        final llm = ControllableLlmClient();
        final tts = FakeGatewayTtsSynthesizer([
          Uint8List.fromList([1]),
        ]);
        final output = RecordingAudioOutput();
        final controller = generalChatController(
          llm: llm,
          tts: tts,
          output: output,
        );
        addTearDown(controller.dispose);
        await controller.load();

        await fixture.db.customStatement(
          "CREATE TRIGGER fail_voice_message BEFORE INSERT ON chat_messages "
          "WHEN NEW.input_mode = 'voice' "
          "BEGIN SELECT RAISE(ABORT, 'injected voice save failure'); END",
        );

        await controller.sendVoice(
          transcript: '你好',
          audioBytes: Uint8List.fromList([1]),
          mimeType: 'audio/wav',
          duration: 1000,
        );

        expect(controller.state.errorCode, 'voiceSaveFailed');
        expect(controller.state.generating, isFalse);
        expect(controller.state.canCompose, isTrue);
        expect(controller.state.messages, isEmpty);
        expect(output.paths, isEmpty);

        await fixture.db.customStatement('DROP TRIGGER fail_voice_message');

        final sending = controller.sendVoice(
          transcript: '你好',
          audioBytes: Uint8List.fromList([1, 2, 3]),
          mimeType: 'audio/wav',
          duration: 3200,
        );
        await _waitUntil(() => llm.hasPendingReply);
        llm.complete('好的。');
        await llm.close();
        await sending;

        expect(controller.state.messages, hasLength(2));
        expect(controller.state.messages.first.text, '你好');
        expect(
          controller.state.messages.first.inputMode,
          LocalMessageInputMode.voice,
        );
        expect(controller.state.messages.first.voiceDurationMs, 3200);
        expect(
          controller.state.messages.last.status,
          LocalMessageStatus.complete,
        );
        expect(controller.state.generating, isFalse);
      },
    );

    test('corrupted recording playback marks that bubble unplayable', () async {
      final llm = ControllableLlmClient();
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList([1]),
      ]);
      final failing = <String>{};
      final output = RecordingAudioOutput(failingPaths: failing);
      final controller = generalChatController(
        llm: llm,
        tts: tts,
        output: output,
      );
      addTearDown(controller.dispose);
      await controller.load();

      final sending = controller.sendVoice(
        transcript: '你好',
        audioBytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        duration: 3200,
      );
      await _waitUntil(() => llm.hasPendingReply);
      llm.complete('好的。');
      await llm.close();
      await sending;

      final user = controller.state.messages.first;
      final segment = (await fixture.sessions.listAudioSegments(
        SpaceId.guest(),
        user.id,
      )).single;
      final recordingFile = await fixture.files.resolveRelative(
        segment.relativePath!,
      );
      expect(recordingFile, isNotNull);
      // The file exists but cannot be decoded by the player.
      failing.add(recordingFile!.path);
      final ttsCallsBefore = tts.calls;

      await controller.toggleUserRecording(user.id);

      expect(controller.state.unplayableRecordingIds, contains(user.id));
      expect(controller.state.errorCode, 'recordingUnplayable');
      expect(controller.state.errorMessage, '录音文件已损坏，无法播放');
      expect(controller.state.generating, isFalse);
      expect(
        tts.calls,
        ttsCallsBefore,
        reason: 'corrupt user recordings must never fall back to TTS',
      );
    });
  });

  group('opening retry lifecycle', () {
    Future<LocalSession> confirmedOpeningSession() async {
      final session = await createSceneSession(_assistantFirstScene);
      await fixture.sessions.confirmScene(
        space: SpaceId.guest(),
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );
      final opening = await fixture.sessions.startAssistantMessage(
        SpaceId.guest(),
        session.id,
      );
      await fixture.sessions.setSceneOpeningMessageId(
        space: SpaceId.guest(),
        sessionId: session.id,
        messageId: opening.id,
      );
      await fixture.sessions.updateAssistantMessage(
        space: SpaceId.guest(),
        messageId: opening.id,
        text: 'Wel',
        status: LocalMessageStatus.interrupted,
      );
      return session;
    }

    test('stop during audio cleanup aborts the stale opening retry', () async {
      final session = await confirmedOpeningSession();
      final llm = ControllableLlmClient();
      final counting = _CountingLlmClient(llm);
      final gated = _GatedSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
      );
      final output = RecordingAudioOutput();
      final controller = LocalChatController(
        space: SpaceId.guest(),
        sessionId: session.id,
        sessions: gated,
        llm: counting,
        audioService: SegmentAudioService(
          space: SpaceId.guest(),
          tts: FakeGatewayTtsSynthesizer([]),
          assets: fixture.assets,
          files: fixture.files,
          delay: (_) async {},
        ),
        files: fixture.files,
        incrementalPlayback: IncrementalPlaybackQueue(output),
        playbackQueue: AudioPlaybackQueue(output),
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.state.canCompose, isFalse);

      final retrying = controller.retryAssistantOpening();
      await _waitUntil(() => gated.deleteAudioCalls == 1);

      // The retry is stuck inside the awaited audio cleanup when the user
      // stops the generation.
      await controller.stopGeneration();
      gated.deleteAudioGate.complete();
      await retrying;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        counting.calls,
        0,
        reason: 'a stale operation must never start the opening stream',
      );
      expect(llm.hasPendingReply, isFalse);
      expect(controller.state.generating, isFalse);
      expect(
        controller.state.messages.where(
          (message) => message.role == 'assistant',
        ),
        isEmpty,
      );
      // The stale audio was still cleaned up for the interrupted row.
      final stored = await fixture.sessions.getSession(
        SpaceId.guest(),
        session.id,
      );
      expect(
        await fixture.sessions.listAudioSegments(
          SpaceId.guest(),
          stored!.sceneOpeningMessageId!,
        ),
        isEmpty,
      );
    });

    group('text ai switch', () {
      LocalChatController controllerWith(LlmClient llm) {
        final output = RecordingAudioOutput();
        return LocalChatController(
          space: SpaceId.guest(),
          sessionId: fixture.session.id,
          sessions: fixture.sessions,
          llm: llm,
          audioService: SegmentAudioService(
            space: SpaceId.guest(),
            tts: FakeGatewayTtsSynthesizer([]),
            assets: fixture.assets,
            files: fixture.files,
          ),
          files: fixture.files,
          incrementalPlayback: IncrementalPlaybackQueue(output),
          playbackQueue: AudioPlaybackQueue(output),
        );
      }

      test('chat uses current llm client without reading mimo key', () async {
        final llm = ControllableLlmClient();
        final chat = controllerWith(llm);
        addTearDown(chat.dispose);
        await chat.load();

        final sending = chat.send('hello');
        await _waitUntil(() => llm.hasPendingReply);
        llm.complete('Hello.');
        await sending;

        expect(llm.lastSpace, SpaceId.guest());
        expect(llm.lastMessages.last.content, 'hello');
        expect(llm.lastMessages.last.role, LlmRole.user);
      });

      test('missing text model blocks send with setup guidance', () async {
        final chat = controllerWith(
          ThrowingLlmClient(const LlmException(LlmFailureKind.configuration)),
        );
        addTearDown(chat.dispose);
        await chat.load();

        await chat.send('hello');

        expect(chat.state.errorMessage, contains('AI 服务设置'));
      });
    });
  });
  test('legacy llm binding waits for explicit confirmation', () async {
    final llm = RecordingLlmClient('should not run');
    final controller = generalChatController(
      llm: llm,
      captureLlmSnapshot: () async => _legacySnapshot(),
    );
    addTearDown(controller.dispose);
    await controller.load();
    var confirmations = 0;
    controller.setLegacyLlmConfirmationHandler((snapshot) async {
      confirmations++;
      expect(snapshot.modelName, 'legacy-model');
      return false;
    });

    await controller.send('Continue this old chat.');

    expect(confirmations, 1);
    expect(llm.calls, 0);
    expect(controller.state.errorCode, LocalAiFailureCode.configuration.name);
    expect(
      (await fixture.sessions.getSession(
        SpaceId.guest(),
        fixture.session.id,
      ))!.llmSnapshot,
      isNull,
    );
  });
}
