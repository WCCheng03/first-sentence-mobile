import 'conversation_role.dart';
import 'conversation_style.dart';

/// The deterministic prompt output produced from an identity and style.
class ComposedRolePrompts {
  const ComposedRolePrompts({
    required this.tagline,
    required this.voiceDesignPrompt,
    required this.directorPrompt,
    required this.directorFields,
  });

  final String tagline;
  final String voiceDesignPrompt;
  final String directorPrompt;
  final DirectorFields directorFields;
}

/// Composes editable role prompts from built-in or custom inputs without an LLM.
class RolePromptComposer {
  const RolePromptComposer();

  static const int _maxNameRunes = 40;
  static const int _maxTaglineRunes = 80;
  static const int _maxVoiceDesignPromptRunes = 300;
  static const int _maxDirectorPromptRunes = 1200;
  static const int _maxCreationTextRunes = 300;
  static const String _stylePriority = '以下风格优先于其他段落中关于语气、节奏、幽默、施压、纠错和追问的描述。';

  ComposedRolePrompts compose({
    required String templateId,
    required String styleId,
    required String name,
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
    final hasBrief = !isCustomIdentity && brief.isNotEmpty;
    final identityTitle = template?.title ?? '自定义身份';
    final styleTitle = style?.title ?? '自定义风格';

    final fields = DirectorFields(
      identity: hasBrief ? '$identity\n用户补充：$brief' : identity,
      speechHabits: template?.speechHabits ?? '',
      performance: template?.performance ?? '',
      languagePractice: template?.languagePractice ?? '',
      conversationStyle: stylePrompt,
      userBrief: hasBrief ? brief : '',
    );

    return ComposedRolePrompts(
      tagline: hasBrief
          ? String.fromCharCodes(brief.runes.take(_maxTaglineRunes))
          : '$identityTitle · $styleTitle',
      voiceDesignPrompt: template?.voiceSeed ?? neutralCustomVoiceSeed,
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

    if (fields.conversationStyle.isNotEmpty) {
      sections.add('【对话风格】\n$_stylePriority\n${fields.conversationStyle}');
    }

    if (fields.speechHabits.isNotEmpty) {
      sections.add('【说话习惯】\n${fields.speechHabits}');
    }
    if (fields.performance.isNotEmpty) {
      sections.add('【表演】\n${fields.performance}');
    }
    if (fields.languagePractice.isNotEmpty) {
      sections.add('【语言练习】\n${fields.languagePractice}');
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
      if (customIdentity.runes.length > _maxCreationTextRunes) {
        return '自定义身份不能超过 300 个字符';
      }
    } else if (brief.runes.length > _maxCreationTextRunes) {
      return '身份补充不能超过 300 个字符';
    }

    final isCustomStyle = styleId == customStyleTemplateId;
    if (!isCustomStyle && conversationStyleTemplateById(styleId) == null) {
      return '对话风格模板不存在';
    }
    if (isCustomStyle) {
      if (customStyle.trim().isEmpty) {
        return '自定义风格不能为空';
      }
      if (customStyle.runes.length > _maxCreationTextRunes) {
        return '自定义风格不能超过 300 个字符';
      }
    }

    return null;
  }

  String? validateRoleDraft({
    required String name,
    required String tagline,
    required String voiceDesignPrompt,
    required String directorPrompt,
  }) {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty || trimmedName.runes.length > _maxNameRunes) {
      return '角色名不能为空且不能超过 40 个字符';
    }

    final trimmedTagline = tagline.trim();
    if (trimmedTagline.runes.length > _maxTaglineRunes) {
      return '一句话介绍不能超过 80 个字符';
    }

    final trimmedVoiceDesignPrompt = voiceDesignPrompt.trim();
    if (trimmedVoiceDesignPrompt.isEmpty ||
        trimmedVoiceDesignPrompt.runes.length > _maxVoiceDesignPromptRunes) {
      return '音色描述不能为空且不能超过 300 个字符';
    }

    final trimmedDirectorPrompt = directorPrompt.trim();
    if (trimmedDirectorPrompt.isEmpty ||
        trimmedDirectorPrompt.runes.length > _maxDirectorPromptRunes) {
      return '导演提示词不能为空且不能超过 1200 个字符';
    }

    return null;
  }
}
