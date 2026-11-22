import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/structured_chat_scene_designer.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_prompt_builder.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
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
  String topic = '在咖啡店点单',
}) => StructuredChatDraft(
  languageCode: languageCode,
  languageName: '过时名称',
  level: 'A1',
  topic: topic,
);

const DirectorFields _roleFields = DirectorFields(
  identity: '你是一位耐心的语言练习伙伴。',
  speechHabits: '先回应，再给一个短提示。',
  performance: '语速自然，停顿放松。',
  languagePractice: '用目标语言交流。',
);

ConversationRoleDraft _roleDraft({
  String name = 'Mia',
  String? directorPrompt,
  VoiceStyle style = const VoiceStyle(),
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
    sourceKind: VoiceSourceKind.design,
    designPrompt: '清晰自然的测试音色',
    style: style,
  );
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late LocalSessionRepository sessions;
  late ConversationRoleRepository roles;
  late _StubDesigner designer;
  late LocalAiHomeController controller;

  LocalAiHomeController buildController(_StubDesigner stubDesigner) {
    return LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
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

  test('general chat freezes the default role and its voice', () async {
    final id = await controller.createGeneralChat();
    final role = await roles.getDefaultRole(SpaceId.guest());
    final session = controller.state.sessions.single;

    expect(role, isNotNull);
    expect(session.id, id);
    expect(session.roleSnapshot!.roleId, role!.id);
    expect(session.roleSnapshot!.directorPrompt, role.directorPrompt);
    expect(session.voiceSnapshot.profileName, role.name);
  });

  test(
    'load exposes the default role without writing legacy voice settings',
    () async {
      await controller.load();

      expect(controller.state.defaultRole, isNotNull);
      expect(controller.state.defaultRole!.name, '默认语伴');
      expect(await db.select(db.voiceSettings).get(), isEmpty);
    },
  );

  test('general chat uses an explicitly selected role', () async {
    final defaultRole = await roles.ensureDefaultRole(SpaceId.guest());
    final selected = await roles.createRole(
      SpaceId.guest(),
      _roleDraft(name: '面试官'),
    );
    expect(selected.id, isNot(defaultRole.id));

    final id = await controller.createGeneralChat(roleId: selected.id);
    final session = controller.state.sessions.single;

    expect(session.id, id);
    expect(session.roleSnapshot!.roleId, selected.id);
    expect(session.roleSnapshot!.name, '面试官');
    expect(session.voiceSnapshot.profileName, '面试官');
  });

  test(
    'general chat rejects a missing role without creating a session',
    () async {
      await expectLater(
        controller.createGeneralChat(roleId: 'missing-role'),
        throwsArgumentError,
      );

      expect(controller.state.sessions, isEmpty);
      expect(await sessions.listSessions(SpaceId.guest()), isEmpty);
    },
  );

  test('structured chat rejects a missing role before designing', () async {
    await expectLater(
      controller.createStructuredChat(_draft(), roleId: 'missing-role'),
      throwsArgumentError,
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
      roleId: selected.id,
    );
    final session = controller.state.sessions.single;

    expect(session.id, id);
    expect(session.roleSnapshot!.roleId, selected.id);
    expect(session.roleSnapshot!.directorPrompt, selected.directorPrompt);
    expect(session.voiceSnapshot.profileName, selected.name);
    expect(designer.lastRole!.roleId, selected.id);
    expect(designer.lastRole!.directorPrompt, selected.directorPrompt);
  });

  test(
    'designs the scene before writing one session with scene and topic',
    () async {
      final id = await controller.createStructuredChat(_draft());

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
      await controller.createStructuredChat(_draft(topic: '   '));

      expect(designer.lastTopic, isNull);
      expect(controller.state.sessions.single.topic, isNull);
    },
  );

  test('ignores legacy domain columns on existing sessions', () async {
    final id = await controller.createStructuredChat(_draft());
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
    final id = await controller.createStructuredChat(_draft());

    expect(id, isNotEmpty);
    expect(designer.calls, 1);
    expect(controller.state.sessions.single.id, id);
  });

  test('rejects a stale language before designing', () async {
    await expectLater(
      controller.createStructuredChat(_draft(languageCode: 'xx')),
      throwsA(isA<ArgumentError>()),
    );

    expect(designer.calls, 0);
    expect(controller.state.sessions, isEmpty);
    expect(controller.state.designingScene, isFalse);
  });

  test('blocks structured start when no text model is configured', () async {
    controller.dispose();
    designer = _StubDesigner(
      error: const LlmException(LlmFailureKind.configuration),
    );
    controller = buildController(designer);
    await controller.load();

    await expectLater(
      controller.createStructuredChat(_draft()),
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

    await expectLater(
      controller.createStructuredChat(_draft()),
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

    await expectLater(
      controller.createStructuredChat(_draft()),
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

      final pending = controller.createStructuredChat(_draft());
      await pumpEventQueue();

      expect(controller.state.designingScene, isTrue);

      gate.complete(_scene);
      await expectLater(pending, completes);
      expect(controller.state.designingScene, isFalse);
      expect(controller.state.sessions, hasLength(1));
    },
  );
}
