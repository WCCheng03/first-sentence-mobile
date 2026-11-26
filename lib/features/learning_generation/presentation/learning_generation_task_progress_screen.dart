import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../application/learning_generation_providers.dart';
import '../application/learning_generation_task_controller.dart';
import '../application/learning_generation_task_providers.dart';
import '../background/learning_generation_task_models.dart';
import '../data/learning_material_generator.dart';
import '../domain/generation_call_counts.dart';
import '../domain/generation_chunk_checkpoint.dart';
import '../domain/generation_failure.dart';
import '../domain/learning_generation_errors.dart';
import '../../local_learning/domain/learning_errors.dart';
import 'learning_generation_issue_text.dart';

/// Detailed view of the one background generation task.
class LearningGenerationTaskProgressScreen extends ConsumerStatefulWidget {
  const LearningGenerationTaskProgressScreen({super.key});

  @override
  ConsumerState<LearningGenerationTaskProgressScreen> createState() =>
      _LearningGenerationTaskProgressScreenState();
}

class _LearningGenerationTaskProgressScreenState
    extends ConsumerState<LearningGenerationTaskProgressScreen> {
  bool _confirmScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      unawaited(
        ref.read(learningGenerationTaskControllerProvider.notifier).bootstrap(),
      );
      _scheduleConfirmationIfReady();
    });
  }

  void _scheduleConfirmationIfReady() {
    final snapshot = ref
        .read(learningGenerationTaskControllerProvider)
        .snapshot;
    if (snapshot?.phase == LearningGenerationTaskPhase.ready) {
      _scheduleConfirmation();
    }
  }

  void _scheduleConfirmation() {
    if (_confirmScheduled) {
      return;
    }
    _confirmScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.pushReplacement('/learning/generate/confirm');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final taskState = ref.watch(learningGenerationTaskControllerProvider);
    final snapshot = taskState.snapshot;
    final tokens = context.tokens;

    ref.listen<LearningGenerationTaskState>(
      learningGenerationTaskControllerProvider,
      (previous, next) {
        if (next.snapshot?.phase == LearningGenerationTaskPhase.ready) {
          _scheduleConfirmation();
        }
      },
    );
    if (snapshot?.phase == LearningGenerationTaskPhase.ready) {
      _scheduleConfirmation();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('生成任务')),
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xxl,
          ),
          children: [
            if (taskState.busy) const LinearProgressIndicator(),
            if (taskState.busy) const SizedBox(height: AppSpacing.md),
            if (snapshot == null)
              _EmptyTaskBody()
            else
              _bodyFor(
                snapshot,
                taskState.failure ?? snapshot.typedFailure,
                taskState.busy,
              ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '原文、分段和模型草稿只保存在本机加密临时文件中；导入成功或取消后会删除。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bodyFor(
    LearningGenerationTaskSnapshot snapshot,
    GenerationFailure? failure,
    bool busy,
  ) {
    return switch (snapshot.phase) {
      LearningGenerationTaskPhase.preparing ||
      LearningGenerationTaskPhase.running => _RunningTaskBody(
        snapshot: snapshot,
        skippedWordCount: snapshot.skippedWords.length,
        onCancel: _confirmCancel,
      ),
      LearningGenerationTaskPhase.awaitingMerge ||
      LearningGenerationTaskPhase.merging ||
      LearningGenerationTaskPhase.validating => _ProcessingTaskBody(
        snapshot: snapshot,
      ),
      LearningGenerationTaskPhase.ready => const Center(
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.xl),
          child: CircularProgressIndicator(),
        ),
      ),
      LearningGenerationTaskPhase.paused ||
      LearningGenerationTaskPhase.retryScheduled => _PausedTaskBody(
        snapshot: snapshot,
        failure: failure,
        skippedWordCount: snapshot.skippedWords.length,
        skippedChunkCount: snapshot.skippedChunks.length,
        retryDisabled: busy,
        onRetryNow: _retryNow,
        onRetrySkipped: _retrySkippedWords,
        onStopAutoRetry: _stopAutoRetry,
        onReplaceModel: _replaceModel,
        onChooseAnotherFile: _chooseAnotherFile,
        onCancel: _confirmCancel,
      ),
      LearningGenerationTaskPhase.failed => _FailedTaskBody(
        failure: failure,
        onRestart: () => context.go('/learning/generate'),
        onCancel: _discardTerminalTask,
      ),
      LearningGenerationTaskPhase.cancelled => _CancelledTaskBody(),
      LearningGenerationTaskPhase.expired => _EmptyTaskBody(
        message: '生成草稿已过期。',
      ),
      LearningGenerationTaskPhase.importing ||
      LearningGenerationTaskPhase.imported => _EmptyTaskBody(
        message: '学习资料正在导入或已经导入。',
      ),
    };
  }

  Future<void> _confirmCancel() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('取消生成任务？'),
        content: const Text('将删除本机加密临时资料和未导入的草稿，此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('继续生成'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认取消'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await ref.read(learningGenerationTaskControllerProvider.notifier).cancel();
    if (mounted) {
      context.go('/learning/data');
    }
  }

  /// The failed body's clear action is a destructive discard: it stops the
  /// background service and deletes the task data exactly like an active-task
  /// cancel. The success screen keeps using completeImportedTask.
  Future<void> _discardTerminalTask() async {
    await ref.read(learningGenerationTaskControllerProvider.notifier).cancel();
    if (mounted) {
      context.go('/learning/data');
    }
  }

  Future<void> _retryNow() async {
    await ref
        .read(learningGenerationTaskControllerProvider.notifier)
        .retryNow();
  }

  /// Backfill replays only skipped units and leaves the ready draft in place,
  /// so it stays distinct from the generic paused-task retry.
  Future<void> _retrySkippedWords() async {
    await ref
        .read(learningGenerationTaskControllerProvider.notifier)
        .retrySkippedWords();
  }

  Future<void> _stopAutoRetry() async {
    await ref
        .read(learningGenerationTaskControllerProvider.notifier)
        .stopAutoRetry();
  }

  void _chooseAnotherFile() {
    context.go('/learning/generate');
  }

  Future<void> _replaceModel() async {
    await context.push('/local-ai/settings');
    if (!mounted) {
      return;
    }
    ref.invalidate(learningGuestLlmProfileProvider);
    final profile = await ref.read(learningGuestLlmProfileProvider.future);
    if (!mounted) {
      return;
    }
    if (profile == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('尚未配置可用的文本模型')));
      return;
    }
    await ref
        .read(learningGenerationTaskControllerProvider.notifier)
        .replaceModelProfile(profile);
  }
}

