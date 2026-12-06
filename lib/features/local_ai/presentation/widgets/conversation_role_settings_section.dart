import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/conversation_role.dart';
import 'conversation_role_style_section.dart';

/// Identity, structured style controls, and optional supplemental text for a
/// text-only conversation role.
class ConversationRoleSettingsSection extends StatelessWidget {
  const ConversationRoleSettingsSection({
    super.key,
    required this.fields,
    required this.inherited,
    required this.templateTitle,
    required this.styleTitle,
    required this.onChanged,
    required this.identityFocusNode,
    required this.expressionFocusNode,
    this.identityError,
    this.expressionStyleError,
    this.settingsError,
  });

  final DirectorFields fields;
  final bool inherited;
  final String templateTitle;
  final String styleTitle;
  final ValueChanged<DirectorFields> onChanged;
  final FocusNode identityFocusNode;
  final FocusNode expressionFocusNode;
  final String? identityError;
  final String? expressionStyleError;
  final String? settingsError;

  DirectorFields _with({
    String? identity,
    String? speechHabits,
    String? performance,
    String? languagePractice,
    String? userBrief,
  }) {
    return DirectorFields(
      identity: identity ?? fields.identity,
      stylePresetId: fields.stylePresetId,
      expressionStyle: fields.expressionStyle,
      relationship: fields.relationship,
      personality: fields.personality,
      tone: fields.tone,
      responseLength: fields.responseLength,
      initiative: fields.initiative,
      followUp: fields.followUp,
      humor: fields.humor,
      correction: fields.correction,
      correctionNote: fields.correctionNote,
      boundaries: fields.boundaries,
      speechHabits: speechHabits ?? fields.speechHabits,
      performance: performance ?? fields.performance,
      languagePractice: languagePractice ?? fields.languagePractice,
      conversationStyle: fields.conversationStyle,
      userBrief: userBrief ?? fields.userBrief,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          inherited
              ? '身份来自「$templateTitle」，表达来自「$styleTitle」。'
              : '当前使用自定义设置，修改会直接写入这个角色。',
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        if (settingsError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            settingsError!,
            key: const Key('role-settings-error'),
            style: AppType.caption.copyWith(color: tokens.redText),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        const _GroupTitle('身份'),
        const SizedBox(height: AppSpacing.sm),
        TextFormField(
          key: const Key('role-identity'),
          initialValue: fields.identity,
          focusNode: identityFocusNode,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: InputDecoration(
            labelText: '角色身份',
            alignLabelWithHint: true,
            hintText: '例如：和用户合租的同龄朋友',
            errorText: identityError,
          ),
          onChanged: (value) => onChanged(_with(identity: value)),
        ),
        const SizedBox(height: AppSpacing.lg),
        ConversationRoleStyleSection.embedded(
          fields: fields,
          onChanged: onChanged,
          expressionFocusNode: expressionFocusNode,
          expressionError: expressionStyleError,
        ),
        const SizedBox(height: AppSpacing.lg),
        const _GroupTitle('补充设定'),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '以下内容均为选填，每项最多 300 字。',
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '“表达习惯”和“对话表现”只影响文字回复，不代表声音表演。',
          key: const Key('role-text-only-settings-note'),
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextFormField(
          key: const Key('role-speech-habits'),
          initialValue: fields.speechHabits,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '表达习惯',
            alignLabelWithHint: true,
            hintText: '例如：先回应对方，再顺着话题继续聊',
          ),
          onChanged: (value) => onChanged(_with(speechHabits: value)),
        ),
        TextFormField(
          key: const Key('role-performance'),
          initialValue: fields.performance,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '对话表现',
            alignLabelWithHint: true,
            hintText: '例如：像真实的人在即时回消息，表达口语化',
          ),
          onChanged: (value) => onChanged(_with(performance: value)),
        ),
        TextFormField(
          key: const Key('role-language-practice'),
          initialValue: fields.languagePractice,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '语言练习',
            alignLabelWithHint: true,
            hintText: '例如：用目标语言交流，卡住时给一个短提示',
          ),
          onChanged: (value) => onChanged(_with(languagePractice: value)),
        ),
        TextFormField(
          key: const Key('role-user-brief'),
          initialValue: fields.userBrief,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '身份补充',
            alignLabelWithHint: true,
            hintText: '例如：在伦敦读设计，最近在准备作品集',
          ),
          onChanged: (value) => onChanged(_with(userBrief: value)),
        ),
      ],
    );
  }
}

class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: AppType.label.copyWith(color: context.tokens.inkSoft),
    );
  }
}
