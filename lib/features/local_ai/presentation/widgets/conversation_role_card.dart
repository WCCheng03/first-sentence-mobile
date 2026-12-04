import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';
import '../../domain/conversation_style.dart';

/// One role in the conversation-role library: identity line, text style,
/// edit/audition actions, and a destructive overflow action.
enum _RoleMenuAction { delete }

class ConversationRoleCard extends StatelessWidget {
  const ConversationRoleCard({
    super.key,
    required this.role,
    required this.onEdit,
    required this.onAudition,
    required this.onDelete,
  });

  final ConversationRole role;
  final VoidCallback onEdit;
  final VoidCallback onAudition;

  /// Null when the last role must be retained.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(role.name, style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            role.tagline,
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _styleLabel(role),
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: tokens.line),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            children: [
              TextButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('编辑'),
              ),
              TextButton.icon(
                onPressed: onAudition,
                icon: const Icon(Icons.chat_bubble_outline, size: 18),
                label: const Text('试演'),
              ),
              PopupMenuButton<_RoleMenuAction>(
                key: Key('role-more-${role.id}'),
                tooltip: '更多操作',
                onSelected: (action) {
                  switch (action) {
                    case _RoleMenuAction.delete:
                      onDelete?.call();
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    key: Key('role-delete-${role.id}'),
                    value: _RoleMenuAction.delete,
                    enabled: onDelete != null,
                    child: Text(
                      '删除',
                      style: TextStyle(color: context.tokens.redText),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (onDelete == null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                '至少保留一个对话角色，当前角色不能删除。',
                key: const Key('role-delete-disabled-reason'),
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ),
        ],
      ),
    );
  }

  String _styleLabel(ConversationRole role) {
    final styleId = role.directorFields.stylePresetId.trim();
    final title = styleId == customStyleTemplateId
        ? '自定义风格'
        : conversationStyleTemplateById(styleId)?.title ?? '自定义风格';
    return '文本角色 · $title';
  }
}
