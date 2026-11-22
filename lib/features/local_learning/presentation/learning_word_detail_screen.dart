import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/format.dart';
import '../../../core/ui/pills.dart';
import '../../../core/ui/stat_tile.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_learning_providers.dart';
import '../domain/backup_codec.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import '../domain/learning_progress_models.dart';
import '../domain/word_history.dart';

/// Local word detail backed by the reactive `(planId, wordId)` provider.
///
/// The detail stream follows learning table changes directly. This screen does
/// not use a learning revision bus or manual learning-data invalidation.
class LearningWordDetailScreen extends ConsumerWidget {
  const LearningWordDetailScreen({
    super.key,
    required this.planId,
    required this.wordId,
    this.data,
  });

  final String planId;
  final String wordId;
  final LearningWordDetailData? data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final supplied = data;
    if (supplied != null) {
      return _WordDetailScaffold(data: supplied);
    }

    final detail = ref.watch(learningWordDetailProvider((planId, wordId)));
    final title = detail.valueOrNull?.word.headword ?? '单词详情';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: detail.when(
        // Table-driven stream refreshes keep the previous content on screen
        // so a mastered toggle does not flash a loader over the same page.
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        skipError: true,
        loading: () => const LoadingView(message: '正在读取本地单词…'),
        error: (error, _) => ErrorView(
          message: learningErrorCopy(error),
          onRetry: () =>
              ref.invalidate(learningWordDetailProvider((planId, wordId))),
        ),
        data: (value) => value == null
            ? const EmptyView(title: '找不到这个单词', message: '它可能不属于当前本地学习计划。')
            : _WordDetailBody(data: value),
      ),
    );
  }
}

class _WordDetailScaffold extends StatelessWidget {
  const _WordDetailScaffold({required this.data});

  final LearningWordDetailData data;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(data.word.headword)),
      body: _WordDetailBody(data: data),
    );
  }
}

