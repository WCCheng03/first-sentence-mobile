import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/local_ai_models.dart';

class LocalMessageBubble extends StatelessWidget {
  const LocalMessageBubble({
    super.key,
    required this.message,
    this.onReplay,
    this.onTranslateToggle,
    this.translation,
    this.translationError,
    this.translating = false,
  });

  final LocalMessage message;
  final VoidCallback? onReplay;
  final VoidCallback? onTranslateToggle;
  final String? translation;
  final String? translationError;

  /// True only while a translation request is in flight.
  final bool translating;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final isUser = message.role == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 720),
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: isUser ? tokens.primary.withValues(alpha: 0.12) : tokens.paper,
          border: Border.all(color: tokens.line),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Column(
          crossAxisAlignment: isUser
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Text(message.text, style: AppType.body.copyWith(color: tokens.ink)),
            if (!isUser && message.status != LocalMessageStatus.complete)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      message.status == LocalMessageStatus.interrupted
                          ? '已中断'
                          : message.status == LocalMessageStatus.failed
                          ? '生成失败'
                          : '生成中…',
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                    if (onReplay != null) ...[
                      const SizedBox(width: AppSpacing.sm),
                      IconButton(
                        tooltip: '重新播放',
                        onPressed: onReplay,
                        icon: const Icon(Icons.volume_up_outlined, size: 20),
                      ),
                    ],
                  ],
                ),
              )
            else if (!isUser &&
                (onReplay != null ||
                    onTranslateToggle != null ||
                    translation != null ||
                    translationError != null))
              Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onReplay != null)
                      IconButton(
                        tooltip: '重新播放',
                        onPressed: onReplay,
                        icon: const Icon(Icons.volume_up_outlined, size: 20),
                      ),
                    if (onTranslateToggle != null)
                      IconButton(
                        tooltip: translation == null && translationError == null
                            ? '翻译成中文'
                            : '收起翻译',
                        onPressed: onTranslateToggle,
                        icon: translating
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.translate, size: 20),
                      ),
                  ],
                ),
              ),
            if (translation != null || translationError != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: tokens.primary.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    translationError ?? translation!,
                    style: AppType.caption.copyWith(
                      color: translationError != null
                          ? tokens.redText
                          : tokens.inkSoft,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
