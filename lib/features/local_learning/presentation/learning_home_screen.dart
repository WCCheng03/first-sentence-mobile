import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/pills.dart';
import '../../../core/ui/stat_tile.dart';
import '../../../core/ui/state_views.dart';
import '../../sentence_practice/application/sentence_practice_providers.dart';
import '../../sentence_practice/presentation/widgets/sentence_practice_home_card.dart';
import 'widgets/learning_setup_card.dart';
import '../application/local_learning_providers.dart';
import '../data/learning_stats_repository.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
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
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final home = ref.watch(learningHomeProvider);
    return RefreshIndicator(
      onRefresh: () => _refresh(ref),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          ...home.when(
            skipLoadingOnReload: true,
            skipLoadingOnRefresh: true,
            loading: () => const [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.md,
                ),
                child: SkeletonCard(height: 144),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: LoadingHint(),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: SkeletonCard(height: 210),
              ),
            ],
            error: (error, _) => [
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: ErrorView(
                  message: learningErrorCopy(error),
                  onRetry: () => _retry(ref),
                ),
              ),
            ],
            data: (data) => data == null
                ? const [_NoPlanHome()]
                : [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        AppSpacing.lg,
                        AppSpacing.lg,
                        AppSpacing.md,
                      ),
                      child: _CurrentPlanCard(data: data),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        0,
                        AppSpacing.lg,
                        AppSpacing.md,
                      ),
                      child: _TodayCard(data: data),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                      ),
                      child: _ProgressCard(overview: data.overview),
                    ),
                  ],
          ),
          const SentencePracticeHomeCard(),
        ],
      ),
    );
  }
}

class _NoPlanHome extends StatelessWidget {
  const _NoPlanHome();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        0,
      ),
      child: LearningSetupCard(),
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

class _CurrentPlanCard extends StatelessWidget {
  const _CurrentPlanCard({required this.data});

  final LearningHomeData data;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SectionHeader(
                  eyebrow: '每日 ${data.plan.dailyNewCount} 个新词',
                  title: _planTitle(data),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Pill(label: '当前计划', color: tokens.primary, filled: true),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final material
                  in data.materials.length > 1
                      ? data.materials
                      : const <ResourceMaterialSummary>[])
                Text(
                  material.title,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              Text(
                '${data.overview.totalCount} 个词',
                style: AppType.caption.copyWith(
                  color: tokens.inkSoft,
                  fontFeatures: AppType.numeric,
                ),
              ),
              TextButton(
                onPressed: () => context.push('/plan'),
                child: const Text('调整计划'),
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
      spineColor: data.isComplete ? tokens.green : tokens.amber,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: SectionHeader(eyebrow: '今日任务', title: '今日学习'),
              ),
              Pill(
                label: data.isComplete ? '已完成' : '进行中',
                color: data.isComplete ? tokens.green : tokens.amber,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          StatTileGrid(
            children: [
              StatTile(label: '新词', value: '$newCount'),
              StatTile(
                label: '待复习',
                value: '$reviewCount',
                accent: tokens.amber,
              ),
              StatTile(
                label: '已完成',
                value: '${data.completedCount}/$total',
                accent: tokens.green,
              ),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              key: const Key('today-task-progress'),
              value: total == 0 ? 0 : data.completedCount / total,
              minHeight: 6,
              backgroundColor: tokens.line,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: data.isComplete || data.materials.isEmpty
                  ? null
                  : () => context.push('/session'),
              child: Text(data.isComplete ? '今日任务已完成' : taskLabel),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.overview});

  final LearningOverview overview;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: SectionHeader(eyebrow: '进度概览', title: '当前计划'),
              ),
              TextButton(
                onPressed: () => context.push('/stats'),
                child: const Text('查看统计'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          CompletionBar(
            percent: overview.completion * 100,
            learned: overview.learnedCount,
            mastered: overview.masteredCount,
            total: overview.totalCount,
          ),
          const SizedBox(height: AppSpacing.lg),
          StatTileGrid(
            children: [
              StatTile(label: '总量', value: '${overview.totalCount}'),
              StatTile(
                label: '已学',
                value: '${overview.learnedCount}',
                accent: tokens.primary,
              ),
              StatTile(
                label: '已掌握',
                value: '${overview.masteredCount}',
                accent: tokens.green,
              ),
              StatTile(
                label: '待复习',
                value: '${overview.dueCount}',
                accent: tokens.amber,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '已完成 ${overview.completedDayCount} 个学习日',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
      ),
    );
  }
}
