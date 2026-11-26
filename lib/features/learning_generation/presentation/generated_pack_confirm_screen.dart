import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/destructive_action.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../domain/learning_generation_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../application/learning_generation_controller.dart';
import '../domain/learning_validation_paths.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../application/learning_generation_providers.dart';
import '../application/learning_generation_task_providers.dart';
import 'learning_generation_issue_text.dart';
import 'widgets/generated_pack_summary.dart';
import 'widgets/generated_word_list.dart';
import 'widgets/word_editor_sheet.dart';
import 'widgets/pack_metadata_sheet.dart';
import 'widgets/generated_pack_import_conflict_sheet.dart';
import 'widgets/generated_pack_review_diff_sheet.dart';
import 'widgets/generated_skipped_units_sheet.dart';

/// Saves the encrypted draft and leaves the confirm page without discarding
/// it. A failed save never exits silently: the user chooses between retrying
/// the save and explicitly discarding the draft.
Future<void> _leaveConfirmFlow(
  BuildContext context,
  WidgetRef ref,
  LearningGenerationController controller,
) async {
  Future<void> navigate() async {
    if (context.mounted) {
      context.go('/learning/generate');
    }
  }

  while (true) {
    try {
      await controller.flushDraft();
    } catch (_) {
      if (!context.mounted) {
        return;
      }
      final discard = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('草稿保存失败'),
          content: const Text('最近的修改可能没有保存。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('重试保存'),
            ),
            FilledButton(
              style: destructiveFilledButtonStyle(dialogContext),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('放弃草稿'),
            ),
          ],
        ),
      );
      if (discard != true) {
        if (discard == null) {
          return;
        }
        if (!context.mounted) {
          return;
        }
        if (!await _discardDraftDestructively(context, ref, controller)) {
          // Back on the failure choice loop so the user can retry the save.
          continue;
        }
        await navigate();
        return;
      }
      continue;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('草稿已保存')));
    }
    await navigate();
    return;
  }
}

/// Second confirmation for the destructive draft discard. The persisted
/// encrypted task (source, chunks and model results) is deleted through the
/// task controller's discard path; returns false when the user backs out.
Future<bool> _discardDraftDestructively(
  BuildContext context,
  WidgetRef ref,
  LearningGenerationController controller,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: const Text('放弃草稿？'),
      content: const Text('将删除原文、分段和模型结果，此操作不可恢复。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: destructiveFilledButtonStyle(dialogContext),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('确认放弃'),
        ),
      ],
    ),
  );
  if (confirmed != true) {
    return false;
  }
  try {
    await ref
        .read(learningGenerationTaskControllerProvider.notifier)
        .discardActiveTask();
  } catch (_) {
    // The foreground discard below still resets the visible draft.
  }
  try {
    await controller.discard();
  } catch (_) {
    // The encrypted task state is already destructive-discard; leave anyway.
  }
  return true;
}

/// A2 confirmation page: review the generated pack, edit metadata and start
/// the import flow. Word/question editing lands with the word editor.
class GeneratedPackConfirmScreen extends ConsumerWidget {
  const GeneratedPackConfirmScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(learningGenerationControllerProvider);
    final controller = ref.read(learningGenerationControllerProvider.notifier);
    final file = state.draft?.file;

    ref.listen<LearningGenerationState>(learningGenerationControllerProvider, (
      previous,
      next,
    ) {
      final previousPhase = previous?.phase;
      if (next.phase == previousPhase) {
        return;
      }
      if (next.phase == LearningGenerationPhase.success) {
        // Hand over to the success screen immediately; it owns the next
        // step and calls controller.discard() only when the user leaves it.
        context.go('/learning/generate/success');
      } else if (next.phase == LearningGenerationPhase.failed &&
          next.failure != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(learningGenerationSafeMessage(next.failure!))),
        );
      }
    });

    return PopScope(
      key: const Key('generated-pack-pop-scope'),
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        await _leaveConfirmFlow(context, ref, controller);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('确认学习资料'),
          leading: BackButton(
            onPressed: () => _leaveConfirmFlow(context, ref, controller),
          ),
          actions: [
            IconButton(
              tooltip: '更多',
              icon: const Icon(Icons.more_vert),
              onPressed: file == null
                  ? null
                  : () => _openMetadata(context, controller, file),
            ),
          ],
        ),
        body: file == null
            ? _EmptyBody()
            : _ConfirmBody(state: state, file: file, controller: controller),
      ),
    );
  }
}

