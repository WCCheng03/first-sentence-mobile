import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/format.dart';
import '../../domain/sentence_practice_models.dart';

/// Chronological factual attempts for one question.
///
/// This component deliberately has no scoring, ranking, or aggregate judgment.
class SentencePracticeAttemptTimeline extends StatelessWidget {
  const SentencePracticeAttemptTimeline({
    super.key,
    required this.item,
    required this.attempts,
  });

  final SentencePracticeItem item;
  final List<SentencePracticeAttempt> attempts;

  @override
  Widget build(BuildContext context) {
    final ordered = List<SentencePracticeAttempt>.of(
      attempts,
    )..sort((left, right) => left.attemptNumber.compareTo(right.attemptNumber));
    if (ordered.isEmpty) {
      final tokens = context.tokens;
      return Text(
        item.isSkipped ? '本题已跳过，没有作答记录。' : '暂无作答记录。',
        style: AppType.body.copyWith(color: tokens.inkSoft),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < ordered.length; index++) ...[
          _AttemptEntry(attempt: ordered[index]),
          if (index != ordered.length - 1)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Divider(),
            ),
        ],
      ],
    );
  }
}

class _AttemptEntry extends StatelessWidget {
  const _AttemptEntry({required this.attempt});

  final SentencePracticeAttempt attempt;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final feedback = attempt.feedback;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '尝试 ${attempt.attemptNumber}',
              style: AppType.label.copyWith(color: tokens.ink),
            ),
            Text(
              formatDateTime(attempt.createdAt),
              style: AppType.caption.copyWith(
                color: tokens.inkSoft,
                fontFeatures: AppType.numeric,
              ),
            ),
            Text(
              attempt.inputMode == SentencePracticeInputMode.voice
                  ? '语音输入'
                  : '文字输入',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          attempt.answerText,
          style: AppType.body.copyWith(color: tokens.ink),
        ),
        if (attempt.referenceViewedBeforeAttempt) ...[
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                child: Text(
                  '重答前已查看参考表达',
                  style: AppType.caption.copyWith(color: tokens.amberText),
                ),
              ),
            ),
          ),
        ],
        if (feedback != null) ...[
          const SizedBox(height: AppSpacing.md),
          _FeedbackLine(label: '题目匹配', value: feedback.taskFit),
          const SizedBox(height: AppSpacing.xs),
          _FeedbackLine(label: '语法', value: feedback.grammar),
          const SizedBox(height: AppSpacing.xs),
          _FeedbackLine(label: '自然度', value: feedback.naturalness),
          const SizedBox(height: AppSpacing.sm),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
              dense: true,
              title: Text(
                '参考表达',
                style: AppType.label.copyWith(color: tokens.primaryText),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    feedback.referenceAnswer,
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                ),
              ],
            ),
          ),
        ] else if (attempt.status == SentencePracticeAttemptStatus.failed) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '本次评价未完成',
            style: AppType.caption.copyWith(color: tokens.redText),
          ),
        ],
      ],
    );
  }
}

class _FeedbackLine extends StatelessWidget {
  const _FeedbackLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label：',
            style: AppType.label.copyWith(color: tokens.inkSoft),
          ),
          TextSpan(
            text: value,
            style: AppType.body.copyWith(color: tokens.ink),
          ),
        ],
      ),
    );
  }
}