String _stageLabel(LearningGenerationStage stage) {
  return switch (stage) {
    LearningGenerationStage.extracting => '提取单词',
    LearningGenerationStage.generating => '正在生成',
    LearningGenerationStage.repairing => '正在修复',
    LearningGenerationStage.reviewing => '正在审校',
    LearningGenerationStage.merging => '正在合并',
    LearningGenerationStage.validating => '正在校验',
  };
}

String? _currentChunkLabel(LearningGenerationTaskProgress progress) {
  final index = progress.currentChunkIndex;
  final total = progress.totalChunks;
  if (index == null || total <= 0) {
    return null;
  }
  return '本段 ${index.clamp(0, total - 1) + 1}/$total';
}

String? _callCountsLabel(GenerationCallCounts callCounts) {
  final total = callCounts.total;
  if (total <= 0) {
    return null;
  }
  final fallback = callCounts.countFor(
    GenerationCallCategory.compatibilityFallback,
  );
  return fallback > 0 ? '模型请求 $total 次（含兼容回退 $fallback 次）' : '模型请求 $total 次';
}

String? _wordProgressLabel(
  LearningGenerationTaskProgress progress,
  int skippedWordCount,
) {
  if (progress.totalWords <= 0 && skippedWordCount <= 0) {
    return null;
  }
  return '已完成 ${progress.completedWords} 词 · 跳过 $skippedWordCount 词';
}

