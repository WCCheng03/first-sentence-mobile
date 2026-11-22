import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../application/learning_library_controller.dart';
import '../application/local_learning_providers.dart';
import '../data/learning_library_repository.dart';

/// Picks, previews, resolves conflicts for, and commits one learning-content
/// file without selecting the imported materials for the current plan.
class ResourceMaterialImportScreen extends ConsumerStatefulWidget {
  const ResourceMaterialImportScreen({super.key});

  @override
  ConsumerState<ResourceMaterialImportScreen> createState() =>
      _ResourceMaterialImportScreenState();
}

class _ResourceMaterialImportScreenState
    extends ConsumerState<ResourceMaterialImportScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(contentImportProvider.notifier).reset();
      }
    });
  }

  Future<void> _pick() {
    return ref.read(contentImportProvider.notifier).pickAndPreview();
  }

  Future<void> _confirm() {
    return ref.read(contentImportProvider.notifier).confirmImport();
  }

  void _complete() {
    ref.read(contentImportProvider.notifier).reset();
    // Keep the caller's stack: an edge swipe after completion must
    // return to where the user came from, not exit the app. go() would
    // collapse the stack onto a standalone route outside the shell's
    // exit guard.
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(contentImportProvider);
    final preview = state.preview;
    final tokens = context.tokens;

    return Scaffold(
      appBar: AppBar(title: const Text('导入学习资料')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xxl,
          ),
          children: [
            Text('从本机导入资源素材', style: AppType.title.copyWith(color: tokens.ink)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '选择一份学习资料 JSON 或 SQLite 文件（.json / .db / .sqlite）。'
              '导入前会先显示内容和冲突，确认后才会写入本机。',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (state.success)
              _ImportSuccess(
                result:
                    state.importResult ??
                    ContentImportResult(
                      appliedPackIds: const [],
                      noOpPackIds: const [],
                      skippedPackIds: const [],
                    ),
                onComplete: _complete,
              )
            else ...[
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('pick-resource-material-file'),
                  onPressed: state.busy ? null : _pick,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(
                    state.phase == ContentImportPhase.loading
                        ? '正在读取学习资料…'
                        : preview == null
                        ? '选择学习资料文件'
                        : '重新选择学习资料文件',
                  ),
                ),
              ),
              if (state.loading) ...[
                const SizedBox(height: AppSpacing.md),
                const LinearProgressIndicator(
                  key: Key('resource-material-import-loading'),
                ),
              ],
              if (state.hasError) ...[
                const SizedBox(height: AppSpacing.md),
                _ImportError(
                  message: state.errorMessage ?? '无法读取所选学习资料。',
                  onRetry: () {
                    ref.read(contentImportProvider.notifier).reset();
                  },
                ),
              ],
              if (preview != null) ...[
                const SizedBox(height: AppSpacing.lg),
                _PreviewCard(preview: preview),
                if (state.conflicts.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.md),
                  _ConflictCard(
                    state: state,
                    onChoice: (packId, choice) => ref
                        .read(contentImportProvider.notifier)
                        .chooseConflict(packId, choice),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                AppCard(
                  muted: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline, size: 18, color: tokens.inkSoft),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '导入后不会自动加入当前学习计划，可稍后在计划中勾选。',
                          style: AppType.caption.copyWith(
                            color: tokens.inkSoft,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                FilledButton.icon(
                  key: const Key('confirm-resource-material-import'),
                  onPressed: state.canImport && !state.busy ? _confirm : null,
                  icon: state.loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_done_outlined),
                  label: Text(state.loading ? '正在导入…' : '确认导入'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.preview});

  final ContentImportPreview preview;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      key: const Key('resource-material-import-preview'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('导入预览', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.md),
          for (final pack in preview.packs) ...[
            Text(
              pack.title,
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              pack.language.name,
              style: AppType.label.copyWith(color: tokens.inkSoft),
            ),
            Text(
              '${pack.words.length} 个词 · '
              '${pack.words.fold<int>(0, (total, word) => total + word.questions.length)} 道题',
              style: AppType.caption.copyWith(
                color: tokens.inkSoft,
                fontFeatures: AppType.numeric,
              ),
            ),
            if (pack != preview.packs.last)
              const Divider(height: AppSpacing.xl),
          ],
        ],
      ),
    );
  }
}

class _ConflictCard extends StatelessWidget {
  const _ConflictCard({required this.state, required this.onChoice});

  final ContentImportState state;
  final void Function(String, PackConflictChoice) onChoice;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      spineColor: tokens.amber,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '发现 ${state.conflicts.length} 个导入冲突',
            style: AppType.headline.copyWith(color: tokens.ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '每份冲突素材都需要选择一个处理方式后才能继续。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          for (final conflict in state.conflicts) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              conflict.pack.title,
              style: AppType.label.copyWith(color: tokens.ink),
            ),
            Text(
              conflict.hasProgress ? '这份素材已有学习进度，替换前需要明确重置。' : '本机已有相同素材编号。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            RadioGroup<PackConflictChoice>(
              groupValue: state.decisions[conflict.pack.id],
              onChanged: (choice) {
                if (state.busy || choice == null) return;
                onChoice(conflict.pack.id, choice);
              },
              child: Column(
                children: [
                  for (final choice in conflict.allowedChoices)
                    RadioListTile<PackConflictChoice>(
                      key: Key(
                        'import-conflict-${conflict.pack.id}-${choice.name}',
                      ),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: choice,
                      title: Text(_conflictChoiceLabel(choice)),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _conflictChoiceLabel(PackConflictChoice choice) {
  return switch (choice) {
    PackConflictChoice.replace => '替换本机素材',
    PackConflictChoice.resetAndReplace => '重置进度并替换',
    PackConflictChoice.keepBoth => '保留两者',
    PackConflictChoice.skip => '跳过这份素材',
  };
}

class _ImportError extends StatelessWidget {
  const _ImportError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      muted: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '无法导入学习资料',
            style: AppType.headline.copyWith(color: tokens.redText),
          ),
          const SizedBox(height: AppSpacing.xs),
          SelectableText(
            message,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton(
            key: const Key('retry-resource-material-import'),
            onPressed: onRetry,
            child: const Text('重新选择'),
          ),
        ],
      ),
    );
  }
}

class _ImportSuccess extends StatelessWidget {
  const _ImportSuccess({required this.result, required this.onComplete});

  final ContentImportResult result;
  final VoidCallback onComplete;

  String get _title {
    if (result.appliedCount > 0) {
      return '已添加 ${result.appliedCount} 份资源素材';
    }
    if (result.noOpCount > 0) {
      return '资源素材没有变化';
    }
    if (result.skippedCount > 0) {
      return '已跳过所选资源素材';
    }
    return '没有导入资源素材';
  }

  String get _description {
    if (result.appliedCount > 0) {
      final extras = [
        if (result.noOpCount > 0) '${result.noOpCount} 份相同内容未变化',
        if (result.skippedCount > 0) '${result.skippedCount} 份已跳过',
      ];
      if (extras.isEmpty) {
        return '资源素材已保存在本机。它不会自动加入当前学习计划。';
      }
      return '资源素材已保存在本机；${extras.join('，')}。'
          '它不会自动加入当前学习计划。';
    }
    if (result.skippedCount > 0 && result.noOpCount > 0) {
      return '${result.noOpCount} 份相同内容未变化，'
          '另有 ${result.skippedCount} 份被跳过；本机内容没有变化。';
    }
    if (result.skippedCount > 0) {
      return '你选择跳过了所选资源素材，本机内容没有变化。';
    }
    if (result.noOpCount > 0) {
      return '本机已有相同内容，无需重复导入。';
    }
    return '本机内容没有变化。';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      key: const Key('resource-material-import-success'),
      spineColor: tokens.green,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.check_circle, color: tokens.green, size: 34),
          const SizedBox(height: AppSpacing.sm),
          Text(_title, style: AppType.title.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _description,
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('complete-resource-material-import'),
              onPressed: onComplete,
              child: const Text('完成'),
            ),
          ),
        ],
      ),
    );
  }
}
