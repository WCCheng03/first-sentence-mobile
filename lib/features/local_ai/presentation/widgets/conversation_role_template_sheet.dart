import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';
import '../../domain/conversation_style.dart';

/// Global role-name constraint, shared with the editor and repositories.
const int conversationRoleNameMaxLength = 40;

/// Maximum rune count for custom identity, custom style, and identity brief.
const int conversationRoleCreationTextMaxLength = 300;

/// Editor route for a role that does not exist yet.
const String conversationRoleEditorRoute = '/local-ai/conversation-role-editor';

/// The identity selected by [ConversationRoleTemplateSheet].
class ConversationRoleTemplateSelection {
  const ConversationRoleTemplateSelection({required this.templateId});

  final String templateId;
}

/// Single-step creation flow: choose an identity and open its draft directly.
///
/// The sheet owns only selection; the caller owns navigation.
class ConversationRoleTemplateSheet extends StatelessWidget {
  const ConversationRoleTemplateSheet({super.key});

  void _select(BuildContext context, String templateId) {
    Navigator.of(context)
        .pop(ConversationRoleTemplateSelection(templateId: templateId));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('先选身份', style: AppType.title.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '选一个身份，马上开始编辑 TA 的说话方式。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          for (final identity in conversationRoleTemplates) ...[
            SizedBox(
              width: double.infinity,
              child: _TemplateCard(
                key: Key('role-identity-${identity.id}'),
                title: identity.title,
                tagline: identity.tagline,
                defaultStyleLabel:
                    '默认风格 · ${conversationStyleTemplateById(identity.defaultStyleId)!.title}',
                onTap: () => _select(context, identity.id),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          SizedBox(
            width: double.infinity,
            child: _TemplateCard(
              key: const Key('role-identity-custom_identity'),
              title: '自定义身份',
              tagline: '自己定义 TA 是谁、和你是什么关系。',
              defaultStyleLabel:
                  '默认风格 · ${conversationStyleTemplateById(defaultConversationStyleIdForTemplate(customIdentityTemplateId))!.title}',
              onTap: () => _select(context, customIdentityTemplateId),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({
    super.key,
    required this.title,
    required this.tagline,
    required this.defaultStyleLabel,
    required this.onTap,
  });

  final String title;
  final String tagline;
  final String defaultStyleLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(tagline, style: AppType.caption.copyWith(color: tokens.inkSoft)),
          const SizedBox(height: AppSpacing.sm),
          Text(
            defaultStyleLabel,
            style: AppType.caption.copyWith(color: tokens.primary),
          ),
        ],
      ),
    );
  }
}