Future<void> _openMetadata(
  BuildContext context,
  LearningGenerationController controller,
  LearningContentFile file,
) async {
  final edit = await PackMetadataSheet.show(context, file);
  if (edit == null) {
    return;
  }
  controller.updatePackMetadata(
    title: edit.title,
    description: edit.description.isEmpty ? null : edit.description,
    language: edit.language,
    sourceFileName: edit.sourceFileName,
  );
}

class _EmptyBody extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '没有可确认的生成结果',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.lg),
          OutlinedButton(
            onPressed: () => context.go('/learning/generate'),
            child: const Text('重新选择文件'),
          ),
        ],
      ),
    );
  }
}

class _ConfirmBody extends ConsumerStatefulWidget {
  const _ConfirmBody({
    required this.state,
    required this.file,
    required this.controller,
  });

  final LearningGenerationState state;
  final LearningContentFile file;
  final LearningGenerationController controller;

  @override
  ConsumerState<_ConfirmBody> createState() => _ConfirmBodyState();
}

class _ConfirmBodyState extends ConsumerState<_ConfirmBody> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _rowKeys = {};
  int? _reReviewWordIndex;

  static const double _estimatedRowExtent = 88;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  GlobalKey _rowKeyFor(String wordId) =>
      _rowKeys.putIfAbsent(wordId, GlobalKey.new);

  LearningPack get _pack => widget.file.packs.single;

  /// Word IDs referenced by validation error paths, e.g.
  /// `packs[0].words[3].questions[0]`.
  Set<String> _errorWordIds(List<LearningValidationError> issues) {
    return errorWordIdsFor(issues, _pack.words);
  }

  String? _wordIdForIssue(LearningValidationError issue) {
    final index = wordIndexFromPath(issue.path);
    final words = _pack.words;
    if (index == null || index < 0 || index >= words.length) {
      return null;
    }
    return words[index].id;
  }

  void _jumpToWord(String wordId) {
    final index = _pack.words.indexWhere((word) => word.id == wordId);
    if (index < 0) {
      return;
    }
    final rowContext = _rowKeyFor(wordId).currentContext;
    if (rowContext != null) {
      Scrollable.ensureVisible(
        rowContext,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
      return;
    }
    final position = _scrollController.position;
    final target = (index * _estimatedRowExtent).clamp(
      0.0,
      position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  /// Runs the import; when conflicts appear, collects the pack choices in the
  /// conflict sheet and re-runs the import with them.
  Future<void> _import() async {
    final controller = ref.read(learningGenerationControllerProvider.notifier);
    await controller.confirmImport();
    if (!mounted) {
      return;
    }
    final state = ref.read(learningGenerationControllerProvider);
    if (state.phase != LearningGenerationPhase.awaitingImportConflicts ||
        state.conflictPreview == null) {
      return;
    }
    final choices = await GeneratedPackImportConflictSheet.show(
      context,
      state.conflictPreview!,
      // Same export-first safety hatch as the file-import preview: the sheet
      // offers it inside the reset-and-replace confirmation dialog.
      exportPackForSafety: (packId) async {
        await ref.read(contentImportProvider.notifier).exportPacksForSafety([
          packId,
        ]);
        return true;
      },
      exportBackup: () async {
        await ref.read(backupRestoreProvider.notifier).exportBackup();
        return !ref.read(backupRestoreProvider).hasError;
      },
    );
    if (choices == null) {
      controller.dismissImportConflicts();
      return;
    }
    if (!mounted) {
      return;
    }
    for (final entry in choices.entries) {
      controller.chooseImportConflict(entry.key, entry.value);
    }
    await controller.confirmImport();
  }

  void _showIssues() {
    final issues = widget.state.validationIssues;
    final copyText = learningIssueDetailsText(
      safeMessage: '本地校验未通过 · ${issues.length} 个错误',
      issues: issues,
    );
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.md,
                    AppSpacing.sm,
                    AppSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '本地校验未通过 · ${issues.length} 个错误',
                          style: AppType.headline.copyWith(
                            color: context.tokens.ink,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: issues.isEmpty
                            ? null
                            : () => _copyIssues(sheetContext, copyText),
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: const Text('复制全部问题'),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: issues.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final issue = issues[index];
                      return ListTile(
                        title: Text(issue.message),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(readableLearningIssueLocation(issue.path)),
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              issue.path,
                              style: AppType.caption.copyWith(
                                color: context.tokens.inkSoft,
                              ),
                            ),
                          ],
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          final wordId = _wordIdForIssue(issue);
                          if (wordId != null) {
                            _jumpToWord(wordId);
                          }
                        },
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: FilledButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('知道了'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _copyIssues(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('问题详情已复制')));
  }

  Future<void> _showWordPanel(LearningWord word) async {
    final index = _pack.words.indexWhere((item) => item.id == word.id);
    final excerpt = widget.controller.sourceExcerptForWord(word.id);
    final result = await WordEditorSheet.show(
      context,
      word: word,
      sourceExcerpt: excerpt ?? '',
    );
    if (!mounted || index < 0) {
      return;
    }
    switch (result) {
      case WordEditorSaved(word: final saved):
        widget.controller.updateWord(index, saved);
      case WordEditorDeleted():
        widget.controller.deleteWord(index);
      case WordEditorReReviewRequested():
        _reReviewWordIndex = index;
        widget.controller.reReviewWord(index);
      case WordEditorCancelled():
        break;
    }
  }

  void _retryReReview() {
    final index = _reReviewWordIndex;
    if (index != null) {
      widget.controller.reReviewWord(index);
    }
  }

  void _showSkippedUnits() {
    final draft = widget.state.draft;
    if (draft == null) {
      return;
    }
    GeneratedSkippedUnitsSheet.show(
      context,
      words: draft.skippedWords,
      chunks: draft.skippedChunks,
    );
  }

  /// Backfill is a separate model call, so it repeats the compact cost
  /// confirmation used by re-review. The visible draft is never removed: the
  /// task controller keeps the ready file until a new ready snapshot arrives.
  Future<void> _requestSkippedBackfill() async {
    final skippedWordCount = widget.state.draft?.skippedWords.length ?? 0;
    final skippedChunkCount = widget.state.draft?.skippedChunks.length ?? 0;
    if ((skippedWordCount == 0 && skippedChunkCount == 0) ||
        ref.read(learningGenerationTaskControllerProvider).busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('补生成跳过的词？'),
        content: Text(
          '将再次调用模型生成跳过的 '
          '${_backfillTargetLabel(skippedWordCount, skippedChunkCount)}，可能产生费用；'
          '已生成的词会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('重新生成'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final started = await ref
        .read(learningGenerationTaskControllerProvider.notifier)
        .retrySkippedWords();
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(started ? '已开始补生成' : '暂时无法补生成')));
  }

  static String _backfillTargetLabel(int wordCount, int chunkCount) {
    final parts = <String>[
      if (wordCount > 0) '$wordCount 个词',
      if (chunkCount > 0) '$chunkCount 段',
    ];
    return parts.join('和');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = widget.state;
    final taskBusy = ref.watch(learningGenerationTaskControllerProvider).busy;
    final pack = _pack;
    final words = pack.words;
    final corruptNotice = state.draftRestoredFromBackup;
    final errorWordIds = _errorWordIds(state.validationIssues);
    final noticeWordIds = {
      for (final notice in state.draft!.notices) notice.wordId,
    };

    return Column(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  0,
                ),
                child: GeneratedPackSummary(
                  file: widget.file,
                  reviewChangedCount: state.reviewChangedCount,
                  onEdit: () =>
                      _openMetadata(context, widget.controller, widget.file),
                  onViewDiffs: () => GeneratedPackReviewDiffSheet.show(
                    context,
                    diffs: state.reviewDiffs,
                  ),
                  skippedWordCount: state.draft?.skippedWords.length ?? 0,
                  skippedChunkCount: state.draft?.skippedChunks.length ?? 0,
                  onViewSkipped: _showSkippedUnits,
                  onRetrySkipped: _requestSkippedBackfill,
                  retrySkippedDisabled: taskBusy,
                ),
              ),
              if (corruptNotice)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.sm,
                    AppSpacing.lg,
                    0,
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: tokens.amber.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: tokens.amber.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.restore_outlined,
                          size: 18,
                          color: tokens.amber,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '工作草稿损坏，已恢复为最近的有效版本。',
                            style: AppType.caption.copyWith(color: tokens.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (state.draftFailure != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.sm,
                    AppSpacing.lg,
                    0,
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: tokens.red.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: tokens.red.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.error_outline, size: 18, color: tokens.red),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '重新校对失败：'
                            '${learningGenerationSafeMessage(state.draftFailure!)}',
                            style: AppType.label.copyWith(color: tokens.ink),
                          ),
                        ),
                        TextButton(
                          key: const Key('retry-re-review'),
                          onPressed: _retryReReview,
                          child: const Text('重试校对'),
                        ),
                      ],
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.sm,
                  AppSpacing.lg,
                  0,
                ),
                child: Text(
                  '再次生成同一文件会新增资料包；相同义项会共享学习进度。',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ),
              Expanded(
                child: GeneratedWordList(
                  words: words,
                  errorWordIds: errorWordIds,
                  noticeWordIds: noticeWordIds,
                  onTap: _showWordPanel,
                  scrollController: _scrollController,
                  rowKeys: _rowKeys,
                ),
              ),
            ],
          ),
        ),
        _ImportBar(state: state, onShowIssues: _showIssues, onImport: _import),
      ],
    );
  }
}

