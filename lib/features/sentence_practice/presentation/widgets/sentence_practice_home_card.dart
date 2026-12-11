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
    final stackedActions = MediaQuery.textScalerOf(context).scale(1) >= 1.6;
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
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => context.push<void>(SentencePracticeHistoryScreen.route),
      child: const Text('查看记录'),
    );
    final startButton = FilledButton.tonal(
      key: const Key('sentence-practice-start'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.xs,
            children: [
              Semantics(
                header: true,
                child: const Text('AI 造句专项', style: AppType.headline),
              ),
              if (progressLabel != null) progressLabel,
            ],
          ),
          const SizedBox(height: AppSpacing.md),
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
