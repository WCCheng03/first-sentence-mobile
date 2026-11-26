import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../data/learning_material_generator.dart';
import '../../domain/generation_gap_models.dart';

/// Fixed, user-safe label for a skipped word. Raw provider output and local
/// validation paths never reach this sheet.
String skippedWordReasonLabel(WordSkipReason reason) {
  return switch (reason) {
    WordSkipReason.coreInvalid => '词内容无效',
    WordSkipReason.questionCoverageInvalid => '题目覆盖不足',
    WordSkipReason.assemblyInvalid => '组装失败',
  };
}

String skippedChunkReasonLabel(String reason) {
  if (reason == defaultSkippedChunkReason || reason == 'coreInvalid') {
    return '提取内容不足';
  }
  return switch (reason) {
    'questionCoverageInvalid' => '题目覆盖不足',
    'assemblyInvalid' => '组装失败',
    _ => '生成内容不足',
  };
}

String skippedStageLabel(LearningGenerationStage stage) {
  return switch (stage) {
    LearningGenerationStage.extracting => '提取单词',
    LearningGenerationStage.generating => '生成单词',
    LearningGenerationStage.repairing => '修复内容',
    LearningGenerationStage.reviewing => '审校内容',
    LearningGenerationStage.merging => '合并资料',
    LearningGenerationStage.validating => '校验资料',
  };
}

/// Bottom sheet listing the privacy-safe gaps from one generation run.
class GeneratedSkippedUnitsSheet extends StatelessWidget {
  const GeneratedSkippedUnitsSheet({
    super.key,
    required this.words,
    required this.chunks,
  });

  final List<SkippedGeneratedWord> words;
  final List<SkippedGeneratedChunk> chunks;

  static Future<void> show(
    BuildContext context, {
    required List<SkippedGeneratedWord> words,
    required List<SkippedGeneratedChunk> chunks,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => GeneratedSkippedUnitsSheet(words: words, chunks: chunks),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final itemCount = words.length + chunks.length;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '已跳过 ${words.length} 个词',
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
              Text(
                '这里只显示词和失败阶段，不包含模型返回内容。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              if (itemCount == 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                  child: Text(
                    '没有记录到跳过的词或分段',
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: itemCount,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      if (index < words.length) {
                        final word = words[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.block_outlined,
                            color: tokens.amber,
                          ),
                          title: Text(
                            word.headword,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppType.body.copyWith(color: tokens.ink),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '第 ${word.chunkIndex + 1} 段 · '
                                '${skippedStageLabel(word.stage)}',
                                style: AppType.caption.copyWith(
                                  color: tokens.inkSoft,
                                ),
                              ),
                              Text(
                                skippedWordReasonLabel(word.reason),
                                style: AppType.caption.copyWith(
                                  color: tokens.inkSoft,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      final chunk = chunks[index - words.length];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.article_outlined,
                          color: tokens.amber,
                        ),
                        title: Text(
                          '第 ${chunk.chunkIndex + 1} 段',
                          style: AppType.body.copyWith(color: tokens.ink),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              skippedStageLabel(chunk.stage),
                              style: AppType.caption.copyWith(
                                color: tokens.inkSoft,
                              ),
                            ),
                            Text(
                              skippedChunkReasonLabel(chunk.reason),
                              style: AppType.caption.copyWith(
                                color: tokens.inkSoft,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
