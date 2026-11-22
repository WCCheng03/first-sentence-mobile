import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/local_ai_models.dart';

String voiceSourceLabel(VoiceSourceKind source) {
  return switch (source) {
    VoiceSourceKind.presetCopy => '预置',
    VoiceSourceKind.design => '文字设计',
    VoiceSourceKind.clone => '克隆',
  };
}

String voiceStyleSummary(VoiceStyle style) {
  final parts = <String>[
    '${style.playbackRate}x',
    if (style.emotion.trim().isNotEmpty) style.emotion.trim(),
    if (style.pace != VoicePace.natural) style.pace.label,
    if (style.accent.trim().isNotEmpty) style.accent.trim(),
    if (style.role.trim().isNotEmpty) style.role.trim(),
    if (style.customInstruction.trim().isNotEmpty)
      style.customInstruction.trim(),
  ];
  return parts.join(' · ');
}

class VoiceSummaryCard extends StatelessWidget {
  const VoiceSummaryCard({
    super.key,
    required this.voice,
    this.onPreview,
    this.onEdit,
  });

  final VoiceSnapshot voice;
  final VoidCallback? onPreview;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前启用', style: AppType.eyebrow.copyWith(color: tokens.inkSoft)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            voice.profileName,
            style: AppType.headline.copyWith(color: tokens.ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            voiceSourceLabel(voice.sourceKind),
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: tokens.inkSoft.withValues(alpha: 0.16)),
          const SizedBox(height: AppSpacing.md),
          Text(
            'MiMo 发音配置',
            style: AppType.eyebrow.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          _VoiceConfigRow(label: '语速 / 节奏', value: voice.style.pace.label),
          _VoiceConfigRow(label: '情绪 / 语气', value: voice.style.emotion),
          _VoiceConfigRow(label: '口音 / 方言', value: voice.style.accent),
          _VoiceConfigRow(label: '角色 / 人设', value: voice.style.role),
          _VoiceConfigRow(label: '自定义指令', value: voice.style.customInstruction),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '播放倍率 ${voice.style.playbackRate}x，仅在本机生效，不会发送给 MiMo。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          if (onPreview != null || onEdit != null) ...[
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                if (onPreview != null)
                  OutlinedButton.icon(
                    onPressed: onPreview,
                    icon: const Icon(Icons.volume_up_outlined),
                    label: const Text('试听'),
                  ),
                if (onEdit != null)
                  TextButton.icon(
                    onPressed: onEdit,
                    icon: const Icon(Icons.tune),
                    label: const Text('调整配置'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _VoiceConfigRow extends StatelessWidget {
  const _VoiceConfigRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final shown = value.trim().isEmpty ? '未设置' : value.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
          Expanded(
            child: Text(
              shown,
              style: AppType.body.copyWith(
                color: shown == '未设置' ? tokens.inkSoft : tokens.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
