import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_audition_service.dart';
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_editor_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart'
    as role_repo;
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../support/local_ai_fakes.dart';

class _Fixture {
  _Fixture._({
    required this.root,
    required this.db,
    required this.roles,
    required this.sessions,
  });

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('role-editor-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final assets = VoiceAssetRepository(db, files);
    return _Fixture._(
      root: root,
      db: db,
      roles: role_repo.ConversationRoleRepository(db),
      sessions: LocalSessionRepository(db, files, assets),
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final role_repo.ConversationRoleRepository roles;
  final LocalSessionRepository sessions;

  ConversationRoleEditorController controller(
    LlmClient llm, {
    role_repo.ConversationRoleRepository? repository,
  }) {
    return ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: repository ?? roles,
      auditionService: ConversationRoleAuditionService(llm: llm),
    );
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

DirectorFields _overflowingDirectorFields(String fieldName) {
  final overflow = List.filled(301, '长').join();
  return _directorFieldsForTest(
    identity: fieldName == 'identity' ? overflow : '同龄室友',
    expressionStyle: fieldName == 'expressionStyle' ? overflow : '自然直接',
    relationship: fieldName == 'relationship' ? overflow : '',
    personality: fieldName == 'personality' ? overflow : '',
    tone: fieldName == 'tone' ? overflow : '',
    correctionNote: fieldName == 'correctionNote' ? overflow : '',
    boundaries: fieldName == 'boundaries' ? overflow : '',
    speechHabits: fieldName == 'speechHabits' ? overflow : '',
    performance: fieldName == 'performance' ? overflow : '',
    languagePractice: fieldName == 'languagePractice' ? overflow : '',
    conversationStyle: fieldName == 'conversationStyle' ? overflow : '',
    userBrief: fieldName == 'userBrief' ? overflow : '',
  );
}

DirectorFields _directorFieldsForTest({
  String identity = '同龄室友',
  String stylePresetId = relaxedCasualStyleId,
  String expressionStyle = '自然直接',
  String relationship = '',
  String personality = '',
  String tone = '',
  String correctionNote = '',
  String boundaries = '',
  String speechHabits = '',
  String performance = '',
  String languagePractice = '',
  String conversationStyle = '',
  String userBrief = '',
}) {
  return DirectorFields(
    identity: identity,
    stylePresetId: stylePresetId,
    expressionStyle: expressionStyle,
    relationship: relationship,
    personality: personality,
    tone: tone,
    correctionNote: correctionNote,
    boundaries: boundaries,
    speechHabits: speechHabits,
    performance: performance,
    languagePractice: languagePractice,
    conversationStyle: conversationStyle,
    userBrief: userBrief,
  );
}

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

final class _GatedRoleRepository extends role_repo.ConversationRoleRepository {
  _GatedRoleRepository(super.db);

  final Map<String, Completer<void>> gates = {};
  Completer<void>? createGate;
  Completer<void>? createStarted;
  Object? createError;

  @override
  Future<ConversationRole> createRole(
    SpaceId space,
    role_repo.ConversationRoleDraft draft,
  ) async {
    createStarted?.complete();
    final gate = createGate;
    if (gate != null) {
      await gate.future;
    }
    final error = createError;
    if (error != null) {
      throw error;
    }
    return super.createRole(space, draft);
  }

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

  test('director fields compare by value', () {
    final first = DirectorFields(identity: '同龄室友', relationship: '认识多年的朋友');
    final second = DirectorFields(identity: '同龄室友', relationship: '认识多年的朋友');

    expect(first, second);
    expect(first.hashCode, second.hashCode);
    expect(first, isNot(const DirectorFields(identity: '调整后的身份')));
  });

  test('quick create composes and saves a text-only role', () async {
    final controller = fixture.controller(RecordingLlmClient(''));

    await controller.startCreate(
      templateId: 'peer_roommate',
      name: 'Mia',
      brief: '在伦敦读设计',
    );
    expect(controller.state.draft.name, 'Mia');
    expect(controller.state.draft.directorFields.userBrief, '在伦敦读设计');
    expect(
      controller.state.draft.directorFields.expressionStyle,
      conversationStyleTemplateById(relaxedCasualStyleId)!.prompt,
    );

    controller.setDirectorPrompt(
      '${controller.state.draft.directorPrompt}手动补充',
    );
    final saved = await controller.save();

    expect(saved, isNotNull);
    expect(saved!.directorPrompt, contains('手动补充'));
    final stored = await fixture.roles.getRole(SpaceId.guest(), saved.id);
    expect(stored!.directorFields.userBrief, '在伦敦读设计');
  });

  test('auto prompt follows name and guided field changes', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate');
    expect(controller.state.draft.directorPrompt, isNot(contains('Mia')));

    controller.setName('Mia');
    expect(controller.state.draft.directorPrompt, contains('Mia'));

    controller.setDirectorFields(
      const DirectorFields(identity: '同龄室友', relationship: '认识多年的朋友'),
    );
    expect(controller.state.draft.directorPrompt, contains('认识多年的朋友'));
    expect(controller.state.draft.isDirectorManuallyEdited, isFalse);
  });

  test(
    'restoring the generated prompt switches back to automatic mode',
    () async {
      final controller = fixture.controller(RecordingLlmClient(''));
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
      final generatedPrompt = controller.state.draft.directorPrompt;

      controller.setDirectorPrompt('$generatedPrompt\n手动补充');
      expect(controller.state.draft.isDirectorManuallyEdited, isTrue);

      controller.setDirectorPrompt(generatedPrompt);
      expect(controller.state.draft.isDirectorManuallyEdited, isFalse);
      expect(controller.state.draft.isDirectorPromptStale, isFalse);

      controller.setName('Mia Later');
      expect(controller.state.draft.directorPrompt, contains('Mia Later'));
    },
  );

  test('custom identity keeps a legacy brief in userBrief', () async {
    final controller = fixture.controller(RecordingLlmClient(''));

    await controller.startCreate(
      templateId: customIdentityTemplateId,
      name: 'Mia',
      customIdentity: '独立书店老板',
      brief: '在伦敦读设计',
    );

    expect(controller.state.draft.directorFields.userBrief, '在伦敦读设计');
    expect(controller.state.draft.directorPrompt, contains('用户补充：在伦敦读设计'));
  });

  test('manual prompt survives reload and field edits', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    final manual = '${controller.state.draft.directorPrompt}\n手动补充';
    controller.setDirectorPrompt(manual);
    final saved = await controller.save();

    controller.setDirectorFields(const DirectorFields(identity: '调整后的身份'));
    expect(controller.state.draft.directorPrompt, manual);
    expect(controller.state.draft.isDirectorPromptStale, isTrue);

    await controller.loadRole(saved!.id);
    expect(controller.state.draft.isDirectorManuallyEdited, isTrue);
    expect(controller.state.draft.directorPrompt, manual);
  });

  test('custom identity and style persist after save and reload', () async {
    final controller = fixture.controller(RecordingLlmClient(''));

    await controller.startCreate(
      templateId: customIdentityTemplateId,
      styleId: customStyleTemplateId,
      name: 'Mia',
      customIdentity: '一位在伦敦生活的独立书店老板。',
      customStyle: '像老朋友一样直接，偶尔冷幽默。',
    );

    expect(controller.state.draft.directorFields.identity, contains('书店老板'));
    final saved = await controller.save();
    await controller.loadRole(saved!.id);

    expect(controller.state.draft.directorFields.identity, contains('书店老板'));
    expect(
      controller.state.draft.directorFields.expressionStyle,
      contains('冷幽默'),
    );
  });

  test('custom style whitespace uses balanced advanced defaults', () async {
    final controller = fixture.controller(RecordingLlmClient(''));

    await controller.startCreate(
      templateId: customIdentityTemplateId,
      styleId: customStyleTemplateId,
      name: 'Mia',
      customIdentity: '一位在伦敦生活的独立书店老板。',
      customStyle: '   ',
    );

    final fields = controller.state.draft.directorFields;
    expect(fields.expressionStyle, isEmpty);
    expect(fields.responseLength, RoleResponseLength.balanced);
    expect(fields.initiative, RoleInitiative.balanced);
    expect(fields.followUp, RoleFollowUp.balanced);
    expect(fields.humor, RoleHumor.none);
    expect(fields.correction, RoleCorrection.balanced);
  });

  test('guided edits keep manual text until regenerate is called', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    final manualPrompt = '${controller.state.draft.directorPrompt}手动补充';
    controller.setDirectorPrompt(manualPrompt);
    controller.setDirectorFields(
      const DirectorFields(identity: '调整后的身份设定', languagePractice: '只说目标语言'),
    );

    expect(controller.state.draft.directorPrompt, manualPrompt);
    expect(controller.state.draft.isDirectorPromptStale, isTrue);

    controller.regenerateDirectorPrompt();
    expect(controller.state.draft.directorPrompt, isNot(manualPrompt));
    expect(controller.state.draft.directorPrompt, contains('调整后的身份设定'));
    expect(controller.state.draft.isDirectorPromptStale, isFalse);
  });

