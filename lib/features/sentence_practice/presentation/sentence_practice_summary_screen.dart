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
import 'widgets/sentence_practice_attempt_timeline.dart';

/// Read-only factual record of one practice session.
class SentencePracticeSummaryScreen extends ConsumerStatefulWidget {
  const SentencePracticeSummaryScreen({super.key, required this.sessionId});

  static const String route = '/learning/sentence-practice/summary';

  final String sessionId;

  @override
  ConsumerState<SentencePracticeSummaryScreen> createState() =>
      _SentencePracticeSummaryScreenState();
}

class _SentencePracticeSummaryScreenState
    extends ConsumerState<SentencePracticeSummaryScreen> {
  bool _startingAgain = false;
  String? _startError;

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(
      sentencePracticeSessionSummaryProvider(widget.sessionId),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('练习汇总')),
      body: SafeArea(
        child: summary.when(
          loading: () => const LoadingView(message: '正在读取练习汇总…'),
          error: (error, stackTrace) => ErrorView(
            message: '无法读取练习汇总',
            hint: '返回历史记录后重试。',
            onRetry: () => ref.invalidate(
              sentencePracticeSessionSummaryProvider(widget.sessionId),
            ),
          ),
          data: (snapshot) => snapshot == null
              ? const ErrorView(message: '练习记录不存在', hint: '返回历史记录后重新选择。')
              : _summaryBody(snapshot),
        ),
      ),
    );
  }

  Widget _summaryBody(SentencePracticeSessionSnapshot snapshot) {
    final session = snapshot.session;
    final items = List<SentencePracticeItem>.of(snapshot.items)
      ..sort((left, right) => left.sortIndex.compareTo(right.sortIndex));
    final answeredCount = items.where((item) => item.isCompleted).length;
    final skippedCount = items.where((item) => item.isSkipped).length;
    final attemptsByItem = <String, List<SentencePracticeAttempt>>{};
    for (final attempt in snapshot.attempts) {
      attemptsByItem.putIfAbsent(attempt.itemId, () => []).add(attempt);
    }
    final retryCount = attemptsByItem.values.fold<int>(
      0,
      (total, attempts) =>
          total + (attempts.length > 1 ? attempts.length - 1 : 0),
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xxl,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SummaryHeading(session: session),
                const SizedBox(height: AppSpacing.lg),
                _FactCard(
                  answeredCount: answeredCount,
                  skippedCount: skippedCount,
                  attemptCount: snapshot.attempts.length,
                  retryCount: retryCount,
                  session: session,
                ),
                const SizedBox(height: AppSpacing.xl),
                Text(
                  '题目记录',
                  style: AppType.headline.copyWith(color: context.tokens.ink),
                ),
                const SizedBox(height: AppSpacing.sm),
                if (items.isEmpty)
                  Text(
                    '这次练习没有保存题目。',
                    style: AppType.body.copyWith(color: context.tokens.inkSoft),
                  )
                else
                  for (final (index, item) in items.indexed) ...[
                    _QuestionCard(
                      index: index,
                      item: item,
                      attempts: attemptsByItem[item.id] ?? const [],
                    ),
                    if (index != items.length - 1)
                      const SizedBox(height: AppSpacing.md),
                  ],
                const SizedBox(height: AppSpacing.xl),
                FilledButton.icon(
                  onPressed: _startingAgain
                      ? null
                      : () => unawaited(_practiceAgain(snapshot)),
                  icon: _startingAgain
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.replay_outlined),
                  label: const Text('用相同配置再练一次'),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '沿用本次练习语言和最近保存的题型、主题、难度与题目数。',
                  textAlign: TextAlign.center,
                  style: AppType.caption.copyWith(
                    color: context.tokens.inkSoft,
                  ),
                ),
                if (_startError != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    _startError!,
                    textAlign: TextAlign.center,
                    style: AppType.caption.copyWith(
                      color: context.tokens.redText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _practiceAgain(SentencePracticeSessionSnapshot snapshot) async {
    if (_startingAgain) {
      return;
    }
    setState(() {
      _startingAgain = true;
      _startError = null;
    });

    var settings = SentencePracticeSettings.defaults;
    try {
      settings = await ref
          .read(sentencePracticeConfigPersistenceProvider)
          .readSettings();
    } on Object {
      // Defaults are a valid fallback; starting should remain available.
    }

    try {
      final config = SentencePracticeConfig(
        languageCode: snapshot.session.languageCode,
        languageName: snapshot.session.languageName,
        exerciseMode: settings.exerciseMode,
        topic: settings.topic,
        difficulty: settings.difficulty,
        questionCount: settings.questionCount,
      );
      final started = await ref.read(sentencePracticeStartCallbackProvider)(
        config: config,
      );
      if (!mounted) {
        return;
      }
      setState(() => _startingAgain = false);
      context.push<void>(
        '${SentencePracticeScreen.route}'
        '?sessionId=${Uri.encodeQueryComponent(started.session.id)}',
      );
    } on Object {
      if (mounted) {
        setState(() {
          _startingAgain = false;
          _startError = '无法开始新练习，请稍后重试。';
        });
      }
    }
  }
}

class _SummaryHeading extends StatelessWidget {
  const _SummaryHeading({required this.session});

  final SentencePracticeSession session;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final completed = session.isCompleted;
    final color = completed ? tokens.green : tokens.amber;
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          completed ? '练习结束' : '练习进行中',
          style: AppType.title.copyWith(color: tokens.ink),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            child: Text(
              completed ? '已完成' : '进行中',
              style: AppType.caption.copyWith(
                color: tokens.semanticTextFor(color),
              ),
            ),
          ),
        ),
        if (session.completedAt != null)
          Text(
            formatDateTime(session.completedAt!),
            style: AppType.caption.copyWith(
              color: tokens.inkSoft,
              fontFeatures: AppType.numeric,
            ),
          ),
      ],
    );
  }
}

