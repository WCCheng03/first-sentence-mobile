import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/io/device_file_gateway.dart';
import '../../../../core/io/device_file_gateway_provider.dart';
import '../../../../core/io/transfer_file_limits.dart';
import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../application/voice_profile_editor_controller.dart';
import '../../data/mimo_tts_client.dart';
import '../../domain/local_ai_models.dart';
import '../../domain/voice_preset_catalog.dart';

const List<double> _playbackRateChoices = [0.5, 0.75, 1.0, 1.25, 1.5];

/// Audio source and performance controls for one independent MiMo voice.
class VoiceProfileAudioSection extends ConsumerStatefulWidget {
  const VoiceProfileAudioSection({
    super.key,
    required this.draft,
    required this.previewing,
    required this.previewSucceeded,
    required this.previewError,
    required this.onSourceChanged,
    required this.onDesignPromptChanged,
    required this.onPresetVoiceIdChanged,
    required this.onStyleChanged,
    required this.onCloneSample,
    required this.onClearClone,
    required this.onPreview,
    this.showSettingsAction = false,
    this.onOpenSettings,
  });

  final VoiceProfileDraft draft;
  final bool previewing;
  final bool previewSucceeded;
  final String? previewError;
  final ValueChanged<VoiceSourceKind> onSourceChanged;
  final ValueChanged<String> onDesignPromptChanged;
  final ValueChanged<String> onPresetVoiceIdChanged;
  final ValueChanged<VoiceStyle> onStyleChanged;
  final void Function({
    required Uint8List bytes,
    required String mimeType,
    required String fileName,
  })
  onCloneSample;
  final VoidCallback onClearClone;
  final VoidCallback onPreview;
  final bool showSettingsAction;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<VoiceProfileAudioSection> createState() =>
      _VoiceProfileAudioSectionState();
}

