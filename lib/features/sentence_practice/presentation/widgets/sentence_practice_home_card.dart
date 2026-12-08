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
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.6;
    final stackedActions = largeText;
    final progressLabel = inProgressCount > 0
        ? Text(
            '$inProgressCount 个进行中',
            key: const Key('sentence-practice-in-progress-count'),
            style: AppType.caption.copyWith(
              color: tokens.primaryText,
              fontFeatures: AppType.numeric,
            ),
          )
        : null;

    final historyButton = OutlinedButton(
      key: const Key('sentence-practice-history'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => context.push<void>(SentencePracticeHistoryScreen.route),
      child: const Text('查看记录'),
    );
    final startButton = FilledButton(
      key: const Key('sentence-practice-start'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => context.push<void>(SentencePracticeSetupScreen.route),
      child: const Text('开始训练'),
    );

    return AppCard(
      key: const Key('sentence-practice-home-card'),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (largeText)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'AI 造句',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                if (progressLabel != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  progressLabel,
                ],
              ],
            )
          else
            SectionHeader(title: 'AI 造句', trailing: progressLabel),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '造句 · 中译 · 文字或语音作答',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (stackedActions)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                historyButton,
                const SizedBox(height: AppSpacing.sm),
                startButton,
              ],
            )
          else
            Row(
              children: [
                historyButton,
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: startButton),
              ],
            ),
        ],
      ),
    );
  }
}
