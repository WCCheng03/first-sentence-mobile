import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../../core/ui/format.dart';
import '../../../../core/ui/state_views.dart';
import '../application/sentence_practice_providers.dart';
import '../domain/sentence_practice_models.dart';
import 'sentence_practice_screen.dart';
import 'sentence_practice_summary_screen.dart';

/// Newest-first practice history with factual status and cascade delete.
class SentencePracticeHistoryScreen extends ConsumerWidget {
  const SentencePracticeHistoryScreen({super.key});

  static const String route = '/learning/sentence-practice/history';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(sentencePracticeHistoryProvider);
    final summaries = history.valueOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('练习历史'),
        actions: [
          if (summaries != null && summaries.isNotEmpty)
            IconButton(
              key: const Key('clear-sentence-practice-history'),
              tooltip: '清空全部练习记录',
              onPressed: () => unawaited(_confirmClearAll(context, ref)),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: history.when(
          loading: () => const LoadingView(message: '正在读取练习历史…'),
          error: (error, stackTrace) => ErrorView(
            message: '无法读取练习历史',
            hint: '请稍后重试。',
            onRetry: () => ref.invalidate(sentencePracticeHistoryProvider),
          ),
          data: (rows) {
            final sorted = List<SentencePracticeSessionSummary>.of(rows)
              ..sort((left, right) {
                final compared = right.createdAt.compareTo(left.createdAt);
                return compared != 0
                    ? compared
                    : right.sessionId.compareTo(left.sessionId);
              });
            return sorted.isEmpty
                ? const EmptyView(
                    title: '暂无练习记录',
                    message: '开始一次造句练习后，记录会显示在这里。',
                    icon: Icons.history_outlined,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.md,
                      AppSpacing.lg,
                      AppSpacing.xxl,
                    ),
                    itemCount: sorted.length,
                    separatorBuilder: (context, index) =>
                        const SizedBox(height: AppSpacing.md),
                    itemBuilder: (context, index) => Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: _HistoryRow(
                          summary: sorted[index],
                          onOpen: () => _open(context, sorted[index]),
                          onDelete: () => unawaited(
                            _confirmDelete(context, ref, sorted[index]),
                          ),
                        ),
                      ),
                    ),
                  );
          },
        ),
      ),
    );
  }

  void _open(BuildContext context, SentencePracticeSessionSummary summary) {
    final sessionId = Uri.encodeQueryComponent(summary.sessionId);
    if (summary.status == SentencePracticeSessionStatus.completed) {
      context.push<void>(
        '${SentencePracticeSummaryScreen.route}?sessionId=$sessionId',
      );
      return;
    }
    context.push<void>('${SentencePracticeScreen.route}?sessionId=$sessionId');
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    SentencePracticeSessionSummary summary,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这次练习？'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('同时删除全部题目和尝试'),
            SizedBox(height: AppSpacing.sm),
            Text('此操作无法恢复。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    try {
      await ref
          .read(sentencePracticeRepositoryProvider)
          .deleteSession(summary.sessionId);
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('删除练习记录失败，请稍后重试。')));
      }
    }
  }

  Future<void> _confirmClearAll(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空全部练习记录'),
        content: const Text('全部练习会话、题目和尝试都会被删除。此操作无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    try {
      await ref.read(sentencePracticeRepositoryProvider).clearAll();
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('清空练习记录失败，请稍后重试。')));
      }
    }
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.summary,
    required this.onOpen,
    required this.onDelete,
  });

  final SentencePracticeSessionSummary summary;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final completed = summary.status == SentencePracticeSessionStatus.completed;
    final statusColor = completed ? tokens.green : tokens.amber;
    return AppCard(
      padding: EdgeInsets.zero,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: InkWell(
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          _historyTitle(summary),
                          style: AppType.headline.copyWith(color: tokens.ink),
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm,
                              vertical: 2,
                            ),
                            child: Text(
                              completed ? '已结束' : '进行中',
                              style: AppType.caption.copyWith(
                                color: tokens.semanticTextFor(statusColor),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      [
                        summary.languageName,
                        _exerciseModeLabel(summary.exerciseMode),
                        summary.difficulty.label,
                        formatDateTime(summary.createdAt),
                      ].join(' · '),
                      style: AppType.caption.copyWith(
                        color: tokens.inkSoft,
                        fontFeatures: AppType.numeric,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      [
                        '已作答 ${summary.answeredItemCount}',
                        if (summary.skippedItemCount > 0)
                          '已跳过 ${summary.skippedItemCount}',
                        '尝试 ${summary.attemptCount}',
                      ].join(' · '),
                      style: AppType.body.copyWith(color: tokens.inkSoft),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: AppSpacing.xs),
            child: IconButton(
              key: const Key('delete-sentence-practice-session'),
              tooltip: '删除练习记录',
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline),
            ),
          ),
        ],
      ),
    );
  }
}

String _historyTitle(SentencePracticeSessionSummary summary) {
  final topic = summary.topic?.trim();
  final practice = topic == null || topic.isEmpty
      ? '造句练习'
      : topic.endsWith('练习')
      ? topic
      : '$topic练习';
  return summary.status == SentencePracticeSessionStatus.completed
      ? '已结束的$practice'
      : '进行中的$practice';
}

String _exerciseModeLabel(SentencePracticeExerciseMode mode) {
  return switch (mode) {
    SentencePracticeExerciseMode.sentence => '造句',
    SentencePracticeExerciseMode.translation => '翻译',
    SentencePracticeExerciseMode.mixed => '混合',
  };
}