class _FactCard extends StatelessWidget {
  const _FactCard({
    required this.answeredCount,
    required this.skippedCount,
    required this.attemptCount,
    required this.retryCount,
    required this.session,
  });

  final int answeredCount;
  final int skippedCount;
  final int attemptCount;
  final int retryCount;
  final SentencePracticeSession session;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.xl,
            runSpacing: AppSpacing.md,
            children: [
              _Fact(label: '已作答', value: answeredCount),
              _Fact(label: '已跳过', value: skippedCount),
              _Fact(label: '尝试', value: attemptCount),
              _Fact(label: '重答', value: retryCount),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Divider(color: tokens.line),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _MetaTag(session.languageName),
              _MetaTag(_exerciseModeLabel(session.exerciseMode)),
              _MetaTag(session.difficulty.label),
              _MetaTag('${session.questionCount} 道题'),
              if ((session.topic ?? '').trim().isNotEmpty)
                _MetaTag('主题：${session.topic!.trim()}'),
            ],
          ),
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Semantics(
      label: '$label $value',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$value',
            style: AppType.display.copyWith(
              color: tokens.ink,
              fontFeatures: AppType.numeric,
            ),
          ),
          Text(label, style: AppType.caption.copyWith(color: tokens.inkSoft)),
        ],
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  const _MetaTag(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.paperMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Text(
          label,
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
      ),
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({
    required this.index,
    required this.item,
    required this.attempts,
  });

  final int index;
  final SentencePracticeItem item;
  final List<SentencePracticeAttempt> attempts;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final status = switch (item.status) {
      SentencePracticeItemStatus.completed => ('已作答', tokens.green),
      SentencePracticeItemStatus.skipped => ('已跳过', tokens.amber),
      SentencePracticeItemStatus.pending => ('未作答', tokens.inkSoft),
    };
    final prompt = item.prompt;
    final promptText = prompt.type == SentencePracticeQuestionType.sentence
        ? '${prompt.targetExpression} · ${prompt.targetExpressionGloss}'
        : prompt.sourceText ?? prompt.instruction;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '第 ${index + 1} 题',
                style: AppType.label.copyWith(color: tokens.ink),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: status.$2.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: 2,
                  ),
                  child: Text(
                    status.$1,
                    style: AppType.caption.copyWith(
                      color: tokens.semanticTextFor(status.$2),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(promptText, style: AppType.headline.copyWith(color: tokens.ink)),
          if ((prompt.situation ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              prompt.situation!,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Divider(color: tokens.line),
          const SizedBox(height: AppSpacing.md),
          SentencePracticeAttemptTimeline(item: item, attempts: attempts),
        ],
      ),
    );
  }
}

String _exerciseModeLabel(SentencePracticeExerciseMode mode) {
  return switch (mode) {
    SentencePracticeExerciseMode.sentence => '造句',
    SentencePracticeExerciseMode.translation => '翻译',
    SentencePracticeExerciseMode.mixed => '混合',
  };
}
