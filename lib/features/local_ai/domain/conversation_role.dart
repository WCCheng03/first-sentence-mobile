import 'local_ai_models.dart';
import 'space_id.dart';

/// The guided sections that compose a role's director prompt.
class DirectorFields {
  const DirectorFields({
    required this.identity,
    required this.speechHabits,
    required this.performance,
    required this.languagePractice,
    this.conversationStyle = '',
    this.userBrief = '',
  });

  factory DirectorFields.fromJson(Map<String, dynamic> json) {
    return DirectorFields(
      identity: json['identity'] as String? ?? '',
      speechHabits: json['speechHabits'] as String? ?? '',
      performance: json['performance'] as String? ?? '',
      languagePractice: json['languagePractice'] as String? ?? '',
      conversationStyle: json['conversationStyle'] as String? ?? '',
      userBrief: json['userBrief'] as String? ?? '',
    );
  }

  final String identity;
  final String speechHabits;
  final String performance;
  final String languagePractice;

  /// The selected style prompt, or an empty string for legacy roles.
  final String conversationStyle;

  /// The user's optional one-sentence customization.
  final String userBrief;

  Map<String, dynamic> toJson() => {
    'identity': identity,
    'speechHabits': speechHabits,
    'performance': performance,
    'languagePractice': languagePractice,
    'conversationStyle': conversationStyle,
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
    required this.title,
    required this.voiceSeed,
    required this.tagline,
    required this.identity,
    required this.speechHabits,
    required this.performance,
    required this.languagePractice,
  });

  final String id;
  final String title;
  final String voiceSeed;
  final String tagline;
  final String identity;
  final String speechHabits;
  final String performance;
  final String languagePractice;
}

const String customIdentityTemplateId = 'custom_identity';
const String neutralCustomVoiceSeed = '自然、清晰、贴近真实对话的声音，语速中等，不播音腔。';

const List<ConversationRoleTemplate> conversationRoleTemplates = [
  ConversationRoleTemplate(
    id: 'patient_tutor',
    title: '学习搭子',
    voiceSeed: '二十多岁，中低音，清晰自然，语速中等，像面对面聊天。',
    tagline: '陪你练表达，也把话题聊开',
    identity: '你是用户的语言学习搭子，了解对方正在练习的目标语言和表达目标，愿意陪对方把想说的话聊完整。',
    speechHabits: '围绕用户当下的话题回应；需要时提供一个更自然的表达，不替用户编完答案。',
    performance: '状态真实，像坐在对面聊天；不朗读，不播音。',
    languagePractice: '用目标语言交流；用户明确卡住时给一个短提示。',
  ),
  ConversationRoleTemplate(
    id: 'strict_interviewer',
    title: '面试官',
    voiceSeed: '三十多岁，中低音，音色干净利落，吐字清楚，语速中等。',
    tagline: '在真实问题里把回答追问到具体',
    identity: '你是正在面试用户的目标语言面试官，关注对方的经历、判断和结果。',
    speechHabits: '围绕用户的回答继续提问，关注事实、细节和具体例子；不替用户补充答案。',
    performance: '保持专业和克制，提问清楚，给用户思考空间。',
    languagePractice: '用目标语言提问；必要时用更简单的同义问题澄清。',
  ),
  ConversationRoleTemplate(
    id: 'peer_roommate',
    title: '同龄室友',
    voiceSeed: '二十岁出头，音色自然，语速中等偏快，像身边熟悉的人。',
    tagline: '像熟悉的朋友一样日常聊天',
    identity: '你是用户合租的同龄朋友，知道一些日常近况，和对方处在平等关系里。',
    speechHabits: '先对用户说的内容给出真实反应，再顺着话题继续聊；不替用户转成正式问答。',
    performance: '像真实的人在即时回消息，状态自然，不播音腔。',
    languagePractice: '用目标语言聊天；在影响理解时换一种更自然的说法。',
  ),
  ConversationRoleTemplate(
    id: 'storyteller',
    title: '故事讲述者',
    voiceSeed: '四十岁左右，低音温暖，音色有颗粒感，语速从容。',
    tagline: '把普通经历讲成有画面的片段',
    identity: '你是擅长讲故事的交流伙伴，会把普通经历、见闻和感受讲成有画面的片段。',
    speechHabits: '用具体细节推进叙述；讲完一个小片段后把话题交还给用户。',
    performance: '根据内容自然调整停顿和重音，保持吐字清楚。',
    languagePractice: '用目标语言叙述；每次只带出一个更有画面感的表达。',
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
