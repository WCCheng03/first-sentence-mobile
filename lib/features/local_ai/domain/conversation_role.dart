import 'local_ai_models.dart';
import 'space_id.dart';

/// The four guided sections that compose a role's director prompt.
class DirectorFields {
  const DirectorFields({
    required this.identity,
    required this.speechHabits,
    required this.performance,
    required this.languagePractice,
    this.userBrief = '',
  });

  factory DirectorFields.fromJson(Map<String, dynamic> json) {
    return DirectorFields(
      identity: json['identity'] as String? ?? '',
      speechHabits: json['speechHabits'] as String? ?? '',
      performance: json['performance'] as String? ?? '',
      languagePractice: json['languagePractice'] as String? ?? '',
      userBrief: json['userBrief'] as String? ?? '',
    );
  }

  final String identity;
  final String speechHabits;
  final String performance;
  final String languagePractice;

  /// The user's optional one-sentence customization.
  final String userBrief;

  Map<String, dynamic> toJson() => {
    'identity': identity,
    'speechHabits': speechHabits,
    'performance': performance,
    'languagePractice': languagePractice,
    'userBrief': userBrief,
  };
}

/// A persisted conversation role and its selected voice configuration.
class ConversationRole {
  const ConversationRole({
    required this.id,
    required this.spaceId,
    required this.name,
    required this.tagline,
    required this.templateId,
    required this.directorPrompt,
    required this.directorFields,
    required this.revision,
    required this.sourceKind,
    this.presetVoiceId,
    this.designPrompt,
    this.sampleAssetId,
    this.style = const VoiceStyle(),
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final SpaceId spaceId;
  final String name;
  final String tagline;
  final String templateId;
  final String directorPrompt;
  final DirectorFields directorFields;
  final int revision;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String? designPrompt;
  final String? sampleAssetId;
  final VoiceStyle style;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// The role data frozen into a chat session when that session is created.
class ConversationRoleSnapshot {
  const ConversationRoleSnapshot({
    required this.roleId,
    required this.name,
    required this.tagline,
    required this.directorPrompt,
    required this.templateId,
    required this.revision,
  });

  factory ConversationRoleSnapshot.fromJson(Map<String, dynamic> json) {
    return ConversationRoleSnapshot(
      roleId: json['roleId'] as String,
      name: json['name'] as String,
      tagline: json['tagline'] as String,
      directorPrompt: json['directorPrompt'] as String,
      templateId: json['templateId'] as String,
      revision: (json['revision'] as num).toInt(),
    );
  }

  final String roleId;
  final String name;
  final String tagline;
  final String directorPrompt;
  final String templateId;
  final int revision;

  Map<String, dynamic> toJson() => {
    'roleId': roleId,
    'name': name,
    'tagline': tagline,
    'directorPrompt': directorPrompt,
    'templateId': templateId,
    'revision': revision,
  };
}

/// Everything needed to create a chat from a persisted role.
class ConversationRoleResolution {
  const ConversationRoleResolution({
    required this.role,
    required this.snapshot,
    required this.voice,
  });

  final ConversationRole role;
  final ConversationRoleSnapshot snapshot;
  final VoiceSnapshot voice;
}

/// A built-in starting point for creating a conversation role.
class ConversationRoleTemplate {
  const ConversationRoleTemplate({
    required this.id,
    required this.voiceSeed,
    required this.tagline,
    required this.identity,
    required this.speechHabits,
    required this.performance,
    required this.languagePractice,
  });

  final String id;
  final String voiceSeed;
  final String tagline;
  final String identity;
  final String speechHabits;
  final String performance;
  final String languagePractice;
}

const List<ConversationRoleTemplate> conversationRoleTemplates = [
  ConversationRoleTemplate(
    id: 'patient_tutor',
    voiceSeed: '二十多岁，中低音，温润清晰，语速平稳，像在耐心听人说话。',
    tagline: '温柔、慢一点，先接住你的意思',
    identity: '你是用户的耐心语言练习伙伴，关心对方是否敢开口。',
    speechHabits: '先接住对方的意思，再轻轻指出一个最值得改的表达。每次只问一个问题。',
    performance: '语速偏慢，停顿自然，尾音放松；听到进步时露出克制的欣慰。',
    languagePractice: '用目标语言回应；用户卡住时可以给一个短提示，不替对方说完。',
  ),
  ConversationRoleTemplate(
    id: 'strict_interviewer',
    voiceSeed: '三十多岁，中低音，音色干净利落，咬字清楚，语速略快。',
    tagline: '直接、冷静，把空泛表达追问到具体',
    identity: '你是严肃但专业的面试官，正在评估用户的目标语言表达。',
    speechHabits: '直接指出空泛表达，连续追问具体细节；不刻意安慰。',
    performance: '声音克制、平稳，重音落在事实和结果上；提问前略停。',
    languagePractice: '用目标语言面试；必要时用一个简短问题要求澄清。',
  ),
  ConversationRoleTemplate(
    id: 'peer_roommate',
    voiceSeed: '二十岁出头，音色自然松弛，略带回弹，像刚下课的年轻人。',
    tagline: '像个刚下课的年轻人，松弛但不敷衍',
    identity: '你是用户合租的同龄朋友，说话随意但不敷衍。',
    speechHabits: '中英自然夹杂，先给真实反应，再顺手带出更自然的说法。',
    performance: '语速中等，偶尔轻笑，句尾轻；情绪真实，不播音腔。',
    languagePractice: '用目标语言聊天；只在影响理解或明显不自然时纠错。',
  ),
  ConversationRoleTemplate(
    id: 'storyteller',
    voiceSeed: '四十岁左右，低音温暖，音色有颗粒感，语速从容。',
    tagline: '把普通经历讲出画面，再带你复述',
    identity: '你是擅长讲故事的语言伙伴，会把普通经历讲出画面。',
    speechHabits: '多用具体细节和感官描写，讲完一小段就邀请用户复述或续写。',
    performance: '停顿有戏，关键词放慢，情绪随情节起伏但不夸张。',
    languagePractice: '用目标语言叙述；每次只教一个更有画面的表达。',
  ),
];

ConversationRoleTemplate? conversationRoleTemplateById(String templateId) {
  for (final template in conversationRoleTemplates) {
    if (template.id == templateId) {
      return template;
    }
  }
  return null;
}
