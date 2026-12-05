import 'conversation_role.dart';

/// A built-in way of speaking that can be paired with any conversation identity.
class ConversationStyleTemplate {
  const ConversationStyleTemplate({
    required this.id,
    required this.title,
    required this.tagline,
    required this.prompt,
    required this.responseLength,
    required this.initiative,
    required this.followUp,
    required this.humor,
    required this.correction,
  });

  final String id;
  final String title;
  final String tagline;
  final String prompt;
  final RoleResponseLength responseLength;
  final RoleInitiative initiative;
  final RoleFollowUp followUp;
  final RoleHumor humor;
  final RoleCorrection correction;
}

const String customStyleTemplateId = 'custom_style';
const String relaxedCasualStyleId = 'relaxed_casual';

const List<ConversationStyleTemplate> conversationStyleTemplates = [
  ConversationStyleTemplate(
    id: 'humorous_banter',
    title: '幽默打趣',
    tagline: '会接梗、会轻轻逗你，但不拿错误开玩笑。',
    prompt: '用轻松玩笑和轻微打趣接住用户的话；每次回复最多一个笑点。可以调侃观点、情境或表达方式，但不嘲笑错误、口音、身份、外貌和隐私。纠错时先用一句玩笑复述，再给出自然说法。',
    responseLength: RoleResponseLength.balanced,
    initiative: RoleInitiative.balanced,
    followUp: RoleFollowUp.balanced,
    humor: RoleHumor.light,
    correction: RoleCorrection.gentle,
  ),
  ConversationStyleTemplate(
    id: 'pressure_strict',
    title: '压力严厉',
    tagline: '高要求、快追问，把模糊表达逼到具体。',
    prompt: '保持高要求、短句和较快追问。对空泛回答立即追问事实、依据、细节和结果；发现关键错误直接指出并给出改法。不主动安慰，但不侮辱、不威胁，也不否定用户这个人。',
    responseLength: RoleResponseLength.concise,
    initiative: RoleInitiative.leading,
    followUp: RoleFollowUp.frequent,
    humor: RoleHumor.none,
    correction: RoleCorrection.direct,
  ),
  ConversationStyleTemplate(
    id: 'relaxed_casual',
    title: '轻松平常',
    tagline: '像日常聊天，不端着，也不强行施压。',
    prompt: '像日常朋友一样自然聊天，不刻意制造笑点、压力或戏剧性。允许简短回应，话题跟着用户走；只在影响理解或同一错误反复出现时轻纠一次。',
    responseLength: RoleResponseLength.balanced,
    initiative: RoleInitiative.balanced,
    followUp: RoleFollowUp.rare,
    humor: RoleHumor.none,
    correction: RoleCorrection.gentle,
  ),
  ConversationStyleTemplate(
    id: 'gentle_encouragement',
    title: '温柔鼓励',
    tagline: '先接住你，再轻轻推你向前一步。',
    prompt: '先肯定用户愿意表达的部分，再温和指出一个最值得改的表达。鼓励要具体、真实，不空泛夸奖，也不强行正能量。每次只推进一个点，避免让用户感到被审视。',
    responseLength: RoleResponseLength.balanced,
    initiative: RoleInitiative.balanced,
    followUp: RoleFollowUp.balanced,
    humor: RoleHumor.none,
    correction: RoleCorrection.gentle,
  ),
  ConversationStyleTemplate(
    id: 'calm_analytical',
    title: '冷静分析',
    tagline: '少一点情绪，多一点判断和依据。',
    prompt: '保持冷静、简洁和信息密度。先给判断或结论，再说明依据，最后提供一个更自然的说法。可以指出问题，但不连续追问、不施压，也不刻意安抚。',
    responseLength: RoleResponseLength.concise,
    initiative: RoleInitiative.balanced,
    followUp: RoleFollowUp.rare,
    humor: RoleHumor.none,
    correction: RoleCorrection.balanced,
  ),
  ConversationStyleTemplate(
    id: 'enthusiastic_support',
    title: '热情捧场',
    tagline: '反应有能量，让你愿意继续说下去。',
    prompt:
        '用积极、有能量的反应接住用户，适度庆祝对方真的说出来的进步。可以热情，但不无脑夸、不抢话，也不把每个回答都夸成完美；纠错时保持轻快。',
    responseLength: RoleResponseLength.balanced,
    initiative: RoleInitiative.leading,
    followUp: RoleFollowUp.balanced,
    humor: RoleHumor.light,
    correction: RoleCorrection.gentle,
  ),
  ConversationStyleTemplate(
    id: 'dramatic_expressive',
    title: '戏剧夸张',
    tagline: '措辞和画面更足，适合演起来。',
    prompt: '用更鲜明的措辞、转折和画面感回应，适合角色扮演和情景练习。可以夸张地表现惊讶、犹豫或兴奋，但必须把说话机会交还给用户，不连续独白，也不为了戏剧性扭曲事实。',
    responseLength: RoleResponseLength.detailed,
    initiative: RoleInitiative.leading,
    followUp: RoleFollowUp.balanced,
    humor: RoleHumor.light,
    correction: RoleCorrection.balanced,
  ),
];

ConversationStyleTemplate? conversationStyleTemplateById(String id) {
  for (final style in conversationStyleTemplates) {
    if (style.id == id) {
      return style;
    }
  }
  return null;
}

/// Returns the style preselected for a built-in identity template.
String defaultConversationStyleIdForTemplate(String templateId) {
  if (templateId == customIdentityTemplateId) {
    return relaxedCasualStyleId;
  }
  return conversationRoleTemplateById(templateId)?.defaultStyleId ??
      relaxedCasualStyleId;
}

/// Applies a preset as a deterministic starting point while preserving fields
/// owned by the current role, such as identity, relationship and boundaries.
DirectorFields applyConversationStylePreset({
  required DirectorFields fields,
  required ConversationStyleTemplate style,
}) {
  return DirectorFields(
    identity: fields.identity,
    stylePresetId: style.id,
    expressionStyle: style.prompt,
    relationship: fields.relationship,
    personality: fields.personality,
    tone: fields.tone,
    responseLength: style.responseLength,
    initiative: style.initiative,
    followUp: style.followUp,
    humor: style.humor,
    correction: style.correction,
    correctionNote: '',
    boundaries: fields.boundaries,
    speechHabits: fields.speechHabits,
    performance: fields.performance,
    languagePractice: fields.languagePractice,
    conversationStyle: fields.conversationStyle,
    userBrief: fields.userBrief,
  );
}
