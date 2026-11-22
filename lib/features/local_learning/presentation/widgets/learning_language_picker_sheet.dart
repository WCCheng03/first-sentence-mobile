import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/learning_models.dart';

/// Shows the catalog languages and returns the one the user explicitly picks.
///
/// When [onCreateLanguage] is provided, the sheet also offers an inline
/// creation path. The callback must persist the language and return it.
Future<LearningLanguage?> showLearningLanguagePickerSheet({
  required BuildContext context,
  required List<LearningLanguage> languages,
  String title = '选择语言',
  String? description,
  LearningLanguage? selected,
  Future<LearningLanguage?> Function()? onCreateLanguage,
}) {
  if (languages.isEmpty && onCreateLanguage == null) {
    return Future<LearningLanguage?>.value();
  }
  return showModalBottomSheet<LearningLanguage>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => _LearningLanguagePickerSheet(
      languages: languages,
      title: title,
      description: description,
      selected: selected,
      onCreateLanguage: onCreateLanguage,
    ),
  );
}

class _LearningLanguagePickerSheet extends StatelessWidget {
  const _LearningLanguagePickerSheet({
    required this.languages,
    required this.title,
    required this.description,
    required this.selected,
    required this.onCreateLanguage,
  });

  final List<LearningLanguage> languages;
  final String title;
  final String? description;
  final LearningLanguage? selected;
  final Future<LearningLanguage?> Function()? onCreateLanguage;

  Future<void> _addLanguage(BuildContext context) async {
    final created = await onCreateLanguage?.call();
    if (created != null && context.mounted) {
      Navigator.of(context).pop(created);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
              if (description != null && description!.trim().isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  description!,
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              if (languages.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '还没有学习语言',
                        style: AppType.title.copyWith(color: tokens.ink),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '先添加一种语言，再继续当前操作。',
                        style: AppType.body.copyWith(color: tokens.inkSoft),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      FilledButton.icon(
                        key: const Key('learning-language-add'),
                        onPressed: () => _addLanguage(context),
                        icon: const Icon(Icons.add),
                        label: const Text('添加语言'),
                      ),
                    ],
                  ),
                )
              else ...[
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: languages.length,
                    itemBuilder: (context, index) {
                      final language = languages[index];
                      final subtitle = <String>[
                        language.code,
                        if (language.nativeName != null &&
                            language.nativeName!.trim().isNotEmpty)
                          language.nativeName!,
                      ].join(' · ');
                      return ListTile(
                        key: Key('learning-language-option-${language.code}'),
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.translate, color: tokens.primary),
                        title: Text(language.name),
                        subtitle: Text(subtitle),
                        trailing: selected?.code == language.code
                            ? Icon(Icons.check_circle, color: tokens.primary)
                            : null,
                        onTap: () => Navigator.of(context).pop(language),
                      );
                    },
                  ),
                ),
                if (onCreateLanguage != null) ...[
                  Divider(height: AppSpacing.lg, color: tokens.line),
                  TextButton.icon(
                    key: const Key('learning-language-add'),
                    onPressed: () => _addLanguage(context),
                    icon: const Icon(Icons.add),
                    label: const Text('添加语言'),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
