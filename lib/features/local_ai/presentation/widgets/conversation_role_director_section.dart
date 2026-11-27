import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';

/// The 导演设定 card: five guided fields plus a manual rebuild button. Editing
/// the fields never overwrites the compiled prompt until the user asks for it.
class ConversationRoleDirectorSection extends StatelessWidget {
  const ConversationRoleDirectorSection({
    super.key,
    required this.fields,
    required this.isPromptStale,
    required this.onFieldsChanged,
    required this.onRegenerate,
  });

  final DirectorFields fields;
  final bool isPromptStale;
  final ValueChanged<DirectorFields> onFieldsChanged;
  final VoidCallback onRegenerate;

  static const List<(String, String, String)> _fieldSpecs = [
    ('director-identity', '身份设定', 'identity'),
    ('director-conversation-style', '对话风格', 'conversationStyle'),
    ('director-speech-habits', '说话习惯', 'speechHabits'),
    ('director-performance', '表演方式', 'performance'),
    ('director-language-practice', '语言练习', 'languagePractice'),
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('导演设定', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '按提示改写每一段，角色会照此表演。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          for (var index = 0; index < _fieldSpecs.length; index++)
            _GuidedField(
              spec: _fieldSpecs[index],
              fields: fields,
              onFieldsChanged: onFieldsChanged,
            ),
          if (isPromptStale)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(
                '导演字段已修改，可重新生成完整提示词',
                style: AppType.caption.copyWith(color: tokens.amberText),
              ),
            ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton.icon(
            key: const Key('director-regenerate'),
            onPressed: onRegenerate,
            icon: const Icon(Icons.refresh),
            label: const Text('根据上方重新生成'),
          ),
        ],
      ),
    );
  }
}

/// One guided director field; [DirectorFields] has no copyWith, so the parent
/// rebuilds the whole struct from the spec key.
class _GuidedField extends StatelessWidget {
  const _GuidedField({
    required this.spec,
    required this.fields,
    required this.onFieldsChanged,
  });

  final (String, String, String) spec;
  final DirectorFields fields;
  final ValueChanged<DirectorFields> onFieldsChanged;

  @override
  Widget build(BuildContext context) {
    final (key, label, property) = spec;
    final value = switch (property) {
      'identity' => fields.identity,
      'conversationStyle' => fields.conversationStyle,
      'speechHabits' => fields.speechHabits,
      'performance' => fields.performance,
      _ => fields.languagePractice,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: TextFormField(
        key: Key(key),
        initialValue: value,
        maxLength: 300,
        minLines: 2,
        maxLines: 4,
        decoration: InputDecoration(labelText: label),
        onChanged: (text) => onFieldsChanged(
          DirectorFields(
            identity: property == 'identity' ? text : fields.identity,
            conversationStyle: property == 'conversationStyle'
                ? text
                : fields.conversationStyle,
            speechHabits: property == 'speechHabits'
                ? text
                : fields.speechHabits,
            performance: property == 'performance' ? text : fields.performance,
            languagePractice: property == 'languagePractice'
                ? text
                : fields.languagePractice,
            userBrief: fields.userBrief,
          ),
        ),
      ),
    );
  }
}
