import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/learning_language_controller.dart';
import '../../application/local_learning_providers.dart';
import '../../domain/language_catalog.dart';
import '../../domain/learning_models.dart';

/// Prompts for one catalog language and returns the persisted result.
Future<LearningLanguage?> showAddLearningLanguageDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final summaries = await ref.read(
    learningCatalogLanguageSummariesProvider.future,
  );
  if (!context.mounted) {
    return null;
  }
  final existing = summaries.map((summary) => summary.language.code).toSet();
  final available = kPresetLanguages
      .where((language) => !existing.contains(language.code))
      .toList(growable: false);
  if (available.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('预置语言均已添加')));
    return null;
  }

  var selected = available.first.code;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        title: const Text('添加语言'),
        content: SizedBox(
          width: 320,
          child: SingleChildScrollView(
            child: RadioGroup<String>(
              groupValue: selected,
              onChanged: (value) =>
                  setState(() => selected = value ?? selected),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final language in available)
                    RadioListTile<String>(
                      value: language.code,
                      title: Text('${language.name} (${language.code})'),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('添加'),
          ),
        ],
      ),
    ),
  );
  if (confirmed != true || !context.mounted) {
    return null;
  }

  final preset = available.firstWhere((language) => language.code == selected);
  final added = await ref
      .read(learningLanguageControllerProvider.notifier)
      .addLanguage(code: preset.code, name: preset.name);
  if (!added) {
    return null;
  }

  final languages = await ref.read(learningCatalogLanguagesProvider.future);
  for (final language in languages) {
    if (language.code == preset.code) {
      return language;
    }
  }
  return LearningLanguage(code: preset.code, name: preset.name);
}
