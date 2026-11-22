import 'package:flutter/material.dart';

import '../../../../core/theme.dart';

/// Chooses how a resource material enters the local library.
class AddResourceMaterialSheet extends StatelessWidget {
  const AddResourceMaterialSheet({
    super.key,
    required this.generationActive,
    required this.onImport,
    required this.onGenerate,
  });

  final bool generationActive;
  final VoidCallback onImport;
  final VoidCallback onGenerate;

  static Future<void> show(
    BuildContext context, {
    required bool generationActive,
    required VoidCallback onImport,
    required VoidCallback onGenerate,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => AddResourceMaterialSheet(
        generationActive: generationActive,
        onImport: () {
          Navigator.of(sheetContext).pop();
          onImport();
        },
        onGenerate: () {
          Navigator.of(sheetContext).pop();
          onGenerate();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('添加资源素材', style: AppType.title.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '导入现有 JSON 文件，或让 AI 生成一套带题目的新资料。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          _ActionTile(
            tileKey: const Key('import-resource-material'),
            icon: Icons.file_open_outlined,
            title: '导入学习资料',
            subtitle: '从本机选择一份学习资料 JSON',
            onTap: onImport,
          ),
          _ActionTile(
            tileKey: const Key('generate-learning-content'),
            icon: Icons.auto_awesome_outlined,
            title: 'AI 生成学习资料',
            subtitle: generationActive ? '已有生成任务' : '从文本或文档生成新的资源素材',
            onTap: generationActive ? null : onGenerate,
          ),
        ],
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final Key tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final enabled = onTap != null;
    return ListTile(
      key: tileKey,
      onTap: onTap,
      enabled: enabled,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: enabled ? tokens.primary : tokens.inkSoft),
      title: Text(
        title,
        style: AppType.headline.copyWith(
          color: enabled ? tokens.ink : tokens.inkSoft,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: AppType.caption.copyWith(color: tokens.inkSoft),
      ),
      trailing: Icon(
        Icons.chevron_right,
        color: enabled ? tokens.inkSoft : tokens.line,
      ),
    );
  }
}
