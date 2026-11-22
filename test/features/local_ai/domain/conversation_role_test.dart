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
      speechHabits: '中英自然夹杂',
      performance: '语速中等，偶尔轻笑',
      languagePractice: '只在明显不自然时纠错',
      userBrief: '喜欢讨论展览',
    );

    final decoded = DirectorFields.fromJson(fields.toJson());

    expect(decoded.identity, fields.identity);
    expect(decoded.speechHabits, fields.speechHabits);
    expect(decoded.performance, fields.performance);
    expect(decoded.languagePractice, fields.languagePractice);
    expect(decoded.userBrief, fields.userBrief);
  });

  test('director fields default the user brief to empty', () {
    const fields = DirectorFields(
      identity: '角色',
      speechHabits: '习惯',
      performance: '表演',
      languagePractice: '练习',
    );

    expect(fields.userBrief, isEmpty);
    expect(DirectorFields.fromJson(fields.toJson()).userBrief, isEmpty);
  });

  test('director fields decode the legacy empty JSON object', () {
    final decoded = DirectorFields.fromJson(const {});

    expect(decoded.identity, isEmpty);
    expect(decoded.speechHabits, isEmpty);
    expect(decoded.performance, isEmpty);
    expect(decoded.languagePractice, isEmpty);
    expect(decoded.userBrief, isEmpty);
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
        'voiceSeed': '二十多岁，中低音，温润清晰，语速平稳，像在耐心听人说话。',
        'tagline': '温柔、慢一点，先接住你的意思',
        'identity': '你是用户的耐心语言练习伙伴，关心对方是否敢开口。',
        'speechHabits': '先接住对方的意思，再轻轻指出一个最值得改的表达。每次只问一个问题。',
        'performance': '语速偏慢，停顿自然，尾音放松；听到进步时露出克制的欣慰。',
        'languagePractice': '用目标语言回应；用户卡住时可以给一个短提示，不替对方说完。',
      },
      'strict_interviewer': {
        'voiceSeed': '三十多岁，中低音，音色干净利落，咬字清楚，语速略快。',
        'tagline': '直接、冷静，把空泛表达追问到具体',
        'identity': '你是严肃但专业的面试官，正在评估用户的目标语言表达。',
        'speechHabits': '直接指出空泛表达，连续追问具体细节；不刻意安慰。',
        'performance': '声音克制、平稳，重音落在事实和结果上；提问前略停。',
        'languagePractice': '用目标语言面试；必要时用一个简短问题要求澄清。',
      },
      'peer_roommate': {
        'voiceSeed': '二十岁出头，音色自然松弛，略带回弹，像刚下课的年轻人。',
        'tagline': '像个刚下课的年轻人，松弛但不敷衍',
        'identity': '你是用户合租的同龄朋友，说话随意但不敷衍。',
        'speechHabits': '中英自然夹杂，先给真实反应，再顺手带出更自然的说法。',
        'performance': '语速中等，偶尔轻笑，句尾轻；情绪真实，不播音腔。',
        'languagePractice': '用目标语言聊天；只在影响理解或明显不自然时纠错。',
      },
      'storyteller': {
        'voiceSeed': '四十岁左右，低音温暖，音色有颗粒感，语速从容。',
        'tagline': '把普通经历讲出画面，再带你复述',
        'identity': '你是擅长讲故事的语言伙伴，会把普通经历讲出画面。',
        'speechHabits': '多用具体细节和感官描写，讲完一小段就邀请用户复述或续写。',
        'performance': '停顿有戏，关键词放慢，情绪随情节起伏但不夸张。',
        'languagePractice': '用目标语言叙述；每次只教一个更有画面的表达。',
      },
    };

    expect(conversationRoleTemplates, hasLength(expected.length));
    for (final template in conversationRoleTemplates) {
      final seeds = expected[template.id];
      expect(seeds, isNotNull, reason: 'unexpected template ${template.id}');
      expect(template.voiceSeed, seeds!['voiceSeed']);
      expect(template.tagline, seeds['tagline']);
      expect(template.identity, seeds['identity']);
      expect(template.speechHabits, seeds['speechHabits']);
      expect(template.performance, seeds['performance']);
      expect(template.languagePractice, seeds['languagePractice']);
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
