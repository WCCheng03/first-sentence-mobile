import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/generated_pack_review_diff.dart';

/// User-facing labels for diff fields; never raw prompts or model context.
String reviewDiffFieldLabel(String field) {
  return switch (field) {
    wordAddedField => '新增词条',
    wordRemovedField => '删除词条',
    'headword' => '单词',
    'reading' => '读音',
    'partOfSpeech' => '词性',
    'definitions' => '释义',
    'examples' => '例句',
    'senseKey' => '义项标识',
    'forms' => '词形',
    'questions' => '题目',
    _ => field,
  };
}

/// Bottom sheet listing the words the automatic review pass changed.
///
/// Shows the stable word and its changed fields only; raw prompts and
/// provider responses are never rendered.
class GeneratedPackReviewDiffSheet extends StatelessWidget {
  const GeneratedPackReviewDiffSheet({super.key, required this.diffs});

  final List<WordReviewDiff> diffs;

  static Future<void> show(
    BuildContext context, {
    required List<WordReviewDiff> diffs,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => GeneratedPackReviewDiffSheet(diffs: diffs),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '校对差异',
                    style: AppType.headline.copyWith(color: tokens.ink),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '自动校对修改了 ${diffs.length} 个词',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            if (diffs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                child: Text(
                  '没有记录到校对修改',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: diffs.length,
                  itemBuilder: (context, index) {
                    final diff = diffs[index];
                    return ListTile(
                      key: Key('review-diff-${diff.wordId}'),
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        diff.isAdded
                            ? Icons.add_circle_outline
                            : diff.isRemoved
                            ? Icons.remove_circle_outline
                            : Icons.edit_outlined,
                        color: diff.isRemoved ? tokens.red : tokens.amber,
                      ),
                      title: Text(
                        diff.headword,
                        style: AppType.body.copyWith(color: tokens.ink),
                      ),
                      subtitle: Text(
                        diff.changedFields.map(reviewDiffFieldLabel).join('、'),
                        style: AppType.caption.copyWith(color: tokens.inkSoft),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
