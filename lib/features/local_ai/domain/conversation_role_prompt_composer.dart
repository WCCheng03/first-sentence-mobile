import 'conversation_role.dart';
import 'conversation_style.dart';

/// The deterministic prompt output produced from an identity and style.
class ComposedRolePrompts {
  const ComposedRolePrompts({
    required this.tagline,
    required this.directorPrompt,
    required this.directorFields,
  });

  final String tagline;
  final String directorPrompt;
  final DirectorFields directorFields;
}

/// Composes editable role prompts from built-in or custom inputs without an LLM.
class RolePromptComposer {
  const RolePromptComposer();

  ComposedRolePrompts compose({
    required String templateId,
    required String styleId,
    required String name,
    String? tagline,
    String brief = '',
    String customIdentity = '',
    String customStyle = '',
  }) {
    final error = validateCreationInput(
      templateId: templateId,
      styleId: styleId,
      customIdentity: customIdentity,
      customStyle: customStyle,
      brief: brief,
    );
    if (error != null) {
      throw ArgumentError(error);
    }

    return _compose(
      templateId: templateId,
      styleId: styleId,
      name: name,
      tagline: tagline,
      brief: brief,
      customIdentity: customIdentity,
      customStyle: customStyle,
    );
  }

  ComposedRolePrompts composeDraft({
    required String templateId,
    String? styleId,
    String name = '',
    String? tagline,
    String brief = '',
    String customIdentity = '',
    String customStyle = '',
  }) {
    final resolvedStyleId =
        styleId ?? defaultConversationStyleIdForTemplate(templateId);
    if (templateId != customIdentityTemplateId &&
        conversationRoleTemplateById(templateId) == null) {
      throw ArgumentError('身份模板不存在');
    }
    if (resolvedStyleId != customStyleTemplateId &&
        conversationStyleTemplateById(resolvedStyleId) == null) {
      throw ArgumentError('对话风格模板不存在');
    }

    return _compose(
      templateId: templateId,
      styleId: resolvedStyleId,
      name: name,
      tagline: tagline,
      brief: brief,
      customIdentity: customIdentity,
      customStyle: customStyle,
    );
  }

  ComposedRolePrompts _compose({
    required String templateId,
    required String styleId,
    required String name,
    required String? tagline,
    required String brief,
    required String customIdentity,
    required String customStyle,
  }) {
    final isCustomIdentity = templateId == customIdentityTemplateId;
    final isCustomStyle = styleId == customStyleTemplateId;
    final template = isCustomIdentity
        ? null
        : conversationRoleTemplateById(templateId)!;
    final style = isCustomStyle
        ? null
        : conversationStyleTemplateById(styleId)!;
    final identity = isCustomIdentity
        ? customIdentity.trim()
        : template!.identity;
    final stylePrompt = isCustomStyle ? customStyle.trim() : style!.prompt;
    final userBrief = brief.trim();

    final baseFields = DirectorFields(
      identity: identity,
      stylePresetId: styleId,
      expressionStyle: stylePrompt,
      speechHabits: template?.speechHabits ?? '',
      performance: template?.performance ?? '',
      languagePractice: template?.languagePractice ?? '',
      userBrief: userBrief,
    );
    final fields = style == null
        ? baseFields
        : applyConversationStylePreset(fields: baseFields, style: style);

    return ComposedRolePrompts(
      tagline: tagline ?? template?.tagline ?? '',
      directorPrompt: buildDirectorPrompt(name: name, fields: fields),
      directorFields: fields,
    );
  }

