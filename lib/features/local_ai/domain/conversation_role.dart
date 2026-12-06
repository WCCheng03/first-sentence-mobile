import 'space_id.dart';

enum RoleResponseLength {
  concise('简短'),
  balanced('均衡'),
  detailed('充分');

  const RoleResponseLength(this.label);

  final String label;
}

enum RoleInitiative {
  listening('倾听'),
  balanced('均衡'),
  leading('主动推进');

  const RoleInitiative(this.label);

  final String label;
}

enum RoleFollowUp {
  rare('少'),
  balanced('适中'),
  frequent('多');

  const RoleFollowUp(this.label);

  final String label;
}

enum RoleHumor {
  none('无'),
  light('偶尔'),
  frequent('明显');

  const RoleHumor(this.label);

  final String label;
}

enum RoleCorrection {
  gentle('温和'),
  balanced('均衡'),
  direct('直接');

  const RoleCorrection(this.label);

  final String label;
}

/// Shared persistence and editor limits for conversation-role text.
abstract final class ConversationRoleLimits {
  static const int nameRunes = 40;
  static const int taglineRunes = 80;
  static const int advancedTextRunes = 300;
  static const int directorPromptRunes = 1200;
}

/// The guided sections that compose a role's director prompt.
class DirectorFields {
  const DirectorFields({
    required this.identity,
    this.stylePresetId = '',
    this.expressionStyle = '',
    this.relationship = '',
    this.personality = '',
    this.tone = '',
    this.responseLength = RoleResponseLength.balanced,
    this.initiative = RoleInitiative.balanced,
    this.followUp = RoleFollowUp.balanced,
    this.humor = RoleHumor.none,
    this.correction = RoleCorrection.balanced,
    this.correctionNote = '',
    this.boundaries = '',
    this.speechHabits = '',
    this.performance = '',
    this.languagePractice = '',
    this.conversationStyle = '',
    this.userBrief = '',
  });

  factory DirectorFields.fromJson(Map<String, dynamic> json) {
    return DirectorFields(
      identity: json['identity'] as String? ?? '',
      stylePresetId: json['stylePresetId'] as String? ?? '',
      expressionStyle: json['expressionStyle'] as String? ?? '',
      relationship: json['relationship'] as String? ?? '',
      personality: json['personality'] as String? ?? '',
      tone: json['tone'] as String? ?? '',
      responseLength: _roleResponseLengthFromJson(json['responseLength']),
      initiative: _roleInitiativeFromJson(json['initiative']),
      followUp: _roleFollowUpFromJson(json['followUp']),
      humor: _roleHumorFromJson(json['humor']),
      correction: _roleCorrectionFromJson(json['correction']),
      correctionNote: json['correctionNote'] as String? ?? '',
      boundaries: json['boundaries'] as String? ?? '',
      speechHabits: json['speechHabits'] as String? ?? '',
      performance: json['performance'] as String? ?? '',
      languagePractice: json['languagePractice'] as String? ?? '',
      conversationStyle: json['conversationStyle'] as String? ?? '',
      userBrief: json['userBrief'] as String? ?? '',
    );
  }

  final String identity;
  final String stylePresetId;
  final String expressionStyle;
  final String relationship;
  final String personality;
  final String tone;
  final RoleResponseLength responseLength;
  final RoleInitiative initiative;
  final RoleFollowUp followUp;
  final RoleHumor humor;
  final RoleCorrection correction;
  final String correctionNote;
  final String boundaries;

  /// Legacy text fields stay readable and are compiled as supplements.
  final String speechHabits;
  final String performance;
  final String languagePractice;

  /// The legacy single-field style prompt, or an empty string for new roles.
  final String conversationStyle;

  /// The user's optional one-sentence customization.
  final String userBrief;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DirectorFields &&
            identity == other.identity &&
            stylePresetId == other.stylePresetId &&
            expressionStyle == other.expressionStyle &&
            relationship == other.relationship &&
            personality == other.personality &&
            tone == other.tone &&
            responseLength == other.responseLength &&
            initiative == other.initiative &&
            followUp == other.followUp &&
            humor == other.humor &&
            correction == other.correction &&
            correctionNote == other.correctionNote &&
            boundaries == other.boundaries &&
            speechHabits == other.speechHabits &&
            performance == other.performance &&
            languagePractice == other.languagePractice &&
            conversationStyle == other.conversationStyle &&
            userBrief == other.userBrief;
  }

  @override
  int get hashCode => Object.hash(
    identity,
    stylePresetId,
    expressionStyle,
    relationship,
    personality,
    tone,
    responseLength,
    initiative,
    followUp,
    humor,
    correction,
    correctionNote,
    boundaries,
    speechHabits,
    performance,
    languagePractice,
    conversationStyle,
    userBrief,
  );

  Map<String, dynamic> toJson() => {
    'identity': identity,
    'stylePresetId': stylePresetId,
    'expressionStyle': expressionStyle,
    'relationship': relationship,
    'personality': personality,
    'tone': tone,
    'responseLength': responseLength.name,
    'initiative': initiative.name,
    'followUp': followUp.name,
    'humor': humor.name,
    'correction': correction.name,
    'correctionNote': correctionNote,
    'boundaries': boundaries,
    'speechHabits': speechHabits,
    'performance': performance,
    'languagePractice': languagePractice,
    'conversationStyle': conversationStyle,
    'userBrief': userBrief,
  };
}

