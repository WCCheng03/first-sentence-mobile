import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../../core/ui/state_views.dart';
import '../../application/local_learning_providers.dart';
import '../../domain/learning_errors.dart';

/// State-driven first-run checklist shown when no learning plan exists.
class LearningSetupCard extends ConsumerWidget {
  const LearningSetupCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(learningSetupStatusProvider);

    return status.when(
      loading: () => AppCard(
        key: const Key('learning-setup-card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('正在准备学习…', style: AppType.headline),
            const SizedBox(height: AppSpacing.md),
            const LinearProgressIndicator(),
          ],
        ),
      ),
      error: (error, _) => AppCard(
        key: const Key('learning-setup-card'),
        child: ErrorView(
          message: learningErrorCopy(error),
          onRetry: () {
            ref.read(learningCatalogBootstrapRetryProvider)();
            ref.invalidate(learningCatalogLanguagesProvider);
            ref.invalidate(learningResourceMaterialsProvider);
            ref.invalidate(learningCurrentPlanProvider);
          },
        ),
      ),
      data: (value) {
        final hasLanguage = value.hasLanguage;
        final hasContent = value.hasContent;
        final primaryKey = !hasLanguage
            ? const Key('learning-setup-add-language')
            : !hasContent
            ? const Key('learning-setup-import')
            : const Key('learning-setup-plan');
        final primaryLabel = !hasLanguage
            ? '添加学习语言'
            : !hasContent
            ? '导入学习资料'
            : '设置学习计划';
        final primaryRoute = !hasLanguage
            ? '/learning/data/languages'
            : !hasContent
            ? '/learning/data/materials/import'
            : '/plan';

        return AppCard(
          key: const Key('learning-setup-card'),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: const Text('学习准备', style: AppType.title),
              ),
              const SizedBox(height: AppSpacing.md),
              _SetupStep(
                title: '添加学习语言',
                subtitle: hasLanguage ? '已添加 ${value.languageCount} 种语言' : null,
                complete: hasLanguage,
                active: !hasLanguage,
              ),
              const SizedBox(height: AppSpacing.sm),
              _SetupStep(
                title: '准备学习资料',
                subtitle: hasContent
                    ? '已导入 ${value.contentPackCount} 套资料'
                    : null,
                complete: hasContent,
                active: hasLanguage && !hasContent,
              ),
              const SizedBox(height: AppSpacing.sm),
              _SetupStep(
                title: '设置学习计划',
                subtitle: value.hasPlan ? '计划已设置' : null,
                complete: value.hasPlan,
                active: hasLanguage && hasContent && !value.hasPlan,
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: primaryKey,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => context.push(primaryRoute),
                  icon: const Icon(Icons.arrow_forward),
                  label: Text(primaryLabel),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  if (hasLanguage && !hasContent)
                    OutlinedButton.icon(
                      key: const Key('learning-setup-ai-generate'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => context.push('/learning/generate'),
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: const Text('AI 生成学习资料'),
                    ),
                  TextButton.icon(
                    key: const Key('learning-setup-import-config'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => context.push('/learning/transfer/import'),
                    icon: const Icon(Icons.file_open_outlined),
                    label: const Text('导入配置'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SetupStep extends StatelessWidget {
  const _SetupStep({
    required this.title,
    this.subtitle,
    required this.complete,
    required this.active,
  });

  final String title;
  final String? subtitle;
  final bool complete;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = complete
        ? tokens.green
        : active
        ? tokens.primary
        : tokens.inkSoft;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          complete
              ? Icons.check_circle_outline
              : active
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked,
          color: color,
          size: 22,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppType.label.copyWith(
                  color: active ? tokens.primaryText : tokens.ink,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
