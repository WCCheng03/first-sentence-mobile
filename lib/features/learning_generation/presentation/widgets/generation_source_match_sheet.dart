import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/format.dart';
import '../../application/generation_source_matcher.dart';

enum GenerationSourceMatchDecision { openExisting, regenerate, cancel }

/// Explains why a source already exists and makes reuse the primary action.
class GenerationSourceMatchSheet {
  const GenerationSourceMatchSheet._();

  static Future<GenerationSourceMatchDecision?> show(
    BuildContext context,
    GeneratedSourceCandidate candidate,
  ) {
    return showModalBottomSheet<GenerationSourceMatchDecision>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) =>
          _GenerationSourceMatchSheetView(candidate: candidate),
    );
  }
}

class _GenerationSourceMatchSheetView extends StatelessWidget {
  const _GenerationSourceMatchSheetView({required this.candidate});

  final GeneratedSourceCandidate candidate;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _titleFor(candidate.type),
              key: const Key('source-match-title'),
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.md),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: tokens.primary.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    candidate.title,
                    style: AppType.title.copyWith(color: tokens.ink),
                  ),
                  if (candidate.createdAt != null) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '日期：${formatDateTime(candidate.createdAt!)}',
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '重新生成会新增资料包；相同义项共享学习进度。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.lg),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('source-match-open-existing'),
                onPressed: () =>
                    Navigator.of(context)
                        .pop(GenerationSourceMatchDecision.openExisting),
                child: Text(_openLabelFor(candidate.type)),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                key: const Key('source-match-regenerate'),
                onPressed: () =>
                    Navigator.of(context)
                        .pop(GenerationSourceMatchDecision.regenerate),
                child: const Text('重新生成'),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('source-match-cancel'),
                onPressed: () =>
                    Navigator.of(context)
                        .pop(GenerationSourceMatchDecision.cancel),
                child: const Text('取消'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _titleFor(GeneratedSourceCandidateType type) {
    return switch (type) {
      GeneratedSourceCandidateType.importedPack => '已有学习资料',
      GeneratedSourceCandidateType.activeTask => '正在生成的任务',
      GeneratedSourceCandidateType.readyDraft => '待确认草稿',
    };
  }

  static String _openLabelFor(GeneratedSourceCandidateType type) {
    return switch (type) {
      GeneratedSourceCandidateType.importedPack => '查看已有资料',
      GeneratedSourceCandidateType.activeTask => '继续当前任务',
      GeneratedSourceCandidateType.readyDraft => '继续确认草稿',
    };
  }
}
