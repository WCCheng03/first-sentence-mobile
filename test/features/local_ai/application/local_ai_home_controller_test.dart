import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/structured_chat_scene_designer.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_prompt_builder.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final class _NeverLlmClient implements LlmClient {
  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    throw StateError('the fake designer must be used instead');
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    throw StateError('the fake designer must be used instead');
  }
}

final class _SceneLlmClient implements LlmClient {
  List<LlmMessage> lastMessages = const [];

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    lastMessages = List<LlmMessage>.unmodifiable(messages);
    yield jsonEncode({
      'situation': _scene.situation,
      'assistantRole': _scene.assistantRole,
      'userRole': _scene.userRole,
      'goal': _scene.goal,
      'openingParty': 'assistant',
      'userOpeningHint': null,
    });
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) {
    throw StateError('completeReply is unused');
  }
}

final class _StubDesigner extends StructuredChatSceneDesigner {
  _StubDesigner({this.error, this._gate}) : super(llm: _NeverLlmClient());

  final Object? error;
  final Completer<StructuredChatScene>? _gate;
  int calls = 0;
  SpaceId? lastSpace;
  ConversationRoleSnapshot? lastRole;
  String? lastLanguageCode;
  String? lastLanguageName;
  String? lastLevel;
  String? lastTopic;
  bool baseDesignCalled = false;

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
    lastSpace = space;
    lastRole = role;
    lastLanguageCode = languageCode;
    lastLanguageName = languageName;
    lastLevel = level;
    lastTopic = topic;
    if (error != null) {
      throw error!;
    }
    return _gate?.future ?? Future.value(_scene);
  }

  @override
  Future<StructuredChatScene> designBase({
    required SpaceId space,
    required String languageCode,
    required String languageName,
    required String level,
    String? topic,
    CancelToken? cancelToken,
  }) {
    baseDesignCalled = true;
    lastRole = null;
    lastSpace = space;
    lastLanguageCode = languageCode;
    lastLanguageName = languageName;
    lastLevel = level;
    lastTopic = topic;
    calls++;
    if (error != null) {
      throw error!;
    }
    return _gate?.future ?? Future.value(_scene);
  }
}

const StructuredChatScene _scene = StructuredChatScene(
  situation: '你刚到一家咖啡店。',
  assistantRole: '咖啡店店员',
  userRole: '第一次来这家店的顾客',
  goal: '练习点单、询问饮品和确认价格。',
  openingParty: StructuredChatOpeningParty.assistant,
  userOpeningHint: null,
);

StructuredChatDraft _draft({
  String languageCode = 'en',
  String level = 'A1',
  String topic = '在咖啡店点单',
}) => StructuredChatDraft(
  languageCode: languageCode,
  languageName: '过时名称',
  level: level,
  topic: topic,
);

const TtsExecutionContext _mimo = TtsExecutionContext.mimo();

const DirectorFields _roleFields = DirectorFields(
  identity: '你是一位耐心的语言练习伙伴。',
  speechHabits: '先回应，再给一个短提示。',
  performance: '语速自然，停顿放松。',
  languagePractice: '用目标语言交流。',
);

