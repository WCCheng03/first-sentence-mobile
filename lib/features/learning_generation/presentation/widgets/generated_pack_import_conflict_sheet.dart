import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../local_learning/data/learning_library_repository.dart';

/// Exports one pack as learning-content JSON. Returns true on success.
typedef ExportPackForSafety = Future<bool> Function(String packId);

/// Exports a full backup. Returns true on success.
typedef ExportBackup = Future<bool> Function();

/// Conflict resolution for one generated-pack import.
///
/// Reuses the existing pack-conflict semantics and copy: the same four
/// choices, the same allowed-choice rules and the same chip labels as the
/// file-import preview, scoped to the generated draft.
class GeneratedPackImportConflictSheet extends StatefulWidget {
  const GeneratedPackImportConflictSheet({
    super.key,
    required this.preview,
    this.exportPackForSafety,
    this.exportBackup,
  });

  final ContentImportPreview preview;

  /// Optional safety hatch offered inside the reset-and-replace confirmation:
  /// export just the conflicting pack (learning-content JSON) first.
  final ExportPackForSafety? exportPackForSafety;

  /// Optional safety hatch offered inside the reset-and-replace confirmation:
  /// export a full backup first.
  final ExportBackup? exportBackup;

  /// Opens the sheet and resolves to the chosen pack decisions, or null when
  /// the user dismisses it without confirming.
  static Future<Map<String, PackConflictChoice>?> show(
    BuildContext context,
    ContentImportPreview preview, {
    ExportPackForSafety? exportPackForSafety,
    ExportBackup? exportBackup,
  }) {
    return showModalBottomSheet<Map<String, PackConflictChoice>>(
      context: context,
      isScrollControlled: true,
      builder: (_) => GeneratedPackImportConflictSheet(
        preview: preview,
        exportPackForSafety: exportPackForSafety,
        exportBackup: exportBackup,
      ),
    );
  }

  @override
  State<GeneratedPackImportConflictSheet> createState() =>
      _GeneratedPackImportConflictSheetState();
}

class _GeneratedPackImportConflictSheetState
    extends State<GeneratedPackImportConflictSheet> {
  final Map<String, PackConflictChoice> _choices = {};

  bool get _allResolved => widget.preview.conflicts.every(
    (conflict) => _choices.containsKey(conflict.pack.id),
  );

  /// Records a choice; destructive reset-and-replace requires the same
  /// explicit confirmation (with export-first options) as the file-import
  /// preview before the choice is committed.
  Future<void> _handleChoiceSelected(
    PackImportConflict conflict,
    PackConflictChoice choice,
  ) async {
    if (choice == PackConflictChoice.resetAndReplace) {
      final confirmed = await _confirmResetAndReplace(conflict);
      if (!confirmed || !mounted) {
        return;
      }
    }
    if (!mounted) {
      return;
    }
    setState(() => _choices[conflict.pack.id] = choice);
  }

  /// Shows the destructive-action dialog until the user confirms or gives up.
  ///
  /// Mirrors the file-import preview flow: export-first actions loop back to
  /// the dialog so the user still has to confirm the reset explicitly.
  Future<bool> _confirmResetAndReplace(PackImportConflict conflict) async {
    while (mounted) {
      final action = await showDialog<_ResetConflictAction>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认重置并替换？'),
          content: Text(
            '将删除“${conflict.pack.title}”的学习计划、复习记录和答题记录，'
            '然后导入新内容。此操作不可撤销。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            if (widget.exportPackForSafety != null)
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_ResetConflictAction.exportContent),
                child: const Text('先导出学习资料'),
              ),
            if (widget.exportBackup != null)
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_ResetConflictAction.exportBackup),
                child: const Text('先导出完整备份'),
              ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_ResetConflictAction.confirm),
              child: const Text('确认重置并替换'),
            ),
          ],
        ),
      );
      if (action == null || action == _ResetConflictAction.confirm) {
        return action == _ResetConflictAction.confirm;
      }
      if (action == _ResetConflictAction.exportContent) {
        final export = widget.exportPackForSafety;
        if (export == null) {
          return false;
        }
        var ok = false;
        try {
          ok = await export(conflict.pack.id);
        } on Object {
          ok = false;
        }
        if (!mounted) {
          return false;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ok ? '学习资料已导出，请再次确认重置。' : '导出学习资料失败。')),
        );
        if (!ok) {
          return false;
        }
      } else {
        final export = widget.exportBackup;
        if (export == null) {
          return false;
        }
        var ok = false;
        try {
          ok = await export();
        } on Object {
          ok = false;
        }
        if (!mounted) {
          return false;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ok ? '完整备份已导出，请再次确认重置。' : '导出完整备份失败。')),
        );
        if (!ok) {
          return false;
        }
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SafeArea(
      child: Container(
        key: const Key('generated-import-conflict-sheet'),
        constraints: const BoxConstraints(maxHeight: 560),
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '发现 ${widget.preview.conflicts.length} 处冲突',
              style: AppType.title.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '请为每一处冲突选择处理方式。',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.md),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final conflict in widget.preview.conflicts)
                    _ConflictCard(
                      conflict: conflict,
                      selected: _choices[conflict.pack.id],
                      onSelected: (choice) {
                        _handleChoiceSelected(conflict, choice);
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton(
              key: const Key('confirm-import-conflicts'),
              onPressed: _allResolved
                  ? () => Navigator.of(context).pop(Map.of(_choices))
                  : null,
              child: const Text('确认导入'),
            ),
          ],
        ),
      ),
    );
  }
}