class _RunningTaskBody extends StatelessWidget {
  const _RunningTaskBody({
    required this.snapshot,
    required this.skippedWordCount,
    required this.onCancel,
  });

  final LearningGenerationTaskSnapshot snapshot;
  final int skippedWordCount;
  final Future<void> Function() onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final progress = snapshot.progress;
    final total = progress.totalChunks;
    final completed = progress.completedChunks;
    final callCounts = _callCountsLabel(snapshot.callCounts);
    final wordProgress = _wordProgressLabel(progress, skippedWordCount);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('正在后台生成学习资料', style: AppType.title.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '当前模型：${snapshot.model.displayName}',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.lg),
        if (total > 0) ...[
          LinearProgressIndicator(value: completed / total),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '已完成 $completed/$total 段',
            style: AppType.label.copyWith(color: tokens.ink),
          ),
        ] else ...[
          const LinearProgressIndicator(),
          const SizedBox(height: AppSpacing.sm),
          Text('正在读取和分段…', style: AppType.label.copyWith(color: tokens.ink)),
        ],
        if (progress.retryingChunks.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${progress.retryingChunks.length} 段等待自动重试',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (progress.activeChunks > 0) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '并行处理 ${progress.activeChunks} 段',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (wordProgress != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            wordProgress,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (callCounts != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            callCounts,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        Text(
          '可以离开此页或切到系统后台，生成会继续进行。',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.lg),
        OutlinedButton(onPressed: onCancel, child: const Text('取消任务')),
      ],
    );
  }
}

class _ProcessingTaskBody extends StatelessWidget {
  const _ProcessingTaskBody({required this.snapshot});

  final LearningGenerationTaskSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final label = snapshot.phase == LearningGenerationTaskPhase.awaitingMerge
        ? '正在准备合并学习资料…'
        : '正在合并并校验学习资料…';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppType.title.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.md),
        const LinearProgressIndicator(),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '合并和最终校验需要应用处于前台。',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
      ],
    );
  }
}

/// Paused and retry-waiting presentation for the typed failure model.
class _PausedTaskBody extends StatelessWidget {
  const _PausedTaskBody({
    required this.snapshot,
    required this.failure,
    required this.skippedWordCount,
    required this.skippedChunkCount,
    required this.retryDisabled,
    required this.onRetryNow,
    required this.onRetrySkipped,
    required this.onStopAutoRetry,
    required this.onReplaceModel,
    required this.onChooseAnotherFile,
    required this.onCancel,
  });

  final LearningGenerationTaskSnapshot snapshot;
  final GenerationFailure? failure;
  final int skippedWordCount;
  final int skippedChunkCount;
  final bool retryDisabled;
  final Future<void> Function() onRetryNow;
  final Future<void> Function() onRetrySkipped;
  final Future<void> Function() onStopAutoRetry;
  final Future<void> Function() onReplaceModel;
  final VoidCallback onChooseAnotherFile;
  final Future<void> Function() onCancel;

  bool get _waitingForAutoRetry =>
      snapshot.phase == LearningGenerationTaskPhase.retryScheduled &&
      snapshot.progress.nextAutoRetryAt != null;

