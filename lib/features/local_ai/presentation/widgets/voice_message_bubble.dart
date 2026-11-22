import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/local_ai_models.dart';

/// User voice bubble: transcript, recording length and a play/stop control
/// for the original recording. Assistant replies never render this widget,
/// and user recordings are never re-voiced through TTS.
class VoiceMessageBubble extends StatelessWidget {
  const VoiceMessageBubble({
    super.key,
    required this.message,
    required this.playing,
    this.paused = false,
    this.fileMissing = false,
    this.playbackFailed = false,
    this.onToggle,
  });

  final LocalMessage message;
  final bool playing;
  final bool paused;

  /// The recording row exists but its file is gone from disk.
  final bool fileMissing;

  /// The recording file exists but playback failed (e.g. corrupted bytes).
  /// Tracked per message: only this bubble shows the play-error affordance.
  final bool playbackFailed;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final durationSeconds = message.voiceDurationMs == null
        ? null
        : (message.voiceDurationMs! / 1000).round();
    final playingThis = playing && !paused;
    final unplayable = fileMissing || playbackFailed;
    return Align(
      alignment: Alignment.centerRight,
      child: KeyedSubtree(
        key: ValueKey('voice-message-${message.id}'),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 720),
          margin: const EdgeInsets.only(bottom: AppSpacing.sm),
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: tokens.primary.withValues(alpha: 0.12),
            border: Border.all(color: unplayable ? tokens.red : tokens.line),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: playingThis
                    ? '停止播放'
                    : playing
                    ? '继续播放'
                    : '播放录音',
                onPressed: unplayable ? null : onToggle,
                icon: Icon(
                  playingThis
                      ? Icons.stop_circle_outlined
                      : Icons.play_arrow_rounded,
                  size: 26,
                  color: unplayable ? tokens.red : tokens.primary,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      message.text,
                      style: AppType.body.copyWith(color: tokens.ink),
                    ),
                    if (durationSeconds != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.mic_none_outlined,
                            size: 14,
                            color: tokens.inkSoft,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Text(
                            '$durationSeconds 秒',
                            style: AppType.caption.copyWith(
                              color: tokens.inkSoft,
                            ),
                          ),
                        ],
                      ),
                    if (unplayable)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 14,
                            color: tokens.red,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Text(
                            fileMissing ? '录音文件丢失' : '录音无法播放',
                            style: AppType.caption.copyWith(
                              color: tokens.redText,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
