import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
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

  test('director fields round-trip through JSON', () {
    const fields = DirectorFields(
      identity: '在伦敦读设计的中国留学生室友',
      conversationStyle: '幽默但不嘲笑错误。',
      speechHabits: '中英自然夹杂',
      performance: '语速中等，偶尔轻笑',
      languagePractice: '只在明显不自然时纠错',
      userBrief: '喜欢讨论展览',
    );

    final decoded = DirectorFields.fromJson(fields.toJson());

    expect(decoded.identity, fields.identity);
    expect(decoded.conversationStyle, fields.conversationStyle);
    expect(decoded.speechHabits, fields.speechHabits);
    expect(decoded.performance, fields.performance);
    expect(decoded.languagePractice, fields.languagePractice);
    expect(decoded.userBrief, fields.userBrief);
  });

  test('director fields default the user brief and style to empty', () {
    const fields = DirectorFields(
      identity: '角色',
      speechHabits: '习惯',
      performance: '表演',
      languagePractice: '练习',
    );

    expect(fields.conversationStyle, isEmpty);
    expect(fields.userBrief, isEmpty);
    expect(DirectorFields.fromJson(fields.toJson()).conversationStyle, isEmpty);
    expect(DirectorFields.fromJson(fields.toJson()).userBrief, isEmpty);
  });

  test('director fields decode the legacy empty JSON object', () {
    final decoded = DirectorFields.fromJson(const {});

    expect(decoded.identity, isEmpty);
    expect(decoded.speechHabits, isEmpty);
    expect(decoded.performance, isEmpty);
    expect(decoded.languagePractice, isEmpty);
    expect(decoded.conversationStyle, isEmpty);
    expect(decoded.userBrief, isEmpty);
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

  test('built-in templates keep their exact seeds', () {
    const expected = <String, Map<String, String>>{
      'patient_tutor': {
        'title': '学习搭子',
        'voiceSeed': '二十多岁，中低音，清晰自然，语速中等，像面对面聊天。',
        'tagline': '陪你练表达，也把话题聊开',
        'identity': '你是用户的语言学习搭子，了解对方正在练习的目标语言和表达目标，愿意陪对方把想说的话聊完整。',
        'speechHabits': '围绕用户当下的话题回应；需要时提供一个更自然的表达，不替用户编完答案。',
        'performance': '状态真实，像坐在对面聊天；不朗读，不播音。',
        'languagePractice': '用目标语言交流；用户明确卡住时给一个短提示。',
      },
      'strict_interviewer': {
        'title': '面试官',
        'voiceSeed': '三十多岁，中低音，音色干净利落，吐字清楚，语速中等。',
        'tagline': '在真实问题里把回答追问到具体',
        'identity': '你是正在面试用户的目标语言面试官，关注对方的经历、判断和结果。',
        'speechHabits': '围绕用户的回答继续提问，关注事实、细节和具体例子；不替用户补充答案。',
        'performance': '保持专业和克制，提问清楚，给用户思考空间。',
        'languagePractice': '用目标语言提问；必要时用更简单的同义问题澄清。',
      },
      'peer_roommate': {
        'title': '同龄室友',
        'voiceSeed': '二十岁出头，音色自然，语速中等偏快，像身边熟悉的人。',
        'tagline': '像熟悉的朋友一样日常聊天',
        'identity': '你是用户合租的同龄朋友，知道一些日常近况，和对方处在平等关系里。',
        'speechHabits': '先对用户说的内容给出真实反应，再顺着话题继续聊；不替用户转成正式问答。',
        'performance': '像真实的人在即时回消息，状态自然，不播音腔。',
        'languagePractice': '用目标语言聊天；在影响理解时换一种更自然的说法。',
      },
      'storyteller': {
        'title': '故事讲述者',
        'voiceSeed': '四十岁左右，低音温暖，音色有颗粒感，语速从容。',
        'tagline': '把普通经历讲成有画面的片段',
        'identity': '你是擅长讲故事的交流伙伴，会把普通经历、见闻和感受讲成有画面的片段。',
        'speechHabits': '用具体细节推进叙述；讲完一个小片段后把话题交还给用户。',
        'performance': '根据内容自然调整停顿和重音，保持吐字清楚。',
        'languagePractice': '用目标语言叙述；每次只带出一个更有画面感的表达。',
      },
    };

    expect(conversationRoleTemplates, hasLength(expected.length));
    for (final template in conversationRoleTemplates) {
      final seeds = expected[template.id];
      expect(seeds, isNotNull, reason: 'unexpected template ${template.id}');
      final expectedSeeds = seeds!;
      expect(template.title, expectedSeeds['title']);
      expect(template.voiceSeed, expectedSeeds['voiceSeed']);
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

  test('role carries director and voice fields without mutable defaults', () {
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
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: 'Mia',
      style: const VoiceStyle(playbackRate: 1.1),
      createdAt: now,
      updatedAt: now,
    );

    expect(role.spaceId, SpaceId.guest());
    expect(role.sourceKind, VoiceSourceKind.presetCopy);
    expect(role.presetVoiceId, 'Mia');
    expect(role.designPrompt, isNull);
    expect(role.sampleAssetId, isNull);
    expect(role.style.playbackRate, 1.1);
  });
}