  String buildDirectorPrompt({
    required String name,
    required DirectorFields fields,
  }) {
    final sections = <String>[];
    final roleBody = [
      if (name.isNotEmpty) name,
      if (fields.identity.isNotEmpty) fields.identity,
    ].join('\n');
    if (roleBody.isNotEmpty) {
      sections.add('【角色】\n$roleBody');
    }

    if (fields.relationship.isNotEmpty) {
      sections.add('【与用户的关系】\n${fields.relationship}');
    }

    final personalityAndTone = <String>[
      if (fields.personality.isNotEmpty) '性格：${fields.personality}',
      if (fields.tone.isNotEmpty) '语气：${fields.tone}',
    ];
    if (personalityAndTone.isNotEmpty) {
      sections.add('【性格与整体语气】\n${personalityAndTone.join('\n')}');
    }

    if (fields.expressionStyle.isNotEmpty) {
      sections.add('【表达方式】\n${fields.expressionStyle}');
    }

    sections.add('【回复长度】\n${fields.responseLength.label}');
    sections.add('【主动程度】\n${fields.initiative.label}');
    sections.add('【追问频率】\n${fields.followUp.label}');
    sections.add('【幽默程度】\n${fields.humor.label}');

    final correctionLines = <String>[
      fields.correction.label,
      if (fields.correctionNote.isNotEmpty) '补充说明：${fields.correctionNote}',
    ];
    sections.add('【纠错方式】\n${correctionLines.join('\n')}');

    if (fields.boundaries.isNotEmpty) {
      sections.add('【表达边界】\n${fields.boundaries}');
    }

    final legacySupplements = <String>[
      if (fields.conversationStyle.isNotEmpty)
        '旧版对话风格：${fields.conversationStyle}',
      if (fields.speechHabits.isNotEmpty) '说话习惯：${fields.speechHabits}',
      if (fields.performance.isNotEmpty) '表演：${fields.performance}',
      if (fields.languagePractice.isNotEmpty) '语言练习：${fields.languagePractice}',
      if (fields.userBrief.isNotEmpty) '用户补充：${fields.userBrief}',
    ];
    if (legacySupplements.isNotEmpty) {
      sections.add('【补充设定】\n${legacySupplements.join('\n')}');
    }

    return sections.join('\n\n');
  }

  String? validateCreationInput({
    required String templateId,
    required String styleId,
    String customIdentity = '',
    String customStyle = '',
    String brief = '',
  }) {
    final isCustomIdentity = templateId == customIdentityTemplateId;
    if (!isCustomIdentity && conversationRoleTemplateById(templateId) == null) {
      return '身份模板不存在';
    }

    if (isCustomIdentity) {
      if (customIdentity.trim().isEmpty) {
        return '自定义身份不能为空';
      }
      if (customIdentity.trim().runes.length >
          ConversationRoleLimits.advancedTextRunes) {
        return '自定义身份不能超过 300 个字符';
      }
    }
    if (brief.trim().runes.length > ConversationRoleLimits.advancedTextRunes) {
      return '身份补充不能超过 300 个字符';
    }

    final isCustomStyle = styleId == customStyleTemplateId;
    if (!isCustomStyle && conversationStyleTemplateById(styleId) == null) {
      return '对话风格模板不存在';
    }
    if (isCustomStyle) {
      if (customStyle.trim().runes.length >
          ConversationRoleLimits.advancedTextRunes) {
        return '自定义风格不能超过 300 个字符';
      }
    }

    return null;
  }

  String? validateRoleDraft({
    required String name,
    required String tagline,
    required String directorPrompt,
    DirectorFields? directorFields,
  }) {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty ||
        trimmedName.runes.length > ConversationRoleLimits.nameRunes) {
      return '角色名不能为空且不能超过 40 个字符';
    }

    final trimmedTagline = tagline.trim();
    if (trimmedTagline.runes.length > ConversationRoleLimits.taglineRunes) {
      return '一句话介绍不能超过 80 个字符';
    }

    if (directorFields != null) {
      final oversizedLabel = firstOversizedDirectorFieldsTextLabel(
        directorFields,
      );
      if (oversizedLabel != null) {
        return '“$oversizedLabel”不能超过 300 个字符';
      }
    }

    final trimmedDirectorPrompt = directorPrompt.trim();
    if (trimmedDirectorPrompt.isEmpty ||
        trimmedDirectorPrompt.runes.length >
            ConversationRoleLimits.directorPromptRunes) {
      return '导演提示词不能为空且不能超过 1200 个字符';
    }

    return null;
  }
}