  bool get _belowGate =>
      failure?.kind == LearningGenerationFailureKind.insufficientGeneratedWords;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final progress = snapshot.progress;
    final isWaiting =
        snapshot.phase == LearningGenerationTaskPhase.retryScheduled;
    final networkBeforeSend =
        failure?.category == GenerationFailureCategory.networkBeforeSend;
    final title = isWaiting
        ? (networkBeforeSend ? '网络中断，等待自动重试…' : '等待自动重试…')
        : '生成已暂停';
    final currentChunk = _currentChunkLabel(progress);
    final callCounts = _callCountsLabel(snapshot.callCounts);
    final wordProgress = _wordProgressLabel(progress, skippedWordCount);
    final retryToken = _retryTokenLabel();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AppType.title.copyWith(
            color: isWaiting ? tokens.amberText : tokens.ink,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          failure?.safeMessage ??
              learningGenerationSafeMessage(
                LearningGenerationFailureKind.unknown,
              ),
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        if (isWaiting) ...[
          const SizedBox(height: AppSpacing.md),
          if (_waitingForAutoRetry) ...[
            _RetryCountdownText(nextAutoRetryAt: progress.nextAutoRetryAt!),
            const SizedBox(height: AppSpacing.xs),
          ],
          Text(
            currentChunk != null
                ? '${_stageLabel(progress.stage)} · $currentChunk'
                : _stageLabel(progress.stage),
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          if (retryToken != null)
            Text(
              retryToken,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
        ],
        if (callCounts != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            callCounts,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (wordProgress != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            wordProgress,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (_belowGate) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '$skippedWordCount 个词、$skippedChunkCount 段未纳入资料包；'
            '已生成的词会保留。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Text(
          '已完成 ${progress.completedChunks}/${progress.totalChunks} 段；重试后会从失败分段继续。',
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.lg),
        ..._actions(context),
        const SizedBox(height: AppSpacing.sm),
        TextButton(onPressed: onCancel, child: const Text('取消任务')),
      ],
    );
  }

  String? _retryTokenLabel() {
    // The real automatic-retry state lives in the persisted progress, not in
    // the display-only failedChunkIndices set.
    final indices = snapshot.progress.retryingChunks;
    if (indices.isEmpty) {
      return null;
    }
    final index = indices.reduce((left, right) => left < right ? left : right);
    GenerationChunkCheckpoint? checkpoint;
    for (final candidate in snapshot.chunkCheckpoints) {
      if (candidate.index == index) {
        checkpoint = candidate;
        break;
      }
    }
    if (checkpoint == null) {
      return null;
    }
    // The two-stage pipeline counts retries per word (segment level for the
    // extraction call); the chunk-level counter only holds legacy snapshots.
    final used = checkpoint.pendingNetworkAutoRetriesUsed;
    if (used <= 0) {
      return null;
    }
    final budget = snapshot.retryPolicy.maxNetworkAutoRetriesPerChunk;
    return '自动重试 $used/$budget 次';
  }

  /// Distinct `viewIssues` action: shows the validation details without
  /// offering a paid model call as the primary next step.
  void _showIssueDetails(BuildContext context) {
    final checkpoint = _failedCheckpoint();
    final issues = failure?.issues.isNotEmpty == true
        ? failure!.issues
        : (checkpoint?.failure?.issues.isNotEmpty == true
              ? checkpoint!.failure!.issues
              : snapshot.failureIssues);
    final safeMessage =
        failure?.safeMessage ??
        learningGenerationSafeMessage(LearningGenerationFailureKind.unknown);
    final contextLabel = _issueContextLabel(checkpoint);
    final attemptLabel = _issueAttemptLabel(checkpoint);
    final copyText = learningIssueDetailsText(
      safeMessage: safeMessage,
      context: [contextLabel, ?attemptLabel].join(' · '),
      issues: issues,
    );

    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return _IssueDetailsSheet(
          safeMessage: safeMessage,
          contextLabel: contextLabel,
          attemptLabel: attemptLabel,
          issues: issues,
          copyText: copyText,
        );
      },
    );
  }

  GenerationChunkCheckpoint? _failedCheckpoint() {
    final failedIndex =
        failure?.chunkIndex ??
        (snapshot.failedChunkIndices.isEmpty
            ? null
            : snapshot.failedChunkIndices.reduce(
                (left, right) => left < right ? left : right,
              ));
    if (failedIndex == null) {
      return null;
    }
    for (final checkpoint in snapshot.chunkCheckpoints) {
      if (checkpoint.index == failedIndex) {
        return checkpoint;
      }
    }
    return null;
  }

  String _issueContextLabel(GenerationChunkCheckpoint? checkpoint) {
    final progress = snapshot.progress;
    final stage = _stageLabel(progress.stage);
    final chunkLabel = _currentChunkLabel(progress);
    return <String>[stage, if (chunkLabel != null) chunkLabel].join(' · ');
  }

  String? _issueAttemptLabel(GenerationChunkCheckpoint? checkpoint) {
    if (checkpoint == null) {
      return null;
    }
    return learningIssueAttemptLabel(
      generationAttempts: checkpoint.generationAttempts,
      reviewAttempts: checkpoint.reviewAttempts,
      repairAttempts: checkpoint.repairAttempts,
    );
  }

  List<Widget> _actions(BuildContext context) {
    final isWaiting =
        snapshot.phase == LearningGenerationTaskPhase.retryScheduled;
    if (_belowGate && !isWaiting) {
      return [
        FilledButton.icon(
          key: const Key('retry-skipped-words'),
          onPressed: retryDisabled ? null : onRetrySkipped,
          icon: const Icon(Icons.auto_fix_high_outlined),
          label: const Text('重新生成跳过词'),
        ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          onPressed: onReplaceModel,
          icon: const Icon(Icons.tune_outlined),
          label: const Text('更换模型'),
        ),
      ];
    }
    final action = failure?.action ?? GenerationFailureAction.retryNow;
    if (isWaiting) {
      return [
        FilledButton.icon(
          onPressed: onRetryNow,
          icon: const Icon(Icons.play_arrow_outlined),
          label: const Text('立即重试'),
        ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          onPressed: onStopAutoRetry,
          icon: const Icon(Icons.pause_circle_outline),
          label: const Text('停止自动重试'),
        ),
      ];
    }
    return switch (action) {
      GenerationFailureAction.changeModel => [
        FilledButton.icon(
          onPressed: onReplaceModel,
          icon: const Icon(Icons.tune_outlined),
          label: const Text('更换模型'),
        ),
        _secondaryRetryAction(),
      ],
      GenerationFailureAction.openSettings => [
        FilledButton.icon(
          onPressed: onReplaceModel,
          icon: const Icon(Icons.tune_outlined),
          label: const Text('打开 AI 设置'),
        ),
        _secondaryRetryAction(),
      ],
      GenerationFailureAction.chooseAnotherFile => [
        FilledButton.icon(
          onPressed: onChooseAnotherFile,
          icon: const Icon(Icons.description_outlined),
          label: const Text('重新选择文件'),
        ),
      ],
      GenerationFailureAction.viewIssues => [
        FilledButton.icon(
          onPressed: () => _showIssueDetails(context),
          icon: const Icon(Icons.fact_check_outlined),
          label: const Text('查看问题'),
        ),
        _secondaryRetryAction(),
      ],
      GenerationFailureAction.retryNow ||
      GenerationFailureAction.waitAndRetry ||
      GenerationFailureAction.none => [
        FilledButton.icon(
          onPressed: onRetryNow,
          icon: const Icon(Icons.play_arrow_outlined),
          label: const Text('立即重试'),
        ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          onPressed: onReplaceModel,
          icon: const Icon(Icons.tune_outlined),
          label: const Text('更换模型'),
        ),
      ],
    };
  }

  /// Manual retry stays reachable from every paused failure. The primary
  /// action follows the failure's recommendation (查看问题 for malformed
  /// output, 更换模型 for credentials), but a paid model retry must never
  /// become unreachable: once the repair budget is exhausted, retrying is
  /// the only way a paused task can make progress again.
  Widget _secondaryRetryAction() {
    return OutlinedButton.icon(
      onPressed: onRetryNow,
      icon: const Icon(Icons.play_arrow_outlined),
      label: const Text('立即重试'),
    );
  }
}

