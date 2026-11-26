import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../application/learning_generation_providers.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/learning_models.dart';
import '../domain/generated_pack_import_summary.dart';

/// Final step of the generation flow: shows what was imported and how the
/// current plan can use it. The screen never navigates on its own — leaving
/// through an action or back is the point where the draft is discarded.
class GeneratedPackSuccessScreen extends ConsumerWidget {
  const GeneratedPackSuccessScreen({super.key});

  static const String routePath = '/learning/generate/success';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(learningGenerationControllerProvider);
    final controller = ref.read(learningGenerationControllerProvider.notifier);
    final plan = ref.watch(learningCurrentPlanProvider).valueOrNull;
    // A missing persisted summary falls back to the imported pack itself so
    // the success screen always has counts and a next action (deep links).
    final fallbackPack = state.draft?.file.packs.isEmpty ?? true
        ? null
        : state.draft!.file.packs.first;
    final summary =
        state.importSummary ??
        (fallbackPack == null
            ? null
            : GeneratedPackImportSummary.fromPack(fallbackPack, plan));
    final sourceFileName = state.draft?.source.fileName;
    final skippedWordCount = state.draft?.skippedWords.length ?? 0;

    Future<void> leave(String route) async {
      // Leaving the success screen is the explicit cleanup point.
      try {
        await controller.leaveSuccess();
      } catch (_) {
        // The content is already committed; a flush failure must not trap
        // the user on the success screen.
      }
      if (context.mounted) {
        context.go(route);
      }
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          leave('/learning/generate');
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('生成完成'),
          leading: BackButton(onPressed: () => leave('/learning/generate')),
        ),
        body: SafeArea(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            children: [
              Icon(Icons.check_circle, size: 56, color: context.tokens.green),
              const SizedBox(height: AppSpacing.md),
              Text(
                '资源素材已添加',
                style: AppType.title.copyWith(color: context.tokens.ink),
                textAlign: TextAlign.center,
              ),
              if (sourceFileName != null &&
                  sourceFileName.trim().isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '来源：$sourceFileName',
                  style: AppType.caption.copyWith(
                    color: context.tokens.inkSoft,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (summary != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '${summary.wordCount} 个词 · ${summary.questionCount} 道题',
                  style: AppType.label.copyWith(color: context.tokens.ink),
                  textAlign: TextAlign.center,
                ),
                if (skippedWordCount > 0) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '本次生成跳过 $skippedWordCount 个词',
                    style: AppType.caption.copyWith(
                      color: context.tokens.inkSoft,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
                Text(
                  summary.title,
                  style: AppType.caption.copyWith(
                    color: context.tokens.inkSoft,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.lg),
                if (state.importConflictChoices.isNotEmpty)
                  _ConflictSummaryCard(choices: state.importConflictChoices),
                _CoverageSection(summary: summary, plan: plan, onLeave: leave),
              ],
              const SizedBox(height: AppSpacing.lg),
              OutlinedButton.icon(
                onPressed: () => leave('/learning/data'),
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('查看资源素材'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConflictSummaryCard extends StatelessWidget {
  const _ConflictSummaryCard({required this.choices});

  final Map<String, PackConflictChoice> choices;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final counts = <PackConflictChoice, int>{};
    for (final choice in choices.values) {
      counts[choice] = (counts[choice] ?? 0) + 1;
    }
    const labels = {
      PackConflictChoice.replace: '替换',
      PackConflictChoice.resetAndReplace: '重置并替换',
      PackConflictChoice.keepBoth: '保留两者',
      PackConflictChoice.skip: '跳过',
    };
    final parts = [
      for (final entry in counts.entries)
        if (entry.value > 0) '${labels[entry.key]} ${entry.value}',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      child: AppCard(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Icon(Icons.rule, size: 18, color: tokens.inkSoft),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                '冲突处理：${parts.join(' · ')}',
                style: AppType.label.copyWith(color: tokens.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CoverageSection extends StatelessWidget {
  const _CoverageSection({
    required this.summary,
    required this.plan,
    required this.onLeave,
  });

  final GeneratedPackImportSummary summary;
  final LearningPlan? plan;
  final Future<void> Function(String route) onLeave;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final outOfPlan = summary.wordCount - summary.matchingWordCount;
    final currentPlan = plan;
    final planLabel = currentPlan == null
        ? null
        : '当前计划：${currentPlan.materialIds.length} 份资源素材';
    final children = <Widget>[
      if (planLabel != null)
        Text(planLabel, style: AppType.caption.copyWith(color: tokens.inkSoft)),
    ];
    switch (summary.coverage) {
      case GeneratedPackPlanCoverage.all:
        children.addAll([
          Text('已全部纳入当前计划范围', style: AppType.label.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.lg),
          FilledButton(
            onPressed: () => onLeave('/session'),
            child: const Text('开始/继续今日学习'),
          ),
        ]);
      case GeneratedPackPlanCoverage.partial:
        children.addAll([
          Text(
            '${summary.matchingWordCount} 个词可学习，'
            '$outOfPlan 个词不在当前计划范围',
            style: AppType.label.copyWith(color: tokens.ink),
          ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton(
            onPressed: () => onLeave('/session'),
            child: const Text('开始/继续今日学习'),
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton(
            onPressed: () => onLeave('/plan'),
            child: const Text('调整计划'),
          ),
        ]);
      case GeneratedPackPlanCoverage.none:
        children.addAll([
          Text(
            currentPlan == null ? '尚未设置学习计划' : '当前计划未覆盖这些内容',
            style: AppType.label.copyWith(color: tokens.ink),
          ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton(
            onPressed: () => onLeave('/plan'),
            child: Text(currentPlan == null ? '设置学习计划' : '调整计划'),
          ),
        ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
