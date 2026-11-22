import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/state_views.dart';
import '../../application/local_learning_providers.dart';
import '../../domain/learning_errors.dart';
import '../../domain/learning_models.dart';

/// Multi-select picker for the resource materials of one language.
///
/// The widget owns the material query; callers only supply the selected IDs
/// and receive the complete new selection through [onChanged]. When the
/// language has no materials, [onNoMaterial] lets the caller route the user
/// to the data management page.
class ResourceMaterialSelector extends ConsumerWidget {
  const ResourceMaterialSelector({
    super.key,
    required this.languageCode,
    required this.selectedIds,
    required this.onChanged,
    this.onNoMaterial,
  });

  final String languageCode;
  final List<String> selectedIds;
  final ValueChanged<List<String>> onChanged;
  final VoidCallback? onNoMaterial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final normalizedLanguage = languageCode.trim();
    if (normalizedLanguage.isEmpty) {
      return Text(
        '请先选择语言',
        style: AppType.body.copyWith(color: tokens.inkSoft),
      );
    }

    final materials = ref.watch(
      learningMaterialsForLanguageProvider(normalizedLanguage),
    );
    return materials.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: LinearProgressIndicator(key: Key('material-selector-loading')),
      ),
      error: (error, _) => ErrorView(
        message: learningErrorCopy(error),
        onRetry: () {
          ref.read(learningCatalogBootstrapRetryProvider)();
          ref.invalidate(
            learningMaterialsForLanguageProvider(normalizedLanguage),
          );
        },
      ),
      data: (entries) {
        if (entries.isEmpty) {
          return _NoMaterialCard(onNoMaterial: onNoMaterial);
        }
        return _MaterialList(
          materials: entries,
          selectedIds: selectedIds,
          onChanged: onChanged,
        );
      },
    );
  }
}

class _NoMaterialCard extends StatelessWidget {
  const _NoMaterialCard({this.onNoMaterial});

  final VoidCallback? onNoMaterial;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      key: const Key('material-selector-empty'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: tokens.amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.folder_off_outlined, size: 18, color: tokens.amber),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '先添加资源素材',
                  style: AppType.body.copyWith(color: tokens.ink),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '这种语言还没有可选择的资源素材。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          FilledButton.icon(
            key: const Key('material-add-material'),
            onPressed: onNoMaterial,
            icon: const Icon(Icons.library_add_outlined),
            label: const Text('前往数据管理'),
          ),
        ],
      ),
    );
  }
}

class _MaterialList extends StatelessWidget {
  const _MaterialList({
    required this.materials,
    required this.selectedIds,
    required this.onChanged,
  });

  final List<ResourceMaterialSummary> materials;
  final List<String> selectedIds;
  final ValueChanged<List<String>> onChanged;

  void _toggle(ResourceMaterialSummary material) {
    final next = [...selectedIds];
    if (next.contains(material.id)) {
      next.remove(material.id);
    } else {
      next.add(material.id);
    }
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            TextButton(
              key: const Key('material-select-all'),
              onPressed: () =>
                  onChanged([for (final material in materials) material.id]),
              child: const Text('全选'),
            ),
            TextButton(
              key: const Key('material-clear'),
              onPressed: selectedIds.isEmpty ? null : () => onChanged(const []),
              child: const Text('清空'),
            ),
          ],
        ),
        for (final material in materials)
          CheckboxListTile(
            key: Key('material-checkbox-${material.id}'),
            value: selectedIds.contains(material.id),
            onChanged: (_) => _toggle(material),
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              material.title,
              style: AppType.body.copyWith(color: tokens.ink),
            ),
            subtitle: Text(
              material.externalFileMissing
                  ? '${material.wordCount} 词 · 文件缺失，请重新导入'
                  : material.isExternal
                  ? '${material.wordCount} 词 · 外部词库'
                  : '${material.wordCount} 词',
              style: AppType.caption.copyWith(
                color: material.externalFileMissing
                    ? tokens.amber
                    : tokens.inkSoft,
                fontFeatures: AppType.numeric,
              ),
            ),
          ),
      ],
    );
  }
}