class _WordDetailBody extends ConsumerWidget {
  Future<void> _toggleMastered(BuildContext context, WidgetRef ref) async {
    final store = ref.read(masteredWordStoreProvider);
    final study = ref.read(studyRepositoryProvider);
    final library = ref.read(libraryRepositoryProvider);
    final clock = ref.read(learningClockProvider);
    final word = data.word;
    if (data.mastered) {
      await store.unmarkMastered(word.key);
      final plan = await library.currentPlan();
      final now = clock.nowUtc();
      if (plan != null && plan.id == data.planId) {
        // Rebuild today's queue so the word can take a free new-word slot
        // again instead of silently waiting for the next day.
        await study.rebuildTodayQueueForPlan(plan: plan, now: now);
      }
    } else {
      await store.markMastered(
        canonicalWordKey: word.key,
        languageCode: word.languageCode,
        masteredAt: clock.nowUtc(),
      );
      // Match the session flow: mastered words leave today's pending queue.
      await study.removePendingItemsForWord(word.key);
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(data.mastered ? '已取消掌握，该单词恢复学习。' : '已标记为掌握，不再学习该单词。'),
      ),
    );
  }

  const _WordDetailBody({required this.data});

  final LearningWordDetailData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final card = data.card;
    final history = [...data.history]
      ..sort((left, right) {
        final byTime = right.occurredAt.compareTo(left.occurredAt);
        return byTime != 0 ? byTime : right.id.compareTo(left.id);
      });
    return ListView.builder(
      padding: EdgeInsets.only(
        bottom: AppSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
      ),
      itemCount: card == null
          ? (history.isEmpty ? 3 : history.length + 2)
          : (history.isEmpty ? 4 : history.length + 3),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: AppCard(
              spineColor: card == null ? tokens.inkSoft : tokens.primary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    data.word.headword,
                    style: AppType.display.copyWith(color: tokens.ink),
                  ),
                  if (data.word.reading != null ||
                      data.word.partOfSpeech != null) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      [
                        if (data.word.reading != null) data.word.reading!,
                        if (data.word.partOfSpeech != null)
                          data.word.partOfSpeech!,
                      ].join(' · '),
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  for (final definition in data.word.definitions)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                      child: Text(
                        definition,
                        style: AppType.body.copyWith(color: tokens.ink),
                      ),
                    ),
                  if (data.word.examples.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    Divider(color: tokens.line),
                    const SizedBox(height: AppSpacing.md),
                    for (final example in data.word.examples)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              example.text,
                              style: AppType.body.copyWith(
                                color: tokens.inkSoft,
                              ),
                            ),
                            if (example.translation != null)
                              Text(
                                example.translation!,
                                style: AppType.caption.copyWith(
                                  color: tokens.inkSoft,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    children: [
                      Pill(
                        label: _cardStateLabel(card?.state),
                        color: tokens.primary,
                        dense: true,
                      ),
                      Pill(
                        label: card == null || card.lastReview == null
                            ? '未复习'
                            : '复习 ${card.reps} 次',
                        color: tokens.inkSoft,
                        dense: true,
                      ),
                      if (card != null)
                        Pill(
                          label: formatDue(card.due),
                          color: card.due.isBefore(DateTime.now())
                              ? tokens.amber
                              : tokens.green,
                          dense: true,
                        ),
                      if (data.mastered)
                        Pill(label: '已掌握', color: tokens.green, dense: true),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  FilledButton.icon(
                    onPressed: () => _toggleMastered(context, ref),
                    icon: Icon(
                      data.mastered ? Icons.undo : Icons.check_circle_outline,
                    ),
                    label: Text(data.mastered ? '取消掌握' : '标记为已掌握'),
                  ),
                ],
              ),
            ),
          );
        }
        if (index == 1 && card != null) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  StatTileGrid(
                    children: [
                      StatTile(
                        label: '复习次数',
                        value: '${card.reps}',
                        accent: tokens.primary,
                      ),
                      StatTile(
                        label: '遗忘次数',
                        value: '${card.lapses}',
                        accent: tokens.red,
                      ),
                      StatTile(
                        label: '记忆强度',
                        value: formatStability(card.stability),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '下次复习：${formatDateTime(card.due)}',
                    style: AppType.caption.copyWith(color: tokens.inkSoft),
                  ),
                ],
              ),
            ),
          );
        }
        final historyHeaderIndex = card == null ? 1 : 2;
        if (index == historyHeaderIndex) {
          return const Padding(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: SectionHeader(eyebrow: '记录', title: '学习历史'),
          );
        }
        if (history.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(AppSpacing.xl),
            child: EmptyView(title: '还没有学习记录', message: '完成评分或答题后，这里会显示本地历史。'),
          );
        }
        final entry = history[index - historyHeaderIndex - 1];
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: _HistoryRow(entry: entry),
        );
      },
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.entry});

  final WordHistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    return switch (entry) {
      ReviewHistoryEntry(:final event) => _ReviewHistoryRow(event: event),
      AttemptHistoryEntry(:final attempt) => _AttemptHistoryRow(
        attempt: attempt,
      ),
    };
  }
}

class _ReviewHistoryRow extends StatelessWidget {
  const _ReviewHistoryRow({required this.event});

  final ReviewEvent event;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final rating = switch (event.rating) {
      LearningRating.again => '忘记',
      LearningRating.hard => '模糊',
      LearningRating.good => '记得',
    };
    final color = switch (event.rating) {
      LearningRating.again => tokens.red,
      LearningRating.hard => tokens.amber,
      LearningRating.good => tokens.green,
    };
    return AppCard(
      key: Key('word-history-${event.id}'),
      muted: true,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          Pill(label: rating, color: color, dense: true),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatDateTime(event.reviewedAt),
                  style: AppType.label.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_cardStateLabel(event.cardPhase)} · '
                  '间隔 ${event.scheduledDays} 天 · 稳定度 '
                  '${formatStability(event.stability)}',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AttemptHistoryRow extends StatelessWidget {
  const _AttemptHistoryRow({required this.attempt});

  final LearningAttempt attempt;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      key: Key('word-history-${attempt.id}'),
      muted: true,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          Pill(
            label: attempt.correct ? '答对' : '答错',
            color: attempt.correct ? tokens.green : tokens.red,
            dense: true,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatDateTime(attempt.answeredAt),
                  style: AppType.label.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  '题目 ${attempt.questionId} · '
                  '${attempt.correct ? '已通过' : '继续练习'}',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _cardStateLabel(LearningCardState? state) {
  return switch (state) {
    null || LearningCardState.newCard => '新词',
    LearningCardState.learning => '学习中',
    LearningCardState.review => '复习中',
    LearningCardState.relearning => '重学中',
  };
}
