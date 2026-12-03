import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_audition_service.dart';
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_editor_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart'
    as role_repo;
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:path/path.dart' as p;

import '../../../support/local_ai_fakes.dart';

class _Fixture {
  _Fixture._({
    required this.root,
    required this.db,
    required this.files,
    required this.roles,
    required this.assets,
    required this.sessions,
  });

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('role-editor-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    await FishTtsSettingsRepository(db).save(
      SpaceId.guest(),
      const FishTtsSettings(
        referenceId: 'fish-reference',
        model: FishTtsModel.s3Pro,
      ),
    );
    return _Fixture._(
      root: root,
      db: db,
      files: files,
      roles: role_repo.ConversationRoleRepository(db),
      assets: VoiceAssetRepository(db, files),
      sessions: LocalSessionRepository(
        db,
        files,
        VoiceAssetRepository(db, files),
      ),
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final role_repo.ConversationRoleRepository roles;
  final VoiceAssetRepository assets;
  final LocalSessionRepository sessions;

  ConversationRoleEditorController controller(
    FakeGatewayTtsSynthesizer tts,
    RecordingAudioOutput audioOutput,
    LlmClient llm, {
    Directory? tempDirectory,
    DateTime Function()? clock,
    role_repo.ConversationRoleRepository? repository,
  }) {
    final effectiveRepository = repository ?? roles;
    return ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: effectiveRepository,
      assets: assets,
      auditionService: ConversationRoleAuditionService(
        llm: llm,
        tts: tts,
        assets: assets,
      ),
      tts: tts,
      audioOutput: audioOutput,
      tempDirectory: tempDirectory,
      clock: clock,
    );
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

/// LLM fake whose first reply is held until [gate] completes and then fails;
/// later replies are the scripted text.
class _GatedFailureLlm implements LlmClient {
  _GatedFailureLlm(this.gate, this.reply);

  final Completer<void> gate;
  final String reply;
  int calls = 0;

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    calls++;
    if (calls == 1) {
      await gate.future;
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: 'stale audition boom',
      );
    }
    yield reply;
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    calls++;
    if (calls == 1) {
      await gate.future;
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: 'stale audition boom',
      );
    }
    return reply;
  }
}

/// Repository whose role reads can be held independently to exercise
/// overlapping editor loads.
final class _GatedRoleRepository extends role_repo.ConversationRoleRepository {
  _GatedRoleRepository(super.db);

  final Map<String, Completer<void>> gates = {};

  @override
  Future<ConversationRole?> getRole(SpaceId space, String roleId) async {
    final gate = gates[roleId];
    if (gate != null) {
      await gate.future;
    }
    return super.getRole(space, roleId);
  }
}

