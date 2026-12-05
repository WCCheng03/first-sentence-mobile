import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';

enum VoicePreviewVisualState { idle, loading, succeeded }

class VoiceMenuAction {
  const VoiceMenuAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelected,
    this.destructive = false,
  });

  final String id;
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool destructive;
}

class VoiceOptionCard<T> extends StatelessWidget {
  const VoiceOptionCard({
    super.key,
    required this.value,
    required this.title,
    required this.sourceLabel,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.summary,
    this.statusLabel,
    this.previewState = VoicePreviewVisualState.idle,
    this.onPreview,
    this.previewKey,
  });

  final T value;
  final String title;
  final String sourceLabel;
  final String? summary;
  final String? statusLabel;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final VoicePreviewVisualState previewState;
  final VoidCallback? onPreview;
  final Key? previewKey;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      onTap: onTap,
      padding: EdgeInsets.zero,
      borderColor: selected ? tokens.primary : null,
      backgroundColor: selected ? tokens.primary.withValues(alpha: 0.08) : null,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _VoiceSourceIcon(icon: icon, selected: selected),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: _VoiceCardText(
                title: title,
                sourceLabel: sourceLabel,
                summary: summary,
              ),
            ),
            if (statusLabel case final label?) ...[
              const SizedBox(width: AppSpacing.sm),
              _VoiceStatusPill(label: label),
            ],
            const SizedBox(width: AppSpacing.xs),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Radio<T>(value: value),
                _VoicePreviewButton(
                  controlKey: previewKey,
                  state: previewState,
                  onPressed: onPreview,
                  compact: true,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class VoiceManagementCard extends StatelessWidget {
  const VoiceManagementCard({
    super.key,
    required this.title,
    required this.sourceLabel,
    required this.icon,
    required this.busy,
    required this.previewState,
    this.summary,
    this.statusLabel,
    this.onPreview,
    this.onEdit,
    this.menuActions = const [],
    this.previewKey,
    this.editKey,
    this.menuKey,
  });

  final String title;
  final String sourceLabel;
  final String? summary;
  final String? statusLabel;
  final IconData icon;
  final bool busy;
  final VoicePreviewVisualState previewState;
  final VoidCallback? onPreview;
  final VoidCallback? onEdit;
  final List<VoiceMenuAction> menuActions;
  final Key? previewKey;
  final Key? editKey;
  final Key? menuKey;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final showMenu = menuActions.isNotEmpty;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _VoiceSourceIcon(icon: icon, selected: false),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: _VoiceCardText(
                  title: title,
                  sourceLabel: sourceLabel,
                  summary: summary,
                ),
              ),
              if (statusLabel case final label?) ...[
                const SizedBox(width: AppSpacing.sm),
                _VoiceStatusPill(label: label),
              ],
            ],
          ),
          if (onPreview != null || onEdit != null || showMenu) ...[
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                _VoicePreviewButton(
                  controlKey: previewKey,
                  state: previewState,
                  onPressed: busy ? null : onPreview,
                  compact: false,
                ),
                if (onEdit != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  TextButton.icon(
                    key: editKey,
                    onPressed: busy ? null : onEdit,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('编辑'),
                  ),
                ],
                const Spacer(),
                if (showMenu)
                  PopupMenuButton<VoiceMenuAction>(
                    key: menuKey,
                    enabled: !busy,
                    tooltip: '更多',
                    icon: const Icon(Icons.more_horiz),
                    onSelected: (action) => action.onSelected(),
                    itemBuilder: (context) {
                      return [
                        for (final action in menuActions)
                          PopupMenuItem<VoiceMenuAction>(
                            key: Key('voice-menu-action-${action.id}'),
                            value: action,
                            child: Row(
                              children: [
                                Icon(
                                  action.icon,
                                  size: 18,
                                  color: action.destructive
                                      ? tokens.redText
                                      : tokens.inkSoft,
                                ),
                                const SizedBox(width: AppSpacing.sm),
                                Text(
                                  action.label,
                                  style: AppType.body.copyWith(
                                    color: action.destructive
                                        ? tokens.redText
                                        : tokens.ink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ];
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _VoiceSourceIcon extends StatelessWidget {
  const _VoiceSourceIcon({required this.icon, required this.selected});

  final IconData icon;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: selected
            ? tokens.primary.withValues(alpha: 0.12)
            : tokens.paperMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: selected ? tokens.primary : tokens.line),
      ),
      alignment: Alignment.center,
      child: Icon(
        icon,
        size: 20,
        color: selected ? tokens.primary : tokens.inkSoft,
      ),
    );
  }
}

class _VoiceCardText extends StatelessWidget {
  const _VoiceCardText({
    required this.title,
    required this.sourceLabel,
    required this.summary,
  });

  final String title;
  final String sourceLabel;
  final String? summary;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.xs),
        Text(
          sourceLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        if (summary case final text? when text.trim().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
        ],
      ],
    );
  }
}

class _VoiceStatusPill extends StatelessWidget {
  const _VoiceStatusPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: tokens.green.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        label,
        style: AppType.caption.copyWith(color: tokens.greenText),
      ),
    );
  }
}

class _VoicePreviewButton extends StatelessWidget {
  const _VoicePreviewButton({
    required this.controlKey,
    required this.state,
    required this.onPressed,
    required this.compact,
  });

  final Key? controlKey;
  final VoicePreviewVisualState state;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final loading = state == VoicePreviewVisualState.loading;
    final succeeded = state == VoicePreviewVisualState.succeeded;
    final enabled = !loading && onPressed != null;
    final icon = loading
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            succeeded ? Icons.check_circle_outline : Icons.volume_up_outlined,
            size: 18,
            color: enabled
                ? (succeeded ? tokens.greenText : tokens.primaryText)
                : tokens.inkSoft,
          );
    final label = loading
        ? '试听中…'
        : succeeded
        ? '再次试听'
        : '试听';

    if (compact) {
      return IconButton(
        key: controlKey,
        onPressed: enabled ? onPressed : null,
        tooltip: label,
        icon: icon,
      );
    }
    return Tooltip(
      message: label,
      child: TextButton.icon(
        key: controlKey,
        onPressed: enabled ? onPressed : null,
        icon: icon,
        label: Text(label),
      ),
    );
  }
}
