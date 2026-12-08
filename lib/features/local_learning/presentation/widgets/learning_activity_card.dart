import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../../core/ui/state_views.dart';
import '../../application/local_learning_providers.dart';
import '../../domain/learning_progress_models.dart';
import 'learning_month_calendar.dart';

/// Home summary for the current month's learning activity.
class LearningActivityCard extends ConsumerWidget {
  const LearningActivityCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clock = ref.watch(learningClockProvider);
    final now = DateTime.parse(clock.localDate(clock.nowUtc()));
    final month = DateTime(now.year, now.month);
    final activity = ref.watch(learningActivitySnapshotProvider(month));

    return activity.when(
      skipLoadingOnReload: true,
      skipLoadingOnRefresh: true,
      loading: () =>
          const SkeletonCard(key: Key('learning-activity-card'), height: 180),
      error: (error, _) => AppCard(
        key: const Key('learning-activity-card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(title: '学习记录'),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '学习记录暂时无法读取',
              style: AppType.body.copyWith(color: context.tokens.inkSoft),
            ),
            TextButton(
              onPressed: () =>
                  ref.invalidate(learningActivitySnapshotProvider(month)),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
      data: (data) {
        if (data == null) return const SizedBox.shrink();
        return _ActivityContent(data: data, today: now);
      },
    );
  }
}

class _ActivityContent extends StatelessWidget {
  const _ActivityContent({required this.data, required this.today});

  final LearningActivityData data;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.6;
    final days = {for (final day in data.days) day.localDate: day};
    return AppCard(
      key: const Key('learning-activity-card'),
      padding: EdgeInsets.zero,
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
              0,
            ),
            child: largeText
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '学习记录',
                        style: AppType.headline.copyWith(color: tokens.ink),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '${data.month.year} 年 ${data.month.month} 月',
                        style: AppType.caption.copyWith(color: tokens.inkSoft),
                      ),
                    ],
                  )
                : SectionHeader(
                    title: '学习记录',
                    trailing: Text(
                      '${data.month.year} 年 ${data.month.month} 月',
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                  ),
          ),
          const SizedBox(height: AppSpacing.sm),
          LearningMonthCalendar(
            month: data.month,
            days: days,
            todayDate: today,
            activeDatesOnly: true,
            compact: true,
            onDateTap: (localDate) =>
                context.push('/learning/records?date=$localDate'),
          ),
          const SizedBox(height: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.sm,
              children: [
                _SummaryMetric(label: '学习', value: '${data.activeDayCount} 天'),
                _SummaryMetric(label: '新学', value: '${data.newWordCount} 词'),
                _SummaryMetric(
                  label: '复习',
                  value: '${data.reviewEventCount} 次',
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('learning-activity-view-all'),
                onPressed: () => context.push('/learning/records'),
                child: const Text('查看完整记录'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryMetric extends StatelessWidget {
  const _SummaryMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Text(
      '$label $value',
      style: AppType.label.copyWith(
        color: tokens.ink,
        fontFeatures: AppType.numeric,
      ),
    );
  }
}
