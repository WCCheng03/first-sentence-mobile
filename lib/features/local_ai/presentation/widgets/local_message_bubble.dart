import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/local_ai_models.dart';

enum MessageAudioErrorAction { settings, retry }

class LocalMessageBubble extends StatelessWidget {
  const LocalMessageBubble({
    super.key,
    required this.message,
    this.onReplay,
    this.onTranslateToggle,
    this.translation,
    this.translationError,
    this.translating = false,
    this.audioError,
    this.audioErrorAction,
    this.onAudioErrorAction,
    this.audioErrorActionEnabled = true,
    this.audioErrorActionBusy = false,
  });

  final LocalMessage message;
  final VoidCallback? onReplay;
  final VoidCallback? onTranslateToggle;
  final String? translation;
  final String? translationError;

  /// True only while a translation request is in flight.
  final bool translating;

  /// Safe failure copy from the message's persisted TTS audio segment.
  final String? audioError;
  final MessageAudioErrorAction? audioErrorAction;
  final VoidCallback? onAudioErrorAction;
  final bool audioErrorActionEnabled;
  final bool audioErrorActionBusy;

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
            if (!isUser && audioError != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Container(
                  key: Key('chat-audio-error-${message.id}'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: tokens.red.withValues(alpha: 0.07),
                    border: Border.all(
                      color: tokens.red.withValues(alpha: 0.28),
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 18,
                            color: tokens.redText,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              audioError!,
                              style: AppType.caption.copyWith(
                                color: tokens.redText,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (audioErrorAction != null &&
                          onAudioErrorAction != null)
                        Padding(
                          padding: const EdgeInsets.only(
                            top: AppSpacing.xs,
                            left: 26,
                          ),
                          child: TextButton.icon(
                            key: Key(
                              audioErrorAction ==
                                      MessageAudioErrorAction.settings
                                  ? 'chat-audio-settings-${message.id}'
                                  : 'chat-audio-retry-${message.id}',
                            ),
                            onPressed:
                                audioErrorActionEnabled && !audioErrorActionBusy
                                ? onAudioErrorAction
                                : null,
                            icon: audioErrorActionBusy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    audioErrorAction ==
                                            MessageAudioErrorAction.settings
                                        ? Icons.settings_outlined
                                        : Icons.refresh,
                                    size: 18,
                                  ),
                            label: Text(
                              audioErrorActionBusy
                                  ? '重试中…'
                                  : audioErrorAction ==
                                        MessageAudioErrorAction.settings
                                  ? '去语音设置'
                                  : '重试音频',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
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
