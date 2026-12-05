import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/local_ai_models.dart';

/// Small pill marking a conversation as general or structured.
class ConversationTypeTag extends StatelessWidget {
  const ConversationTypeTag({
    super.key,
    required this.label,
    this.color,
    this.maxWidth = 180,
  });

  /// Builds the standard 结构化/普通聊天 pill from a chat mode.
  factory ConversationTypeTag.forMode(LocalChatMode mode) {
    return ConversationTypeTag(
      label: mode == LocalChatMode.general ? '普通聊天' : '结构化',
    );
  }

  final String label;
  final Color? color;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = color ?? scheme.primary;
    final foreground = context.tokens.semanticTextFor(tint);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: foreground, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
