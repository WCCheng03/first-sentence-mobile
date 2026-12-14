import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../../learning_generation/application/learning_generation_task_providers.dart';
import '../../learning_generation/presentation/widgets/learning_generation_task_banner.dart';
import '../../../core/db/app_database_provider.dart';
import '../application/local_learning_providers.dart';
import '../data/learning_reset_notice.dart'
    show consumeLearningV3ResetNotice, hasLearningV3ResetNotice;
import '../data/learning_library_repository.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import 'widgets/add_resource_material_sheet.dart';

/// Local-first data management for resource materials and unified
/// configuration transfer.
class LearningDataScreen extends ConsumerStatefulWidget {
  const LearningDataScreen({super.key});

  @override
  ConsumerState<LearningDataScreen> createState() => _LearningDataScreenState();
}

class _LearningDataScreenState extends ConsumerState<LearningDataScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showResetNoticeOnce();
      if (ref.read(learningGenerationBackgroundEnabledProvider)) {
        unawaited(
          ref
              .read(learningGenerationTaskControllerProvider.notifier)
              .bootstrap(),
        );
      }
    });
  }

  /// Displays the schema v10 upgrade's one-time reset notice, then consumes it
  /// so it is never shown again. A brand-new install has no notice.
  Future<void> _showResetNoticeOnce() async {
    final database = ref.read(appDatabaseProvider);
    if (!await hasLearningV3ResetNotice(database)) {
      return;
    }
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('学习数据已重置，请重新导入资料')));
    await consumeLearningV3ResetNotice(database);
  }

  Future<void> _confirmDeleteSource(ResourceMaterialSummary pack) async {
    if (_busy) {
      return;
    }

    SourceDeletionImpact impact;
    setState(() => _busy = true);
    try {
      impact = await ref
          .read(libraryRepositoryProvider)
          .sourceDeletionImpact(pack.id);
    } on Object catch (error) {
      if (mounted) _showError(learningErrorCopy(error));
      return;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
    if (!mounted) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除“${pack.title}”？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('删除后，当前计划会按剩余资源素材重新计算匹配范围。'),
            if (pack.isBuiltin) ...[
              const SizedBox(height: 8),
              const Text('这是内置资料。删除后可在本页点击“恢复内置资源”重新安装。'),
            ],
            const SizedBox(height: 12),
            Text(
              '影响来源：${impact.sourceCount} 个',
              key: const Key('delete-source-impact-source-count'),
            ),
            Text(
              '合并词：${impact.canonicalWordCount} 个；'
              '删除后保留 ${impact.sharedWordCount} 个共享词，'
              '移除 ${impact.exclusiveWordCount} 个独有词。',
              key: const Key('delete-source-impact-canonical-words'),
            ),
            Text(
              impact.sharedWordCount == 0
                  ? '共享来源：没有其他来源提供这些词。'
                  : '共享来源：${impact.otherSourceCount} 个其他来源仍提供 '
                        '${impact.sharedWordCount} 个共享词。',
              key: const Key('delete-source-impact-shared-sources'),
            ),
            Text(
              impact.hasCurrentPlan
                  ? '当前计划：匹配 ${impact.matchingWordCount} 个；'
                        '删除后保留 ${impact.matchingWordsRetained} 个，'
                        '移除 ${impact.matchingWordsRemoved} 个。'
                  : '当前计划：暂无计划；删除后仍不会创建默认计划。',
              key: const Key('delete-source-impact-current-plan'),
            ),
            if (impact.sharedExternalPackIds.isNotEmpty)
              Text(
                '同一外部文件的另外 ${impact.sharedExternalPackIds.length} 个'
                '资料包将一并删除。',
                key: const Key('delete-source-impact-shared-file'),
              ),
            const SizedBox(height: 12),
            const Text(
              '已有的复习和答题历史会保留，之后重新导入同一资料仍可继续使用。'
              '此操作不可撤销。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }

    setState(() => _busy = true);
    try {
      await ref.read(libraryRepositoryProvider).deleteSource(pack.id);
      if (!mounted) {
        return;
      }
      ref.invalidate(dismissedBundledResourceIdsProvider);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('资源素材已删除')));
    } on Object catch (error) {
      if (mounted) _showError(learningErrorCopy(error));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _restoreBuiltinResources() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(bundledLearningResourcesServiceProvider)
          .restoreDismissedResources();
      if (!mounted) return;
      ref.invalidate(dismissedBundledResourceIdsProvider);
      ref.invalidate(learningResourceMaterialsProvider);
      ref.invalidate(learningCatalogLanguagesProvider);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('内置资源已恢复')));
    } on Object catch (error) {
      if (mounted) _showError(learningErrorCopy(error));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _showError(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final backgroundGenerationEnabled = ref.watch(
      learningGenerationBackgroundEnabledProvider,
    );
    final generationTaskState = backgroundGenerationEnabled
        ? ref.watch(learningGenerationTaskControllerProvider)
        : null;
    final materials = ref.watch(learningResourceMaterialsProvider);
    final dismissedBuiltins = ref.watch(dismissedBundledResourceIdsProvider);
    final currentPlan = ref.watch(learningCurrentPlanProvider);
    final tokens = context.tokens;

    return Scaffold(
      appBar: AppBar(title: const Text('数据管理')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xxl,
          ),
          children: [
            Text('本机数据', style: AppType.title.copyWith(color: tokens.ink)),
            const SizedBox(height: AppSpacing.md),
            if ((materials.valueOrNull?.isNotEmpty ?? false) &&
                currentPlan.hasValue &&
                currentPlan.valueOrNull == null) ...[
              const _LearningNextStepCard(),
              const SizedBox(height: AppSpacing.md),
            ],
            if (generationTaskState?.hasActiveTask ?? false)
              const LearningGenerationTaskBanner(),
            _ResourceMaterialManagementCard(
              materials: materials,
              busy: _busy,
              generationActive: generationTaskState?.hasActiveTask ?? false,
              onDelete: _confirmDeleteSource,
              hasDismissedBuiltins:
                  dismissedBuiltins.valueOrNull?.isNotEmpty ?? false,
              onRestoreBuiltins: _restoreBuiltinResources,
              onRetryMaterials: () {
                ref.read(learningCatalogBootstrapRetryProvider)();
                ref.invalidate(learningResourceMaterialsProvider);
              },
            ),
            const SizedBox(height: AppSpacing.md),
            const _ConfigTransferCard(),
          ],
        ),
      ),
    );
  }
}