void main() {
  late _Fixture fixture;

  setUp(() async {
    fixture = await _Fixture.create();
  });

  tearDown(() async {
    await fixture.close();
  });

  test(
    'quick create composes the template draft and saves manual prompt',
    () async {
      final controller = fixture.controller(
        FakeGatewayTtsSynthesizer(const []),
        RecordingAudioOutput(),
        RecordingLlmClient(''),
      );

      await controller.startCreate(
        templateId: 'peer_roommate',
        name: 'Mia',
        brief: '在伦敦读设计',
      );
      expect(controller.state.draft.name, 'Mia');
      expect(controller.state.draft.voiceDesignPrompt, contains('二十岁出头'));
      expect(controller.state.draft.directorFields.userBrief, '在伦敦读设计');
      expect(
        controller.state.draft.directorFields.conversationStyle,
        conversationStyleTemplateById(relaxedCasualStyleId)!.prompt,
      );

      controller.setDirectorPrompt(
        '${controller.state.draft.directorPrompt}手动补充',
      );
      expect(controller.state.draft.isDirectorManuallyEdited, isTrue);
      controller.setName('Mia');

      final saved = await controller.save();
      expect(saved, isNotNull);
      expect(saved!.name, 'Mia');
      expect(saved.directorPrompt, contains('手动补充'));
      expect(saved.spaceId, SpaceId.guest());

      final stored = await fixture.roles.getRole(SpaceId.guest(), saved.id);
      expect(stored!.designPrompt, contains('二十岁出头'));
    },
  );

  test('built-in identity combines with the selected style', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );

    await controller.startCreate(
      templateId: 'peer_roommate',
      styleId: 'pressure_strict',
      name: 'Mia',
    );

    expect(controller.state.draft.templateId, 'peer_roommate');
    expect(
      controller.state.draft.directorFields.conversationStyle,
      conversationStyleTemplateById('pressure_strict')!.prompt,
    );
    expect(controller.state.draft.directorPrompt, contains('【对话风格】'));
  });

  test('custom identity and style persist after save and reload', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );

    await controller.startCreate(
      templateId: customIdentityTemplateId,
      styleId: customStyleTemplateId,
      name: 'Mia',
      customIdentity: '一位在伦敦生活的独立书店老板。',
      customStyle: '像老朋友一样直接，偶尔冷幽默。',
    );

    expect(controller.state.draft.templateId, customIdentityTemplateId);
    expect(controller.state.draft.directorFields.identity, contains('书店老板'));
    expect(
      controller.state.draft.directorFields.conversationStyle,
      contains('冷幽默'),
    );

    final saved = await controller.save();
    expect(saved, isNotNull);

    await controller.loadRole(saved!.id);
    expect(controller.state.draft.directorFields.identity, contains('书店老板'));
    expect(
      controller.state.draft.directorFields.conversationStyle,
      contains('冷幽默'),
    );
  });

  test('custom style rejects whitespace', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );

    await expectLater(
      controller.startCreate(
        templateId: customIdentityTemplateId,
        styleId: customStyleTemplateId,
        name: 'Mia',
        customIdentity: '一位在伦敦生活的独立书店老板。',
        customStyle: '   ',
      ),
      throwsArgumentError,
    );
  });

  test('guided edits keep manual text until regenerate is called', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    final manualPrompt = '${controller.state.draft.directorPrompt}手动补充';
    controller.setDirectorPrompt(manualPrompt);
    controller.setDirectorFields(
      DirectorFields(
        identity: '调整后的身份设定',
        speechHabits: '句子很短',
        performance: '语速稍快',
        languagePractice: '只说目标语言',
        userBrief: '',
      ),
    );
    expect(controller.state.draft.directorPrompt, manualPrompt);
    expect(controller.state.draft.isDirectorPromptStale, isTrue);

    controller.regenerateDirectorPrompt();
    expect(controller.state.draft.directorPrompt, isNot(manualPrompt));
    expect(controller.state.draft.directorPrompt, contains('调整后的身份设定'));
    expect(controller.state.draft.isDirectorManuallyEdited, isFalse);
    expect(controller.state.draft.isDirectorPromptStale, isFalse);
  });

  test(
    'previewVoice synthesizes the fixed sample with the draft voice',
    () async {
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList(const [1, 2, 3]),
      ]);
      final audio = RecordingAudioOutput();
      final controller = fixture.controller(tts, audio, RecordingLlmClient(''));

      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      await controller.previewVoice();

      expect(tts.calls, 1);
      expect(tts.contexts.single.provider, TtsProviderKind.mimo);
      expect(tts.voices[0].sourceKind, VoiceSourceKind.design);
      expect(
        tts.voices[0].designPrompt,
        controller.state.draft.voiceDesignPrompt,
      );
      expect(tts.texts[0], isNotEmpty);
      expect(tts.texts[0].length, lessThan(20));
      expect(audio.paths, hasLength(1));
      expect(File(audio.paths.single).existsSync(), isTrue);
      expect(controller.state.previewSucceeded, isTrue);
      expect(controller.state.previewing, isFalse);
    },
  );

  test(
    'runAudition uses the audition service and temp files are replayable',
    () async {
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList(const [1, 2, 3]),
        Uint8List.fromList(const [4, 5, 6]),
      ]);
      final audio = RecordingAudioOutput();
      final llm = RecordingLlmClient('[表演:轻笑]Oof. [表演:低声]Tell me more.');
      final controller = fixture.controller(tts, audio, llm);

      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      final draftPrompt = controller.state.draft.directorPrompt;
      await controller.runAudition('试着和我聊聊伦敦。');

      expect(llm.calls, 1);
      expect(llm.lastMessages[1].content, contains(draftPrompt));
      expect(tts.calls, 1);
      expect(tts.contexts.single.provider, TtsProviderKind.mimo);
      expect(controller.state.auditionSegments, hasLength(1));
      for (final segment in controller.state.auditionSegments) {
        expect(File(segment.path).existsSync(), isTrue);
      }
      expect(
        controller.state.auditionSegments.single.displayText,
        'Oof. Tell me more.',
      );

      await controller.playAuditionSegment(0);
      expect(audio.paths.single, controller.state.auditionSegments.single.path);
      expect(audio.speeds.single, 1.0);
      // Normal completion clears the playing marker.
      expect(controller.state.playingSegmentIndex, isNull);
    },
  );

  test('rerunning the audition deletes previous temp files', () async {
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList(const [1, 2, 3]),
      Uint8List.fromList(const [4, 5, 6]),
    ]);
    final controller = fixture.controller(
      tts,
      RecordingAudioOutput(),
      RecordingLlmClient('Oof.'),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    await controller.runAudition('first');
    final firstPaths = controller.state.auditionSegments
        .map((segment) => segment.path)
        .toList();
    expect(firstPaths, isNotEmpty);

    tts.responses.addAll([
      Uint8List.fromList(const [7, 8, 9]),
      Uint8List.fromList(const [10, 11, 12]),
    ]);
    await controller.runAudition('second');

    for (final path in firstPaths) {
      expect(File(path).existsSync(), isFalse);
    }
    for (final segment in controller.state.auditionSegments) {
      expect(File(segment.path).existsSync(), isTrue);
    }
  });

  test('invalid name and overlong director prompt block save', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    controller.setName('   ');
    var saved = await controller.save();
    expect(saved, isNull);
    expect(controller.state.saveError, isNotNull);
    expect(await fixture.roles.listRoles(SpaceId.guest()), isEmpty);

    controller.setName('Mia');
    controller.setDirectorPrompt('长' * 1201);
    saved = await controller.save();
    expect(saved, isNull);
    expect(controller.state.saveError, isNotNull);
    expect(await fixture.roles.listRoles(SpaceId.guest()), isEmpty);
  });

  test(
    'loadRole updates the existing role and leaves sessions untouched',
    () async {
      final controller = fixture.controller(
        FakeGatewayTtsSynthesizer(const []),
        RecordingAudioOutput(),
        RecordingLlmClient(''),
      );
      await controller.startCreate(
        templateId: 'peer_roommate',
        name: 'Mia',
        brief: '在伦敦读设计',
      );
      final created = await controller.save();
      expect(created, isNotNull);

      final resolution = await fixture.roles.resolveRole(
        SpaceId.guest(),
        created!.id,
      );
      final session = await fixture.sessions.createSession(
        space: SpaceId.guest(),
        mode: LocalChatMode.general,
        ttsContext: const TtsExecutionContext.mimo(),
        role: resolution!,
        autoPlay: false,
      );

      await controller.loadRole(created.id);
      expect(controller.state.draft.name, 'Mia');
      expect(controller.state.draft.roleId, created.id);
      expect(controller.state.draft.directorFields.userBrief, '在伦敦读设计');

      controller.setName('Mia Two');
      final updated = await controller.save();
      expect(updated!.id, created.id);
      expect(updated.revision, created.revision + 1);

      final unchangedSession = await fixture.sessions.getSession(
        SpaceId.guest(),
        session.id,
      );
      expect(unchangedSession!.roleSnapshot!.revision, created.revision);
      expect(unchangedSession.roleSnapshot!.name, 'Mia');
    },
  );

  test('overlapping loadRole calls keep the newest request', () async {
    final first = await fixture.roles.createRole(
      SpaceId.guest(),
      role_repo.ConversationRoleDraft(
        name: 'First',
        tagline: '第一个',
        templateId: 'peer_roommate',
        directorPrompt: '【角色】\nFirst\n第一个角色。',
        directorFields: const DirectorFields(
          identity: '第一个',
          speechHabits: '自然',
          performance: '平稳',
          languagePractice: '用目标语言',
        ),
        sourceKind: VoiceSourceKind.design,
        designPrompt: '清晰自然的测试音色',
        style: const VoiceStyle(),
      ),
    );
    final second = await fixture.roles.createRole(
      SpaceId.guest(),
      role_repo.ConversationRoleDraft(
        name: 'Second',
        tagline: '第二个',
        templateId: 'peer_roommate',
        directorPrompt: '【角色】\nSecond\n第二个角色。',
        directorFields: const DirectorFields(
          identity: '第二个',
          speechHabits: '自然',
          performance: '平稳',
          languagePractice: '用目标语言',
        ),
        sourceKind: VoiceSourceKind.design,
        designPrompt: '清晰自然的测试音色',
        style: const VoiceStyle(),
      ),
    );
    final gated = _GatedRoleRepository(fixture.db);
    gated.gates[first.id] = Completer<void>();
    gated.gates[second.id] = Completer<void>();
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
      repository: gated,
    );

    final firstLoad = controller.loadRole(first.id);
    final secondLoad = controller.loadRole(second.id);

    // The older request finishes first. It must not win merely because its
    // repository read completed before the newer one.
    gated.gates[first.id]!.complete();
    await Future<void>.delayed(Duration.zero);
    gated.gates[second.id]!.complete();
    await Future.wait([firstLoad, secondLoad]);

    expect(controller.state.draft.roleId, second.id);
    expect(controller.state.draft.name, 'Second');
  });

  test(
    'saving a new clone sample persists the asset and sample reference',
    () async {
      final controller = fixture.controller(
        FakeGatewayTtsSynthesizer(const []),
        RecordingAudioOutput(),
        RecordingLlmClient(''),
      );
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      controller.setVoiceSource(VoiceSourceKind.clone);
      controller.setCloneSample(
        bytes: Uint8List.fromList(const [1, 2, 3, 4]),
        mimeType: 'audio/wav',
        fileName: 'sample.wav',
      );

      final saved = await controller.save();
      expect(saved, isNotNull);
      expect(saved!.sourceKind, VoiceSourceKind.clone);
      expect(saved.sampleAssetId, isNotNull);

      final sample = await fixture.assets.readCloneSample(
        SpaceId.guest(),
        saved.sampleAssetId!,
      );
      expect(sample, <int>[1, 2, 3, 4]);
      expect(controller.state.draft.cloneBytes, isNull);
      expect(controller.state.draft.sampleAssetId, saved.sampleAssetId);
    },
  );

  test('previewVoice passes clone sample bytes to TTS', () async {
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList(const [1, 2, 3]),
      Uint8List.fromList(const [4, 5, 6]),
    ]);
    final audio = RecordingAudioOutput();
    final controller = fixture.controller(tts, audio, RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setVoiceSource(VoiceSourceKind.clone);
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [9, 9, 9]),
      mimeType: 'audio/wav',
      fileName: 'sample.wav',
    );
    final saved = await controller.save();
    expect(saved, isNotNull);

    await controller.loadRole(saved!.id);
    await controller.previewVoice();
    expect(tts.calls, 1);
    expect(tts.cloneSamples[0], base64Encode(<int>[9, 9, 9]));
    expect(audio.paths, hasLength(1));

    // Pending bytes win over the saved asset without another save.
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [7, 7]),
      mimeType: 'audio/wav',
      fileName: 'sample.wav',
    );
    await controller.previewVoice();
    expect(tts.calls, 2);
    expect(tts.cloneSamples[1], base64Encode(<int>[7, 7]));
  });

  test(
    'previewVoice uses an unsaved clone draft before any role exists',
    () async {
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList(const [1, 2, 3]),
      ]);
      final audio = RecordingAudioOutput();
      final controller = fixture.controller(tts, audio, RecordingLlmClient(''));
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      controller.setVoiceSource(VoiceSourceKind.clone);
      controller.setCloneSample(
        bytes: Uint8List.fromList(const [4, 4, 4]),
        mimeType: 'audio/wav',
        fileName: 'unsaved.wav',
      );

      expect(controller.state.draft.roleId, isNull);
      expect(controller.state.draft.sampleAssetId, isNull);
      await controller.previewVoice();

      expect(tts.calls, 1);
      expect(tts.cloneSamples.single, base64Encode(<int>[4, 4, 4]));
      expect(audio.paths, hasLength(1));
      expect(controller.state.previewError, isNull);
    },
  );

  test(
    'runAudition sends unsaved clone bytes without persisting a role',
    () async {
      final tts = FakeGatewayTtsSynthesizer([
        Uint8List.fromList(const [5, 6, 7]),
      ]);
      final controller = fixture.controller(
        tts,
        RecordingAudioOutput(),
        RecordingLlmClient('Hello there.'),
      );
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      controller.setVoiceSource(VoiceSourceKind.clone);
      controller.setCloneSample(
        bytes: Uint8List.fromList(const [8, 8, 8]),
        mimeType: 'audio/wav',
        fileName: 'unsaved.wav',
      );

      await controller.runAudition('hello');

      expect(tts.calls, 1);
      expect(tts.cloneSamples.single, base64Encode(<int>[8, 8, 8]));
      expect(controller.state.auditionSegments, hasLength(1));
      expect(controller.state.auditionError, isNull);
      expect(await fixture.roles.listRoles(SpaceId.guest()), isEmpty);
    },
  );

  test(
    'previewVoice fails with typed copy when no clone sample exists',
    () async {
      final tts = FakeGatewayTtsSynthesizer(const []);
      final controller = fixture.controller(
        tts,
        RecordingAudioOutput(),
        RecordingLlmClient(''),
      );
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      controller.setVoiceSource(VoiceSourceKind.clone);

      await controller.previewVoice();

      expect(tts.calls, 0);
      expect(controller.state.previewError, '请先选择克隆样本');
      expect(controller.state.previewing, isFalse);
    },
  );

  test('previewVoice keeps a missing MiMo key typed and actionable', () async {
    final tts = FakeGatewayTtsSynthesizer(const [
      TtsException(TtsFailureKind.notConfigured, message: '请先配置 MiMo API Key'),
    ]);
    final controller = fixture.controller(
      tts,
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    await controller.previewVoice();

    expect(controller.state.previewFailureKind, MimoFailureKind.unauthorized);
    expect(controller.state.previewError, contains('MiMo API Key'));
    expect(controller.state.previewNeedsSettings, isTrue);
    expect(tts.contexts.single.provider, TtsProviderKind.mimo);
  });

  test('audition preserves missing text model and network failures', () async {
    for (final failureKind in [
      LlmFailureKind.configuration,
      LlmFailureKind.network,
    ]) {
      final controller = fixture.controller(
        FakeGatewayTtsSynthesizer(const []),
        RecordingAudioOutput(),
        ThrowingLlmClient(LlmException(failureKind)),
      );
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

      await controller.runAudition('hello');

      expect(controller.state.auditionFailureKind, failureKind);
      expect(
        controller.state.auditionError,
        llmSafeMessageForKind(failureKind),
      );
      expect(controller.state.auditionError, isNot('试演失败，请稍后重试'));
      expect(
        controller.state.auditionNeedsSettings,
        failureKind == LlmFailureKind.configuration,
      );
    }
  });

  test('audition keeps a missing MiMo key typed and actionable', () async {
    final tts = FakeGatewayTtsSynthesizer(const [
      TtsException(TtsFailureKind.notConfigured, message: '请先配置 MiMo API Key'),
    ]);
    final controller = fixture.controller(
      tts,
      RecordingAudioOutput(),
      RecordingLlmClient('Oof.'),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    await controller.runAudition('hello');

    expect(
      controller.state.auditionVoiceFailureKind,
      MimoFailureKind.unauthorized,
    );
    expect(controller.state.auditionError, contains('MiMo API Key'));
    expect(controller.state.auditionNeedsSettings, isTrue);
    expect(tts.contexts.single.provider, TtsProviderKind.mimo);
  });

  test('replacing a clone sample deletes the old unreferenced asset', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setVoiceSource(VoiceSourceKind.clone);
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [1, 2, 3, 4]),
      mimeType: 'audio/wav',
      fileName: 'sample.wav',
    );
    final created = await controller.save();
    final oldAssetId = created!.sampleAssetId!;

    await controller.loadRole(created.id);
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [5, 6, 7, 8]),
      mimeType: 'audio/wav',
      fileName: 'sample2.wav',
    );
    final updated = await controller.save();

    expect(updated!.sampleAssetId, isNot(oldAssetId));
    expect(
      await fixture.assets.readCloneSample(SpaceId.guest(), oldAssetId),
      isNull,
    );
    expect(
      await fixture.assets.readCloneSample(
        SpaceId.guest(),
        updated.sampleAssetId!,
      ),
      <int>[5, 6, 7, 8],
    );
  });

  test('replaced clone sample is kept when a session references it', () async {
    final controller = fixture.controller(
      FakeGatewayTtsSynthesizer(const []),
      RecordingAudioOutput(),
      RecordingLlmClient(''),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setVoiceSource(VoiceSourceKind.clone);
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [1, 2, 3, 4]),
      mimeType: 'audio/wav',
      fileName: 'sample.wav',
    );
    final created = await controller.save();
    final oldAssetId = created!.sampleAssetId!;

    final resolution = await fixture.roles.resolveRole(
      SpaceId.guest(),
      created.id,
    );
    await fixture.sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      autoPlay: false,
    );

    await controller.loadRole(created.id);
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [5, 6, 7, 8]),
      mimeType: 'audio/wav',
      fileName: 'sample2.wav',
    );
    final updated = await controller.save();

    expect(updated!.sampleAssetId, isNot(oldAssetId));
    expect(
      await fixture.assets.readCloneSample(SpaceId.guest(), oldAssetId),
      <int>[1, 2, 3, 4],
    );
    expect(
      await fixture.assets.readCloneSample(
        SpaceId.guest(),
        updated.sampleAssetId!,
      ),
      <int>[5, 6, 7, 8],
    );
  });

  test('in-flight audition result is dropped after the draft resets', () async {
    final gate = Completer<Uint8List>();
    final tts = FakeGatewayTtsSynthesizer([gate.future]);
    final controller = fixture.controller(
      tts,
      RecordingAudioOutput(),
      RecordingLlmClient('Oof.'),
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    final running = controller.runAudition('hello');
    while (tts.calls < 1) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }

    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    gate.complete(Uint8List.fromList(const [1, 2, 3]));
    await running;

    expect(controller.state.auditionSegments, isEmpty);
    expect(controller.state.auditionRunning, isFalse);
    expect(controller.state.auditionError, isNull);
  });

  test('a partial audition write leaves no temp files behind', () async {
    final auditionDir = Directory(p.join(fixture.root.path, 'audition'));
    await auditionDir.create(recursive: true);
    DateTime fixedClock() => DateTime.utc(2026, 1, 1);
    final stamp = fixedClock().microsecondsSinceEpoch;

    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList(const [1, 2, 3]),
      Uint8List.fromList(const [4, 5, 6]),
      Uint8List.fromList(const [7, 8, 9]),
      Uint8List.fromList(const [10, 11, 12]),
    ]);
    final controller = fixture.controller(
      tts,
      RecordingAudioOutput(),
      RecordingLlmClient('Oof. Tell me more.'),
      tempDirectory: auditionDir,
      clock: fixedClock,
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setVoiceSource(VoiceSourceKind.presetCopy);
    await controller.runAudition('first');
    final firstFile = File(
      p.join(auditionDir.path, 'role-audition-$stamp-0.mp3'),
    );
    final secondFile = File(
      p.join(auditionDir.path, 'role-audition-$stamp-1.mp3'),
    );
    expect(firstFile.existsSync(), isTrue);
    expect(secondFile.existsSync(), isTrue);

    // Force the second segment write to fail on the rerun.
    await secondFile.delete();
    await Directory(secondFile.path).create();

    await controller.runAudition('second');

    expect(controller.state.auditionError, isNotNull);
    expect(controller.state.auditionSegments, isEmpty);
    expect(firstFile.existsSync(), isFalse);
    final remaining = await auditionDir.list().toList();
    expect(remaining, hasLength(1));
    expect(remaining.single.path, Directory(secondFile.path).path);
  });

  test('a stale failing audition keeps the newer audition files', () async {
    final gate = Completer<void>();
    final llm = _GatedFailureLlm(gate, 'Oof. Tell me more.');
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList(const [1, 2, 3]),
      Uint8List.fromList(const [4, 5, 6]),
    ]);
    final audio = RecordingAudioOutput();
    final controller = fixture.controller(tts, audio, llm);

    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setVoiceSource(VoiceSourceKind.presetCopy);
    final staleRun = controller.runAudition('stale');
    while (llm.calls < 1) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }

    // Resetting the draft bumps the generation and starts a fresh audition
    // that fully succeeds before the stale one fails.
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setVoiceSource(VoiceSourceKind.presetCopy);
    await controller.runAudition('fresh');
    final freshPaths = controller.state.auditionSegments
        .map((segment) => segment.path)
        .toList();
    expect(freshPaths, hasLength(2));

    gate.complete();
    await staleRun;

    expect(controller.state.auditionSegments, hasLength(2));
    expect(controller.state.auditionError, isNull);
    for (final path in freshPaths) {
      expect(File(path).existsSync(), isTrue);
    }
    await controller.playAuditionSegment(0);
    expect(audio.paths.single, freshPaths[0]);
  });
}