class _VoiceProfileAudioSectionState
    extends ConsumerState<VoiceProfileAudioSection> {
  String? _clonePickError;

  Future<void> _pickCloneSample() async {
    final PickedDeviceFile? picked;
    try {
      picked = await ref.read(deviceFileGatewayProvider).pickAudioFile();
    } on TransferFileTooLargeException {
      if (mounted) {
        setState(() => _clonePickError = '克隆音频过大，请换一个更小的样本');
      }
      return;
    } on Object {
      if (mounted) {
        setState(() => _clonePickError = '无法读取音频文件，请重试');
      }
      return;
    }
    if (!mounted || picked == null) {
      return;
    }
    final extension = picked.fileName.split('.').last.toLowerCase();
    final mimeType = switch (extension) {
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      _ => null,
    };
    if (mimeType == null) {
      setState(() => _clonePickError = '仅支持 mp3 或 wav 音频');
      return;
    }
    if (base64Encode(picked.bytes).length >
        MimoTtsRequestBuilder.maxCloneBase64Length) {
      setState(() => _clonePickError = '克隆音频过大，请换一个更小的样本');
      return;
    }
    setState(() => _clonePickError = null);
    widget.onCloneSample(
      bytes: picked.bytes,
      mimeType: mimeType,
      fileName: picked.fileName,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final draft = widget.draft;
    final playbackRates = <double>{
      ..._playbackRateChoices,
      draft.style.playbackRate,
    }.toList()..sort();

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('声音来源与表演', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.md),
          SegmentedButton<VoiceSourceKind>(
            key: const Key('voice-source-kind'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: VoiceSourceKind.presetCopy,
                label: Text('预设音色'),
              ),
              ButtonSegment(value: VoiceSourceKind.design, label: Text('文字设计')),
              ButtonSegment(value: VoiceSourceKind.clone, label: Text('声音克隆')),
            ],
            selected: {draft.sourceKind},
            onSelectionChanged: (selection) {
              if (selection.isNotEmpty) {
                widget.onSourceChanged(selection.first);
              }
            },
          ),
          const SizedBox(height: AppSpacing.md),
          switch (draft.sourceKind) {
            VoiceSourceKind.presetCopy => DropdownButtonFormField<String>(
              key: const Key('voice-preset'),
              initialValue: draft.presetVoiceId ?? defaultSystemVoiceId,
              decoration: const InputDecoration(labelText: '系统预设'),
              items: [
                for (final preset in systemVoicePresets)
                  DropdownMenuItem(
                    value: preset.providerVoiceId,
                    child: Text('${preset.name} · ${preset.gender}'),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  widget.onPresetVoiceIdChanged(value);
                }
              },
            ),
            VoiceSourceKind.design => TextFormField(
              key: const Key('voice-design-prompt'),
              initialValue: draft.designPrompt,
              maxLength: 300,
              minLines: 3,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: '音色描述',
                alignLabelWithHint: true,
                hintText: '例如：二十岁出头，音色自然松弛，像刚下课的年轻人。',
              ),
              onChanged: widget.onDesignPromptChanged,
            ),
            VoiceSourceKind.clone => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.audio_file_outlined),
                  title: Text(
                    draft.cloneFileName ??
                        (draft.sampleAssetId != null
                            ? '已保存的克隆样本'
                            : '选择 mp3 或 wav 克隆音频'),
                  ),
                  subtitle: const Text('仅使用你有权使用的声音样本'),
                  trailing: TextButton(
                    key: const Key('voice-clone-pick'),
                    onPressed: widget.previewing ? null : _pickCloneSample,
                    child: const Text('选择文件'),
                  ),
                ),
                if (draft.cloneFileName != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: const Key('voice-clone-clear'),
                      onPressed: widget.onClearClone,
                      child: const Text('移除'),
                    ),
                  ),
              ],
            ),
          },
          if (draft.sourceKind == VoiceSourceKind.clone &&
              _clonePickError != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(
                _clonePickError!,
                style: TextStyle(color: tokens.redText),
              ),
            ),
          const SizedBox(height: AppSpacing.lg),
          Text('本地播放', style: AppType.eyebrow.copyWith(color: tokens.inkSoft)),
          const SizedBox(height: AppSpacing.xs),
          DropdownButtonFormField<double>(
            key: const Key('voice-playback-rate'),
            initialValue: draft.style.playbackRate,
            decoration: const InputDecoration(labelText: '播放倍率'),
            items: [
              for (final rate in playbackRates)
                DropdownMenuItem(value: rate, child: Text('$rate x')),
            ],
            onChanged: (rate) {
              if (rate != null) {
                widget.onStyleChanged(draft.style.copyWith(playbackRate: rate));
              }
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          DropdownButtonFormField<VoicePace>(
            key: const Key('voice-pace'),
            initialValue: draft.style.pace,
            decoration: const InputDecoration(labelText: '语速 / 节奏'),
            items: [
              for (final pace in VoicePace.values)
                DropdownMenuItem(value: pace, child: Text(pace.label)),
            ],
            onChanged: (pace) {
              if (pace != null) {
                widget.onStyleChanged(draft.style.copyWith(pace: pace));
              }
            },
          ),
          const SizedBox(height: AppSpacing.lg),
          Text('音频表演', style: AppType.eyebrow.copyWith(color: tokens.inkSoft)),
          const SizedBox(height: AppSpacing.xs),
          TextFormField(
            key: const Key('voice-emotion'),
            initialValue: draft.style.emotion,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: '情绪',
              hintText: '例如：克制、轻松、温和',
            ),
            onChanged: (value) {
              widget.onStyleChanged(draft.style.copyWith(emotion: value));
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          TextFormField(
            key: const Key('voice-accent'),
            initialValue: draft.style.accent,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: '口音',
              hintText: '例如：普通话、轻微北方口音',
            ),
            onChanged: (value) {
              widget.onStyleChanged(draft.style.copyWith(accent: value));
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          TextFormField(
            key: const Key('voice-role'),
            initialValue: draft.style.role,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: '声音角色',
              hintText: '例如：纪录片旁白、年轻店员',
            ),
            onChanged: (value) {
              widget.onStyleChanged(draft.style.copyWith(role: value));
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          TextFormField(
            key: const Key('voice-performance-instruction'),
            initialValue: draft.style.customInstruction,
            minLines: 2,
            maxLines: 4,
            maxLength: 300,
            decoration: const InputDecoration(
              labelText: '表演指令',
              alignLabelWithHint: true,
              hintText: '补充停顿、重音或整体表演要求。',
            ),
            onChanged: (value) {
              widget.onStyleChanged(
                draft.style.copyWith(customInstruction: value),
              );
            },
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            draft.style.instruction,
            key: const Key('voice-audio-direction-preview'),
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            '试听文本：${VoiceProfileEditorController.previewSampleText}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton.icon(
            key: const Key('voice-preview'),
            onPressed: widget.previewing ? null : widget.onPreview,
            icon: widget.previewing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.volume_up_outlined),
            label: Text(widget.previewing ? '生成中…' : '生成试听'),
          ),
          if (widget.previewSucceeded)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(
                '试听已生成',
                style: AppType.caption.copyWith(color: tokens.greenText),
              ),
            ),
          if (widget.previewError != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(
                widget.previewError!,
                style: AppType.caption.copyWith(color: tokens.redText),
              ),
            ),
          if (widget.showSettingsAction && widget.onOpenSettings != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('voice-preview-open-settings'),
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: const Text('前往设置'),
              ),
            ),
        ],
      ),
    );
  }
}