class _LearningNextStepCard extends StatelessWidget {
  const _LearningNextStepCard();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('资料已就绪', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '设置学习计划后即可开始。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          FilledButton.icon(
            key: const Key('learning-data-next-plan'),
            onPressed: () => context.push('/plan'),
            icon: const Icon(Icons.arrow_forward),
            label: const Text('设置学习计划'),
          ),
        ],
      ),
    );
  }
}

class _ResourceMaterialManagementCard extends StatelessWidget {
  const _ResourceMaterialManagementCard({
    required this.materials,
    required this.busy,
    required this.generationActive,
    required this.onDelete,
    required this.hasDismissedBuiltins,
    required this.onRestoreBuiltins,
    required this.onRetryMaterials,
  });

  final AsyncValue<List<ResourceMaterialSummary>> materials;
  final bool busy;
  final bool generationActive;
  final ValueChanged<ResourceMaterialSummary> onDelete;
  final bool hasDismissedBuiltins;
  final VoidCallback onRestoreBuiltins;
  final VoidCallback onRetryMaterials;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('add-resource-material'),
              onPressed: busy
                  ? null
                  : () => AddResourceMaterialSheet.show(
                      context,
                      generationActive: generationActive,
                      onImport: () =>
                          context.push('/learning/data/materials/import'),
                      onGenerate: () => context.push('/learning/generate'),
                    ),
              icon: const Icon(Icons.add),
              label: const Text('添加资源素材'),
            ),
          ),
          if (hasDismissedBuiltins) ...[
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('restore-builtin-materials'),
                onPressed: busy ? null : onRestoreBuiltins,
                icon: const Icon(Icons.restore),
                label: const Text('恢复内置资源'),
              ),
            ),
          ],
          if (materials.isLoading) ...[
            const SizedBox(height: AppSpacing.lg),
            const LinearProgressIndicator(),
            const SizedBox(height: AppSpacing.sm),
            const LoadingHint(),
          ] else if (materials.hasError) ...[
            const SizedBox(height: AppSpacing.lg),
            ErrorView(
              message: learningErrorCopy(materials.error!),
              onRetry: onRetryMaterials,
            ),
          ] else ...[
            const SizedBox(height: AppSpacing.md),
            if (materials.value!.isEmpty)
              Text(
                '还没有资源素材。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              )
            else
              for (final material in materials.value!)
                Container(
                  key: Key('data-material-${material.id}'),
                  child: ListTile(
                    key: Key('data-pack-${material.id}'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      material.externalFileMissing
                          ? '${material.title}（文件缺失，请重新导入）'
                          : material.title,
                    ),
                    subtitle: Text(
                      material.isExternal
                          ? '${material.languageName} · ${material.wordCount} 个词 · '
                                '${material.questionCount} 道题 · 外部词库'
                                '（已物化 ${material.materializedWordCount} 个词）'
                          : '${material.languageName} · ${material.wordCount} 个词 · '
                                '${material.questionCount} 道题',
                    ),
                    trailing: IconButton(
                      key: Key('delete-data-pack-${material.id}'),
                      tooltip: '删除资源素材',
                      onPressed: busy ? null : () => onDelete(material),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

class _ConfigTransferCard extends StatelessWidget {
  const _ConfigTransferCard();

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              FilledButton.icon(
                key: const Key('export-config-entry'),
                onPressed: () => context.push('/learning/transfer/export'),
                icon: const Icon(Icons.ios_share_outlined),
                label: const Text('导出配置'),
              ),
              OutlinedButton.icon(
                key: const Key('import-config-entry'),
                onPressed: () => context.push('/learning/transfer/import'),
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('导入配置'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
