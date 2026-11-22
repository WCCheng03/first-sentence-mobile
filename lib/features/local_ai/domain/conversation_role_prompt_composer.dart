import 'conversation_role.dart';

/// The deterministic prompt output produced from a role template and brief.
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

/// Composes editable role prompts from built-in templates without an LLM.
class RolePromptComposer {
  const RolePromptComposer();

  static const int _maxNameRunes = 40;
  static const int _maxTaglineRunes = 80;
  static const int _maxVoiceDesignPromptRunes = 300;
  static const int _maxDirectorPromptRunes = 1200;

  ComposedRolePrompts compose({
    required ConversationRoleTemplate template,
    required String name,
    required String brief,
  }) {
    final hasBrief = brief.isNotEmpty;
    final fields = DirectorFields(
      identity: hasBrief
          ? '${template.identity}\n用户补充：$brief'
          : template.identity,
      speechHabits: template.speechHabits,
      performance: template.performance,
      languagePractice: template.languagePractice,
      userBrief: brief,
    );

    return ComposedRolePrompts(
      tagline: hasBrief
          ? String.fromCharCodes(brief.runes.take(_maxTaglineRunes))
          : template.tagline,
      voiceDesignPrompt: template.voiceSeed,
      directorPrompt: buildDirectorPrompt(name: name, fields: fields),
      directorFields: fields,
    );
  }

  String buildDirectorPrompt({
    required String name,
    required DirectorFields fields,
  }) {
    return [
      '【角色】\n$name\n${fields.identity}',
      '【说话习惯】\n${fields.speechHabits}',
      '【表演】\n${fields.performance}',
      '【语言练习】\n${fields.languagePractice}',
    ].join('\n\n');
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
