import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/language_catalog.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/widgets/add_learning_language_dialog.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/widgets/learning_language_picker_sheet.dart';

Widget _pickerHost({
  required List<LearningLanguage> languages,
  required void Function(LearningLanguage?) onResult,
  Future<LearningLanguage?> Function()? onCreateLanguage,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () async {
              onResult(
                await showLearningLanguagePickerSheet(
                  context: context,
                  languages: languages,
                  onCreateLanguage: onCreateLanguage,
                ),
              );
            },
            child: const Text('打开语言选择'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('empty picker shows add language action', (tester) async {
    LearningLanguage? result;
    await tester.pumpWidget(
      _pickerHost(
        languages: const [],
        onResult: (value) => result = value,
        onCreateLanguage: () async =>
            const LearningLanguage(code: 'en', name: '英语'),
      ),
    );

    await tester.tap(find.text('打开语言选择'));
    await tester.pumpAndSettle();

    expect(find.text('还没有学习语言'), findsOneWidget);
    expect(find.text('添加语言'), findsOneWidget);

    await tester.tap(find.text('添加语言'));
    await tester.pumpAndSettle();

    expect(result?.code, 'en');
  });

  testWidgets('non-empty picker still selects an existing language', (
    tester,
  ) async {
    LearningLanguage? result;
    await tester.pumpWidget(
      _pickerHost(
        languages: const [
          LearningLanguage(code: 'en', name: '英语'),
          LearningLanguage(code: 'ja', name: '日语'),
        ],
        onResult: (value) => result = value,
      ),
    );

    await tester.tap(find.text('打开语言选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('learning-language-option-ja')));
    await tester.pumpAndSettle();

    expect(result?.code, 'ja');
  });

  testWidgets('add dialog returns the newly created language', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final first = kPresetLanguages.first;
    final created = LearningLanguage(code: first.code, name: first.name);
    LearningLanguage? result;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          learningCatalogLanguageSummariesProvider.overrideWith(
            (ref) => Stream.value(const []),
          ),
          learningCatalogLanguagesProvider.overrideWith(
            (ref) => Stream.value([created]),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    result = await showAddLearningLanguageDialog(context, ref);
                  },
                  child: const Text('打开添加语言'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开添加语言'));
    await tester.pumpAndSettle();
    expect(find.text('添加语言'), findsOneWidget);
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    expect(result?.code, first.code);
  });
}