/// Live countdown for the pending automatic retry; the retry token itself is
/// shown separately and no source text or provider payload is displayed.
class _RetryCountdownText extends StatefulWidget {
  const _RetryCountdownText({required this.nextAutoRetryAt});

  final DateTime nextAutoRetryAt;

  @override
  State<_RetryCountdownText> createState() => _RetryCountdownTextState();
}

class _IssueDetailsSheet extends StatelessWidget {
  const _IssueDetailsSheet({
    required this.safeMessage,
    required this.contextLabel,
    required this.attemptLabel,
    required this.issues,
    required this.copyText,
  });

  final String safeMessage;
  final String contextLabel;
  final String? attemptLabel;
  final List<LearningValidationError> issues;
  final String copyText;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '本地校验发现问题',
                style: AppType.title.copyWith(color: tokens.ink),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                safeMessage,
                style: AppType.body.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                contextLabel,
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              if (attemptLabel != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  attemptLabel!,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              if (issues.isEmpty)
                Flexible(
                  child: Text(
                    '这条旧任务没有保存逐项校验详情。',
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: issues.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (context, index) {
                      final issue = issues[index];
                      return _IssueCard(issue: issue, index: index);
                    },
                  ),
                ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  if (issues.isNotEmpty) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _copy(context),
                        icon: const Icon(Icons.copy_all_outlined),
                        label: const Text('复制详情'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('知道了'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: copyText));
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('问题详情已复制')));
  }
}

