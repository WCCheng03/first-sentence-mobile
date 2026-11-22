import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../local_learning/domain/learning_models.dart';

/// Lazily renders generated words in pack order.
///
/// Rows are built on demand through [ListView.builder], so large packs never
/// materialize every row at once.
class GeneratedWordList extends StatelessWidget {
  const GeneratedWordList({
    super.key,
    required this.words,
    required this.errorWordIds,
    required this.noticeWordIds,
    required this.onTap,
    this.scrollController,
    this.rowKeys = const {},
  });

  final List<LearningWord> words;
  final Set<String> errorWordIds;
  final Set<String> noticeWordIds;
  final ValueChanged<LearningWord> onTap;

  /// Optional controller so a parent can scroll to a specific word row.
  final ScrollController? scrollController;

  /// Optional per-word row keys so a parent can reveal a specific word row.
  final Map<String, GlobalKey> rowKeys;

  @override
  Widget build(BuildContext context) {
    if (words.isEmpty) {
      return Center(
        child: Text(
          '没有词条',
          style: AppType.body.copyWith(color: context.tokens.inkSoft),
        ),
      );
    }
    return ListView.builder(
      key: const Key('generated-word-list'),
      controller: scrollController,
      itemCount: words.length,
      itemBuilder: (context, index) {
        final word = words[index];
        return _WordRow(
          word: word,
          hasError: errorWordIds.contains(word.id),
          hasNotice: noticeWordIds.contains(word.id),
          rowKey: rowKeys[word.id],
          onTap: () => onTap(word),
        );
      },
    );
  }
}

class _WordRow extends StatelessWidget {
  const _WordRow({
    required this.word,
    required this.hasError,
    required this.hasNotice,
    required this.onTap,
    this.rowKey,
  });

  final LearningWord word;
  final bool hasError;
  final bool hasNotice;
  final VoidCallback onTap;
  final Key? rowKey;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return ListTile(
      key: rowKey,
      onTap: onTap,
      title: Row(
        children: [
          Flexible(
            child: Text(
              word.headword,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
          ),
          if (hasError) ...[
            const SizedBox(width: AppSpacing.sm),
            _Marker(label: '校验错误', color: tokens.red),
          ],
          if (hasNotice) ...[
            const SizedBox(width: AppSpacing.sm),
            _Marker(label: '注意', color: tokens.amber),
          ],
        ],
      ),
      subtitle: Text(
        word.definitions.isEmpty ? '' : word.definitions.first,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppType.body.copyWith(color: tokens.inkSoft),
      ),
      trailing: Text(
        '${word.questions.length} 题',
        style: AppType.caption.copyWith(color: tokens.inkSoft),
      ),
    );
  }
}

class _Marker extends StatelessWidget {
  const _Marker({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.fromBorderSide(BorderSide(color: color)),
      ),
      child: Text(
        label,
        style: AppType.caption.copyWith(
          color: context.tokens.semanticTextFor(color),
          fontSize: 11,
        ),
      ),
    );
  }
}
