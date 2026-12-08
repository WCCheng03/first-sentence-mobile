import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../application/local_learning_providers.dart';
import '../../domain/learning_progress_models.dart';
import 'learning_month_calendar.dart';

/// Home summary for the current month's learning activity.
class LearningActivityCard extends ConsumerWidget {
  const LearningActivityCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(learningClockProvider).nowUtc().toLocal();
    final month = DateTime(now.year, now.month);
    final activity = ref.watch(learningActivityProvider(month));

    return activity.when(
      skipLoadingOnReload: true,
      skipLoadingOnRefresh: true,
      loading: () => const AppCard(
        key: Key('learning-activity-card'),
        child: SizedBox(
          height: 120,
          child: Center(child: CircularProgressIndicator()),
        ),
      ),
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
              onPressed: () => ref.invalidate(learningActivityProvider(month)),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
      data: (data) {
        if (data == null) return const SizedBox.shrink();
        return _ActivityContent(data: data);
      },
    );
  }
}

class _ActivityContent extends StatelessWidget {
  const _ActivityContent({required this.data});

  final LearningActivityData data;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final days = {for (final day in data.days) day.localDate: day};
    return AppCard(
      key: const Key('learning-activity-card'),
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: '学习记录',
            trailing: Text(
              '${data.month.year} 年 ${data.month.month} 月',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          LearningMonthCalendar(
            month: data.month,
            days: days,
            activeDatesOnly: true,
            compact: true,
            onDateTap: (localDate) =>
                context.push('/learning/records?date=$localDate'),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: _SummaryMetric(
                  label: '学习',
                  value: '${data.activeDayCount} 天',
                ),
              ),
              Expanded(
                child: _SummaryMetric(
                  label: '新学',
                  value: '${data.newWordCount} 词',
                ),
              ),
              Expanded(
                child: _SummaryMetric(
                  label: '复习',
                  value: '${data.reviewEventCount} 次',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('learning-activity-view-all'),
              onPressed: () => context.push('/learning/records'),
              child: const Text('查看完整记录'),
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
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppType.label.copyWith(
        color: tokens.ink,
        fontFeatures: AppType.numeric,
      ),
    );
  }
}
