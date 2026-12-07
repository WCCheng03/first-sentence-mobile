import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../application/sentence_practice_providers.dart';
import '../sentence_practice_history_screen.dart';
import '../sentence_practice_setup_screen.dart';

/// A standalone optional practice entry that never depends on the daily plan.
class SentencePracticeHomeCard extends ConsumerWidget {
  const SentencePracticeHomeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final inProgressCount =
        ref.watch(sentencePracticeInProgressCountProvider).valueOrNull ?? 0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        0,
      ),
      child: AppCard(
        key: const Key('sentence-practice-home-card'),
        spineColor: tokens.primary,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Expanded(
                  child: SectionHeader(eyebrow: '专项练习', title: 'AI 造句'),
                ),
                Icon(Icons.record_voice_over_outlined, color: tokens.primary),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '造句 · 中译 · 文字或语音作答',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            if (inProgressCount > 0) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                '$inProgressCount 个进行中',
                key: const Key('sentence-practice-in-progress-count'),
                style: AppType.caption.copyWith(
                  color: tokens.primaryText,
                  fontFeatures: AppType.numeric,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                OutlinedButton(
                  key: const Key('sentence-practice-start'),
                  onPressed: () =>
                      context.push<void>(SentencePracticeSetupScreen.route),
                  child: const Text('开始练习'),
                ),
                TextButton(
                  key: const Key('sentence-practice-history'),
                  onPressed: () =>
                      context.push<void>(SentencePracticeHistoryScreen.route),
                  child: const Text('练习记录'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
