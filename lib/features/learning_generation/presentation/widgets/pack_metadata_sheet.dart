import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../local_learning/domain/learning_models.dart';

/// Metadata the user edited in [PackMetadataSheet].
///
/// `description` is the trimmed field value; an empty string means "keep the
/// existing description" on the confirm screen. `sourceFileName` carries the
/// trimmed field value so an empty string explicitly clears the file name.
class PackMetadataEdit {
  const PackMetadataEdit({
    required this.title,
    required this.description,
    required this.language,
    this.sourceFileName,
  });

  final String title;
  final String description;
  final LearningLanguage language;
  final String? sourceFileName;
}

/// Bottom sheet for editing generated pack metadata before import.
///
/// Edits stay in the local draft; nothing is sent to a model here.
class PackMetadataSheet extends StatefulWidget {
  const PackMetadataSheet({super.key, required this.pack});

  final LearningPack pack;

  /// Shows the editor for [file] and resolves with [PackMetadataEdit], or
  /// null when the user cancels.
  static Future<PackMetadataEdit?> show(
    BuildContext context,
    LearningContentFile file,
  ) {
    return showModalBottomSheet<PackMetadataEdit>(
      context: context,
      isScrollControlled: true,
      builder: (_) => PackMetadataSheet(pack: file.packs.single),
    );
  }

  @override
  State<PackMetadataSheet> createState() => _PackMetadataSheetState();
}

class _PackMetadataSheetState extends State<PackMetadataSheet> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late final TextEditingController _languageCode;
  late final TextEditingController _languageName;
  late final TextEditingController _nativeName;
  late final TextEditingController _sourceFile;
  bool _dirty = false;

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  @override
  void initState() {
    super.initState();
    final pack = widget.pack;
    _title = TextEditingController(text: pack.title);
    _description = TextEditingController(text: pack.description ?? '');
    _languageCode = TextEditingController(text: pack.language.code);
    _languageName = TextEditingController(text: pack.language.name);
    _nativeName = TextEditingController(text: pack.language.nativeName ?? '');
    _sourceFile = TextEditingController(text: pack.source?.fileName ?? '');
    for (final controller in [
      _title,
      _description,
      _languageCode,
      _languageName,
      _nativeName,
      _sourceFile,
    ]) {
      controller.addListener(_markDirty);
    }
  }

  Future<void> _cancel() async {
    if (_dirty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('放弃未保存的修改？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('放弃修改'),
            ),
          ],
        ),
      );
      if (discard != true) {
        return;
      }
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _languageCode.dispose();
    _languageName.dispose();
    _nativeName.dispose();
    _sourceFile.dispose();
    super.dispose();
  }

  void _save() {
    final nativeName = _nativeName.text.trim();
    final title = _title.text.trim();
    Navigator.of(context).pop(
      PackMetadataEdit(
        // An empty title would break the pack schema; keep the old one.
        title: title.isEmpty ? widget.pack.title : title,
        description: _description.text.trim(),
        language: LearningLanguage(
          code: _languageCode.text.trim(),
          name: _languageName.text.trim(),
          nativeName: nativeName.isEmpty ? null : nativeName,
        ),
        sourceFileName: _sourceFile.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        await _cancel();
      },
      child: Padding(
        padding: EdgeInsets.only(
          left: AppSpacing.lg,
          right: AppSpacing.lg,
          top: AppSpacing.lg,
          bottom: AppSpacing.lg + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '编辑资料包信息',
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
              const SizedBox(height: AppSpacing.lg),
              TextFormField(
                key: const Key('pack-title-field'),
                controller: _title,
                decoration: const InputDecoration(labelText: '标题'),
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('pack-description-field'),
                controller: _description,
                decoration: const InputDecoration(labelText: '描述'),
                maxLines: 2,
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('pack-language-code-field'),
                controller: _languageCode,
                decoration: const InputDecoration(labelText: '语言代码'),
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('pack-language-name-field'),
                controller: _languageName,
                decoration: const InputDecoration(labelText: '语言名称'),
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('pack-language-native-name-field'),
                controller: _nativeName,
                decoration: const InputDecoration(labelText: '本地名称'),
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('pack-source-file-field'),
                controller: _sourceFile,
                decoration: const InputDecoration(labelText: '来源文件名'),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _cancel,
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: FilledButton(
                      onPressed: _save,
                      child: const Text('保存'),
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
}
