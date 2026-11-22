import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../application/learning_language_controller.dart';
import '../application/local_learning_providers.dart';
import '../data/learning_language_repository.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_language_errors.dart';
import '../domain/learning_models.dart';
import 'widgets/add_learning_language_dialog.dart';

/// Language-only catalog management. Resource-material counts replace the
/// removed domain drill-in.
class LearningLanguageManagementScreen extends ConsumerWidget {
  const LearningLanguageManagementScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final summaries = ref.watch(learningCatalogLanguageSummariesProvider);
    final state = ref.watch(learningLanguageControllerProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('学习语言')),
      body: SafeArea(
        child: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.lg,
                AppSpacing.xxl,
              ),
              children: [
                Text(
                  '学习语言是学习计划、词库与 AI 对话共用的唯一目录。',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.md),
                FilledButton.tonal(
                  key: const Key('add-language'),
                  onPressed: state.busy
                      ? null
                      : () => _showAddLanguageDialog(context, ref),
                  child: const Text('+ 添加语言'),
                ),
                const SizedBox(height: AppSpacing.sm),
                ...summaries.when(
                  loading: () => const [
                    SkeletonCard(height: 240),
                    SizedBox(height: AppSpacing.md),
                    LoadingHint(),
                  ],
                  error: (error, _) => [
                    ErrorView(
                      message: learningErrorCopy(error),
                      onRetry: () {
                        ref.read(learningCatalogBootstrapRetryProvider)();
                        ref.invalidate(
                          learningCatalogLanguageSummariesProvider,
                        );
                      },
                    ),
                  ],
                  data: (data) => [
                    for (final summary in data)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: AppCard(
                          padding: EdgeInsets.zero,
                          child: ListTile(
                            key: Key('language-tile-${summary.language.code}'),
                            title: Text(
                              '${summary.language.name} '
                              '(${summary.language.code})',
                            ),
                            subtitle: Text('${summary.materialCount} 份资源素材'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  key: Key(
                                    'language-rename-${summary.language.code}',
                                  ),
                                  tooltip: '改名',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () => _showRenameLanguageDialog(
                                    context,
                                    ref,
                                    summary.language,
                                  ),
                                ),
                                IconButton(
                                  key: Key(
                                    'language-delete-${summary.language.code}',
                                  ),
                                  tooltip: '删除',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => _confirmDeleteLanguage(
                                    context,
                                    ref,
                                    summary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (state.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.md),
                    child: Text(
                      state.error!,
                      style: AppType.body.copyWith(color: tokens.redText),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showRenameLanguageDialog(
    BuildContext context,
    WidgetRef ref,
    LearningLanguage language,
  ) async {
    final name = await _promptText(
      context,
      title: '改名',
      initialText: language.name,
      confirmLabel: '改名',
    );
    if (name == null || name.trim().isEmpty || name.trim() == language.name) {
      return;
    }
    await ref
        .read(learningLanguageControllerProvider.notifier)
        .renameLanguage(code: language.code, name: name.trim());
  }

  Future<void> _confirmDeleteLanguage(
    BuildContext context,
    WidgetRef ref,
    LearningLanguageSummary summary,
  ) async {
    final controller = ref.read(learningLanguageControllerProvider.notifier);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除“${summary.language.name}”？'),
        content: const Text('将删除该语言、其资源素材与全部学习记录。'),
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
    if (confirmed != true) return;
    final deleted = await controller.deleteLanguage(summary.language.code);
    if (deleted) return;
    // wordsExist and planInUse both have a force path. Builtin content and
    // unexpected failures remain hard blockers.
    final state = ref.read(learningLanguageControllerProvider);
    final errorKind = state.lastErrorKind;
    if (errorKind != LearningLanguageErrorKind.wordsExist &&
        errorKind != LearningLanguageErrorKind.planInUse) {
      return;
    }
    if (!context.mounted) return;
    final resetsPlan = errorKind == LearningLanguageErrorKind.planInUse;
    final force = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除“${summary.language.name}”？'),
        content: Text(
          resetsPlan
              ? '当前学习计划正在使用该语言。强制删除会删除该语言的资源素材和学习记录，并清空当前计划的素材选择；计划会保留，需要重新选择资源素材。'
              : state.error ?? '该语言下仍有单词。删除将同时移除这些单词及其学习记录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(resetsPlan ? '删除并清空计划选择' : '连内容一起删'),
          ),
        ],
      ),
    );
    if (force != true) return;
    await controller.deleteLanguage(summary.language.code, force: true);
  }

  Future<void> _showAddLanguageDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    await showAddLearningLanguageDialog(context, ref);
  }
}

/// Shared add/rename text prompt; [confirmLabel] matches the action
/// (添加 for create, 改名 for rename).
Future<String?> _promptText(
  BuildContext context, {
  required String title,
  String? initialText,
  String confirmLabel = '添加',
}) {
  final controller = TextEditingController(text: initialText ?? '');
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: TextField(controller: controller, autofocus: true),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(controller.text),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
}