ConversationRoleDraft _roleDraft({
  String name = 'Mia',
  String? directorPrompt,
}) {
  return ConversationRoleDraft(
    name: name,
    tagline: '温柔、慢一点',
    templateId: 'patient_tutor',
    directorPrompt:
        directorPrompt ??
        '【角色】\n$name\n你是一位耐心的语言练习伙伴。\n\n'
            '【说话习惯】\n先回应，再给一个短提示。\n\n'
            '【表演】\n语速自然，停顿放松。\n\n'
            '【语言练习】\n用目标语言交流。',
    directorFields: _roleFields,
  );
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late LocalSessionRepository sessions;
  late ConversationRoleRepository roles;
  late LocalVoiceRepository voices;
  late FishVoiceRepository fishVoices;
  late _StubDesigner designer;
  late LocalAiHomeController controller;

  LocalAiHomeController buildController(_StubDesigner stubDesigner) {
    return LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: fishVoices,
      assets: VoiceAssetRepository(db, files),
      learning: LearningLibraryRepository(db),
      sceneDesigner: stubDesigner,
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local-home-controller-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    final assets = VoiceAssetRepository(db, files);
    roles = ConversationRoleRepository(db);
    voices = LocalVoiceRepository(db);
    fishVoices = FishVoiceRepository(db);
    sessions = LocalSessionRepository(db, files, assets);
    final learning = LearningLibraryRepository(db);
    await learning.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          exportedAt: DateTime.utc(2026, 10, 24, 8),
          packs: const [
            LearningPack(
              id: 'structured.en',
              version: 1,
              title: '结构化英语',
              language: LearningLanguage(code: 'en', name: '英语'),
              words: [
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
              ],
            ),
          ],
        ),
      ),
    );

    designer = _StubDesigner();
    controller = buildController(designer);
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('general chat freezes separate role and MiMo voice snapshots', () async {
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final id = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: role.id,
      voiceSelection: const VoiceSelection.preset('Mia'),
    );
    final session = controller.state.sessions.single;

    expect(session.id, id);
    expect(session.ttsContext.provider, TtsProviderKind.mimo);
    expect(session.roleSnapshot!.roleId, role.id);
    expect(session.roleSnapshot!.directorPrompt, role.directorPrompt);
    expect(session.voiceSnapshot.profileName, 'Mia');
    expect(session.voiceSnapshot.presetVoiceId, 'Mia');
  });

  test(
    'MiMo creation rejects a missing role without creating a session',
    () async {
      await expectLater(
        controller.createGeneralChat(ttsContext: _mimo, roleId: '   '),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            '请选择一个对话角色',
          ),
        ),
      );
      await expectLater(
        controller.createStructuredChat(
          _draft(),
          ttsContext: _mimo,
          roleId: '   ',
        ),
        throwsArgumentError,
      );

      expect(await roles.getDefaultRole(SpaceId.guest()), isNull);
      expect(designer.calls, 0);
      expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
    },
  );

  test(
    'MiMo creation rejects an invalid voice without creating a session',
    () async {
      final role = await roles.ensureDefaultRole(SpaceId.guest());

      await expectLater(
        controller.createGeneralChat(
          ttsContext: _mimo,
          roleId: role.id,
          voiceSelection: const VoiceSelection.custom('missing-mimo-profile'),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            '所选角色或声音已更新，请重新选择',
          ),
        ),
      );

      expect(controller.state.sessions, isEmpty);
      expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
    },
  );

  test(
    'Fish creation re-reads the selected voice and freezes its latest name',
    () async {
      final role = await roles.ensureDefaultRole(SpaceId.guest());
      final created = await fishVoices.createVoice(
        space: SpaceId.guest(),
        name: '小明的声音',
        referenceId: 'fish-reference-1',
      );
      final renamed = await fishVoices.renameVoice(
        space: SpaceId.guest(),
        voiceId: created.id,
        name: '小明的新声音',
      );
      const context = TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'fish-reference-1',
      );

      final id = await controller.createGeneralChat(
        ttsContext: context,
        roleId: role.id,
        voiceSelection: const VoiceSelection.custom('missing-mimo-profile'),
        fishVoiceId: created.id,
      );
      final session = controller.state.sessions.single;

      expect(session.id, id);
      expect(session.ttsContext.provider, TtsProviderKind.fish);
      expect(session.ttsContext.fishModel, FishTtsModel.s3ProFree);
      expect(session.ttsContext.fishReferenceId, 'fish-reference-1');
      expect(session.roleSnapshot!.roleId, role.id);
      expect(session.voiceSnapshot.profileName, renamed.name);
      expect(session.voiceSnapshot.presetVoiceId, 'fish-reference-1');
    },
  );

  test(
    'Fish creation rejects a missing selected voice with reselect guidance',
    () async {
      final role = await roles.ensureDefaultRole(SpaceId.guest());
      const context = TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'fish-reference-1',
      );

      await expectLater(
        controller.createGeneralChat(ttsContext: context, roleId: role.id),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            '所选 Fish 声音已更新，请重新选择',
          ),
        ),
      );

      expect(controller.state.sessions, isEmpty);
      expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
    },
  );

  test('Fish creation rejects a deleted selected voice', () async {
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final voice = await fishVoices.createVoice(
      space: SpaceId.guest(),
      name: '将删除的声音',
      referenceId: 'fish-reference-1',
    );
    await fishVoices.deleteVoice(space: SpaceId.guest(), voiceId: voice.id);
    const context = TtsExecutionContext.fish(
      model: FishTtsModel.s3ProFree,
      referenceId: 'fish-reference-1',
    );

    await expectLater(
      controller.createGeneralChat(
        ttsContext: context,
        roleId: role.id,
        fishVoiceId: voice.id,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          '所选 Fish 声音已更新，请重新选择',
        ),
      ),
    );

    expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
  });

  test('Fish creation rejects a reference mismatch selected voice', () async {
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final voice = await fishVoices.createVoice(
      space: SpaceId.guest(),
      name: '旧 reference 声音',
      referenceId: 'fish-reference-1',
    );
    const context = TtsExecutionContext.fish(
      model: FishTtsModel.s3ProFree,
      referenceId: 'fish-reference-2',
    );

    await expectLater(
      controller.createGeneralChat(
        ttsContext: context,
        roleId: role.id,
        fishVoiceId: voice.id,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          '所选 Fish 声音已更新，请重新选择',
        ),
      ),
    );

    expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
  });

  test('load reads sessions without creating a role library', () async {
    await controller.load();

    expect(controller.state.sessions, isEmpty);
    expect(await roles.listRoles(SpaceId.guest()), isEmpty);
    expect(await db.select(db.voiceSettings).get(), isEmpty);
  });

  test('general chat uses an explicitly selected role', () async {
    final defaultRole = await roles.ensureDefaultRole(SpaceId.guest());
    final selected = await roles.createRole(
      SpaceId.guest(),
      _roleDraft(name: '面试官'),
    );
    expect(selected.id, isNot(defaultRole.id));

    final id = await controller.createGeneralChat(
      ttsContext: _mimo,
      roleId: selected.id,
    );
    final session = controller.state.sessions.single;

    expect(session.id, id);
    expect(session.roleSnapshot!.roleId, selected.id);
    expect(session.roleSnapshot!.name, '面试官');
    expect(session.voiceSnapshot.profileName, 'MiMo 默认');
  });

  test(
    'general chat rejects a missing role without creating a session',
    () async {
      await expectLater(
        controller.createGeneralChat(ttsContext: _mimo, roleId: 'missing-role'),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            '所选角色或声音已更新，请重新选择',
          ),
        ),
      );

      expect(controller.state.sessions, isEmpty);
      expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
    },
  );

  test('structured chat rejects a missing role before designing', () async {
    await expectLater(
      controller.createStructuredChat(
        _draft(),
        ttsContext: _mimo,
        roleId: 'missing-role',
      ),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          '所选角色或声音已更新，请重新选择',
        ),
      ),
    );

    expect(designer.calls, 0);
    expect(controller.state.sessions, isEmpty);
    expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
  });

  test('structured chat freezes an explicitly selected role', () async {
    await roles.ensureDefaultRole(SpaceId.guest());
    final selected = await roles.createRole(
      SpaceId.guest(),
      _roleDraft(name: '故事讲述者'),
    );

    final id = await controller.createStructuredChat(
      _draft(),
      ttsContext: _mimo,
      roleId: selected.id,
    );
    final session = controller.state.sessions.single;

    expect(session.id, id);
    expect(session.roleSnapshot!.roleId, selected.id);
    expect(session.roleSnapshot!.directorPrompt, selected.directorPrompt);
    expect(session.voiceSnapshot.profileName, 'MiMo 默认');
    expect(designer.lastRole!.roleId, selected.id);
    expect(designer.lastRole!.directorPrompt, selected.directorPrompt);
  });

  test(
    'Fish structured chat designs with a role and freezes selected voice',
    () async {
      final role = await roles.ensureDefaultRole(SpaceId.guest());
      final voice = await fishVoices.createVoice(
        space: SpaceId.guest(),
        name: '结构化声音',
        referenceId: 'fish-reference-1',
      );
      const context = TtsExecutionContext.fish(
        model: FishTtsModel.s3ProFree,
        referenceId: 'fish-reference-1',
      );

      final id = await controller.createStructuredChat(
        _draft(),
        ttsContext: context,
        roleId: role.id,
        fishVoiceId: voice.id,
      );
      final session = controller.state.sessions.single;

      expect(session.id, id);
      expect(designer.baseDesignCalled, isFalse);
      expect(designer.lastRole!.roleId, role.id);
      expect(session.ttsContext.provider, TtsProviderKind.fish);
      expect(session.ttsContext.fishModel, FishTtsModel.s3ProFree);
      expect(session.ttsContext.fishReferenceId, 'fish-reference-1');
      expect(session.roleSnapshot!.roleId, role.id);
      expect(session.voiceSnapshot.profileName, '结构化声音');
      expect(session.voiceSnapshot.presetVoiceId, 'fish-reference-1');
    },
  );

  test('Fish structured scene prompt receives role context', () async {
    final llm = _SceneLlmClient();
    controller.dispose();
    controller = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: voices,
      fishVoices: fishVoices,
      assets: VoiceAssetRepository(db, files),
      learning: LearningLibraryRepository(db),
      sceneDesigner: StructuredChatSceneDesigner(llm: llm),
    );
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final voice = await fishVoices.createVoice(
      space: SpaceId.guest(),
      name: '场景角色声音',
      referenceId: 'fish-reference-1',
    );
    const context = TtsExecutionContext.fish(
      model: FishTtsModel.s3ProFree,
      referenceId: 'fish-reference-1',
    );

    await controller.createStructuredChat(
      _draft(),
      ttsContext: context,
      roleId: role.id,
      fishVoiceId: voice.id,
    );

    expect(llm.lastMessages, hasLength(2));
    final system = llm.lastMessages.first.content;
    final user = llm.lastMessages.last.content;
    expect(system, contains('assistantRole 必须以所选角色名开头'));
    expect(system, contains('不得把角色改写成另一个身份'));
    expect(user, contains('<selected_role>'));
    expect(user, contains('导演提示词'));
    expect(user, contains('目标语言：英语 (en)'));
    expect(controller.state.sessions.single.roleSnapshot!.roleId, role.id);
  });

  test(
    'designs the scene before writing one session with scene and topic',
    () async {
      final role = await roles.ensureDefaultRole(SpaceId.guest());
      final id = await controller.createStructuredChat(
        _draft(),
        ttsContext: _mimo,
        roleId: role.id,
      );

      expect(designer.calls, 1);
      expect(designer.lastSpace, SpaceId.guest());
      // The stale draft language name must not win over the canonical option.
      expect(designer.lastLanguageCode, 'en');
      expect(designer.lastLanguageName, '英语');
      expect(designer.lastLevel, 'A1');
      expect(designer.lastTopic, '在咖啡店点单');

      expect(controller.state.sessions, hasLength(1));
      final session = controller.state.sessions.single;
      expect(session.id, id);
      expect(session.mode, LocalChatMode.structured);
      expect(session.languageCode, 'en');
      expect(session.languageName, '英语');
      expect(session.level, 'A1');
      // The generated title is the conversation number, never the topic.
      expect(session.title, '对话 1');
      expect(session.topic, '在咖啡店点单');
      expect(session.scene!.situation, _scene.situation);
      expect(session.scene!.assistantRole, _scene.assistantRole);
      expect(session.scene!.userRole, _scene.userRole);
      expect(session.scene!.goal, _scene.goal);
      expect(session.scene!.openingParty, _scene.openingParty);
      expect(session.scene!.userOpeningHint, isNull);
      expect(controller.state.designingScene, isFalse);
      final row = await (db.select(
        db.chatSessions,
      )..where((table) => table.id.equals(id))).getSingle();
      expect(row.domainCode, isNull);
      expect(row.domainName, isNull);
    },
  );

  test(
    'normalizes a blank topic for both design and session creation',
    () async {
      final role = await roles.ensureDefaultRole(SpaceId.guest());
      await controller.createStructuredChat(
        _draft(topic: '   '),
        ttsContext: _mimo,
        roleId: role.id,
      );

      expect(designer.lastTopic, isNull);
      expect(controller.state.sessions.single.topic, isNull);
    },
  );

  test('ignores legacy domain columns on existing sessions', () async {
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final id = await controller.createStructuredChat(
      _draft(),
      ttsContext: _mimo,
      roleId: role.id,
    );
    await db.customStatement(
      "UPDATE chat_sessions "
      "SET domain_code = 'legacy.travel', domain_name = '遗留领域' "
      "WHERE id = '$id'",
    );

    await controller.load();
    final session = controller.state.sessions.single;
    final messages = LocalAiPromptBuilder().build(
      session: session,
      recent: const [],
      currentUserText: 'Hello',
    );
    final state = messages[messages.length - 2].content;

    expect(state, isNot(contains('遗留领域')));
    expect(state, isNot(contains('场景：')));
  });
  test('starts without any domain rows', () async {
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final id = await controller.createStructuredChat(
      _draft(),
      ttsContext: _mimo,
      roleId: role.id,
    );

    expect(id, isNotEmpty);
    expect(designer.calls, 1);
    expect(controller.state.sessions.single.id, id);
  });

  test(
    'stale language and level use the generic stale-options message',
    () async {
      const expectedMessage = '选项已更新，请重新选择';
      await expectLater(
        controller.createStructuredChat(
          _draft(languageCode: 'xx'),
          ttsContext: _mimo,
          roleId: 'unused',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            expectedMessage,
          ),
        ),
      );
      await expectLater(
        controller.createStructuredChat(
          _draft(level: 'C2'),
          ttsContext: _mimo,
          roleId: 'unused',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            expectedMessage,
          ),
        ),
      );

      expect(designer.calls, 0);
      expect(controller.state.sessions, isEmpty);
      expect(controller.state.designingScene, isFalse);
    },
  );

  test('blocks structured start when no text model is configured', () async {
    controller.dispose();
    designer = _StubDesigner(
      error: const LlmException(LlmFailureKind.configuration),
    );
    controller = buildController(designer);
    await controller.load();
    final role = await roles.ensureDefaultRole(SpaceId.guest());

    await expectLater(
      controller.createStructuredChat(
        _draft(),
        ttsContext: _mimo,
        roleId: role.id,
      ),
      throwsA(
        isA<StructuredChatStartException>().having(
          (error) => error.message,
          'message',
          contains('AI 服务设置'),
        ),
      ),
    );

    expect(designer.calls, 1);
    expect(controller.state.sessions, isEmpty);
    expect(controller.state.designingScene, isFalse);
  });

  test('a typed provider failure surfaces its own safe message', () async {
    controller.dispose();
    designer = _StubDesigner(
      error: const LlmException(LlmFailureKind.rateLimited, statusCode: 429),
    );
    controller = buildController(designer);
    await controller.load();
    final role = await roles.ensureDefaultRole(SpaceId.guest());

    await expectLater(
      controller.createStructuredChat(
        _draft(),
        ttsContext: _mimo,
        roleId: role.id,
      ),
      throwsA(
        isA<StructuredChatStartException>().having(
          (error) => error.message,
          'message',
          llmSafeMessageForKind(LlmFailureKind.rateLimited),
        ),
      ),
    );

    expect(designer.calls, 1);
    expect(controller.state.sessions, isEmpty);
    expect(controller.state.designingScene, isFalse);
  });

  test('fails without a session when the designer throws', () async {
    controller.dispose();
    designer = _StubDesigner(
      error: const StructuredChatSceneDesignException('场景生成失败，请重试'),
    );
    controller = buildController(designer);
    await controller.load();
    final role = await roles.ensureDefaultRole(SpaceId.guest());

    await expectLater(
      controller.createStructuredChat(
        _draft(),
        ttsContext: _mimo,
        roleId: role.id,
      ),
      throwsA(
        isA<StructuredChatStartException>().having(
          (error) => error.message,
          'message',
          '场景生成失败，请重试',
        ),
      ),
    );

    expect(designer.calls, 1);
    expect(controller.state.sessions, isEmpty);
    expect(controller.state.designingScene, isFalse);
  });

  test(
    'marks the controller as designing while the scene is pending',
    () async {
      controller.dispose();
      final gate = Completer<StructuredChatScene>();
      designer = _StubDesigner(gate: gate);
      controller = buildController(designer);
      final role = await roles.ensureDefaultRole(SpaceId.guest());

      final pending = controller.createStructuredChat(
        _draft(),
        ttsContext: _mimo,
        roleId: role.id,
      );
      await pumpEventQueue();

      expect(controller.state.designingScene, isTrue);

      gate.complete(_scene);
      await expectLater(pending, completes);
      expect(controller.state.designingScene, isFalse);
      expect(controller.state.sessions, hasLength(1));
    },
  );
}
