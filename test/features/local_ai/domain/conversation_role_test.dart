import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

void main() {
  test('snapshot round-trips every director field', () {
    const snapshot = ConversationRoleSnapshot(
      roleId: 'r1',
      name: 'Mia',
      tagline: '留学生室友',
      directorPrompt: '【角色】Mia',
      templateId: 'peer_roommate',
      revision: 3,
    );

    final decoded = ConversationRoleSnapshot.fromJson(snapshot.toJson());

    expect(decoded.roleId, 'r1');
    expect(decoded.name, 'Mia');
    expect(decoded.tagline, '留学生室友');
    expect(decoded.directorPrompt, '【角色】Mia');
    expect(decoded.templateId, 'peer_roommate');
    expect(decoded.revision, 3);
  });

  test('structured director fields round-trip through JSON', () {
    const fields = DirectorFields(
      identity: '在伦敦读设计的中国留学生室友',
      stylePresetId: 'relaxed_casual',
      expressionStyle: '先接住对方，再给一个具体表达',
      relationship: '同龄室友',
      personality: '好奇、坦率',
      tone: '轻松自然',
      responseLength: RoleResponseLength.detailed,
      initiative: RoleInitiative.leading,
      followUp: RoleFollowUp.frequent,
      humor: RoleHumor.light,
      correction: RoleCorrection.gentle,
      correctionNote: '只纠正影响理解的表达',
      boundaries: '不讨论隐私',
      speechHabits: '中英自然夹杂',
      performance: '语速中等，偶尔轻笑',
      languagePractice: '只在明显不自然时纠错',
      conversationStyle: '像老朋友一样聊天',
      userBrief: '喜欢讨论展览',
    );

    final decoded = DirectorFields.fromJson(fields.toJson());

    expect(decoded.identity, fields.identity);
    expect(decoded.stylePresetId, fields.stylePresetId);
    expect(decoded.expressionStyle, fields.expressionStyle);
    expect(decoded.relationship, fields.relationship);
    expect(decoded.personality, fields.personality);
    expect(decoded.tone, fields.tone);
    expect(decoded.responseLength, RoleResponseLength.detailed);
    expect(decoded.initiative, RoleInitiative.leading);
    expect(decoded.followUp, RoleFollowUp.frequent);
    expect(decoded.humor, RoleHumor.light);
    expect(decoded.correction, RoleCorrection.gentle);
    expect(decoded.correctionNote, fields.correctionNote);
    expect(decoded.boundaries, fields.boundaries);
    expect(decoded.speechHabits, fields.speechHabits);
    expect(decoded.performance, fields.performance);
    expect(decoded.languagePractice, fields.languagePractice);
    expect(decoded.conversationStyle, fields.conversationStyle);
    expect(decoded.userBrief, fields.userBrief);
  });

  test('legacy director fields receive new defaults', () {
    final fields = DirectorFields.fromJson({'identity': '书店老板'});

    expect(fields.expressionStyle, isEmpty);
    expect(fields.relationship, isEmpty);
    expect(fields.personality, isEmpty);
    expect(fields.tone, isEmpty);
    expect(fields.responseLength, RoleResponseLength.balanced);
    expect(fields.initiative, RoleInitiative.balanced);
    expect(fields.followUp, RoleFollowUp.balanced);
    expect(fields.humor, RoleHumor.none);
    expect(fields.correction, RoleCorrection.balanced);
    expect(fields.correctionNote, isEmpty);
    expect(fields.boundaries, isEmpty);
  });

  test('legacy director fields remain readable and are preserved in JSON', () {
    final fields = DirectorFields.fromJson(const {
      'identity': '书店老板',
      'conversationStyle': '直接，偶尔冷幽默。',
      'speechHabits': '短句，先回应再追问。',
      'performance': '停顿自然。',
      'languagePractice': '每次只纠一个表达。',
      'userBrief': '喜欢讨论小说。',
    });

    expect(fields.conversationStyle, '直接，偶尔冷幽默。');
    expect(fields.speechHabits, '短句，先回应再追问。');
    expect(fields.performance, '停顿自然。');
    expect(fields.languagePractice, '每次只纠一个表达。');
    expect(fields.userBrief, '喜欢讨论小说。');
    expect(fields.toJson(), containsPair('conversationStyle', '直接，偶尔冷幽默。'));
    expect(fields.toJson(), containsPair('speechHabits', '短句，先回应再追问。'));
    expect(fields.toJson(), containsPair('performance', '停顿自然。'));
    expect(fields.toJson(), containsPair('languagePractice', '每次只纠一个表达。'));
    expect(fields.toJson(), containsPair('userBrief', '喜欢讨论小说。'));
  });

  test('unknown structured enum values fall back to explicit defaults', () {
    final fields = DirectorFields.fromJson(const {
      'responseLength': 'unknown',
      'initiative': 'unknown',
      'followUp': 'unknown',
      'humor': 'unknown',
      'correction': 'unknown',
    });

    expect(fields.responseLength, RoleResponseLength.balanced);
    expect(fields.initiative, RoleInitiative.balanced);
    expect(fields.followUp, RoleFollowUp.balanced);
    expect(fields.humor, RoleHumor.none);
    expect(fields.correction, RoleCorrection.balanced);
  });

  test('director fields decode the legacy empty JSON object', () {
    final decoded = DirectorFields.fromJson(const {});

    expect(decoded.identity, isEmpty);
    expect(decoded.conversationStyle, isEmpty);
    expect(decoded.speechHabits, isEmpty);
    expect(decoded.performance, isEmpty);
    expect(decoded.languagePractice, isEmpty);
    expect(decoded.userBrief, isEmpty);
    expect(decoded.responseLength, RoleResponseLength.balanced);
    expect(decoded.initiative, RoleInitiative.balanced);
    expect(decoded.followUp, RoleFollowUp.balanced);
    expect(decoded.humor, RoleHumor.none);
    expect(decoded.correction, RoleCorrection.balanced);
  });

  test('custom identity constants are stable', () {
    expect(customIdentityTemplateId, 'custom_identity');
    expect(neutralCustomVoiceSeed, '自然、清晰、贴近真实对话的声音，语速中等，不播音腔。');
  });

  test('four built-in templates have stable ids', () {
    expect(conversationRoleTemplates.map((t) => t.id), [
      'patient_tutor',
      'strict_interviewer',
      'peer_roommate',
      'storyteller',
    ]);
  });

  test('built-in templates keep their exact identity and style seeds', () {
    const expected = <String, Map<String, String>>{
      'patient_tutor': {
        'title': '学习搭子',
        'tagline': '陪你练表达，也把话题聊开',
        'identity': '你是用户的语言学习搭子，了解对方正在练习的目标语言和表达目标，愿意陪对方把想说的话聊完整。',
        'speechHabits': '围绕用户当下的话题回应；需要时提供一个更自然的表达，不替用户编完答案。',
        'performance': '保持真实对话感；不把互动变成照本宣科的讲解。',
        'languagePractice': '用目标语言交流；用户明确卡住时给一个短提示。',
      },
      'strict_interviewer': {
        'title': '面试官',
        'tagline': '在真实问题里把回答追问到具体',
        'identity': '你是正在面试用户的目标语言面试官，关注对方的经历、判断和结果。',
        'speechHabits': '围绕用户的回答继续提问，关注事实、细节和具体例子；不替用户补充答案。',
        'performance': '保持专业和克制，提问清楚，给用户思考空间。',
        'languagePractice': '用目标语言提问；必要时用更简单的同义问题澄清。',
      },
      'peer_roommate': {
        'title': '同龄室友',
        'tagline': '像熟悉的朋友一样日常聊天',
        'identity': '你是用户合租的同龄朋友，知道一些日常近况，和对方处在平等关系里。',
        'speechHabits': '先对用户说的内容给出真实反应，再顺着话题继续聊；不替用户转成正式问答。',
        'performance': '像真实的人在即时回消息，表达口语化、具体。',
        'languagePractice': '用目标语言聊天；在影响理解时换一种更自然的说法。',
      },
      'storyteller': {
        'title': '故事讲述者',
        'tagline': '把普通经历讲成有画面的片段',
        'identity': '你是擅长讲故事的交流伙伴，会把普通经历、见闻和感受讲成有画面的片段。',
        'speechHabits': '用具体细节推进叙述；讲完一个小片段后把话题交还给用户。',
        'performance': '用具体动作、场景和转折推进叙述，让片段有画面。',
        'languagePractice': '用目标语言叙述；每次只带出一个更有画面感的表达。',
      },
    };

    expect(conversationRoleTemplates, hasLength(expected.length));
    for (final template in conversationRoleTemplates) {
      final seeds = expected[template.id];
      expect(seeds, isNotNull, reason: 'unexpected template ${template.id}');
      final expectedSeeds = seeds!;
      expect(template.title, expectedSeeds['title']);
      expect(template.tagline, expectedSeeds['tagline']);
      expect(template.identity, expectedSeeds['identity']);
      expect(template.speechHabits, expectedSeeds['speechHabits']);
      expect(template.performance, expectedSeeds['performance']);
      expect(template.languagePractice, expectedSeeds['languagePractice']);
    }
  });

  test('template lookup returns a match and null for unknown ids', () {
    expect(conversationRoleTemplateById('storyteller')?.id, 'storyteller');
    expect(conversationRoleTemplateById('missing'), isNull);
  });

  test('role carries only text role fields', () {
    final now = DateTime.utc(2026, 10, 26);
    final role = ConversationRole(
      id: 'role-1',
      spaceId: SpaceId.guest(),
      name: 'Mia',
      tagline: '留学生室友',
      templateId: 'peer_roommate',
      directorPrompt: '【角色】Mia',
      directorFields: const DirectorFields(
        identity: '在伦敦读设计的中国留学生室友',
        speechHabits: '中英自然夹杂',
        performance: '语速中等',
        languagePractice: '自然纠错',
      ),
      revision: 1,
      createdAt: now,
      updatedAt: now,
    );

    expect(role.spaceId, SpaceId.guest());
    expect(role.name, 'Mia');
    expect(role.directorFields.identity, contains('留学生室友'));
    expect(role.revision, 1);
    expect(role.createdAt, now);
    expect(role.updatedAt, now);
  });

  test('role resolution pairs a role with its frozen text snapshot', () {
    final now = DateTime.utc(2026, 10, 26);
    final role = ConversationRole(
      id: 'role-1',
      spaceId: SpaceId.guest(),
      name: 'Mia',
      tagline: '留学生室友',
      templateId: 'peer_roommate',
      directorPrompt: '【角色】Mia',
      directorFields: const DirectorFields(identity: '留学生室友'),
      revision: 1,
      createdAt: now,
      updatedAt: now,
    );
    final resolution = ConversationRoleResolution(
      role: role,
      snapshot: ConversationRoleSnapshot(
        roleId: role.id,
        name: role.name,
        tagline: role.tagline,
        directorPrompt: role.directorPrompt,
        templateId: role.templateId,
        revision: role.revision,
      ),
    );

    expect(resolution.role.id, 'role-1');
    expect(resolution.snapshot.directorPrompt, '【角色】Mia');
  });
}