  test('runAudition stores text only', () async {
    final llm = RecordingLlmClient('你好呀！最近怎么样？');
    final controller = fixture.controller(llm);

    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    final draftPrompt = controller.state.draft.directorPrompt;
    await controller.runAudition('试着和我聊聊伦敦。');

    expect(llm.calls, 1);
    expect(llm.lastMessages[1].content, contains(draftPrompt));
    expect(controller.state.auditionText, '你好呀！最近怎么样？');
    expect(controller.state.auditionError, isNull);
    expect(controller.state.auditionRunning, isFalse);
  });

  test('empty identity blocks save', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setDirectorFields(const DirectorFields(identity: '   '));

    final saved = await controller.save();

    expect(saved, isNull);
    expect(controller.state.saveError, contains('身份'));
    expect(await fixture.roles.listRoles(SpaceId.guest()), isEmpty);
  });

  test('invalid name and overlong director prompt block save', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    controller.setName('   ');
    expect(await controller.save(), isNull);
    expect(controller.state.saveError, isNotNull);

    controller.setName('Mia');
    controller.setDirectorPrompt('长' * 1201);
    expect(await controller.save(), isNull);
    expect(controller.state.saveError, isNotNull);
    expect(await fixture.roles.listRoles(SpaceId.guest()), isEmpty);
  });

  test('validation reports fields in page order', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: customIdentityTemplateId);

    expect(await controller.save(), isNull);
    expect(
      controller.state.saveFailure,
      ConversationRoleSaveFailure.validation,
    );
    expect(controller.state.validationIssues.map((issue) => issue.field), [
      ConversationRoleField.name,
      ConversationRoleField.identity,
    ]);
  });

  test('custom style requires expression text', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setDirectorFields(
      const DirectorFields(
        identity: '同龄室友',
        stylePresetId: customStyleTemplateId,
      ),
    );
    expect(await controller.save(), isNull);
    expect(
      controller.state.errorFor(ConversationRoleField.expressionStyle),
      isNotNull,
    );
  });

  test('legacy styleFields satisfy custom style validation', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(
      templateId: 'peer_roommate',
      name: 'Mia',
      styleId: customStyleTemplateId,
      styleFields: const DirectorFields(
        identity: '',
        stylePresetId: customStyleTemplateId,
        expressionStyle: '像老朋友一样直接',
      ),
    );
    expect(controller.state.draft.directorFields.expressionStyle, '像老朋友一样直接');
    expect(await controller.save(), isNotNull);
  });

  test('dirty state follows net content changes', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate');
    expect(controller.state.isDirty, isFalse);

    controller.setName('Mia');
    expect(controller.state.isDirty, isTrue);
    controller.setName('');
    expect(controller.state.isDirty, isFalse);
  });

  test('save preserves edits made while persistence is in flight', () async {
    final gate = Completer<void>();
    final repository = _GatedRoleRepository(fixture.db)
      ..createGate = gate
      ..createStarted = Completer<void>();
    final controller = fixture.controller(
      RecordingLlmClient(''),
      repository: repository,
    );
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    final saving = controller.save();
    await repository.createStarted!.future;
    controller.setName('Mia Later');
    gate.complete();

    final saved = await saving;
    expect(saved, isNotNull);
    expect(controller.state.draft.name, 'Mia Later');
    expect(controller.state.draft.roleId, saved!.id);
    expect(controller.state.isDirty, isTrue);
    final stored = await fixture.roles.getRole(SpaceId.guest(), saved.id);
    expect(stored!.name, 'Mia');
  });

  test(
    'save failure preserves edits and dirty state during persistence',
    () async {
      final gate = Completer<void>();
      final repository = _GatedRoleRepository(fixture.db)
        ..createGate = gate
        ..createStarted = Completer<void>()
        ..createError = StateError('offline');
      final controller = fixture.controller(
        RecordingLlmClient(''),
        repository: repository,
      );
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

      final saving = controller.save();
      await repository.createStarted!.future;
      controller.setName('Mia Later');
      gate.complete();

      expect(await saving, isNull);
      expect(controller.state.draft.name, 'Mia Later');
      expect(controller.state.draft.roleId, isNull);
      expect(controller.state.isDirty, isTrue);
      expect(
        controller.state.saveFailure,
        ConversationRoleSaveFailure.persistence,
      );
    },
  );

  test('invalid draft does not call the audition model', () async {
    final llm = RecordingLlmClient('不应调用');
    final controller = fixture.controller(llm);
    await controller.startCreate(templateId: customIdentityTemplateId);
    await controller.runAudition('hello');
    expect(llm.calls, 0);
  });

  test('prompt length is a directorPrompt validation issue', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    controller.setDirectorPrompt('提' * 1201);
    expect(await controller.save(), isNull);
    expect(
      controller.state.errorFor(ConversationRoleField.directorPrompt),
      isNotNull,
    );
  });

  test(
    'controller rejects oversized text in every DirectorFields text field',
    () async {
      const fieldNames = [
        'identity',
        'expressionStyle',
        'relationship',
        'personality',
        'tone',
        'correctionNote',
        'boundaries',
        'speechHabits',
        'performance',
        'languagePractice',
        'conversationStyle',
        'userBrief',
      ];

      for (final fieldName in fieldNames) {
        final controller = fixture.controller(RecordingLlmClient(''));
        await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
        controller.setDirectorFields(_overflowingDirectorFields(fieldName));

        expect(
          await controller.save(),
          isNull,
          reason: '$fieldName must be rejected by controller validation',
        );
        expect(
          controller.state.saveFailure,
          ConversationRoleSaveFailure.validation,
          reason: fieldName,
        );
        expect(
          controller.state.validationIssues.any(
            (issue) => issue.message.contains('300'),
          ),
          isTrue,
          reason: fieldName,
        );
      }
    },
  );

  test('rejects whitespace padding beyond the raw rune limit', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    final paddedIdentity = ' ${List.filled(300, '😀').join()} ';
    controller.setDirectorFields(
      _directorFieldsForTest(identity: paddedIdentity),
    );

    expect(await controller.save(), isNull);
    expect(
      controller.state.validationIssues.any(
        (issue) => issue.message.contains('300'),
      ),
      isTrue,
    );
  });

  test('update leaves existing session snapshots untouched', () async {
    final controller = fixture.controller(RecordingLlmClient(''));
    await controller.startCreate(
      templateId: 'peer_roommate',
      name: 'Mia',
      brief: '在伦敦读设计',
    );
    final created = await controller.save();
    final resolution = await fixture.roles.resolveRole(
      SpaceId.guest(),
      created!.id,
    );
    final session = await fixture.sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      voice: const VoiceSnapshot(
        profileName: 'Mia 的声音',
        sourceKind: VoiceSourceKind.design,
        designPrompt: '清晰自然的声音',
      ),
      role: resolution!,
      autoPlay: false,
    );

    await controller.loadRole(created.id);
    controller.setName('Mia Two');
    await controller.save();

    final unchanged = await fixture.sessions.getSession(
      SpaceId.guest(),
      session.id,
    );
    expect(unchanged!.roleSnapshot!.revision, created.revision);
    expect(unchanged.roleSnapshot!.name, 'Mia');
  });

  test('overlapping loadRole calls keep the newest request', () async {
    final first = await fixture.roles.createRole(
      SpaceId.guest(),
      role_repo.ConversationRoleDraft(
        name: 'First',
        tagline: '第一个',
        templateId: 'peer_roommate',
        directorPrompt: '【角色】\nFirst\n第一个角色。',
        directorFields: const DirectorFields(identity: '第一个'),
      ),
    );
    final second = await fixture.roles.createRole(
      SpaceId.guest(),
      role_repo.ConversationRoleDraft(
        name: 'Second',
        tagline: '第二个',
        templateId: 'peer_roommate',
        directorPrompt: '【角色】\nSecond\n第二个角色。',
        directorFields: const DirectorFields(identity: '第二个'),
      ),
    );
    final gated = _GatedRoleRepository(fixture.db);
    gated.gates[first.id] = Completer<void>();
    gated.gates[second.id] = Completer<void>();
    final controller = fixture.controller(
      RecordingLlmClient(''),
      repository: gated,
    );

    final firstLoad = controller.loadRole(first.id);
    final secondLoad = controller.loadRole(second.id);
    gated.gates[first.id]!.complete();
    await Future<void>.delayed(Duration.zero);
    gated.gates[second.id]!.complete();
    await Future.wait([firstLoad, secondLoad]);

    expect(controller.state.draft.roleId, second.id);
    expect(controller.state.draft.name, 'Second');
  });

  test('audition preserves typed text-model failures', () async {
    for (final failureKind in [
      LlmFailureKind.configuration,
      LlmFailureKind.network,
    ]) {
      final controller = fixture.controller(
        ThrowingLlmClient(LlmException(failureKind)),
      );
      await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

      await controller.runAudition('hello');

      expect(controller.state.auditionFailureKind, failureKind);
      expect(
        controller.state.auditionError,
        llmSafeMessageForKind(failureKind),
      );
    }
  });

  test('in-flight audition result is dropped after the draft resets', () async {
    final llm = ControllableLlmClient();
    final controller = fixture.controller(llm);
    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');

    final running = controller.runAudition('hello');
    while (!llm.hasPendingReply) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }

    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    llm.complete('stale reply');
    await running;

    expect(controller.state.auditionText, isNull);
    expect(controller.state.auditionRunning, isFalse);
    expect(controller.state.auditionError, isNull);
  });

  test('a stale failing audition keeps the newer text result', () async {
    final gate = Completer<void>();
    final llm = _GatedFailureLlm(gate, 'Oof. Tell me more.');
    final controller = fixture.controller(llm);

    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    final staleRun = controller.runAudition('stale');
    while (llm.calls < 1) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }

    await controller.startCreate(templateId: 'peer_roommate', name: 'Mia');
    await controller.runAudition('fresh');
    expect(controller.state.auditionText, 'Oof. Tell me more.');

    gate.complete();
    await staleRun;

    expect(controller.state.auditionText, 'Oof. Tell me more.');
    expect(controller.state.auditionError, isNull);
  });
}
