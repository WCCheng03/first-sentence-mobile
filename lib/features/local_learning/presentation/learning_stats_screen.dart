import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/pills.dart';
import '../../../core/ui/stat_tile.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_learning_providers.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_progress_models.dart';

enum LearningStatsFilter {
  all('全部'),
  learned('已学'),
  mastered('已掌握'),
  due('待复习');

  const LearningStatsFilter(this.label);

  final String label;
}

/// Local plan overview plus a filterable word-progress list.
class LearningStatsScreen extends ConsumerStatefulWidget {
  const LearningStatsScreen({super.key, this.data, this.onWordTap});

  /// Optional preloaded data for embedding and widget tests.
  final LearningStatsData? data;

  /// Optional navigation hook. By default a row opens the local word detail.
  final VoidCallback? onWordTap;

  @override
  ConsumerState<LearningStatsScreen> createState() =>
      _LearningStatsScreenState();
}

class _LearningStatsScreenState extends ConsumerState<LearningStatsScreen> {
  LearningStatsFilter _filter = LearningStatsFilter.all;

  @override
  Widget build(BuildContext context) {
    final supplied = widget.data;
    if (supplied != null) {
      return _StatsScaffold(
        data: supplied,
        filter: _filter,
        onFilter: (value) => setState(() => _filter = value),
        onWordTap: widget.onWordTap,
      );
    }

    final stats = ref.watch(learningStatsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('学习统计')),
      body: stats.when(
        // Reactive refreshes keep the previous content visible.
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        skipError: true,
        loading: () => const LoadingView(message: '正在读取本地统计…'),
        error: (error, _) => ErrorView(
          message: learningErrorCopy(error),
          onRetry: () => ref.invalidate(learningStatsProvider),
        ),
        data: (data) => data == null
            ? EmptyView(
                title: '还没有学习计划',
                message: '创建本地学习计划后，这里会显示学习进度。',
                actionLabel: '创建学习计划',
                onAction: () => context.push('/plan'),
              )
            : _StatsBody(
                data: data,
                filter: _filter,
                onFilter: (value) => setState(() => _filter = value),
                onWordTap: widget.onWordTap,
              ),
      ),
    );
  }
}

class _StatsScaffold extends StatelessWidget {
  const _StatsScaffold({
    required this.data,
    required this.filter,
    required this.onFilter,
    required this.onWordTap,
  });

  final LearningStatsData data;
  final LearningStatsFilter filter;
  final ValueChanged<LearningStatsFilter> onFilter;
  final VoidCallback? onWordTap;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('学习统计')),
      body: _StatsBody(
        data: data,
        filter: filter,
        onFilter: onFilter,
        onWordTap: onWordTap,
      ),
    );
  }
}

class _StatsBody extends StatelessWidget {
  const _StatsBody({
    required this.data,
    required this.filter,
    required this.onFilter,
    required this.onWordTap,
  });

  final LearningStatsData data;
  final LearningStatsFilter filter;
  final ValueChanged<LearningStatsFilter> onFilter;
  final VoidCallback? onWordTap;

  bool _matches(LearningWordProgressData word, DateTime now) {
    final status = word.statusAt(now);
    return switch (filter) {
      LearningStatsFilter.all => true,
      LearningStatsFilter.learned =>
        status != LearningWordProgressStatus.newWord,
      LearningStatsFilter.mastered =>
        status == LearningWordProgressStatus.mastered,
      LearningStatsFilter.due => status == LearningWordProgressStatus.due,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final now = data.now ?? DateTime.now();
    final visibleWords = data.words
        .where((word) => _matches(word, now))
        .toList(growable: false);
    return ListView.builder(
      padding: EdgeInsets.only(
        bottom: AppSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
      ),
      itemCount: visibleWords.isEmpty ? 3 : visibleWords.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            child: AppCard(
              spineColor: tokens.primary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(eyebrow: '进度概览', title: '当前计划'),
                  const SizedBox(height: AppSpacing.lg),
                  CompletionBar(
                    percent: data.overview.completion * 100,
                    learned: data.overview.learnedCount,
                    mastered: data.overview.masteredCount,
                    total: data.overview.totalCount,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  StatTileGrid(
                    children: [
                      StatTile(
                        label: '总量',
                        value: '${data.overview.totalCount}',
                      ),
                      StatTile(
                        label: '已学',
                        value: '${data.overview.learnedCount}',
                        accent: tokens.primary,
                      ),
                      StatTile(
                        label: '已掌握',
                        value: '${data.overview.masteredCount}',
                        accent: tokens.green,
                      ),
                      StatTile(
                        label: '待复习',
                        value: '${data.overview.dueCount}',
                        accent: tokens.amber,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '已完成 ${data.overview.completedDayCount} 个学习日',
                    style: AppType.caption.copyWith(color: tokens.inkSoft),
                  ),
                ],
              ),
            ),
          );
        }
        if (index == 1) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                for (final filter in LearningStatsFilter.values)
                  ChoiceChip(
                    label: Text(filter.label),
                    selected: filter == this.filter,
                    onSelected: (_) => onFilter(filter),
                  ),
              ],
            ),
          );
        }
        if (visibleWords.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(AppSpacing.xl),
            child: EmptyView(
              title: '没有符合条件的单词',
              message: '切换筛选条件，或先完成今天的学习任务。',
            ),
          );
        }
        final word = visibleWords[index - 2];
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: _WordRow(
            word: word,
            status: word.statusAt(now),
            onTap:
                onWordTap ??
                () => context.push(
                  '/word?planId=${Uri.encodeQueryComponent(data.plan.id)}'
                  '&wordId=${Uri.encodeQueryComponent(word.word.key)}',
                ),
          ),
        );
      },
    );
  }
}

class _WordRow extends StatelessWidget {
  const _WordRow({
    required this.word,
    required this.status,
    required this.onTap,
  });

  final LearningWordProgressData word;
  final LearningWordProgressStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final card = word.card;
    final color = switch (status) {
      LearningWordProgressStatus.newWord => tokens.inkSoft,
      LearningWordProgressStatus.learned => tokens.primary,
      LearningWordProgressStatus.mastered => tokens.green,
      LearningWordProgressStatus.due => tokens.amber,
    };
    return AppCard(
      key: Key('word-progress-${word.word.key}'),
      spineColor: color,
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  word.word.headword,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                if (word.word.definitions.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    word.word.definitions.join('；'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppType.caption.copyWith(color: tokens.inkSoft),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    Pill(label: status.label, color: color, dense: true),
                    if (card != null)
                      Pill(
                        label: '复习 ${card.reps} 次',
                        color: tokens.inkSoft,
                        dense: true,
                      ),
                  ],
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right, color: tokens.inkSoft),
        ],
      ),
    );
  }
}
