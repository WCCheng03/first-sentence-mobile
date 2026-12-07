import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/sentence_practice_models.dart';

/// Factual feedback from one graded attempt. Scores and pronouncing guesses are
/// deliberately absent.
class SentencePracticeFeedbackCard extends StatefulWidget {
  const SentencePracticeFeedbackCard({
    super.key,
    required this.feedback,
    required this.onReferenceViewed,
  });

  final SentencePracticeFeedback feedback;
  final VoidCallback onReferenceViewed;

  @override
  State<SentencePracticeFeedbackCard> createState() =>
      _SentencePracticeFeedbackCardState();
}

class _SentencePracticeFeedbackCardState
    extends State<SentencePracticeFeedbackCard> {
  bool _referenceExpanded = false;

  void _toggleReference() {
    if (!_referenceExpanded) {
      widget.onReferenceViewed();
    }
    setState(() => _referenceExpanded = !_referenceExpanded);
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      spineColor: context.tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(eyebrow: '文字评价', title: '本次反馈'),
          const SizedBox(height: AppSpacing.lg),
          _FeedbackSection(label: '切题', value: widget.feedback.taskFit),
          const Divider(height: AppSpacing.xl),
          _FeedbackSection(label: '语法', value: widget.feedback.grammar),
          const Divider(height: AppSpacing.xl),
          _FeedbackSection(label: '自然度', value: widget.feedback.naturalness),
          const Divider(height: AppSpacing.xl),
          Row(
            children: [
              Expanded(
                child: Text(
                  '参考表达',
                  style: AppType.label.copyWith(color: context.tokens.inkSoft),
                ),
              ),
              TextButton.icon(
                onPressed: _toggleReference,
                icon: Icon(
                  _referenceExpanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                ),
                label: Text(_referenceExpanded ? '收起参考表达' : '查看参考表达'),
              ),
            ],
          ),
          if (_referenceExpanded) ...[
            const SizedBox(height: AppSpacing.sm),
            DecoratedBox(
              decoration: BoxDecoration(
                color: context.tokens.paperMuted,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    widget.feedback.referenceAnswer,
                    style: AppType.body.copyWith(color: context.tokens.ink),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FeedbackSection extends StatelessWidget {
  const _FeedbackSection({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppType.label.copyWith(color: context.tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(value, style: AppType.body.copyWith(color: context.tokens.ink)),
      ],
    );
  }
}
