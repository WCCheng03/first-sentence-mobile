import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';
import 'voice_summary_card.dart' show voiceSourceLabel;

/// One role in the conversation-role library: identity line, voice source,
/// and the four row actions (edit, audition, set default, delete).
enum _RoleMenuAction { setDefault, delete }

class ConversationRoleCard extends StatelessWidget {
  const ConversationRoleCard({
    super.key,
    required this.role,
    required this.onEdit,
    required this.onAudition,
    required this.onDelete,
    this.isDefault = false,
    this.onSetDefault,
  });

  final ConversationRole role;
  final VoidCallback onEdit;
  final VoidCallback onAudition;

  /// Null when the last role must be retained.
  final VoidCallback? onDelete;

  /// Only provided for non-default roles; the default card hides the action.
  final VoidCallback? onSetDefault;
  final bool isDefault;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      spineColor: isDefault ? tokens.amber : tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  role.name,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
              if (isDefault)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm + 2,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.amber,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '默认角色',
                    style: AppType.caption.copyWith(
                      color: AppTokens.inkOnLight,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            role.tagline,
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            voiceSourceLabel(role.sourceKind),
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
                icon: const Icon(Icons.volume_up_outlined, size: 18),
                label: const Text('试演'),
              ),
              PopupMenuButton<_RoleMenuAction>(
                key: Key('role-more-${role.id}'),
                tooltip: '更多操作',
                onSelected: (action) {
                  switch (action) {
                    case _RoleMenuAction.setDefault:
                      onSetDefault?.call();
                    case _RoleMenuAction.delete:
                      onDelete?.call();
                  }
                },
                itemBuilder: (context) => [
                  if (onSetDefault != null)
                    PopupMenuItem(
                      key: Key('role-set-default-${role.id}'),
                      value: _RoleMenuAction.setDefault,
                      child: const Text('设为默认'),
                    ),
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
}
