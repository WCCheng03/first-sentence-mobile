import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme.dart';
import '../../application/learning_generation_task_providers.dart';
import '../../background/learning_generation_task_models.dart';

/// Compact in-app entry to the one background generation task.
class LearningGenerationTaskBanner extends ConsumerWidget {
  const LearningGenerationTaskBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(learningGenerationBackgroundEnabledProvider)) {
      return const SizedBox.shrink();
    }
    final task = ref.watch(learningGenerationTaskControllerProvider).snapshot;
    if (task == null ||
        task.phase == LearningGenerationTaskPhase.cancelled ||
        task.phase == LearningGenerationTaskPhase.imported) {
      return const SizedBox.shrink();
    }
    final tokens = context.tokens;
    final title = _titleFor(task);
    final subtitle = _subtitleFor(task);
    final active = task.progress.activeChunks;
    final total = task.progress.totalChunks;
    final wordTotal = task.progress.totalWords;
    final wordCompleted = task.progress.completedWords;
    final completed = task.progress.completedChunks.clamp(
      0,
      total <= 0 ? 0 : total,
    );
    final route = task.phase == LearningGenerationTaskPhase.ready
        ? '/learning/generate/confirm'
        : '/learning/generate/progress';

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('learning-generation-task-banner'),
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => context.push(route),
          child: Ink(
            decoration: BoxDecoration(
              color: tokens.paperMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: tokens.line),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: [
                  Icon(
                    _iconFor(task.phase),
                    color: task.phase == LearningGenerationTaskPhase.ready
                        ? tokens.green
                        : tokens.amber,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: AppType.label.copyWith(color: tokens.ink),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            subtitle,
                            style: AppType.caption.copyWith(
                              color: tokens.inkSoft,
                            ),
                          ),
                        ],
                        if (task.phase == LearningGenerationTaskPhase.running ||
                            task.phase ==
                                LearningGenerationTaskPhase.preparing) ...[
                          const SizedBox(height: AppSpacing.xs),
                          if (total > 0)
                            LinearProgressIndicator(
                              value: completed / total,
                              minHeight: 3,
                            ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            active > 0 ? '并行 $active 路' : '可以离开页面，生成会继续进行',
                            style: AppType.caption.copyWith(
                              color: tokens.inkSoft,
                            ),
                          ),
                          if (wordTotal > 0) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              '已完成 $wordCompleted/$wordTotal 个词',
                              style: AppType.caption.copyWith(
                                color: tokens.inkSoft,
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Icon(Icons.chevron_right, color: tokens.inkSoft),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Privacy-safe status line: retry countdown, current chunk or active lanes.
  static String? _subtitleFor(LearningGenerationTaskSnapshot task) {
    final progress = task.progress;
    if (task.phase == LearningGenerationTaskPhase.retryScheduled) {
      // The banner never shows a numeric countdown that could go stale while
      // it is not rebuilt; the fixed waiting label stays correct. The task
      // progress screen owns the live ticking countdown.
      final parts = <String>['等待自动重试'];
      final index = progress.currentChunkIndex;
      if (index != null && progress.totalChunks > 0) {
        final chunkNumber = index.clamp(0, progress.totalChunks - 1) + 1;
        parts.add('本段 $chunkNumber/${progress.totalChunks}');
      }
      if (parts.isNotEmpty) {
        return parts.join(' · ');
      }
      return null;
    }
    final index = progress.currentChunkIndex;
    if (task.phase == LearningGenerationTaskPhase.running &&
        index != null &&
        progress.totalChunks > 0) {
      final chunkNumber = index.clamp(0, progress.totalChunks - 1) + 1;
      return '本段 $chunkNumber/${progress.totalChunks}';
    }
    return null;
  }

  static String _titleFor(LearningGenerationTaskSnapshot task) {
    final total = task.progress.totalChunks;
    final completed = task.progress.completedChunks;
    return switch (task.phase) {
      LearningGenerationTaskPhase.preparing => '正在准备学习资料…',
      LearningGenerationTaskPhase.running =>
        total > 0 ? '正在生成学习资料 · $completed/$total 段' : '正在生成学习资料…',
      LearningGenerationTaskPhase.paused => '学习资料生成已暂停',
      LearningGenerationTaskPhase.retryScheduled => '等待自动重试…',
      LearningGenerationTaskPhase.awaitingMerge ||
      LearningGenerationTaskPhase.merging ||
      LearningGenerationTaskPhase.validating => '正在合并并校验学习资料…',
      LearningGenerationTaskPhase.ready => '学习资料已生成，点击确认',
      LearningGenerationTaskPhase.importing => '正在导入学习资料…',
      LearningGenerationTaskPhase.failed => '学习资料生成失败，点击查看',
      LearningGenerationTaskPhase.expired => '生成草稿已过期',
      LearningGenerationTaskPhase.cancelled ||
      LearningGenerationTaskPhase.imported => '',
    };
  }

  static IconData _iconFor(LearningGenerationTaskPhase phase) {
    return switch (phase) {
      LearningGenerationTaskPhase.ready => Icons.check_circle_outline,
      LearningGenerationTaskPhase.paused ||
      LearningGenerationTaskPhase.failed => Icons.pause_circle_outline,
      _ => Icons.auto_awesome_outlined,
    };
  }
}
