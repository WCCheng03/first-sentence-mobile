import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../local_learning/domain/learning_models.dart';

/// Source strip plus auto-review banner for the confirmation page.
///
/// Tapping the strip (or the app-bar “更多” action) opens
/// [PackMetadataSheet]; the edit callback lives in the confirm screen.
class GeneratedPackSummary extends StatelessWidget {
  const GeneratedPackSummary({
    super.key,
    required this.file,
    required this.reviewChangedCount,
    this.onEdit,
    this.onViewDiffs,
    this.skippedWordCount = 0,
    this.skippedChunkCount = 0,
    this.onViewSkipped,
    this.onRetrySkipped,
    this.retrySkippedDisabled = false,
  });

  final LearningContentFile file;
  final int reviewChangedCount;
  final VoidCallback? onEdit;

  /// Opens the review diff sheet; null hides the entry point.
  final VoidCallback? onViewDiffs;

  /// Number of words recorded as skipped by the generation task.
  final int skippedWordCount;

  /// Number of segments recorded as skipped by the generation task.
  final int skippedChunkCount;

  /// Opens the skipped-unit sheet; null hides the entry point.
  final VoidCallback? onViewSkipped;

  /// Starts backfill for skipped words; null hides the action.
  final VoidCallback? onRetrySkipped;

  /// Disables backfill while the task controller is busy.
  final bool retrySkippedDisabled;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final pack = file.packs.single;
    final words = pack.words;
    final questionCount = words.fold<int>(
      0,
      (sum, word) => sum + word.questions.length,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          key: const Key('edit-pack-metadata'),
          onTap: onEdit,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              color: tokens.paper,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: tokens.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        pack.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.headline.copyWith(color: tokens.ink),
                      ),
                    ),
                    Icon(Icons.expand_more, size: 18, color: tokens.inkSoft),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  pack.source?.fileName ?? '未记录来源文件',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: _Stat(count: words.length, label: '词'),
                    ),
                    Expanded(
                      child: _Stat(count: questionCount, label: '题'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        LayoutBuilder(
          builder: (context, constraints) {
            final textScale = MediaQuery.textScalerOf(context).scale(1);
            final stackActions = textScale >= 1.6 || constraints.maxWidth < 320;
            final summary = Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.auto_fix_high, size: 18, color: tokens.amber),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '自动校对修改了 $reviewChangedCount 个词',
                    style: AppType.label.copyWith(color: tokens.ink),
                  ),
                ),
              ],
            );
            final actions = Wrap(
              spacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (onViewDiffs != null)
                  TextButton(
                    key: const Key('open-review-diffs'),
                    onPressed: onViewDiffs,
                    child: const Text('查看校对差异'),
                  ),
                Text(
                  '$questionCount 道题',
                  style: AppType.label.copyWith(color: tokens.ink),
                ),
              ],
            );
            return Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: tokens.amber.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: tokens.amber.withValues(alpha: 0.4)),
              ),
              child: stackActions
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        summary,
                        const SizedBox(height: AppSpacing.xs),
                        actions,
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: summary),
                        Padding(
                          padding: const EdgeInsets.only(left: AppSpacing.sm),
                          child: actions,
                        ),
                      ],
                    ),
            );
          },
        ),
        if (skippedWordCount > 0 || skippedChunkCount > 0) ...[
          const SizedBox(height: AppSpacing.sm),
          LayoutBuilder(
            builder: (context, constraints) {
              final textScale = MediaQuery.textScalerOf(context).scale(1);
              final stackActions =
                  textScale >= 1.6 || constraints.maxWidth < 320;
              final summary = Row(
                children: [
                  Icon(
                    Icons.report_problem_outlined,
                    size: 18,
                    color: tokens.amber,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (skippedWordCount > 0)
                          Text(
                            '已跳过 $skippedWordCount 个词',
                            style: AppType.label.copyWith(color: tokens.ink),
                          ),
                        if (skippedChunkCount > 0)
                          Text(
                            '已跳过 $skippedChunkCount 段',
                            style: AppType.label.copyWith(color: tokens.ink),
                          ),
                      ],
                    ),
                  ),
                ],
              );
              final actions = Wrap(
                spacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (onViewSkipped != null)
                    TextButton(
                      key: const Key('view-skipped-units'),
                      onPressed: onViewSkipped,
                      child: const Text('查看跳过词'),
                    ),
                  if (onRetrySkipped != null)
                    TextButton(
                      key: const Key('retry-skipped-words'),
                      onPressed: retrySkippedDisabled ? null : onRetrySkipped,
                      child: Text(retrySkippedDisabled ? '正在补生成…' : '重新生成'),
                    ),
                ],
              );
              return Container(
                key: const Key('skipped-words-banner'),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: tokens.paperMuted,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: tokens.line),
                ),
                child: stackActions
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          summary,
                          const SizedBox(height: AppSpacing.xs),
                          actions,
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(child: summary),
                          Padding(
                            padding: const EdgeInsets.only(left: AppSpacing.sm),
                            child: actions,
                          ),
                        ],
                      ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.count, required this.label});

  final int count;
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$count', style: AppType.headline.copyWith(color: tokens.ink)),
        Text(label, style: AppType.caption.copyWith(color: tokens.inkSoft)),
      ],
    );
  }
}