class _ImportBar extends StatelessWidget {
  const _ImportBar({
    required this.state,
    required this.onShowIssues,
    required this.onImport,
  });

  final LearningGenerationState state;
  final VoidCallback onShowIssues;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final issues = state.validationIssues;
    final canImport = state.canImport;
    // A recovered import failure keeps the draft importable and says so.
    final importFailure =
        state.phase == LearningGenerationPhase.ready &&
        state.failure == LearningGenerationFailureKind.importFailed;
    final importLabel = importFailure ? '重试导入' : '确认导入';
    return Container(
      decoration: BoxDecoration(
        color: tokens.paper,
        border: Border(top: BorderSide(color: tokens.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          issues.isEmpty && !importFailure
                              ? Icons.check_circle
                              : Icons.error,
                          size: 18,
                          color: issues.isEmpty && !importFailure
                              ? tokens.green
                              : tokens.red,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(
                            issues.isEmpty
                                ? (importFailure ? '学习资料导入失败，资料已保留' : '本地校验通过')
                                : '本地校验未通过 · ${issues.length} 个错误',
                            style: AppType.label.copyWith(color: tokens.ink),
                          ),
                        ),
                      ],
                    ),
                    if (issues.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: onShowIssues,
                          child: const Text('查看问题'),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              FilledButton(
                onPressed: canImport ? onImport : null,
                child: Text(
                  state.busy && state.phase == LearningGenerationPhase.importing
                      ? '正在导入…'
                      : importLabel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
