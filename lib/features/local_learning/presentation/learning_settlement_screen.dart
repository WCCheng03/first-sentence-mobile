import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/format.dart';
import '../../../core/ui/stat_tile.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_learning_providers.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_progress_models.dart';

/// A local completion summary. It has no AI, server, or preference dependency.
class LearningSettlementScreen extends ConsumerWidget {
  const LearningSettlementScreen({
    super.key,
    this.data,
    this.onHome,
    this.onStats,
  });

  final LearningSettlementData? data;
  final VoidCallback? onHome;
  final VoidCallback? onStats;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settled = data;
    if (settled != null) {
      return _SettlementScaffold(
        data: settled,
        onHome: onHome,
        onStats: onStats,
      );
    }

    final asyncData = ref.watch(learningSettlementProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('今日结算')),
      body: asyncData.when(
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        skipError: true,
        loading: () => const LoadingView(message: '正在整理今天的学习…'),
        error: (error, _) => ErrorView(
          message: learningErrorCopy(error),
          onRetry: () => ref.invalidate(learningSettlementProvider),
        ),
        data: (value) => value == null
            ? EmptyView(
                title: '还没有学习计划',
                message: '完成今日任务后，这里会显示本地结算。',
                actionLabel: '创建学习计划',
                onAction: () => context.push('/plan'),
              )
            : _SettlementBody(data: value, onHome: onHome, onStats: onStats),
      ),
    );
  }
}

class _SettlementScaffold extends StatelessWidget {
  const _SettlementScaffold({
    required this.data,
    required this.onHome,
    required this.onStats,
  });

  final LearningSettlementData data;
  final VoidCallback? onHome;
  final VoidCallback? onStats;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('今日结算')),
      body: _SettlementBody(data: data, onHome: onHome, onStats: onStats),
    );
  }
}

class _SettlementBody extends StatelessWidget {
  const _SettlementBody({
    required this.data,
    required this.onHome,
    required this.onStats,
  });

  final LearningSettlementData data;
  final VoidCallback? onHome;
  final VoidCallback? onStats;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final nextReviewAt = data.nextReviewAt;
    return ListView(
      padding: EdgeInsets.only(
        bottom: AppSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: AppCard(
            spineColor: tokens.green,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(eyebrow: '完成', title: '今天的学习结束'),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  '${data.completedCount} / ${data.totalCount} 个词',
                  style: AppType.display.copyWith(
                    color: tokens.ink,
                    fontFeatures: AppType.numeric,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  data.totalCount == 0
                      ? '今天还没有生成学习任务。'
                      : data.completedCount >= data.totalCount
                      ? '今日任务已全部完成。'
                      : '今日任务还没有全部完成。',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(eyebrow: '今日', title: '本地学习记录'),
                const SizedBox(height: AppSpacing.lg),
                StatTileGrid(
                  children: [
                    StatTile(label: '今日新学', value: '${data.newCount}'),
                    StatTile(
                      label: '今日复习',
                      value: '${data.reviewCount}',
                      accent: tokens.amber,
                    ),
                    StatTile(
                      label: '完成率',
                      value: '${(data.completion * 100).toStringAsFixed(0)}%',
                      accent: tokens.green,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                Divider(color: tokens.line),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  nextReviewAt == null
                      ? '下次复习：完成评分后会显示本地安排。'
                      : '下次复习：${formatDateTime(nextReviewAt)}'
                            '（${formatDue(nextReviewAt)}）',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: FilledButton(
            key: const Key('settlement-home'),
            onPressed: onHome ?? () => context.go('/home'),
            child: const Text('返回学习首页'),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: OutlinedButton(
            key: const Key('settlement-stats'),
            onPressed: onStats ?? () => context.push('/stats'),
            child: const Text('查看统计'),
          ),
        ),
      ],
    );
  }
}