/// Returns the first editable role-setting label whose rune count exceeds
/// [maxRunes], in visual field order.
String? firstOversizedDirectorFieldsTextLabel(
  DirectorFields fields, {
  int maxRunes = ConversationRoleLimits.advancedTextRunes,
}) {
  final texts = <(String, String)>[
    ('角色身份', fields.identity),
    ('表达方式', fields.expressionStyle),
    ('与用户的关系', fields.relationship),
    ('性格', fields.personality),
    ('整体语气', fields.tone),
    ('纠错补充', fields.correctionNote),
    ('表达边界', fields.boundaries),
    ('表达习惯', fields.speechHabits),
    ('对话表现', fields.performance),
    ('语言练习', fields.languagePractice),
    ('旧版对话风格', fields.conversationStyle),
    ('身份补充', fields.userBrief),
  ];
  for (final (label, value) in texts) {
    if (value.trim().runes.length > maxRunes) {
      return label;
    }
  }
  return null;
}

RoleResponseLength _roleResponseLengthFromJson(Object? value) {
  for (final item in RoleResponseLength.values) {
    if (item.name == value) {
      return item;
    }
  }
  return RoleResponseLength.balanced;
}

RoleInitiative _roleInitiativeFromJson(Object? value) {
  for (final item in RoleInitiative.values) {
    if (item.name == value) {
      return item;
    }
  }
  return RoleInitiative.balanced;
}

RoleFollowUp _roleFollowUpFromJson(Object? value) {
  for (final item in RoleFollowUp.values) {
    if (item.name == value) {
      return item;
    }
  }
  return RoleFollowUp.balanced;
}

RoleHumor _roleHumorFromJson(Object? value) {
  for (final item in RoleHumor.values) {
    if (item.name == value) {
      return item;
    }
  }
  return RoleHumor.none;
}

RoleCorrection _roleCorrectionFromJson(Object? value) {
  for (final item in RoleCorrection.values) {
    if (item.name == value) {
      return item;
    }
  }
  return RoleCorrection.balanced;
}

/// A persisted text-only conversation role.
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
  });

  final ConversationRole role;
  final ConversationRoleSnapshot snapshot;
}

/// A built-in starting point for creating a conversation role.
class ConversationRoleTemplate {
  const ConversationRoleTemplate({
    required this.id,
    required this.defaultStyleId,
    required this.title,
    required this.voiceSeed,
    required this.tagline,
    required this.identity,
    required this.speechHabits,
    required this.performance,
    required this.languagePractice,
  });

  final String id;
  final String defaultStyleId;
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
    defaultStyleId: 'relaxed_casual',
    title: '学习搭子',
    voiceSeed: '二十多岁，中低音，清晰自然，语速中等，像面对面聊天。',
    tagline: '陪你练表达，也把话题聊开',
    identity: '你是用户的语言学习搭子，了解对方正在练习的目标语言和表达目标，愿意陪对方把想说的话聊完整。',
    speechHabits: '围绕用户当下的话题回应；需要时提供一个更自然的表达，不替用户编完答案。',
    performance: '保持真实对话感；不把互动变成照本宣科的讲解。',
    languagePractice: '用目标语言交流；用户明确卡住时给一个短提示。',
  ),
  ConversationRoleTemplate(
    id: 'strict_interviewer',
    defaultStyleId: 'pressure_strict',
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
    defaultStyleId: 'relaxed_casual',
    title: '同龄室友',
    voiceSeed: '二十岁出头，音色自然，语速中等偏快，像身边熟悉的人。',
    tagline: '像熟悉的朋友一样日常聊天',
    identity: '你是用户合租的同龄朋友，知道一些日常近况，和对方处在平等关系里。',
    speechHabits: '先对用户说的内容给出真实反应，再顺着话题继续聊；不替用户转成正式问答。',
    performance: '像真实的人在即时回消息，表达口语化、具体。',
    languagePractice: '用目标语言聊天；在影响理解时换一种更自然的说法。',
  ),
  ConversationRoleTemplate(
    id: 'storyteller',
    defaultStyleId: 'dramatic_expressive',
    title: '故事讲述者',
    voiceSeed: '四十岁左右，低音温暖，音色有颗粒感，语速从容。',
    tagline: '把普通经历讲成有画面的片段',
    identity: '你是擅长讲故事的交流伙伴，会把普通经历、见闻和感受讲成有画面的片段。',
    speechHabits: '用具体细节推进叙述；讲完一个小片段后把话题交还给用户。',
    performance: '用具体动作、场景和转折推进叙述，让片段有画面。',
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