enum _ResetConflictAction { exportContent, exportBackup, confirm }

class _ConflictCard extends StatelessWidget {
  const _ConflictCard({
    required this.conflict,
    required this.selected,
    required this.onSelected,
  });

  final PackImportConflict conflict;
  final PackConflictChoice? selected;
  final ValueChanged<PackConflictChoice> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final warning = conflict.isBuiltin
        ? '这是内置示例词集的保留 ID，不能覆盖。可以另存一份或跳过。'
        : conflict.hasProgress
        ? '已有学习进度。重置并替换会保留当前学习计划，'
              '但会清除该词集涉及的规范化单词的复习、答题和每日任务记录；'
              '如果这些单词也来自其他词集，其共享进度也会被清除。'
        : '本机已有同 ID 词集。请选择替换、保留两份或跳过。';
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: tokens.paper,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '冲突 · ${conflict.pack.id}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            conflict.pack.title,
            style: AppType.label.copyWith(color: tokens.ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            warning,
            style: AppType.caption.copyWith(
              color: conflict.hasProgress || conflict.isBuiltin
                  ? tokens.amberText
                  : tokens.inkSoft,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final choice in _orderedChoices)
                if (_isChoiceAllowed(conflict, choice))
                  ChoiceChip(
                    key: Key(
                      'import-conflict-${conflict.pack.id}-${choice.name}',
                    ),
                    label: Text(_choiceLabel(choice)),
                    selected: selected == choice,
                    onSelected: (isSelected) {
                      if (isSelected) {
                        onSelected(choice);
                      }
                    },
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

const List<PackConflictChoice> _orderedChoices = [
  PackConflictChoice.resetAndReplace,
  PackConflictChoice.replace,
  PackConflictChoice.keepBoth,
  PackConflictChoice.skip,
];

bool _isChoiceAllowed(PackImportConflict conflict, PackConflictChoice choice) {
  if (!conflict.allowedChoices.contains(choice)) {
    return false;
  }
  if (conflict.isBuiltin &&
      (choice == PackConflictChoice.replace ||
          choice == PackConflictChoice.resetAndReplace)) {
    return false;
  }
  if (conflict.hasProgress && choice == PackConflictChoice.replace) {
    return false;
  }
  return true;
}

String _choiceLabel(PackConflictChoice choice) {
  return switch (choice) {
    PackConflictChoice.replace => '替换词集',
    PackConflictChoice.resetAndReplace => '重置并替换',
    PackConflictChoice.keepBoth => '保留两份',
    PackConflictChoice.skip => '跳过',
  };
}