class _IssueCard extends StatelessWidget {
  const _IssueCard({required this.issue, required this.index});

  final LearningValidationError issue;
  final int index;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.paperMuted,
        border: Border.all(color: tokens.line),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '问题 ${index + 1} · ${readableLearningIssueLocation(issue.path)}',
              style: AppType.label.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              issue.message,
              style: AppType.body.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.xs),
            SelectableText(
              issue.path,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

class _RetryCountdownTextState extends State<_RetryCountdownText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final remaining = widget.nextAutoRetryAt.difference(DateTime.now().toUtc());
    final seconds = remaining.inMilliseconds <= 0
        ? 0
        : (remaining.inMilliseconds / 1000).ceil();
    final text = seconds <= 0 ? '正在自动重试…' : '$seconds 秒后自动重试';
    return Text(text, style: AppType.label.copyWith(color: tokens.amberText));
  }
}

class _FailedTaskBody extends StatelessWidget {
  const _FailedTaskBody({
    required this.failure,
    required this.onRestart,
    required this.onCancel,
  });

  final GenerationFailure? failure;
  final VoidCallback onRestart;
  final Future<void> Function() onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('学习资料生成失败', style: AppType.title.copyWith(color: tokens.redText)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          failure?.safeMessage ??
              learningGenerationSafeMessage(
                LearningGenerationFailureKind.unknown,
              ),
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.lg),
        FilledButton(onPressed: onRestart, child: const Text('重新选择文件')),
        const SizedBox(height: AppSpacing.sm),
        TextButton(onPressed: onCancel, child: const Text('清除任务')),
      ],
    );
  }
}

class _CancelledTaskBody extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('生成已取消', style: AppType.title.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '本次生成已停止，临时资料已删除。',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.lg),
        FilledButton(
          onPressed: () => context.go('/learning/generate'),
          child: const Text('重新选择文件'),
        ),
      ],
    );
  }
}

class _EmptyTaskBody extends StatelessWidget {
  const _EmptyTaskBody({this.message = '当前没有后台生成任务。'});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('生成任务', style: AppType.title.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        Text(message, style: AppType.body.copyWith(color: tokens.inkSoft)),
        const SizedBox(height: AppSpacing.lg),
        FilledButton(
          onPressed: () => context.go('/learning/generate'),
          child: const Text('选择文件生成'),
        ),
      ],
    );
  }
}
