import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../../core/ui/destructive_action.dart';

enum VoiceStatusTone { warning, error }

class VoiceStatusPanel extends StatelessWidget {
  const VoiceStatusPanel({
    super.key,
    required this.title,
    required this.message,
    required this.tone,
    this.actionLabel,
    this.onAction,
    this.actionKey,
  });

  final String title;
  final String message;
  final VoiceStatusTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = tone == VoiceStatusTone.error ? tokens.red : tokens.amber;
    final textColor = tone == VoiceStatusTone.error
        ? tokens.redText
        : tokens.amberText;
    return Semantics(
      liveRegion: true,
      container: true,
      child: AppCard(
        borderColor: color,
        spineColor: color,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              tone == VoiceStatusTone.error
                  ? Icons.error_outline
                  : Icons.info_outline,
              color: color,
              size: 20,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AppType.label.copyWith(color: textColor)),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    message,
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                  if (actionLabel != null && onAction != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    OutlinedButton(
                      key: actionKey,
                      onPressed: onAction,
                      child: Text(actionLabel!),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class VoiceEmptyState extends StatelessWidget {
  const VoiceEmptyState({
    super.key,
    required this.title,
    required this.message,
  });

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      muted: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.inbox_outlined, size: 22, color: tokens.inkSoft),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  message,
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<bool> showVoiceDeleteConfirmation(
  BuildContext context, {
  required String body,
  bool busy = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: const Text('删除声音？'),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('voice-delete-confirm'),
            style: destructiveFilledButtonStyle(context),
            onPressed: busy ? null : () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}
