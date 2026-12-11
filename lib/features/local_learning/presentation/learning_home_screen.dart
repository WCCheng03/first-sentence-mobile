import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/pills.dart';
import '../../../core/ui/state_views.dart';
import '../../sentence_practice/application/sentence_practice_providers.dart';
import '../../sentence_practice/presentation/widgets/sentence_practice_home_card.dart';
import 'widgets/learning_activity_card.dart';
import 'widgets/learning_setup_card.dart';
import '../application/local_learning_providers.dart';
import '../domain/learning_errors.dart';
import '../domain/language_catalog.dart';

/// The local learning landing page. It never waits on auth or the network; the
/// provider only reads the selected local plan, its frozen day, and local stats.
class LearningHomeScreen extends ConsumerWidget {
  const LearningHomeScreen({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    _retry(ref);
    try {
      await ref.read(learningHomeReadyProvider.future);
    } on Object {
      // The provider's error state renders the retry action.
    }
  }

  void _retry(WidgetRef ref) {
    ref.invalidate(learningBootstrapProvider);
    ref.invalidate(learningPlanContextProvider);
    ref.invalidate(learningDayPreparationProvider);
    ref.invalidate(learningStudyDayProvider);
    ref.invalidate(learningOverviewProvider);
    ref.invalidate(learningHomeReadyProvider);
    ref.invalidate(sentencePracticeInProgressCountProvider);
    final clock = ref.read(learningClockProvider);
    final now = DateTime.parse(clock.localDate(clock.nowUtc()));
    ref.invalidate(
      learningActivitySnapshotProvider(DateTime(now.year, now.month)),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final home = ref.watch(learningHomeProvider);
    // The calendar needs room for seven 48 dp day targets on a compact phone.
    final compact = MediaQuery.sizeOf(context).width < 376;
    return RefreshIndicator(
      onRefresh: () => _refresh(ref),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: compact
            ? AppSpacing.pagePadding.copyWith(
                left: AppSpacing.md,
                right: AppSpacing.md,
              )
            : AppSpacing.pagePadding,
        children: [
          ...home.when(
            skipLoadingOnReload: true,
            skipLoadingOnRefresh: true,
            loading: () => const [
              SkeletonCard(height: 120),
              SizedBox(height: AppSpacing.sm),
              LoadingHint(),
              SizedBox(height: AppSpacing.sm),
              SkeletonCard(height: 160),
            ],
            error: (error, _) => [
              ErrorView(
                message: learningErrorCopy(error),
                onRetry: () => _retry(ref),
              ),
            ],
            data: (data) => data == null
                ? const [LearningSetupCard()]
                : [
                    _TodayCard(data: data),
                    const SizedBox(height: AppSpacing.lg),
                    _PlanOverviewCard(data: data),
                  ],
          ),
          const SizedBox(height: AppSpacing.lg),
          const SentencePracticeHomeCard(),
          if (home.valueOrNull != null) ...[
            const SizedBox(height: AppSpacing.lg),
            const LearningActivityCard(),
          ],
        ],
      ),
    );
  }
}

String _planTitle(LearningHomeData data) {
  final materials = data.materials;
  if (materials.length == 1) {
    return materials.single.title;
  }
  if (materials.length > 1) {
    final languageName = materials.first.languageName.isNotEmpty
        ? materials.first.languageName
        : (presetLanguageName(data.plan.languageCode) ??
              data.plan.languageCode.toUpperCase());
    return '$languageName · ${materials.length} 份资源素材';
  }
  return '当前计划需要重新选择资源素材';
}

class _PlanOverviewCard extends StatelessWidget {
  const _PlanOverviewCard({required this.data});

  final LearningHomeData data;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final percent = (data.overview.completion * 100).round();
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.6;
    return AppCard(
      key: const Key('learning-plan-overview-card'),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _planTitle(data),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => context.push('/plan'),
                child: const Text('调整计划'),
              ),
            ],
          ),
          Row(
            crossAxisAlignment: largeText
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Text(
                '$percent%',
                style: AppType.title.copyWith(
                  color: tokens.ink,
                  fontFeatures: AppType.numeric,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '学习进度 · ${data.overview.totalCount} 词',
                  maxLines: largeText ? null : 1,
                  overflow: largeText ? null : TextOverflow.ellipsis,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              value: data.overview.completion.clamp(0.0, 1.0).toDouble(),
              minHeight: 6,
              backgroundColor: tokens.line,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _CompactMetricRow(
            metrics: [
              _CompactMetric(
                label: '已学',
                value: '${data.overview.learnedCount}',
              ),
              _CompactMetric(
                label: '已掌握',
                value: '${data.overview.masteredCount}',
                accent: tokens.green,
              ),
              _CompactMetric(
                label: '学习日',
                value: '${data.overview.completedDayCount}',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TodayCard extends StatelessWidget {
  const _TodayCard({required this.data});

  final LearningHomeData data;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final newCount = data.today.newItems.length;
    final reviewCount = data.today.reviewItems.length;
    final total = data.today.items.length;
    final taskLabel = data.isComplete
        ? '今日任务已完成'
        : data.completedCount == 0
        ? '开始今日任务'
        : '继续今日任务 ${data.completedCount}/$total';

    return AppCard(
      key: const Key('today-task-card'),
      padding: const EdgeInsets.all(AppSpacing.pageGutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '今日学习',
                  style: AppType.title.copyWith(color: tokens.ink),
                ),
              ),
              Pill(
                label: data.isComplete
                    ? '已完成'
                    : data.completedCount > 0
                    ? '进行中'
                    : '待开始',
                color: data.isComplete
                    ? tokens.green
                    : data.completedCount > 0
                    ? tokens.amber
                    : tokens.inkSoft,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _CompactMetricRow(
            metrics: [
              _CompactMetric(label: '新词', value: '$newCount'),
              _CompactMetric(
                label: '待复习',
                value: '$reviewCount',
                accent: tokens.amber,
              ),
              _CompactMetric(
                label: '已完成',
                value: '${data.completedCount}/$total',
                accent: tokens.green,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              key: const Key('today-task-progress'),
              value: total == 0 ? 0 : data.completedCount / total,
              minHeight: 6,
              backgroundColor: tokens.line,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: data.isComplete || data.materials.isEmpty
                  ? null
                  : () => context.push('/session'),
              child: Text(taskLabel, textAlign: TextAlign.center),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactMetric {
  const _CompactMetric({required this.label, required this.value, this.accent});

  final String label;
  final String value;
  final Color? accent;
}

class _CompactMetricRow extends StatelessWidget {
  const _CompactMetricRow({required this.metrics});

  final List<_CompactMetric> metrics;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final columns = textScale >= 1.6 ? 2 : metrics.length;
    final allowWrap = columns < metrics.length;

    Widget metricAt(int index) {
      final metric = metrics[index];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            metric.value,
            maxLines: allowWrap ? null : 1,
            overflow: allowWrap ? null : TextOverflow.ellipsis,
            style: (allowWrap ? AppType.label : AppType.headline).copyWith(
              color: tokens.semanticTextFor(metric.accent ?? tokens.ink),
              fontFeatures: AppType.numeric,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            metric.label,
            maxLines: allowWrap ? null : 1,
            overflow: allowWrap ? null : TextOverflow.ellipsis,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
      );
    }

    return Column(
      children: [
        for (
          var rowStart = 0;
          rowStart < metrics.length;
          rowStart += columns
        ) ...[
          if (rowStart > 0) const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var column = 0; column < columns; column++) ...[
                if (column > 0) const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: rowStart + column < metrics.length
                      ? metricAt(rowStart + column)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}
