import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../local_ai/application/voice_input_controller.dart';
import '../../domain/sentence_practice_models.dart';

/// Text-first answer editor with a voice capture that always lands back in the
/// same editable field.
class SentencePracticeComposer extends StatelessWidget {
  const SentencePracticeComposer({
    super.key,
    required this.textController,
    required this.mode,
    required this.editable,
    required this.voiceState,
    required this.showBestEffortNotice,
    required this.onChanged,
    required this.onModeChanged,
    required this.onStartRecording,
    required this.onFinishRecording,
    required this.onCancelRecording,
    this.onOpenSettings,
    this.onRetryUpload,
  });

  final TextEditingController textController;
  final SentencePracticeInputMode mode;
  final bool editable;
  final VoiceInputState voiceState;
  final bool showBestEffortNotice;
  final ValueChanged<String> onChanged;
  final ValueChanged<SentencePracticeInputMode> onModeChanged;
  final VoidCallback onStartRecording;
  final VoidCallback onFinishRecording;
  final VoidCallback onCancelRecording;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onRetryUpload;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final recording = voiceState.status == VoiceInputStatus.recording;
    final transcribing = voiceState.busy;
    final voiceModeLocked = recording || transcribing;
    final canUseRecording = editable && !transcribing;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              ChoiceChip(
                key: const Key('sentence-practice-text-mode'),
                label: const Text('文字'),
                selected: mode == SentencePracticeInputMode.text,
                onSelected: editable && !voiceModeLocked
                    ? (_) => onModeChanged(SentencePracticeInputMode.text)
                    : null,
              ),
              ChoiceChip(
                key: const Key('sentence-practice-voice-mode'),
                label: const Text('语音'),
                selected: mode == SentencePracticeInputMode.voice,
                onSelected: editable
                    ? (_) => onModeChanged(SentencePracticeInputMode.voice)
                    : null,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            key: const Key('sentence-practice-answer'),
            controller: textController,
            enabled: editable,
            minLines: 3,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            onChanged: editable ? onChanged : null,
            decoration: const InputDecoration(
              hintText: '先写下来，随后可以继续修改…',
              alignLabelWithHint: true,
            ),
          ),
          if (showBestEffortNotice) ...[
            const SizedBox(height: AppSpacing.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 18, color: tokens.amber),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '该语言的语音识别准确率可能有限，转写后请检查并修改。',
                    style: AppType.caption.copyWith(color: tokens.inkSoft),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          if (mode == SentencePracticeInputMode.voice) ...[
            if (voiceState.recipientProvider != null)
              Text(
                '${recording ? '录音将发送给' : '语音接收方'}：'
                '${voiceState.recipientProvider} · '
                '${voiceState.recipientAddress ?? ''}',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('sentence-practice-record-voice'),
                    onPressed: transcribing
                        ? null
                        : recording
                        ? onFinishRecording
                        : canUseRecording
                        ? onStartRecording
                        : null,
                    icon: Icon(
                      recording ? Icons.stop_circle_outlined : Icons.mic_none,
                    ),
                    label: Text(
                      transcribing
                          ? '正在识别…'
                          : recording
                          ? '完成并转写'
                          : '开始录音',
                    ),
                  ),
                ),
                if (recording || transcribing) ...[
                  const SizedBox(width: AppSpacing.sm),
                  TextButton(
                    key: const Key('sentence-practice-voice-cancel'),
                    onPressed: onCancelRecording,
                    child: const Text('取消'),
                  ),
                ],
              ],
            ),
            if (voiceState.errorMessage != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                voiceState.errorMessage!,
                style: AppType.caption.copyWith(color: tokens.redText),
              ),
              if (voiceState.failureAction ==
                      VoiceInputFailureAction.retryUpload &&
                  onRetryUpload != null)
                TextButton(
                  key: const Key('sentence-practice-voice-retry'),
                  onPressed: onRetryUpload,
                  child: const Text('重试上传'),
                ),
              if (voiceState.failureAction ==
                      VoiceInputFailureAction.openSettings &&
                  onOpenSettings != null)
                TextButton(
                  key: const Key('sentence-practice-voice-settings'),
                  onPressed: onOpenSettings,
                  child: const Text('打开语音识别设置'),
                ),
            ],
          ],
        ],
      ),
    );
  }
}
