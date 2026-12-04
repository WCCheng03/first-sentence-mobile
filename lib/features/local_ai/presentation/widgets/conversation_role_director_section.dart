import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';

/// Identity plus the controlled prompt rebuild action.
///
/// Structured style fields live in [ConversationRoleStyleSection]. Editing
/// either section leaves the full prompt untouched until the user regenerates.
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

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('身份与提示词', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '身份决定 TA 是谁；表达方式、互动节奏和边界在下方设置。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          TextFormField(
            key: const Key('role-identity'),
            initialValue: fields.identity,
            minLines: 2,
            maxLines: 4,
            maxLength: 300,
            decoration: const InputDecoration(
              labelText: '角色身份',
              alignLabelWithHint: true,
              hintText: '例如：和用户合租的同龄朋友',
            ),
            onChanged: (text) => onFieldsChanged(
              DirectorFields(
                identity: text,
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
                speechHabits: fields.speechHabits,
                performance: fields.performance,
                languagePractice: fields.languagePractice,
                conversationStyle: fields.conversationStyle,
                userBrief: fields.userBrief,
              ),
            ),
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
